import ast
from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from flask import Flask, jsonify, request

from app.core.cache import MovieCache
from app.core.movie_presence import MoviePresence
from app.core.storage_alerts import StorageAlerts
from notifications import NotificationStore


class StorageAlertTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.disk = self.base / "Films"
        self.disk.mkdir()
        self.roots = [self.disk]
        with patch("app.core.cache._CACHE_DIR", self.base / "cache"):
            self.cache = MovieCache()
        self.addCleanup(self.cache._conn().close)
        self.users = self.base / "users.db"
        with closing(sqlite3.connect(self.users)) as db, db:
            db.execute("CREATE TABLE users(id INTEGER PRIMARY KEY)")
            db.executemany("INSERT INTO users VALUES(?)", [(1,), (2,), (3,)])
        self.start()

    def start(self):
        self.store = NotificationStore(self.users)
        self.alerts = StorageAlerts(lambda: self.roots, lambda: self.store)
        self.monitor = MoviePresence(lambda: self.cache, lambda: self.roots,
                                     lambda *_: None, on_report=self.alerts.report)

    def add(self, i, root=None):
        path = (root or self.disk) / f"Film {i}.mkv"
        path.write_bytes(b"film")
        self.cache.save_movie(str(path), dict(title=path.stem, tmdb_id=i + 1, filename=path.name))
        return path

    def status(self, path, uid=1, watch=None, scope=None):
        return self.alerts.status(self.cache.get_movie(str(path)), uid, watch, scope)

    def test_drive_return_groups_two_hundred_movies_across_profiles_and_restart(self):
        films = [self.add(i) for i in range(200)]
        detached = self.base / "detached"
        self.disk.rename(detached)
        self.monitor.check(self.disk)
        self.assertEqual(self.status(films[0])["state"], "offline")
        for path in films[:5]:
            self.assertTrue(self.status(path, 1, True, "disk")["watching"])
        self.status(films[0], 2, True, "disk")
        self.status(films[0], 3, True, "disk")
        self.assertFalse(self.status(films[-1], 3, False, "disk")["watching"])
        self.start()
        self.assertEqual(self.status(films[0])["state"], "unknown")
        self.disk.mkdir()
        self.monitor.check(self.disk)
        self.assertEqual(self.status(films[0])["state"], "empty")
        self.assertTrue(self.status(films[0])["watching"])
        self.assertEqual(self.store.snapshot(1)["unread"], 0)
        self.disk.rmdir()
        detached.rename(self.disk)
        self.monitor.check(self.disk)
        self.monitor.check(self.disk)
        for uid in (1, 2):
            notice, = self.store.snapshot(uid)["items"]
            self.assertEqual((notice["source"], notice["state"], notice["target"]["kind"]),
                             ("storage", "restored", "storage"))
        self.assertEqual(self.store.snapshot(3)["total"], 0)
        self.assertEqual(self.status(films[0])["state"], "available")
        self.disk.rename(detached)
        self.monitor.check(self.disk)
        self.assertFalse(self.status(films[0])["watching"])
        self.status(films[0], 1, True, "disk")
        detached.rename(self.disk)
        self.monitor.check(self.disk)
        self.assertEqual([self.store.snapshot(uid)["total"] for uid in (1, 2)], [2, 1])

    def test_file_watch_is_specific_and_shares_outage_with_disk_watch(self):
        first, second, survivor = [self.add(i) for i in range(3)]
        first.unlink()
        second.unlink()
        self.monitor.check(self.disk)
        self.assertEqual(self.status(first)["scope"], "file")
        self.assertFalse(self.status(first, 1, True, "disk")["watching"])
        self.status(first, 1, True, "file")
        self.status(first, 2, True, "file")
        second.write_bytes(b"back")
        self.monitor.check(self.disk)
        self.assertEqual(self.store.snapshot(1)["total"], 0)
        first.write_bytes(b"back")
        self.monitor.check(self.disk)
        self.assertEqual(self.store.snapshot(1)["items"][0]["title"], first.stem)
        first.unlink()
        self.monitor.check(self.disk)
        self.status(first, 1, True, "file")
        self.status(first, 2, True, "file")
        with patch("app.core.movie_presence._readable", return_value=False):
            self.monitor.check(self.disk)
        self.assertEqual(self.status(survivor)["state"], "offline")
        self.status(survivor, 1, True, "disk")
        self.monitor.check(self.disk)
        notice = self.store.snapshot(1)["items"][0]
        self.store.delete(1, notice["id"])
        self.assertEqual(self.store.snapshot(2)["total"], 1)
        first.write_bytes(b"back")
        self.monitor.check(self.disk)
        self.assertEqual(self.store.snapshot(1)["total"], 1)
        self.assertEqual(self.store.snapshot(2)["total"], 2)

    def test_unknown_and_api_ownership(self):
        path = self.add(1)
        with patch("app.core.movie_presence._readable", return_value=None):
            self.monitor.check(self.disk)
        self.assertEqual(self.status(path)["state"], "unknown")
        with patch("app.core.movie_presence._readable", return_value=False):
            self.monitor.check(self.disk)
        app = Flask(__name__)
        module = ast.parse((Path(__file__).resolve().parents[1] / "server.py").read_text(encoding="utf8"))
        route = next(n for n in module.body if getattr(n, "name", "") == "api_movie_storage")
        def account():
            uid = request.headers.get("X-Fixture-User")
            return {"id": int(uid)} if uid else None
        exec(compile(ast.Module([route], []), "<storage-route>", "exec"),
             dict(app=app, jsonify=jsonify, request=request, _get_user=account,
                  get_cache=lambda: self.cache, _storage_alerts=self.alerts))
        client = app.test_client()
        url = "/api/movies/storage"
        payload = dict(path=str(path), scope="disk", watch=True, user_id=2)
        headers = {"X-Fixture-User": "1"}
        self.assertFalse(client.get(url, query_string={"path":str(path)}).json["can_watch"])
        self.assertEqual(client.post(url, json=payload).status_code, 401)
        self.assertEqual(client.post(url, json={**payload, "watch":1}, headers=headers).status_code, 400)
        response = client.post(url, json=payload, headers=headers)
        self.assertTrue(response.json["watching"])
        self.assertTrue(response.cache_control.no_store)
        self.assertFalse(self.status(path, 2)["watching"])
        self.assertEqual(client.get(url, query_string={"path":"unknown.mkv"}).status_code, 404)

    def test_multiple_roots_on_same_windows_volume(self):
        if not self.disk.drive:
            self.skipTest("Windows drive letters")
        other = self.base / "Films2"
        other.mkdir()
        self.roots.append(other)
        absent, present = self.add(1), self.add(2, other)
        self.disk.rename(self.base / "detached")
        self.monitor.check(self.disk)
        self.assertEqual(self.status(absent)["state"], "unknown")
        self.monitor.check(other)
        self.assertEqual(self.status(absent)["state"], "file")
        self.assertEqual(self.status(present)["state"], "available")
