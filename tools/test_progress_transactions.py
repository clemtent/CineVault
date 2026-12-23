"""Régressions SQLite de progression : bases et comptes temporaires uniquement."""
import ast
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sqlite3
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from flask import Flask, jsonify, request
from app.core import library_access, userdb

ROOT = Path(__file__).resolve().parents[1]


class ProgressTransactionsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="cv-progress-test-")
        self.path = Path(self.tmp.name) / "users.db"
        self.patcher = patch.object(userdb, "_DB_PATH", self.path)
        self.patcher.start()
        self.db = userdb.UserDB()
        with self.db._conn() as c:
            c.executemany("INSERT INTO users(id,username,display_name,password_hash) VALUES(?,?,?,?)",
                          [(i, f"fixture{i}", "Fixture", "fixture") for i in range(1, 17)])

    def tearDown(self):
        self.close_thread()
        self.doCleanups()
        self.patcher.stop()
        self.tmp.cleanup()

    def close_thread(self):
        c = getattr(self.db._local, "conn", None)
        if c is not None:
            c.close()
            self.db._local.conn = None

    def external(self):
        c = sqlite3.connect(self.path, timeout=.1)
        c.execute("PRAGMA foreign_keys=ON")
        self.addCleanup(c.close)
        return c

    def test_duplicate_account_does_not_keep_write_lock(self):
        with patch.object(self.db, "_hash_pw", return_value="fixture"):
            with self.assertRaises(ValueError):
                self.db.create_user("fixture1", "Fixture", "test")
        self.assertFalse(self.db._conn().in_transaction)
        c = self.external()
        with c:
            c.execute("UPDATE users SET display_name='Après erreur' WHERE id=2")

    def test_failed_progress_rolls_back_counter_and_releases_writer(self):
        c = self.db._conn()
        c.execute("CREATE TRIGGER reject_progress BEFORE INSERT ON user_progress "
                  "WHEN NEW.file_path='reject' BEGIN SELECT RAISE(ABORT,'fixture'); END")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.save_progress(1, "reject", 10, 600)
        self.assertFalse(c.in_transaction)
        self.assertEqual(self.db.watch_time_secs(1), 0)
        other = self.external()
        with other:
            other.execute("UPDATE users SET display_name='Libre' WHERE id=2")
        self.assertTrue(self.db.save_progress(1, "valid", 10, 600)["applied"])

    def test_history_failure_is_atomic_with_finished_and_watch_time(self):
        c = self.db._conn()
        c.execute("CREATE TRIGGER reject_history BEFORE INSERT ON watch_history "
                  "BEGIN SELECT RAISE(ABORT,'fixture'); END")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.save_progress(1, "episode", 590, 600, media_type="episode")
        self.assertFalse(c.in_transaction)
        for table in ["user_progress", "user_watched", "user_watch_time", "watch_history"]:
            self.assertEqual(c.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0], 0)
        c.execute("DROP TRIGGER reject_history")
        self.assertTrue(self.db.save_progress(1, "episode", 590, 600)["finished"])

    def test_watch_time_sql_failure_is_not_swallowed(self):
        c = self.db._conn()
        c.execute("CREATE TRIGGER reject_time BEFORE INSERT ON user_watch_time "
                  "BEGIN SELECT RAISE(ABORT,'fixture'); END")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.save_progress(1, "episode", 10, 600)
        self.assertFalse(c.in_transaction)
        self.assertEqual(self.db.get_progress(1, "episode")["position"], 0)

    def test_external_writer_wait_is_bounded_then_next_save_succeeds(self):
        c = self.external()
        c.execute("BEGIN IMMEDIATE")
        started = time.monotonic()
        with self.assertRaises(userdb.ProgressBusy):
            self.db.save_progress(1, "busy", 10, 600)
        # Marge d'ordonnancement Windows ; exclut l'ancien délai de cinq secondes.
        self.assertLess(time.monotonic() - started, 3)
        self.assertFalse(self.db._conn().in_transaction)
        self.assertEqual(self.db._conn().execute("PRAGMA busy_timeout").fetchone()[0], 5000)
        c.rollback()
        self.assertTrue(self.db.save_progress(1, "busy", 10, 600)["applied"])

    def test_abandoned_wal_snapshot_is_released_before_progress(self):
        c = self.db._conn()
        c.execute("BEGIN")
        c.execute("SELECT COUNT(*) FROM users").fetchall()
        other = self.external()
        with other:
            other.execute("UPDATE users SET display_name='Snapshot nouveau' WHERE id=2")
        self.assertTrue(self.db.save_progress(1, "episode", 15, 600)["applied"])
        self.assertFalse(c.in_transaction)

    def test_parallel_same_episode_credits_seconds_and_history_once(self):
        c = self.db._conn()
        with c:
            c.execute("INSERT INTO user_progress(user_id,file_path,position,duration,updated_at,session_id) "
                      "VALUES(1,'same',10,600,?,'fixture')", (int(time.time()) - 10,))
        barrier = threading.Barrier(16)
        def save(_):
            try:
                barrier.wait(timeout=5)
                return self.db.save_progress(1, "same", 20, 600, session_id="fixture", playing=True)
            finally:
                self.close_thread()
        with ThreadPoolExecutor(max_workers=16) as pool:
            results = list(pool.map(save, range(16)))
        self.assertTrue(all(r["applied"] for r in results))
        self.assertEqual(self.db.watch_time_secs(1), 10)
        def finish(_):
            try:
                return self.db.save_progress(1, "same", 590, 600, media_type="episode")
            finally:
                self.close_thread()
        with ThreadPoolExecutor(max_workers=16) as pool:
            list(pool.map(finish, range(16)))
        self.assertEqual(c.execute("SELECT COUNT(*) FROM watch_history WHERE user_id=1").fetchone()[0], 1)

    def test_parallel_different_members_preserve_private_progress(self):
        barrier = threading.Barrier(12)
        def watch(uid):
            try:
                barrier.wait(timeout=5)
                for position in range(5, 46, 5):
                    self.db.save_progress(uid, "shared-episode", position, 600,
                                          session_id=f"fixture-{uid}", playing=True)
                return self.db.get_progress(uid, "shared-episode")["position"]
            finally:
                self.close_thread()
        with ThreadPoolExecutor(max_workers=12) as pool:
            self.assertEqual(list(pool.map(watch, range(1, 13))), [45] * 12)
        self.assertEqual(self.db.get_progress(13, "shared-episode")["position"], 0)

    def test_stale_unknown_duration_and_other_session_guards_keep_working(self):
        self.db.save_progress(1, "episode", 200, 600, session_id="new", playing=True)
        for kw, reason in [(dict(position=10, duration=0), "no_duration_regress"),
                           (dict(position=10, duration=600, client_ts=time.time()-300), "stale"),
                           (dict(position=10, duration=600, session_id="old", playing=False), "other_session_active")]:
            result = self.db.save_progress(1, "episode", **kw)
            self.assertFalse(result["applied"])
            self.assertEqual(result["reason"], reason)
            self.assertFalse(self.db._conn().in_transaction)
        self.assertEqual(self.db.get_progress(1, "episode")["position"], 200)

    def test_request_cleanup_rolls_back_even_after_handled_error(self):
        tree = ast.parse((ROOT / "server.py").read_text(encoding="utf-8"))
        names = {"_storage_priority_end", "_progress_busy"}
        nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
        for n in nodes:
            n.decorator_list = []
        from types import SimpleNamespace
        env = {"_user_db": self.db, "jsonify": jsonify,
               "media_storage": SimpleNamespace(set_playback_priority=lambda _: None)}
        exec(compile(ast.Module(body=nodes, type_ignores=[]), "fixture-progress-http", "exec"), env)
        app = Flask("progress-fixture")
        app.teardown_request(env["_storage_priority_end"])
        app.register_error_handler(userdb.ProgressBusy, env["_progress_busy"])
        @app.route("/interrupted")
        def interrupted():
            self.db._conn().execute("UPDATE users SET display_name='Non validé' WHERE id=1")
            return jsonify(ok=False), 409
        @app.route("/busy")
        def busy():
            raise userdb.ProgressBusy("Fixture")
        client = app.test_client()
        self.assertEqual(client.get("/interrupted").status_code, 409)
        self.assertFalse(self.db._conn().in_transaction)
        r = client.get("/busy")
        self.assertEqual(r.status_code, 503)
        self.assertFalse(r.json["applied"])
        self.assertEqual(r.headers["Retry-After"], "1")
        env["_user_db"] = None
        env["_storage_priority_end"](None)  # N'initialise aucune base pour une image.

    def test_common_movie_episode_http_save_busy_then_recovers(self):
        from types import SimpleNamespace
        cache = sqlite3.connect(":memory:")
        self.addCleanup(cache.close)
        cache.executescript("""
            CREATE TABLE movies(file_path,title,year,tmdb_id,poster_path);
            CREATE TABLE episodes(file_path,title,season_number,episode_number,show_key);
            CREATE TABLE tv_shows(show_key,name,poster_path,tmdb_id);
        """)
        tree = ast.parse((ROOT / "server.py").read_text(encoding="utf-8"))
        nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef)
                 and n.name in {"_progress_post", "_storage_priority_end", "_progress_busy"}]
        for n in nodes:
            n.decorator_list = []
        env = dict(_user_db=self.db, get_user_db=lambda: self.db, request=request,
                   get_cache=lambda: SimpleNamespace(_conn=lambda: cache), Path=Path,
                   jsonify=jsonify, time=time, _epoch=int, _track_watching=lambda *args: None,
                   _libacc=library_access, _library_of_path=lambda fp: "movies",
                   _is_finished=lambda fp, pos, dur: dur > 0 and pos >= dur * userdb.FINISHED_RATIO,
                   media_storage=SimpleNamespace(set_playback_priority=lambda _: None))
        exec(compile(ast.Module(body=nodes, type_ignores=[]), "fixture-progress-route", "exec"), env)
        app = Flask("common-progress-fixture")
        app.teardown_request(env["_storage_priority_end"])
        app.register_error_handler(userdb.ProgressBusy, env["_progress_busy"])
        app.add_url_rule("/progress", view_func=lambda: env["_progress_post"]("fixture", {"id": 1}), methods=["POST"])
        c = self.external()
        c.execute("BEGIN IMMEDIATE")
        client = app.test_client()
        r = client.post("/progress", json=dict(position=10, duration=600, playing=True))
        self.assertEqual(r.status_code, 503)
        self.assertFalse(r.json["applied"])
        self.assertEqual(self.db.get_progress(1, "fixture")["position"], 0)
        c.rollback()
        r = client.post("/progress", json=dict(position=10, duration=600, playing=True))
        self.assertEqual(r.status_code, 200)
        self.assertTrue(r.json["applied"])
        self.assertEqual(self.db.get_progress(1, "fixture")["position"], 10)


if __name__ == "__main__":
    unittest.main()
