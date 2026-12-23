"""Suivi YouTube isolé : aucune importation serveur, aucun réseau ni téléchargement réel."""
import json
from pathlib import Path
import sys
import uuid
from unittest.mock import patch
import types
import unittest
from contextlib import closing

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import youtubewatch as watch


def video(n, stamp=0):
    return {"id": str(n).zfill(11), "title": "Vidéo " + str(n), "published": stamp, "duration": 120}


class Downloader:
    MAX_VIDEO_S = 21600
    _cfg = {"started": True}

    def __init__(self):
        self.rows = []

    def jobs(self, **kwargs):
        return self.rows

    def submit(self, kind, user="", **fields):
        existing = next((r for r in self.rows if r["url"] == fields["url"] and r["status"] in {"queued", "running"}), None)
        if existing:
            return existing
        job = {"id": len(self.rows)+1, "kind": kind, "user": user, "status": "queued", **fields}
        self.rows.append(job)
        return job

    @staticmethod
    def video_id(url):
        return str(url).split("v=")[-1] if "v=" in str(url) else ""

    @staticmethod
    def is_youtube_url(url):
        return str(url).startswith("https://www.youtube.com/")


class Source:
    def __init__(self):
        self.name = "Chaîne Test"
        self.items = [video(n) for n in range(10, 0, -1)]

    def latest(self, query):
        return {"id": "UC" + "a"*22, "name": self.name, "url": "https://www.youtube.com/channel/UC"+"a"*22,
                "handle": "@chaineTest", "avatar": "https://yt3.googleusercontent.com/photo"}, self.items


