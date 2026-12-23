"""Demandes anciennes et cache TMDB fictif, sans réseau ni serveur réel."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.core.request_metadata import fill_request_metadata
from app.core.userdb import UserDB


class RequestMetadataTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        db_path = Path(folder.name) / 'users.db'
        override = patch('app.core.userdb._DB_PATH', db_path)
        override.start()
        self.addCleanup(override.stop)
        self.db = UserDB(legacy_admin_usernames=())
        self.addCleanup(self.db.close_thread_connection)
        self.owner = self.db.create_first_owner('test-owner', 'Test', 'fake-password')
        self.tmdb = Mock()
        self.tmdb.cache_key.side_effect = lambda path, params=None: (path, (params or {}).get('language', 'fr-FR'))
        self.cache = {}
        self.tmdb.cache.get_api_cache_row.side_effect = self.cache.get

    def request(self, tid, **kwargs):
        return self.db.create_request(self.owner['id'], 'Test', 'Titre saisi', tmdb_id=tid, **kwargs)

    def cached(self, endpoint, language, **fields):
        self.cache[(endpoint, language)] = (json.dumps(fields), 1)

    def fill(self, **kwargs):
        return fill_request_metadata(self.db, self.tmdb, self.db.requests_needing_metadata(96), **kwargs)

    def test_backfill_from_cache_preserves_existing_request_details(self):
        request = self.request(42, year=1996)
        before = self.db.update_request(request['id'], status='accepted', admin_note='Note privée')
        self.cached('movie/42', 'fr-FR', title='Titre en français', poster_path='/fr.jpg', release_date='1997-09-15')
        self.cached('movie/42', 'en-US', original_title='Titre original', title='English title', imdb_id='tt1234567')
        self.assertEqual(self.fill(), 1)
        self.tmdb._get.assert_not_called()
        enriched = self.db.get_request(request['id'])
        self.assertEqual(enriched['year'], 1996)
        self.assertEqual(enriched['title'], 'Titre saisi')
        self.assertEqual(enriched['poster_path'], '/fr.jpg')
        self.assertEqual(enriched['original_title'], 'Titre original')
        self.assertEqual(enriched['title_en'], 'English title')
        self.assertEqual(enriched['imdb_id'], 'tt1234567')
        for key in ('status', 'admin_note', 'updated_at'):
            self.assertEqual(enriched[key], before[key])
        self.assertEqual(self.db.requests_needing_metadata(96), [])

    def test_series_requests_share_one_lookup_and_keep_season_and_episode(self):
        first = self.request(42, media_type='tv', season=1, episode=4)
        second = self.request(42, media_type='tv', season=2)
        self.tmdb._get.return_value = {'first_air_date': '2024-11-07', 'original_name': 'VO',
                                       'name': 'English title', 'poster_path': '/tv.webp', 'imdb_id': 'invalide'}
        self.assertEqual(self.fill(), 2)
        self.tmdb._get.assert_called_once_with('tv/42', {'language': 'en-US'})
        one = self.db.get_request(first['id'])
        two = self.db.get_request(second['id'])
        self.assertEqual((one['year'], one['season'], one['episode']), (2024, 1, 4))
        self.assertEqual((two['year'], two['season'], two['episode']), (2024, 2, 0))
        self.assertIsNone(one['imdb_id'])

    def test_network_budget_does_not_drop_unchecked_rows(self):
        first = self.request(10)
        second = self.request(20)
        self.tmdb._get.return_value = None
        self.assertEqual(self.fill(network_budget=1), 1)
        self.assertEqual(self.tmdb._get.call_count, 1)
        remaining = self.db.requests_needing_metadata(96)
        self.assertEqual(len(remaining), 1)
        self.assertIn(remaining[0]['id'], (first['id'], second['id']))


if __name__ == '__main__':
    unittest.main(verbosity=2)
