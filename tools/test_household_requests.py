"""Demandes du foyer : vraies routes Flask et base SQLite provisoire."""
import ast
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch

from flask import Flask, jsonify, request

from app.core.console_management import Management
from app.core.userdb import DuplicateMovieRequest, UserDB


class HouseholdRequestsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        path = Path(__file__).resolve().parents[1] / 'server.py'
        names = {
            '_request_public', '_request_in_library', '_request_copy_text', '_latin', '_request_scope',
            '_household_request_statuses', 'api_requests_status', 'api_requests_list', 'api_requests_create',
        }
        functions = [fn for fn in ast.parse(path.read_text(encoding='utf-8-sig')).body
                     if isinstance(fn, ast.FunctionDef) and fn.name in names]
        cls.routes = compile(ast.Module(body=functions, type_ignores=[]), str(path), 'exec')

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        location = patch('app.core.userdb._DB_PATH', Path(folder.name) / 'requests.db')
        location.start()
        self.addCleanup(location.stop)
        self.db = UserDB(legacy_admin_usernames=())
        self.addCleanup(self.db.close_thread_connection)
        self.ana = self.db.create_user('member-a', 'Ana', 'test-password')
        self.ben = self.db.create_user('member-b', 'Ben', 'test-password')
        self.actor = self.ana
        self.index = {'tv': {}, 'movie': {}, 'eps': {}}
        app = Flask(__name__)
        env = dict(app=app, request=request, jsonify=jsonify, _get_user=lambda: self.actor,
                   _is_admin=lambda user: False, get_user_db=lambda: self.db,
                   _requests_library_index=lambda: self.index, _requests_fill_metadata_bg=lambda: None,
                   os=SimpleNamespace(environ={'CV_NO_AUTOPILOT': '1'}), DuplicateMovieRequest=DuplicateMovieRequest)
        exec(self.routes, env)
        self.client = app.test_client()

    def submit(self, tid, **kwargs):
        return self.client.post('/api/requests', json={'title': 'Exemple', 'tmdb_id': tid, **kwargs})

    def statuses(self):
        return self.client.get('/api/requests/status').get_json()['requests']

    def test_other_member_sees_status_and_conflict_without_personal_fields(self):
        row = self.submit(123).get_json()['request']
        self.db.update_request(row['id'], admin_note='pour Ana')
        self.assertEqual(self.client.get('/api/requests').get_json()['requests'][0]['id'], row['id'])
        self.actor = self.ben
        expected = dict(tmdb_id=123, media_type='movie', season=0, episode=0, status='pending')
        self.assertEqual(self.statuses(), [expected])
        listed = self.client.get('/api/requests').get_json()
        self.assertEqual(listed['requests'], [])
        self.assertEqual(listed['household'], [expected])
        duplicate = self.submit(123)
        self.assertEqual(duplicate.status_code, 409)
        self.assertEqual(duplicate.get_json()['request'], expected)
        self.db.update_request(row['id'], status='refused')
        self.assertEqual(self.statuses(), [])
        self.assertEqual(self.submit(123).status_code, 200)
        self.actor = None
        self.assertEqual(self.client.get('/api/requests/status').status_code, 401)

    def test_episode_season_and_whole_scope_never_confuse_film_with_series(self):
        self.submit(456)
        self.assertEqual(self.submit(456, media_type='tv', season=2, episode=3).status_code, 200)
        self.actor = self.ben
        self.assertEqual(self.submit(456, media_type='tv', season=2).status_code, 200)
        self.assertEqual(self.submit(456, media_type='tv', season=2, episode=4).status_code, 409)
        self.assertEqual(self.submit(456, media_type='tv', season=1).status_code, 200)
        self.assertEqual(self.submit(456, media_type='tv').status_code, 200)
        self.assertEqual(self.submit(456, media_type='tv', season=5).status_code, 409)

    def test_fulfilled_removed_or_broken_remains_requestable(self):
        row = self.submit(333).get_json()['request']
        self.db.update_request(row['id'], status='added')
        self.index['movie'][333] = 'fixture.mkv'
        self.actor = self.ben
        self.assertEqual(self.submit(333).status_code, 409)
        self.assertEqual(self.statuses()[0]['status'], 'added')
        self.assertEqual(self.submit(333, broken=True).status_code, 200)
        self.index['movie'].clear()
        self.assertEqual(self.statuses()[0]['status'], 'pending')
        row = self.submit(334).get_json()['request']
        self.db.update_request(row['id'], status='added')
        self.assertNotIn(334, {s['tmdb_id'] for s in self.statuses()})
        self.assertEqual(self.submit(334).status_code, 200)

    def test_two_devices_create_only_one_persistent_request(self):
        barrier = Barrier(2)
        def submit(actor):
            try:
                barrier.wait(timeout=5)
                self.db.create_request(actor['id'], actor['display_name'], 'Exemple', tmdb_id=789)
                return 'created'
            except DuplicateMovieRequest:
                return 'existing'
            finally:
                self.db.close_thread_connection()
        with ThreadPoolExecutor(2) as pool:
            self.assertCountEqual(pool.map(submit, [self.ana, self.ben]), ['created', 'existing'])
        self.db.close_thread_connection()
        self.assertEqual(len(self.db.list_requests()), 1)

    def test_regie_preserves_every_request_beyond_one_thousand(self):
        connection = self.db._conn()
        with connection:
            connection.executemany(
                'INSERT INTO movie_requests(user_id, username, title, tmdb_id) VALUES(?,?,?,?)',
                ((self.ana['id'], 'Ana', 'Exemple', n) for n in range(1, 1004)))
        state = SimpleNamespace(state={'get_user_db': lambda: self.db})
        rows = Management.requests(state)['requests']
        self.assertEqual(len(rows), 1003)
        self.assertEqual(rows[0]['tmdb_id'], 1003)


if __name__ == '__main__':
    unittest.main()
