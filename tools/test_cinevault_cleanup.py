"""Tests du tri sur un depot temporaire, sans acces au lecteur Q ni au vrai projet."""
from pathlib import Path
import contextlib
import hashlib
import importlib.util
import io
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch
import zipfile

SPEC = importlib.util.spec_from_file_location("cleanup_under_test", Path(__file__).with_name("cinevault_cleanup.py"))
C = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(C)


class CleanupTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cv-cleanup-")
        self.base = Path(self.temp.name)
        self.root = self.base / "project"
        self.root.mkdir()
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        (self.root / "server.py").write_text("# server fixture\n", encoding="utf-8")
        (self.root / "desktop_app").mkdir()
        (self.root / "desktop_app/package.json").write_text('{"version":"1.0.5"}', encoding="utf-8")
        self.archives = self.base / "archives"
        self.old_time = time.time() - 95 * 86400
        self.processes = patch.object(C, "busy_processes", return_value=[])
        self.processes.start()

    def tearDown(self):
        self.processes.stop()
        if self.base.resolve().parent != Path(tempfile.gettempdir()).resolve():
            raise RuntimeError("Dossier temporaire hors cible, suppression refusee")
        self.temp.cleanup()

    def old(self, relative, content="generated", directory=True):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        if directory:
            path.mkdir()
            (path / "payload.bin").write_text(content, encoding="utf-8")
            os.utime(path / "payload.bin", (self.old_time, self.old_time))
        else:
            path.write_text(content, encoding="utf-8")
        os.utime(path, (self.old_time, self.old_time))
        return path

    def backups(self):
        for stamp in ["20260101", "20260201", "20260301", "20260401"]:
            self.old("_backup_avant_test_" + stamp)

    def plan(self):
        return C.build_plan(self.root, self.archives)

    def test_dry_run_does_not_write_and_keeps_two_per_family(self):
        self.backups()
        self.old("_backup_autre_20260101")
        plan = self.plan()
        self.assertEqual([item["path"] for item in plan["candidates"]], ["_backup_avant_test_20260201", "_backup_avant_test_20260101"])
        self.assertFalse(self.archives.exists())
        self.assertFalse((self.root / "logs").exists())
        self.assertTrue((self.root / "_backup_avant_test_20260101").exists())

    def test_recent_backup_and_recent_nested_directory_are_kept(self):
        self.backups()
        fresh = self.root / "_backup_avant_test_20260101/fresh"
        fresh.mkdir()
        os.utime(fresh.parent, (self.old_time, self.old_time))
        plan = self.plan()
        self.assertNotIn("_backup_avant_test_20260101", [item["path"] for item in plan["candidates"]])
        with self.assertRaises(C.SafetyError):
            C.build_plan(self.root, self.archives, min_age_days=29)

    def test_exes_keep_two_latest_current_generic_and_apk_outputs(self):
        for version in ["1.0.1", "1.0.2", "1.0.5", "1.0.6", "1.0.7"]:
            self.old("dist/windows/CineVault-Windows-" + version + ".exe", directory=False)
        self.old("dist/windows/CineVault-Windows.exe", directory=False)
        self.old("flutter_app/build/app/outputs/flutter-apk/app-release.apk", directory=False)
        self.old(C.BUILD_PATHS[0])
        names = {item["path"] for item in self.plan()["candidates"]}
        self.assertEqual(names, {"dist/windows/CineVault-Windows-1.0.1.exe", "dist/windows/CineVault-Windows-1.0.2.exe", C.BUILD_PATHS[0]})

    def test_unknown_version_protects_all_exes(self):
        (self.root / "desktop_app/package.json").write_text("invalid", encoding="utf-8")
        for version in ["1.0.1", "1.0.2", "1.0.3"]:
            self.old("dist/windows/CineVault-Windows-" + version + ".exe", directory=False)
        self.assertFalse(self.plan()["candidates"])

    def test_backup_features_share_broad_categories_and_tool_constants_are_not_runtime_refs(self):
        for feature, stamp in [("a", "20260101"), ("b", "20260201"), ("c", "20260301"), ("d", "20260401")]:
            self.old(f"_backup_avant_{feature}_{stamp}")
        self.old(C.BUILD_PATHS[0])
        (self.root / "tools").mkdir()
        (self.root / "tools/cinevault_cleanup.py").write_text('BUILD_PATHS = ["flutter_app/build/app/intermediates"]', encoding="utf-8")
        names = {item["path"] for item in self.plan()["candidates"]}
        self.assertEqual(names, {"_backup_avant_a_20260101", "_backup_avant_b_20260201", C.BUILD_PATHS[0]})

    def test_git_and_active_code_references_protect_candidates(self):
        self.backups()
        subprocess.run(["git", "-C", str(self.root), "add", "_backup_avant_test_20260101"], check=True)
        (self.root / "reference.py").write_text("target = '_backup_avant_test_20260201'", encoding="utf-8")
        plan = self.plan()
        self.assertFalse(plan["candidates"])
        self.assertTrue(any("Git" in item["reason"] for item in plan["kept"]))
        self.assertTrue(any("Reference" in item["reason"] for item in plan["kept"]))

    def test_junction_or_symlink_source_is_rejected(self):
        self.backups()
        target = self.base / "external"
        target.mkdir()
        linked = self.root / "_backup_avant_test_20260101/link"
        if os.name == "nt":
            result = subprocess.run(["cmd", "/c", "mklink", "/J", str(linked), str(target)], capture_output=True)
            if result.returncode:
                self.skipTest("Creation de jonction indisponible dans ce sandbox")
        else:
            linked.symlink_to(target, target_is_directory=True)
        try:
            plan = self.plan()
            self.assertNotIn("_backup_avant_test_20260101", [item["path"] for item in plan["candidates"]])
        finally:
            if os.name == "nt":
                linked.rmdir()
            else:
                linked.unlink()

    def test_apply_zip_integrity_and_month_idempotency(self):
        self.backups()
        plan = self.plan()
        result = C.apply_plan(plan)
        self.assertEqual(len(result["operations"]), 2)
        for operation in result["operations"]:
            self.assertTrue(operation["verified"])
            self.assertTrue(operation["sourceRemoved"])
            archive_path = Path(operation["zip"])
            self.assertEqual(C.file_hash(archive_path), operation["sha256"])
            with zipfile.ZipFile(archive_path) as archive:
                self.assertIsNone(archive.testzip())
                manifest = json.loads(archive.read(C.ZIP_MANIFEST))
                self.assertEqual(len(manifest["files"]), 1)
            self.assertFalse(Path(operation["source"]).exists())
        self.assertEqual(C.apply_plan(self.plan())["mode"], "already_complete")
        self.assertEqual(C.apply_plan(self.plan(), force=True)["mode"], "apply")

    def test_archive_failure_preserves_source_and_month_is_not_completed(self):
        self.backups()
        plan = self.plan()
        with patch.object(C, "verify_zip", side_effect=zipfile.BadZipFile("CRC failure")):
            result = C.apply_plan(plan)
        self.assertTrue(result["incomplete"])
        self.assertTrue((self.root / plan["candidates"][0]["path"]).exists())
        self.assertFalse(list((self.root / "logs/maintenance").glob("cleanup_monthly_*.json")))

    def test_stale_plan_and_busy_process_never_move(self):
        self.backups()
        plan = self.plan()
        (self.root / plan["candidates"][0]["path"] / "payload.bin").write_text("changed", encoding="utf-8")
        with self.assertRaises(C.SafetyError):
            C.apply_plan(plan)
        with patch.object(C, "busy_processes", return_value=["dart"]):
            with self.assertRaises(C.SafetyError):
                C.apply_plan(self.plan())
        self.assertFalse(self.archives.exists())

    def test_destinations_and_arbitrary_sources_are_rejected(self):
        with self.assertRaises(C.SafetyError):
            C.validate_archive_root(self.root, self.root)
        with self.assertRaises(C.SafetyError):
            C.validate_archive_root(self.root, self.root / "static/archive")
        for relative in ["server.py", "cache", "../external", "desktop_app/node_modules", ".git"]:
            with self.assertRaises(C.SafetyError):
                C.archive_one(self.root, relative, self.archives / "bad.zip", "bad")

    def test_initial_exact_bundle_can_be_verified_and_moved(self):
        source = self.old(C.INITIAL_FOLDER)
        destination = self.archives / "2026-10/Tri initial 20261015.zip"
        result = C.archive_one(self.root, C.INITIAL_FOLDER, destination, C.snapshot(source, self.root)["fingerprint"], initial=True)
        self.assertTrue(result["sourceRemoved"])
        self.assertTrue(destination.exists())
        with zipfile.ZipFile(destination) as archive:
            self.assertEqual(archive.read(C.INITIAL_FOLDER + "/payload.bin"), b"generated")

    def test_initial_wrong_source_and_existing_destination_are_rejected(self):
        self.old(C.INITIAL_FOLDER)
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            code = C.main(["archive-initial", "--project-root", str(self.root), "--source", str(self.root / "cache"), "--destination", str(self.archives / "bad.zip"), "--apply"])
        self.assertEqual(code, 2)
        self.archives.mkdir()
        destination = self.archives / "exists.zip"
        destination.write_bytes(b"existing")
        state = C.snapshot(self.root / C.INITIAL_FOLDER, self.root)
        with self.assertRaises(C.SafetyError):
            C.archive_one(self.root, C.INITIAL_FOLDER, destination, state["fingerprint"], initial=True)
        self.assertEqual(destination.read_bytes(), b"existing")

    def test_shared_maintenance_lock_rejects_overlap(self):
        with C.maintenance_lock(self.root):
            with self.assertRaises(C.SafetyError):
                with C.maintenance_lock(self.root):
                    self.fail("Deux entretiens en meme temps")

    def test_unreadable_source_is_never_silently_omitted(self):
        source = self.old(C.INITIAL_FOLDER)
        with patch.object(C.os, "scandir", side_effect=PermissionError("denied")):
            with self.assertRaises(PermissionError):
                C.snapshot(source, self.root)

    def test_nested_git_repository_or_worktree_is_never_archived(self):
        self.backups()
        (self.root / "_backup_avant_test_20260101/.git").write_text("gitdir: somewhere", encoding="utf-8")
        (self.root / "_backup_avant_test_20260201/.git").mkdir()
        plan = self.plan()
        self.assertFalse(plan["candidates"])
        self.assertEqual(len([item for item in plan["kept"] if "worktree imbrique" in item["reason"]]), 2)

    def test_lock_and_receipt_parent_junctions_are_refused(self):
        target = self.base / "external"
        target.mkdir()
        link = self.root / "logs"
        if os.name == "nt":
            result = subprocess.run(["cmd", "/c", "mklink", "/J", str(link), str(target)], capture_output=True)
            if result.returncode:
                self.skipTest("Creation de jonction indisponible")
        else:
            link.symlink_to(target, target_is_directory=True)
        try:
            with self.assertRaises(C.SafetyError):
                with C.maintenance_lock(self.root):
                    self.fail("Verrou dans un lien")
            with self.assertRaises(C.SafetyError):
                C.write_json(link / "receipt.json", {"x": 1})
            self.assertFalse(list(target.iterdir()))
        finally:
            if os.name == "nt":
                link.rmdir()
            else:
                link.unlink()

    @unittest.skipUnless(os.name == "nt", "Sortie tasklist et codec OEM propres a Windows")
    def test_tasklist_oem_bytes_and_invalid_output_fail_closed(self):
        # 0xff dans la memoire localisee n'est pas un octet UTF-8 valide.
        raw = b'"System Idle Process","0","Services","0","8 K"\r\n"electron.exe","1234","Console","1","123\xff456 K"\r\n'
        self.processes.stop()
        try:
            result = subprocess.CompletedProcess(["tasklist"], 0, stdout=raw, stderr=b"")
            with patch.object(C.subprocess, "run", return_value=result) as run:
                self.assertEqual(C.busy_processes(), ["electron"])
                self.assertFalse(run.call_args.kwargs.get("text", False))
            for output in [b"", None, b"INFO: inaccessible", b'"electron.exe","bad-pid","Console","1","8 K"', b'"electron.exe","1"']:
                result = subprocess.CompletedProcess(["tasklist"], 0, stdout=output, stderr=b"")
                with self.subTest(output=output), patch.object(C.subprocess, "run", return_value=result):
                    with self.assertRaises(C.SafetyError):
                        C.busy_processes()
        finally:
            self.processes.start()

    def test_real_zip_crc_corruption_is_detected(self):
        self.archives.mkdir()
        archive_path = self.archives / "corrupt.zip"
        payload = b"original payload"
        entries = [{"path": "payload.bin", "bytes": len(payload), "sha256": hashlib.sha256(payload).hexdigest()}]
        with zipfile.ZipFile(archive_path, "w", compression=zipfile.ZIP_STORED) as archive:
            archive.writestr("payload.bin", payload)
            archive.writestr(C.ZIP_MANIFEST, json.dumps({"files": entries}))
        with zipfile.ZipFile(archive_path, "r") as archive:
            info = archive.getinfo("payload.bin")
            offset = info.header_offset + 30 + len(info.filename.encode()) + len(info.extra)
        with archive_path.open("rb+") as stream:
            stream.seek(offset)
            byte = stream.read(1)
            stream.seek(offset)
            stream.write(bytes([byte[0] ^ 1]))
        with self.assertRaises(zipfile.BadZipFile):
            C.verify_zip(archive_path, entries)

    def test_snapshot_1000_files_resolves_roots_only_and_preserves_fingerprint(self):
        source = self.root / C.INITIAL_FOLDER
        for index in range(1000):
            file = source / f"group-{index // 100}" / f"file-{index:04}.bin"
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(b"benchmark payload")
        real_resolve = C.Path.resolve
        calls = []
        def counted(path, *args, **kwargs):
            calls.append(str(path))
            return real_resolve(path, *args, **kwargs)
        started = time.perf_counter()
        with patch.object(C.Path, "resolve", counted):
            first = C.snapshot(source, self.root)
        elapsed = time.perf_counter() - started
        second = C.snapshot(source, self.root)
        self.assertEqual(first["fingerprint"], second["fingerprint"])
        self.assertEqual(len(first["files"]), 1000)
        self.assertLessEqual(len(calls), 4)
        print(f"Snapshot benchmark : 1000 files, {elapsed:.3f}s, {len(calls)} resolve calls", file=C.sys.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
