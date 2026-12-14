import json
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace

from design import register


class Host:
    def __init__(self, folder):
        self.state = SimpleNamespace(data_dir=folder)
        self.tools, self.rpc, self.events = {}, {}, []
        register(self)

    def register_tool(self, name, handler, **options):
        self.tools[name] = handler

    def register_rpc(self, name, handler):
        self.rpc[name.removeprefix("design.")] = handler

    def emit_to_session(self, session, name, payload):
        self.events.append(dict(session_id=session, type="plugin.herm." + name, payload=payload))

    def call(self, method, params, session="chat"):
        if method in self.tools:
            return json.loads(self.tools[method](params, session_id=session))
        return self.rpc[method.removeprefix("plugin.herm.")](params, session_id=session)


board = dict(id="intro", kind="board", text="Intro", width=800, height=600)
title = dict(id="title", board="intro", kind="text", text="Welcome")


class DesignTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.host = Host(folder.name)

    def apply(self, rev, *changes):
        return self.host.call("herm_design_apply", dict(revision=rev, changes=list(changes)))

    def test_session_and_reopen(self):
        self.assertIn("error", self.host.call("herm_design_read", {}, None))
        self.assertEqual(self.apply(0, board, title), {"revision": 1, "schema": "herm.design.v1"})
        self.assertEqual(self.host.events[0]["session_id"], "chat")
        self.assertEqual(self.host.call("read", {}, "other")["nodes"], [])
        self.assertEqual(self.host.call("read", {"since": 1}), {"revision": 1})
        reopened = Host(self.host.state.data_dir)
        self.assertEqual(reopened.call("read", {})["nodes"][1]["text"], "Welcome")

    def test_atomic_validation(self):
        for invalid in [dict(title, board="missing"), dict(title, fill="url(x)"),
                        dict(title, x=float("inf")), dict(title, size=False), dict(title, kind="script")]:
            self.assertIn("error", self.apply(0, board, invalid))
        self.assertEqual(self.host.call("read", {})["nodes"], [])
        self.assertEqual(self.host.events, [])

    def test_user_edit_and_conflict(self):
        self.apply(0, board, title)
        self.host.call("apply", dict(revision=1, changes=[dict(id="title", text="User")]))
        self.assertIn("error", self.apply(1, title))
        self.assertIn("error", self.apply(2, dict(id="intro", remove=True)))
        self.apply(2, dict(id="title", x=20))
        self.assertEqual(self.host.call("herm_design_read", {})["nodes"][1]["text"], "User")
        self.apply(3, dict(id="title", remove=True), dict(id="intro", remove=True))
        self.assertEqual(self.host.call("read", {})["nodes"], [])

    def test_history_is_revision_checked_and_stops_at_agent_edits(self):
        call = self.host.call
        self.apply(0, board)
        call("apply", dict(revision=1, changes=[title]))
        self.assertFalse(call("read", {}, "other")["canUndo"])
        self.assertIn("error", call("apply", dict(revision=1, history="undo")))
        self.assertIn("error", call("herm_design_apply", dict(revision=2, history="undo")))
        call("apply", dict(revision=2, history="undo"))
        self.assertEqual(len(call("read", {})["nodes"]), 1)
        self.assertTrue(call("read", {})["canRedo"])
        call("apply", dict(revision=3, history="redo"))
        self.assertEqual(len(call("read", {})["nodes"]), 2)
        call("apply", dict(revision=4, history="undo"))
        call("apply", dict(revision=5, changes=[dict(id="intro", x=5)]))
        self.assertFalse(call("read", {})["canRedo"])
        self.assertTrue(call("read", {})["canUndo"])
        self.apply(6, title)
        self.assertFalse(call("read", {})["canUndo"])
        self.assertEqual(call("read", {})["revision"], 7)

    def test_manual_history_limit_and_reopen(self):
        self.apply(0, board)
        for rev in range(1, 24):
            self.host.call("apply", dict(revision=rev, changes=[dict(id="intro", x=rev)]))
        reopened = Host(self.host.state.data_dir)
        for rev in range(24, 44):
            reopened.call("apply", dict(revision=rev, history="undo"))
        scene = reopened.call("read", {})
        self.assertFalse(scene["canUndo"])
        self.assertEqual(scene["nodes"][0]["x"], 3)
        self.assertTrue(scene["canRedo"])

    def test_concurrent_edits(self):
        self.apply(0, board)
        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(lambda x: self.apply(1, dict(id="intro", x=x)), [3, 5]))
        self.assertEqual(sum("error" in result for result in results), 1)
        self.assertEqual(len(self.host.events), 2)


if __name__ == "__main__":
    unittest.main()
