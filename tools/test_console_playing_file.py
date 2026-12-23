from contextlib import closing
import json
from pathlib import Path
import sqlite3
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request

from app.core.console_activity import project_devices
from app.core.console_playing_file import playing_file, remember_video
from app.core.server_console import Console


class ConsolePlayingFileTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.library = self.root / 'Médias'
        self.library.mkdir()
        (self.root / 'cache').mkdir()
        self.db = self.root / 'cache' / 'music.db'
        with closing(sqlite3.connect(self.db)) as db, db:
            db.execute('CREATE TABLE tracks(id, path, title, artist, album_key, has_cover)')
        self.track = self.library / 'Morceau.mp3'
        self.track.touch()
        self.add_track('1111111111111111', self.track)
        self.now = time.time()

    def add_track(self, id, path):
        with closing(sqlite3.connect(self.db)) as db, db:
            db.execute('INSERT INTO tracks VALUES (?,?,?,?,?,?)',
                       (id, str(path), 'Morceau', 'Artiste', 'album', 1))

    def test_legacy_music_uses_only_an_unambiguous_index_match(self):
        now = {'kind': 'music', 'title': 'Morceau', 'artist': 'Artiste', 'file_path': 'Faux.mp3'}
        device = {'device': 'pc', 'state': 'playing', 'now': now, 'last_seen': self.now}
        files = {}
        snapshot = project_devices([], [device], {}, self.root, self.now, files=files, secret='test')
        self.assertTrue(snapshot[0]['now']['file_available'])
        self.assertEqual(files['pc'].path, str(self.track))
        self.assertNotIn('Faux.mp3', json.dumps(snapshot))
        self.assertNotIn(str(self.track), json.dumps(snapshot))
        original_key = files['pc'].key

        copy = self.library / 'Copie.mp3'
        copy.touch()
        self.add_track('2222222222222222', copy)
        later = self.now + 35
        device['last_seen'] = later
        now['artwork_url'] = '/api/music/cover/1111111111111111'
        self.assertIsNone(playing_file(device, now, self.root, later, 'test'))
        now['track_id'] = '2222222222222222'
        selected = playing_file(device, now, self.root, later, 'test')
        self.assertEqual(selected.path, str(copy))
        self.assertIsNone(selected.authorize(original_key, [str(self.library)]))
        self.assertIsNone(playing_file(device, now, self.root, later + 46, 'test'))
        now['server_file'] = False
        self.assertIsNone(playing_file(device, now, self.root, later, 'test'))

    def test_video_requires_an_authenticated_indexed_session_matching_the_device(self):
        path = self.library / 'Film.mkv'
        path.touch()
        now = {'kind': 'movie', 'title': 'Film (2024)', 'session_id': 'session-verifiee'}
        device = {'device': 'tv', 'state': 'playing', 'now': now, 'last_seen': self.now, 'user_id': 71}
        remember_video(71, 'session-verifiee', str(path), 'movie', 'Film')
        selected = playing_file(device, now, self.root, self.now, 'test')
        self.assertEqual(selected.path, str(path))
        self.assertIsNone(selected.authorize(selected.key, [str(self.library)], lambda _: 'other'))
        self.assertIsNone(selected.authorize(selected.key, [str(self.root / 'Autre')]))
        self.assertIsNone(playing_file({**device, 'user_id': 72}, now, self.root, self.now, 'test'))
        self.assertIsNone(playing_file(device, {**now, 'title': 'Autre film'}, self.root, self.now, 'test'))
        self.assertIsNone(playing_file(device, {**now, 'kind': 'private'}, self.root, self.now, 'test'))

    def test_only_the_authenticated_local_route_returns_a_path(self):
        console = Console({'BASE': self.root, '_devices': {}, '_devices_lock': threading.Lock()}, 5174, None)
        console.collect = lambda: None
        console._gpu_loop = lambda: None
        console.management.roots = lambda: [{'kind': 'music', 'path': str(self.library)}]
        now = {'kind': 'music', 'title': 'Morceau', 'artist': 'Artiste'}
        device = {'device': 'pc', 'state': 'paused', 'now': now, 'last_seen': self.now}
        selected = playing_file(device, now, self.root, self.now, console.token)
        console._playing_files = {'pc': selected}
        console.start(self.temp.name)
        self.addCleanup(console.stop)
        base = f'http://127.0.0.1:{console.http.server_port}/playing-file?'
        headers = {'Authorization': 'Bearer ' + console.token}

        def request(params, request_headers):
            url = base + urllib.parse.urlencode(params)
            with urllib.request.urlopen(urllib.request.Request(url, headers=request_headers), timeout=3) as reply:
                return json.load(reply)

        params = {'device': 'pc', 'key': selected.key}
        with self.assertRaises(urllib.error.HTTPError) as denied:
            request(params, {})
        self.assertEqual(denied.exception.code, 403)
        with self.assertRaises(urllib.error.HTTPError) as stale:
            request({**params, 'key': 'f' * 24}, headers)
        self.assertEqual(stale.exception.code, 404)
        expected = {'path': str(self.track), 'directory': str(self.library), 'name': 'Morceau.mp3'}
        self.assertEqual(request(params, headers), expected)
        self.track.unlink()
        # The production storage layer can cache a recent positive file stat.
        # The endpoint guards a fresh activity key independently of that cache.
        console._playing_files = {}
        with self.assertRaises(urllib.error.HTTPError) as removed:
            request(params, headers)
        self.assertEqual(removed.exception.code, 404)
