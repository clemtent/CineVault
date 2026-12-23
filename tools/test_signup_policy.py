"""« Qui peut créer un compte » : maison, invitation, ouvert. Base temporaire, sans serveur réel."""
import ast
from contextlib import ExitStack
import ipaddress
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from flask import Flask, jsonify, request

import server_i18n
from app.core import signup_policy, userdb
from app.core.household_invitations import create_invitation
from app.core.household_join import register_join_routes
from app.core.server_console import Console


LAN = ('127.0.0.1', '::1', '192.168.1.40', '10.0.0.7', '172.20.1.9', '::ffff:192.168.1.28', 'fd12::8')
# Internet, CGNAT (Tailscale compris) et la première adresse hors des plages privées.
AWAY = ('203.0.113.7', '100.101.102.103', '203.0.113.1', '2001:db8::5', '::ffff:198.51.100.4')


def _server_app(db):
    """Les vraies routes et la vraie détection « à distance » de server.py, sans l'importer."""
    tree = ast.parse((ROOT / 'server.py').read_text(encoding='utf-8'))
    functions = {'_ip_obj', '_ip_is_local', '_behind_tunnel', '_behind_proxy', '_is_remote_request',
                 '_signup_refusal', 'api_auth_signup', 'api_auth_register'}
    nodes = [node for node in tree.body
             if isinstance(node, ast.FunctionDef) and node.name in functions
             or isinstance(node, ast.Assign)
             and getattr(node.targets[0], 'id', '') in ('_LAN_NETS', '_PROXY_HEADERS')]
    app = Flask(__name__)
    scope = {'app': app, 'request': request, 'jsonify': jsonify, '_ipaddress': ipaddress,
             'get_user_db': lambda: db, '_set_token_cookie': lambda response, token: response,
             '_record_auth_connection': lambda *args, **kwargs: None}
    exec(compile(ast.Module(body=nodes, type_ignores=[]), 'signup-fixture', 'exec'), scope)
    register_join_routes(app, lambda: db, lambda: request.remote_addr, lambda: None)
    server_i18n.install(app)
    return app


