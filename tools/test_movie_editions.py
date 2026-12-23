"""Exercise edition/filter routes with isolated library rows and FFprobe stream fixtures."""
import ast
import sqlite3
import threading
import time
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock

from flask import Flask, jsonify, request

PRIMARY = r"G:\Public\Film.mkv"
VFQ = r"X:\Public\Film VFQ.mkv"
PRIVATE = r"J:\Private\Film.mkv"
REMOVED = r"J:\Offline\Film.mkv"


def probe(width, height, lang, title, *, hdr="", dolby=False, layout="5.1"):
    return {"ok": True, "video": {"width": width, "height": height, "hdr": hdr,
                                  "dolby_vision": dolby, "codec": "hevc"},
            "audio": [{"lang": lang, "title": title, "channels": 6, "channel_layout": layout}],
            "subs": [{"lang": "fra", "title": "", "codec": "subrip"}]}


class EditionTests(TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.db.row_factory = sqlite3.Row
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE movies(file_path TEXT PRIMARY KEY, tmdb_id INTEGER, title TEXT, year INTEGER,
                                video_height INTEGER, original_language TEXT, missing INTEGER);
            CREATE TABLE movie_stream_metadata(file_path TEXT PRIMARY KEY,size INTEGER,mtime_ns INTEGER,streams TEXT);
            CREATE TABLE user_preferences(user_id INTEGER,key TEXT,value TEXT,PRIMARY KEY(user_id,key));
        """)
        self.db.executemany("INSERT INTO movies VALUES (?,12,'Film',2021,1080,'fr',?)",
                            [(PRIMARY, 0), (VFQ, 0), (PRIVATE, 0), (REMOVED, 1)])
        self.user = {"id": 1}
        self.signature = (1000, 256)
        self.yielding = False
        db = SimpleNamespace(_conn=lambda: self.db)
        self.probe = Mock(wraps=self._probe_fixture)
        env = {
            "request": request, "jsonify": jsonify, "time": time, "get_cache": lambda: db,
            "get_user_db": lambda: db, "_get_user": lambda: self.user,
            "_is_admin": lambda user: user.get("admin", False),
            "_lib_allowed": lambda lib, _user: lib == "movies",
            "_library_of_path": lambda path: "other" if path == PRIVATE else "movies",
            "_is_junk_entry": lambda *args: False, "_allowed_media_path": lambda path, _: path,
            "_file_sig": lambda path: self.signature, "_probe_all": self.probe,
            "_background_should_yield": lambda: self.yielding, "_catalogue_probe_slot": threading.Lock(),
            "media_storage": SimpleNamespace(Unavailable=OSError),
            "_split_unc": lambda path: {"disk": "Films", "folder": "", "file": path.split("\\")[-1]},
            "_human_size": str, "_quality_from_height": str,
        }
        names = {"_movie_copy_rows", "_movie_copy_metadata", "api_movie_location",
                 "api_movie_track_filter", "api_catalog_searches", "api_admin_movie_duplicates"}
        tree = ast.parse((Path(__file__).resolve().parents[1] / "server.py").read_text(encoding="utf-8"))
        methods = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in names]
        for method in methods:
            method.decorator_list.clear()
        exec(compile(ast.Module(body=methods, type_ignores=[]), "<film-editions>", "exec"), env)
        app = Flask(__name__)
        app.config["TESTING"] = True
        app.add_url_rule("/api/movies/location", view_func=env["api_movie_location"])
        app.add_url_rule("/api/admin/movie-duplicates", view_func=env["api_admin_movie_duplicates"])
        app.add_url_rule("/api/movies/track-filter", view_func=env["api_movie_track_filter"], methods=["POST"])
        app.add_url_rule("/api/me/catalog-searches", view_func=env["api_catalog_searches"],
                         methods=["GET", "POST", "DELETE"])
        self.client = app.test_client()

    def _probe_fixture(self, path, **_kwargs):
        return {
            PRIMARY: probe(3840, 1602, "fra", "Français", hdr="hdr10", dolby=True),
            VFQ: probe(1920, 800, "fra", "Français (Canada)", layout="6.0"),
        }[path]

    def filter(self, flags, path=PRIMARY):
        return self.client.post("/api/movies/track-filter", json={"paths": [path], "filters": flags}).json

    def test_metadata_is_real_and_versions_restrict_library_and_presence(self):
        response = self.client.get("/api/movies/location", query_string={"path": PRIMARY}).json
        first, second = response["versions"]
        self.assertEqual([first["file_path"], second["file_path"]], [PRIMARY, VFQ])
        self.assertEqual((first["quality"], first["hdr"], second["quality"]), ("4K", "Dolby Vision", "1080p"))
        self.assertFalse(first["flags"]["vfq"])
        self.assertTrue(second["flags"]["vfq"])
        self.assertTrue(second["audio"][0]["original"])
        self.assertTrue(first["flags"]["surround"])
        self.assertFalse(second["flags"]["surround"])
        self.assertEqual(self.filter(["vfq"], PRIVATE)["matches"], [])

    def test_filters_require_one_edition_that_matches_all_flags(self):
        self.assertEqual(self.filter(["vfq", "french_subtitles"])["matches"], [PRIMARY])
        self.assertEqual(self.filter(["vfq", "dolby_vision"])["matches"], [])
        self.assertEqual(self.filter(["4k_hdr", "surround"])["matches"], [PRIMARY])

    def test_playback_yields_uncached_probes_and_changed_signature_requires_retry(self):
        self.yielding = True
        self.assertEqual(self.filter(["vfq"])["next_cursor"], 0)
        self.probe.assert_not_called()
        self.yielding = False
        self.assertEqual(self.filter(["vfq"])["matches"], [PRIMARY])
        self.assertEqual(self.probe.call_count, 2)
        self.yielding = True
        self.assertEqual(self.filter(["vfq"])["matches"], [PRIMARY])
        self.assertEqual(self.probe.call_count, 2)
        self.signature = (1000, 512)
        self.assertGreater(self.filter(["vfq"])["retry_after"], 0)
        self.assertEqual(self.probe.call_count, 2)

    def test_pins_are_per_account_and_stale_account_cannot_write(self):
        url = "/api/me/catalog-searches"
        pin = {"name": "Comédies VFQ", "kind": "movie", "filters": {"tracks": ["vfq"], "maxRuntime": 90}}
        self.assertEqual(self.client.post(url, json=pin, headers={"X-CV-User-ID": "2"}).status_code, 409)
        stored = self.client.post(url, json=pin).json["searches"][0]
        self.assertEqual(stored["filters"], pin["filters"])
        self.user = {"id": 2}
        self.assertEqual(self.client.get(url).json["searches"], [])
        self.client.delete(url, query_string={"id": stored["id"]})
        self.user = {"id": 1}
        self.assertEqual(self.client.get(url).json["searches"], [stored])
        self.assertEqual(self.client.delete(url, query_string={"id": stored["id"]}).json["searches"], [])

    def test_admin_duplicate_list_is_authorized_and_does_not_probe_disks(self):
        url = "/api/admin/movie-duplicates"
        self.assertEqual(self.client.get(url).status_code, 403)
        self.user["admin"] = True
        result = self.client.get(url, query_string={"q": "film"}).json
        self.assertEqual(len(result["groups"]), 1)
        self.assertEqual(result["groups"][0]["copies"], 2)
        self.assertIsNone(result["next_offset"])
        self.assertEqual(self.client.get(url, query_string={"q": "absent"}).json["groups"], [])
        self.probe.assert_not_called()
