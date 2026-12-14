"""Session-scoped Design tools and inspector RPCs."""
import json
import re
import sqlite3
import zlib
from contextlib import closing
from pathlib import Path

FIELDS = {
    "id": {"type": "string", "description": "Stable ID, e.g. cover or cover-title"},
    "kind": {"type": "string", "enum": ["board", "text", "rect", "ellipse"]},
    "board": {"type": "string", "description": "Parent board ID for layers"},
    "x": {"type": "number"}, "y": {"type": "number"},
    "width": {"type": "number"}, "height": {"type": "number"},
    "fill": {"type": "string", "description": "#RRGGBB"},
    "text": {"type": "string", "description": "Board title or text, newline for explicit breaks"},
    "size": {"type": "number", "description": "Font size in pixels"},
    "font": {"type": "string", "enum": ["serif", "sans-serif", "monospace"]},
    "bold": {"type": "boolean"},
    "radius": {"type": "number"},
    "remove": {"type": "boolean"},
}
APPLY = {
    "revision": {"type": "integer", "minimum": 0},
    "changes": {"type": "array", "minItems": 1, "maxItems": 80,
                "items": {"type": "object", "required": ["id"], "properties": FIELDS,
                          "additionalProperties": False}},
}


def check(condition, message):
    if not condition:
        raise ValueError(message)


def identifier(value):
    return isinstance(value, str) and re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", value)


def update(nodes, patch):
    check(isinstance(patch, dict) and patch.keys() <= FIELDS.keys(), "Invalid change fields")
    key = patch.get("id")
    check(identifier(key), "Use 1–64 letters, digits, underscores or hyphens for IDs")
    old = nodes.get(key, {})
    if "remove" in patch:
        check(patch["remove"] is True and len(patch) == 2 and old, "Remove with id and remove:true")
        check(not any(n.get("board") == key for n in nodes.values()), "Remove child layers first")
        del nodes[key]
        return

    kind = patch.get("kind", old.get("kind"))
    check(kind in FIELDS["kind"]["enum"] and kind == old.get("kind", kind), "Missing or changed kind")
    allowed = {"id", "kind", "x", "y", "fill"}
    allowed |= {"text"} if kind == "board" else {"board"}
    allowed |= {"text", "font", "size", "bold"} if kind == "text" else {"width", "height"}
    if kind == "rect":
        allowed.add("radius")
    check(patch.keys() <= allowed, f"Allowed {kind} fields: {', '.join(sorted(allowed))}")
    node = {"x": 0, "y": 0, "fill": "#ffffff" if kind == "board" else "#222222", **old, **patch}
    if kind != "board":
        parent = node.get("board")
        check(identifier(parent) and nodes.get(parent, {}).get("kind") == "board", "Missing board")
    for field, low, high in [("x", -50000, 50000), ("y", -50000, 50000),
                             ("width", 1, 8192), ("height", 1, 8192),
                             ("size", 4, 512), ("radius", 0, 4096)]:
        if field in node or (kind != "text" and field in ("width", "height")):
            n = node.get(field)
            check(type(n) in (float, int) and low <= n <= high, f"{field} must be {low}…{high}")
    check(isinstance(node["fill"], str) and re.fullmatch("#[0-9a-fA-F]{6}", node["fill"]), "Use #RRGGBB")
    check(node.get("font", "serif") in FIELDS["font"]["enum"], "Invalid font")
    check(type(node.get("bold", False)) is bool, "Invalid bold")
    if kind in ("text", "board"):
        value = node.get("text")
        check(isinstance(value, str) and value.strip() and len(value) <= (100 if kind == "board" else 4096),
              "Supply text (up to 100 characters for titles or 4096 for layers)")
    nodes[key] = node


