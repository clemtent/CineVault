"""Relais installé à la maison (Caddy, Nginx…) : ses visiteurs sont traités comme distants.

Les vraies fonctions de server.py sont extraites sans l'importer ; aucun serveur réel.
"""
import ast
import ipaddress
from pathlib import Path
import threading
import time
import unittest
from urllib.request import Request, urlopen

from flask import Flask, jsonify, request

ROOT = Path(__file__).resolve().parents[1]
FUNCTIONS = {'_ip_obj', '_ip_is_local', '_behind_tunnel', '_behind_proxy', '_is_remote_request',
             '_client_ip', '_grace_ip_is_reliable', '_remember_remote_ip',
             '_remote_ip_recently_authed', '_media_auth_denied'}
CONSTANTS = ('_LAN_NETS', '_PROXY_HEADERS')
TREE = ast.parse((ROOT / 'server.py').read_text(encoding='utf-8'))


def _load():
    nodes = [node for node in TREE.body
             if isinstance(node, ast.FunctionDef) and node.name in FUNCTIONS
             or isinstance(node, ast.Assign) and getattr(node.targets[0], 'id', '') in CONSTANTS]
    scope = {'request': request, 'jsonify': jsonify, '_ipaddress': ipaddress, 'time': time,
             '_MEDIA_IP_GRACE_S': 3600, '_remote_ip_seen': {}, '_remote_ip_lock': threading.Lock(),
             '_get_user': lambda: {'id': 1} if request.headers.get('X-Auth-Token') else None}
    exec(compile(ast.Module(body=nodes, type_ignores=[]), 'proxy-fixture', 'exec'), scope)
    return scope


def _waitress_keeps_proxy_headers():
    """La valeur que server.py passe vraiment à waitress."""
    for node in ast.walk(TREE):
        if isinstance(node, ast.keyword) and node.arg == 'clear_untrusted_proxy_headers':
            return node.value.value
    raise AssertionError('server.py ne précise pas clear_untrusted_proxy_headers')


class HomeProxyTest(unittest.TestCase):
    def setUp(self):
        self.server = _load()
        self.app = Flask(__name__)

    def ask(self, name, peer, headers=None):
        with self.app.test_request_context('/api/stream', headers=headers or {},
                                           environ_overrides={'REMOTE_ADDR': peer}):
            return self.server[name]()

    def test_any_relay_header_makes_a_local_peer_remote(self):
        for peer in ('127.0.0.1', '192.168.1.40'):
            self.assertFalse(self.ask('_is_remote_request', peer))
            for headers in ({'X-Forwarded-For': '203.0.113.7'}, {'X-Forwarded-Host': 'films.example'},
                            {'X-Forwarded-Proto': 'https'}, {'X-Real-IP': '203.0.113.7'},
                            {'Forwarded': 'for=203.0.113.7'}, {'X-Forwarded-For': '192.168.1.9'}):
                self.assertTrue(self.ask('_is_remote_request', peer, headers), (peer, headers))
                self.assertIsNotNone(self.ask('_media_auth_denied', peer, headers), (peer, headers))

    def test_only_the_address_added_by_the_relay_is_believed(self):
        headers = {'X-Forwarded-For': '192.168.1.10, 203.0.113.7'}
        self.assertEqual(self.ask('_client_ip', '127.0.0.1', headers), '203.0.113.7')
        # Relais sur une autre machine : on ne croit aucun en-tête.
        self.assertEqual(self.ask('_client_ip', '192.168.1.40', headers), '192.168.1.40')

    def authenticate_then_stay_silent(self, peer, headers):
        self.server['_remote_ip_seen'].clear()
        with self.app.test_request_context('/api/home', headers={**headers, 'X-Auth-Token': 't'},
                                           environ_overrides={'REMOTE_ADDR': peer}):
            self.server['_remember_remote_ip']({'id': 1})
        return self.ask('_media_auth_denied', peer, headers) is None

    def test_one_signed_in_visitor_does_not_open_media_to_others_behind_a_relay(self):
        for peer in ('127.0.0.1', '192.168.1.40'):
            self.assertFalse(self.authenticate_then_stay_silent(peer, {'X-Forwarded-For': '203.0.113.7'}))
        # Tunnel installé sur une autre machine : même adresse pour tout le monde.
        self.assertFalse(self.authenticate_then_stay_silent('192.168.1.40',
                                                            {'CF-Connecting-IP': '203.0.113.7'}))

    def test_old_apps_keep_their_grace_directly_and_through_the_tunnel_on_this_pc(self):
        self.assertTrue(self.authenticate_then_stay_silent('203.0.113.7', {}))
        self.assertTrue(self.authenticate_then_stay_silent(
            '127.0.0.1', {'CF-Connecting-IP': '203.0.113.7', 'X-Forwarded-For': '203.0.113.7'}))

    def test_relay_headers_reach_the_application_through_waitress(self):
        from waitress import create_server, wasyncore

        self.app.add_url_rule('/', 'home', lambda: jsonify(remote=self.server['_is_remote_request']()))
        sockets = {}
        server = create_server(self.app, host='127.0.0.1', port=0, map=sockets, threads=1,
                               clear_untrusted_proxy_headers=_waitress_keeps_proxy_headers())
        running = threading.Event()
        running.set()

        def serve():
            while running.is_set():
                wasyncore.loop(timeout=0.05, map=sockets, count=1)

        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        try:
            url = f'http://127.0.0.1:{server.effective_port}/'
            for headers, remote in (({}, False), ({'X-Forwarded-For': '203.0.113.7'}, True),
                                    ({'X-Forwarded-Proto': 'https'}, True)):
                with urlopen(Request(url, headers=headers), timeout=5) as response:
                    self.assertIn(f'"remote":{str(remote).lower()}', response.read().decode().replace(' ', ''))
        finally:
            running.clear()
            thread.join(timeout=5)
            server.task_dispatcher.shutdown()
            wasyncore.close_all(sockets)


if __name__ == '__main__':
    unittest.main()
