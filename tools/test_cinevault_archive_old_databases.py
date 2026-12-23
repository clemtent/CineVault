"""Archivage des anciennes DB teste uniquement sur de minuscules fixtures."""
import contextlib
import ctypes
from ctypes import wintypes
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch
import zipfile

import cinevault_archive_old_databases as A


@unittest.skipUnless(os.name == "nt", "Verrous exclusifs Windows")
class ArchiveOldDatabasesTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cv-old-databases-")
        self.base = Path(self.temp.name)
        self.root = self.base / "project"
        self.root.mkdir()
        (self.root / "server.py").write_text("# isolated fixture", encoding="utf-8")
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        self.destination = self.base / "archive"
        groups = []
        for source, names in A.ALLOWED.items():
            entries = []
            for name in names or (None,):
                relative = f"{source}/{name}" if name else source
                path = self.root / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes((relative + " preserved").encode())
                os.utime(path, (time.time() - 40 * 86400,) * 2)
                info = path.stat()
                entries.append({"path": relative, "bytes": info.st_size,
                                "mtime_ns": info.st_mtime_ns, "inode": info.st_ino})
            groups.append({"path": source, "files": entries})
        self.plan = {"project": str(self.root), "candidates": groups,
                     "total_bytes": sum(row["bytes"] for group in groups for row in group["files"])}
        self.live = self.root / "cache/users.db"
        self.live.write_bytes(b"live DB remains")

    def tearDown(self):
        if self.base.resolve().parent != Path(tempfile.gettempdir()).resolve():
            raise RuntimeError("Racine temporaire invalide")
        self.temp.cleanup()

    def test_plan_does_not_create_destination_or_remove_source(self):
        result = A.archive(self.root, self.plan, self.destination)
        self.assertTrue(result["dry_run"])
        self.assertEqual(result["files"], 12)
        self.assertEqual(result["removed_bytes"], 0)
        self.assertFalse(self.destination.exists())
        self.assertTrue(all((self.root / name).exists() for name in A.expected_files()))

    def test_verified_archive_preserves_all_dates_and_removes_only_exact_old_files(self):
        expected = {name: (self.root / name).read_bytes() for name in A.expected_files()}
        result = A.archive(self.root, self.plan, self.destination, apply=True)
        self.assertTrue(result["ok"])
        self.assertTrue(result["source_removed"])
        self.assertEqual(result["removed_bytes"], self.plan["total_bytes"])
        self.assertFalse(any((self.root / name).exists() for name in A.expected_files()))
        self.assertEqual(self.live.read_bytes(), b"live DB remains")
        archive = Path(result["zip"])
        self.assertEqual(hashlib.sha256(archive.read_bytes()).hexdigest(), result["sha256"])
        with zipfile.ZipFile(archive) as zipped:
            self.assertIsNone(zipped.testzip())
            for name, content in expected.items():
                self.assertEqual(zipped.read(name), content)
            manifest = json.loads(zipped.read(A.ZIP_MANIFEST))
            self.assertEqual(set(manifest["sources"]), set(A.ALLOWED))
        receipt = json.loads(archive.with_suffix(".zip.receipt.json").read_text(encoding="utf-8"))
        self.assertTrue(receipt["verified"] and receipt["source_removed"])

    def test_live_database_in_plan_is_rejected(self):
        self.plan["candidates"][0]["files"][0]["path"] = "cache/users.db"
        with self.assertRaises(A.SafetyError):
            A.archive(self.root, self.plan, self.destination, apply=True)
        self.assertTrue(self.live.exists())
        self.assertFalse(self.destination.exists())

    def test_changed_or_extra_source_file_is_rejected(self):
        first = self.plan["candidates"][0]["files"][0]["path"]
        (self.root / first).write_bytes(b"changed")
        with self.assertRaises(A.SafetyError):
            A.archive(self.root, self.plan, self.destination, apply=True)
        self.assertTrue((self.root / first).exists())
        self.assertFalse(self.destination.exists())

    def test_open_source_prevents_every_removal(self):
        path = self.root / self.plan["candidates"][1]["files"][0]["path"]
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                                      wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
        kernel.CreateFileW.restype = wintypes.HANDLE
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        handle = kernel.CreateFileW(str(path), 0x80000000, 1, None, 3, 0, None)
        self.assertNotEqual(handle, wintypes.HANDLE(-1).value)
        try:
            with self.assertRaises(OSError):
                A.archive(self.root, self.plan, self.destination, apply=True)
            self.assertTrue(all((self.root / name).exists() for name in A.expected_files()))
            self.assertFalse(list(self.destination.glob("*.zip")))
        finally:
            kernel.CloseHandle(handle)

    def test_failed_zip_verification_never_removes_sources(self):
        with patch.object(A, "verify_zip", side_effect=A.SafetyError("CRC/SHA mismatch")):
            with self.assertRaises(A.SafetyError):
                A.archive(self.root, self.plan, self.destination, apply=True)
        self.assertTrue(all((self.root / name).exists() for name in A.expected_files()))
        self.assertFalse(list(self.destination.glob("*.zip")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
