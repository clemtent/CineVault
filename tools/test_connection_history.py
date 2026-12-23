"""Authentifications et journal privé sur bases temporaires, sans serveur réel."""
import ast
from contextlib import ExitStack
import ipaddress
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from flask import Flask, jsonify, request

from app.core import tv_pairing, userdb
from app.core.connection_history import ConnectionHistory, describe_device
from app.core.server_console import Console


class _TestGeo:
    def lookup(self, address):
        ip = ipaddress.ip_address(address) if address else None
        if ip and ip.is_loopback:
            return {'scope': 'local'}
        return {'scope': 'public', 'city': 'Ville fictive', 'country_code': 'CA'}

    def available(self):
        return True

    def close(self):
        pass


def _flask_auth(history, db):
    server_path = Path(__file__).resolve().parents[1] / 'server.py'
    tree = ast.parse(server_path.read_text(encoding='utf-8'))
    names = {'_ip_obj', '_client_ip', '_record_auth_connection', 'api_auth_login', '_signup_refusal',
             'api_auth_register'}
    nodes = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in names]
    app = Flask(__name__)
    ctx = {'app': app, 'request': request, 'jsonify': jsonify,
           'get_user_db': lambda: db, '_set_token_cookie': lambda resp, token: resp,
           '_user_payload': lambda user: user, '_libraries_for': lambda user: [],
           '_is_remote_request': lambda: False,
           '_ipaddress': ipaddress, '_connection_history': history}
    exec(compile(ast.Module(body=nodes, type_ignores=[]), 'auth-fixture', 'exec'), ctx)
    return app, ctx


