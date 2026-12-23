"""Concurrence réelle et fonctions isolées : aucun import du serveur de production."""
import ast
import collections
from concurrent.futures import ThreadPoolExecutor
import functools
import http.client
import json
import os
from pathlib import Path
import re
import queue
import shutil
import sys
import subprocess
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from flask import Flask, Response, request, send_file

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import media_storage as storage
import media_stream
from app.core import hidden_subprocess as hidden
from app.core.http_capacity import CapacityDispatcher
from waitress import create_server, wasyncore

TREE = ast.parse((ROOT/'server.py').read_text(encoding='utf-8'))


def isolated(names, env, decorators=False):
    if names & {'_stream_ffmpeg', '_hls_build_seg'}:
        suffixes = next(n.value for n in TREE.body if isinstance(n, ast.Assign)
                        and any(isinstance(t, ast.Name) and t.id == '_HW_SUFFIXES' for t in n.targets))
        env['_HW_SUFFIXES'] = ast.literal_eval(suffixes)
    nodes = [n for n in TREE.body if isinstance(n, (ast.FunctionDef, ast.ClassDef)) and n.name in names]
    for node in nodes:
        if isinstance(node, ast.FunctionDef) and not decorators:
            node.decorator_list = []
    exec(compile(ast.Module(body=nodes, type_ignores=[]), '<lecture isolée>', 'exec'), env)
    return env


