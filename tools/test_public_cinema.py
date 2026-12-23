"""Regression checks for public TMDB highlights, without credentials or internet."""
import json
import time
import unittest
from unittest.mock import Mock, patch

from app.api import public_cinema
from app.api.public_cinema import refresh, snapshot, _videos


class PublicCinemaTest(unittest.TestCase):
    def setUp(self):
        self.client = Mock()
        self.client._get.side_effect = self.fetch
        self.client.cache.get_api_cache_row.return_value = ('{}', int(time.time()))
        self.client._pick_logo.return_value = '/logo.png'

    def fetch(self, endpoint, *args, **kwargs):
        if endpoint.startswith('trending'):
            title = {'id': 31, 'poster_path': '/a.jpg', 'backdrop_path': '/b.jpg',
                     'name': 'Series', 'title': 'Film', 'file_path': 'private', 'in_library': True}
            return {'results': [title, dict(title, adult=True), dict(title, poster_path='/static/uploads/x')]}
        return {'runtime': 91, 'overview': 'Description'}

    def test_public_and_cached(self):
        data = refresh(self.client)
        self.assertEqual(len(data['movie']), 1)
        self.assertEqual(data['tv'][0]['title'], 'Series')
        self.assertEqual(data['movie'][0]['duration'], '1 h 31')
        self.assertNotIn('private', json.dumps(data))
        self.assertNotIn('in_library', json.dumps(data))
        self.client.cache.get_api_cache.return_value = json.dumps(data)
        self.client._get.reset_mock()
        self.assertFalse(snapshot(self.client)['stale'])
        self.client._get.assert_not_called()

    def test_no_partial_update(self):
        self.client._get.side_effect = lambda ep, *a, **kw: None if ep.startswith('trending/tv') else self.fetch(ep)
        self.assertIsNone(refresh(self.client))
        self.client.cache.set_api_cache.assert_not_called()

    def test_languages_and_keys(self):
        fr = {'site':'YouTube', 'type':'Trailer', 'iso_639_1':'fr', 'key':'x'*11}
        en = dict(fr, iso_639_1='en', key='y'*11)
        items = [en, dict(fr,key='../'), dict(fr,site='other'), dict(fr,type='Clip'), fr, fr]
        self.assertEqual(_videos({'videos':{'results': items}}), [fr['key'],en['key']])
        self.assertEqual(_videos({'videos':{'results': items}}, 'en'), [en['key'],fr['key']])

    def test_english_edition(self):
        data = refresh(self.client, 'en')
        self.assertEqual(data['movie'][0]['title'], 'Film')
        for call in self.client._get.call_args_list:
            self.assertEqual(call.args[1]['language'], 'en-US')
        self.assertEqual(self.client.cache.set_api_cache.call_args.args[0], 'public-cinema:day:v1:en')

    def test_french_calls_unchanged(self):
        refresh(self.client)
        trending = [c for c in self.client._get.call_args_list if c.args[0].startswith('trending')]
        self.assertTrue(all(c.args[1] is None for c in trending))
        self.assertTrue(all('language' not in (c.args[1] or {}) for c in self.client._get.call_args_list))
        self.assertEqual(self.client.cache.set_api_cache.call_args.args[0], 'public-cinema:day:v1')

    def test_english_waits_on_french(self):
        french = refresh(self.client)
        self.client.cache.get_api_cache.side_effect = (
            lambda key: json.dumps(french) if key == 'public-cinema:day:v1' else None)
        with patch.dict(public_cinema._next_attempt, {'en': float('inf')}):
            data = snapshot(self.client, 'en')
        self.assertEqual(data['lang'], 'fr')
        self.assertTrue(data['stale'])
        self.assertEqual(data['movie'][0]['title'], 'Film')
        self.assertEqual(snapshot(self.client, 'xx')['lang'], 'fr')

