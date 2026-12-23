import ast
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from flask import Flask, jsonify, request
from app.core.userdb import UserDB


class LiveFavoriteTests(unittest.TestCase):
    def test_account_ownership_persistence_and_retries(self):
        with TemporaryDirectory() as folder, patch("app.core.userdb._DB_PATH", Path(folder) / "users.db"):
            db = UserDB()
            try:
                a = db.create_user("alice", "Alice", "password1")["id"]
                b = db.create_user("bob", "Bob", "password2")["id"]
                app = Flask("live-favorites-test")
                source = (Path(__file__).resolve().parents[1] / "server.py").read_text(encoding="utf8")
                route = next(n for n in ast.parse(source).body if getattr(n,"name","") == "api_live_favorites")
                def user():
                    identity = request.headers.get("X-Fixture-Account")
                    return {"id":int(identity)} if identity else None
                exec(compile(ast.Module([route], []), "<live-favorites>", "exec"), {
                    "app":app, "jsonify":jsonify, "request":request, "_get_user":user, "get_user_db":lambda:db})
                url = "/api/me/live-favorites"
                client = app.test_client()
                headers = {"X-Fixture-Account":str(a)}
                data = {"account":a, "channel":"station-a", "favorite":True}
                self.assertEqual(client.get(url).status_code, 401)
                self.assertEqual(client.post(url, json={**data,"account":b}, headers=headers).status_code, 409)
                self.assertEqual(client.post(url, json={**data,"favorite":1}, headers=headers).status_code, 400)
                for channel in ("station-a", "station-b", "station-a"):
                    self.assertTrue(client.post(url,json={**data,"channel":channel},headers=headers).json["favorite"])
                db._conn().close()
                db = UserDB()
                response = client.get(url, query_string={"account":a}, headers=headers)
                self.assertTrue(response.cache_control.no_store)
                self.assertEqual(set(response.json["channels"]), {"station-a","station-b"})
                self.assertFalse(db.favorite_keys(b,"live_channel"))
                self.assertFalse(db.favorite_keys(a,"movie"))
                client.post(url, json={**data,"favorite":False}, headers=headers)
                self.assertEqual(set(db.favorite_keys(a,"live_channel")), {"station-b"})
                for _ in range(2):
                    imported = client.post(url, json={"account":a,"import_channels":["station-b","legacy"]}, headers=headers)
                    self.assertEqual(set(imported.json["channels"]), {"station-b","legacy"})
                self.assertEqual(db.favorite_keys(b,"live_channel"), {})
            finally:
                db._conn().close()