class ConcurrentPlaybackTests(unittest.TestCase):
    def test_stalled_converter_is_closed_and_releases_its_session(self):
        gate=threading.Event()
        class Pipe:
            def read(self,_):gate.wait(2);return b''
            def close(self):pass
        class Process:
            stdin=stderr=None
            stdout=Pipe()
            returncode=None
            def poll(self):return self.returncode
            def kill(self):self.returncode=-9;gate.set()
            def wait(self,**kw):return self.returncode
        proc=Process();messages=[]
        env=dict(Path=Path,request=request,Response=Response,threading=threading,time=time,re=re,
            subprocess=subprocess,_active_streams={},_stream_claims={},
            _active_streams_lock=threading.Lock(),_SID_RE=re.compile(r'^[A-Za-z0-9_-]{8,64}$'),
            _client_ip=lambda:'127.0.0.1',_ffmpeg_available=lambda:True,
            _STREAM_EXPOSE='X-Stream-Mode',_FIRST_BYTES_TIMEOUT=1,_first_chunk=lambda *_:b'ftyp',
            _spawn_ffmpeg=lambda _:(proc,[],None),_log_ascii=messages.append,media_stream=media_stream,
            _stream_request_opts=lambda *_:dict(t=0,lan=True),
            _stream_plan=lambda *_:dict(cmd=[],mode='transcode',start=0,vid_enc='libx264',
                tonemap=False,kw={},sig=('libx264',False,False),src=(160,90,'h264','yuv420p'),
                hevc_ok=False,av1_ok=False,out_h=90,hdr='',a_idx=None,aud=None))
        isolated({'_SessionBudget','_kill_proc','_register_stream','_unregister_stream',
            '_kill_stream_key','_stream_owner_key','_stream_mode_headers',
            '_stream_ffmpeg','_stream_ffmpeg_response'},env)
        env.update(_software_budget=env['_SessionBudget'](2),
                   _nvenc_budget=env['_SessionBudget'](6),_tonemap_budget=env['_SessionBudget'](2))
        original=media_stream.BoundedPipe
        app=Flask(__name__)
        began=time.monotonic()
        with app.test_request_context('/api/stream?path=fake.mkv'), \
             patch.object(media_stream,'BoundedPipe',side_effect=lambda *a,**kw:original(*a,timeout=.08,**kw)):
            response=env['_stream_ffmpeg'](Path('fake.mkv'))
            try:self.assertEqual(response.get_data(),b'ftyp')
            finally:response.close()
        self.assertLess(time.monotonic()-began,1)
        self.assertFalse(env['_active_streams'])
        self.assertEqual(env['_software_budget'].used,0)
        self.assertEqual(proc.returncode,-9)
        self.assertTrue(any('sans données' in line for line in messages))

    def test_old_slow_seek_cannot_kill_the_newer_stream(self):
        kill = Mock()
        env = isolated({'_kill_stream_key', '_register_stream', '_unregister_stream'},
            dict(subprocess=subprocess, _active_streams={}, _stream_claims={},
                 _active_streams_lock=threading.Lock(), _kill_proc=kill))
        key = '192.0.2.10~web-player|film.mkv'
        older = env['_kill_stream_key'](key)
        newer = env['_kill_stream_key'](key)
        old_proc, new_proc = object(), object()
        self.assertTrue(env['_register_stream'](key, new_proc, newer))
        self.assertFalse(env['_register_stream'](key, old_proc, older))
        kill.assert_called_once_with(old_proc)
        env['_unregister_stream'](key, old_proc)
        self.assertIs(env['_active_streams'][key], new_proc)

    def test_long_gpu_sessions_leave_two_places_for_live_segments(self):
        env = isolated({'_SessionBudget'}, dict(threading=threading, time=time))
        budget = env['_SessionBudget'](6)
        for _ in range(4): self.assertTrue(budget.acquire(.01, reserve=2))
        self.assertFalse(budget.acquire(.01, reserve=2))
        self.assertTrue(budget.try_acquire())
        self.assertTrue(budget.try_acquire())
        self.assertFalse(budget.try_acquire())
        self.assertEqual(budget.snapshot(), {'active': 6, 'limit': 6})
        for _ in range(6): budget.release()
        self.assertEqual(budget.used, 0)
        self.assertEqual(budget.snapshot(), {'active': 0, 'limit': 6})

    def test_console_encoder_report_follows_probes_and_runtime_flags(self):
        env = isolated({'_probe_console_transcoding'}, dict(
            os=os, _nvenc_probe=Mock(return_value=True),
            _hw_video_encoder=Mock(return_value='h264_amf'),
            _hw_hevc_encoder=Mock(return_value='hevc_amf'),
            _hw_av1_encoder=Mock(return_value=''), _tonemap_ok=Mock(return_value=True),
        ))
        report = env['_probe_console_transcoding']
        with patch.object(shutil, 'which', return_value='ffmpeg.exe'), \
             patch.dict(os.environ, {'CV_NO_HWENC': '0', 'CV_NO_TONEMAP': '0'}):
            self.assertEqual(report(), {
                'ffmpeg_path': 'ffmpeg.exe', 'hardware_enabled': True,
                'hardware_encoders': ['h264_amf', 'hevc_amf'],
                'software_verified': True, 'hdr': 'unavailable',
            })
            env['_tonemap_ok'].assert_not_called()
            env['_hw_video_encoder'].return_value = 'h264_nvenc'
            self.assertEqual(report()['hdr'], 'available')
            with patch.dict(os.environ, {'CV_NO_TONEMAP': '1'}):
                self.assertEqual(report()['hdr'], 'disabled')
            with patch.dict(os.environ, {'CV_NO_HWENC': '1'}):
                self.assertFalse(report()['hardware_enabled'])
                self.assertEqual(report()['hardware_encoders'], [])

    def test_segment_waiter_wakes_even_when_a_reserved_waiter_is_first(self):
        env = isolated({'_SessionBudget'}, dict(threading=threading, time=time))
        budget = env['_SessionBudget'](3)
        for _ in range(3): self.assertTrue(budget.try_acquire())
        with ThreadPoolExecutor(2) as pool:
            longer = pool.submit(budget.acquire, 1, 1)
            time.sleep(.03)
            segment = pool.submit(budget.acquire, 1)
            time.sleep(.03)
            budget.release()
            try:
                self.assertTrue(segment.result(.3))
            finally:
                for _ in range(3): budget.release()
                longer.result(2)
                budget.release()

    def test_hls_tone_mapping_obeys_global_budget_and_releases_slots(self):
        env = isolated({'_SessionBudget'}, dict(threading=threading, time=time))
        seen = []
        active = []
        def make(*args, **kwargs):
            seen.append(kwargs['allow_tonemap'])
            active.append(env['_tonemap_budget'].used)
            time.sleep(.03)
            return b'G'*376, 0
        env.update(_hls_build_lock=threading.Lock(), _hls_building=set(),
            _hls_seg_cmd=lambda *_:['h264_nvenc','tone-filter'], _hls_cached=lambda _:False,
            _nvenc_budget=env['_SessionBudget'](6), _software_budget=env['_SessionBudget'](2),
            _tonemap_budget=env['_SessionBudget'](1), _TONEMAP_CORE='tone-filter',
            _hls_make_seg=make, Path=Path)
        isolated({'_hls_build_seg'}, env)
        with tempfile.TemporaryDirectory() as folder, ThreadPoolExecutor(2) as pool:
            sem = threading.Semaphore(4)
            jobs = [pool.submit(env['_hls_build_seg'], Path('film.mkv'), i, None, 'native',
                                False, True, Path(folder)/f'{i}.ts', sem) for i in range(2)]
            self.assertEqual([j.result(3) for j in jobs], [b'G'*376]*2)
            self.assertEqual(seen, [True,True])
            self.assertEqual(active, [1,1])
            self.assertEqual(len(list(Path(folder).glob('*.ts'))), 2)
        self.assertEqual(env['_nvenc_budget'].used, 0)
        self.assertEqual(env['_tonemap_budget'].used, 0)
        self.assertFalse(env['_hls_building'])

    def test_legacy_connections_same_ip_and_same_file_do_not_replace_each_other(self):
        env = isolated({'_stream_owner_key', '_register_stream', '_unregister_stream'},
            dict(request=request, subprocess=subprocess, _client_ip=lambda: '192.0.2.10',
                 _SID_RE=re.compile(r'^[A-Za-z0-9_-]{8,64}$'),
                 _active_streams={}, _active_streams_lock=threading.Lock(), _kill_proc=Mock()))
        app = Flask(__name__)
        keys = []
        for _ in range(3):
            with app.test_request_context('/api/stream?path=same-film.mkv'):
                keys.append(env['_stream_owner_key']()+'|same-film.mkv')
        self.assertEqual(len(set(keys)), 3)
        processes = [object() for _ in keys]
        for key, proc in zip(keys, processes):
            env['_register_stream'](key, proc)
        env['_kill_proc'].assert_not_called()
        self.assertEqual(len(env['_active_streams']), 3)
        env['_unregister_stream'](keys[1], processes[1])
        self.assertEqual(len(env['_active_streams']), 2)
        for _ in range(2):
            with app.test_request_context('/api/stream?sid=valid-session-123'):
                self.assertEqual(env['_stream_owner_key'](), '192.0.2.10~valid-session-123')

    def test_twelve_concurrent_gpu_probes_publish_one_complete_result(self):
        entered, release = threading.Event(), threading.Event()
        def probe(_):
            entered.set()
            self.assertTrue(release.wait(2))
            return True
        env = isolated({'_serialize_encoder_probe', '_hw_video_encoder', '_nvenc_adv_ok'},
            dict(_encoder_probe_lock=threading.RLock(), _hw_enc_cache=None, functools=functools,
                 _nvenc_probe=Mock(side_effect=probe), os=os,
                 _nvenc_adv_cache={}, _NVENC_ADV=['-bf', '3']), decorators=True)
        with patch.dict(os.environ, {'CV_NO_HWENC':'0'}), ThreadPoolExecutor(12) as pool:
            jobs = [pool.submit(env['_hw_video_encoder']) for _ in range(12)]
            self.assertTrue(entered.wait(1))
            time.sleep(.03)
            release.set()
            self.assertEqual([j.result(2) for j in jobs], ['h264_nvenc']*12)
            self.assertEqual(env['_nvenc_probe'].call_count, 1)
            self.assertTrue(all(pool.map(env['_nvenc_adv_ok'], ['h264_nvenc']*12)))
            self.assertEqual(env['_nvenc_probe'].call_count, 2)

    def test_amd_compatibility_uses_amf_constrained_baseline_profile(self):
        env = isolated({'_amf_args'}, {'_video_bitrate': lambda *_: 8})
        args = env['_amf_args']('h264_amf', 720, compat=True)
        self.assertEqual(args[args.index('-profile:v') + 1], 'constrained_baseline')
        self.assertEqual(args[args.index('-bf') + 1], '0')

    def test_hevc_remux_never_needs_an_encoder_or_gpu_session(self):
        unavailable = Mock(side_effect=AssertionError('La copie ne doit pas sonder le GPU'))
        env = isolated({'_stream_plan'}, dict(Path=Path,
            _probe_video_info=lambda _:dict(ok=True, codec='hevc', pix_fmt='yuv420p10le',
                                          width=3840, height=2160, hdr='HDR10'),
            _QUALITY_MAP={'1080p':(1920,1080)}, _pick_audio_idx=lambda *_:None,
            _probe_audio_info=lambda *_:{}, _hw_hevc_encoder=unavailable,
            _hw_video_encoder=unavailable, _hw_av1_encoder=unavailable))
        plan = env['_stream_plan'](Path('film.mkv'),
            dict(compat=False, exact=False, quality='native', audio_req=None,
                 hevc_client=True, av1_client=False, lan=True, t=0))
        self.assertEqual((plan['mode'], plan['vid_enc']), ('remux','copy'))
        self.assertIn('hvc1', plan['cmd'])
        self.assertEqual(plan['out_h'], 2160)
        unavailable.assert_not_called()

    def test_prefetch_burst_is_bounded_and_never_blocks_request(self):
        env = isolated({'_schedule_hls_prefetch'}, dict(threading=threading,
            _hls_build_lock=threading.Lock(), _hls_prefetch_keys=set(),
            _hls_prefetch_slots=threading.BoundedSemaphore(2)))
        gate = threading.Event()
        entered = []
        def work():
            entered.append(1)
            gate.wait(2)
        started = time.monotonic()
        try:
            for index in range(100):
                env['_schedule_hls_prefetch'](index % 10, work)
            self.assertLess(time.monotonic()-started, .5)
            self.assertEqual(len(env['_hls_prefetch_keys']), 2)
            self.assertEqual(len(entered), 2)
        finally:
            gate.set()
        until = time.monotonic()+2
        while env['_hls_prefetch_keys'] and time.monotonic()<until:
            time.sleep(.01)
        self.assertFalse(env['_hls_prefetch_keys'])
        self.assertTrue(env['_hls_prefetch_slots'].acquire(blocking=False))
        self.assertTrue(env['_hls_prefetch_slots'].acquire(blocking=False))

    def test_saturated_prefetch_cannot_claim_a_future_hls_segment(self):
        env = isolated({'_hls_build_seg'}, dict(Path=Path, _hls_build_lock=threading.Lock(),
                       _hls_building=set(), _hls_seg_cmd=Mock(side_effect=AssertionError('préchargement saturé'))))
        budget = threading.BoundedSemaphore(1)
        segment = Path('segment.ts')
        with budget:
            skipped = env['_hls_build_seg'](Path('mire.mkv'), 1, None, 'native', True,
                                            True, segment, budget, prefetch=True)
            self.assertEqual(skipped, b'')
            self.assertNotIn(segment, env['_hls_building'])
        env['_hls_seg_cmd'].assert_not_called()
        env['_hls_building'].add(segment)
        self.assertIsNone(env['_hls_build_seg'](Path('mire.mkv'), 1, None, 'native', True, True, segment, budget))


class RealTransportTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('ffmpeg') and shutil.which('ffprobe'), 'ffmpeg/ffprobe requis')
    def test_four_ffmpeg_streams_and_music_over_real_waitress(self):
        env = dict(Path=Path, request=request, Response=Response, threading=threading,
            media_stream=media_stream, re=re,
            time=time, queue=queue, subprocess=hidden, _collections=collections,
            _active_streams={}, _stream_claims={}, _active_streams_lock=threading.Lock(),
            _SID_RE=re.compile(r'^[A-Za-z0-9_-]{8,64}$'), _client_ip=lambda:'127.0.0.1',
            _ffmpeg_available=lambda:True, _FIRST_BYTES_TIMEOUT=5, _STREAM_EXPOSE='X-Stream-Mode',
            _log_ascii=lambda _:None, _read1=lambda _:True)
        isolated({'_SessionBudget', '_kill_proc', '_register_stream', '_unregister_stream',
            '_kill_stream_key', '_stream_owner_key', '_stream_mode_headers', '_spawn_ffmpeg',
            '_first_chunk', '_stream_ffmpeg', '_stream_ffmpeg_response'}, env)
        # Mire synthétique et son : aucun fichier de la bibliothèque n'est ouvert.
        def plan(fp, opts, **kw):
            return dict(cmd=['ffmpeg','-hide_banner','-loglevel','error','-nostdin','-re',
                '-f','lavfi','-i','testsrc2=size=160x90:rate=24','-t','3',
                '-c:v','libx264','-threads','1','-preset','ultrafast','-g','24',
                '-movflags','frag_keyframe+empty_moov+default_base_moof','-f','mp4','pipe:1'],
                mode='transcode', start=0, vid_enc='libx264', tonemap=False, kw={},
                sig=('libx264',False,False), src=(160,90,'h264','yuv420p'),
                hevc_ok=False,av1_ok=False,out_h=90,hdr='',a_idx=None,aud=None)
        env.update(_stream_plan=plan, _nvenc_budget=env['_SessionBudget'](6),
            # Quatre petits encodeurs de mire ; production garde son plafond de deux.
            _software_budget=env['_SessionBudget'](4),
            _tonemap_budget=env['_SessionBudget'](2),
            _stream_request_opts=lambda *_:dict(t=0,lan=True))
        dispatcher = CapacityDispatcher(interactive=2, playback=6, events=1, work=1,
                                        metadata=1, artwork=1, preparation=2, segments=2)
        with tempfile.TemporaryDirectory() as folder:
            audio = Path(folder)/'musique.wav'
            hidden.run(['ffmpeg','-v','error','-f','lavfi','-i','sine=frequency=440:duration=1',
                        '-c:a','pcm_s16le',str(audio)], check=True, capture_output=True, timeout=5)
            app = Flask(__name__)
            @app.get('/api/stream')
            def video():
                return env['_stream_ffmpeg'](Path('film-'+request.args.get('film','a')+'.mkv'))
            @app.get('/api/music/stream/fixture')
            def music(): return send_file(audio, conditional=True)
            @app.get('/api/stream/check')
            def check(): return {'ok':True}
            server = create_server(app, host='127.0.0.1', port=0, _dispatcher=dispatcher,
                channel_request_lookahead=1, outbuf_high_watermark=16384)
            thread = threading.Thread(target=server.run, daemon=True)
            thread.start()
            ready = threading.Barrier(5)
            def read_video(index):
                con = http.client.HTTPConnection('127.0.0.1', server.effective_port, timeout=8)
                try:
                    # Deux mêmes films derrière la même IP, plus deux autres titres.
                    film = 'a' if index < 2 else str(index)
                    con.request('GET', '/api/stream?film='+film)
                    response = con.getresponse()
                    self.assertEqual(response.status, 200)
                    first = response.read(1024)
                    ready.wait(5)
                    data = first+response.read()
                    target = Path(folder)/f'client-{index}.mp4'
                    target.write_bytes(data)
                    probe = hidden.run(['ffprobe','-v','error','-show_entries',
                        'format=duration','-of','json',str(target)], capture_output=True,
                        text=True, encoding='utf-8', timeout=5, check=True)
                    duration = float(json.loads(probe.stdout)['format']['duration'])
                    self.assertGreaterEqual(duration, 2.9)
                    return len(data)
                finally: con.close()
            try:
                with ThreadPoolExecutor(4) as pool:
                    jobs = [pool.submit(read_video, i) for i in range(4)]
                    ready.wait(6)
                    self.assertEqual(len(env['_active_streams']), 4)
                    started = time.monotonic()
                    for _ in range(4):
                        con = http.client.HTTPConnection('127.0.0.1', server.effective_port, timeout=3)
                        con.request('GET','/api/music/stream/fixture',headers={'Range':'bytes=0-1023'})
                        result = con.getresponse()
                        self.assertEqual(result.status, 206)
                        self.assertEqual(result.read(), audio.read_bytes()[:1024])
                        con.close()
                        con = http.client.HTTPConnection('127.0.0.1', server.effective_port, timeout=3)
                        con.request('GET','/api/stream/check')
                        result = con.getresponse()
                        self.assertEqual(result.status, 200)
                        result.read(); con.close()
                    elapsed = time.monotonic()-started
                    self.assertLess(elapsed, 2)
                    sizes = [job.result(8) for job in jobs]
                    self.assertTrue(all(size > 10000 for size in sizes))
                    print(f'4 vidéos ffmpeg complètes + 4 musiques Range + 4 préparations : {elapsed:.3f} s pour les requêtes courtes')
                self.assertFalse(env['_active_streams'])
                self.assertFalse(env['_stream_claims'])
                self.assertEqual(env['_software_budget'].used, 0)
            finally:
                for process in list(env['_active_streams'].values()): env['_kill_proc'](process)
                wasyncore.close_all(map=server._map)
                dispatcher.shutdown(timeout=2)


