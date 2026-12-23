"""Tests des fonctions médiathèque de la console (historique, correspondances, planification)."""
import json
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.core import console_plex as P  # noqa: E402


class _Db:
    def __init__(self):
        self.conn = sqlite3.connect(":memory:", check_same_thread=False)
        self.conn.row_factory = sqlite3.Row

    def _conn(self):
        return self.conn


def _userdb():
    db = _Db()
    db.conn.executescript("""
        CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT, display_name TEXT, avatar_color TEXT);
        CREATE TABLE watch_history (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER, media_type TEXT,
            file_path TEXT, title TEXT, year INTEGER, tmdb_id INTEGER, poster_path TEXT, series_title TEXT,
            season INTEGER, episode INTEGER, duration_total INTEGER, completed INTEGER, watched_at INTEGER,
            source TEXT DEFAULT 'play');
        INSERT INTO users VALUES (1, 'alice', 'Alice', '#fff'), (2, 'bob', '', '#000');
    """)
    now = int(time.time())
    rows = [
        (1, "movie", r"D:\Films\Grease.mkv", "Grease", 1978, 3600, 1, now - 60, "play"),
        (2, "episode", r"F:\Series\Lost\S01E01.mkv", "Pilote", 0, 2400, 0, now - 120, "play"),
        (1, "movie", r"X:\Prive\secret.mkv", "Secret", 0, 1200, 1, now - 30, "play"),
        (1, "movie", r"D:\Films\Vieux.mkv", "Vieux", 0, 1200, 1, now - 90 * 86400, "play"),
        (1, "movie", r"D:\Films\Manuel.mkv", "Manuel", 0, 1200, 1, now - 10, "manual"),
    ]
    db.conn.executemany(
        "INSERT INTO watch_history (user_id, media_type, file_path, title, year, duration_total, completed,"
        " watched_at, source, series_title, season, episode, poster_path, tmdb_id) VALUES (?,?,?,?,?,?,?,?,?,'',0,0,'',0)",
        rows)
    return db


class WatchHistoryTest(unittest.TestCase):
    def test_lists_recent_plays_and_hides_private_library(self):
        db = _userdb()
        with mock.patch.object(P, "_private_roots", return_value=[r"X:\Prive"]):
            data = P.watch_history({"get_user_db": lambda: db}, days=30)
        titles = [row["title"] for row in data["items"]]
        self.assertEqual(titles, ["Grease", "Pilote"])          # récent d'abord, ni privé, ni ancien, ni manuel
        self.assertEqual(data["total"], 2)
        self.assertEqual(data["items"][1]["user"], "bob")        # nom affiché vide → identifiant
        self.assertEqual(data["items"][1]["kind"], "episode")
        self.assertEqual(data["hours"], round((3600 + 2400) / 3600, 1))
        self.assertNotIn("Secret", json.dumps(data))

    def test_bounds_parameters(self):
        db = _userdb()
        with mock.patch.object(P, "_private_roots", return_value=[]):
            self.assertEqual(P.watch_history({"get_user_db": lambda: db}, days=9999)["days"], 365)
            self.assertEqual(len(P.watch_history({"get_user_db": lambda: db}, days=1, limit=1)["items"]), 1)


