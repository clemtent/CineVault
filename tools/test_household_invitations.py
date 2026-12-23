import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
import json
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

from flask import Flask
from PIL import Image, PngImagePlugin

from app.core.account_image import AvatarError
from app.core.console_management import AccountError, Management
from app.core.household_invitations import (
    AcceptanceRate, InvitationError, accept_invitation, canonical_origin, create_invitation,
    list_invitations, revoke_invitation,
)
from app.core.household_join import register_join_routes
from app.core.library_access import IDS
from app.core.userdb import UserDB


class HouseholdInvitationsTest(unittest.TestCase):
    def setUp(self):
        self.folders = tempfile.TemporaryDirectory()
        self.addCleanup(self.folders.cleanup)
        self.root = Path(self.folders.name)
        patcher = patch('app.core.userdb._DB_PATH', self.root / 'test_users.db')
        patcher.start()
        self.addCleanup(patcher.stop)
        self.db = UserDB()
        self.addCleanup(self.db.close_thread_connection)
        self.db.create_first_owner('proprietaire', 'Propriétaire', 'mot-de-passe-admin')
        self.now = 1_800_000_000

    def create(self, **changes):
        return create_invitation(self.db, {
            'email': 'ami@example.com', 'origin': 'https://cinevault.example.com/',
            'expires_days': 1, 'library_access': {'movies': True, 'other': True}, **changes,
        }, clock=lambda: self.now)

    @staticmethod
    def form(link, **changes):
        return {'token': link.split('#', 1)[1], 'mode': 'create', 'username': 'membre',
                'password': 'mot-de-passe-foyer', 'display_name': 'Membre de test', **changes}

    def test_link_and_local_listing_never_persist_plaintext_token(self):
        created = self.create()
        link = created['link']
        self.assertTrue(link.startswith('https://cinevault.example.com/rejoindre#'))
        token = link.split('#')[1]
        stored = self.db._conn().execute('SELECT * FROM household_invitations').fetchone()
        self.assertEqual(stored['token_hash'], hashlib.sha256(token.encode()).hexdigest())
        self.assertNotIn(token, json.dumps(dict(stored)))
        with patch('app.core.household_invitations.public_origin', return_value=None):
            history = list_invitations(self.db, clock=lambda: self.now)
        self.assertNotIn(token, json.dumps(history))
        self.assertEqual(history['items'][0]['status'], 'pending')
        self.assertIsNone(history['public_origin'])

    def test_new_invited_member_only_has_selected_libraries(self):
        invitation = self.create()
        user_id = accept_invitation(self.db, self.form(invitation['link']), clock=lambda: self.now)
        self.assertFalse(self.db.is_administrator(user_id))
        self.assertEqual(self.db.library_overrides(user_id), {key: int(key in ('movies', 'other')) for key in IDS})
        with self.assertRaises(InvitationError) as duplicate:
            accept_invitation(self.db, self.form(invitation['link'], username='second'), clock=lambda: self.now)
        self.assertEqual(duplicate.exception.status, 410)
        self.assertIsNone(self.db.get_user_by_username('second'))

    def test_existing_user_grants_are_only_added_after_password_verification(self):
        member = self.db.create_user('existant', 'Existant', 'mot-de-passe-existant',
                                     library_access={'music': True, 'movies': False})
        invitation = self.create(library_access={'movies': True, 'music': False})
        form = self.form(invitation['link'], mode='existing', username='existant', password='invalide')
        with self.assertRaises(InvitationError) as unauthorized:
            accept_invitation(self.db, form, clock=lambda: self.now)
        self.assertEqual(unauthorized.exception.status, 401)
        form['password'] = 'mot-de-passe-existant'
        self.assertEqual(accept_invitation(self.db, form, clock=lambda: self.now), member['id'])
        self.assertEqual(self.db.library_overrides(member['id']), {'movies': 1, 'music': 1})
        self.assertEqual(self.db._conn().execute('SELECT COUNT(*) FROM sessions').fetchone()[0], 0)

    def test_expiry_revocation_and_concurrent_redeem(self):
        expired = self.create()
        with self.assertRaises(InvitationError) as unavailable:
            accept_invitation(self.db, self.form(expired['link']), clock=lambda: self.now + 86400)
        self.assertEqual(unavailable.exception.status, 410)
        revoked = self.create()
        revoked_row = revoke_invitation(self.db, {'id': revoked['invitation']['id']}, clock=lambda: self.now)
        self.assertEqual(revoked_row['invitation']['status'], 'revoked')
        with self.assertRaises(InvitationError):
            accept_invitation(self.db, self.form(revoked['link']), clock=lambda: self.now)
        shared = self.create()['link']
        gate = threading.Barrier(2)

        def attempt(index):
            gate.wait(timeout=2)
            try:
                accept_invitation(self.db, self.form(shared, username=f'membre{index}'), clock=lambda: self.now)
            except InvitationError as exc:
                return exc.status
            finally:
                self.db.close_thread_connection()
            return 200

        with ThreadPoolExecutor(max_workers=2) as executor:
            self.assertEqual(sorted(executor.map(attempt, range(2))), [200, 410])

    def test_origin_validation_and_request_throttle(self):
        self.assertEqual(canonical_origin('http://192.168.1.20:5174/'), 'http://192.168.1.20:5174')
        self.assertEqual(canonical_origin('http://[fd00::20]:5174'), 'http://[fd00::20]:5174')
        self.assertEqual(canonical_origin('https://Serveur.local:443'), 'https://serveur.local')
        for origin in ('javascript:alert(1)', 'https://example.com/path', 'https://user@host.test',
                       'https://host.test?#', 'https://bad_host.test/', 'http://0.0.0.0:5174'):
            self.assertEqual(canonical_origin(origin), '', origin)
        rate = AcceptanceRate(clock=lambda: self.now)
        for _ in range(15):
            self.assertTrue(rate.allow('127.0.0.1', 'x' * 43))
        self.assertFalse(rate.allow('127.0.0.2', 'x' * 43))
        self.now += 601
        self.assertTrue(rate.allow('127.0.0.2', 'x' * 43))

    def test_public_form_consumes_token_without_cookie_or_session(self):
        app = Flask(__name__)
        register_join_routes(app, lambda: self.db, lambda: '127.0.0.1', lambda: None)
        created = create_invitation(self.db, {'origin': 'https://cinevault.example.com',
                                             'expires_days': 1, 'library_access': {'series': True}})
        client = app.test_client()
        landing = client.get('/rejoindre')
        self.assertEqual(landing.status_code, 200)
        self.assertIn(b'/static/cinevault-mark.png', landing.data)
        self.assertEqual(landing.headers['Cache-Control'], 'no-store')
        self.assertIn('frame-ancestors', landing.headers['Content-Security-Policy'])
        response = client.post('/api/household/invitations/accept', json=self.form(created['link']))
        self.assertEqual(response.status_code, 200)
        self.assertIsNone(response.headers.get('Set-Cookie'))
        self.assertEqual(response.json, {'ok': True})
        duplicate = client.post('/api/household/invitations/accept', json=self.form(created['link']))
        self.assertEqual(duplicate.status_code, 410)

    def test_avatar_is_reencoded_and_failed_creation_removes_file(self):
        service = Management({'BASE': self.root, 'get_user_db': lambda: self.db,
                              '_is_admin': lambda user: self.db.is_administrator(user['id'])})
        picture = io.BytesIO()
        info = PngImagePlugin.PngInfo()
        info.add_text('Description', 'private original')
        Image.new('RGB', (650, 400), (45, 61, 155)).save(picture, format='PNG', pnginfo=info)
        form = {'username': 'photo', 'display_name': 'Avec photo', 'password': 'mot-de-passe-photo',
                'library_access': {'movies': True}, 'avatar_color': '#ABCDEF',
                'avatar_base64': base64.b64encode(picture.getvalue()).decode('ascii')}
        account = service.create_account(form)['account']
        self.assertEqual(account['avatar_color'], '#abcdef')
        path = self.root / account['avatar_url'].lstrip('/')
        with Image.open(path) as avatar:
            self.assertEqual(avatar.format, 'PNG')
            self.assertEqual(avatar.width, 384)
            self.assertNotIn('Description', avatar.info)
        with self.assertRaises(AccountError):
            service.create_account(form)
        self.assertEqual(list(path.parent.glob('*.png')), [path])
        with self.assertRaises(AvatarError):
            service.create_account({**form, 'username': 'invalide',
                                    'avatar_base64': base64.b64encode(b'<svg/>').decode('ascii')})
        self.assertIsNone(self.db.get_user_by_username('invalide'))


if __name__ == '__main__':
    unittest.main()
