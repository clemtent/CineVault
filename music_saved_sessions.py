"""Noms, file musicale et reprise privée par compte."""

import json
import math
import re
import sqlite3
import time
from contextlib import closing

from flask import jsonify, request


MAX_TRACKS = 2500
MAX_SESSIONS = 40
_TRACK_ID = re.compile(r"[A-Za-z0-9_-]{1,160}\Z")
_TABLE = """CREATE TABLE IF NOT EXISTS music_saved_sessions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL,
    name TEXT NOT NULL,
    track_ids TEXT NOT NULL,
    track_index INTEGER NOT NULL,
    position REAL NOT NULL,
    shuffle INTEGER NOT NULL,
    repeat_mode INTEGER NOT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    updated_at INTEGER NOT NULL
)"""


def _payload(data):
    if not isinstance(data, dict):
        return None
    name, ids = data.get("name"), data.get("track_ids")
    index, position = data.get("track_index"), data.get("position")
    shuffle, repeat = data.get("shuffle", False), data.get("repeat", 0)
    if (not isinstance(name, str) or not 0 < len(name.strip()) <= 80 or
            not isinstance(ids, list) or not 0 < len(ids) <= MAX_TRACKS or
            any(not isinstance(track, str) or not _TRACK_ID.fullmatch(track) for track in ids) or
            type(index) is not int or not 0 <= index < len(ids) or
            type(position) not in {int, float} or not 0 <= position <= 7 * 86400 or
            not math.isfinite(position) or not isinstance(shuffle, bool) or
            type(repeat) is not int or repeat not in (0, 1, 2)):
        return None
    return name.strip(), json.dumps(ids, separators=(",", ":")), index, round(position, 3), shuffle, repeat


def _summary(row):
    return dict(id=row["id"], name=row["name"], count=len(json.loads(row["track_ids"])),
                position=row["position"], track_index=row["track_index"],
                version=row["version"], updated_at=row["updated_at"])


def _resume(row, resolve_tracks):
    ids = json.loads(row["track_ids"])
    found = resolve_tracks(ids)
    original_index = row["track_index"]
    available = [(index, found[track_id]) for index, track_id in enumerate(ids) if track_id in found]
    index = next((i for i, (original, _) in enumerate(available) if original >= original_index), len(available) - 1)
    position = 0
    if index >= 0 and available[index][0] == original_index:
        duration = available[index][1].get("duration") or 0
        position = row["position"] if not duration or row["position"] < duration else 0
    return dict(tracks=[track for _, track in available], track_index=index, position=position,
                missing=len(ids) - len(available), shuffle=bool(row["shuffle"]), repeat=row["repeat_mode"])


def register_music_saved_sessions(app, get_user, db_path, resolve_tracks):
    base = "/api/music/saved-sessions"

    def response(payload, status=200):
        return jsonify(payload), status, {"Cache-Control": "private, no-store"}

    @app.route(base, methods=["GET", "POST"])
    @app.route(base + "/<int:session_id>", methods=["GET", "PATCH", "DELETE"])
    def music_saved_sessions(session_id=None):
        user = get_user()
        if not user:
            return response({"error": "auth"}, 401)
        uid = user["id"]
        method = request.method
        if method in {"POST", "PATCH"}:
            data = request.get_json(silent=True)
            payload = _payload(data)
            if payload is None:
                return response({"error": "invalid_session"}, 400)
        if method in {"PATCH", "DELETE"}:
            version = data.get("version") if method == "PATCH" else request.args.get("version", type=int)
            if type(version) is not int or version < 1:
                return response({"error": "invalid_version"}, 400)
        try:
            with closing(sqlite3.connect(db_path, timeout=3)) as db, db:
                db.row_factory = sqlite3.Row
                db.execute(_TABLE)
                if method != "GET":
                    db.execute("BEGIN IMMEDIATE")
                if session_id is None:
                    if method == "GET":
                        rows = db.execute("SELECT * FROM music_saved_sessions WHERE user_id=? ORDER BY updated_at DESC,id DESC", (uid,))
                        return response({"sessions": [_summary(row) for row in rows]})
                    count = db.execute("SELECT count(*) FROM music_saved_sessions WHERE user_id=?", (uid,)).fetchone()[0]
                    if count >= MAX_SESSIONS:
                        return response({"error": "session_limit"}, 409)
                    session_id = db.execute("""INSERT INTO music_saved_sessions
                        (user_id,name,track_ids,track_index,position,shuffle,repeat_mode,updated_at)
                        VALUES (?,?,?,?,?,?,?,?)""", (uid, *payload, time.time_ns() // 1_000_000)).lastrowid
                row = db.execute("SELECT * FROM music_saved_sessions WHERE user_id=? AND id=?", (uid, session_id)).fetchone()
                if row is None:
                    return response({"error": "not_found"}, 404)
                if method in {"PATCH", "DELETE"} and row["version"] != version:
                    return response({"error": "session_changed"}, 409)
                if method == "DELETE":
                    db.execute("DELETE FROM music_saved_sessions WHERE user_id=? AND id=?", (uid, session_id))
                    return response({"ok": True})
                if method == "PATCH":
                    db.execute("""UPDATE music_saved_sessions SET name=?,track_ids=?,track_index=?,position=?,
                        shuffle=?,repeat_mode=?,updated_at=?,version=version+1 WHERE user_id=? AND id=?""",
                        (*payload, time.time_ns() // 1_000_000, uid, session_id))
                    row = db.execute("SELECT * FROM music_saved_sessions WHERE user_id=? AND id=?", (uid, session_id)).fetchone()
            output = _summary(row)
            if method == "GET":
                output.update(_resume(row, resolve_tracks))
            return response(output, 201 if method == "POST" else 200)
        except sqlite3.OperationalError:
            return response({"error": "session_store_unavailable"}, 503)