def revise(db, chat, rev, raw, params, agent):
    direction = params.get("history")
    if direction is not None:
        check(not agent and direction in ("undo", "redo") and "changes" not in params, "Invalid history action")
        row = db.execute("SELECT rev, scene FROM history WHERE chat=? AND direction=? ORDER BY rev DESC LIMIT 1",
                         (chat, direction)).fetchone()
        check(row, "History unavailable")
        updated = zlib.decompress(row[1]).decode()
        db.execute("DELETE FROM history WHERE chat=? AND rev=?", (chat, row[0]))
    else:
        changes = params.get("changes")
        check(isinstance(changes, list) and 1 <= len(changes) <= 80, "Supply 1–80 changes")
        nodes = json.loads(raw)
        for patch in changes:
            update(nodes, patch)
        updated = json.dumps(nodes, allow_nan=False)
        check(len(nodes) <= 1000 and len(updated) <= 500000, "Design exceeds scene limit")
        if agent:
            db.execute("DELETE FROM history WHERE chat=?", (chat,))
            return updated
        db.execute("DELETE FROM history WHERE chat=? AND direction='redo'", (chat,))
    target = "redo" if direction == "undo" else "undo"
    db.execute("INSERT INTO history VALUES (?,?,?,?)", (chat, rev, target, zlib.compress(raw.encode())))
    db.execute("DELETE FROM history WHERE chat=? AND rev NOT IN "
               "(SELECT rev FROM history WHERE chat=? ORDER BY rev DESC LIMIT 20)", (chat, chat))
    return updated


def register(ctx):
    def transact(params, *, session_id, write=False, agent=False, **kwargs):
        check(isinstance(session_id, str) and session_id.strip(), "Open a chat first")
        folder = Path(ctx.state.data_dir)
        folder.mkdir(parents=True, exist_ok=True)
        with closing(sqlite3.connect(folder / "design.sqlite")) as db, db:
            db.execute("CREATE TABLE IF NOT EXISTS scenes (chat TEXT PRIMARY KEY, rev INTEGER, scene TEXT)")
            db.execute("CREATE TABLE IF NOT EXISTS history (chat TEXT, rev INTEGER, direction TEXT, "
                       "scene BLOB, PRIMARY KEY(chat, rev))")
            db.execute("BEGIN IMMEDIATE" if write else "BEGIN")
            row = db.execute("SELECT rev, scene FROM scenes WHERE chat=?", (session_id,)).fetchone()
            rev, raw = row or (0, "{}")
            if not write:
                if type(params.get("since")) is int and params["since"] == rev:
                    return {"revision": rev}
                stack = {r[0] for r in db.execute("SELECT DISTINCT direction FROM history WHERE chat=?", (session_id,))}
                return {"revision": rev, "nodes": list(json.loads(raw).values()),
                        "canUndo": "undo" in stack, "canRedo": "redo" in stack}
            if type(params.get("revision")) is not int or params["revision"] != rev:
                return {"revision": rev, "error": "Canvas changed. Read again before editing."}
            raw = revise(db, session_id, rev, raw, params, agent)
            db.execute("INSERT OR REPLACE INTO scenes VALUES (?,?,?)", (session_id, rev + 1, raw))
        result = {"schema": "herm.design.v1", "revision": rev + 1}
        try:
            ctx.emit_to_session(session_id, "design.changed", result)
        except Exception:
            # Already committed. Mounted panes also reconcile by revision.
            result["warning"] = "Saved. Live notification unavailable."
        return result

    def apply(params, *, session_id, agent=False, **kwargs):
        return transact(params, session_id=session_id, write=True, agent=agent)

    def tool(handler):
        def run(args, **context):
            try:
                return json.dumps(handler(args, session_id=context.get("session_id"), agent=True))
            except ValueError as exc:
                return json.dumps({"error": str(exc)})
            except (OSError, sqlite3.Error):
                return json.dumps({"error": "Design storage unavailable"})
        return run

    for name, handler, fields, description in [
        ("read", transact, {}, "Read this chat's Design canvas before editing. Returns revision and nodes."),
        ("apply", apply, APPLY, "Build editable artboards in Design. Start with herm_design_read. Publish small "
         "batches as you work, using each returned revision. Create board with text title, width, height, "
         "canvas x/y. Add layers by unique id, kind and board, x/y relative to board top left. Rect and "
         "ellipse need width and height. Text uses explicit line breaks, default 32px sans-serif. Later "
         "layers paint above earlier ones. Patch only changed fields by id. Preserve user edits. On conflict "
         "read again. Delete with id and remove:true.")]:
        ctx.register_rpc("design." + name, handler)
        schema = {"name": "herm_design_" + name, "description": description,
                  "parameters": {"type": "object", "properties": fields,
                                 "required": list(fields), "additionalProperties": False}}
        ctx.register_tool(name=schema["name"], toolset="herm", schema=schema,
                          handler=tool(handler), description=description)
