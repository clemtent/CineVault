"""The console reads cached volume metadata without querying live storage in tests."""

import json
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.core import console_volume_health as health


class VolumeHealthTest(unittest.TestCase):
    def test_local_provider_labels_and_health_are_normalized(self):
        rows = [
            {"letter": "d", "name": "Cinéma", "filesystem": "NTFS",
             "health": "Warning", "type": "Fixed"},
            {"letter": "F", "name": "", "health": "Unexpected", "type": "Removable"},
            {"letter": "R", "name": "NAS", "health": "Healthy", "type": "Remote"},
            {"letter": "", "health": "Healthy"},
        ]
        with patch.object(health.subprocess, "run", return_value=Mock(stdout=json.dumps(rows))) as run:
            self.assertEqual(health._read_volumes(), {
                "D": {"volume_name": "Cinéma", "filesystem": "NTFS",
                      "volume_health": "warning", "drive_type": "local"},
                "F": {"volume_health": "unknown", "drive_type": "removable"},
                "R": {"drive_type": "network"},
            })
        self.assertLessEqual(run.call_args.kwargs["timeout"], 10)

    def test_missing_provider_returns_no_metadata(self):
        with patch.object(health.subprocess, "run", side_effect=subprocess.TimeoutExpired("powershell", 6)):
            self.assertEqual(health._read_volumes(), {})

    def test_refresh_is_shared_and_junctions_do_not_inherit_drive_health(self):
        lookup = health.VolumeHealth()
        with patch.object(health, "os", SimpleNamespace(name="nt")), \
                patch.object(health.threading, "Thread") as thread, \
                patch.object(lookup._hardware, "metadata", return_value={}) as disk, \
                patch.object(health, "_read_volumes", return_value={"D": {"volume_health": "healthy"}}):
            self.assertEqual(lookup.metadata(r"D:\mount\films"), {})
            self.assertEqual(lookup.metadata(r"\\nas\films"), {"drive_type": "network"})
            self.assertEqual(lookup.metadata(r"\\?\UNC\nas\films"), {"drive_type": "network"})
            thread.assert_not_called()
            disk.assert_not_called()

            self.assertEqual(lookup.metadata("D:/"), {})
            self.assertEqual(lookup.metadata("E:/"), {})
            thread.assert_called_once()
            thread.return_value.start.assert_called_once()
            thread.call_args.kwargs["target"]()
            self.assertEqual(lookup.metadata("\\\\?\\d:\\"), {"volume_health": "healthy"})
            self.assertEqual(lookup.metadata("D:"), {})


if __name__ == "__main__":
    unittest.main()
