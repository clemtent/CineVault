import queue
import threading
import unittest
from unittest.mock import patch

from flask import Flask, request

from app.core.playback_handoff import register_playback_handoff


class PlaybackHandoffTest(unittest.TestCase):
    def setUp(self):
        app = Flask(__name__)
        self.devices = {key: {"user_id": owner, "handoff": True, "q": queue.Queue()}
                        for key, owner in (("pc", 1), ("tv", 1), ("phone", 1), ("other", 2))}
        self.devices["old"] = {"user_id": 1, "handoff": False, "q": queue.Queue()}
        register_playback_handoff(app, self.user, self.resolve, self.devices, threading.Lock(), lambda _: True)
        self.client = app.test_client()
        self.state = {"kind": "episode", "file_path": "movie.mkv", "position": 41.327,
                      "duration": 158.0, "playing": False, "audio": 1, "subtitle": "stream:7"}

    @staticmethod
    def user():
        value = request.headers.get("X-User")
        return {"id": int(value)} if value else None

    @staticmethod
    def resolve(user, kind, file):
        if user["id"] == 1 and kind == "episode" and file == "movie.mkv":
            return {"file_path": file, "title": "Épisode", "show_key": "test"}
        return None

    def start(self, target="tv", user=1):
        headers = {"X-User": str(user)} if user else {}
        return self.client.post(f"/api/devices/{target}/handoff", json={"source": "pc", "state": self.state},
                                headers=headers)

    def status(self, ticket, *, stage=None, device="pc", user=1):
        url = "/api/devices/handoffs/" + ticket
        headers = {"X-User": str(user)}
        if stage:
            return self.client.post(url, json={"stage": stage, "device": device}, headers=headers)
        return self.client.get(url, headers=headers)

    def test_prepare_and_commit_preserve_playback_state(self):
        for destination, playing in (("tv", False), ("phone", True)):
            self.state["playing"] = playing
            result = self.start(destination)
            self.assertEqual(result.status_code, 201)
            ticket = result.json["ticket"]
            channel = self.devices[destination]["q"]
            prepared = channel.get_nowait()
            self.assertEqual(prepared["action"], "handoff_prepare")
            self.assertEqual(prepared["session"]["position"], 41.327)
            self.assertEqual(prepared["session"]["playing"], playing)
            self.assertEqual(prepared["session"]["audio"], 1)
            self.assertEqual(prepared["session"]["subtitle"], "stream:7")
            self.assertEqual(prepared["media"]["show_key"], "test")
            self.assertEqual(self.status(ticket, stage="commit").status_code, 409)
            self.assertEqual(self.status(ticket, stage="ready", device="pc").status_code, 409)
            self.assertEqual(self.status(ticket, stage="ready", device=destination).json["status"], "ready")
            self.assertEqual(self.status(ticket, stage="commit").json["status"], "committed")
            self.assertEqual(channel.get_nowait(), {"action": "handoff_commit", "ticket": ticket})
            self.assertEqual(self.status(ticket, stage="commit").json["status"], "committed")
            self.assertTrue(channel.empty())

    def test_account_media_compatibility_and_original_connection_are_verified(self):
        self.assertEqual(self.start(user=None).status_code, 401)
        self.assertEqual(self.start("other").status_code, 403)
        self.assertEqual(self.start("old").status_code, 409)
        ticket = self.start().json["ticket"]
        self.assertEqual(self.status(ticket, user=2).status_code, 404)
        self.assertEqual(self.status(ticket, stage="ready", device="tv", user=2).status_code, 404)
        self.devices["tv"]["q"] = queue.Queue()
        self.assertEqual(self.status(ticket, stage="ready", device="tv").status_code, 409)
        self.state["file_path"] = "https://example.com/video.mp4"
        self.assertEqual(self.start("phone").status_code, 403)

    def test_expiry_and_cancellation_never_release_target(self):
        with patch("app.core.playback_handoff.time.monotonic", return_value=100):
            ticket = self.start().json["ticket"]
            self.status(ticket, stage="ready", device="tv")
            self.assertEqual(self.status(ticket, stage="cancel").json["status"], "cancelled")
            channel = self.devices["tv"]["q"]
            self.assertEqual(channel.get_nowait()["action"], "handoff_prepare")
            self.assertEqual(channel.get_nowait()["action"], "handoff_cancel")
            next_ticket = self.start().json["ticket"]
        with patch("app.core.playback_handoff.time.monotonic", return_value=136):
            self.assertEqual(self.status(next_ticket).json["status"], "expired")
            self.assertEqual(self.status(next_ticket, stage="ready", device="tv").status_code, 409)
            self.assertEqual(self.status(next_ticket, stage="commit").status_code, 409)
            self.assertEqual(channel.get_nowait()["action"], "handoff_prepare")
            self.assertTrue(channel.empty())


if __name__ == "__main__":
    unittest.main()
