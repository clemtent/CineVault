"""Canal local factice, secret privé et commandes sans serveur de production."""
import ast
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, ExitStack
from pathlib import Path
import json
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
import urllib.request
from urllib.error import HTTPError
from unittest.mock import Mock, patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.core.server_console import Console, redact
import media_work
from app.core import console_activity
from app.core.userdb import OwnerSetupUnavailable, UserDB


class ConsoleTest(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.console=Console({'BASE':Path(self.temp.name),'_devices':{},'_devices_lock':threading.Lock()},5174,None)
        self.console._gpu_loop=lambda: None
        self.console.start(self.temp.name)
        self.url='http://127.0.0.1:'+str(self.console.http.server_port)

    def tearDown(self):
        self.console.stop()
        media_work.pause_background(False)
        media_work.set_download_budget(8)
        self.temp.cleanup()

    def request(self,path,auth=True,data=None,origin=None):
        headers={'Authorization':'Bearer '+self.console.token} if auth else {}
        if origin: headers['Origin']=origin
        req=urllib.request.Request(self.url+path,headers=headers,data=json.dumps(data).encode() if data else None)
        with urllib.request.urlopen(req,timeout=2) as r: return json.load(r)

    def test_secret_and_browser_origin(self):
        with self.assertRaises(HTTPError) as error: self.request('/snapshot',auth=False)
        self.assertEqual(error.exception.code,403)
        with self.assertRaises(HTTPError): self.request('/snapshot',origin='https://example.com')
        self.assertIsInstance(self.request('/snapshot'),dict)
        descriptor=json.loads((Path(self.temp.name)/'connection.json').read_text())
        self.assertEqual(descriptor['pid'],__import__('os').getpid())
        self.assertGreater(len(descriptor['token']),40)

    def test_metrics_and_control(self):
        self.console.collect()
        data=self.request('/snapshot')
        self.assertIn('system',data)
        self.assertIn('capacities',data)
        self.assertNotIn('token',data)
        self.request('/pause',data={'paused':True})
        self.assertTrue(media_work.status()['paused'])
        self.request('/budget',data={'mbps':15})
        self.assertEqual(media_work.status()['download_mbps'],15)
        with self.assertRaises(HTTPError): self.request('/shutdown',data={'yes':True})

    def test_transcoding_snapshot_publishes_current_server_measurements(self):
        counters = {'hardware': {'active': 1, 'limit': 6}}
        self.console.state['_transcode_session_counters'] = lambda: counters
        self.console._check_transcoding(lambda: {'hardware_encoders': ['h264_amf']})
        self.console.collect()
        self.assertEqual(self.request('/snapshot')['transcoding'], {
            'status': 'ready', 'sessions': counters, 'hardware_encoders': ['h264_amf'],
        })

    def test_libraries_are_private_to_manage_and_keep_their_media_when_removed(self):
        from app.core.library_access import IDS
        from app.core.library_preferences import LibraryPreferences

        for path, data, origin in (('/libraries', None, None),
                                   ('/libraries/remove', {'id': 'music'}, None),
                                   ('/libraries/update', {'id': 'music', 'enabled': False}, 'https://example.com')):
            with self.assertRaises(HTTPError) as denied:
                self.request(path, auth=origin is not None, data=data, origin=origin)
            self.assertEqual(denied.exception.code, 403)
        self.console.collect()
        self.assertTrue(self.request('/snapshot')['library_management_supported'])
        initial = self.request('/libraries')['libraries']
        self.assertEqual([row['id'] for row in initial], list(IDS))
        self.assertTrue(all(row['present'] and row['enabled'] for row in initial))

        root = Path(self.temp.name)
        track = root / 'music.m4a'
        track.write_bytes(b'untouched')
        response = self.request('/libraries/update', data={'id': 'music', 'label': ' Mes albums ', 'enabled': False})
        updated = next(row for row in response['libraries'] if row['id'] == 'music')
        self.assertEqual(updated['label'], 'Mes albums')
        self.assertTrue(updated['present'])
        self.assertFalse(updated['enabled'])
        self.request('/libraries/remove', data={'id': 'music'})
        saved = LibraryPreferences(root)
        removed = next(row for row in saved.rows() if row['id'] == 'music')
        self.assertFalse(removed['present'])
        self.assertFalse(removed['enabled'])
        self.assertEqual(track.read_bytes(), b'untouched')
        self.assertNotIn('music', saved.active_ids())
        with self.assertRaises(HTTPError) as invalid:
            self.request('/libraries/add', data={'id': 'music', 'label': 'Ceci\ncontient un saut'})
        self.assertEqual(invalid.exception.code, 400)
        self.assertFalse(next(row for row in self.request('/libraries')['libraries'] if row['id'] == 'music')['present'])
        restored = self.request('/libraries/add', data={'id': 'music'})
        self.assertEqual(next(row for row in restored['libraries'] if row['id'] == 'music'),
                         {**removed, 'present': True, 'enabled': True})
        self.assertIn('music', LibraryPreferences(root).active_ids())

    def test_player_uses_global_libraries_with_account_permissions(self):
        from types import SimpleNamespace
        from flask import Flask, jsonify, request
        from app.core import library_access
        from app.core.library_preferences import LibraryPreferenceError

        tree = ast.parse((Path(__file__).resolve().parents[1] / 'server.py').read_text(encoding='utf-8'))
        names = {'_auth_state', '_auth_refused', '_account_library_rights', '_libraries_for', '_lib_allowed',
                 '_route_library', '_library_denied_response', '_library_access_guard', '_lib_item_denied',
                 '_lib_strip', '_lib_strip_response', '_library_filter', 'api_libraries'}
        constants = {'_LIB_ROUTES', '_LIB_ROUTE_EXEMPT', '_LIB_EMPTY_LIST_ROUTES', '_LIB_FILTERED_ROUTES',
                     '_LIB_COLLECTIONS', '_USER_LIBS_TTL'}
        program = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in names
                   or isinstance(node, ast.Assign) and any(getattr(t, 'id', None) in constants for t in node.targets)]
        app = Flask(__name__)

        def user():
            login = request.headers.get('X-Test-Login')
            return {'id': 1 if login == 'admin' else 2, 'admin': login == 'admin'} if login else None

        preferences = self.console.management.library_preferences
        scope = {'app': app, 'jsonify': jsonify, 'request': request, 'json': json, 'time': time,
                 '_NOTSET': object(), '_libacc': library_access, '_user_libs_cache': {},
                 '_get_user': user, '_is_admin': lambda u: u['admin'], '_token_candidates': lambda: (),
                 'get_user_db': lambda: SimpleNamespace(library_overrides=lambda _: {'movies': False, 'other': True}),
                 '_library_preferences': preferences, '_library_roots': lambda: {},
                 '_MEDIA_PATH_ROUTES': {'/api/stream/check': {'path': 'video'}},
                 '_library_of_path': lambda path: 'music' if 'music' in path else None,
                 'LibraryPreferenceError': LibraryPreferenceError}
        exec(compile(ast.Module(body=program, type_ignores=[]), 'libraries-fixture', 'exec'), scope)
        app.after_request(scope['_library_filter'])
        app.add_url_rule('/api/music/home', 'music_home', lambda: jsonify({'tracks': [1]}))
        app.add_url_rule('/api/stream/check', 'stream', lambda: jsonify({'status': 'ok'}))
        app.add_url_rule('/api/new-content', 'new_content', lambda: jsonify(
            {'movies': [{'title': 'Film'}], 'episodes': [{'show': 'Série'}], 'total': 2}))

        player = app.test_client()
        member = {'X-Test-Login': 'member'}
        admin = {'X-Test-Login': 'admin'}
        self.assertNotIn('other', {row['id'] for row in player.get('/api/libraries').json['libraries']})
        self.assertIn('other', {row['id'] for row in player.get('/api/libraries', headers=member).json['libraries']})
        self.assertNotIn('movies', {row['id'] for row in player.get('/api/libraries', headers=member).json['libraries']})
        self.request('/libraries/update', data={'id': 'movies', 'label': 'Films du foyer'})
        self.request('/libraries/update', data={'id': 'series', 'enabled': False})
        self.request('/libraries/remove', data={'id': 'music'})
        config = player.get('/api/libraries', headers=admin)
        self.assertEqual(config.headers['Cache-Control'], 'private, no-store')
        labels = {row['id']: row['label'] for row in config.json['libraries']}
        self.assertEqual(labels['movies'], 'Films du foyer')
        self.assertNotIn('series', labels)
        self.assertNotIn('music', labels)
        self.assertEqual(player.get('/api/music/home').status_code, 403)
        self.assertEqual(player.get('/api/music/home', headers=admin).status_code, 403)
        self.assertEqual(player.get('/api/stream/check?path=D:/music/song.mp3', headers=admin).status_code, 403)
        self.assertEqual(player.get('/api/new-content', headers=admin).json,
                         {'movies': [{'title': 'Film'}], 'episodes': [], 'total': 1})
        self.request('/libraries/add', data={'id': 'music'})
        self.assertEqual(player.get('/api/music/home', headers=admin).status_code, 200)

    def test_dashboard_history_is_private_and_separate_from_the_snapshot(self):
        self.console.collect()
        self.console.telemetry_history.stop()
        with self.assertRaises(HTTPError) as unauthorized:
            self.request('/history?minutes=15', auth=False)
        self.assertEqual(unauthorized.exception.code, 403)
        with self.assertRaises(HTTPError) as cross_origin:
            self.request('/history?minutes=15', origin='https://example.com')
        self.assertEqual(cross_origin.exception.code, 403)
        for path in ('/history?minutes=2', '/history?minutes=15&minutes=1440', '/history?minutes='):
            with self.assertRaises(HTTPError) as invalid:
                self.request(path)
            self.assertEqual(invalid.exception.code, 400)
        state = self.request('/snapshot')
        self.assertIs(state['history_supported'], True)
        self.assertLessEqual(len(state['history']), 120)
        self.assertNotIn('bucket_s', state)
        retained = self.request('/history?minutes=1440')
        self.assertEqual(retained['bucket_s'], 300)
        self.assertTrue(retained['items'])
        self.assertIn('ram_used', retained['items'][-1])

    def test_household_tools_are_private_and_avatar_body_limit_is_scoped(self):
        import base64
        import io
        from PIL import Image

        with patch('app.core.userdb._DB_PATH', Path(self.temp.name) / 'family-fixture.db'), \
                patch('app.core.household_invitations.public_origin', return_value=None):
            db = UserDB()
            try:
                db.create_first_owner('owner', 'Propriétaire', 'mot-de-passe-local')
                self.console.state.update(get_user_db=lambda: db,
                                          _is_admin=lambda user: db.is_administrator(user['id']))
                with self.assertRaises(HTTPError) as forbidden:
                    self.request('/invitations', auth=False)
                self.assertEqual(forbidden.exception.code, 403)
                created = self.request('/invitations', data={
                    'origin': 'http://192.168.1.20:5174', 'email': 'famille@example.com',
                    'library_access': {'series': True}, 'expires_days': 3,
                })
                token = created['link'].split('#')[1]
                private_list = self.request('/invitations')
                self.assertEqual(private_list['items'][0]['email'], 'famille@example.com')
                self.assertNotIn(token, json.dumps(private_list))
                revoked = self.request('/invitations/revoke', data={'id': created['invitation']['id']})
                self.assertEqual(revoked['invitation']['status'], 'revoked')

                avatar = io.BytesIO()
                Image.effect_noise((340, 340), 36).save(avatar, format='PNG')
                avatar_data = base64.b64encode(avatar.getvalue()).decode('ascii')
                self.assertGreater(len(avatar_data), 8192)
                account = self.request('/accounts', data={
                    'username': 'membre-photo', 'password': 'mot-de-passe-membre',
                    'display_name': 'Membre avec photo', 'library_access': {'movies': True},
                    'avatar_base64': avatar_data,
                })['account']
                self.assertTrue(account['avatar_url'].startswith('/static/uploads/avatars/avatar_regie_'))
                with self.assertRaises(HTTPError) as bounded:
                    self.request('/invitations', data={'ignored': avatar_data})
                self.assertEqual(bounded.exception.code, 413)
                self.console.collect()
                summary = self.request('/snapshot')
                self.assertTrue(summary['invitations_supported'])
                self.assertTrue(summary['avatar_upload_supported'])
                self.assertNotIn('famille@example.com', json.dumps(summary))
            finally:
                db.close_thread_connection()

    def test_gpu_snapshot_exposes_adapters_and_keeps_legacy_chart_units(self):
        console = Console({'BASE': Path(self.temp.name)}, 5174, None)
        console.gpus = (
            {'id': 'radeon', 'name': 'Radeon de test', 'util': 0.0,
             'dedicated_used_bytes': 512 * 1024**2, 'dedicated_total_bytes': 4 * 1024**3,
             'shared_used_bytes': 32 * 1024**2, 'source': 'Windows'},
            {'id': 'secondary', 'name': 'Deuxième carte'},
        )
        console.collect()
        sample = json.loads(json.dumps(console.data))
        self.assertEqual([row['id'] for row in sample['gpus']], ['radeon', 'secondary'])
        self.assertEqual(sample['gpus'][0]['dedicated_used_bytes'], 512 * 1024**2)
        self.assertEqual(sample['gpu']['mem_used'], 512)
        self.assertEqual(sample['history'][-1]['gpu_id'], 'radeon')
        self.assertEqual(sample['history'][-1]['gpu'], 0.0)
        self.assertEqual(sample['history'][-1]['vram'], 512)
        self.assertNotIn('encode', sample['history'][-1])

    def test_private_accounts_use_existing_login_and_library_permissions(self):
        db_file = Path(self.temp.name) / 'accounts-fixture.db'
        with patch('app.core.userdb._DB_PATH', db_file):
            db = UserDB()
            try:
                self.console.state.update({
                    'get_user_db': lambda: db,
                    '_is_admin': lambda account: db.is_administrator(account['id']),
                    '_libs_cache_clear': Mock(),
                })
                admin = db.create_first_owner('admin-test', 'Admin Test', 'admin-test-password')
                member_data = {
                    'username': 'lecteur-test',
                    'display_name': 'Lecteur Test',
                    'password': 'lecteur-test-password',
                    'library_access': {'movies': True, 'music': False, 'other': False},
                }
                for path, data in [('/accounts', None), ('/accounts', member_data),
                                   ('/accounts/access', {'id': admin['id'], 'library_access': {'movies': False}})]:
                    for credentials in ({'auth': False}, {'origin': 'https://example.com'}):
                        with self.assertRaises(HTTPError) as error:
                            self.request(path, data=data, **credentials)
                        self.assertEqual(error.exception.code, 403)
                self.assertIsNone(db.get_user_by_username(member_data['username']))

                self.console.collect()
                self.assertTrue(self.request('/snapshot')['accounts_supported'])
                created = self.request('/accounts', data=member_data)['account']
                self.assertEqual(set(created), {
                    'id', 'username', 'display_name', 'role', 'library_access', 'avatar_color', 'created_at',
                })
                self.assertEqual(created['role'], 'member')
                self.assertEqual(db.library_overrides(created['id']), {'movies': 1, 'music': 0, 'other': 0})
                token = db.login(member_data['username'], member_data['password'])
                self.assertEqual(db.validate_token(token)['id'], created['id'])
                accounts = self.request('/accounts')
                self.assertEqual(created, accounts['accounts'][1])
                self.assertEqual(accounts['accounts'][0]['role'], 'admin')
                self.assertTrue(all(accounts['accounts'][0]['library_access'].values()))
                self.assertIn('other', {library['id'] for library in accounts['libraries'] if library['private']})

                changed = self.request('/accounts/access', data={
                    'id': created['id'], 'library_access': {'movies': False, 'music': True},
                })['account']
                self.assertFalse(changed['library_access']['movies'])
                self.assertTrue(changed['library_access']['music'])
                self.assertFalse(changed['library_access']['other'])
                self.console.state['_libs_cache_clear'].assert_called_once_with()

                rejected = [
                    ('/accounts', {**member_data, 'username': 'LECTEUR-TEST'}, 409),
                    ('/accounts', {**member_data, 'library_access': {'other': 'false'}}, 400),
                    ('/accounts/access', {'id': admin['id'], 'library_access': {'movies': False}}, 409),
                ]
                for path, data, status in rejected:
                    with self.assertRaises(HTTPError) as error:
                        self.request(path, data=data)
                    self.assertEqual(error.exception.code, status)
                self.assertEqual(len(self.request('/accounts')['accounts']), 2)
            finally:
                db._conn().close()

    def test_accounts_share_only_local_raster_profile_metadata(self):
        with patch('app.core.userdb._DB_PATH', Path(self.temp.name) / 'avatars-fixture.db'), ExitStack() as cleanup:
            db = UserDB()
            cleanup.callback(db.close_thread_connection)
            owner = db.create_first_owner('photo-test', 'Photo Test', 'photo-test-password')
            self.console.state.update({'get_user_db': lambda: db,
                                       '_is_admin': lambda account: db.is_administrator(account['id'])})
            path = f"/static/uploads/avatars/avatar_{owner['id']}_1741020000.webp"
            db.update_profile(owner['id'], avatar_url=path, avatar_color='#2a98BF', bio='Privée')
            account = self.request('/accounts')['accounts'][0]
            self.assertEqual(account['avatar_url'], path)
            self.assertEqual(account['avatar_color'], '#2a98BF')
            self.assertEqual(account['created_at'], owner['created_at'])
            self.assertNotIn('bio', account)
            for invalid in (
                'https://elsewhere.example/avatar.jpg', '//elsewhere.example/avatar.jpg',
                '/static/uploads/avatars/../preview.jpg', '/static/uploads/avatars/%2favatar.jpg',
                '/static/uploads/avatars/logo.svg', '/static/uploads/avatars/avatar.jpg?token=hidden',
                '/static/uploads/backdrops/cover.jpg',
            ):
                with self.subTest(invalid=invalid):
                    db.update_profile(owner['id'], avatar_url=invalid, avatar_color='red')
                    account = self.request('/accounts')['accounts'][0]
                    self.assertNotIn('avatar_url', account)
                    self.assertNotIn('avatar_color', account)

    def test_member_deletion_is_private_targeted_and_revokes_sessions(self):
        with patch('app.core.userdb._DB_PATH', Path(self.temp.name) / 'deletion-fixture.db'), ExitStack() as cleanup:
            db = UserDB()
            cleanup.callback(db.close_thread_connection)
            clear = Mock()
            self.console.state.update({'get_user_db': lambda: db, '_libs_cache_clear': clear,
                                       '_is_admin': lambda account: db.is_administrator(account['id'])})
            owner = db.create_first_owner('owner-test', 'Owner Test', 'owner-test-password')
            member = db.create_user('Member-test', 'Member Test', 'member-test-password',
                                    library_access={'movies': False})
            other = db.create_user('other-test', 'Other Test', 'other-test-password', library_access={'music': False})
            token = db.login(member['username'], 'member-test-password')
            other_token = db.login(other['username'], 'other-test-password')
            conn = db._conn()
            film = Path(self.temp.name) / 'fixture.mp4'
            film.write_bytes(b'media fixture')
            with conn:
                conn.execute('CREATE TABLE cv_video_list_members (list_id INTEGER, user_id INTEGER)')
                for account in (member, other):
                    conn.execute('INSERT INTO cv_video_list_members VALUES (1, ?)', (account['id'],))
                    conn.execute("INSERT INTO user_favorites (user_id,kind,key) VALUES (?,'movie',?)",
                                 (account['id'], str(film)))

            self.assertTrue(self.request('/accounts')['member_deletion_supported'])
            path = '/accounts/delete'
            payload = {'id': member['id'], 'username': member['username']}
            for params in ({'auth': False}, {'origin': 'https://example.com'}):
                with self.assertRaises(HTTPError) as error:
                    self.request(path, data=payload, **params)
                self.assertEqual(error.exception.code, 403)
            for invalid in ({'id': owner['id'], 'username': owner['username']},
                            {**payload, 'username': member['username'].lower()}):
                with self.assertRaises(HTTPError) as error:
                    self.request(path, data=invalid)
                self.assertEqual(error.exception.code, 409)
            self.assertEqual(db.validate_token(token)['id'], member['id'])
            clear.assert_not_called()

            self.assertEqual(self.request(path, data=payload), {'ok': True, 'id': member['id']})
            events = self.request('/journal')['items']
            self.assertEqual([row['msg'] for row in events if row['tag'] == 'accounts'],
                             ['Compte membre supprimé'])
            self.assertNotIn(member['username'], str(events))
            clear.assert_called_once_with()
            self.assertIsNone(db.validate_token(token))
            self.assertIsNone(db.get_user_by_id(member['id']))
            self.assertFalse(db.set_library_accesses(member['id'], {'movies': True}))
            self.assertEqual(db.library_overrides(member['id']), {})
            self.assertEqual(db.favorite_keys(member['id'], 'movie'), {})
            self.assertEqual(db.validate_token(other_token)['id'], other['id'])
            self.assertIn(str(film), db.favorite_keys(other['id'], 'movie'))
            self.assertEqual(db.library_overrides(other['id']), {'music': 0})
            self.assertEqual([row[0] for row in conn.execute('SELECT user_id FROM cv_video_list_members')], [other['id']])
            self.assertTrue(db.is_administrator(owner['id']))
            self.assertTrue(film.exists())

            replacement = db.create_user(member['username'], 'New Account', 'new-account-password')
            with self.assertRaises(HTTPError) as error:
                self.request(path, data=payload)
            self.assertEqual(error.exception.code, 404)
            self.assertEqual(db.get_user_by_id(replacement['id'])['username'], member['username'])
            clear.assert_called_once_with()

    def test_member_deletion_rolls_back_grant_and_session_changes_on_failure(self):
        with patch('app.core.userdb._DB_PATH', Path(self.temp.name) / 'deletion-rollback-fixture.db'), ExitStack() as cleanup:
            db = UserDB()
            cleanup.callback(db.close_thread_connection)
            db.create_first_owner('owner-test', 'Owner Test', 'owner-test-password')
            member = db.create_user('member-test', 'Member Test', 'member-test-password',
                                    library_access={'movies': False})
            token = db.login(member['username'], 'member-test-password')
            clear = Mock()
            self.console.state.update({'get_user_db': lambda: db, '_libs_cache_clear': clear,
                                       '_is_admin': lambda account: db.is_administrator(account['id'])})
            db._conn().executescript("""
                CREATE TRIGGER test_refuse_account_delete BEFORE DELETE ON users
                    BEGIN SELECT RAISE(ABORT, 'test rollback'); END;
            """)
            with self.assertRaises(HTTPError) as error:
                self.request('/accounts/delete', data={'id': member['id'], 'username': member['username']})
            self.assertEqual(error.exception.code, 503)
            self.assertEqual(db.validate_token(token)['id'], member['id'])
            self.assertEqual(db.library_overrides(member['id']), {'movies': 0})
            clear.assert_not_called()

    def test_account_creation_rolls_back_when_library_grants_fail(self):
        db_file = Path(self.temp.name) / 'atomic-accounts-fixture.db'
        with patch('app.core.userdb._DB_PATH', db_file):
            db = UserDB()
            try:
                db.create_first_owner('admin-test', 'Admin Test', 'admin-test-password')
                self.console.state.update({'get_user_db': lambda: db,
                                           '_is_admin': lambda account: db.is_administrator(account['id'])})
                db._conn().executescript("""
                    CREATE TRIGGER test_refuse_grant BEFORE INSERT ON library_access
                        WHEN NEW.library='music'
                    BEGIN SELECT RAISE(ABORT, 'test rollback'); END;
                """)
                with self.assertRaises(HTTPError) as error:
                    self.request('/accounts', data={
                        'username': 'rollback-test', 'display_name': 'Rollback Test',
                        'password': 'rollback-test-password',
                        'library_access': {'movies': True, 'music': False},
                    })
                self.assertEqual(error.exception.code, 503)
                self.assertIsNone(db.get_user_by_username('rollback-test'))
                self.assertEqual(db.all_library_overrides(), {})
            finally:
                db._conn().close()

    def test_first_owner_is_private_atomic_and_excludes_public_signup(self):
        from flask import Flask, jsonify, request

        with patch('app.core.userdb._DB_PATH', Path(self.temp.name) / 'first-owner.db'), ExitStack() as cleanup:
            db = UserDB(legacy_admin_usernames={'legacy-admin-test'})
            cleanup.callback(db.close_thread_connection)

            # Vérifie les fonctions du vrai serveur sans l'importer ni démarrer ses services.
            tree = ast.parse((Path(__file__).resolve().parents[1] / 'server.py').read_text(encoding='utf-8'))
            functions = [node for node in tree.body if isinstance(node, ast.FunctionDef)
                         and node.name in {'_is_admin', '_signup_refusal', 'api_auth_register'}]
            app = Flask(__name__)
            scope = {'app': app, 'get_user_db': lambda: db, 'request': request,
                     '_is_remote_request': lambda: False,
                     'jsonify': jsonify, '_set_token_cookie': lambda response, token: response,
                     '_record_auth_connection': lambda *args: None}
            exec(compile(ast.Module(body=functions, type_ignores=[]), 'auth-fixture', 'exec'), scope)
            self.console.state.update({'get_user_db': lambda: db, '_is_admin': scope['_is_admin']})
            public = app.test_client()
            member = {'username': 'legacy-admin-test', 'display_name': 'Lecteur', 'password': 'test-password'}
            owner = {'username': 'owner-test', 'display_name': 'Premier admin', 'password': 'another-test-password'}

            self.assertTrue(self.request('/accounts')['owner_setup_required'])
            for credentials in ({'auth': False}, {'origin': 'https://example.org'}):
                with self.assertRaises(HTTPError) as denied:
                    self.request('/accounts/owner', data=owner, **credentials)
                self.assertEqual(denied.exception.code, 403)
            with self.assertRaises(HTTPError) as pending:
                self.request('/accounts', data={**member, 'library_access': {}})
            self.assertEqual(pending.exception.code, 409)
            rejected = public.post('/api/auth/register', json=member)
            self.assertEqual(rejected.status_code, 409)
            self.assertEqual(rejected.json['code'], 'owner_setup_required')
            self.assertEqual(public.post('/accounts/owner', json=owner).status_code, 404)

            def claim(number):
                try:
                    return self.request('/accounts/owner', data={**owner, 'username': f'owner-{number}'})['account']
                except HTTPError as error:
                    return error.code

            with ThreadPoolExecutor(max_workers=2) as pool:
                results = list(pool.map(claim, (1, 2)))
            self.assertEqual(results.count(409), 1)
            account = next(result for result in results if isinstance(result, dict))
            self.assertEqual(account['role'], 'admin')
            self.assertTrue(all(account['library_access'].values()))
            self.assertNotIn('password', account)
            token = db.login(account['username'], owner['password'])
            self.assertTrue(scope['_is_admin'](db.validate_token(token)))
            self.assertFalse(self.request('/accounts')['owner_setup_required'])
            self.assertEqual(len(db.list_users()), 1)

            registered = public.post('/api/auth/register', json=member)
            self.assertEqual(registered.status_code, 200)
            self.assertFalse(scope['_is_admin'](db.validate_token(registered.json['token'])))
            db.close_thread_connection()
            reopened = UserDB(legacy_admin_usernames={'legacy-admin-test'})
            try:
                self.assertTrue(reopened.is_administrator(account['id']))
                self.assertFalse(reopened.is_administrator(registered.json['user']['id']))
                self.assertFalse(reopened.owner_setup_required())
                with self.assertRaises(OwnerSetupUnavailable):
                    reopened.create_first_owner(**owner)
            finally:
                reopened.close_thread_connection()

    def test_owner_grant_failure_rolls_back_user_and_allows_retry(self):
        with patch('app.core.userdb._DB_PATH', Path(self.temp.name) / 'owner-rollback.db'):
            db = UserDB()
            try:
                self.console.state.update({'get_user_db': lambda: db,
                                           '_is_admin': lambda account: db.is_administrator(account['id'])})
                db._conn().executescript("""
                    CREATE TRIGGER test_refuse_admin BEFORE INSERT ON server_administrators
                    BEGIN SELECT RAISE(ABORT, 'test rollback'); END;
                """)
                payload = {'username': 'owner-test', 'display_name': 'Owner Test', 'password': 'test-password'}
                with self.assertRaises(HTTPError) as error:
                    self.request('/accounts/owner', data=payload)
                self.assertEqual(error.exception.code, 503)
                self.assertEqual(db.list_users(), [])
                self.assertTrue(db.owner_setup_required())
                db._conn().execute('DROP TRIGGER test_refuse_admin')
                self.assertEqual(self.request('/accounts/owner', data=payload)['account']['role'], 'admin')
            finally:
                db.close_thread_connection()

    def test_legacy_accounts_import_only_existing_admins_and_disable_bootstrap(self):
        for username, is_admin in [('LEGACY-ADMIN-TEST', True), ('existing-member', False)]:
            with self.subTest(username=username), patch(
                'app.core.userdb._DB_PATH', Path(self.temp.name) / f'{username}.db'
            ) as path:
                legacy = sqlite3.connect(path)
                try:
                    legacy.execute("""CREATE TABLE users (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        username TEXT UNIQUE NOT NULL COLLATE NOCASE,
                        display_name TEXT NOT NULL,
                        password_hash TEXT NOT NULL,
                        avatar_color TEXT DEFAULT '#64c8ff',
                        created_at INTEGER DEFAULT (strftime('%s','now'))
                    )""")
                    with legacy:
                        legacy.execute('INSERT INTO users(username,display_name,password_hash) VALUES(?,?,?)',
                                       (username, username, UserDB._hash_pw('legacy-test-password')))
                finally:
                    legacy.close()
                db = UserDB(legacy_admin_usernames={'legacy-admin-test'})
                try:
                    self.assertFalse(db.owner_setup_required())
                    self.assertEqual(db.is_administrator(1), is_admin)
                    self.assertEqual(db.validate_token(db.login(username, 'legacy-test-password'))['id'], 1)
                    with self.assertRaises(OwnerSetupUnavailable):
                        db.create_first_owner('new-owner', 'New Owner', 'test-password')
                    with db._conn() as conn:
                        conn.execute('DELETE FROM users')
                    self.assertFalse(db.owner_setup_required())
                finally:
                    db.close_thread_connection()

    def test_redaction(self):
        self.assertNotIn('sensitive',redact('https://host/api?tk=sensitive&x=1'))

    def test_prepare_stop_closes_listener_only_for_authenticated_matching_pid(self):
        import os
        import socket
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0)); listener.listen()
        port = listener.getsockname()[1]
        self.addCleanup(listener.close)
        self.console.state['_prepare_server_stop'] = listener.close
        for auth, origin, pid in [(False, None, os.getpid()),
                                  (True, 'https://example.com', os.getpid()),
                                  (True, None, os.getpid()+1)]:
            with self.assertRaises(HTTPError):
                self.request('/prepare-stop', auth=auth, origin=origin, data={'pid': pid})
            self.assertGreaterEqual(listener.fileno(), 0)
        self.assertTrue(self.request('/prepare-stop', data={'pid': os.getpid()})['ok'])
        self.assertEqual(listener.fileno(), -1)
        with socket.socket() as probe:
            probe.settimeout(.2)
            self.assertNotEqual(probe.connect_ex(('127.0.0.1', port)), 0)

    def test_prepare_stop_releases_real_waitress_listener_while_request_is_blocked(self):
        # Même situation qu'un disque qui ne rend pas la main, sans toucher aux disques.
        import ast
        import copy
        import os
        import socket
        from waitress import create_server
        entered, release = threading.Event(), threading.Event()
        def application(environ, start_response):
            entered.set(); release.wait(3)
            start_response('200 OK', [('Content-Type', 'text/plain')]); return [b'fixture']
        server = create_server(application, host='127.0.0.1', port=0, threads=1)
        thread = threading.Thread(target=server.run, daemon=True); thread.start()
        client = socket.create_connection(('127.0.0.1', int(server.effective_port)), timeout=1)
        try:
            client.sendall(b'GET / HTTP/1.1\r\nHost: fixture\r\n\r\n')
            self.assertTrue(entered.wait(1))
            # Exécuter uniquement cette fonction, sans importer le serveur de production.
            tree = ast.parse((Path(__file__).resolve().parents[1]/'server.py').read_text(encoding='utf-8'))
            function = copy.deepcopy(next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == '_prepare_server_stop'))
            scope = {'_http': server}
            exec(compile(ast.Module(body=[function], type_ignores=[]), 'prepare-stop-fixture', 'exec'), scope)
            self.console.state['_prepare_server_stop'] = scope['_prepare_server_stop']
            self.assertTrue(self.request('/prepare-stop', data={'pid': os.getpid()})['ok'])
            self.assertFalse(release.is_set(), 'La requête est toujours occupée')
            with socket.socket() as probe:
                probe.settimeout(.2)
                self.assertNotEqual(probe.connect_ex(('127.0.0.1', int(server.effective_port))), 0)
        finally:
            release.set(); client.close(); server.close()
            server.task_dispatcher.shutdown(timeout=1); thread.join(2)

    def test_presence_uses_authenticated_identity_and_sanitizes_numbers(self):
        console_activity.record({'id': 987654, 'username': 'Compte authentifié'},
                                {'client': 'test', 'username': 'Faux nom', 'active': True,
                                 'now': {'title': 'Titre', 'duration': float('inf'), 'position': -3}})
        row=next(r for r in console_activity.snapshot() if r['device']=='987654:test')
        self.assertEqual(row['username'],'Compte authentifié')
        self.assertEqual(row['now']['duration'],0)
        self.assertEqual(row['now']['position'],0)

    def test_console_playback_projects_only_local_artwork_and_identity(self):
        seen = time.time()
        console = Console({'BASE': Path(self.temp.name), '_devices': {},
                           '_devices_lock': threading.Lock()}, 5174, None)
        local_cover = 'a0b1c2d3e4f56789'
        member = {'id': 987655, 'username': 'fixture-user', 'display_name': 'Nom du compte',
                  'avatar_url': '/static/uploads/avatars/avatar_41_1234.jpg'}
        console.state['_devices'].update({
            'web-fixture': {'device': 'web-fixture', 'user_id': member['id'], 'kind': 'pc',
                            'state': 'idle', 'last_seen': seen},
            'tv-fixture': {'device': 'tv-fixture', 'user_id': 50, 'kind': 'tv', 'username': 'Écoute TV',
                           'state': 'playing', 'last_seen': seen,
                           'now': {'kind': 'music', 'title': 'Titre TV', 'artist': 'Artiste',
                                   'poster': f'https://music.example/api/music/cover/{local_cover}?tk=private-fixture',
                                   'path': 'D:/fichier-prive.m4a', 'token': 'private-fixture'}},
            'phone-fixture': {'device': 'phone-fixture', 'user_id': 51, 'kind': 'phone',
                              'state': 'playing', 'last_seen': seen,
                              'now': {'kind': 'private', 'title': 'Vidéo privée',
                                      'poster': '/dont-reveal.jpg', 'path': 'D:/private.mp4'}},
        })
        console.state['_now_watching'] = {
            50: {'username': 'Écoute TV', 'label': 'Autre titre', 'ts': seen,
                 'poster': 'https://127.0.0.1/api/secrets?token=private-fixture'},
        }
        console_activity.record(member, {
            'client': 'art-fixture', 'desktop': True, 'device': 'web-fixture', 'username': 'Faux compte',
            'active': True, 'now': {'kind': 'movie', 'title': 'Film exemple',
                                    'poster': 'https://image.tmdb.org/t/p/w500/poster.jpg?key=secret'},
        })
        self.addCleanup(console_activity._items.pop, '987655:art-fixture', None)
        console.collect()
        payload = json.loads(json.dumps(console.data))
        devices = {row['device']: row for row in payload['devices']}
        self.assertNotIn('web-fixture', devices)
        web = devices['987655:art-fixture']
        self.assertEqual(web['display_name'], 'Nom du compte')
        self.assertEqual(web['avatar_url'], member['avatar_url'])
        self.assertEqual(web['now']['artwork_url'], '/api/image?path=%2Fposter.jpg&size=w185')
        self.assertEqual(devices['tv-fixture']['now']['artwork_url'], f'/api/music/cover/{local_cover}')
        self.assertEqual(devices['phone-fixture']['now'], {'kind': 'private'})
        self.assertEqual(payload['watching'][0]['poster'], '')
        snapshot_json = json.dumps(payload)
        for secret in ('private-fixture', 'Faux compte', 'fichier-prive', 'dont-reveal', 'heartbeat_device'):
            self.assertNotIn(secret, snapshot_json)

    def test_playback_covers_from_exact_local_index_and_same_account(self):
        root = Path(self.temp.name)
        cache_dir = root / 'cache'
        cache_dir.mkdir(exist_ok=True)
        with closing(sqlite3.connect(cache_dir / 'music.db')) as index, index:
            index.execute('CREATE TABLE tracks(id, title, artist, album_key, has_cover)')
            index.executemany('INSERT INTO tracks VALUES (?, ?, ?, ?, ?)', [
                ('1111111111111111', 'Titre', 'Artiste', 'album', 0),
                ('7777777777777777', 'Autre piste', 'Artiste', 'album', 1),
                ('2222222222222222', 'Titre ambigu', 'Artiste', 'compilation', 1),
                ('3333333333333333', 'Titre ambigu', 'Artiste', 'album', 1),
            ])
        seen = time.time()
        live = [
            {'device': str(uid), 'user_id': uid, 'state': 'playing', 'last_seen': seen, 'now': now}
            for uid, now in [
                (1, {'kind': 'music', 'title': 'Titre', 'artist': 'Artiste'}),
                (2, {'kind': 'music', 'title': 'Titre ambigu', 'artist': 'Artiste'}),
                (3, {'kind': 'movie', 'title': 'Le Film'}),
                (4, {'kind': 'movie', 'title': 'Le Film'}),
            ]
        ]
        recent = {3: {'label': 'Le Film', 'poster': '/lf.jpg'}}
        music, ambiguous, film, unrelated = console_activity.project_devices(live, [], recent, root, seen)
        self.assertEqual(music['now']['artwork_url'], '/api/music/cover/7777777777777777')
        self.assertNotIn('artwork_url', ambiguous['now'])
        self.assertEqual(film['now']['artwork_url'], '/api/image?path=%2Flf.jpg&size=w185')
        self.assertNotIn('artwork_url', unrelated['now'])

    def test_logs_are_incremental(self):
        self.console.logs=[{'seq':1,'msg':'premier'},{'seq':2,'msg':'second'}]
        data=self.request('/logs?since=1')
        self.assertEqual([r['seq'] for r in data['items']],[2])
        self.assertEqual(data['last_seq'],2)

    def test_journal_is_private_incremental_and_separate_from_raw_logs(self):
        self.console.collect()
        self.assertTrue(self.request('/snapshot')['journal_supported'])
        self.console.logs = [{'seq': 20, 'msg': 'entrée brute'}]
        baseline = self.console.journal.since(0)['last_seq']
        self.console.journal.record('accounts', 'Accès d’un membre modifiés')
        for params in ({'auth': False}, {'origin': 'https://example.com'}):
            with self.assertRaises(HTTPError) as error:
                self.request('/journal?since=1', **params)
            self.assertEqual(error.exception.code, 403)
        data = self.request(f'/journal?since={baseline}')
        self.assertEqual(data['last_seq'], baseline + 1)
        self.assertEqual([row['msg'] for row in data['items']], ['Accès d’un membre modifiés'])
        self.assertEqual(data['items'][0]['origin'], 'activity')
        self.assertEqual(self.request('/logs?since=1')['last_seq'], 20)
        with self.console.state['_devices_lock']:
            self.console.state['_devices']['player-fixture'] = {
                'device': 'player-fixture', 'state': 'playing',
                'last_seen': time.time(), 'name': 'Télévision exemple',
                'now': {'title': 'Film exemple', 'kind': 'movie'},
            }
        self.console.collect()
        playback = self.request(f"/journal?since={data['last_seq']}")['items']
        self.assertEqual([(row['tag'], row['msg']) for row in playback],
                         [('playback', 'Lecture détectée · Film exemple')])

    def test_replaced_device_subscription_closes_without_waiting(self):
        import ast
        import copy
        import queue
        import re
        import time
        from flask import Flask, Response, request, stream_with_context
        tree=ast.parse((Path(__file__).resolve().parents[1]/'server.py').read_text(encoding='utf-8'))
        function=copy.deepcopy(next(n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=='api_devices_listen'))
        function.decorator_list=[]
        d={}
        scope={'_get_user':lambda:{'id':1},'request':request,'_device_touch':lambda *a,**k:d,
               '_devices_lock':threading.Lock(),'queue':queue,'time':time,'json':json,'re':re,
               'Response':Response,'stream_with_context':stream_with_context}
        exec(compile(ast.Module(body=[function],type_ignores=[]),'subscription','exec'),scope)
        app=Flask('fixture-presence')
        with app.test_request_context('/?device=test'):
            response=scope['api_devices_listen']()
            iterator=iter(response.response)
            self.assertIn('event: hello',next(iterator))
            d['q']=queue.Queue()
            started=time.monotonic()
            with self.assertRaises(StopIteration): next(iterator)
            self.assertLess(time.monotonic()-started,.1)
            response.close()


if __name__=='__main__': unittest.main()
