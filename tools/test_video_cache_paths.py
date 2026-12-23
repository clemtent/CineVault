"""Configuration du cache externe sur un volume temporaire, jamais sur L:."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.core import video_cache as V


@unittest.skipUnless(os.name == "nt", "Volume Windows fixe NTFS")
class VideoCachePathsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cv-cache-paths-")
        self.base = Path(self.temp.name)
        self.root = self.base / "project"
        self.root.mkdir()
        (self.root / "server.py").write_text("# fixture", encoding="utf-8")
        self.external = self.base / "cache video cinevault"
        self.config_path = self.root / V.CONFIG_RELATIVE
        self.config = {"version": 1, "root": str(self.external),
                       "owner": "4bfa874e-c7c7-495c-9502-279139459dd8", "hls_subfolder": "hls"}

    def tearDown(self):
        if self.base.resolve().parent != Path(tempfile.gettempdir()).resolve():
            raise RuntimeError("Racine temporaire inattendue")
        self.temp.cleanup()

    def save(self, config=None):
        self.config_path.parent.mkdir(parents=True, exist_ok=True)
        self.config_path.write_text(json.dumps(self.config if config is None else config), encoding="utf-8")

    def test_absent_config_keeps_legacy_without_creating_it(self):
        legacy = self.root / "cache/hls"
        self.assertEqual(V.configured_hls_dir(self.root), legacy)
        self.assertEqual(V.validated_hls_dir(self.root), legacy)
        self.assertFalse(legacy.exists())
        self.assertEqual(V.ensure_hls_dir(self.root), legacy)
        self.assertTrue(legacy.is_dir())
        self.assertFalse((legacy / V.MARKER_NAME).exists())

    def test_configured_path_is_lexical_and_does_not_probe_external_volume(self):
        self.save()
        with patch.object(V, "_fixed_ntfs_volume", side_effect=AssertionError("Unexpected volume probe")):
            self.assertEqual(V.configured_hls_dir(self.root), self.external / "hls")
        self.assertFalse(self.external.exists())

    def test_validated_missing_target_is_read_only_and_ensure_creates_owned_folder(self):
        self.save()
        target = self.external / "hls"
        self.assertEqual(V.validated_hls_dir(self.root), target)
        self.assertFalse(self.external.exists())
        self.assertEqual(V.ensure_hls_dir(self.root), target)
        marker = json.loads((target / V.MARKER_NAME).read_text(encoding="utf-8"))
        self.assertEqual(marker, {"version": 1, "owner": self.config["owner"], "role": "hls"})
        self.assertEqual(V.validated_hls_dir(self.root), target)
        self.assertEqual(V.ensure_hls_dir(self.root), target)
        self.assertFalse((self.root / "cache").exists())

    def test_existing_empty_target_needs_marker_for_validation_but_explicit_ensure_can_claim_it(self):
        self.save()
        target = self.external / "hls"
        target.mkdir(parents=True)
        with self.assertRaises(V.VideoCacheError):
            V.validated_hls_dir(self.root)
        self.assertEqual(list(target.iterdir()), [])
        V.ensure_hls_dir(self.root)
        self.assertEqual(V.validated_hls_dir(self.root), target)

    def test_nonempty_unowned_folder_is_never_adopted(self):
        self.save()
        target = self.external / "hls"
        target.mkdir(parents=True)
        keep = target / ("a" * 32 + ".ts")
        keep.write_bytes(b"foreign cache")
        for action in (V.validated_hls_dir, V.ensure_hls_dir):
            with self.assertRaises(V.VideoCacheError):
                action(self.root)
        self.assertEqual(keep.read_bytes(), b"foreign cache")
        self.assertFalse((target / V.MARKER_NAME).exists())

    def test_invalid_or_foreign_marker_never_gets_overwritten(self):
        self.save()
        target = V.ensure_hls_dir(self.root)
        marker = target / V.MARKER_NAME
        good = {"version": 1, "owner": self.config["owner"], "role": "hls"}
        for bad in ({**good, "role": "db"}, {**good, "owner": "other"},
                    {**good, "extra": True}, {**good, "version": True}, []):
            marker.write_text(json.dumps(bad), encoding="utf-8")
            for action in (V.validated_hls_dir, V.ensure_hls_dir):
                with self.assertRaises(V.VideoCacheError):
                    action(self.root)
            self.assertEqual(json.loads(marker.read_text(encoding="utf-8")), bad)

    def test_invalid_schema_and_broad_ambiguous_or_project_roots_are_rejected(self):
        for bad in ({**self.config, "version": 2}, {**self.config, "version": True},
                    {**self.config, "owner": "not-a-uuid"}, {**self.config, "hls_subfolder": ".."},
                    {**self.config, "extra": 1}, {**self.config, "root": "L:\\"},
                    {**self.config, "root": "L:cache video cinevault"},
                    {**self.config, "root": r"\\server\share\cache video cinevault"},
                    {**self.config, "root": r"L:\other\..\cache video cinevault"},
                    {**self.config, "root": str(self.root / "cache video cinevault")},
                    {**self.config, "root": str(self.base / "cache video cinevault ")}):
            self.save(bad)
            with self.subTest(bad=bad), self.assertRaises(V.VideoCacheError):
                V.configured_hls_dir(self.root)
        self.assertFalse(self.external.exists())

    def test_duplicate_or_malformed_json_does_not_silently_fall_back(self):
        self.save()
        for text in ('{"version":1,"version":1}', "{", "[]"):
            self.config_path.write_text(text, encoding="utf-8")
            with self.assertRaises(V.VideoCacheError):
                V.configured_hls_dir(self.root)
        self.assertFalse((self.root / "cache").exists())

    def test_missing_or_rejected_volume_does_not_create_local_fallback(self):
        self.save()
        with patch.object(V, "_fixed_ntfs_volume", side_effect=V.VideoCacheError("L absent")):
            for action in (V.validated_hls_dir, V.ensure_hls_dir):
                with self.assertRaises(V.VideoCacheError):
                    action(self.root)
        self.assertFalse(self.external.exists())
        self.assertFalse((self.root / "cache").exists())

    def test_external_junction_is_rejected(self):
        self.save()
        outside = self.base / "outside"
        outside.mkdir()
        result = subprocess.run(["cmd", "/c", "mklink", "/J", str(self.external), str(outside)], capture_output=True)
        self.assertEqual(result.returncode, 0)
        try:
            for action in (V.validated_hls_dir, V.ensure_hls_dir):
                with self.assertRaises(V.VideoCacheError):
                    action(self.root)
            self.assertFalse((outside / "hls").exists())
        finally:
            os.rmdir(self.external)

    def test_simultaneous_ensure_publishes_one_complete_marker_without_leftover_temps(self):
        self.save()
        barrier = threading.Barrier(2)
        link = os.link
        def simultaneous(source, destination):
            barrier.wait(timeout=5)
            return link(source, destination)
        with patch.object(V.os, "link", side_effect=simultaneous), ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(V.ensure_hls_dir, [self.root, self.root]))
        self.assertEqual(results, [self.external / "hls"] * 2)
        self.assertEqual(V.validated_hls_dir(self.root), results[0])
        self.assertEqual(list(self.external.iterdir()), [self.external / "hls"])
        self.assertEqual(len(list(results[0].iterdir())), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
