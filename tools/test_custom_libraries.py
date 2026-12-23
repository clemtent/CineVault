import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from flask import Flask, request

from app.core import library_access, library_sources
from app.core.console_management import Management
from app.core.custom_libraries import Catalog, register_routes
from app.core.library_preferences import LibraryPreferences, LibraryPreferenceError


class CustomLibraryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.addCleanup(patch.stopall)
        patch.object(library_sources, 'CONFIG', self.root / 'sources.json').start()
        self.manager = Management({'BASE': self.root})
        self.prefs = self.manager.library_preferences
        self.folder = self.root / 'Collection'
        self.folder.mkdir()
        self.id = self.manager.change_library('add', {'kind': 'mixed', 'label': 'Famille'})['id']
        self.manager.add_source({'kind': self.id, 'path': str(self.folder)})
        app = Flask(__name__)
        self.grants = {self.id: True}
        register_routes(app, self.prefs, lambda: (request.headers.get('User'), False),
                        lambda key, user: key in self.prefs.active_ids() and key in library_access.effective(
                            self.grants if user == 'member' else {}, user == 'admin', self.prefs.account_labels()),
                        Catalog())
        self.client = app.test_client()
        self.url = '/api/libraries/' + self.id + '/items'

    def test_duplicate_types_independent_ids_persistence_and_recovery(self):
        second = self.manager.change_library('add', {'label': 'Archives', 'kind': 'mixed'})['id']
        self.assertNotEqual(second, self.id)
        self.assertEqual(len(self.prefs.rows()), 8)
        with self.assertRaises(LibraryPreferenceError):
            self.manager.change_library('add', {'label': '  famille ', 'kind': 'photos'})
        self.manager.change_library('update', {'id': self.id, 'label': 'Photos du foyer'})
        self.manager.change_library('remove', {'id': self.id})
        self.assertNotIn(self.id, LibraryPreferences(self.root).active_ids())
        self.manager.change_library('add', {'id': self.id})
        self.assertIn(self.id, LibraryPreferences(self.root).active_ids())
        self.assertEqual(library_sources.paths(self.id, []), [str(self.folder)])
        with self.assertRaises(LibraryPreferenceError):
            self.manager.add_source({'kind': second, 'path': str(self.folder / 'Vacances')})
        self.assertTrue(library_access.effective({}, True, self.prefs.account_labels()) >= {self.id, second})
        self.assertFalse(library_access.effective({}, False, self.prefs.account_labels()) & {self.id, second})

    def test_sort_filter_paginate_and_read_with_permissions(self):
        album = self.folder / 'Vacances'
        album.mkdir()
        for name in ('Photo 10.jpg', 'Photo 2.JPG', 'Circuit.MOV', 'Notes.pdf', 'ignore.html', 'script.svg'):
            (album / name).write_bytes(b'0123456789')
        os.utime(album / 'Photo 10.jpg', (123456, 123456))
        member = {'User': 'member'}
        all_items = self.client.get(self.url, headers=member).json
        self.assertEqual(all_items['total'], 4)
        photos = self.client.get(self.url + '?category=photo', headers=member).json['items']
        self.assertEqual([p['name'] for p in photos], ['Photo 2.JPG', 'Photo 10.jpg'])
        self.assertEqual(photos[0]['folder'], 'Vacances')
        self.assertEqual(self.client.get(self.url + '?q=vacances&limit=1&offset=1', headers=member).json['total'], 4)
        self.assertEqual(self.client.get(self.url + '?sort=date', headers=member).json['items'][-1]['name'], 'Photo 10.jpg')
        video = next(item for item in all_items['items'] if item['category'] == 'video')
        doc = next(item for item in all_items['items'] if item['category'] == 'document')
        with self.client.get(video['url'], headers={**member, 'Range': 'bytes=3-6'}) as response:
            self.assertEqual((response.status_code, response.data), (206, b'3456'))
        with self.client.get(doc['url'], headers=member) as response:
            self.assertIn('attachment', response.headers['Content-Disposition'])
        self.assertEqual(self.client.get(self.url).status_code, 401)
        self.grants.clear()
        self.assertEqual(self.client.get(self.url, headers=member).status_code, 403)
        self.assertEqual(self.client.get(video['url'], headers=member).status_code, 403)
        self.manager.change_library('remove', {'id': self.id})
        self.assertEqual(self.client.get(video['url'], headers={'User': 'admin'}).status_code, 403)

    def test_removing_source_invalidates_old_file_urls_immediately(self):
        (self.folder / 'portrait.webp').write_bytes(b'picture')
        user = {'User': 'member'}
        item = self.client.get(self.url, headers=user).json['items'][0]
        self.manager.remove_source(library_sources.entries()[0]['id'])
        self.assertEqual(self.client.get(item['url'], headers=user).status_code, 404)
        self.assertEqual(self.client.get(self.url, headers=user).json['total'], 0)
        self.assertTrue((self.folder / 'portrait.webp').is_file())


if __name__ == '__main__':
    unittest.main()
