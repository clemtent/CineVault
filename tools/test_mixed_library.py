import re
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from app.core import mixed_library as mixed
from app.core.autopilot import AutoPilot
from app.core.cache import MovieCache
from app.core.scanner import MovieScanner, Scanner, movie_scan_roots
from app.core.series_scanner import SeriesScanner, index_series_group


class MixedLibraryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.root = self.base / "Serie 2"
        self.root.mkdir()
        for field, value in [('app.core.mixed_library.ROOT', str(self.root)),
                             ('app.core.scanner.NETWORK_SHARES', []),
                             ('app.core.series_scanner.SERIES_SHARES', [str(self.root)]),
                             ('app.core.cache._CACHE_DIR', self.base / 'cache')]:
            p = patch(field, value)
            p.start()
            self.addCleanup(p.stop)
        self.cache = MovieCache()
        self.addCleanup(self.cache._conn().close)

    def add(self, rel):
        p = self.root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(b'fixture')
        return str(p)

    def test_mixed_names(self):
        cases = {
            'Show.S02E09.FRENCH.1080p/Show.S02E09.WEB.mkv': ('Show', 0, 2, 9),
            'incoming/Show.2024.S1.E3.mkv': ('Show', 2024, 1, 3),
            'Series/Show/Saison 3/07 - Pilote.mp4': ('Show', 0, 3, 7),
            'Show/Season 2/DVD 1/Ep.02.mkv': ('Show', 0, 2, 2),
            'Orbit/Season 2/Pilote.S02E01.mkv': ('Orbit', 0, 2, 1),
            'Show.S02E04/sample-id.mkv': ('Show', 0, 2, 4),
            'Show - 2x10.mkv': ('Show', 0, 2, 10),
            'Show.S00E01.mkv': ('Show', 0, 0, 1),
            '1923/Season 1/E03.mkv': ('1923', 0, 1, 3),
            'Show/Show - 03.mkv': ('Show', 0, 1, 3),
            'Show/03 - The pilot.mkv': ('Show', 0, 1, 3),
        }
        for path, ep in cases.items():
            with self.subTest(path=path):
                self.assertEqual(mixed.classify(path), ('episode', ep))
        for path in ('Taxi 2.mkv', '2026/Film (2026).mkv', 'Films/Titre.1920x1080.mkv'):
            self.assertEqual(mixed.classify(path), ('movie', None))
        self.assertEqual(mixed.movie_stem('Films/Arrivée (2016)/film.mkv'), 'Arrivée (2016)')
        for path in ('S02E01.mkv', 'Show/Saison 2/sans numero.mkv', 'Show/Samples/Show.S01E01.mkv'):
            self.assertEqual(mixed.classify(path), ('skip', None))

    def test_new_arrivals_cache_and_duplicate_scan(self):
        pilot = AutoPilot(lambda:[str(self.root)], Mock(), Mock(), lambda:False)
        initial = pilot._signature()
        movie = self.add('Un Film (2026).mkv')
        self.assertNotEqual(initial, pilot._signature())
        self.add('Un Film (2026).mkv.part')
        e1 = self.add('My.Show.S02E01.WEB/My.Show.S02E01.WEB.mkv')
        e2 = self.add('My.Show.S02E02.mkv')
        self.assertEqual(movie_scan_roots(), [str(self.root)])
        self.cache.save_tv_show(dict(show_key='::My Show', show_name='My Show', tmdb_id=42, name='Série test'))
        self.cache.save_episode(dict(file_path=e1, show_key='ancienne fiche', season_number=1, episode_number=1))
        self.cache.save_episode(dict(file_path=movie, show_key='faux épisode'))
        db = self.cache._conn()
        db.execute("UPDATE episodes SET added_at=100,watch_status='Vu',watch_position=50")
        db.commit()
        tmdb = Mock()
        tmdb.get_tv_season.return_value = []
        with patch('app.core.scanner.match_movie', return_value=None):
            for _ in range(2):
                self.assertEqual([r['file_path'] for r in Scanner(self.cache, tmdb).scan_all()], [movie])
                groups = self.cache.group_scanned_episodes(SeriesScanner().scan_all())
                self.assertEqual(list(groups), ['::My Show'])
                for key, eps in groups.items():
                    index_series_group(self.cache, tmdb, key, eps)
        self.assertEqual(self.cache.get_movie(movie)['added_at'], 100)
        self.assertTrue(self.cache.get_episode(movie)['missing'])
        ep = self.cache.get_episode(e1)
        self.assertEqual((ep['added_at'], ep['watch_status'], ep['watch_position']), (100, 'Vu', 50))
        self.assertEqual([(e['file_path'],e['season_number'],e['episode_number'])
                          for e in self.cache.get_episodes_for_show('::My Show')], [(e1,2,1),(e2,2,2)])

    def test_other_disks_and_transfer_exclusion(self):
        other = self.base/'Autres séries'
        (other/'Classique').mkdir(parents=True)
        (other/'Classique'/'Pilote.mkv').touch()
        self.assertEqual(SeriesScanner().scan_share(str(other))[0]['show_folder'], 'Classique')
        self.add('Dark.Matter/Dark.Matter.S01E01.mkv')
        self.add('DarkMater.mkv')
        self.add('Autre.S01E01.mkv')
        skip = re.compile(r'dark[ ._-]*mat{1,2}er', re.I).search
        self.assertFalse(MovieScanner().scan_share(str(self.root), excluded=skip))
        self.assertEqual([e['show_name'] for e in SeriesScanner().scan_share(str(self.root), excluded=skip)], ['Autre'])

    def test_automatic_scan_after_each_drop(self):
        tmdb = Mock()
        tmdb.fetch_full_tv_show.return_value = dict(tmdb_id=12, name='Orbit')
        tmdb.get_tv_season.return_value = []
        def scan(kind, force):
            Scanner(self.cache, tmdb).scan_all(force)
            for key, episodes in self.cache.group_scanned_episodes(SeriesScanner().scan_all()).items():
                index_series_group(self.cache, tmdb, key, episodes)
        pilot = AutoPilot(lambda:[str(self.root)], scan, lambda:None, lambda:False, log=lambda line:None)
        pilot._last_deep = time.time()
        drops = ['Film (2026).mkv', 'Orbit.S01E01.mkv', 'Downloads/Orbit.S01E02.WEB/Orbit.S01E02.mkv']
        added, ticks = [], []
        def advance(_):
            ticks.append(1)
            if len(ticks) > 25 or pilot.stats['scans'] == len(drops):
                pilot.stop()
            elif pilot._sig is not None and len(added) == pilot.stats['scans']:
                added.append(self.add(drops[len(added)]))
        pilot._sleep = advance
        with patch('app.core.scanner.match_movie', return_value=None):
            pilot._run()
        self.assertEqual((pilot.stats['scans'],pilot.stats['errors']), (3,0))
        self.assertTrue(self.cache.get_movie(added[0]))
        self.assertEqual([self.cache.get_episode(p)['episode_number'] for p in added[1:]], [1,2])

    @unittest.skipUnless(os.name == 'nt', 'Partage de fichier Windows')
    def test_final_extension_during_copy(self):
        fp = self.root / 'Dernier Film.mkv'
        with fp.open('wb') as output:
            output.write(b'debut')
            output.flush()
            self.assertEqual(MovieScanner().scan_all(), [])
        self.assertEqual([m['file_path'] for m in MovieScanner().scan_all()], [str(fp)])


if __name__ == '__main__':
    unittest.main()
