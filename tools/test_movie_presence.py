"""Removal, reconnection, first discovery and explicit archive search."""
import ast
from datetime import datetime
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from flask import Flask, jsonify, request

from app.core.cache import MovieCache
from app.core.movie_presence import MoviePresence, search_missing


class MoviePresenceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name)
        with patch("app.core.cache._CACHE_DIR", base / "cache"):
            self.cache = MovieCache()
        self.db = self.cache._conn()
        self.addCleanup(self.db.close)
        self.disk = base / "Films_4"
        self.disk.mkdir()
        self.events = []
        self.presence = MoviePresence(lambda: self.cache, lambda: [self.disk],
                                      lambda gone, back: self.events.append((gone, back)))

    def add(self, filename, title, tid, folder=None):
        p = (folder or self.disk) / filename
        p.parent.mkdir(exist_ok=True)
        p.write_bytes(b"fixture")
        self.cache.save_movie(str(p), dict(title=title, filename=filename, tmdb_id=tid, year=2026))
        return str(p)

    def archived(self, q):
        return [r["file_path"] for r in search_missing(self.db, q, lambda *_: False)]

    def test_whole_disk_returns_with_original_state(self):
        paths = [self.add(f"Film-{i}.mkv", f"Été {i}", i+1) for i in range(26)]
        self.db.execute("UPDATE movies SET added_at=100, user_favorite=1, watch_status='Vu'")
        self.db.commit()
        outside = self.disk.with_name("FilmsX4")
        other = self.add("Other.mkv", "Other", 101, outside)
        detached = self.disk.with_name("detached")
        self.disk.rename(detached)
        self.assertEqual(self.presence.check(self.disk), len(paths))
        self.assertEqual([r["file_path"] for r in self.cache.get_all_movies()], [other])
        self.assertEqual(set(self.archived("ete")), set(paths))
        self.assertEqual(self.archived("   "), [])
        stamp = self.cache.get_movie(paths[0])["missing_since"]
        self.presence.check(self.disk)
        self.assertEqual(self.cache.get_movie(paths[0])["missing_since"], stamp)
        self.disk.mkdir()  # empty mounted directory
        self.presence.check(self.disk)
        self.assertEqual(len(self.events), 1)
        self.disk.rmdir()
        detached.rename(self.disk)
        self.presence.check(self.disk)
        self.assertEqual(set(self.events[-1][1]), set(paths))
        self.assertEqual(self.archived("ete"), [])
        for p in paths:
            r = self.cache.get_movie(p)
            self.assertEqual((r["added_at"], r["missing_since"], r["user_favorite"], r["watch_status"]),
                             (100, None, 1, "Vu"))
        new = self.add("First.mkv", "First", 200)
        self.assertGreater(self.cache.get_movie(new)["added_at"], 100)

    def test_removed_then_renamed_and_rescanned(self):
        p = self.add("Original.mkv", "Mon film", 12)
        self.db.execute("UPDATE movies SET added_at=100")
        self.db.commit()
        Path(p).unlink()
        self.presence.check(self.disk)
        self.assertEqual(self.archived("mon film 2026"), [p])
        dest = self.add("Nouvelle édition.mkv", "Mon film", 12)
        self.assertEqual(self.cache.get_movie(dest)["added_at"], 100)
        self.assertEqual(self.archived("mon film"), [])
        self.cache.save_movie(dest, dict(title="Mon film", tmdb_id=12, filename=Path(dest).name))
        self.assertEqual(self.cache.get_movie(dest)["added_at"], 100)
        self.assertIsNotNone(self.cache.get_movie(p))

    def test_legacy_dates_and_different_movies_with_same_filename(self):
        p = self.add("Film.mkv", "Premier film", 1)
        self.db.execute("UPDATE movies SET added_at=NULL, cached_at='2020-04-01T12:00:00'")
        self.db.commit()
        Path(p).unlink()
        self.presence.check(self.disk)
        second = self.add("Film.mkv", "Deuxième film", 2, self.disk / "autre")
        self.assertEqual(self.archived("premier"), [p])
        self.assertGreater(self.cache.get_movie(second)["added_at"], 1600000000)
        Path(p).write_bytes(b"returned")
        self.presence.check(self.disk)
        self.assertLess(self.cache.get_movie(p)["added_at"], 1600000000)

    def test_directory_entries_survive_a_storage_failure(self):
        paths = [self.add(f"Film{i}.mkv", f"Film {i}", i+1) for i in range(32)]
        with patch("app.core.movie_presence._readable", side_effect=lambda p: p == paths[-1]):
            self.presence.check(self.disk)
        self.assertEqual([r["file_path"] for r in self.cache.get_all_movies()], paths[-1:])
        self.assertEqual(len(self.archived("film")), 31)
        with patch("app.core.movie_presence._readable", return_value=False):
            self.presence.check(self.disk)
            with patch("app.core.movie_presence._readable", return_value=False) as probe:
                self.presence.check(self.disk)
                self.assertLessEqual(probe.call_count, 6)
        self.presence.check(self.disk)
        self.assertEqual(len(self.cache.get_all_movies()), 32)

    def test_temporary_file_lock_does_not_hide_a_movie(self):
        p = self.add("Film.mkv", "Film", 50)
        with patch("builtins.open", side_effect=PermissionError("busy")):
            self.presence.check(self.disk)
        self.assertEqual(self.cache.get_movie(p)["missing"], 0)

    def test_new_content_endpoint_uses_original_discovery(self):
        # Register the shipped Flask route against the test database, without
        # starting CineVault's normal startup workers or opening account databases.
        app = Flask("catalog-notifications-fixture")
        module = ast.parse((Path(__file__).resolve().parents[1] / "server.py").read_text(encoding="utf-8"))
        route = next(n for n in module.body if getattr(n, "name", "") == "api_new_content")
        exec(compile(ast.Module([route], []), "<catalog-notifications>", "exec"),
             dict(app=app, jsonify=jsonify, request=request, get_cache=lambda: self.cache))
        old = self.add("Old.mkv", "Old", 11)
        self.db.execute("UPDATE movies SET added_at=1")
        self.db.commit()
        detached = self.disk.with_name("detached")
        self.disk.rename(detached)
        self.presence.check(self.disk)
        detached.rename(self.disk)
        self.presence.check(self.disk)
        self.cache.save_movie(old, dict(title="Old", tmdb_id=11, filename="Old.mkv"))
        self.add("Other edition.mkv", "Old", 11)
        self.add("Fresh.mkv", "Fresh", 22)
        missing = self.add("Offline.mkv", "Offline", 33)
        Path(missing).unlink()
        self.presence.check(self.disk)
        data = app.test_client().get("/api/new-content", query_string={
            "since": datetime(2020, 1, 1).isoformat()}).get_json()
        self.assertEqual([m["title"] for m in data["movies"]], ["Fresh"])


if __name__ == "__main__":
    unittest.main()
