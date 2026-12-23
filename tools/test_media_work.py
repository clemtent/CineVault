"""Processus réels et bases isolées ; aucune importation ni relance du serveur."""
import ast
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import sqlite3
import sys
import threading
import time
import unittest
from unittest.mock import patch
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import media_work as work


class MediaTests(unittest.TestCase):
    def tearDown(self):
        work._playing_until = 0
        work._cache.clear()
        self.assertTrue(all(v == 0 for v in work._active.values()))

    def test_child_pid_progress_and_no_server_import(self):
        progress = []
        result = work._run({"fixture": True, "ticks": 3}, [progress.append])
        self.assertNotEqual(result["pid"], os.getpid())
        self.assertFalse(result["server_loaded"])
        self.assertFalse(result["music_loaded"])
        self.assertEqual(len(progress), 3)

    def test_cancel_stops_process_even_without_next_download_chunk(self):
        children, progress = [], []
        popen = work.subprocess.Popen
        def start(*args, **kwargs):
            process = popen(*args, **kwargs); children.append(process); return process
        def cancel():
            if progress:
                raise RuntimeError("annulé")
        began = time.monotonic()
        with patch.object(work.subprocess, "Popen", side_effect=start):
            with self.assertRaisesRegex(RuntimeError, "annulé"):
                work._run({"fixture": True, "ticks": 400}, [progress.append], cancel)
        self.assertLess(time.monotonic()-began, 4)
        self.assertIsNotNone(children[0].poll())

    def test_timeout_releases_slot(self):
        with self.assertRaises(TimeoutError):
            work._run({"fixture": True, "ticks": 400}, timeout=.2)

    def test_pending_kill_keeps_child_counted_without_breaking_other_lane(self):
        children=[]
        original_popen=work.subprocess.Popen
        original_kill=work._kill
        def launch(*args,**kwargs):
            child=original_popen(*args,**kwargs);children.append(child);return child
        try:
            with patch.object(work.subprocess,'Popen',side_effect=launch), \
                 patch.object(work,'_kill',side_effect=work.subprocess.TimeoutExpired('arrêt différé',.1)):
                with self.assertRaises(TimeoutError):
                    work._run({'fixture':True,'ticks':400},timeout=.1)
            self.assertEqual(work._active['probe'],0)
            self.assertEqual(work.status()['pending_stop']['probe'],1)
            self.assertNotEqual(work._run({'fixture':True,'ticks':1},lane='playback')['pid'],os.getpid())
        finally:
            for child in children:original_kill(child)
            work._reap_workers()
        self.assertFalse(work._pending_stop)

    def test_playback_limits_download_concurrency_and_bandwidth(self):
        work.touch_playback()
        self.assertTrue(work.playback_active())
        self.assertEqual(work._budget(), 2*1024**2)
        active, peak, lock = [0], [0], threading.Lock()
        def task():
            entered = [False]
            def hook(_):
                if not entered[0]:
                    with lock:
                        active[0] += 1; peak[0] = max(peak[0], active[0]); entered[0] = True
            try:
                return work._run({"fixture": True, "ticks": 8, "download": True}, [hook], lane="download")
            finally:
                with lock:
                    active[0] -= 1
        with ThreadPoolExecutor(max_workers=3) as pool:
            results = list(pool.map(lambda _: task(), range(3)))
        self.assertEqual(peak[0], 1)
        self.assertEqual(len({r["pid"] for r in results}), 3)

    def test_cache_copies_results_and_keeps_quality_options(self):
        options = {"format": "bv*+ba/b", "format_sort": ["res", "fps"], "merge_output_format": "mp4"}
        with patch.object(work, "_run", return_value={"info": {"title": "Clip", "formats": [{"height": 2160}]}, "filename": "clip.mp4"}) as run:
            first = work.YoutubeDL(options).extract_info("https://www.youtube.com/watch?v=test", download=False)
            first["title"] = "modifié"
            second = work.YoutubeDL(options).extract_info("https://www.youtube.com/watch?v=test", download=False)
            self.assertEqual(second["title"], "Clip")
            self.assertEqual(run.call_count, 1)
            self.assertEqual(run.call_args.args[0]["opts"], options)

    def test_real_extractor_and_download_protocol_on_local_fixture(self):
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        body = b"CineVault-fixture"*16384
        class Handler(BaseHTTPRequestHandler):
            def do_HEAD(self):
                self.send_response(200); self.send_header("Content-Type", "video/mp4")
                self.send_header("Content-Length", str(len(body))); self.end_headers()
            def do_GET(self):
                self.do_HEAD(); self.wfile.write(body)
            def log_message(self, *args):
                pass
        fixture = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=fixture.serve_forever, daemon=True); thread.start()
        folder = Path(__file__).resolve().parents[1]/"logs"/("media-transport-test-"+uuid.uuid4().hex); folder.mkdir()
        progress = []
        try:
            url = "http://127.0.0.1:"+str(fixture.server_port)+"/fixture.mp4"
            with work.YoutubeDL({"quiet": True, "no_warnings": True, "outtmpl": str(folder/"test.%(ext)s"),
                                 "progress_hooks": [progress.append]}) as ydl:
                info = ydl.extract_info(url, download=True)
                self.assertEqual(info["ext"], "mp4")
                self.assertEqual(Path(ydl.prepare_filename(info)).read_bytes(), body)
            self.assertTrue(any(p.get("status") == "finished" for p in progress))
        finally:
            fixture.shutdown(); fixture.server_close(); thread.join(timeout=2)

    def test_targeted_clip_index_keeps_other_videos_and_best_duplicate(self):
        root = Path(__file__).resolve().parents[1]
        tree = ast.parse((root/"music.py").read_text(encoding="utf-8"))
        function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "_index_downloaded_clip")
        folder = root/"logs"/("media-index-test-"+uuid.uuid4().hex); folder.mkdir()
        env = {"Path": Path, "VIDEO_ROOT": str(folder), "VIDEO_EXT": {".mp4"}, "_clip_idx": {},
               "_parse_video": lambda p: ("Artiste", Path(p).stem), "_vdedup_key": lambda a,t: a+":"+t,
               "_primary": lambda n:n, "_merge_key": lambda n:n.lower(),
               "_tid": lambda p:hashlib.md5(p.encode()).hexdigest()[:16]}
        exec(compile(ast.Module(body=[function], type_ignores=[]), "music-index-only", "exec"), env)
        c = sqlite3.connect(":memory:"); c.row_factory = sqlite3.Row
        c.execute("CREATE TABLE videos(id TEXT PRIMARY KEY,path TEXT UNIQUE,artist TEXT,title TEXT,dedup_key TEXT,ext TEXT,size INTEGER,mtime REAL,primary_artist TEXT,merge_key TEXT)")
        a, b = folder/"A.mp4", folder/"B.mp4"
        a.write_bytes(b"a"*20); b.write_bytes(b"b"*40)
        index = env["_index_downloaded_clip"]
        index(c,a); index(c,b)
        a.write_bytes(b"a"*10); index(c,a)
        self.assertEqual(c.execute("SELECT COUNT(*) FROM videos").fetchone()[0], 2)
        self.assertEqual(c.execute("SELECT size FROM videos WHERE title='A'").fetchone()[0], 20)
        a.write_bytes(b"a"*50); index(c,a)
        self.assertEqual(c.execute("SELECT size FROM videos WHERE title='A'").fetchone()[0], 50)
        c.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
