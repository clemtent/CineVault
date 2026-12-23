"""Séries mal reconnues : préfixe de disque, fiche posée à la main, clé d'un dossier."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from app.core.cache import MovieCache
from app.core.matcher import parse_show_name
from app.core.series_scanner import SeriesScanner, _parse_season, index_series_group


class ShowNameTests(unittest.TestCase):
    def test_drive_prefix_is_not_part_of_the_title(self):
        release = "Carrie.2026.S01.MULTi.1080p.AMZN.WEB.AV1-BYOR"
        for key in ("F:::" + release, "::" + release, release):
            parsed = parse_show_name(key)
            self.assertEqual((parsed["title"], parsed["year"]), ("Carrie", 2026), key)


class SeasonFolderTests(unittest.TestCase):
    def test_a_year_after_a_plural_word_is_not_a_season(self):
        for name, season in (("Les Ameriques.1991.S01 x265", 1), ("Les Explorateurs.1996", None),
                             ("Saison 2", 2), ("Season_03", 3), ("Seasons 4", 4), ("BuffyS05", 5), ("S06", 6)):
            self.assertEqual(_parse_season(name), season, name)


class IndexedFolderTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name)
        self.root = base / "shows"
        self.first = self.root / "Retrospective" / "Retrospective.S01E01.mkv"
        self.first.parent.mkdir(parents=True)
        self.first.write_bytes(b"fixture")
        for option, value in (("app.core.cache._CACHE_DIR", base / "cache"),
                              ("app.core.series_scanner.SERIES_SHARES", [str(self.root)])):
            setting = patch(option, value)
            setting.start()
            self.addCleanup(setting.stop)
        self.cache = MovieCache()
        self.db = self.cache._conn()
        self.addCleanup(self.db.close)
        self.tmdb = Mock()
        self.tmdb.fetch_full_tv_show.return_value = None
        self.tmdb._get.return_value = {}
        self.scan()
        # Ancienne clé sans préfixe et fiche illustrée à la main.
        with self.db:
            self.db.execute("UPDATE episodes SET show_key='::Retrospective'")
            self.db.execute("UPDATE tv_shows SET show_key='::Retrospective',name='Rétrospective',"
                            "poster_path='/affiche.jpg'")

    def scan(self, force=False):
        episodes = SeriesScanner().scan_all()
        for key, group in self.cache.group_scanned_episodes(episodes).items():
            index_series_group(self.cache, self.tmdb, key, group, force)

    def rows(self, table):
        return [r[0] for r in self.db.execute(f"SELECT show_key FROM {table} ORDER BY 1")]

    def test_new_episode_stays_with_the_folder_and_sheet_is_kept(self):
        (self.first.parent / "Retrospective.S01E02.mkv").write_bytes(b"fixture")
        for force in (False, True):
            self.scan(force)
            self.assertEqual(self.rows("tv_shows"), ["::Retrospective"])
            self.assertEqual(self.rows("episodes"), ["::Retrospective"] * 2)
            sheet = self.cache.get_tv_show("::Retrospective")
            self.assertEqual((sheet["name"], sheet["poster_path"]), ("Rétrospective", "/affiche.jpg"))

    def test_one_folder_holding_two_series_stays_split(self):
        folder = self.first.parent
        for name in ("Homme/Homme.S01E01.mkv", "Espace/Espace.S01E01.mkv"):
            (folder / name).parent.mkdir()
            (folder / name).write_bytes(b"fixture")
        self.scan()
        for part in ("Homme", "Espace"):
            with self.db:
                self.db.execute("UPDATE episodes SET show_key=? WHERE filename=?", ("::" + part, part + ".S01E01.mkv"))
            self.cache.save_tv_show({"show_key": "::" + part, "show_name": part, "tmdb_id": 7})
        (folder / "Espace" / "Espace.S01E02.mkv").write_bytes(b"fixture")
        self.scan()
        found = dict(self.db.execute("SELECT filename,show_key FROM episodes"))
        self.assertEqual(found["Espace.S01E02.mkv"], "::Espace")
        self.assertEqual(found["Homme.S01E01.mkv"], "::Homme")


if __name__ == "__main__":
    unittest.main()