class SignupPolicyTest(unittest.TestCase):
    def setUp(self):
        resources = ExitStack()
        self.addCleanup(resources.close)
        self.folder = Path(resources.enter_context(tempfile.TemporaryDirectory()))
        resources.enter_context(patch.object(userdb, '_DB_PATH', self.folder / 'users.db'))
        self.db = userdb.UserDB()
        resources.callback(self.db.close_thread_connection)
        self.db.create_first_owner('proprio', 'Propriétaire', 'mot-de-passe-local')
        self.client = _server_app(self.db).test_client()
        self.count = 0

    def register(self, peer, headers=None, name=None):
        self.count += 1
        name = name or f'membre{self.count}'
        response = self.client.post('/api/auth/register', headers=headers or {},
                                    environ_overrides={'REMOTE_ADDR': peer},
                                    json={'username': name, 'display_name': 'Membre',
                                          'password': 'mot-de-passe-membre'})
        return response, self.db.get_user_by_username(name)

    def assertCreated(self, peer, headers=None):
        response, user = self.register(peer, headers)
        self.assertEqual(response.status_code, 200, (peer, response.json))
        self.assertTrue(response.json['token'])
        self.assertIsNotNone(user)

    def assertRefused(self, code, peer, headers=None):
        response, user = self.register(peer, headers)
        self.assertEqual((response.status_code, response.json['code']), (403, code), (peer, response.json))
        self.assertIs(response.json['ok'], False)
        self.assertNotIn('token', response.json)
        self.assertIsNone(user, f'compte créé malgré le refus ({peer})')

    def status(self, peer, headers=None):
        return self.client.get('/api/auth/signup', headers=headers or {},
                               environ_overrides={'REMOTE_ADDR': peer}).json

    def test_by_default_only_the_home_network_may_register(self):
        self.assertEqual(signup_policy.get_policy(self.db), 'home')
        for peer in LAN:
            self.assertCreated(peer)
            self.assertEqual(self.status(peer), {'ok': True, 'allowed': True})
        for peer in AWAY:
            self.assertRefused('signup_home_only', peer)
            self.assertEqual(self.status(peer)['code'], 'signup_home_only')
        # Par le tunnel Cloudflare, le pair est la boucle locale : les en-têtes font foi.
        for tunnel in ({'CF-Connecting-IP': '203.0.113.9'}, {'Cf-Ray': '8a1b2c3d4e5f-YUL'}):
            self.assertRefused('signup_home_only', '127.0.0.1', tunnel)
        # Un inconnu ne se fait pas passer pour la maison avec des en-têtes forgés.
        self.assertRefused('signup_home_only', '203.0.113.7',
                           {'X-Forwarded-For': '192.168.1.10', 'X-Real-IP': '127.0.0.1'})
        # Un relais installé à la maison (Caddy, Nginx…) se connecte d'une adresse locale.
        for peer in ('127.0.0.1', '192.168.1.40'):
            self.assertRefused('signup_home_only', peer, {'X-Forwarded-For': '203.0.113.7'})

    def test_another_website_cannot_register_through_a_home_browser(self):
        host = 'localhost'
        self.assertCreated('192.168.1.40', {'Origin': f'http://{host}'})
        for origin in ('https://site-inconnu.example', 'null', f'http://{host}:8080'):
            self.assertRefused('signup_foreign_origin', '192.168.1.40', {'Origin': origin})

    def test_invitation_only_closes_the_form_even_at_home(self):
        signup_policy.set_policy(self.db, 'invite')
        for peer in ('127.0.0.1', '192.168.1.40', '203.0.113.7'):
            self.assertRefused('signup_invite_only', peer)
            self.assertIs(self.status(peer)['allowed'], False)
        self.assertRefused('signup_invite_only', '127.0.0.1', {'CF-Connecting-IP': '203.0.113.9'})

    def test_open_lets_anyone_register(self):
        signup_policy.set_policy(self.db, 'open')
        for peer in ('192.168.1.40', '203.0.113.7'):
            self.assertCreated(peer)
            self.assertIs(self.status(peer)['allowed'], True)
        self.assertCreated('127.0.0.1', {'CF-Connecting-IP': '203.0.113.9'})

    def test_invitation_links_work_from_anywhere_whatever_the_setting(self):
        away = (('203.0.113.7', {}), ('127.0.0.1', {'CF-Connecting-IP': '198.51.100.4'}))
        for number, policy in enumerate(signup_policy.POLICIES):
            signup_policy.set_policy(self.db, policy)
            for route, (peer, headers) in enumerate(away):
                created = create_invitation(self.db, {'origin': 'https://cine.example',
                                                      'library_access': {'movies': True}})
                name = f'invite{number}{route}'
                page = self.client.get('/rejoindre', headers=headers,
                                       environ_overrides={'REMOTE_ADDR': peer})
                self.assertEqual(page.status_code, 200)
                accepted = self.client.post(
                    '/api/household/invitations/accept', headers=headers,
                    environ_overrides={'REMOTE_ADDR': peer},
                    json={'token': created['link'].split('#')[1], 'mode': 'create', 'username': name,
                          'display_name': 'Invité', 'password': 'mot-de-passe-invite'})
                self.assertEqual(accepted.status_code, 200, (policy, peer, accepted.json))
                self.assertIsNotNone(self.db.get_user_by_username(name))

    def test_unknown_stored_value_falls_back_to_home_and_setting_persists(self):
        self.db.set_meta('signup_policy', 'n’importe quoi')
        self.assertEqual(signup_policy.get_policy(self.db), 'home')
        self.assertRefused('signup_home_only', '203.0.113.7')
        with self.assertRaises(ValueError):
            signup_policy.set_policy(self.db, 'tous')
        signup_policy.set_policy(self.db, 'invite')
        reopened = userdb.UserDB()
        try:
            self.assertEqual(signup_policy.get_policy(reopened), 'invite')
        finally:
            reopened.close_thread_connection()

    def test_refusal_messages_follow_the_client_language(self):
        english = {'X-CV-Lang': 'en'}
        for policy, peer, french, translated in (
                ('home', '203.0.113.7', 'réseau de la maison', 'home network'),
                ('invite', '192.168.1.40', 'sur invitation', 'invitation only'),
                ('home', '192.168.1.40', 'à partir de la page', "server's own page")):
            signup_policy.set_policy(self.db, policy)
            origin = {'Origin': 'https://site-inconnu.example'} if 'page' in french else {}
            self.assertIn(french, self.register(peer, origin)[0].json['error'])
            self.assertIn(translated, self.register(peer, {**origin, **english})[0].json['error'])
        signup_policy.set_policy(self.db, 'home')
        self.assertIn('home network', self.status('203.0.113.7', english)['reason'])

    def test_console_reads_and_changes_the_setting_through_the_private_channel(self):
        console = Console({'BASE': self.folder, 'get_user_db': lambda: self.db,
                           '_is_admin': lambda user: self.db.is_administrator(user['id']),
                           '_devices': {}, '_devices_lock': threading.Lock()}, 5174, None)
        console._gpu_loop = lambda: None
        console.start(self.folder)
        self.addCleanup(console.stop)

        def call(data=None, auth=True):
            headers = {'Authorization': 'Bearer ' + console.token} if auth else {}
            url = f'http://127.0.0.1:{console.http.server_port}/signup-policy'
            body = json.dumps(data).encode() if data is not None else None
            with urlopen(Request(url, headers=headers, data=body), timeout=2) as response:
                return json.load(response)

        self.assertEqual(call(), {'ok': True, 'policy': 'home'})
        for attempt in (lambda: call(auth=False), lambda: call({'policy': 'open'}, auth=False)):
            with self.assertRaises(HTTPError) as forbidden:
                attempt()
            self.assertEqual(forbidden.exception.code, 403)
        with self.assertRaises(HTTPError) as invalid:
            call({'policy': 'tous'})
        self.assertEqual(invalid.exception.code, 400)
        self.assertEqual(signup_policy.get_policy(self.db), 'home')

        self.assertEqual(call({'policy': 'open'}), {'ok': True, 'policy': 'open'})
        self.assertEqual(call()['policy'], 'open')
        self.assertCreated('203.0.113.7')
        call({'policy': 'invite'})
        self.assertRefused('signup_invite_only', '192.168.1.40')
        console.collect()
        self.assertIs(console.data['signup_policy_supported'], True)


if __name__ == '__main__':
    unittest.main()
