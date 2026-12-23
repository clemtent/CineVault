"""Stockage lent simulé, processus réels et garde de chemins isolée par AST.

Aucun import du serveur, aucun accès aux partages de la médiathèque.
"""
import ast
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import media_storage as storage


def functions(names, env):
    tree = ast.parse((ROOT/'server.py').read_text(encoding='utf-8'))
    nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
    for node in nodes:
        node.decorator_list = []
    exec(compile(ast.Module(body=nodes,type_ignores=[]),'<serveur isolé>','exec'),env)


class StorageTests(unittest.TestCase):
    def setUp(self):
        storage._reap()
        with storage._lock:
            storage._cache.clear()
            storage._cooldown.clear()

    def test_real_worker_reads_only_metadata_and_keeps_media_intact(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'Film.mp4';path.write_bytes(b'contenu conserve')
            (Path(folder)/'Film.fr.srt').write_text('Sous-titres',encoding='utf-8')
            sub=Path(folder)/'Subs';sub.mkdir();(sub/'Film.en.vtt').write_text('WEBVTT',encoding='utf-8')
            self.assertEqual(storage.stat(path).st_size,len(b'contenu conserve'))
            self.assertTrue(storage.exists(path));self.assertTrue(storage.readable(path))
            self.assertEqual(storage.realpath(path),os.path.realpath(path))
            self.assertEqual(len(storage.subtitle_files(path)),2)
            self.assertEqual(path.read_bytes(),b'contenu conserve')
            self.assertFalse(storage.exists(Path(folder)/'absent.mp4'))

    def test_volume_usage_reads_capacity_without_listing_contents(self):
        with tempfile.TemporaryDirectory() as folder:
            movie = Path(folder) / 'film.mkv'
            movie.write_bytes(b'video')
            sample = storage.volume_usage(folder)
            self.assertEqual(sample['total_bytes'], shutil.disk_usage(folder).total)
            self.assertGreaterEqual(sample['free_bytes'], 0)
            self.assertGreaterEqual(sample['latency_ms'], 0)
            with self.assertRaises(NotADirectoryError):
                storage.volume_usage(movie)

    def test_volume_probe_timeout_does_not_put_playback_on_cooldown(self):
        share = r'\\slow\media'
        popen = subprocess.Popen

        def sleeping(_command, **kwargs):
            return popen([sys.executable, '-c', 'import time;time.sleep(30)'], **kwargs)

        with patch.object(storage, '_TIMEOUT', .12), patch.object(storage.subprocess, 'Popen', side_effect=sleeping):
            with self.assertRaises(storage.ProbeTimeout):
                storage.volume_usage(share)
        self.assertEqual(storage.status()['cooldown_shares'], 0)

    def test_40_simultaneous_requests_share_one_lookup_and_then_use_cache(self):
        gate=threading.Event();entered=threading.Event()
        def run(*args):entered.set();gate.wait(1);return 'resolved'
        runner=Mock(side_effect=run)
        with patch.object(storage,'_run',runner),ThreadPoolExecutor(max_workers=40) as pool:
            jobs=[pool.submit(storage.realpath,'same-file') for _ in range(40)]
            self.assertTrue(entered.wait(1));time.sleep(.05);gate.set()
            self.assertEqual([job.result(2) for job in jobs],['resolved']*40)
            for _ in range(100):self.assertEqual(storage.realpath('same-file'),'resolved')
        self.assertEqual(runner.call_count,1)

    def test_real_stuck_process_is_killed_and_retry_is_immediate(self):
        real_popen=subprocess.Popen;children=[]
        def sleeping(_command,**kwargs):
            child=real_popen([sys.executable,'-c','import time;time.sleep(30)'],**kwargs);children.append(child);return child
        started=time.monotonic()
        with patch.object(storage.subprocess,'Popen',side_effect=sleeping):
            with self.assertRaises(storage.Unavailable):storage._call('stat',r'\\slow\media\one.mkv',timeout=.12)
            elapsed=time.monotonic()-started
            retry=time.monotonic()
            with self.assertRaises(storage.Unavailable):storage._call('stat',r'\\slow\media\two.mkv',timeout=.12)
            self.assertLess(time.monotonic()-retry,.05)
        self.assertLess(elapsed,1.)
        self.assertEqual(len(children),1)
        self.assertIsNotNone(children[0].poll())

    def test_32_requests_cannot_spawn_more_than_four_stuck_workers(self):
        real_popen=subprocess.Popen;children=[];peaks=[];lock=threading.Lock()
        def sleeping(_command,**kwargs):
            child=real_popen([sys.executable,'-c','import time;time.sleep(30)'],**kwargs)
            with lock:
                children.append(child);peaks.append(sum(p.poll() is None for p in children))
            return child
        def lookup(index):
            try:storage._call('stat',fr'\\slow{index}\media\file.mkv',timeout=.15)
            except storage.Unavailable:return True
            return False
        started=time.monotonic()
        with patch.object(storage.subprocess,'Popen',side_effect=sleeping),ThreadPoolExecutor(max_workers=32) as pool:
            self.assertTrue(all(pool.map(lookup,range(32))))
        self.assertLessEqual(max(peaks),4)
        self.assertLess(time.monotonic()-started,1.2)
        self.assertTrue(all(child.poll() is not None for child in children))

    def test_storage_error_is_a_retryable_503_with_stream_check_contract(self):
        from flask import Flask,jsonify
        env={'jsonify':jsonify}
        functions({'_media_storage_busy'},env)
        app=Flask(__name__)
        app.register_error_handler(storage.Unavailable,env['_media_storage_busy'])
        @app.route('/slow')
        def slow():raise storage.Unavailable()
        @app.route('/health')
        def health():return jsonify(ok=True)
        with app.test_client() as client:
            response=client.get('/slow')
            self.assertEqual(response.status_code,503)
            self.assertEqual(response.headers['Retry-After'],'3')
            self.assertEqual(response.json['status'],'storage_busy')
            self.assertFalse(response.json['direct']);self.assertEqual(response.json['http'],503)
            self.assertEqual(client.get('/health').status_code,200)

    def test_path_guard_retains_symlink_and_traversal_protection(self):
        resolved={r'Z:\Movies':r'\\nas\Films',r'Z:\Movies\film.mp4':r'\\nas\Films\film.mp4'}
        resolver=Mock(side_effect=lambda p:resolved.get(next((k for k in resolved if os.path.normcase(k)==os.path.normcase(p)),None),p))
        env={'os':os,'re':re,'media_storage':SimpleNamespace(realpath=resolver,Unavailable=storage.Unavailable),
             '_DOT_SEG_RE':re.compile(r'^[.\s]+$'),'_DRIVE_ABS_RE':re.compile(r'^[A-Za-z]:\\'),
             '_media_exts':lambda _:frozenset({'.mp4'}),'_path_in_library':lambda _:False,
             '_media_roots':lambda:dict(roots=(os.path.normcase(r'Z:\Movies'),),files=set(),base=os.path.normcase(r'C:\App'),internal=())}
        functions({'_norm_media_root','_under_roots','_allowed_media_path_uncached'},env)
        guard=env['_allowed_media_path_uncached']
        self.assertEqual(guard(r'Z:\Movies\film.mp4','video'),os.path.normcase(r'\\nas\Films\film.mp4'))
        resolved[r'Z:\Movies\film.mp4']=r'C:\Windows\secret.mp4'
        self.assertIsNone(guard(r'Z:\Movies\film.mp4','video'))
        calls=resolver.call_count
        for raw in [r'Z:\Movies\..\secret.mp4',r'Z:\Movies\film.mp4:secret',r'\\?\Z:\Movies\film.mp4',r'C:\Windows\secret.mp4']:
            self.assertIsNone(guard(raw,'video'))
        self.assertEqual(resolver.call_count,calls)
        resolver.side_effect=storage.Unavailable()
        with self.assertRaises(storage.Unavailable):guard(r'Z:\Movies\film.mp4','video')

    def test_first_roots_lock_has_a_deadline_and_existing_snapshot_is_immediate(self):
        lock=threading.Lock();lock.acquire();state={'roots':(),'ts':0}
        env={'_media_roots_lock':lock,'_media_roots_state':state,'_MEDIA_ROOTS_TTL':600,'media_storage':storage,'time':time,'_build_media_roots':Mock()}
        functions({'_media_roots'},env)
        started=time.monotonic()
        with self.assertRaises(storage.Unavailable):env['_media_roots']()
        self.assertLess(time.monotonic()-started,.5)
        state['roots']=('known',)
        started=time.monotonic();self.assertIs(env['_media_roots'](),state)
        self.assertLess(time.monotonic()-started,.05)
        lock.release()

    def test_authenticated_preparation_gets_priority_before_slow_storage(self):
        from flask import Flask,jsonify,request
        priority=Mock(return_value=True)

        def resolve(*_args):
            priority.assert_called_once()
            raise storage.Unavailable()

        denied=[None]
        env={'request':request,'jsonify':jsonify,'_MEDIA_PATH_ROUTES':{'/api/stream/check':{'path':'video'}},
             '_MEDIA_AUTH_EXACT':set(),'_MEDIA_AUTH_PREFIXES':(),
             '_media_auth_denied':lambda:denied[0],'_allowed_media_path':resolve}
        functions({'_media_access_guard'},env)
        app=Flask(__name__)
        with patch('app.core.restart_gate.gate.playback', priority):
            with app.test_request_context('/api/stream/check?path=film.mp4'):
                with self.assertRaises(storage.Unavailable):env['_media_access_guard']()
            self.assertEqual(priority.call_count,1)
            denied[0]=('refus',401)
            with app.test_request_context('/api/stream/check?path=film.mp4'):
                self.assertEqual(env['_media_access_guard']()[1],401)
            self.assertEqual(priority.call_count,1)


if __name__=='__main__':
    unittest.main(verbosity=2)
