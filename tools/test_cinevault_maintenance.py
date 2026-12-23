"""Tests du lanceur sans lancer sauvegarde, nettoyage ou tache Windows reelle."""
import contextlib
import datetime as dt
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import shutil
import unittest
import uuid
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("maintenance", Path(__file__).with_name("cinevault_maintenance.py"))
M = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(M)


class RunnerTests(unittest.TestCase):
    @contextlib.contextmanager
    def temp(self):
        # mkdir inherits the workspace ACL; TemporaryDirectory's restrictive
        # Windows mode is unreadable to the sandbox on this workstation.
        base = Path(__file__).resolve().parents[1] / "logs" / "maintenance-runner-tests"
        base.mkdir(parents=True, exist_ok=True)
        folder = base / ("run-" + uuid.uuid4().hex)
        folder.mkdir()
        try:
            yield str(folder)
        finally:
            if folder.exists():
                if folder.resolve().parent != base.resolve() or not folder.name.startswith("run-"):
                    raise RuntimeError("Unsafe test cleanup target")
                shutil.rmtree(folder)

    def test_backup_error_on_stderr_shows_the_real_reason(self):
        step = {"tool": "cinevault_backup.py"}
        failed = subprocess.CompletedProcess([], 1, stdout="", stderr='{"ok": false, "error": "Le lecteur de sauvegarde est indisponible ; aucune donnée supprimée"}\n')
        with self.assertRaises(RuntimeError) as caught:
            M.record_result(step, failed)
        self.assertIn("lecteur de sauvegarde est indisponible", str(caught.exception))
        self.assertNotIn("JSON invalide", str(caught.exception))
        self.assertIs(step["report"]["ok"], False)
        noise = subprocess.CompletedProcess([], 1, stdout="", stderr="Traceback: boom\n")
        with self.assertRaisesRegex(RuntimeError, "rapport JSON invalide"):
            M.record_result({"tool": "cinevault_backup.py"}, noise)
        stray = subprocess.CompletedProcess([], 0, stdout="", stderr='{"ok": true, "verified": true}\n')
        with self.assertRaisesRegex(RuntimeError, "rapport JSON invalide"):
            M.record_result({"tool": "cinevault_backup.py"}, stray)

    def test_weekly_and_monthly_commands_preserve_backup_first(self):
        self.assertEqual(M.commands("weekly", True)[0][-1], "--once-per-week")
        monthly = M.commands("monthly", True)
        self.assertIn("--prune", monthly[0])
        self.assertEqual(monthly[1][-2:], ["monthly", "--apply"])
        self.assertFalse(any("hls" in item for command in monthly for item in command))

    def test_hls_always_migrates_before_cleanup_with_explicit_apply(self):
        planned = M.commands("hls", False)
        applied = M.commands("hls", True)
        self.assertEqual(len(planned), 2)
        self.assertTrue(planned[0][3].endswith("cinevault_migrate_video_cache.py"))
        self.assertTrue(planned[1][3].endswith("cinevault_hls_cleanup.py"))
        self.assertEqual(planned[0][-2:], ["--max-seconds", "720"])
        for command in planned:
            self.assertNotIn("--apply", command)
        for command in applied:
            self.assertIn("--apply", command)
        self.assertEqual(applied[0][3], planned[0][3])
        self.assertEqual(applied[1], planned[1] + ["--apply"])
        with self.assertRaises(ValueError):
            M.commands("unknown", True)

    def test_all_plans_are_read_only(self):
        with self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run") as run, contextlib.redirect_stdout(io.StringIO()):
            for mode in ("weekly", "monthly", "hls"):
                self.assertEqual(M.run(mode, False), 0)
            run.assert_not_called()
            self.assertEqual(list(Path(folder).iterdir()), [])

    def test_hls_read_only_plan_prints_both_stages_without_running_tools(self):
        output = io.StringIO()
        with self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run") as run, contextlib.redirect_stdout(output):
            self.assertEqual(M.run("hls", False), 0)
            run.assert_not_called()
            self.assertEqual(list(Path(folder).iterdir()), [])
        plan = json.loads(output.getvalue())
        self.assertFalse(plan["apply"])
        self.assertEqual(len(plan["commands"]), 2)
        self.assertFalse(any("--apply" in command for command in plan["commands"]))

    def test_failed_backup_prevents_cleanup_and_records_failure(self):
        with self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run", return_value=subprocess.CompletedProcess([], 7, "", "destination unavailable")) as run, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(M.run("monthly", True), 1)
            self.assertEqual(run.call_count, 1)
            report = json.loads((Path(folder) / "logs/maintenance/monthly-last.json").read_text(encoding="utf-8"))
            self.assertFalse(report["ok"])
            self.assertEqual(report["steps"][0]["exit_code"], 7)

    def test_monthly_success_runs_in_original_order(self):
        results = [subprocess.CompletedProcess([], 0, json.dumps({'ok': True, 'verified': True}), ''),
                   subprocess.CompletedProcess([], 0, json.dumps({'mode': 'already_complete'}), '')]
        with self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run", side_effect=results) as run, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(M.run("monthly", True), 0)
            calls = [call.args[0] for call in run.call_args_list]
            self.assertEqual(len(calls), 2)
            self.assertTrue(calls[0][3].endswith("cinevault_backup.py"))
            self.assertTrue(calls[1][3].endswith("cinevault_cleanup.py"))
            self.assertEqual(run.call_args_list[0].kwargs["timeout"], 6 * 3600)

    def test_hls_structured_reports_are_compact_and_each_stage_has_short_timeout(self):
        migration = {"ok": True, "source": "C:/project/cache/hls", "target": "L:/cache video cinevault/hls",
                     "moved_files": 25000, "moved_bytes": 9_000_000_000, "remaining_bytes": 376,
                     "files": [{"name": "a" * 32 + ".ts"}] * 25000, "skipped_count": 2}
        cleanup = {"ok": True, "deleted": 2, "freed_bytes": 752, "remaining_bytes": 376,
                   "candidates": [{"name": "a" * 32 + ".ts"}] * 30000, "kept": [{"name": "b" * 32 + ".ts"}]}
        completed = [subprocess.CompletedProcess([], 0, json.dumps(payload), "") for payload in (migration, cleanup)]
        output = io.StringIO()
        with self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run", side_effect=completed) as run, contextlib.redirect_stdout(output):
            self.assertEqual(M.run("hls", True), 0)
            self.assertEqual(run.call_count, 2)
            self.assertTrue(all(call.kwargs["timeout"] == 900 for call in run.call_args_list))
            report_path = Path(folder) / "logs/maintenance/hls-last.json"
            report = json.loads(report_path.read_text(encoding="utf-8"))
            self.assertTrue(report["ok"])
            self.assertTrue(all(step["ok"] for step in report["steps"]))
            migrated = report["steps"][0]["report"]
            self.assertEqual(migrated["moved_bytes"], 9_000_000_000)
            self.assertEqual(migrated["files_count"], 25000)
            self.assertNotIn("files", migrated)
            detail = report["steps"][1]["report"]
            self.assertEqual(detail["freed_bytes"], 752)
            self.assertNotIn("candidates", detail)
            self.assertNotIn("kept", detail)
            self.assertEqual(detail["candidates_count"], 30000)
            self.assertTrue(all("output" not in step for step in report["steps"]))
            self.assertLess(len(output.getvalue()), 5000)
            self.assertTrue((report_path.parent / 'hls-schedule.json').is_file())
            self.assertFalse(any('.tmp-' in path.name for path in report_path.parent.iterdir()))

    def test_hls_failed_or_invalid_migration_blocks_cleanup(self):
        for payload in ("not JSON", '{"ok":false}', "[]"):
            with self.subTest(payload=payload), self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, payload, "")) as run, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(M.run("hls", True), 1)
                self.assertEqual(run.call_count, 1)
                report = json.loads((Path(folder) / "logs/maintenance/hls-last.json").read_text(encoding="utf-8"))
                self.assertFalse(report["ok"])
                self.assertFalse(report["steps"][0]["ok"])
                self.assertIn("error", report)

    def test_hls_unavailable_l_volume_is_clear_failure_with_no_cleanup_or_c_fallback(self):
        payload = {"ok": False, "error": "Volume L: indisponible ; aucun repli vers C:.", "target": "L:/cache video cinevault/hls"}
        with self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run", return_value=subprocess.CompletedProcess([], 1, json.dumps(payload), "")) as run, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(M.run("hls", True), 1)
            self.assertEqual(run.call_count, 1)
            report = json.loads((Path(folder) / "logs/maintenance/hls-last.json").read_text(encoding="utf-8"))
            self.assertIn("Volume L:", report["error"])
            self.assertEqual(report["steps"][0]["report"]["target"], payload["target"])

    def test_hls_partial_safe_migration_can_continue_and_cleanup_failure_is_reported(self):
        migration = {"ok": True, "time_budget_reached": True, "skipped_count": 8, "remaining_bytes": 120}
        cleanup = {"ok": False, "error": "Fichier remplace pendant le controle"}
        results = [subprocess.CompletedProcess([], 0, json.dumps(migration), ""), subprocess.CompletedProcess([], 1, json.dumps(cleanup), "")]
        with self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run", side_effect=results) as run, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(M.run("hls", True), 1)
            self.assertEqual(run.call_count, 2)
            report = json.loads((Path(folder) / "logs/maintenance/hls-last.json").read_text(encoding="utf-8"))
            self.assertTrue(report["steps"][0]["ok"])
            self.assertFalse(report["steps"][1]["ok"])
            self.assertIn("Fichier remplace", report["error"])

    def test_hls_process_failure_and_timeout_are_reported(self):
        for failure in (subprocess.CompletedProcess([], 3, "", "access denied"), subprocess.TimeoutExpired("isolated", 900)):
            options = {"side_effect": failure} if isinstance(failure, Exception) else {"return_value": failure}
            with self.subTest(failure=str(failure)), self.temp() as folder, patch.object(M, "ROOT", Path(folder)), patch.object(M.subprocess, "run", **options) as run, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(M.run("hls", True), 1)
                self.assertEqual(run.call_count, 1)
                report = json.loads((Path(folder) / "logs/maintenance/hls-last.json").read_text(encoding="utf-8"))
                self.assertFalse(report["ok"])
                self.assertEqual(len(report["steps"]), 1)
                if isinstance(failure, subprocess.TimeoutExpired):
                    self.assertTrue(report["steps"][0]["timed_out"])

    def test_monthly_checkpoint_reuses_only_reverified_backup_after_cleanup_failure(self):
        now = dt.datetime(2026, 10, 15, 16, tzinfo=dt.timezone.utc)
        backup = {'ok': True, 'verified': True, 'archive': 'test.zip', 'sha256': 'test-sha', 'created_at': now.isoformat()}
        results = [subprocess.CompletedProcess([], 0, json.dumps(backup), ''),
                   subprocess.CompletedProcess([], 1, json.dumps({'ok': False, 'error': 'busy'}), ''),
                   subprocess.CompletedProcess([], 0, json.dumps({'mode': 'already_complete'}), '')]
        with self.temp() as folder, patch.object(M, 'ROOT', Path(folder)), patch.object(M.subprocess, 'run', side_effect=results) as run, patch.object(M, 'verified_monthly_checkpoint', return_value=True) as verify, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(M.run('monthly', True, now=now), 1)
            self.assertEqual(M.run('monthly', True, now=now + dt.timedelta(minutes=31)), 0)
            self.assertEqual(run.call_count, 3)
            verify.assert_called_once_with(backup)
            result = json.loads((Path(folder) / 'logs/maintenance/monthly-last.json').read_text(encoding='utf-8'))
            self.assertTrue(result['steps'][0]['reused_verified_checkpoint'])
            self.assertEqual(M.run('monthly', True, now=now + dt.timedelta(hours=2)), 0)
            self.assertEqual(run.call_count, 3)

    def test_unverified_checkpoint_causes_a_fresh_backup_before_cleanup(self):
        now = dt.datetime(2026, 10, 15, 16, tzinfo=dt.timezone.utc)
        backup = {'ok': True, 'verified': True}
        results = [subprocess.CompletedProcess([], 0, json.dumps(backup), ''),
                   subprocess.CompletedProcess([], 1, json.dumps({'ok': False}), ''),
                   subprocess.CompletedProcess([], 0, json.dumps(backup), ''),
                   subprocess.CompletedProcess([], 0, json.dumps({'mode': 'already_complete'}), '')]
        with self.temp() as folder, patch.object(M, 'ROOT', Path(folder)), patch.object(M.subprocess, 'run', side_effect=results) as run, patch.object(M, 'verified_monthly_checkpoint', return_value=False), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(M.run('monthly', True, now=now), 1)
            self.assertEqual(M.run('monthly', True, now=now + dt.timedelta(minutes=31)), 0)
            self.assertEqual(run.call_count, 4)
            self.assertTrue(run.call_args_list[2].args[0][3].endswith('cinevault_backup.py'))

    def test_invalid_success_report_never_allows_monthly_cleanup(self):
        for value in ('{}', 'not-json', '{"ok":true,"verified":false}'):
            with self.subTest(value=value), self.temp() as folder, patch.object(M, 'ROOT', Path(folder)), patch.object(M.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, value, '')) as run, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(M.run('monthly', True), 1)
                self.assertEqual(run.call_count, 1)

    def test_checkpoint_cannot_reference_an_archive_outside_configured_backup_root(self):
        with self.temp() as folder, patch.object(M, 'ROOT', Path(folder)), patch('tools.cinevault_backup.load_config', return_value={'backup_root': str(Path(folder) / 'backups')}), patch('tools.cinevault_backup.verify_archive') as verify:
            checkpoint = {'verified': True, 'created_at': dt.datetime.now(dt.timezone.utc).isoformat(), 'archive': str(Path(folder) / 'outside.zip'), 'sha256': 'test'}
            self.assertFalse(M.verified_monthly_checkpoint(checkpoint))
            verify.assert_not_called()

    def test_explicit_cleanup_failure_never_completes_the_period(self):
        results = [subprocess.CompletedProcess([], 0, '{"ok":true,"verified":true}', ''),
                   subprocess.CompletedProcess([], 0, '{"ok":false,"mode":"already_complete"}', '')]
        with self.temp() as folder, patch.object(M, 'ROOT', Path(folder)), patch.object(M.subprocess, 'run', side_effect=results), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(M.run('monthly', True), 1)
            journal = json.loads((Path(folder) / 'logs/maintenance/monthly-schedule.json').read_text(encoding='utf-8'))
            self.assertNotIn('last_success', journal)
            self.assertIn('checkpoint', journal)


if __name__ == "__main__":
    unittest.main(verbosity=2)
