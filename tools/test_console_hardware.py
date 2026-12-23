from types import SimpleNamespace
import unittest
from unittest.mock import patch

from app.core.console_hardware import HardwareTelemetry, merge_gpu_samples, nvidia_adapters, nvidia_snapshot
from app.core.console_telemetry import _disk_sample


class HardwareTelemetryTests(unittest.TestCase):
    def setUp(self):
        self.sampler = HardwareTelemetry()
        self.sampler._platform = 'Windows'
        self.memory = SimpleNamespace(available=12_000, total=20_000)

    def test_windows_sampling_uses_nominal_frequency_and_a_second_cpu_sample(self):
        with (
            patch('app.core.console_hardware.sys.getwindowsversion', return_value=SimpleNamespace(build=26100), create=True),
            patch('app.core.console_hardware._cpu_model', return_value=' Atelier   CPU '),
            patch('app.core.console_hardware.platform.machine', return_value='AMD64'),
            patch('app.core.console_hardware.psutil.cpu_count', side_effect=lambda logical: 16 if logical else 8),
            patch('app.core.console_hardware.psutil.cpu_freq', return_value=SimpleNamespace(current=3600), create=True),
            patch('app.core.console_hardware._cpu_temperature', return_value=None),
            patch('app.core.console_hardware.psutil.boot_time', return_value=1000),
            patch('app.core.console_hardware.time.time', return_value=1291),
            patch('app.core.console_hardware.psutil.swap_memory', side_effect=RuntimeError('PDH unavailable')),
            patch('app.core.console_hardware.psutil.cpu_percent', side_effect=[[0.0] * 16, [32.1] * 16]),
        ):
            initial = self.sampler.sample(100, self.memory)
            second = self.sampler.sample(102, self.memory)

        self.assertNotIn('loads_percent', initial['cpu'])
        self.assertNotIn('current_mhz', second['cpu'])
        self.assertNotIn('temperature_c', second['cpu'])
        self.assertEqual(second['cpu']['loads_percent'], [32.1] * 16)
        self.assertEqual(second['cpu']['nominal_mhz'], 3600)
        self.assertEqual(second['cpu']['model'], 'Atelier CPU')
        self.assertEqual(second['cpu']['physical_cores'], 8)
        self.assertEqual(second['cpu']['logical_cores'], 16)
        self.assertEqual(second['memory'], {'available_bytes': 12_000})
        self.assertEqual(second['host'], {'os': 'Windows (build 26100)', 'architecture': 'AMD64', 'uptime_seconds': 291})

    def test_unknown_optional_gpu_fields_do_not_hide_measured_zero(self):
        data = nvidia_snapshot('Fixture GPU, 0, [N/A], 16384, 42, [N/A], nan')
        self.assertEqual(data, {'present': True, 'name': 'Fixture GPU', 'util': 0, 'mem_total': 16384, 'temp': 42})
        self.assertEqual(nvidia_snapshot(''), {'present': False})

    def test_gpu_sources_keep_all_adapters_and_fill_only_exact_matches(self):
        amd = {'id': 'amd', 'name': 'Radeon RX', 'vendor_id': 0x1002, 'util': 0.0}
        windows = {'id': 'win', 'name': 'GeForce Exemple', 'vendor_id': 0x10DE, 'util': 12.0}
        rows = nvidia_adapters('NVIDIA GeForce Exemple, 24, 600, 8192, 48, 0, [N/A]\nNVIDIA Autre, 50, 500, 4096, 55, 5, 3')
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]['dedicated_used_bytes'], 600 * 1024**2)
        self.assertEqual(rows[0]['dedicated_total_bytes'], 8192 * 1024**2)
        self.assertEqual(rows[0]['enc'], 0)
        self.assertNotIn('dec', rows[0])
        merged = merge_gpu_samples([amd, windows], rows)
        self.assertEqual(merged[0], amd)
        self.assertEqual(merged[1]['id'], 'win')
        self.assertEqual(merged[1]['util'], 12.0)
        self.assertEqual(merged[1]['temp'], 48)
        self.assertEqual(merge_gpu_samples([], rows), rows)

    def test_duplicate_gpu_names_do_not_join_distinct_cards(self):
        windows = [{'id': str(index), 'name': 'NVIDIA Même', 'vendor_id': 0x10DE} for index in [1, 2]]
        rows = nvidia_adapters('NVIDIA Même, 24, 600, 8192, 48, 0, 1')
        self.assertEqual(merge_gpu_samples(windows, rows), windows)

    def test_disk_latency_and_activity_use_measured_intervals(self):
        old = SimpleNamespace(read_count=100, read_bytes=1000, read_time=200, busy_time=100)
        current = SimpleNamespace(read_count=110, read_bytes=1500, read_time=233, busy_time=832)
        row = _disk_sample('FixtureDrive', current, old, 2)
        self.assertEqual(row['read_bps'], 250)
        self.assertEqual(row['reads'], 5)
        self.assertEqual(row['read_latency_ms'], 3.3)
        self.assertEqual(row['busy_percent'], 36.6)
        self.assertNotIn('write_latency_ms', row)
        self.assertNotIn('busy_percent', _disk_sample('FixtureDrive', current, None, 1))
        self.assertNotIn('read_latency_ms', _disk_sample('FixtureDrive', old, current, 1))


if __name__ == '__main__':
    unittest.main()
