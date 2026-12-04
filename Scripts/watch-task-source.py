#!/usr/bin/env python3
"""Record GitHub changes on an explicitly selected Hermes Kanban board.

Runs on the gateway as a Hermes --no-agent cron script. Reads only GitHub
and appends fixed-format notes; it never imports or changes task workflow.
"""

import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request


AUTHOR = "Herm source sync"
MISSING = "not found or no longer accessible"
LINK = re.compile(
    r"Source: (https://github\.com/([\w.-]+)/([\w.-]+)/(issues|pull)/([1-9][0-9]{0,18}))\n"
    r"GitHub item ID: ([1-9][0-9]{0,18})\Z", re.ASCII
)
TASK_ID = re.compile(r"t_[a-zA-Z0-9_-]+\Z")
BOARD = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*\Z")
REPOSITORY = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")
DATE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\Z")
MAX_RESPONSE = 24 * 1024 * 1024


class Unavailable(Exception):
    """Safe diagnostic; never include transport bodies or credentials."""


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Board:
    def __init__(self, origin, slug, token):
        self.origin = origin
        self.slug = slug
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
        self.headers = {"X-Hermes-Session-Token": token, "Content-Type": "application/json"}

    def request(self, path, body=None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(
            f"{self.origin}/api/plugins/kanban/{path}?board={self.slug}", data=data, headers=self.headers
        )
        try:
            with self.opener.open(req, timeout=7) as response:
                raw = response.read(MAX_RESPONSE + 1)
            if len(raw) > MAX_RESPONSE:
                raise Unavailable("Kanban response exceeded the size limit")
            result = json.loads(raw)
            if isinstance(result, dict):
                return result
        except (OSError, ValueError):
            pass
        raise Unavailable("Kanban request failed; check the dashboard, token, and board")


def linked_item(task):
    body = task.get("body")
    if not isinstance(body, str) or task.get("status") == "archived":
        return None
    match = LINK.fullmatch("\n".join(body.split("\n", 2)[:2]))
    if not match:
        return None
    url, owner, repo, kind, number, item = match.groups()
    if owner in {".", ".."} or repo in {".", ".."} or max(int(number), int(item)) > sys.maxsize:
        return None
    return url, f"/repos/{owner}/{repo}/issues/{number}", kind, int(number), int(item)


def revision(value):
    if not isinstance(value, str) or not DATE.fullmatch(value):
        return None
    try:
        dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
        return value
    except ValueError:
        return None


def github_read(link):
    url, path, kind, number, item = link
    try:
        env = {key: os.environ[key] for key in ("PATH", "HOME", "GH_CONFIG_DIR") if key in os.environ}
        env["GH_PROMPT_DISABLED"] = "1"
        response = subprocess.run(
            ["gh", "api", "--hostname", "github.com", "--method", "GET", "--include", path],
            capture_output=True, timeout=10, check=False, env=env,
        )
        # gh uses CRLF at the header/body boundary and keeps the HTTP status on
        # stdout even on an HTTP error. Transport/setup errors have no status.
        raw = response.stdout.replace(b"\r\n", b"\n", 1)
        status = re.match(rb"HTTP/[0-9.]+ ([0-9]{3})(?:[ \r\n]|$)", raw)
        if len(raw) > MAX_RESPONSE or not status:
            raise Unavailable("GitHub read failed")
        code = int(status[1])
        if code in (404, 410):
            return MISSING, None
        if response.returncode or code != 200:
            raise Unavailable("GitHub read failed")
        # Header lines from gh may use CRLF or LF depending on its version.
        _, payload = re.split(rb"\r?\n\r?\n", raw, maxsplit=1)
        row = json.loads(payload)
        if not isinstance(row, dict):
            raise Unavailable("GitHub response did not match the linked item")
        pull = row.get("pull_request")
        state = row.get("state")
        updated = revision(row.get("updated_at"))
        if (type(row.get("id")) is not int or row["id"] != item
                or type(row.get("number")) is not int or row["number"] != number
                or row.get("html_url") != url or isinstance(pull, dict) != (kind == "pull")
                or state not in ("open", "closed") or not updated):
            raise Unavailable("GitHub response did not match the linked item")
        if state == "closed" and isinstance(pull, dict) and revision(pull.get("merged_at")):
            state = "merged"
        return state, updated
    except (OSError, ValueError, subprocess.TimeoutExpired):
        raise Unavailable("GitHub read failed") from None


def report(link, observed):
    url, _, _, _, item = link
    state, updated = observed
    stamp = f"\nGitHub updated: {updated}" if updated else ""
    return f"GitHub source: {state}\nSource: {url}\nGitHub item ID: {item}{stamp}"


def previous_reports(link, comments):
    for comment in reversed(comments):
        if not isinstance(comment, dict) or comment.get("author") != AUTHOR:
            continue
        body = comment.get("body")
        if not isinstance(body, str):
            continue
        if body == report(link, (MISSING, None)):
            yield MISSING, None
        else:
            first, _, last = body.partition("\nGitHub updated: ")
            state = first.split("\n", 1)[0].removeprefix("GitHub source: ")
            if state in ("open", "closed", "merged") and revision(last) and body == report(link, (state, last)):
                yield state, last


def allowed_repositories():
    raw = os.environ.get("HERM_TASK_SOURCE_REPOS", "")
    entries = raw.split(",")
    if any(not REPOSITORY.fullmatch(entry) or any(part in (".", "..") for part in entry.split("/"))
           for entry in entries):
        raise Unavailable("Set an explicit comma-separated GitHub repository allowlist")
    return {entry.lower() for entry in entries}


def check_board(board, read_source=github_read, window=135):
    repositories = allowed_repositories()
    started = time.monotonic()
    inventory = board.request("board")
    columns = inventory.get("columns")
    if not isinstance(columns, list) or any(
        not isinstance(col, dict) or not isinstance(col.get("tasks"), list) for col in columns
    ):
        raise Unavailable("Kanban did not return a readable board")
    candidates = {}
    for column in columns:
        for task in column["tasks"]:
            if not isinstance(task, dict):
                continue
            task_id = task.get("id")
            if (isinstance(task_id, str) and TASK_ID.fullmatch(task_id) and (link := linked_item(task))
                    and "/".join(link[1].split("/")[2:4]).lower() in repositories):
                candidates[task_id] = link
    # Rotate the start so a slow board isn't always checked in the same order.
    # No second store of the source/task state: notes are the durable cursor per item.
    slot = int(time.time()) // 900
    order = sorted(candidates)
    if order:
        start = slot % len(order)
        order = order[start:] + order[:start]
    checked = changed = failed = 0
    observed_by_link = {}
    for task_id in order:
        if time.monotonic() - started >= window:
            break
        link = candidates[task_id]
        path = f"tasks/{task_id}"
        try:
            initial = board.request(path)
            initial_task, initial_comments = initial.get("task"), initial.get("comments")
            if (not isinstance(initial_task, dict) or initial_task.get("id") != task_id
                    or not isinstance(initial_comments, list)):
                raise Unavailable("Kanban did not confirm the linked task")
            if linked_item(initial_task) != link:
                continue
            if link not in observed_by_link:
                try:
                    observed_by_link[link] = read_source(link)
                except Unavailable:
                    observed_by_link[link] = None
            observed = observed_by_link[link]
            if observed is None:
                failed += 1
                continue
            # Re-read the exact card on this board after the external GET. A
            # removed, relinked or archived card must not receive the note.
            detail = board.request(path)
            task, comments = detail.get("task"), detail.get("comments")
            if not isinstance(task, dict) or task.get("id") != task_id or not isinstance(comments, list):
                raise Unavailable("Kanban did not confirm the linked task")
            if linked_item(task) != link:
                continue
            checked += 1
            past = list(previous_reports(link, comments))
            if past and past[0] == observed:
                continue
            if observed[1] and any(date and date > observed[1] for _, date in past):
                continue
            note = report(link, observed)
            previous_count = sum(
                isinstance(c, dict) and c.get("author") == AUTHOR and c.get("body") == note for c in comments
            )
            try:
                posted = board.request(f"{path}/comments", {"author": AUTHOR, "body": note})
                if posted.get("ok") is not True:
                    raise Unavailable("Kanban did not acknowledge the sync note")
            except Unavailable:
                # A lost response is uncertain. Read back before any later retry.
                pass
            receipt = board.request(path)
            confirmed, read_comments = receipt.get("task"), receipt.get("comments")
            if (not isinstance(confirmed, dict) or confirmed.get("id") != task_id
                    or linked_item(confirmed) != link or not isinstance(read_comments, list)):
                raise Unavailable("Kanban did not confirm the linked task")
            if sum(
                isinstance(c, dict) and c.get("author") == AUTHOR and c.get("body") == note
                for c in read_comments
            ) <= previous_count:
                raise Unavailable("Kanban did not confirm the sync note")
            changed += 1
        except Unavailable:
            failed += 1
    return checked, changed, failed, len(order)


def main():
    allowed_repositories()
    board = os.environ.get("HERM_TASK_SOURCE_BOARD", "")
    origin = os.environ.get("HERM_TASK_SOURCE_DASHBOARD", "")
    token = os.environ.get("HERMES_DASHBOARD_SESSION_TOKEN", "")
    if not BOARD.fullmatch(board) or not re.fullmatch(r"http://127\.0\.0\.1:[0-9]{1,5}", origin) or not token:
        raise Unavailable("Set an explicit board, a loopback dashboard URL, and its session token")
    if token.startswith("file:"):
        try:
            token = Path(token[5:]).expanduser().read_text().strip()
        except OSError:
            raise Unavailable("Could not read the configured dashboard session token") from None
    if not token.isascii() or not token or any(c.isspace() for c in token):
        raise Unavailable("The dashboard session token is not usable")
    home = Path(os.environ.get("HERMES_HOME") or Path.home() / ".hermes")
    lock_key = hashlib.sha256(f"{origin}/{board}".encode()).hexdigest()[:16]
    with (home / f".herm-source-watch-{lock_key}.lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        checked, changed, failed, total = check_board(Board(origin, board, token))
    if changed or failed or checked != total:
        print(f"GitHub source sync: {checked}/{total} checked, {changed} recorded, {failed} unavailable")
    return int(failed > 0)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Unavailable as exc:
        print(f"GitHub source sync unavailable: {exc}", file=sys.stderr)
        sys.exit(1)