class MatchTest(unittest.TestCase):
    def setUp(self):
        self.db = _Db()
        self.db.conn.executescript("""
            CREATE TABLE movies (file_path TEXT, title TEXT, year INTEGER, tmdb_id INTEGER, poster_path TEXT);
            CREATE TABLE tv_shows (show_key TEXT, name TEXT, show_name TEXT, first_air_date TEXT, tmdb_id INTEGER, poster_path TEXT);
            INSERT INTO movies VALUES ('D:\\Films\\Alien.1979.mkv', 'Alien', 1979, 348, '/a.jpg');
            INSERT INTO movies VALUES ('X:\\Prive\\Alien.mkv', 'Alien prive', 0, 0, '');
            INSERT INTO tv_shows VALUES ('alien-show', 'Alien Nation', 'Alien Nation', '1989-09-18', 1, '');
        """)

    def test_search_movies_and_series_without_private(self):
        with mock.patch.object(P, "_private_roots", return_value=[r"X:\Prive"]):
            items = P.match_search({"get_cache": lambda: self.db}, "alien")["items"]
        self.assertEqual([(i["kind"], i["title"]) for i in items], [("movie", "Alien"), ("series", "Alien Nation")])
        self.assertEqual(items[1]["year"], 1989)
        self.assertEqual(P.match_search({"get_cache": lambda: self.db}, "  ")["items"], [])

    def test_apply_refuses_private_and_bad_kind(self):
        calls = []
        state = {"_apply_fix_match": lambda *a: calls.append(a) or {"ok": True}}
        with mock.patch.object(P, "_private_roots", return_value=[r"X:\Prive"]):
            with self.assertRaises(ValueError):
                P.match_apply(state, {"kind": "movie", "key": r"X:\Prive\Alien.mkv", "tmdb_id": 1})
            with self.assertRaises(ValueError):
                P.match_apply(state, {"kind": "music", "key": "x", "tmdb_id": 1})
            self.assertEqual(P.match_apply(state, {"kind": "movie", "key": r"D:\Films\Alien.1979.mkv", "tmdb_id": "348"}), {"ok": True})
        self.assertEqual(calls, [("movie", r"D:\Films\Alien.1979.mkv", 348)])

    def test_candidates_use_tv_for_series(self):
        seen = []
        state = {"_tmdb_candidates": lambda q, t: seen.append((q, t)) or [{"tmdb_id": 1}]}
        self.assertEqual(P.match_candidates(state, "Lost", "series"), {"results": [{"tmdb_id": 1}]})
        self.assertEqual(seen, [("Lost", "tv")])


class _Journal:
    def __init__(self):
        self.rows = []

    def record(self, tag, message):
        self.rows.append((tag, message))


class _Management:
    def __init__(self):
        self.scans = []

    def scan(self, kind):
        self.scans.append(kind)


class SchedulerTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.console = mock.Mock()
        self.console.state = {"BASE": self.tmp.name, "_HK_INTERVAL": 6 * 3600}
        self.console.journal = _Journal()
        self.console.management = _Management()
        self.console.closed = threading.Event()
        self.scheduler = P.Scheduler(self.console)

    def tearDown(self):
        self.tmp.cleanup()

    def _wait(self, task):
        worker = self.scheduler.running.get(task)
        if worker:
            worker.join(5)

    def test_update_validates_and_delays_first_scan(self):
        with self.assertRaises(ValueError):
            self.scheduler.update({"scan_hours": 5})
        status = self.scheduler.update({"scan_hours": 6})
        self.assertEqual(status["scan_hours"], 6)
        self.scheduler.tick()                       # vient d'être réglée : pas d'analyse immédiate
        self.assertEqual(self.console.management.scans, [])
        self.scheduler.tick(now=time.time() + 6 * 3600 + 1)
        self._wait("scan")
        self.assertEqual(self.console.management.scans, ["all"])
        scan = next(t for t in self.scheduler.status()["tasks"] if t["id"] == "scan")
        self.assertTrue(scan["ok"])
        self.assertEqual(scan["when"], "Toutes les 6 h")

    def test_disabled_never_scans(self):
        self.scheduler.update({"scan_hours": 0})
        self.scheduler.tick(now=time.time() + 10 ** 7)
        self.assertEqual(self.console.management.scans, [])

    def test_run_reports_failures(self):
        self.console.state["_housekeeping"] = lambda dry: {"ok": False, "error": "disque plein"}
        self.scheduler.run("housekeeping")
        self._wait("housekeeping")
        row = next(t for t in self.scheduler.status()["tasks"] if t["id"] == "housekeeping")
        self.assertFalse(row["ok"])
        self.assertIn("disque plein", row["error"])
        with self.assertRaises(ValueError):
            self.scheduler.run("format-c")

    def test_status_lists_all_tasks(self):
        ids = [t["id"] for t in self.scheduler.status()["tasks"]]
        self.assertEqual(ids, ["scan", "housekeeping", "weekly", "monthly", "hls"])


if __name__ == "__main__":
    unittest.main()
