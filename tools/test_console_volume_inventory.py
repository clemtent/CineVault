import threading
import unittest
from unittest.mock import patch

from app.core import console_volume_inventory as volumes


class VolumeInventoryTests(unittest.TestCase):
    def test_windows_groups_mount_aliases_and_keeps_mapped_volumes(self):
        records = [
            {'id': 'vol-system', 'letter': 'C', 'label': 'Windows', 'type': 'Fixed',
             'filesystem': 'NTFS', 'total': 10, 'free': 4},
            {'id': 'vol-folder', 'letter': '', 'label': 'Films', 'type': 'Fixed',
             'filesystem': 'ReFS', 'total': 20, 'free': 0},
            {'id': 'vol-hidden', 'letter': '', 'label': 'Récupération', 'type': 'Fixed',
             'filesystem': 'NTFS', 'total': 100, 'free': 5},
        ]
        data = volumes._windows_inventory(
            ['C:\\', 'M:\\', 'R:\\'],
            {'vol-system': ['C:\\', 'M:\\'], 'vol-folder': ['C:\\Films\\']},
            records, 'C:\\', lambda _: 'network',
        )
        self.assertEqual([row['root'] for row in data], ['C:\\', 'R:\\', 'C:\\Films\\'])
        self.assertEqual(data[0]['mounts'], ['M:\\'])
        self.assertEqual(data[0]['label'], 'Windows')
        self.assertEqual(data[0]['total'], 10)
        self.assertEqual(data[0]['free'], 4)
        self.assertEqual(data[1], {'root': 'R:\\', 'type': 'network'})
        self.assertEqual(data[2]['free'], 0)
        self.assertEqual(data[2]['filesystem'], 'ReFS')
        self.assertEqual(data[2]['type'], 'local')

    def test_rejects_false_or_impossible_capacity(self):
        for total, free in [(0, 0), (-1, 0), (10, 12), (10, -1), (10, False), (10, None)]:
            self.assertEqual(volumes._capacity(total, free), {})
        self.assertEqual(volumes._capacity(25, 0), {'total': 25, 'free': 0})

    def test_snapshot_never_waits_and_keeps_already_measured_volumes(self):
        source_started = threading.Event()
        source_go = threading.Event()
        probe_started = threading.Event()
        probe_go = threading.Event()
        refreshed = threading.Event()

        def inventory(_):
            source_started.set()
            source_go.wait(2)
            return [
                {'root': 'C:\\', 'type': 'local', 'free': 4, 'total': 10},
                {'root': 'R:\\', 'type': 'network'},
            ]

        def measure(_):
            probe_started.set()
            probe_go.wait(2)
            return {'total_bytes': 25, 'free_bytes': 2}

        inventory_cache = volumes.VolumeInventory('C:\\')
        publish = inventory_cache._publish

        def watched(rows):
            publish(rows)
            if 'free' in rows[-1]:
                refreshed.set()

        with (patch.object(volumes, '_inventory', side_effect=inventory) as lookup,
              patch.object(volumes.media_storage, 'volume_usage', side_effect=measure),
              patch.object(inventory_cache, '_publish', side_effect=watched)):
            try:
                self.assertIsNone(inventory_cache.snapshot())
                self.assertTrue(source_started.wait(2))
                self.assertIsNone(inventory_cache.snapshot())
                source_go.set()
                self.assertTrue(probe_started.wait(2))
                rows = inventory_cache.snapshot()
                self.assertEqual(rows[0]['free'], 4)
                self.assertNotIn('free', rows[1])
                probe_go.set()
                self.assertTrue(refreshed.wait(2))
                self.assertEqual(inventory_cache.snapshot()[1]['free'], 2)
                self.assertEqual(lookup.call_count, 1)
            finally:
                source_go.set()
                probe_go.set()


if __name__ == '__main__':
    unittest.main()
