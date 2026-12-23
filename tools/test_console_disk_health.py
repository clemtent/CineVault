import json
import subprocess
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from app.core import console_disk_health as hardware
from app.core import console_volume_health as volumes


class DiskHealthTest(unittest.TestCase):
    def test_only_projects_supported_counters_of_the_matching_disk(self):
        payload = {
            "partitions": [
                {"letter": "C", "number": 3}, {"letter": "d", "number": 3},
                {"letter": "E", "number": 2}, {"letter": "R", "number": 4},
            ],
            "disks": [
                {
                    "number": 3, "model": "SSD de test", "bus": "NVMe", "health": "Warning",
                    "temperature_c": 47, "power_on_hours": 0, "wear_percent": 79,
                    "read_errors_uncorrected": 3, "write_errors_uncorrected": 0,
                    "serial": "jamais transmis",
                },
                {"number": 2, "health": "Unknown", "temperature_c": 0, "power_on_hours": None,
                 "wear_percent": 255, "read_errors_uncorrected": "unknown"},
            ],
            "activity": [
                {"name": "_Total", "idle_percent": 0},
                {"name": "3 C: D:", "idle_percent": 42},
                {"name": "2 E:", "idle_percent": None},
            ],
        }
        details = hardware._disk_details(payload, 1200)
        expected = {
            "number": 3, "health": "warning", "checked_at": 1200,
            "model": "SSD de test", "bus": "NVMe", "temperature_c": 47,
            "power_on_hours": 0, "wear_percent": 79, "read_errors_uncorrected": 3,
            "write_errors_uncorrected": 0, "active_percent": 58,
        }
        self.assertEqual(details, {"C": expected, "D": expected,
                                   "E": {"number": 2, "health": "unknown", "checked_at": 1200}})

    def test_rejects_ambiguous_partitions_disks_and_idle_measurements(self):
        payload = {
            "partitions": [
                {"letter": "C", "number": 3}, {"letter": "C", "number": 2},
                {"letter": "D", "number": 3}, {"letter": "E", "number": 4},
                {"letter": "F", "number": 7},
            ],
            "disks": [
                {"number": 3, "health": "Healthy"}, {"number": 2, "health": "Unhealthy"},
                {"number": 4, "model": "a"}, {"number": 4, "model": "b"},
                {"number": 7, "health": "Healthy"},
            ],
            "activity": [
                {"name": "3 D:", "idle_percent": 70},
                {"name": "3 C: D:", "idle_percent": 71},
                {"name": "7 8", "idle_percent": 50},
                {"name": "_Total", "idle_percent": 60},
            ],
        }
        self.assertEqual(hardware._disk_details(payload, 1300), {
            "D": {"number": 3, "health": "healthy", "checked_at": 1300},
            "F": {"number": 7, "health": "healthy", "checked_at": 1300},
        })

    def test_provider_failure_preserves_the_time_of_the_last_known_measurement(self):
        lookup = hardware.DiskHealth()
        with patch.object(hardware.subprocess, "run", side_effect=subprocess.TimeoutExpired("powershell", 12)):
            self.assertIsNone(hardware._read_disks())
        with patch.object(hardware.subprocess, "run", return_value=Mock(stdout=json.dumps({"unexpected": []}))):
            self.assertIsNone(hardware._read_disks())
        checked = {"number": 1, "health": "healthy", "checked_at": 1200}
        with patch.object(hardware, "_read_disks", side_effect=[{"C": checked}, None]):
            lookup._refresh()
            lookup._refresh()
        self.assertEqual(lookup._disks["C"], checked)

    def test_logical_volume_is_available_before_independent_disk_report(self):
        lookup = volumes.VolumeHealth()
        with patch.object(volumes, "os", SimpleNamespace(name="nt")), \
                patch.object(volumes.threading, "Thread") as thread, \
                patch.object(volumes, "_read_volumes", return_value={"D": {"drive_type": "local"}}), \
                patch.object(hardware, "_read_disks", return_value={"D": {"number": 1, "health": "healthy"}}):
            self.assertEqual(lookup.metadata("D:/"), {})
            self.assertEqual([call.kwargs["name"] for call in thread.call_args_list], ["cv-volume-health", "cv-disk-health"])
            thread.call_args_list[0].kwargs["target"]()
            self.assertEqual(lookup.metadata("D:/"), {"drive_type": "local"})
            thread.call_args_list[1].kwargs["target"]()
            self.assertEqual(lookup.metadata("D:/"), {"drive_type": "local", "disk": {"number": 1, "health": "healthy"}})
            self.assertEqual(lookup.metadata("D:/mount/films"), {})
            self.assertEqual(thread.call_count, 2)


if __name__ == "__main__":
    unittest.main()
