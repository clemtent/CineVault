"""Révisions transactionnelles des catalogues : aucune analyse de fichiers par client.

Les déclencheurs SQLite suivent les vrais ajouts/modifications/suppressions. Le
client ne recharge que les domaines modifiés ; une vérification coûte quelques
lectures d'entiers, même avec une grande bibliothèque.
"""
from contextlib import closing
from pathlib import Path
import sqlite3
import threading
import time
import uuid

_lock = threading.RLock()
_manual = {}
_epoch = uuid.uuid4().hex
_tables = {
    "movies.db": {"movies": "movies", "tv_shows": "series", "episodes": "series"},
    "music.db": {"tracks": "music", "track_artists": "music", "track_albums": "music",
                 "videos": "clips", "music_liked": "music", "playlists": "music", "playlist_items": "music"},
    "users.db": {"user_favorites": "favorites", "user_watched": "progress", "user_progress": "progress"},
    "youtube_watch.sqlite": {"videos": "youtube", "channels": "youtube", "settings": "youtube"},
}


def bump(domain):
    with _lock:
        _manual[domain] = _manual.get(domain, 0) + 1


class Revisions:
    def __init__(self, folder):
        self.folder = Path(folder)
        self.installed = set()
        self.last_values = {}
        self.last_install = 0
        try:
            self.install()
        except sqlite3.OperationalError:
            self.last_install = time.monotonic()

    def install(self):
        for name, tables in _tables.items():
            path = self.folder/name
            if name in self.installed or not path.is_file():
                continue
            with closing(sqlite3.connect(path, timeout=.3)) as conn, conn:
                existing = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                conn.execute("CREATE TABLE IF NOT EXISTS cv_library_revision(domain TEXT PRIMARY KEY,revision INTEGER NOT NULL DEFAULT 0)")
                for table, domain in tables.items():
                    if table not in existing:
                        continue
                    conn.execute("INSERT OR IGNORE INTO cv_library_revision VALUES(?,0)", (domain,))
                    for action in ("INSERT", "UPDATE", "DELETE"):
                        # Identifiants internes constants, jamais fournis par une requête.
                        conn.execute(f"""CREATE TRIGGER IF NOT EXISTS cv_rev_{table}_{action.lower()}
                            AFTER {action} ON {table} BEGIN
                            UPDATE cv_library_revision SET revision=revision+1 WHERE domain='{domain}'; END""")
                self.installed.add(name)
        self.last_install = time.monotonic()

    def snapshot(self):
        with _lock:
            if len(self.installed) < len(_tables) and time.monotonic()-self.last_install > 30:
                try:
                    self.install()
                except sqlite3.OperationalError:
                    self.last_install = time.monotonic()
            values = dict(_manual)
            for name in self.installed:
                uri = (self.folder/name).resolve().as_uri() + "?mode=ro"
                try:
                    with closing(sqlite3.connect(uri, uri=True, timeout=.1)) as conn:
                        self.last_values[name] = list(conn.execute("SELECT domain,revision FROM cv_library_revision"))
                except sqlite3.OperationalError:
                    pass  # Conserver la dernière révision lors d'une maintenance ponctuelle.
                for domain, revision in self.last_values.get(name, []):
                    values[domain] = values.get(domain, 0) + revision
            return {domain: _epoch+":"+str(revision) for domain, revision in values.items()}


def register(app, get_user, folder):
    from flask import jsonify
    revisions = Revisions(folder)

    @app.route("/api/library/changes")
    def library_changes():
        if not get_user():
            return jsonify({"error": "Connexion requise"}), 401
        response = jsonify({"revisions": revisions.snapshot()})
        response.headers["Cache-Control"] = "no-store"
        return response
    return revisions
