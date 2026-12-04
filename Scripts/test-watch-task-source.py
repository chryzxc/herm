#!/usr/bin/env python3
import importlib.util
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("watch_task_source", Path(__file__).with_name("watch-task-source.py"))
assert spec is not None and spec.loader is not None
watch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watch)


class BoardFixture:
    def __init__(self):
        self.task = {"id": "t_example", "status": "todo", "body": (
            "Source: https://github.com/acme/tools/issues/42\nGitHub item ID: 637\n\nDescription")}
        self.comments = []
        self.requests = []

    def request(self, path, body=None):
        self.requests.append((path, body))
        if path == "board":
            return {"columns": [{"tasks": [self.task.copy()]}]}
        if path == "tasks/t_example":
            return {"task": self.task.copy(), "comments": self.comments.copy()}
        if path == "tasks/t_example/comments":
            self.comments.append(body)
            return {"ok": True}
        raise AssertionError(path)


class WatcherTests(unittest.TestCase):
    def test_unapproved_repository_is_never_read_or_written(self):
        board = BoardFixture()
        reads = []
        with patch.dict(os.environ, {"HERM_TASK_SOURCE_REPOS": "other/project"}):
            watch.check_board(board, lambda link: reads.append(link) or ("open", "2026-01-01T00:00:00Z"))
        self.assertEqual(reads, [])
        self.assertEqual(board.comments, [])

    def test_approved_repository_records_once(self):
        board = BoardFixture()
        with patch.dict(os.environ, {"HERM_TASK_SOURCE_REPOS": "acme/tools"}):
            observation = lambda link: ("open", "2026-01-01T00:00:00Z")
            self.assertEqual(watch.check_board(board, observation)[:3], (1, 1, 0))
            self.assertEqual(watch.check_board(board, observation)[:3], (1, 0, 0))
        self.assertEqual(len(board.comments), 1)

    def test_revision_missing_recovery_and_older_observation(self):
        board = BoardFixture()
        with patch.dict(os.environ, {"HERM_TASK_SOURCE_REPOS": "acme/tools"}):
            for observation in [("open", "2026-01-01T00:00:00Z"),
                                ("open", "2026-01-02T00:00:00Z"),
                                (watch.MISSING, None),
                                ("closed", "2026-01-03T00:00:00Z")]:
                self.assertEqual(watch.check_board(board, lambda link: observation)[1:3], (1, 0))
            self.assertEqual(watch.check_board(board, lambda link: ("open", "2026-01-01T00:00:00Z"))[1:3], (0, 0))
        self.assertEqual(len(board.comments), 4)
        self.assertTrue(all(set(body) == {"author", "body"} for _, body in board.requests if body is not None))

    def test_lost_post_response_reconciles_before_retry(self):
        class LostResponse(BoardFixture):
            def request(self, path, body=None):
                result = super().request(path, body)
                if body is not None:
                    raise watch.Unavailable("lost response")
                return result

        board = LostResponse()
        with patch.dict(os.environ, {"HERM_TASK_SOURCE_REPOS": "acme/tools"}):
            read = lambda link: ("closed", "2026-01-01T00:00:00Z")
            self.assertEqual(watch.check_board(board, read)[1:3], (1, 0))
            self.assertEqual(watch.check_board(board, read)[1:3], (0, 0))
        self.assertEqual(len(board.comments), 1)

    def test_relink_before_provider_read_is_not_read(self):
        class Relinked(BoardFixture):
            def request(self, path, body=None):
                if path == "tasks/t_example":
                    self.task["body"] = self.task["body"].replace("/42", "/43")
                return super().request(path, body)

        board = Relinked()
        reads = []
        with patch.dict(os.environ, {"HERM_TASK_SOURCE_REPOS": "acme/tools"}):
            watch.check_board(board, lambda link: reads.append(link))
        self.assertEqual(reads, [])
        self.assertEqual(board.comments, [])

    def test_missing_or_invalid_allowlist_fails_closed(self):
        for value in ("", "acme/tools,", "../tools", "https://github.com/acme/tools"):
            with self.subTest(value=value), patch.dict(os.environ, {"HERM_TASK_SOURCE_REPOS": value}):
                with self.assertRaises(watch.Unavailable):
                    watch.check_board(BoardFixture())

    def test_failed_post_is_not_reported_as_success(self):
        class FailedPost(BoardFixture):
            def request(self, path, body=None):
                if body is not None:
                    return {"ok": False}
                return super().request(path, body)

        board = FailedPost()
        with patch.dict(os.environ, {"HERM_TASK_SOURCE_REPOS": "acme/tools"}):
            result = watch.check_board(board, lambda link: ("open", "2026-01-01T00:00:00Z"))
        self.assertEqual(result[1:3], (0, 1))

    def test_github_identity_and_secret_environment(self):
        link = watch.linked_item(BoardFixture().task)
        payload = (b'HTTP/1.1 200 OK\r\n\r\n{"id":637,"number":42,"state":"closed",'
                   b'"html_url":"https://github.com/acme/tools/issues/42","updated_at":"2026-01-01T00:00:00Z"}')
        result = subprocess.CompletedProcess([], 0, stdout=payload, stderr=b"")
        with patch.dict(os.environ, {"HERMES_DASHBOARD_SESSION_TOKEN": "fixture-token", "GH_TOKEN": "fixture-secret"}), \
                patch.object(watch.subprocess, "run", return_value=result) as run:
            self.assertEqual(watch.github_read(link), ("closed", "2026-01-01T00:00:00Z"))
        self.assertNotIn("HERMES_DASHBOARD_SESSION_TOKEN", run.call_args.kwargs["env"])
        self.assertNotIn("GH_TOKEN", run.call_args.kwargs["env"])
        result.stdout = payload.replace(b'637', b'638')
        with patch.object(watch.subprocess, "run", return_value=result):
            with self.assertRaises(watch.Unavailable):
                watch.github_read(link)

    def test_ambiguous_missing_and_other_errors(self):
        link = watch.linked_item(BoardFixture().task)
        for code, expected in ((b"404 Not Found", (watch.MISSING, None)), (b"403 Forbidden", None)):
            result = subprocess.CompletedProcess([], 1, stdout=b"HTTP/1.1 " + code + b"\r\n\r\n", stderr=b"")
            with patch.object(watch.subprocess, "run", return_value=result):
                if expected is None:
                    with self.assertRaises(watch.Unavailable):
                        watch.github_read(link)
                else:
                    self.assertEqual(watch.github_read(link), expected)


if __name__ == "__main__":
    unittest.main()