class WatchTests(unittest.TestCase):
    def setUp(self):
        self.base = Path(__file__).resolve().parents[1] / "logs" / ("youtube-watch-test-"+uuid.uuid4().hex)
        self.base.mkdir()
        self.root = self.base / "downloads"
        self.root.mkdir()
        self.now = 10000
        self.dl, self.source = Downloader(), Source()
        self.w = watch.YoutubeWatch(self.base/"watch.sqlite", self.root, self.dl, self.source, lambda: self.now)
        self.key = self.w.follow("@chaineTest")

    def tearDown(self):
        # Le nettoyage des répertoires identifiés est fait après le contrôle des chemins.
        pass

    def states(self):
        return {v["id"]: v["state"] for v in self.w.snapshot()["latest"]}

    def test_first_five_then_only_new_releases_and_persistence(self):
        self.w.check(self.key)
        states = self.states()
        self.assertEqual(sum(v == "pending" for v in states.values()), 5)
        self.assertEqual(sum(v == "suggested" for v in states.values()), 5)
        self.assertEqual(self.w.snapshot()["latest"][0]["id"], video(10)["id"])
        self.w.queue()
        self.assertEqual(len(self.dl.rows), 5)
        self.w.check(self.key)
        self.w.queue()
        self.assertEqual(len(self.dl.rows), 5)
        self.source.items = [video(11)] + self.source.items[:9]
        self.w.check(self.key)
        self.w.queue()
        self.assertEqual(len(self.dl.rows), 6)
        self.assertEqual(self.dl.rows[-1]["yt_id"], video(11)["id"])
        restored = watch.YoutubeWatch(self.w.db, self.root, self.dl, self.source, lambda: self.now)
        restored.queue()
        self.assertEqual(len(self.dl.rows), 6)
        self.assertEqual(restored.snapshot()["pending"], 6)

    def test_bot_check_waits_for_session_instead_of_retrying_forever(self):
        self.w.check(self.key);self.w.queue()
        first=self.dl.rows[0]
        first.update(status="error",error="ERROR: Sign in to confirm you’re not a bot")
        self.w.queue()
        self.assertEqual(self.states()[first["yt_id"]],"error")
        self.now+=7200;self.w.queue()
        self.assertEqual(len(self.dl.rows),5)
        self.assertEqual(self.w.resume_authenticated(),1)
        self.w.queue()
        self.assertEqual(len(self.dl.rows),6)
        self.assertEqual(self.dl.rows[-1]["yt_id"],first["yt_id"])

    def test_existing_files_and_cancel_are_not_downloaded_again(self):
        folder = self.root/"Chaîne Test"
        folder.mkdir()
        (folder/("Déjà présent ["+video(10)["id"]+"].mp4")).write_bytes(b"fixture")
        (folder/("Fragment ["+video(9)["id"]+"].f315.webm")).write_bytes(b"fixture")
        self.w.check(self.key)
        self.w.queue()
        self.assertEqual(self.states()[video(10)["id"]], "have")
        self.assertEqual(len(self.dl.rows), 4)
        cancelled = self.dl.rows[0]
        cancelled["status"] = "cancelled"
        self.w.queue()
        self.w.check(self.key)
        self.w.queue()
        self.assertEqual(self.states()[cancelled["yt_id"]], "cancelled")
        self.assertEqual(len(self.dl.rows), 4)

    def test_pause_queue_capacity_and_interrupted_job_identity(self):
        self.w.check(self.key)
        with closing(self.w.connect()) as c, c:
            c.execute("INSERT INTO settings VALUES('enabled','0')")
        self.w.queue()
        self.assertEqual(self.dl.rows, [])
        with closing(self.w.connect()) as c, c:
            c.execute("UPDATE settings SET value='1'")
        self.dl.rows = [{"id": n, "status": "queued", "url": "https://www.youtube.com/watch?v="+video(100+n)["id"]} for n in range(1, 6)]
        self.w.queue()
        self.assertEqual(len(self.dl.rows), 6)
        queued = next(v for v in self.w.snapshot()["latest"] if v["state"] == "queued")
        self.dl.rows[-1] = {"id": 6, "status": "done", "url": "https://www.youtube.com/watch?v="+video(999)["id"]}
        self.w.queue()
        self.assertEqual(self.states()[queued["id"]], "pending", "Un identifiant de tâche réutilisé ne prouve pas un téléchargement")

    def test_discovery_future_channels_and_real_metadata(self):
        folder = self.root / "Chaîne Test"
        folder.mkdir()
        path = folder / "Un titre.mp4"
        path.write_bytes(b"fixture")
        watch.save_metadata(path, {"id": video(10)["id"], "channel": "Chaîne Test", "channel_url": "https://www.youtube.com/channel/UC"+"a"*22,
                                   "channel_id": "UC"+"a"*22, "upload_date": "20261016", "title": "Titre", "duration": 120})
        self.w.discover()
        self.assertIn(video(10)["id"], self.w.available())
        self.assertGreater(watch._published(watch.metadata_file(path)), 0)
        self.assertEqual(watch._published({"timestamp": "NaN"}), 0)
        count = len(self.w.snapshot()["channels"])
        other = self.root/"Nouvelle chaîne"
        other.mkdir()
        (other/"Vidéo.mp4").write_bytes(b"fixture")
        self.w.discover()
        self.assertEqual(len(self.w.snapshot()["channels"]), count+1)
        self.w.discover()
        self.assertEqual(len(self.w.snapshot()["channels"]), count+1)

    def test_ambiguous_folder_does_not_download_an_unrelated_channel(self):
        key = self.w.follow("Nom ambigu", "Nom ambigu", "Nom ambigu")
        with self.assertRaises(ValueError):
            self.w.check(key)
        self.assertEqual(self.dl.rows, [])
        self.assertTrue(next(c for c in self.w.snapshot()["channels"] if c["key"] == key)["error"])

    def test_routes_auth_controls_and_manual_five_while_paused(self):
        from flask import Flask
        previous = watch._watcher
        watch._watcher = self.w
        user = [None]
        app = Flask(__name__)
        watch.register_routes(app, lambda: user[0], lambda u: u.get("admin", False))
        client = app.test_client()
        try:
            self.assertEqual(client.get("/api/youtube/library").status_code, 401)
            self.assertEqual(client.post("/api/youtube/watch", json={"enabled": True}).status_code, 403)
            user[0] = {"username": "emutest", "admin": True}
            self.assertEqual(client.post("/api/youtube/follow", json={"channel": "https://example.org"}).status_code, 400)
            self.assertEqual(client.post("/api/youtube/watch", json={"enabled": "false"}).status_code, 400)
            self.assertEqual(client.post("/api/youtube/watch", json={"enabled": False}).status_code, 200)
            r = client.post("/api/youtube/channels/"+self.key+"/download", json={})
            self.assertEqual(r.status_code, 202)
            self.assertTrue(r.json["checking"])
            self.w.check(self.key)
            self.w.queue()
            self.assertEqual(len(self.dl.rows), 5)
            self.assertTrue(all(j["user"] == "emutest" for j in self.dl.rows))
            self.assertEqual(client.post("/api/youtube/refresh", json={}).status_code, 202)
            self.assertTrue(client.get("/api/youtube/library").json["can_manage"])
        finally:
            watch._watcher = previous

    def test_manual_download_keeps_max_quality_and_writes_channel_metadata(self):
        import ytdl
        target = self.root/"Chaîne Test"
        target.mkdir()
        movie = target/("Titre ["+video(10)["id"]+"].mp4")
        captured = {}
        class YDL:
            def __init__(self, opts, **kwargs):
                captured.update(opts)
            def __enter__(self):
                return self
            def __exit__(self, *args):
                pass
            def extract_info(self, url, download):
                movie.write_bytes(b"fixture")
                return {"id": video(10)["id"], "title": "Titre", "channel": "Chaîne Test", "channel_id": "UC"+"a"*22,
                        "upload_date": "20261016", "requested_formats": [{"height": 2160}], "requested_downloads": [{"filepath": str(movie.with_suffix('.f315.webm'))}]}
            def prepare_filename(self, info):
                return str(movie)
        previous = dict(ytdl._cfg)
        try:
            ytdl.configure(video_root=self.root)
            job = {"id": 1, "url": "https://www.youtube.com/watch?v="+video(10)["id"]}
            with patch.object(ytdl, "YoutubeDL", YDL):
                ytdl._run_video(job)
            self.assertEqual(captured["format"], "bv*+ba/b")
            self.assertEqual(captured["format_sort"], ytdl.FORMAT_SORT)
            self.assertEqual(captured["merge_output_format"], "mp4")
            self.assertEqual(job["result"], str(movie))
            self.assertEqual(job["quality"], "2160p")
            self.assertEqual(watch.metadata_file(movie)["channel_id"], "UC"+"a"*22)
        finally:
            ytdl._cfg.clear()
            ytdl._cfg.update(previous)

    def test_source_uses_verified_channel_avatar_dates_and_excludes_shorts_and_live(self):
        import ytdl
        cid = "UC"+"a"*22
        class YDL:
            def __init__(self, opts):
                pass
            def __enter__(self):
                return self
            def __exit__(self, *args):
                pass
            def extract_info(self, *args, **kwargs):
                return {"id": cid, "channel": "Chaîne Test", "uploader_id": "@chaineTest", "thumbnails": [
                    {"url": "https://yt3.googleusercontent.com/banner", "width": 2000, "height": 400},
                    {"url": "https://yt3.googleusercontent.com/avatar", "width": 240, "height": 240}],
                    "entries": [dict(video(10)), dict(video(9), live_status="is_upcoming"),
                        dict(video(8), url="https://www.youtube.com/shorts/"+video(8)["id"]),
                        dict(video(7), duration=30000), dict(video(6))]}
        class Response:
            def __enter__(self):
                return self
            def __exit__(self, *args):
                pass
            def read(self, *args):
                return ('<feed xmlns="http://www.w3.org/2005/Atom" xmlns:yt="http://www.youtube.com/xml/schemas/2015"><entry><yt:videoId>'+video(10)["id"]+'</yt:videoId><published>2026-10-16T12:00:00Z</published></entry></feed>').encode()
        with patch.object(ytdl, "YoutubeDL", YDL), patch.object(ytdl, "resolve_channel", return_value={"url": "https://www.youtube.com/channel/"+cid}), patch.object(watch.urllib.request, "urlopen", return_value=Response()):
            meta, items = watch.YoutubeSource(ytdl).latest("@chaineTest")
        self.assertEqual(meta["avatar"], "https://yt3.googleusercontent.com/avatar")
        self.assertEqual([i["id"] for i in items], [video(10)["id"], video(6)["id"]])
        self.assertGreater(items[0]["published"], 0)
        self.assertEqual(items[1]["published"], 0, "Aucune fausse date de publication")


if __name__ == "__main__":
    unittest.main(verbosity=2)
