import os
import pathlib
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from flask import Flask, request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import publicip
from invitations import register_invitation_route
from jam import register_jam_routes
from video_social import _normalized_media, register_video_social_routes


class VideoSocialTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.db = pathlib.Path(self.temp.name) / "users.db"
        self.media = [
            _normalized_media("movie", {"file_path": "A.mkv", "tmdb_id": 234, "title": "Alphonse",
                                         "genres": ["Comédie"], "year": 2021, "quality": "4K"}),
            _normalized_media("movie", {"file_path": "B.mkv", "title": "Belle", "genres": ["Action"]}),
            dict(_normalized_media("episode", {"file_path": "E.mkv", "show_key": "Serie", "title": "Épisode"}),
                 season=1, episode=2, series_title="Série"),
        ]
        self.client = self.app().test_client()

    def app(self):
        app = Flask(__name__)

        def current_user():
            uid = request.headers.get("X-User", type=int)
            return {"id": uid, "display_name": f"Membre {uid}"} if uid else None

        def visible(user, item):
            return user["id"] != 3 or item["kind"] == "show"

        def resolve(user, kind, key):
            return next((m for m in self.media if m["kind"] == kind
                         and key in (m["key"], m["file_path"]) and visible(user, m)), None)

        def catalog(user, scope, _watched):
            return [m for m in self.media if m["kind"] in ("movie", "show")
                    and (scope in (m["kind"], "all")) and visible(user, m)]

        register_video_social_routes(app, current_user, resolve, catalog, self.db)
        register_invitation_route(app, current_user,
                                  lambda user, key: resolve(user, 'movie', key),
                                  lambda user: catalog(user, 'movie', ''))
        register_jam_routes(app, current_user)
        return app

    def call(self, method, path, body=None, user=1, *, client=None):
        return (client or self.client).open("/api" + path, method=method, json=body,
                                            headers={"X-User": str(user)})

    def test_manual_list_invitation_read_only_revocation_and_persistence(self):
        self.assertEqual(self.call("GET", "/video-lists", user=0).status_code, 401)
        created = self.call("POST", "/video-lists", {"name": "Famille"})
        list_id = created.json["list"]["id"]
        path = f"/video-lists/{list_id}"
        item = {"kind": "movie", "key": "A.mkv"}
        self.assertEqual(self.call("POST", path + "/items", item).status_code, 200)
        self.assertEqual(self.call("POST", path + "/items", item).status_code, 200)
        self.assertEqual(self.call("GET", path, user=2).status_code, 404)
        code = self.call("POST", path + "/share", {"enabled": True}).json["list"]["code"]
        for uid in (2, 3):
            joined = self.call("POST", "/video-lists/join", {"code": code}, user=uid).json["list"]
            self.assertFalse(joined["owner"])
            self.assertIsNone(joined["code"])
        self.assertEqual(self.call("POST", path + "/items", item, user=2).status_code, 404)
        self.assertEqual(self.call("GET", path, user=2).json["total"], 1)
        self.assertEqual(self.call("GET", path, user=3).json["items"], [])
        self.assertEqual(self.call("GET", path, client=self.app().test_client()).json["items"][0]["key"], "tmdb:234")
        self.assertEqual(self.call("POST", path + "/share", {"enabled": False}).status_code, 200)
        self.assertEqual(self.call("GET", path, user=2).status_code, 404)
        self.assertEqual(self.call("POST", "/video-lists/join", {"code": code}, user=2).status_code, 404)

    def test_dynamic_list_reloads_catalog(self):
        rules = {"kind": "movie", "genre": "comédie", "year_from": 2020, "quality": "4K"}
        response = self.call("POST", "/video-lists", {"name": "Comédies 4K", "rules": rules})
        path = f"/video-lists/{response.json['list']['id']}"
        self.assertEqual(self.call("GET", path).json["total"], 1)
        self.media[1].update({"quality": "4K", "genres": ["Comédie"], "year": 2026, "added_at": 500})
        self.assertEqual([m["title"] for m in self.call("GET", path).json["items"]], ["Belle", "Alphonse"])
        self.assertEqual(self.call("PATCH", path, {"name": "Comédies"}).status_code, 200)
        self.assertEqual(self.call("PATCH", path, {"name": "Comédies", "rules": None}).status_code, 400)

    def test_room_clock_reconnect_authority_and_media_permissions(self):
        with patch("video_social.time.monotonic", return_value=100) as clock:
            result = self.call("POST", "/video-rooms", {"kind": "movie", "key": "A.mkv", "position": 20, "playing": True})
            self.assertEqual(result.status_code, 200)
            room = result.json["room"]
            self.assertTrue(room["host"])
            self.assertIsNone(self.call("GET", "/video-rooms/current", user=2).json["room"])

            self.assertEqual(self.call("POST", "/video-rooms/join", {"code": room["code"]}, user=3).status_code, 403)
            clock.return_value = 104
            joined = self.call("POST", "/video-rooms/join", {"code": room["code"]}, user=2).json["room"]
            self.assertEqual(joined["position"], 24)
            self.assertFalse(joined["host"])
            control = "/video-rooms/current/control"
            command = {"version": 1, "position": 42, "playing": False}
            self.assertEqual(self.call("POST", control, command, user=2).status_code, 403)
            self.assertEqual(self.call("POST", control, command).status_code, 200)
            self.assertEqual(self.call("POST", control, command).status_code, 409)
            clock.return_value = 140
            current = self.call("GET", "/video-rooms/current", user=2).json["room"]
            self.assertEqual((current["position"], current["playing"]), (42, False))
            self.assertFalse(current["members"][0]["online"])
            command.update(version=2, kind="episode", key="E.mkv", position=0, playing=True)
            self.assertEqual(self.call("POST", control, command).json["room"]["media"]["episode"], 2)
            self.assertEqual(self.call("DELETE", "/video-rooms/current").status_code, 200)
            self.assertIsNone(self.call("GET", "/video-rooms/current", user=2).json["room"])

    def test_planned_screening_persists_votes_and_attendance_then_starts_winner(self):
        starts_at = int(time.time()) + 86400
        data = {"starts_at": starts_at, "films": ["A.mkv", "B.mkv"]}
        self.assertEqual(self.call("POST", "/video-rooms/plans", data, user=0).status_code, 401)
        self.assertEqual(self.call("POST", "/video-rooms/plans", {**data, "films": ["A.mkv", "tmdb:234"]}).status_code, 400)
        self.assertEqual(self.call("POST", "/video-rooms/plans", {**data, "films": ["A.mkv"] * 4}).status_code, 400)
        created = self.call("POST", "/video-rooms/plans", data)
        self.assertEqual(created.status_code, 200)
        code = created.json["plan"]["code"]
        path = "/video-rooms/plans/" + code
        self.assertEqual(self.call("GET", path, user=3).status_code, 403)
        self.assertEqual(self.call("POST", path + "/start", {}, user=2).status_code, 403)
        self.assertEqual(self.call("POST", path + "/respond", {"vote": ["B.mkv"]}, user=2).status_code, 403)
        response = {"vote": "B.mkv", "rsvp": "yes"}
        self.assertEqual(self.call("POST", path + "/respond", response, user=2).status_code, 200)
        self.assertEqual(self.call("POST", path + "/respond", {"rsvp": "maybe"}, user=2).status_code, 200)
        fresh = self.app().test_client()
        view = self.call("GET", path, user=2, client=fresh).json["plan"]
        self.assertEqual((view["starts_at"], view["vote"], view["rsvp"]), (starts_at, "B.mkv", "maybe"))
        self.assertEqual(view["counts"], {"maybe": 1})
        self.assertEqual([film["votes"] for film in view["films"]], [0, 1])
        self.assertEqual(self.call("GET", "/video-rooms/plans", user=2, client=fresh).json["plans"][0]["code"], code)
        self.assertIsNone(self.call("GET", "/video-rooms/current", user=2, client=fresh).json["room"])
        started = self.call("POST", path + "/start", {}, client=fresh).json["room"]
        self.assertEqual((started["code"], started["media"]["file_path"], started["playing"]),
                         (code, "B.mkv", False))
        self.assertTrue(self.call("GET", path, user=2, client=fresh).json["plan"]["active"])
        self.assertEqual(self.call("POST", path + "/respond", {"vote": "tmdb:234"}, user=2, client=fresh).status_code, 409)
        self.assertEqual(self.call("POST", "/video-rooms/join", {"code": code}, user=2, client=fresh).status_code, 200)
        self.call("DELETE", "/video-rooms/current", client=fresh)
        self.assertTrue(self.call("GET", path, user=2, client=fresh).json["plan"]["ended"])

    def test_canonical_public_list_links_and_legacy_codes(self):
        created = self.call('POST', '/video-lists', {'name': 'Pour partager'}).json['list']
        self.assertEqual(created['invite_url'], '')
        with patch.dict(os.environ, {'CV_PUBLIC_URL': 'https://films.example.net:443/'}), \
                patch('publicip.current', return_value={'ip': '8.8.8.8'}):
            share = self.client.post(f"/api/video-lists/{created['id']}/share", json={'enabled': True},
                                     headers={'X-User': '1', 'X-Forwarded-Host': 'untrusted.example.com'},
                                     base_url='http://192.168.1.35:5174').json['list']
            self.assertEqual(share['invite_url'], f"https://films.example.net/invitation/list/{share['code']}")
            self.assertEqual(share['windows_url'], (f"cinevault://invite/list?code={share['code']}"
                                                    "&server=https%3A%2F%2Ffilms.example.net"))
            joined = self.call('POST', '/video-lists/join', {'code': ' ' + share['invite_url'] + ' '}, user=2)
            self.assertEqual(joined.status_code, 200)
            self.assertIsNone(joined.json['list']['code'])
            self.assertEqual(joined.json['list']['invite_url'], '')
            self.assertEqual(joined.json['list']['windows_url'], '')
            self.assertEqual(self.call('POST', '/video-lists/join', {'code': share['code']}, user=3).status_code, 200)
            legacy = f"http://192.168.1.35:5174/?cvList={share['code']}"
            self.assertEqual(self.call('POST', '/video-lists/join', {'code': legacy}, user=4).status_code, 200)

    def test_public_ip_room_links_and_code_fallback(self):
        with patch.dict(os.environ, {'CV_PUBLIC_URL': 'https://127.0.0.1:5174/'}), \
                patch('publicip.current', return_value={'ip': '8.8.4.4'}):
            room = self.call('POST', '/video-rooms', {'kind': 'movie', 'key': 'A.mkv', 'position': 0, 'playing': False}).json['room']
            self.assertEqual(len(room['code']), 8)
            self.assertEqual(room['invite_url'], f"http://8.8.4.4:5174/invitation/room/{room['code']}")
            self.assertEqual(self.call('POST', '/video-rooms/join', {'code': room['invite_url']}, user=2).status_code, 200)
            self.assertEqual(self.call('POST', '/video-rooms/join', {'code': room['windows_url']}, user=6).status_code, 200)
            self.assertEqual(self.call('POST', '/video-rooms/join', {'code': ' ' + room['code'].lower() + ' '}, user=4).status_code, 200)
            wrong_kind = room['invite_url'].replace('/room/', '/list/')
            self.assertEqual(self.call('POST', '/video-rooms/join', {'code': wrong_kind}, user=5).status_code, 400)
            legacy = f"http://192.168.1.35:5174/?cvRoom={room['code']}"
            self.assertEqual(self.call('POST', '/video-rooms/join', {'code': legacy}, user=5).status_code, 200)
        with patch.dict(os.environ, {'CV_PUBLIC_URL': 'https://cinema.local'}), \
                patch('publicip.current', return_value={'ip': '192.168.1.35'}):
            self.assertEqual(self.call('GET', '/video-rooms/current').json['room']['invite_url'], '')
        for value in ('http://[::1]/', 'http://224.10.20.30/', 'http://sub.localhost/',
                      'https://me@films.example.net', 'https://films.example.net/path',
                      'https://films.example.net?query=1', 'javascript://films.example.net'):
            with self.subTest(value=value):
                self.assertEqual(publicip._configured_origin(value), '')

    def test_jam_invitation_and_landing_preserve_the_correct_kind(self):
        with patch('jam._jams', {}), patch('jam._by_user', {}), \
                patch.dict(os.environ, {'CV_PUBLIC_URL': 'https://films.example.net/'}):
            jam = self.call('POST', '/jam/create', {}).json['jam']
            code = jam['code']
            self.assertEqual(len(code), 6)
            self.assertEqual(jam['invite_url'], f'https://films.example.net/invitation/jam/{code}')
            self.assertEqual(jam['windows_url'], f'cinevault://invite/jam?code={code}&server=https%3A%2F%2Ffilms.example.net')
            self.assertEqual(self.call('POST', '/jam/join', {'code': jam['invite_url']}, user=2).status_code, 200)
            self.assertEqual(self.call('POST', '/jam/join', {'code': jam['windows_url']}, user=5).status_code, 200)
            self.assertEqual(self.call('POST', '/jam/join', {'code': ' '.join(code.lower())}, user=3).status_code, 200)
            legacy = f'http://192.168.1.35:5174/#jam={code}'
            self.assertEqual(self.call('POST', '/jam/join', {'code': legacy}, user=4).status_code, 200)

            routes = (('jam', code, f'/#jam={code}'), ('list', 'Mixed_Code-a', '/?cvList=Mixed_Code-a'),
                      ('room', 'ACDEF346', '/?cvRoom=ACDEF346'))
            for kind, value, destination in routes:
                landing = self.client.get(f'/invitation/{kind}/{value}', base_url='http://untrusted.example.org:5174',
                                          headers={'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'})
                self.assertEqual(landing.status_code, 200)
                self.assertEqual(landing.headers['Cache-Control'], 'no-store')
                self.assertEqual(landing.headers['Referrer-Policy'], 'no-referrer')
                page = landing.get_data(as_text=True)
                windows_link = (f'href="cinevault://invite/{kind}?code={value}&amp;server=https%3A%2F%2Ffilms.example.net"'
                                ' id="cv-open-app">Ouvrir CinéVault sur Windows</a>')
                android_link = f'intent://invite/{kind}?code={value}#Intent;scheme=cinevault;package=com.cinevault.app;'
                self.assertIn(windows_link, page)
                self.assertIn(android_link, page)
                self.assertLess(page.index(windows_link), page.index(android_link))
                self.assertIn(f'href="https://films.example.net{destination}"', page)
                self.assertIn('S.browser_fallback_url=https%3A%2F%2Ffilms.example.net%2F', page)
                self.assertIn('window.location.assign', page)
                self.assertRegex(landing.headers['Content-Security-Policy'], r"script-src 'nonce-[A-Za-z0-9_-]+'")
                self.assertNotIn('untrusted.example.org', page)
            self.assertEqual(self.client.get('/invitation/unknown/value').status_code, 404)
            self.assertEqual(self.client.get('/invitation/jam/short').status_code, 404)

    def test_windows_landing_uses_only_a_public_origin(self):
        path = '/invitation/jam/abcd12'
        with patch.dict(os.environ, {'CV_PUBLIC_URL': ''}), \
                patch('publicip.current', return_value={'ip': '8.8.4.4'}):
            landing = self.client.get(path, headers={'User-Agent': 'Mozilla/5.0 (Linux; Android 13)'})
            page = landing.get_data(as_text=True)
            android_link = 'href="intent://invite/jam?code=ABCD12'
            windows_link = 'href="cinevault://invite/jam?code=ABCD12&amp;server=http%3A%2F%2F8.8.4.4%3A5174"'
            self.assertIn(android_link, page)
            self.assertIn(windows_link, page)
            self.assertLess(page.index(android_link), page.index(windows_link))
            self.assertNotIn('window.location.assign', page)
        with patch.dict(os.environ, {'CV_PUBLIC_URL': ''}), \
                patch('publicip.current', return_value={'ip': '192.168.1.35'}):
            page = self.client.get(path, base_url='http://untrusted.example.org').get_data(as_text=True)
            self.assertNotIn('href="cinevault://', page)
            self.assertIn(android_link, page)
            self.assertIn('href="/#jam=ABCD12"', page)
            self.assertNotIn('untrusted.example.org', page)

    def test_shared_film_links_keep_account_permissions_and_hide_local_paths(self):
        with patch.dict(os.environ, {'CV_PUBLIC_URL': 'https://films.example.net/'}):
            share_path = '/movie/234/share'
            self.assertEqual(self.call('GET', share_path, user=0).status_code, 401)
            self.assertEqual(self.call('GET', share_path, user=3).status_code, 404)
            self.assertEqual(self.call('GET', '/movie/235/share').status_code, 404)
            self.assertEqual(self.call('GET', share_path).json, {
                'web_url': 'https://films.example.net/partage/film/234',
                'windows_url': 'cinevault://film/234?server=https%3A%2F%2Ffilms.example.net',
            })
            share = self.call('POST', '/movies/share', {'path': 'B.mkv'}).json
            reference = share['web_url'].rsplit('/', 1)[1]
            self.assertRegex(reference, r'^p[0-9a-f]{32}$')
            self.assertIn(f'cinevault://film/{reference}?server=', share['windows_url'])
            self.assertNotIn('B.mkv', str(share))
            self.assertEqual(self.call('GET', f'/movies/share/{reference}', user=2).json,
                             {'file_path': 'B.mkv'})
            self.assertEqual(self.call('GET', f'/movies/share/{reference}', user=3).status_code, 404)
            self.assertEqual(self.call('GET', f'/movies/share/{reference}', user=0).status_code, 401)
            self.assertEqual(self.call('POST', '/movies/share', {'path': 'B.mkv'}, user=3).status_code, 404)
            self.assertEqual(self.call('POST', '/movies/share', {'path': ['B.mkv']}).status_code, 400)

    def test_normal_film_link_attempts_windows_once_and_preserves_web(self):
        windows = {'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'}
        electron = {'User-Agent': 'Mozilla/5.0 (Windows NT 10.0) Electron/44.7.2'}
        self.client.application.add_url_rule('/', 'home', lambda: 'Accueil')
        with patch.dict(os.environ, {'CV_PUBLIC_URL': 'https://films.example.net/'}):
            for path in ('/partage/film/234', '/?cvFilm=234'):
                landing = self.client.get(path, headers=windows)
                self.assertEqual(landing.status_code, 200)
                page = landing.get_data(as_text=True)
                self.assertIn('cinevault://film/234?server=https%3A%2F%2Ffilms.example.net', page)
                self.assertIn('window.location.assign', page)
                self.assertIn('href="/?cvFilm=234&amp;cvWeb=1"', page)
            self.assertEqual(self.client.get('/?cvFilm=234&cvWeb=1', headers=windows).get_data(as_text=True), 'Accueil')
            self.assertEqual(self.client.get('/?cvFilm=234', headers=electron).get_data(as_text=True), 'Accueil')
            self.assertEqual(self.client.get('/partage/film/234', headers=electron).location, '/?cvFilm=234&cvWeb=1')
            self.assertEqual(self.client.get('/partage/film/0', headers=windows).status_code, 404)


if __name__ == "__main__":
    unittest.main()
