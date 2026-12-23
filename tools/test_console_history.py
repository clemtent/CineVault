from contextlib import closing
import sqlite3
import tempfile
import unittest
from pathlib import Path

from app.core.console_history import HISTORY_BUCKET_SECONDS, TelemetryHistory


class TelemetryHistoryTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / 'cache' / 'dashboard_history.db'
        self.base = 1_758_000_000
        self.now = self.base + 4.9

    def store(self, *points):
        history = TelemetryHistory(self.path, clock=lambda: self.now)
        history.start()
        for point in points:
            history.record(point)
        history.stop()
        return history

    def test_preserves_real_peaks_and_zero_across_reopening(self):
        self.store(
            {'ts': self.base + .5, 'cpu': 18, 'upload': 0, 'gpu': None, 'token': 'private',
             'ram_used': 1_250_000_000, 'ram_total': 4_000_000_000, 'ram_available': 2_750_000_000},
            {'ts': self.base + 1.5, 'cpu': 92, 'upload': 8_000_000},
            {'ts': self.base + 4.5, 'cpu': 7, 'upload': 1_000_000, 'ram_used': 1_100_000_000},
        )
        reopened = TelemetryHistory(self.path, clock=lambda: self.now)
        for minutes, step in HISTORY_BUCKET_SECONDS.items():
            result = reopened.read(minutes)
            self.assertEqual(result['bucket_s'], step)
            self.assertEqual(result['known_since'], self.base + .5)
            self.assertEqual(len(result['items']), 1)
            point = result['items'][0]
            self.assertEqual(point['cpu'], 7)
            self.assertEqual(point['max']['cpu'], 92)
            self.assertEqual(point['peak_ts']['cpu'], self.base + 1.5)
            self.assertEqual(point['min']['upload'], 0)
            self.assertEqual(point['ram_used'], 1_100_000_000)
            self.assertEqual(point['ram_available'], 2_750_000_000)
            self.assertEqual(point['value_ts']['ram_available'], self.base + .5)
            self.assertNotIn('gpu', point)
            self.assertNotIn('token', point)

    def test_adapter_changes_do_not_mix_gpu_peaks(self):
        history = self.store(
            {'ts': self.base + .5, 'gpu_id': 'first', 'gpu': 88, 'cpu': 23},
            {'ts': self.base + 1.5, 'gpu_id': 'second', 'gpu': 11, 'vram_total': 4096},
            {'ts': self.base + 4.5, 'gpu_id': 'second', 'gpu': 0},
        )
        point, = history.read(1440)['items']
        self.assertEqual(point['gpu_id'], 'second')
        self.assertEqual(point['gpu'], 0)
        self.assertEqual(point['max']['gpu'], 11)
        self.assertEqual(point['vram_total'], 4096)
        self.assertEqual(point['cpu'], 23)

    def test_buckets_are_sparse_and_different_ranges_have_bounded_sizes(self):
        self.now = self.base + 360
        history = self.store(
            {'ts': self.base, 'cpu': 88},
            {'ts': self.base + 7, 'cpu': 11},
            {'ts': self.base + 327, 'cpu': 23},
        )
        self.assertEqual(len(history.read(15)['items']), 3)
        self.assertEqual([row['max']['cpu'] for row in history.read(60)['items']], [88, 23])
        self.assertEqual([row['max']['cpu'] for row in history.read(1440)['items']], [88, 23])

    def test_empty_ranges_and_48_hour_retention(self):
        initial = TelemetryHistory(self.path, clock=lambda: self.now)
        self.assertIsNone(initial.read(15)['known_since'])
        self.assertEqual(initial.read(1440)['items'], [])
        self.store({'ts': self.base, 'cpu': 88})
        self.now += 49 * 3600
        history = self.store({'ts': self.now - .2, 'cpu': 10})
        self.assertEqual(history.read(15)['items'][0]['cpu'], 10)
        with closing(sqlite3.connect(self.path)) as db:
            self.assertEqual(db.execute('SELECT COUNT(*) FROM dashboard_buckets').fetchone()[0], 3)


if __name__ == '__main__':
    unittest.main()
