"""Transfer real fixture files between three library roots and keep their history."""
import shutil
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from flask import Flask, jsonify, request
from app.core.cache import MovieCache
from app.core.media_relocation import indexed_move, reconcile_moves
from app.core.series_scanner import SeriesScanner, index_series_group
from tools.test_playback_incident import isolated


class TransferTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name)
        self.roots = [base / name for name in ("A", "B", "C")]
        for root in self.roots:
            root.mkdir()
        for option, value in (("app.core.cache._CACHE_DIR", base / "cache"),
                              ("app.core.series_scanner.SERIES_SHARES", list(map(str, self.roots)))):
            setting = patch(option, value)
            setting.start()
            self.addCleanup(setting.stop)
        self.cache = MovieCache()
        self.db = self.cache._conn()
        self.addCleanup(self.db.close)
        self.users = self.cache.db_path.with_name("users.db")
        self.tmdb = Mock()
        self.tmdb.fetch_full_tv_show.return_value = {"tmdb_id": 100, "name": "Orbit"}
        self.tmdb.get_tv_season.return_value = []
        self.files = [r / "Orbit" / "Season 1" / "Orbit.S01E03.mkv" for r in self.roots]
        for f in self.files:
            f.parent.mkdir(parents=True)
        self.files[0].write_bytes(b"transfer fixture")

    def scan(self):
        episodes = SeriesScanner().scan_all()
        for key, group in self.cache.group_scanned_episodes(episodes).items():
            index_series_group(self.cache, self.tmdb, key, group)
        return reconcile_moves(self.cache, "episodes", [ep["file_path"] for ep in episodes], self.roots)

    def test_move_twice_then_return_with_two_profiles(self):
        a, b, c = self.files
        self.scan()
        self.tmdb.fetch_full_tv_show.return_value = {"tmdb_id": 999, "name": "Wrong remake"}
        with self.db:
            self.db.execute("UPDATE episodes SET added_at=100,watch_status='watched',watch_position=55")
        with closing(sqlite3.connect(self.users)) as users, users:
            users.execute("CREATE TABLE user_progress (user_id INTEGER,file_path TEXT,position INTEGER,updated_at INTEGER,"
                          "PRIMARY KEY(user_id,file_path))")
            users.executemany("INSERT INTO user_progress VALUES(?,?,?,?)",
                              [(1, str(a), 27, 10), (2, str(a), 32, 12), (1, str(b), 60, 20)])
        for src, dst in ((a,b), (b,c), (c,a)):
            src.rename(dst)
            self.assertGreater(self.scan(), 0)
            self.assertEqual(self.scan(), 0)
            self.assertEqual(self.cache.get_tv_show(dst.parents[2].name + "::Orbit")["tmdb_id"], 100)
            for old in self.files:
                if old != dst and self.cache.get_episode(str(old)):
                    self.assertEqual(indexed_move(self.db, old), str(dst))
            self.assertIsNone(indexed_move(self.db, dst))
            ep = self.cache.get_episode(str(dst))
            self.assertEqual((ep["added_at"], ep["missing"], ep["watch_position"]), (100, 0, 55))
            with closing(sqlite3.connect(self.users)) as users:
                self.assertEqual(users.execute("SELECT user_id,position FROM user_progress WHERE file_path=? ORDER BY 1",
                                               (str(dst),)).fetchall(), [(1, 60), (2, 32)])
                self.assertEqual(users.execute("SELECT COUNT(*) FROM user_progress").fetchone()[0], 2)

    def test_copy_ambiguity_and_conflicting_remake(self):
        a, b, c = self.files
        self.scan()
        shutil.copyfile(a, b)
        self.assertEqual(self.scan(), 0)
        a.rename(c)
        self.assertEqual(self.scan(), 0)
        b.unlink()
        with self.db:
            self.db.execute("UPDATE tv_shows SET tmdb_id=999 WHERE show_key='C::Orbit'")
        self.assertEqual(self.scan(), 0)
        self.assertIsNone(indexed_move(self.db, a))

    def test_resume_card_and_old_progress_link_after_transfer(self):
        a, b, _ = self.files
        self.scan()
        with self.db:
            self.db.execute("INSERT INTO watch_progress VALUES(?,90,600,'123')", (str(a),))
        a.rename(b)
        self.scan()
        env = isolated({"_api_in_progress_build", "_episode_show_map", "_resume_activity", "_is_partial",
                        "_series_next_up", "_resolve_live_path", "_series_group_keys", "_get_series_list",
                        "api_series_progress", "_canonical_media_path", "_progress_get", "_progress_payload",
                        "_ensure_media_meta_cols"},
                       dict(get_cache=lambda:self.cache, _ensure_valid_paths=lambda:None,
                            _series_group_idx={}, _epoch=int, _is_finished=lambda fp,pos,dur:pos>=dur>0,
                            _valid_paths={str(b).lower()}, _is_junk_entry=lambda *args:False,
                            _parse_json=lambda val:val, _unreadable_among=lambda paths:set(),
                            _RESUME_MAX_SHOWS=25, _RESUME_MAX_CARDS=30, jsonify=jsonify, request=request,
                            _progress_auth=lambda:(None,None), _allowed_media_path=lambda path,kind:path,
                            _library_of_path=lambda path:'series', media_storage=SimpleNamespace(exists=lambda p:Path(p).is_file())))
        env["_ensure_media_meta_cols"](self.db)
        app = Flask("resume-after-transfer")
        app.add_url_rule('/api/in-progress', view_func=lambda:env["_api_in_progress_build"](None))
        app.add_url_rule('/api/series/progress', view_func=env["api_series_progress"])
        client = app.test_client()
        card, = client.get('/api/in-progress').json
        self.assertEqual((card["file_path"], card["position"], card["show_key"]), (str(b), 90, "B::Orbit"))
        self.assertEqual(client.get('/api/series/progress', query_string={"path":str(a)}).json["resume_at"], 90)
        self.assertIn("A::Orbit", env["_series_group_keys"]("B::Orbit"))

    def test_movie_move_preserves_first_seen_and_legacy_progress(self):
        a, b, _ = self.files
        for fp in (a, b):
            self.cache.save_movie(str(fp), {"title":"Test", "tmdb_id":42, "filename":fp.name})
        with self.db:
            self.db.execute("UPDATE movies SET added_at=10 WHERE file_path=?", (str(a),))
            self.db.execute("INSERT INTO watch_progress(file_path,position_secs) VALUES(?,24)", (str(a),))
        a.rename(b)
        self.assertEqual(reconcile_moves(self.cache, "movies", [b], self.roots), 1)
        self.assertEqual(indexed_move(self.db, a), str(b))
        self.assertEqual(self.cache.get_movie(str(b))["added_at"], 10)
        self.assertEqual(tuple(self.db.execute("SELECT file_path,position_secs FROM watch_progress").fetchone()),
                         (str(b), 24))


if __name__ == "__main__":
    unittest.main()
