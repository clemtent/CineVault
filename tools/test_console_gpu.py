import unittest

from app.core.console_gpu import _AdapterDescription, _adapter_row, _measure_adapters


class WindowsGPUTests(unittest.TestCase):
    def test_keeps_physical_gpu_and_filters_equal_name_redirection_adapter(self):
        Radeon = _AdapterDescription()
        Radeon.description = ' Radeon RX550/550 Series '
        Radeon.vendor_id = 4098
        Radeon.luid.high = -1
        Radeon.luid.low = 16
        Radeon.dedicated_video_memory = 4 * 1024 ** 3
        Radeon.dedicated_system_memory = 64 * 1024 ** 2
        Radeon.shared_system_memory = 8 * 1024 ** 3
        self.assertIsNone(_adapter_row(Radeon, 0x142))
        self.assertIsNone(_adapter_row(Radeon, 0x4))
        row = _adapter_row(Radeon, 0x30B)
        self.assertEqual(row['name'], 'Radeon RX550/550 Series')
        self.assertEqual(row['id'], 'luid_0xffffffff_0x00000010')
        self.assertEqual(row['dedicated_total_bytes'], 4 * 1024 ** 3 + 64 * 1024 ** 2)
        self.assertEqual(row['shared_total_bytes'], 8 * 1024 ** 3)
        self.assertNotIn('util', row)
        Radeon.flags = 2
        self.assertIsNone(_adapter_row(Radeon))

    def test_combines_processes_per_engine_and_caps_busy_engine_at_one_hundred(self):
        first = 'luid_0x00000000_0x00000001'
        second = 'luid_0x00000000_0x00000002'
        same_name = 'Identical model'
        inventory = [{'id': first, 'name': same_name}, {'id': second, 'name': same_name}]
        rows = _measure_adapters(inventory, {
            'engines': [
                (f'pid_12_{second}_phys_0_eng_0_engtype_3D', 69.),
                (f'pid_13_{second.upper()}_phys_0_eng_0_engtype_3D', 34.),
                (f'pid_14_{second}_phys_0_eng_1_engtype_Copy', 28.),
                (f'pid_14_{second}_phys_0_eng_2_engtype_VideoDecode', 8.),
                (f'pid_15_{second}_phys_0_eng_2_engtype_VideoDecode', 12.),
                (f'pid_13_{second}_phys_0_eng_3_engtype_VideoEncode', 0.),
                (f'pid_12_{first}_phys_0_eng_0_engtype_3D', float('nan')),
            ],
        })
        self.assertEqual([row['id'] for row in rows], [second, first])
        self.assertEqual(rows[0]['util'], 100.)
        self.assertEqual(rows[0]['dec'], 20.)
        self.assertEqual(rows[0]['enc'], 0.)
        self.assertNotIn('util', rows[1])
        self.assertNotIn('util', inventory[1])

    def test_dedicated_and_shared_memory_match_only_adapter_level_instances(self):
        luid = 'luid_0x00000000_0x00123456'
        other = 'luid_0x00000000_0x00123457'
        [row] = _measure_adapters([{'id': luid}], {
            'dedicated_used_bytes': [
                (f'{luid}_phys_0', 500),
                (f'{luid}_phys_1', 400),
                (f'{other}_phys_0', 100),
                (f'pid_12_{luid}_phys_0', 100),
                (f'{luid}_phys_2', -1),
            ],
            'shared_used_bytes': [(f'{luid}_phys_1', 0)],
        })
        self.assertEqual(row['dedicated_used_bytes'], 900)
        self.assertEqual(row['shared_used_bytes'], 0)
        self.assertNotIn('util', row)


if __name__ == '__main__':
    unittest.main()
