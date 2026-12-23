"""Choix de la musique des fiches : les pièges rencontrés sur une vraie bibliothèque."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.core import theme_music as tm  # noqa: E402


def film(*titles, year=2000, composers=()):
    return {"tmdb_id": 1, "is_series": False, "titles": list(titles), "year": year,
            "composers": list(composers)}


def serie(*titles, year=2000, end=0, composers=()):
    return {"tmdb_id": 1, "is_series": True, "titles": list(titles), "year": year,
            "end_year": end, "composers": list(composers)}


def video(title, duration=90, views=100, ident="x", channel=""):
    return {"id": ident, "title": title, "duration": duration, "view_count": views,
            "channel": channel}


class FakeDeezer:
    def __init__(self, albums):
        self.albums = {a["id"]: a for a in albums}

    def __call__(self, url, params=None):
        if url.endswith("/search/album"):
            return {"data": [{"id": a["id"], "title": a["title"], "nb_tracks": len(a["tracks"]),
                              "artist": {"name": a["artist"]}} for a in self.albums.values()]}
        if "/album/" in url:
            a = self.albums[int(url.rsplit("/", 1)[1])]
            return {"title": a["title"], "release_date": f"{a['year']}-01-01",
                    "artist": {"name": a["artist"]}, "tracks": {"data": [
                        {"title": t, "rank": r, "preview": f"https://p/{t}",
                         "artist": {"name": a["artist"]}} for t, r in a["tracks"]]}}
        return None


def album(ident, title, artist, year, *tracks):
    return {"id": ident, "title": title, "artist": artist, "year": year,
            "tracks": list(tracks) or [("Main", 10)]}


class AlbumName(unittest.TestCase):
    def test_only_packaging_may_surround_the_title(self):
        v = tm.title_variants(["Skyscraper"])
        self.assertIsNotNone(tm.album_match("Skyscraper (Original Motion Picture Soundtrack)", v))
        self.assertIsNone(tm.album_match("Detective Conan The Time-Bombed Skyscraper (OST)", v))

    def test_sequels_are_not_the_film(self):
        v = tm.title_variants(["Dune"])
        self.assertIsNone(tm.album_match("Dune: Part Two (Original Motion Picture Soundtrack)", v))
        v = tm.title_variants(["Guardians of the Galaxy"])
        self.assertIsNone(tm.album_match("Guardians of the Galaxy Vol. 2 (Original Score)", v))

    def test_inspired_by_alone_is_refused(self):
        v = tm.title_variants(["Pam & Tommy"])
        self.assertIsNone(tm.album_match("Pam & Tommy (Soundtrack Inspired By The TV Series)", v, True))
        v = tm.title_variants(["Begin Again"])
        self.assertIsNotNone(tm.album_match(
            "Begin Again - Music From and Inspired By the Original Motion Picture", v))


class Official(unittest.TestCase):
    def test_most_played_track_of_the_right_album(self):
        get = FakeDeezer([album(1, "Hitch - Music From The Motion Picture", "Hitch", 2005,
                                ("Obscure", 10), ("Famous", 900)),
                          album(2, "Bitch X Rich (Original Television Soundtrack)", "Various", 2022,
                                ("Wrong", 99999))])
        self.assertIn("Famous", tm.deezer(film("Hitch", year=2005), get)["label"])

    def test_homonym_from_another_year_is_refused(self):
        get = FakeDeezer([album(1, "Love Story (Original Motion Picture Soundtrack)", "Pawan", 2020)])
        self.assertIsNone(tm.deezer(film("Love Story", year=1970, composers=["Francis Lai"]), get))

    def test_series_does_not_take_the_film_or_the_remake(self):
        movie = FakeDeezer([album(1, "Charlie's Angels (Original Motion Picture Soundtrack)",
                                  "Various Artists", 2019)])
        self.assertIsNone(tm.deezer(serie("Charlie's Angels", year=1976, end=1981), movie))
        remake = FakeDeezer([album(1, "Little House on the Prairie (Soundtrack From The Netflix Series)",
                                   "Dan Romer", 2026)])
        self.assertIsNone(tm.deezer(serie("Little House on the Prairie", year=1974, end=1983), remake))

    def test_film_does_not_take_the_series_of_the_same_name(self):
        info = film("Les Misérables", year=2019, composers=["Pink Noise"])
        bbc = FakeDeezer([album(1, "Les Misérables (Original Soundtrack)", "John Murphy", 2019)])
        self.assertIsNone(tm.deezer(info, bbc))
        tv = FakeDeezer([album(1, "Les Misérables (Original Television Soundtrack)",
                               "Various Artists", 2019)])
        self.assertIsNone(tm.deezer(info, tv))

    def test_silent_block_is_an_outage_not_an_absence(self):
        with self.assertRaises(RuntimeError):
            tm.deezer(film("Interstellar"), lambda url, params=None: {"data": [], "total": 0})

    def test_song_compilation_led_by_a_performer_is_accepted(self):
        info = film("Snow White", year=2025, composers=["Jeff Morrow"])
        base = FakeDeezer([album(1, "Snow White (Original Motion Picture Soundtrack)",
                                 "Rachel Zegler", 2025, ("Heigh-Ho", 900), ("Waiting", 100))])

        def get(url, params=None):
            data = base(url, params)
            if "/album/" in url:
                data["tracks"]["data"][1]["artist"] = {"name": "Gal Gadot"}
            return data
        self.assertIn("Heigh-Ho", tm.deezer(info, get)["label"])

    def test_stage_name_of_the_composer_is_accepted(self):
        info = film("Crime 101", year=2026, composers=["Benjamin John Power"])
        get = FakeDeezer([album(1, "Crime 101 (Original Motion Picture Soundtrack)", "Blanck Mass",
                                2026, ("Money Talks", 900))])
        self.assertIsNone(tm.deezer(info, get))
        info["aliases"] = ["Blanck Mass"]
        self.assertIn("Money Talks", tm.deezer(info, get)["label"])
        self.assertFalse(tm.composer_match(["Robin Coudert"], "Rob Simonsen", ["Rob"]))

    def test_another_show_bearing_the_title_is_refused(self):
        self.assertIsNone(tm.album_match("The Manifest Show (Soundtrack)", ["manifest"], True))
        self.assertIsNotNone(tm.album_match("Manifest (Music from the TV Show)", ["manifest"], True))

    def test_compilations_and_tv_movies_are_still_accepted(self):
        info = film("Descendants 3", year=2019, composers=["David Lawrence"])
        get = FakeDeezer([album(1, "Descendants 3 (Original TV Movie Soundtrack)",
                                "Various Artists", 2019)])
        self.assertIsNotNone(tm.deezer(info, get))

    def test_series_prefers_its_main_title(self):
        get = FakeDeezer([album(1, "Dark: Season 1 (Original Television Soundtrack)", "Ben Frost", 2017,
                                ("Some Cue", 3000), ("Main Title", 1000))])
        self.assertIn("Main Title", tm.deezer(serie("Dark", year=2017, end=2020), get)["label"])


class YouTube(unittest.TestCase):
    def pick(self, info, *videos):
        found = tm.youtube(info, lambda q: list(videos))
        return [c["label"] for c in found]

    def test_word_inside_another_title_is_refused(self):
        info = film("Opus", year=2025, composers=["Danny Bensi"])
        self.assertEqual(self.pick(info, video(
            "Bullets - Danny Bensi [Horizon Opus - Forza Horizon 6 Original Soundtrack]", 200)), [])

    def test_film_needs_its_composer(self):
        info = film("Love Story", year=1970, composers=["Francis Lai"])
        self.assertEqual(self.pick(info, video("Love Story theme", 180),
                                   video("Francis Lai - Theme From Love Story", 180, ident="y")),
                         ["Francis Lai - Theme From Love Story"])

    def test_longer_title_or_side_track_is_refused(self):
        self.assertEqual(self.pick(serie("Revolution", year=2012),
                                   video("Dinosaur Revolution TV Theme")), [])
        self.assertEqual(self.pick(serie("Dear You", year=2024),
                                   video("Dear You Chinese Movie Theme Song TV")), [])
        info = film("Superman II", year=1980, composers=["Ken Thorne"])
        self.assertEqual(self.pick(info, video(
            "Diner Jukebox (bonus track) (Superman II score, 1980, Ken Thorne)", 120)), [])

    def test_covers_and_sequels_are_refused(self):
        info = serie("Manimal", year=1983)
        self.assertEqual(self.pick(info, video("Manimal theme piano cover TV"),
                                   video("Manimal 2 TV intro")), [])

    def test_backups_are_ordered_by_views(self):
        info = serie("Nash Bridges", year=1996)
        self.assertEqual(self.pick(info, video("Nash Bridges theme", views=5, ident="a"),
                                   video("Nash Bridges intro", views=50, ident="b")),
                         ["Nash Bridges intro", "Nash Bridges theme"])


class Order(unittest.TestCase):
    def test_hand_picked_first_and_outage_is_not_absence(self):
        def get(url, params=None):
            if "ThemerrDB" in url:
                return {"youtube_theme_url": "https://www.youtube.com/watch?v=abc"}
            raise OSError("panne")
        errors = []
        found = list(tm.candidates(film("Interstellar"), get, None, errors))
        self.assertEqual([c["source"] for c in found], ["themerrdb"])
        self.assertEqual(len(errors), 2)

    def test_nothing_sure_means_silence(self):
        errors = []
        self.assertEqual(list(tm.candidates(film("Sans Rien"), lambda u, p=None: None, lambda q: [], errors)), [])
        self.assertEqual(errors, [])


if __name__ == "__main__":
    unittest.main()
