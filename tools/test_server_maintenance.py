"""Schedules, cross-process gates and bootstrap without real maintenance/server imports."""
import ast
import datetime as dt
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

from app.core import server_maintenance as S

ROOT = Path(__file__).resolve().parents[1]
TZ = dt.timezone(dt.timedelta(hours=-4))
NOW = dt.datetime(2026, 10, 15, 16, 0, tzinfo=TZ)


class ScheduleTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="cv-maintenance-tests-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def save(self, name, value):
        path = S.folder(self.root) / name
        path.write_text(json.dumps(value), encoding="utf-8")

    def report(self, mode, finished=NOW):
        return {"ok": True, "mode": mode, "finished": finished.isoformat(),
                "steps": [{"tool": "cinevault_backup.py", "exit_code": 0, "report": {"ok": True, "verified": True}}]}

    def test_calendar_boundaries_and_hls_interval(self):
        self.assertEqual(S.slot("weekly", dt.datetime(2026, 10, 18, 2, 59, tzinfo=TZ)), "2026-10-11")
        self.assertEqual(S.slot("weekly", dt.datetime(2026, 10, 18, 3, 0, tzinfo=TZ)), "2026-10-18")
        self.assertEqual(S.slot("monthly", dt.datetime(2026, 11, 1, 3, 59, tzinfo=TZ)), "2026-10")
        self.assertEqual(S.slot("monthly", dt.datetime(2026, 11, 1, 4, 0, tzinfo=TZ)), "2026-11")
        self.save("hls-last.json", {"ok": True, "finished": NOW.isoformat()})
        self.assertFalse(S.due(self.root, "hls", NOW + dt.timedelta(seconds=7199))["due"])
        self.assertTrue(S.due(self.root, "hls", NOW + dt.timedelta(hours=2))["due"])

    def test_adopts_successful_reports_and_monthly_backup_covers_the_week(self):
        self.save("monthly-last.json", self.report("monthly"))
        self.assertFalse(S.due(self.root, "monthly", NOW)["due"])
        self.assertFalse(S.due(self.root, "weekly", NOW)["due"])
        self.assertTrue(S.due(self.root, "weekly", NOW + dt.timedelta(days=4))["due"])

    def test_failed_unverified_or_future_reports_never_suppress_work(self):
        for value in ({"ok": False, "finished": NOW.isoformat()}, {"ok": True, "finished": NOW.isoformat()}, self.report("weekly", NOW + dt.timedelta(days=30))):
            with self.subTest(report=value):
                self.save("weekly-last.json", value)
                self.assertTrue(S.due(self.root, "weekly", NOW)["due"])

    def test_journal_without_real_success_time_cannot_suppress_a_due_backup(self):
        for timestamp in (None, 'not-a-date', (NOW + dt.timedelta(days=30)).isoformat()):
            with self.subTest(timestamp=timestamp):
                self.save('weekly-schedule.json', {'version': 1, 'mode': 'weekly', 'success_slot': '2026-10-11', 'last_success': timestamp})
                self.assertTrue(S.due(self.root, 'weekly', NOW)['due'])

    def test_success_is_durable_and_repeated_windows_server_run_is_skipped(self):
        action = Mock(return_value={"ok": True})
        first = S.run_job(self.root, "weekly", action, now=NOW)
        self.assertTrue(first["ok"])
        second = S.run_job(self.root, "weekly", action, now=NOW + dt.timedelta(hours=3))
        self.assertEqual(second["skipped"], "already_complete")
        action.assert_called_once()
        self.assertEqual(S.state(self.root, "weekly", NOW)["success_slot"], "2026-10-11")
        self.assertFalse(any(path.name.startswith('weekly-schedule.json.tmp-') for path in S.folder(self.root).iterdir()))

    def test_failure_has_durable_retry_backoff_and_checkpoint(self):
        def fail(job):
            job.checkpoint({"backup": {"verified": True, "archive": "test.zip"}})
            return {"ok": False, "error": "destination unavailable"}
        result = S.run_job(self.root, "monthly", fail, now=NOW)
        self.assertFalse(result["ok"])
        journal = S.state(self.root, "monthly", NOW)
        self.assertEqual(journal["checkpoint"]["slot"], "2026-10")
        action = Mock(return_value={"ok": True})
        self.assertEqual(S.run_job(self.root, "monthly", action, now=NOW + dt.timedelta(minutes=29))["skipped"], "retry_backoff")
        action.assert_not_called()
        self.assertTrue(S.run_job(self.root, "monthly", action, now=NOW + dt.timedelta(minutes=30))["ok"])
        self.assertNotIn("checkpoint", S.state(self.root, "monthly", NOW))

    def test_shared_backup_gate_blocks_other_process_and_hls_gate_is_independent(self):
        code = "from pathlib import Path;from app.core.server_maintenance import gate,Busy;import sys\ntry:\n with gate(Path(sys.argv[1]),'backups'): print('unexpected')\nexcept Busy: print('busy')"
        with S.gate(self.root, "backups"):
            result = subprocess.run([sys.executable, "-c", code, str(self.root)], cwd=ROOT, capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "busy")
            action = Mock(return_value={"ok": True})
            self.assertEqual(S.run_job(self.root, "weekly", action, now=NOW)["skipped"], "busy")
            action.assert_not_called()
            with S.gate(self.root, "hls"):
                pass

    def test_explicit_force_is_required_to_repeat_a_completed_period(self):
        action = Mock(return_value={"ok": True})
        S.run_job(self.root, "weekly", action, now=NOW)
        S.run_job(self.root, "weekly", action, now=NOW, force=True)
        self.assertEqual(action.call_count, 2)

    def test_unknown_jobs_rejected_and_read_only_due_creates_no_files(self):
        self.assertTrue(S.due(self.root, "weekly", NOW)["due"])
        self.assertEqual(list(self.root.iterdir()), [])
        with self.assertRaises(ValueError):
            S.run_job(self.root, "unknown", lambda job: {"ok": True}, now=NOW)

    def test_bootstrap_calls_supervisor_without_importing_real_server(self):
        tree = ast.parse((ROOT / 'server.py').read_text(encoding='utf-8'))
        fn = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == 'start_housekeeping')
        fake_thread = Mock()
        fake_threading = Mock()
        fake_threading.Thread.return_value = fake_thread
        scope = {'BASE': self.root, 'threading': fake_threading, '_housekeeping_loop': Mock(), '_log_ascii': Mock()}
        with patch.object(S, 'start') as start:
            exec(compile(ast.fix_missing_locations(ast.Module(body=[fn], type_ignores=[])), '<isolated maintenance bootstrap>', 'exec'), scope)
            scope['start_housekeeping']()
            start.assert_called_once_with(self.root, logger=scope['_log_ascii'])
            fake_thread.start.assert_called_once()

    def test_supervisor_dispatches_each_due_job_once_without_running_tools(self):
        class FakeThread:
            def __init__(self, **kwargs):
                self.alive = False
            def is_alive(self):
                return self.alive
            def start(self):
                self.alive = True
        with patch.object(S.threading, 'Thread', FakeThread), patch.object(S.subprocess, 'run') as run:
            supervisor = S.Supervisor(self.root)
            status = supervisor.tick(NOW)
            self.assertEqual(set(status['running']), set(S.MODES))
            self.assertEqual(len(supervisor.jobs), 3)
            workers = dict(supervisor.jobs)
            supervisor.tick(NOW)
            self.assertEqual(supervisor.jobs, workers)
            run.assert_not_called()
            self.assertTrue((self.root / 'logs/maintenance/server-last.json').is_file())

    def test_supervisor_runner_uses_hidden_local_script_without_a_shell(self):
        report = subprocess.CompletedProcess([], 0, json.dumps({'ok': True, 'skipped': 'already_complete'}), '')
        with patch.object(S.subprocess, 'run', return_value=report) as run:
            supervisor = S.Supervisor(self.root)
            supervisor._execute('weekly')
            command = run.call_args.args[0]
            self.assertEqual(command[-2:], ['weekly', '--apply'])
            self.assertEqual(Path(command[3]).resolve(), (self.root / 'tools/cinevault_maintenance.py').resolve())
            self.assertNotIn('shell', run.call_args.kwargs)
            self.assertTrue(supervisor.results['weekly']['ok'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
