"""Radio-to-library matching checks using isolated SQLite and Flask fixtures."""

from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from flask import Flask

import radio


class RadioHistoryEditionsTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        db = Path(directory.name) / "fixture.db"
        with sqlite3.connect(db) as conn:
            conn.executescript("""
                CREATE TABLE tracks(id TEXT, title TEXT, artist TEXT, merge_key TEXT, album TEXT,
                                    album_key TEXT, duration INTEGER, has_cover INTEGER, year TEXT);
                CREATE TABLE track_albums(track_id TEXT, album TEXT, album_key TEXT, year TEXT);
                CREATE TABLE track_artists(track_id TEXT, artist_key TEXT);
                INSERT INTO tracks VALUES
                    ('studio','Café de minuit','Fixture Band','fixtureband','Album','album',181,1,'2012'),
                    ('remaster','Café de minuit (Remastered 2022)','Fixture Band','fixtureband','Réédition','reissue',181,1,'2022'),
                    ('live','Café de minuit (Live)','Fixture Band','fixtureband','En concert','live',196,1,'2016'),
                    ('cover','Café de minuit','Another Band','anotherband','Autre album','other',170,1,'2020');
                INSERT INTO track_albums VALUES ('studio','Anthologie','anthology','2024');
            """)
        conn.close()
        override = patch.object(radio, "_MUSIC_DB", str(db))
        override.start()
        self.addCleanup(override.stop)

    def test_broadcast_finds_original_remaster_and_album_appearance(self):
        editions = radio._library_editions("Fixture Band", "Cafe de minuit")
        self.assertEqual(editions[0]["album_key"], "album")
        self.assertEqual({track["album_key"] for track in editions}, {"album", "reissue", "anthology"})
        self.assertEqual(radio._library_match("Fixture Band", "Café de minuit (Live)")["id"], "live")
        self.assertEqual(radio._library_match("Fixture Band", "Café de minuit (Acoustic)"), None)

    def test_cached_metadata_never_discloses_tracks_to_restricted_accounts(self):
        app = Flask(__name__)
        allowed = False
        radio.register_radio_routes(app, music_allowed=lambda: allowed)
        row = {"title": "Café de minuit", "library": {"id": "studio"}, "library_editions": [{"id": "studio"}]}
        client = app.test_client()
        with (
            patch.object(radio, "history", return_value={"items": [row]}),
            patch.object(radio, "now_playing", return_value=row),
        ):
            self.assertIsNone(client.get("/api/radio/now/test").json["library"])
            found = client.get("/api/radio/history/test").json["items"][0]
            self.assertEqual(found["title"], row["title"])
            self.assertEqual(found["library_editions"], [])
            allowed = True
            self.assertEqual(client.get("/api/radio/history/test").json["items"][0], row)