class ConnectionHistoryTest(unittest.TestCase):
    def test_known_clients_and_unknown_hints(self):
        device = describe_device('Mozilla/5.0 (Windows NT 10.0) Chrome/125.0 Edg/126.0')
        self.assertEqual(device, ('Appareil Windows', 'Windows', 'Edge 126', ''))
        self.assertEqual(describe_device('Dart/3.10', client='portable-secret'),
                         ('Appareil non déterminé', '', '', 'Client Dart'))
        self.assertEqual(describe_device('Dart/3.10', client='android')[:2],
                         ('Application Android', 'Android'))
        self.assertEqual(describe_device('Mozilla/5.0 (SMART-TV; Linux; Tizen 7.0)')[0],
                         'Télévision connectée')
        self.assertEqual(describe_device('Dart/3.10', name='token = sampleSecret', method='tv_pair')[0],
                         'Télévision')

    def test_password_and_registration_audit_excludes_secrets_and_unverified_addresses(self):
        with tempfile.TemporaryDirectory() as folder, ExitStack() as resources:
            root = Path(folder)
            resources.enter_context(patch.object(userdb, '_DB_PATH', root / 'auth.db'))
            db = userdb.UserDB()
            resources.callback(db.close_thread_connection)
            db.create_first_owner('admin-test', 'Administrateur', 'sample-admin-password')
            history = ConnectionHistory(root, geo=_TestGeo())
            resources.callback(history.close)
            app, _ = _flask_auth(history, db)
            client = app.test_client()
            register = client.post('/api/auth/register', json={
                'username': 'member-test', 'display_name': 'Membre', 'password': 'sample-member-password',
            }, environ_overrides={'REMOTE_ADDR': '127.0.0.1'})
            self.assertEqual(register.status_code, 200)
            refused = client.post('/api/auth/login', json={'username': 'attempted-user', 'password': 'sample-wrong-password'},
                                  environ_overrides={'REMOTE_ADDR': '198.51.100.17'},
                                  headers={'X-Forwarded-For': '203.0.113.90', 'User-Agent': 'Dart/3.10'})
            self.assertEqual(refused.status_code, 401)
            logged_in = client.post('/api/auth/login', json={'username': 'member-test', 'password': 'sample-member-password'},
                                   environ_overrides={'REMOTE_ADDR': '::ffff:192.168.1.28'},
                                   headers={'User-Agent': 'Mozilla/5.0 (Windows NT 10.0) Chrome/125.0 Edg/126.0'})
            self.assertEqual(logged_in.status_code, 200)
            history.close()

            reopened = ConnectionHistory(root, geo=_TestGeo())
            resources.callback(reopened.close)
            rows = reopened.page()['items']
            self.assertEqual([(row['status'], row['method']) for row in rows],
                             [('success', 'password'), ('failure', 'password'), ('success', 'registration')])
            self.assertEqual(rows[0]['account'], 'member-test')
            self.assertEqual(rows[0]['ip'], '192.168.1.28')
            self.assertEqual(rows[0]['browser'], 'Edge 126')
            self.assertNotIn('account', rows[1])
            self.assertEqual(rows[1]['ip'], '198.51.100.17')
            self.assertEqual(rows[2]['location']['scope'], 'local')
            stored = reopened.path.read_bytes()
            for secret in ('sample-member-password', 'sample-wrong-password', 'attempted-user',
                           'Mozilla/5.0', '203.0.113.90', logged_in.json['token'], register.json['token']):
                self.assertNotIn(secret.encode(), stored)

    def test_tv_audit_uses_the_redeeming_device_and_never_includes_tokens(self):
        with tempfile.TemporaryDirectory() as folder, ExitStack() as resources:
            history = ConnectionHistory(folder, geo=_TestGeo())
            resources.callback(history.close)
            app, ctx = _flask_auth(history, None)
            account = {'id': 7, 'username': 'member-tv'}
            tv_pairing.register(app, lambda: account, lambda user: {'token': 'synthetic-tv-secret'},
                                ctx['_client_ip'], lambda: 'http://localhost',
                                observe_sign_in=lambda user, name: ctx['_record_auth_connection'](
                                    'success', 'tv_pair', user, name=name))
            client = app.test_client()
            pair = client.post('/api/auth/tv-pair/start', json={'device_name': 'Télévision du salon'},
                               environ_overrides={'REMOTE_ADDR': '192.168.1.12'}).json
            approve = client.post('/api/auth/tv-pair/approve', json={'code': pair['code']},
                                  environ_overrides={'REMOTE_ADDR': '203.0.113.2'})
            self.assertEqual(approve.status_code, 200)
            self.assertEqual(history.page()['items'], [])
            reply = client.post('/api/auth/tv-pair/poll', json={'poll_token': pair['poll_token']},
                                environ_overrides={'REMOTE_ADDR': '192.168.1.12'})
            self.assertEqual(reply.status_code, 200)
            history.close()
            (row,) = history.page()['items']
            self.assertEqual((row['ip'], row['device'], row['account'], row['method']),
                             ('192.168.1.12', 'Télévision du salon', 'member-tv', 'tv_pair'))
            stored = history.path.read_bytes()
            self.assertNotIn(pair['poll_token'].encode(), stored)
            self.assertNotIn(b'synthetic-tv-secret', stored)

    def test_private_page_checks_authorization_and_cursor_limits(self):
        with tempfile.TemporaryDirectory() as folder, ExitStack() as resources:
            root = Path(folder)
            history = ConnectionHistory(root, geo=_TestGeo())
            for _ in range(3):
                history.record(status='success', method='password', ip='127.0.0.1', account='fixture')
            history.close()
            console = Console({'BASE': root, '_connection_history': history}, 5174, None)
            console._gpu_loop = lambda: None
            console.start(root)
            resources.callback(console.stop)
            base = 'http://127.0.0.1:' + str(console.http.server_port)
            bearer = {'Authorization': 'Bearer ' + console.token}

            def read(path, headers=None):
                with urlopen(Request(base + path, headers=headers or bearer), timeout=2) as response:
                    return json.load(response)

            for credentials in ({'Authorization': 'Bearer wrong'}, {**bearer, 'Origin': 'https://example.invalid'}):
                with self.assertRaises(HTTPError) as error:
                    read('/connections', credentials)
                self.assertEqual(error.exception.code, 403)
            with self.assertRaises(HTTPError) as error:
                read('/connections?before=-1')
            self.assertEqual(error.exception.code, 400)
            page = read('/connections?limit=2')
            self.assertTrue(page['location_available'])
            self.assertEqual(page['retention_days'], 30)
            self.assertEqual([item['seq'] for item in page['items']], [3, 2])
            self.assertEqual(page['next_before'], 2)
            self.assertEqual([item['seq'] for item in read('/connections?before=2')['items']], [1])
            older = read('/connections?since=0&limit=1')
            self.assertEqual(older['last_seq'], 1)
            self.assertTrue(older['has_more'])

    def test_retention_prunes_old_rows_and_caps_recent_rows(self):
        with tempfile.TemporaryDirectory() as folder, patch('app.core.connection_history._ROW_LIMIT', 2):
            clock = [4000000]
            history = ConnectionHistory(folder, geo=_TestGeo(), clock=lambda: clock[0])
            history.record(status='failure', method='password', ip='127.0.0.1')
            history.close()
            clock[0] += 31 * 86400
            reopened = ConnectionHistory(folder, geo=_TestGeo(), clock=lambda: clock[0])
            self.assertEqual(reopened.page()['items'], [])
            for _ in range(3):
                reopened.record(status='failure', method='password', ip='127.0.0.1')
            reopened.close()
            self.assertEqual([row['seq'] for row in reopened.page()['items']], [4, 3])


if __name__ == '__main__':
    unittest.main()
