"""Tests isolés du moteur : aucune DB, archive ou configuration de production."""
from contextlib import closing
from datetime import datetime, timedelta, timezone
import importlib.util
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest import mock
import zipfile

spec = importlib.util.spec_from_file_location("cv_backup", Path(__file__).with_name("cinevault_backup.py"))
B = importlib.util.module_from_spec(spec)
spec.loader.exec_module(B)


class BackupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cv-backup-test-")
        self.base = Path(self.temp.name)
        self.root = self.base / "project"
        self.root.mkdir()
        (self.root / "app").mkdir()
        (self.root / "server.py").write_text("# test fixture only\n", encoding="utf-8")
        (self.root / "requirements.txt").write_text("flask\n", encoding="utf-8")
        (self.root / "cache" / "radio").mkdir(parents=True)
        self.writers = []
        for relative in B.DATABASES:
            path = self.root / relative
            db = sqlite3.connect(path)
            self.writers.append(db)
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("CREATE TABLE useful(id INTEGER PRIMARY KEY, value TEXT)")
            db.execute("INSERT INTO useful(value) VALUES ('committed-in-WAL')")
            if path.name == "movies.db":
                db.execute("CREATE TABLE images(url TEXT, data BLOB)")
                db.execute("INSERT INTO images VALUES ('demo', randomblob(8192))")
                db.execute("CREATE TABLE movies(id INTEGER, images_cached INTEGER)")
                db.execute("INSERT INTO movies VALUES (1,1)")
                db.execute("CREATE TABLE api_cache(key TEXT, data TEXT)")
                db.execute("INSERT INTO api_cache VALUES ('metadata', 'preserve-me')")
            if path.name == "segments.db":
                db.execute("CREATE TABLE fingerprints(id INTEGER, fp BLOB)")
                db.execute("INSERT INTO fingerprints VALUES (1, randomblob(8192))")
                db.execute("CREATE TABLE segments(kind TEXT, start REAL)")
                db.execute("INSERT INTO segments VALUES ('intro', 42)")
            db.commit()
        for relative, data in (("static/uploads/avatars/demo.png", b"private-avatar"),
                               ("static_next/js/music.js", b"const realApp = true;"),
                               ("keystores/demo.keystore", b"private-signing-key"),
                               ("desktop_app/main.js", b"// actual source"),
                               ("desktop_app/node_modules/heavy.bin", b"dependency"),
                               ("flutter_app/android/app/src/main/demo.kt", b"// android source"),
                               ("flutter_app/android/app/build/heavy.bin", b"build output"),
                               ("cache/hls/live.ts", b"must remain in production"),
                               ("cache/music_lyrics/demo.lrc", b"[00:01]lyric"),
                               ("_backup_avant_test/old.db", b"historic unknown")):
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        self.destination = self.base / "backups"
        self.config = B.load_config(destination=self.destination)
        self.config["minimum_free_mb"] = 64
        self.now = datetime.now(timezone.utc)

    def tearDown(self):
        for writer in self.writers:
            writer.close()
        self.temp.cleanup()

    def backup(self, **kwargs):
        return B.create_backup(self.root, self.config, **kwargs)

    def test_plan_is_read_only_and_allowlist(self):
        planned = B.plan(self.root, self.config)
        names = {f["path"] for f in planned["files"]}
        self.assertFalse(self.destination.exists())
        self.assertIn("cache/users.db", names)
        self.assertIn("static/uploads/avatars/demo.png", names)
        self.assertIn("keystores/demo.keystore", names)
        self.assertIn("cache/music_lyrics/demo.lrc", names)
        self.assertNotIn("desktop_app/node_modules/heavy.bin", names)
        self.assertNotIn("flutter_app/android/app/build/heavy.bin", names)
        self.assertNotIn("cache/hls/live.ts", names)
        self.assertFalse(any(name.endswith(("-wal", "-shm")) for name in names))
        self.assertFalse(any(name.startswith("_backup") for name in names))

    def test_wal_snapshot_restore_and_live_data_unchanged(self):
        self.writers[0].execute("INSERT INTO useful(value) VALUES ('uncommitted')")
        before = [(db.execute("SELECT COUNT(*) FROM useful").fetchone()[0]) for db in self.writers]
        result = self.backup()
        restored = self.base / "restore"
        B.restore_archive(Path(result["archive"]), restored)
        self.assertTrue((restored / "manifest.json").is_file())
        self.assertFalse((restored / ".cinevault-restauration-incomplete").exists())
        for relative in B.DATABASES:
            with closing(sqlite3.connect(restored / relative)) as db:
                self.assertEqual(db.execute("SELECT value FROM useful").fetchall(), [("committed-in-WAL",)])
                self.assertEqual(db.execute("PRAGMA integrity_check").fetchall(), [("ok",)])
        with closing(sqlite3.connect(restored / "cache/movies.db")) as db:
            self.assertEqual(db.execute("SELECT COUNT(*) FROM images").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT images_cached FROM movies").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT data FROM api_cache").fetchone()[0], "preserve-me")
        with closing(sqlite3.connect(restored / "cache/segments.db")) as db:
            self.assertEqual(db.execute("SELECT COUNT(*) FROM fingerprints").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT start FROM segments").fetchone()[0], 42)
        self.assertEqual(before, [db.execute("SELECT COUNT(*) FROM useful").fetchone()[0] for db in self.writers])
        self.assertEqual(self.writers[0].execute("SELECT COUNT(*) FROM images").fetchone()[0], 1)
        self.assertEqual(self.writers[3].execute("SELECT COUNT(*) FROM fingerprints").fetchone()[0], 1)
        self.assertFalse(list(self.destination.glob(".cv-backup-stage-*")))
        self.assertFalse(list(self.destination.glob("**/*.partial")))

    def test_weekly_retry_reuses_verified_archive(self):
        first = self.backup(once_per_week=True)
        second = self.backup(once_per_week=True)
        self.assertEqual(first["archive"], second["archive"])
        self.assertTrue(second["already_completed_this_week"])
        self.assertEqual(len(list(self.destination.glob("**/*.zip"))), 1)
        third = self.backup()
        self.assertNotEqual(first["archive"], third["archive"])

    def test_weekly_schedule_is_not_skipped_by_earlier_same_week_backup(self):
        thursday = datetime(2026, 10, 15, 12, tzinfo=timezone.utc)
        first = self.backup(now=thursday, once_per_week=True)
        retry = self.backup(now=thursday + timedelta(hours=1), once_per_week=True)
        self.assertEqual(first["archive"], retry["archive"])
        sunday = self.backup(now=thursday + timedelta(days=3), once_per_week=True)
        self.assertNotEqual(first["archive"], sunday["archive"])
        self.assertNotIn("already_completed_this_week", sunday)
        # Une date future n'autorise jamais à omettre une sauvegarde actuelle.
        earlier = self.backup(now=thursday - timedelta(hours=1), once_per_week=True)
        self.assertNotEqual(first["archive"], earlier["archive"])

    def test_retention_requires_new_backup_and_keeps_two_each_past_month(self):
        month_start = self.now.replace(day=1, hour=12, minute=0, second=0, microsecond=0)
        old_end = month_start - timedelta(days=1)
        old = [self.backup(now=old_end - timedelta(days=i)) for i in (20, 12, 7, 0)]
        current = [self.backup(now=self.now - timedelta(seconds=i)) for i in (2, 1)]
        unknown = Path(old[0]["archive"]).with_name("unknown-user.zip")
        unknown.write_bytes(b"preserve unknown")
        dry = B.prune_archives(self.root, self.config)
        self.assertEqual(len(dry["would_delete"]), 2)
        self.assertEqual(dry["deleted"], [])
        with self.assertRaises(B.BackupError):
            B.prune_archives(self.root, self.config, apply=True)
        new = self.backup(prune=True)
        self.assertEqual(len(new["retention"]["deleted"]), 2)
        self.assertEqual(len(list(self.destination.glob(old_end.strftime("%Y-%m") + "/**/*.zip"))), 3)
        self.assertTrue(unknown.exists())
        for item in old[-2:] + current + [new]:
            self.assertTrue(Path(item["archive"]).exists())

    def test_corrupt_archive_is_never_rotated_or_reused(self):
        first = self.backup(once_per_week=True)
        path = Path(first["archive"])
        data = bytearray(path.read_bytes())
        data[len(data) // 2] ^= 1
        path.write_bytes(data)
        with self.assertRaises(B.BackupError):
            B.verify_archive(path)
        second = self.backup(once_per_week=True)
        self.assertNotEqual(first["archive"], second["archive"])
        dry = B.prune_archives(self.root, self.config)
        self.assertEqual(len(dry["ignored"]), 1)
        self.assertTrue(path.exists())

    def test_no_overwrite_and_path_guards(self):
        with self.assertRaises(B.BackupError):
            B.resolve_roots(self.root, dict(self.config, backup_root=str(self.root / "bad")))
        with self.assertRaises(B.BackupError):
            B.within(self.root, self.destination)
        self.assertFalse(B.valid_member("../escape"))
        self.assertFalse(B.valid_member("cache/CON.db"))
        self.assertFalse(B.valid_member("C:/escape"))
        self.assertFalse(B.valid_member("cache/file. "))
        result = self.backup()
        target = self.base / "exists"
        target.mkdir()
        sentinel = target / "sentinel"
        sentinel.write_text("stay")
        with self.assertRaises(B.BackupError):
            B.restore_archive(Path(result["archive"]), target)
        self.assertEqual(sentinel.read_text(), "stay")
        marker = self.destination / B.MARKER
        bad = B.read_json(marker)
        bad["source_id"] = "other-project"
        B.atomic_json(marker, bad)
        with self.assertRaises(B.BackupError):
            self.backup()

    def test_insufficient_space_and_failed_snapshot_never_publish_or_prune(self):
        existing = self.backup()
        disk = B.shutil.disk_usage(self.destination)
        with mock.patch.object(B.shutil, "disk_usage", return_value=type(disk)(disk.total, disk.used, 0)):
            with self.assertRaises(B.BackupError):
                self.backup(prune=True)
        with mock.patch.object(B, "snapshot_database", side_effect=B.BackupError("fixture failure")):
            with self.assertRaises(B.BackupError):
                self.backup(prune=True)
        self.assertTrue(Path(existing["archive"]).is_file())
        self.assertEqual(len(list(self.destination.glob("**/*.zip"))), 1)
        self.assertFalse(list(self.destination.glob(".cv-backup-stage-*")))
        self.assertFalse(list(self.destination.glob("**/*.partial")))

    def test_shared_lock_and_links_are_refused(self):
        with B.maintenance_lock(self.root):
            with self.assertRaises(B.BackupError):
                self.backup()
        other = self.base / "outside"
        other.mkdir()
        link = self.root / "static" / "linked"
        try:
            link.symlink_to(other, target_is_directory=True)
        except OSError:
            self.skipTest("Symbolic-link privilege unavailable; Windows reparse-attribute check remains covered by code audit")
        with self.assertRaises(B.BackupError):
            B.inventory(self.root)

    def test_unreadable_source_directory_aborts_instead_of_omitting(self):
        original = B.os.walk

        def denied(path, **kwargs):
            if str(path).endswith("static_next"):
                kwargs["onerror"](PermissionError("unreadable fixture"))
            yield from original(path, **kwargs)

        with mock.patch.object(B.os, "walk", side_effect=denied):
            with self.assertRaises(PermissionError):
                B.plan(self.root, self.config)
        self.assertFalse(self.destination.exists())

    def test_zip_size_mismatch_rejected_before_extraction(self):
        result = self.backup()
        manipulated = self.base / "manipulated.zip"
        with zipfile.ZipFile(result["archive"]) as original, zipfile.ZipFile(manipulated, "w") as changed:
            for name in original.namelist():
                data = original.read(name)
                if name == B.MANIFEST:
                    manifest = json.loads(data)
                    manifest["files"][0]["bytes"] += 1
                    data = B.json_bytes(manifest)
                changed.writestr(name, data)
        with self.assertRaisesRegex(B.BackupError, "Taille décompressée"):
            B.verify_archive(manipulated, require_sidecar=False)
        self.assertFalse(list(self.base.glob(".verify-db-*")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
