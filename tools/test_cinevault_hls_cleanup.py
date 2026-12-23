"""Tests isoles : aucun acces aux segments, bases ou serveur reel."""
from pathlib import Path
import ast
import contextlib
import ctypes
from ctypes import wintypes
import importlib.util
import json
import os
import tempfile
import time
import types
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("hls_cleanup_tested", Path(__file__).with_name("cinevault_hls_cleanup.py"))
C = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(C)
from app.core import video_cache as V


class HlsCleanupTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cv-hls-cleanup-")
        self.root = Path(self.temp.name) / "project"
        self.hls = self.root / "cache/hls"
        self.hls.mkdir(parents=True)
        (self.root / "server.py").write_text("# fixture", encoding="utf-8")
        self.now = time.time()

    def tearDown(self):
        if Path(self.temp.name).resolve().parent != Path(tempfile.gettempdir()).resolve():
            raise RuntimeError("Racine temporaire inattendue")
        self.temp.cleanup()

    def segment(self, digit="a", age=7 * 3600, size=376):
        path = self.hls / (digit * 32 + ".ts")
        path.write_bytes(b"G" * size)
        os.utime(path, (self.now - age, self.now - age))
        return path

    def external(self):
        target = self.root.parent / "cache video cinevault"
        config = self.root / V.CONFIG_RELATIVE
        config.parent.mkdir(parents=True, exist_ok=True)
        config.write_text(json.dumps({"version": 1, "root": str(target),
                          "owner": "4bfa874e-c7c7-495c-9502-279139459dd8", "hls_subfolder": "hls"}), encoding="utf-8")
        return V.ensure_hls_dir(self.root)

    def test_simulation_only_exact_ts_and_minimum_six_hours(self):
        old = self.segment()
        fresh = self.segment("b", age=6 * 3600 - 1)
        for name in ("not-a-server-key.ts", "x.part", "subtitles.vtt", "movies.db"):
            path = self.hls / name
            path.write_text("preserve", encoding="utf-8")
            os.utime(path, (0, 0))
        nested = self.hls / "nested"
        nested.mkdir()
        (nested / ("c" * 32 + ".ts")).write_text("preserve")
        result = C.cleanup(self.root, now=self.now)
        self.assertEqual([row["name"] for row in result["candidates"]], [old.name])
        self.assertEqual(result["deleted"], 0)
        self.assertTrue(old.exists() and fresh.exists())
        self.assertEqual(len(list(self.hls.iterdir())), 7)

    def test_active_generation_is_excluded(self):
        old = self.segment()
        result = C.cleanup(self.root, now=self.now, excluded_paths=[old])
        self.assertFalse(result["candidates"])
        self.assertEqual(result["kept"][0]["reason"], "Generation en cours")

    def test_budget_never_sacrifices_recent_segments(self):
        fresh = self.segment(age=10, size=600)
        result = C.cleanup(self.root, now=self.now, max_bytes=1)
        self.assertTrue(result["budget_exceeded_protected"])
        self.assertFalse(result["candidates"])
        self.assertTrue(fresh.exists())

    def test_missing_cache_is_not_created(self):
        self.hls.rmdir()
        result = C.cleanup(self.root, now=self.now)
        self.assertEqual(result["bytes"], 0)
        self.assertFalse(self.hls.exists())

    def test_wrong_project_or_path_names_are_rejected(self):
        with self.assertRaises(C.SafetyError):
            C.cleanup(self.root / "cache")
        for name in ("../escape.ts", "a.ts", "a" * 32 + ".tmp", "A" * 32 + ".ts"):
            with self.assertRaises(C.SafetyError):
                C.delete_candidate(self.root, {"name": name}, now=self.now)

    @unittest.skipUnless(os.name == "nt", "Garantie de partage Windows")
    def test_apply_deletes_only_old_segments_and_preserves_other_data(self):
        old = self.segment()
        fresh = self.segment("b", age=10)
        other = self.root / "cache/users.db"
        other.write_bytes(b"keep")
        result = C.cleanup(self.root, apply=True, now=self.now)
        self.assertEqual(result["deleted"], 1, result)
        self.assertEqual(result["freed_bytes"], 376)
        self.assertFalse(old.exists())
        self.assertTrue(fresh.exists())
        self.assertEqual(other.read_bytes(), b"keep")

    @unittest.skipUnless(os.name == "nt", "Cache externe Windows")
    def test_external_cleanup_requires_owner_and_legacy_cleanup_is_explicit(self):
        local = self.segment()
        target = self.external()
        remote = target / ("b" * 32 + ".ts")
        remote.write_bytes(b"G" * 376)
        os.utime(remote, (self.now - 7 * 3600,) * 2)
        unknown = target / "user-file.txt"
        unknown.write_bytes(b"keep")
        marker = (target / V.MARKER_NAME).read_bytes()
        result = C.cleanup(self.root, apply=True, now=self.now)
        self.assertEqual(result["target"], str(target))
        self.assertEqual(result["deleted"], 1)
        self.assertFalse(remote.exists())
        self.assertTrue(local.exists())
        self.assertEqual(unknown.read_bytes(), b"keep")
        self.assertEqual((target / V.MARKER_NAME).read_bytes(), marker)
        legacy = C.cleanup_legacy(self.root, apply=True, now=self.now)
        self.assertEqual(legacy["target"], str(self.hls))
        self.assertEqual(legacy["deleted"], 1)
        self.assertFalse(local.exists())

    @unittest.skipUnless(os.name == "nt", "Cache externe Windows")
    def test_external_missing_marker_or_disk_never_falls_back_to_local_cache(self):
        local = self.segment()
        target = self.external()
        (target / V.MARKER_NAME).unlink()
        with self.assertRaises(C.SafetyError):
            C.cleanup(self.root, apply=True, now=self.now)
        with patch.object(V, "_fixed_ntfs_volume", side_effect=V.VideoCacheError("L absent")):
            with self.assertRaises(C.SafetyError):
                C.cleanup(self.root, apply=True, now=self.now)
        self.assertTrue(local.exists())

    @unittest.skipUnless(os.name == "nt", "Suppression exclusive Windows")
    def test_only_stale_md5_part_is_removed_recent_and_unknown_parts_stay(self):
        stale = self.segment().with_suffix(".part")
        (self.hls / ("a" * 32 + ".ts")).rename(stale)
        fresh = self.segment("b", age=30).with_suffix(".part")
        (self.hls / ("b" * 32 + ".ts")).rename(fresh)
        unknown = self.hls / "x.part"
        unknown.write_bytes(b"unknown stays")
        os.utime(unknown, (0, 0))
        result = C.cleanup(self.root, apply=True, now=self.now)
        self.assertEqual(result["deleted"], 1)
        self.assertFalse(stale.exists())
        self.assertTrue(fresh.exists())
        self.assertEqual(unknown.read_bytes(), b"unknown stays")

    @unittest.skipUnless(os.name == "nt", "Protection des .part ouverts")
    def test_open_stale_md5_part_is_preserved(self):
        stale = self.segment().with_suffix(".part")
        (self.hls / ("a" * 32 + ".ts")).rename(stale)
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                                      wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
        kernel.CreateFileW.restype = wintypes.HANDLE
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        handle = kernel.CreateFileW(str(stale), 0x80000000, 1, None, 3, 0, None)
        self.assertNotEqual(handle, wintypes.HANDLE(-1).value)
        try:
            result = C.cleanup(self.root, apply=True, now=self.now)
            self.assertEqual(result["deleted"], 0)
            self.assertEqual(len(result["skipped"]), 1)
            self.assertTrue(stale.exists())
        finally:
            kernel.CloseHandle(handle)

    @unittest.skipUnless(os.name == "nt", "Garantie de partage Windows")
    def test_open_segment_is_protected(self):
        old = self.segment()
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                                      wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
        kernel.CreateFileW.restype = wintypes.HANDLE
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        handle = kernel.CreateFileW(str(old), 0x80000000, 1, None, 3, 0, None)
        self.assertNotEqual(handle, wintypes.HANDLE(-1).value)
        try:
            result = C.cleanup(self.root, apply=True, now=self.now)
            self.assertEqual(result["deleted"], 0)
            self.assertEqual(len(result["skipped"]), 1)
            self.assertTrue(old.exists())
        finally:
            kernel.CloseHandle(handle)

    @unittest.skipUnless(os.name == "nt", "Effacement Windows")
    def test_changed_or_replaced_segment_is_protected(self):
        old = self.segment()
        entry = C.build_plan(self.root, now=self.now)["candidates"][0]
        os.utime(old, (self.now, self.now))
        with self.assertRaises(C.SafetyError):
            C.delete_candidate(self.root, entry, now=self.now)
        self.assertTrue(old.exists())
        # Identite remplacee, meme taille et date : l'inode est aussi verifie.
        old.unlink()
        self.segment(age=7 * 3600)
        # NTFS peut recycler un identifiant ; creer une autre entree l'evite.
        replacement = self.hls / ("d" * 32 + ".ts")
        replacement.write_bytes(b"X" * 376)
        os.utime(replacement, ns=(entry["mtime_ns"], entry["mtime_ns"]))
        os.replace(replacement, old)
        with self.assertRaises(C.SafetyError):
            C.delete_candidate(self.root, entry, now=self.now)
        self.assertTrue(old.exists())

    @unittest.skipUnless(os.name == "nt", "Jonction Windows")
    def test_junction_cache_is_rejected(self):
        import subprocess
        other = Path(self.temp.name) / "outside"
        other.mkdir()
        self.hls.rmdir()
        made = subprocess.run(["cmd", "/c", "mklink", "/J", str(self.hls), str(other)], capture_output=True)
        self.assertEqual(made.returncode, 0)
        try:
            with self.assertRaises(C.SafetyError):
                C.cleanup(self.root, apply=True)
        finally:
            os.rmdir(self.hls)  # Retire uniquement le lien lui-meme.
        self.assertTrue(other.exists())

    def test_server_missing_segment_regenerates_instead_of_trusting_completed_job(self):
        source = (Path(__file__).resolve().parents[1] / "server.py").read_text(encoding="utf-8")
        tree = ast.parse(source)
        names = {"_ts_valid", "_hls_cached", "api_hls_seg"}
        functions = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in names]
        for node in functions:
            node.decorator_list = []
        media = self.root / "original.mkv"
        media.write_bytes(b"original stays")
        cached = self.hls / ("f" * 32 + ".ts")
        calls = []
        payload = b"G" * 376
        def build(*args, **kwargs):
            calls.append(args[1])
            cached.write_bytes(payload)
            return payload
        class Response:
            def __init__(self, data, **kwargs):
                self.data = data
        class Thread:
            def __init__(self, **kwargs):
                pass
            def start(self):
                pass
        env = {"Path": Path, "request": types.SimpleNamespace(args={"path": str(media), "i": "5"}),
               # Le préchargement n'est pas le sujet ici : il est neutralisé.
               "media_storage": types.SimpleNamespace(exists=lambda *a: True),
               "_pick_audio_idx": lambda *a: None, "_probe_duration": lambda *a: 600.0,
               "_HLS_SEG": 6.0, "_hls_viewer": lambda: "test", "_hls_set_target": lambda *a, **k: None,
               "_schedule_hls_prefetch": lambda *a: None, "_HlsDemand": contextlib.nullcontext,
               "abort": lambda code: self.fail(f"Unexpected abort {code}"),
               "_effective_quality": lambda *a: "native", "_client_hevc_ok": lambda: False,
               "_client_is_lan": lambda: True, "_file_sig": lambda *a: (1, 1),
               "_hls_seg_file": lambda *a: cached, "_HLS_DIR": self.hls, "_HLS_PREFETCH": 3,
               "_hls_gc_tick": 0, "_HLS_SEM": None, "_HLS_PRE_SEM": None,
               "_hls_touch": lambda *a: None, "_is_readable": lambda *a: True,
               "_hls_prepare_cache": lambda: self.hls,
               "_hls_build_seg": build, "_hls_wait_seg": lambda *a: self.fail("Builder succeeded"),
               "threading": types.SimpleNamespace(Thread=Thread), "Response": Response,
               "send_file": lambda *a, **k: self.fail("Missing cache must be rebuilt"),
               "_UNREADABLE_MSG": "unreadable", "_hls_gc": lambda: None}
        exec(compile(ast.Module(body=functions, type_ignores=[]), "server-hls-isolated", "exec"), env)
        self.assertFalse(cached.exists())
        # A done flag from another subsystem is intentionally irrelevant here.
        env["completed_job"] = types.SimpleNamespace(done=True)
        response = env["api_hls_seg"]()
        self.assertEqual(response.data, payload)
        self.assertEqual(calls, [5])
        self.assertEqual(media.read_bytes(), b"original stays")


if __name__ == "__main__":
    unittest.main(verbosity=2)