class StorageIsolationTests(unittest.TestCase):
    def test_request_priority_is_cleared_after_error_and_before_other_user_requests(self):
        from flask import g
        env = isolated({'_access_log_start', '_storage_priority_end'},
            dict(media_storage=storage, request=request, g=g, time=time, _ACCESS_LOG=False, _user_db=None))
        app = Flask(__name__)
        app.before_request(env['_access_log_start'])
        app.teardown_request(env['_storage_priority_end'])
        @app.get('/api/music/stream/ok')
        def music(): return {'priority':storage._playback_priority.get()}
        @app.get('/api/stream/check')
        def error(): return {'priority':storage._playback_priority.get()}, 503
        @app.get('/api/me')
        def other(): return {'priority':storage._playback_priority.get()}
        client = app.test_client()
        self.assertTrue(client.get('/api/music/stream/ok').json['priority'])
        self.assertFalse(storage._playback_priority.get())
        self.assertTrue(client.get('/api/stream/check').json['priority'])
        self.assertFalse(storage._playback_priority.get())
        self.assertFalse(client.get('/api/me').json['priority'])

    def test_concurrent_real_storage_checks_keep_each_process_output(self):
        with tempfile.TemporaryDirectory() as folder:
            files = [Path(folder)/f'film-{i}.mp4' for i in range(8)]
            for index, file in enumerate(files): file.write_bytes(b'contenu'*(index+1))
            def stat(file):
                storage.set_playback_priority(True)
                try: return storage.stat(file).st_size
                finally: storage.set_playback_priority(False)
            with ThreadPoolExecutor(8) as pool:
                self.assertEqual(list(pool.map(stat, files)), [7*(i+1) for i in range(8)])
        self.assertEqual(storage.status()['active'], 0)

    def tearDown(self):
        storage.set_playback_priority(False)
        storage._reap()
        with storage._lock:
            self.assertFalse(storage._reservations)
            storage._cache.clear()
            storage._cooldown.clear()

    def test_four_stuck_background_volumes_leave_playback_capacity(self):
        children = []
        real_popen = storage.subprocess.Popen
        class PendingKill:
            stdin = stdout = None
            returncode = None
            def poll(self): return self.returncode
            def communicate(self, *args, **kwargs):
                time.sleep(.06)
                raise storage.subprocess.TimeoutExpired('stockage fictif', .06)
            def kill(self): pass  # Windows n'a pas encore achevé l'I/O noyau.
            def wait(self, **kwargs):
                raise storage.subprocess.TimeoutExpired('stockage fictif', .01)
        def popen(command, **kwargs):
            if threading.current_thread().name.startswith('slow-volume'):
                child = PendingKill()
                children.append(child)
                return child
            return real_popen(command, **kwargs)
        def slow(i):
            try: storage._call('stat', fr'\\slow-{i}\films\video.mkv', timeout=.06)
            except storage.Unavailable: return True
        try:
            with patch.object(storage.subprocess, 'Popen', side_effect=popen):
                with ThreadPoolExecutor(4, thread_name_prefix='slow-volume') as pool:
                    self.assertTrue(all(pool.map(slow, range(4))))
                self.assertEqual(storage.status()['quarantined'], 4)
                with tempfile.TemporaryDirectory() as folder:
                    target = Path(folder)/'son.mp3'
                    target.write_bytes(b'musique fictive conservee')
                    storage.set_playback_priority(True)
                    self.assertEqual(storage.stat(target).st_size, target.stat().st_size)
                    self.assertEqual(target.read_bytes(), b'musique fictive conservee')
                # Les délais dépassés restent comptés ; aucun enfant supplémentaire.
                with self.assertRaises(storage.Unavailable):
                    storage._run('stat', r'\\slow-0\films\autre.mkv', .05)
                self.assertEqual(len(children), 4)
        finally:
            for child in children: child.returncode = -9
            storage._reap()

    def test_one_volume_never_occupies_all_ordinary_slots(self):
        one = storage._admit(r'\\nas\films\un.mkv')
        two = storage._admit(r'\\NAS\FILMS\deux.mkv')
        other = None
        priority = None
        try:
            with self.assertRaises(storage.Busy):
                storage._admit(r'\\nas\films\trois.mkv')
            storage.set_playback_priority(True)
            priority = storage._admit(r'\\nas\films\lecture.mkv')
            storage.set_playback_priority(False)
            other = storage._admit(r'\\nas\series\episode.mkv')
            self.assertEqual(storage.status()['volumes_busy'], 2)
        finally:
            for ticket in (one, two, other, priority):
                if ticket is not None: storage._release_ticket(ticket)


if __name__ == '__main__':
    unittest.main(verbosity=2)
