import os
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from app.core import connection_geo


class ConnectionGeoTests(unittest.TestCase):
    def setUp(self):
        self.workspace = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(self.workspace) / 'server'
        self.enterContext(patch.dict(os.environ, {'CV_CONNECTION_GEO_DB': ''}))
        self.reader = Mock()
        self.reader.metadata.return_value = SimpleNamespace(database_type='DBIP-City-Lite')
        self.library = SimpleNamespace(open_database=Mock(return_value=self.reader))
        self.enterContext(patch.object(connection_geo, 'maxminddb', self.library))
        self.geo = connection_geo.ConnectionGeo(self.root)
        self.addCleanup(self.geo.close)

    def test_local_and_reserved_addresses_do_not_open_a_database(self):
        for ip in ('127.0.0.1', '192.168.1.3', '172.16.0.9', '10.0.0.1', '169.254.1.4',
                   '::1', '::ffff:192.168.1.3', 'fe80::1%lan', 'fd00::1234'):
            with self.subTest(ip=ip):
                self.assertEqual(self.geo.lookup(ip), {'scope': 'local'})
        for ip in ('', '?', None, '192.0.2.5', '203.0.113.1', '100.64.0.2',
                   '224.0.0.1', '0.0.0.0', '2001:db8::7'):
            with self.subTest(ip=ip):
                self.assertEqual(self.geo.lookup(ip), {'scope': 'unknown'})
        self.library.open_database.assert_not_called()

    def test_returns_only_approximate_french_labels_and_reuses_reader(self):
        self.reader.get.return_value = {
            'city': {'names': {'en': 'Quebec City', 'fr': 'Québec'}},
            'country': {'names': {'en': 'Canada'}, 'iso_code': 'ca'},
            'subdivisions': [{'names': {'fr': '  Québec  '}}],
            'location': {'latitude': 46.81, 'longitude': -71.21},
            'postal': {'code': 'exemple'},
        }
        self.assertEqual(self.geo.lookup('::ffff:8.8.8.8'), {
            'scope': 'public', 'city': 'Québec', 'region': 'Québec', 'country': 'Canada',
            'country_code': 'CA', 'source': 'DB-IP Lite',
        })
        self.reader.get.assert_called_once_with('8.8.8.8')
        self.assertTrue(self.geo.available())
        self.library.open_database.assert_called_once_with(str(self.root / 'cache' / 'dbip-city-lite.mmdb'))

    def test_missing_database_keeps_ip_scope_and_delays_retry(self):
        self.library.open_database.side_effect = FileNotFoundError
        with patch.object(connection_geo.time, 'monotonic', return_value=100) as clock:
            self.assertEqual(self.geo.lookup('8.8.8.8'), {'scope': 'public'})
            self.assertFalse(self.geo.available())
            self.assertEqual(self.library.open_database.call_count, 2)
            clock.return_value = 131
            self.library.open_database.side_effect = None
            self.assertTrue(self.geo.available())
            self.assertEqual(self.library.open_database.call_count, 3)

    def test_optional_dependency_and_invalid_records_do_not_break_lookup(self):
        with patch.object(connection_geo, 'maxminddb', None):
            self.assertFalse(self.geo.available())
            self.assertEqual(self.geo.lookup('8.8.8.8'), {'scope': 'public'})
        self.reader.get.return_value = {'city': ['city'], 'country': {'iso_code': '???'}}
        self.assertEqual(self.geo.lookup('8.8.8.8'), {'scope': 'public'})
        self.reader.get.side_effect = ValueError('Adresse IPv6 absente d’une base IPv4')
        self.assertEqual(self.geo.lookup('2001:4860:4860::8888'), {'scope': 'public'})

    def test_geolite_fallback_and_explicit_override(self):
        self.reader.metadata.return_value = SimpleNamespace(database_type='GeoLite2-City')
        self.reader.get.return_value = {'country': {'names': {'en': 'Canada'}}}
        self.library.open_database.side_effect = [FileNotFoundError(), self.reader]
        self.assertEqual(self.geo.lookup('8.8.8.8')['source'], 'GeoLite2')
        self.assertEqual(self.library.open_database.call_args.args[0], str(self.root / 'cache' / 'GeoLite2-City.mmdb'))
        with patch.dict(os.environ, {'CV_CONNECTION_GEO_DB': 'offline/cities.mmdb'}):
            custom = connection_geo.ConnectionGeo(self.root)
        self.addCleanup(custom.close)
        self.library.open_database.reset_mock(side_effect=True)
        self.reader.metadata.return_value = SimpleNamespace(database_type='Example-City')
        self.assertEqual(custom.lookup('8.8.8.8')['source'], 'Base locale')
        self.library.open_database.assert_called_once_with(str(self.root / 'offline' / 'cities.mmdb'))


if __name__ == '__main__':
    unittest.main()
