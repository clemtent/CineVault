from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import media_storage
from app.core import library_sources
from app.core.console_management import Management
from app.core.console_source_storage import SourceStorage
from app.core.console_telemetry import Telemetry


class ManagementTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='cv-management-fixture-')
        self.root=Path(self.temp.name)
        self.override=patch.object(library_sources,'CONFIG',self.root/'sources.json')
        self.override.start()

    def tearDown(self):
        self.override.stop();self.temp.cleanup()

    def test_sources_are_persistent_and_removal_keeps_media(self):
        original=self.root/'original';original.mkdir()
        extra=self.root/'extra';extra.mkdir()
        file=extra/'film.mp4';file.write_bytes(b'untouched')
        fake=SimpleNamespace(NETWORK_SHARES=[str(original)])
        state={'BASE':self.root,'_media_roots_state':{'ts':42}}
        with patch.dict(sys.modules,{'app.core.scanner':fake}):
            manager=Management(state);manager.roots()
            item=library_sources.add('movies',str(extra))
            manager.apply()
            self.assertIn(str(extra),fake.NETWORK_SHARES)
            self.assertEqual(state['_media_roots_state']['ts'],0)
            self.assertEqual(library_sources.paths('movies',[str(original)]),[str(original),str(extra)])
            library_sources.remove(item['id']);manager.apply()
            self.assertNotIn(str(extra),fake.NETWORK_SHARES)
        self.assertEqual(file.read_bytes(),b'untouched')

    def test_directory_explorer_distinguishes_indexed_files(self):
        media=self.root/'media';media.mkdir()
        indexed=media/'known.mp4';indexed.write_bytes(b'video')
        (media/'new.mp4').write_bytes(b'new')
        (self.root/'cache').mkdir()
        with sqlite3.connect(self.root/'cache'/'movies.db') as db:
            db.execute('CREATE TABLE movies(file_path TEXT)')
            db.execute('INSERT INTO movies VALUES(?)',(str(indexed),))
        db.close()
        listing=Management({'BASE':self.root}).browse(str(media))
        flags={r['name']:r['indexed'] for r in listing['entries']}
        self.assertTrue(flags['known.mp4']);self.assertFalse(flags['new.mp4'])
        self.assertGreater(listing['space']['total'],0)

    def test_source_cards_receive_storage_and_index_counts_in_background(self):
        media = self.root / 'films'
        database = self.root / 'cache' / 'movies.db'
        database.parent.mkdir()
        conn = sqlite3.connect(database)
        with conn:
            conn.execute('CREATE TABLE movies(file_path TEXT PRIMARY KEY, missing INTEGER)')
            conn.executemany('INSERT INTO movies VALUES(?, ?)', [
                (str(media / 'one.mkv'), 0),
                (str(media / 'suite' / 'two.mkv'), None),
                (str(media / 'not-found.mkv'), 1),
                (str(media.with_name('films-extra') / 'other.mkv'), 0),
            ])
        conn.close()
        entered = threading.Event()
        release = threading.Event()
        closed = threading.Event()

        def measure(path):
            if path != str(media):
                raise FileNotFoundError(path)
            entered.set()
            if not release.wait(5):
                raise RuntimeError('La vérification du test est restée bloquée.')
            return {'total_bytes': 300, 'used_bytes': 200, 'free_bytes': 100, 'latency_ms': 550}

        manager = Management({'BASE': self.root, 'YT_DOWNLOADS': self.root / 'downloads'}, closed)
        scanner = SimpleNamespace(NETWORK_SHARES=[str(media)])
        # Les autres bibliothèques sont masquées : un test précédent peut avoir importé leur
        # module, ce qui ajouterait les vrais dossiers de ce PC aux deux cartes attendues.
        hidden = {'app.core.series_scanner': None, 'music': None}
        with patch.dict(sys.modules, {'app.core.scanner': scanner, **hidden}), \
             patch.object(media_storage, 'volume_usage', side_effect=measure), ThreadPoolExecutor(1) as pool:
            try:
                initial = pool.submit(manager.source_rows)
                self.assertTrue(entered.wait(2))
                self.assertEqual(initial.result(timeout=1)[0]['storage']['status'], 'unknown')
                release.set()
                for _ in range(100):
                    first, second = manager.source_rows()
                    if first['storage']['status'] == 'slow' and second['storage']['status'] == 'offline':
                        break
                    time.sleep(.01)
                self.assertEqual(first['storage']['status'], 'slow')
                self.assertEqual(first['indexed_count'], 2)
                self.assertFalse(first['storage']['timed_out'])
                self.assertEqual(first['storage']['free_bytes'], 100)
                self.assertEqual(second['storage']['status'], 'offline')
                self.assertNotIn('total_bytes', second['storage'])
                self.assertNotIn('indexed_count', second)
            finally:
                release.set()
                closed.set()

    def test_source_cards_keep_previous_sample_when_worker_is_busy(self):
        collector = SourceStorage(self.root, threading.Event())
        path = str(self.root / 'library')
        key = os.path.normcase(path)
        collector._samples[key] = (0, {'status': 'online', 'total_bytes': 100, 'checked_at': 12345})
        with patch.object(media_storage, 'volume_usage', side_effect=media_storage.Busy()):
            collector._refresh({key: path}, [key], frozenset(), False)
        with patch.object(collector.volume_health, 'metadata', return_value={}):
            collector.closed.set()
            storage = collector.enrich([{'path': path, 'kind': 'movies'}])[0]['storage']
        self.assertEqual(storage, {'status': 'online', 'total_bytes': 100, 'checked_at': 12345, 'stale': True})

    def test_request_action_keeps_note_unless_explicitly_changed(self):
        class DB:
            def update_request(self,req_id,**kwargs):
                self.last=kwargs;return {'id':req_id,**kwargs}
        db=DB();manager=Management({'BASE':self.root,'get_user_db':lambda:db})
        manager.request_update({'id':3,'status':'accepted'})
        self.assertIsNone(db.last['admin_note'])
        manager.request_update({'id':3,'status':'refused','note':'Indisponible'})
        self.assertEqual(db.last['admin_note'],'Indisponible')
        with self.assertRaises(ValueError):manager.request_update({'id':3,'status':'invented'})

    def test_offline_root_is_outside_scan_purge_scope(self):
        self.assertFalse(library_sources.under(str(self.root/'offline'/'track.mp3'),[str(self.root/'online')]))
        self.assertTrue(library_sources.under(str(self.root/'online'/'track.mp3'),[str(self.root/'online')]))

    def test_explorer_pages_and_search_do_not_hide_later_files(self):
        media=self.root/'paged';media.mkdir()
        for i in range(503):
            (media/f'film-{i:04d}.mp4').write_bytes(b'')
        manager=Management({'BASE':self.root})
        first=manager.browse(str(media))
        self.assertEqual(len(first['entries']),500)
        self.assertEqual(first['next_offset'],500)
        last=manager.browse(str(media),offset=500)
        self.assertEqual(len(last['entries']),3)
        result=manager.browse(str(media),query='0502')
        self.assertEqual([x['name'] for x in result['entries']],['film-0502.mp4'])

    def test_telemetry_percentiles_and_private_query_redaction(self):
        telemetry=Telemetry()
        telemetry.record('/api/stream?tk=private',503,50)
        telemetry.record('/api/me',200,10)
        first=telemetry.sample();time.sleep(.02)
        second=telemetry.sample()
        self.assertEqual(second['http']['total'],2)
        self.assertEqual(second['http']['errors'],1)
        self.assertEqual(second['http']['p95_ms'],50)
        self.assertNotIn('private',json.dumps(second))
        self.assertTrue(second['processes'])
        self.assertIn('disk_read_bps',second)


if __name__=='__main__':unittest.main(verbosity=2)
