"""Synthetic checks. No production server, accounts, providers, or media."""

from contextlib import closing
from datetime import date
from importlib.util import find_spec
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch

from flask import Flask

from app.core import tv_pairing, userdb
from app.core.live_window import LiveWindow
from app.core.playback_reports import Reports
from app.core.remote_notices import RemoteNotices, _subscription
from app.core.restart_gate import RestartGate
from app.core.viewing_calendar import ViewingCalendar
import livetv
from notifications import NotificationStore


class PairingTests(unittest.TestCase):
    def test_only_account_can_approve_and_tv_can_redeem_once(self):
        app = Flask(__name__)
        account = None
        tv_pairing.register(app, lambda: account, lambda user: {'token': f'tv-{user["id"]}'},
                            lambda: 'test-ip', lambda: 'https://example.invalid')
        client = app.test_client()
        start = client.post('/api/auth/tv-pair/start', json={'device_name': 'Salon'}).json
        approve = '/api/auth/tv-pair/approve'
        poll = '/api/auth/tv-pair/poll'
        self.assertTrue(start['verify_url'].endswith(start['code']))
        self.assertEqual(client.post(approve, json={'code': start['code']}).status_code, 401)
        self.assertEqual(client.post(poll, json={'poll_token': start['code']}).status_code, 410)
        self.assertEqual(client.post(poll, json={'poll_token': start['poll_token']}).json['status'], 'pending')
        account = {'id': 4}
        self.assertEqual(client.post(approve, json={'code': start['code']}).json['device_name'], 'Salon')
        self.assertEqual(client.post(approve, json={'code': start['code']}).status_code, 410)
        self.assertEqual(client.post(poll, json={'poll_token': start['poll_token']}).json['token'], 'tv-4')
        self.assertEqual(client.post(poll, json={'poll_token': start['poll_token']}).status_code, 410)

    def test_expiry_also_disables_an_approved_code(self):
        app = Flask(__name__)
        tv_pairing.register(app, lambda: {'id': 2}, lambda user: {'token': 'test'}, lambda: 'ip', lambda: 'https://example.invalid')
        client = app.test_client()
        with patch.object(tv_pairing, 'monotonic', return_value=10):
            data = client.post('/api/auth/tv-pair/start', json={}).json
            self.assertTrue(client.post('/api/auth/tv-pair/approve', json={'code': data['code']}).json['ok'])
        with patch.object(tv_pairing, 'monotonic', return_value=311):
            self.assertEqual(client.post('/api/auth/tv-pair/poll', json={'poll_token': data['poll_token']}).status_code, 410)

    def test_a_deleted_member_cannot_redeem_an_approved_code(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(userdb, '_DB_PATH', Path(folder) / 'accounts.db'):
            db = userdb.UserDB()
            try:
                member = db.create_user('member-pair-test', 'Member Test', 'pair-test-password')
                app = Flask(__name__)

                def sign_in(user):
                    token = db._create_token(user['id'])
                    return {'token': token} if token else None

                tv_pairing.register(app, lambda: member, sign_in,
                                    lambda: 'test-ip', lambda: 'https://example.invalid')
                client = app.test_client()
                data = client.post('/api/auth/tv-pair/start', json={}).json
                self.assertTrue(client.post('/api/auth/tv-pair/approve', json={'code': data['code']}).json['ok'])
                self.assertTrue(db.delete_member(member['id'], member['username']))
                reply = client.post('/api/auth/tv-pair/poll', json={'poll_token': data['poll_token']})
                self.assertEqual(reply.status_code, 410)
                self.assertNotIn('token', reply.json)
            finally:
                db.close_thread_connection()


class PlaybackTests(unittest.TestCase):
    def test_trace_matches_only_the_same_account_and_redacts_keys(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Flask(__name__)
            reports = Reports(Path(folder) / 'reports.sqlite')
            reports.record(8, 'session_key', route='/api/stream', http=503)
            reports.record(7, 'session_key', route='/api/hls', http=200)
            reports.register(app, lambda: {'id': 8, 'username': 'member'})
            body = {'title': 'Test', 'session_id': 'session_key', 'note': 'tk=sampleSecret', 'position': 91}
            client = app.test_client()
            for _ in range(5):
                self.assertEqual(client.post('/api/media/report', json=body).status_code, 201)
            self.assertEqual(client.post('/api/media/report', json=body).status_code, 429)
            rows = Reports(reports.path).recent()
            self.assertEqual(len(rows), 5)
            self.assertEqual(rows[0]['trace'][0]['route'], '/api/stream')
            self.assertEqual(len(rows[0]['trace']), 1)
            self.assertNotIn('sampleSecret', rows[0]['note'])

    def test_restart_waits_and_temporarily_blocks_new_reads(self):
        gate = RestartGate()
        with patch('media_work.playback_active', return_value=True):
            self.assertFalse(gate.reserve(lambda: False))
        with patch('media_work.playback_active', return_value=False), patch('media_work.touch_playback') as touch:
            self.assertFalse(gate.reserve(lambda: True))
            self.assertTrue(gate.reserve(lambda: False))
            self.assertFalse(gate.reserve(lambda: False))
            self.assertFalse(gate.playback())
            touch.assert_not_called()


class LiveWindowTests(unittest.TestCase):
    def test_cached_clear_segments_can_be_replayed(self):
        window = LiveWindow()
        base = 'https://example.invalid/live/index.m3u8'
        def manifest(start, tag=''):
            return f'#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:{start}\n{tag}\n#EXTINF:6,\n{start}.ts\n#EXTINF:6,\n{start+1}.ts'
        url = 'https://example.invalid/live/3.ts'
        self.assertEqual(window.extend('a', base, manifest(3)), manifest(3))
        window.put('a', url, 'video/mp2t', b'test')
        extended = window.extend('a', base, manifest(4))
        self.assertIn('#EXT-X-MEDIA-SEQUENCE:3', extended)
        self.assertIn(url, extended)
        self.assertEqual(window.get('a', url), ('video/mp2t', b'test'))
        self.assertIsNone(window.get('b', url))
        encrypted = manifest(5, '#EXT-X-KEY:METHOD=AES-128,URI="key"')
        self.assertEqual(window.extend('a', base, encrypted), encrypted)

    def test_relay_serves_a_segment_after_the_upstream_window_moves(self):
        app = Flask(__name__)
        livetv.register_livetv_routes(app)
        client = app.test_client()
        sequence = 1
        def manifest(_cid):
            return (f'#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:{sequence}\n'
                    f'#EXTINF:6,\n{sequence}.ts\n#EXTINF:6,\n{sequence+1}.ts',
                    'https://example.invalid/live/index.m3u8', {})
        catalog = SimpleNamespace(lookup=lambda _: True, playback_manifest=manifest)
        upstream = SimpleNamespace(status_code=200, is_redirect=False, headers={'Content-Type': 'video/mp2t'},
                                   iter_content=lambda _: iter([b'cached live segment']), close=lambda: None)
        with patch.object(livetv, '_catalog', return_value=catalog), patch.object(livetv, '_refresh'), \
             patch.object(livetv, '_allowed_hosts', {}), patch.object(livetv, '_host_is_public', return_value=True), \
             patch.object(livetv, '_live_window', LiveWindow()), patch.object(livetv.requests, 'get', return_value=upstream) as fetch:
            first = client.get('/api/livetv/stream/test?dvr=1').get_data(as_text=True)
            previous = next(line for line in first.splitlines() if line.startswith('/api/livetv/p/'))
            self.assertEqual(client.get(previous).data, b'cached live segment')
            sequence += 1
            extended = client.get('/api/livetv/stream/test?dvr=1').get_data(as_text=True)
            self.assertIn(previous, extended)
            self.assertEqual(client.get(previous).data, b'cached live segment')
            fetch.assert_called_once()


class NotificationTests(unittest.TestCase):
    def test_follow_calendar_and_mobile_notification_cursor(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'users.db'
            with patch.object(userdb, '_DB_PATH', path):
                db = userdb.UserDB()
                account = db.create_user('member', 'Membre', 'test-pass')
                with closing(db._conn()):
                    self.assertEqual(db.offline_server_id(), db.get_meta('offline_server_id'))
                    store = NotificationStore(path)
                    app = Flask(__name__)
                    calendar = ViewingCalendar(path, lambda key: 42 if key == 'series' else 0, lambda tid: {}, store,
                                               lambda library, user: True)
                    calendar.register(app, lambda: account)
                    RemoteNotices(store).register(app, lambda: account)
                    client = app.test_client()
                    self.assertTrue(client.post('/api/me/calendar', json={'show_key': 'series', 'follow': True}).json['following'])
                    today = date.today().isoformat()
                    calendar.cached[42] = (float('inf'), {'name': 'Série test', 'next_episode_to_air': {
                        'name': 'Pilote', 'air_date': today, 'season_number': 1, 'episode_number': 1}})
                    event = client.get('/api/me/calendar').json['items'][0]
                    self.assertEqual((event['tmdb_id'], event['date']), (42, today))
                    cursor = client.get('/api/notifications/mobile?after=-1').json['cursor']
                    store.calendar_episode(account['id'], event)
                    store.calendar_episode(account['id'], event)
                    fetched = client.get(f'/api/notifications/mobile?after={cursor}').json
                    self.assertEqual(fetched['count'], 1)
                    self.assertEqual(client.get(f'/api/notifications/mobile?after={fetched["cursor"]}').json['count'], 0)
                    calendar.pool.shutdown()

    def test_browser_endpoints_are_limited_to_push_providers(self):
        keys = {'p256dh': 'a' * 87, 'auth': 'b' * 22}
        self.assertTrue(_subscription({'endpoint': 'https://fcm.googleapis.com/push/test', 'keys': keys}))
        self.assertIsNone(_subscription({'endpoint': 'https://fcm.googleapis.com@localhost/push/test', 'keys': keys}))
        self.assertIsNone(_subscription({'endpoint': 'https://example.invalid/push/test', 'keys': keys}))

    @unittest.skipUnless(find_spec('pywebpush'), 'pywebpush absent du Python de test')
    def test_push_payload_is_encrypted_before_transport(self):
        import base64
        import secrets
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric import ec
        from pywebpush import webpush
        from requests import Response, Session

        def encode(raw):
            return base64.urlsafe_b64encode(raw).decode().rstrip('=')

        class Transport(Session):
            def post(self, endpoint, **kwargs):
                assert endpoint == 'https://fcm.googleapis.com/send/test'
                headers = {key.lower(): value for key, value in kwargs['headers'].items()}
                assert headers['content-encoding'] == 'aes128gcm'
                assert headers['authorization'].lower().startswith('vapid')
                assert b'synthetic-notification' not in kwargs['data']
                response = Response()
                response.status_code = 201
                return response

        private = ec.generate_private_key(ec.SECP256R1()).private_bytes(
            serialization.Encoding.DER, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())
        browser = ec.generate_private_key(ec.SECP256R1()).public_key().public_bytes(
            serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        subscription = {'endpoint': 'https://fcm.googleapis.com/send/test',
                        'keys': {'p256dh': encode(browser), 'auth': encode(secrets.token_bytes(16))}}
        with Transport() as transport:
            response = webpush(subscription, data='synthetic-notification', vapid_private_key=encode(private),
                               vapid_claims={'sub': 'mailto:tester@example.com'}, requests_session=transport,
                               timeout=6, ttl=60)
        self.assertEqual(response.status_code, 201)
