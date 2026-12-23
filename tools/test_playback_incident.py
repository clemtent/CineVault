"""Régressions sur ports éphémères, processus fictifs et médias synthétiques."""
import ast
from concurrent.futures import ThreadPoolExecutor
import http.client
import gc
import json
import os
from pathlib import Path
import socket
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import psutil
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from app.core import server_instance as instance, segment_process as encoder
from waitress import create_server, wasyncore


def isolated(names, env):
    tree = ast.parse((ROOT/'server.py').read_text(encoding='utf-8-sig'))
    selected = [node for node in tree.body if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name in names]
    for node in selected: node.decorator_list = []
    exec(compile(ast.Module(body=selected, type_ignores=[]), 'server-isolated', 'exec'), env)
    return env


class InstanceTests(unittest.TestCase):
    def test_configured_port_and_invalid_values(self):
        self.assertEqual(instance.configured_port(['server.py'], {}), 5174)
        self.assertEqual(instance.configured_port(['server.py', '7777'], {'PORT':'8888'}), 8888)
        for value in ['0', '-2', '65536', 'abc']:
            with self.assertRaises(ValueError): instance.configured_port(['server.py', value], {})

    def test_waitress_keeps_exclusive_socket_and_serves_after_rejected_second_bind(self):
        listener = instance.reserve_listener(0, '127.0.0.1')
        port = listener.getsockname()[1]
        server = create_server(lambda env, start: (start('200 OK', [('Content-Type','text/plain')]) and [b'alive']),
            sockets=[listener], map={})
        stop = threading.Event()
        def serve():
            while not stop.is_set(): wasyncore.loop(timeout=.01, count=1, map=server._map)
        thread = threading.Thread(target=serve, daemon=True); thread.start()
        try:
            with socket.socket() as other:
                other.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                with self.assertRaises(OSError): other.bind(('127.0.0.1', port))
            if os.name == 'nt':
                self.assertEqual(listener.getsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE), 1)
            client = http.client.HTTPConnection('127.0.0.1', port, timeout=3)
            try:
                client.request('GET', '/')
                self.assertEqual(client.getresponse().read(), b'alive')
            finally: client.close()
        finally:
            stop.set(); thread.join(2); server.close(); server.task_dispatcher.shutdown()

    def test_second_boot_exits_before_imports_or_background_work(self):
        listener = instance.reserve_listener(0, '127.0.0.1')
        try:
            tree = ast.parse((ROOT/'server.py').read_text(encoding='utf-8-sig'))
            gate = next(n for n in tree.body if isinstance(n, ast.If))
            self.assertIn('_startup_listener', ast.unparse(gate))
            self.assertFalse(any(isinstance(n, ast.Import) for n in tree.body[:tree.body.index(gate)]))
            with tempfile.TemporaryDirectory(prefix='cv-instance-test-') as folder:
                bootstrap = Path(folder)/'server.py'
                bootstrap.write_text(ast.unparse(gate)+"\nraise RuntimeError('le démarrage a continué')", encoding='utf-8')
                env={**os.environ, 'PYTHONPATH':str(ROOT), 'PORT':str(listener.getsockname()[1])}
                result = subprocess.run([sys.executable, str(bootstrap)], env=env, capture_output=True,
                    timeout=5, creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
                self.assertEqual(result.returncode, 98)
                self.assertNotIn(b'RuntimeError', result.stderr)
                self.assertTrue((Path(folder)/'logs/server-startup-failure.json').is_file())
        finally: listener.close()

    def test_exclusive_port_can_restart_after_closing_a_real_connection(self):
        listener=instance.reserve_listener(0,'127.0.0.1')
        port=listener.getsockname()[1]
        client=socket.create_connection(('127.0.0.1',port),timeout=2)
        accepted,_=listener.accept()
        accepted.close();self.assertEqual(client.recv(1),b'')
        client.close();listener.close()
        restarted=instance.reserve_listener(port,'127.0.0.1')
        restarted.close()


class EncoderTests(unittest.TestCase):
    def tearDown(self):
        for _ in range(40):
            if not encoder.status()['active']: break
            time.sleep(.05)
        self.assertEqual(encoder.status()['active'],0)

    def command(self, code): return [sys.executable, '-u', '-c', code]

    def test_normal_audio_input_is_complete_and_stderr_is_drained(self):
        body=b'abcd'*50000
        result=encoder.run(self.command("import sys;sys.stderr.write('diagnostic');sys.stdout.buffer.write(sys.stdin.buffer.read())"),
            input_factory=lambda:body, timeout=5, volume='normal')
        self.assertEqual(result.returncode,0)
        self.assertEqual(result.stdout,body)
        self.assertEqual(result.stderr,b'diagnostic')

    def test_blocked_stdin_write_has_a_real_global_deadline(self):
        started=time.monotonic()
        with self.assertRaises(encoder.Unavailable):
            encoder.run(self.command('import time;time.sleep(30)'), timeout=.4,
                input_factory=lambda:b'x'*4*1024*1024,volume='blocked-write')
        self.assertLess(time.monotonic()-started,1.8)

    def test_silent_stdout_and_nonzero_exit_are_distinct(self):
        with self.assertRaises(encoder.Unavailable):
            encoder.run(self.command('import time;time.sleep(30)'), timeout=.2,volume='silent')
        result=encoder.run(self.command("import sys;sys.stderr.write('bad input');sys.exit(2)"), timeout=3,volume='failed')
        self.assertEqual((result.returncode,result.stderr),(2,b'bad input'))

    def test_output_and_error_memory_are_bounded(self):
        with self.assertRaises(encoder.Unavailable):
            encoder.run(self.command("import sys;sys.stdout.buffer.write(b'x'*1000000)"), timeout=3,max_output=32768,volume='too-large')
        result=encoder.run(self.command("import sys;sys.stderr.buffer.write(b'e'*1000000)"), timeout=3,volume='stderr')
        self.assertEqual(len(result.stderr),encoder.MAX_ERROR)

    def test_input_format_failure_allows_plain_command_fallback(self):
        def invalid(): raise ValueError('no frames')
        with self.assertRaises(encoder.InputFailure):
            encoder.run(self.command('import time;time.sleep(30)'),input_factory=invalid,timeout=2,volume='format')

    def test_two_good_conversions_continue_while_a_third_is_stuck(self):
        with ThreadPoolExecutor(3) as pool:
            def blocked():
                with self.assertRaises(encoder.Unavailable):
                    encoder.run(self.command('import time;time.sleep(30)'),timeout=.6,volume='stuck')
            slow=pool.submit(blocked)
            good=[pool.submit(encoder.run,self.command("print('stream')"),timeout=3,volume='healthy') for _ in range(2)]
            self.assertEqual([job.result(4).stdout for job in good],[b'stream\r\n' if os.name=='nt' else b'stream\n']*2)
            slow.result(4)

    def test_deferred_stop_keeps_slot_and_isolates_only_its_volume(self):
        # Même cas Windows qu'un accès NAS dont TerminateProcess attend le noyau.
        alive = threading.Event(); alive.set()
        class Pipe:
            def read(self, n):
                while alive.is_set(): time.sleep(.01)
                return b''
            def close(self): pass
        class Process:
            stdin=None;stdout=Pipe();stderr=Pipe();returncode=None
            def poll(self): return None if alive.is_set() else -9
            def kill(self): pass
            def wait(self, timeout):
                if alive.is_set(): raise subprocess.TimeoutExpired('fake',timeout)
                return -9
        try:
            with patch.object(encoder.subprocess,'Popen',return_value=Process()):
                with self.assertRaises(encoder.Unavailable):encoder.run(['fake'],timeout=.1,volume='bad')
            self.assertEqual(encoder.status()['pending_stop'],1)
            with self.assertRaises(encoder.Unavailable):encoder.run(['must-not-start'],timeout=1,volume='bad')
            self.assertEqual(encoder.run(self.command("print('ok')"),timeout=3,volume='other').returncode,0)
        finally:alive.clear()

    def test_hls_audio_fallback_and_timeout_never_cache_partial_bytes(self):
        from types import SimpleNamespace
        env=dict(Path=Path,segment_process=encoder,media_storage=SimpleNamespace(_volume=lambda _: 'hls'),
            _hls_audio_plan=lambda *_:(['audio'],0,1),_adts_frames=lambda _:[],)
        isolated({'_hls_run_split'},env)
        with patch.object(encoder,'run',side_effect=encoder.InputFailure('frames')):
            self.assertEqual(env['_hls_run_split'](['video'],Path('fake'),0,0),(b'',None,'frames'))
        with patch.object(encoder,'run',side_effect=encoder.Unavailable('deadline')):
            with self.assertRaises(encoder.Unavailable):env['_hls_run_split'](['video'],Path('fake'),0,0)

    def test_optional_prefetch_failure_releases_its_key_and_slot(self):
        env=isolated({'_schedule_hls_prefetch'},dict(threading=threading,
            _hls_build_lock=threading.Lock(),_hls_prefetch_keys=set(),_hls_prefetch_slots=threading.BoundedSemaphore(2)))
        def unavailable(): raise encoder.Unavailable('slow share')
        env['_schedule_hls_prefetch']('test',unavailable)
        deadline=time.monotonic()+2
        while env['_hls_prefetch_keys'] and time.monotonic()<deadline:time.sleep(.01)
        self.assertFalse(env['_hls_prefetch_keys'])
        self.assertTrue(env['_hls_prefetch_slots'].acquire(blocking=False))
        self.assertTrue(env['_hls_prefetch_slots'].acquire(blocking=False))

    def test_many_conversions_do_not_accumulate_pipes_threads_or_windows_handles(self):
        owner=psutil.Process()
        measure=owner.num_handles if os.name=='nt' else owner.num_fds
        gc.collect(); before=measure()
        for _ in range(48):
            self.assertEqual(encoder.run(self.command("print('ok')"),timeout=3,volume='cycles').returncode,0)
        gc.collect()
        self.assertEqual(encoder.status()['active'],0)
        self.assertLessEqual(measure()-before,6)

    def test_converter_unavailable_returns_retryable_http_503(self):
        from flask import Flask, jsonify
        app=Flask('segment-timeout-test')
        env=isolated({'_media_read_busy'},dict(jsonify=jsonify))
        app.register_error_handler(encoder.Unavailable,env['_media_read_busy'])
        @app.get('/')
        def fail(): raise encoder.Unavailable('deadline')
        response=app.test_client().get('/')
        self.assertEqual(response.status_code,503)
        self.assertEqual(response.headers['Retry-After'],'2')
        self.assertEqual(response.json['http'],503)

    @unittest.skipUnless(shutil.which('ffmpeg') and shutil.which('ffprobe'),'FFmpeg et ffprobe requis')
    def test_real_split_audio_mux_is_decodable(self):
        from types import SimpleNamespace
        ffmpeg=shutil.which('ffmpeg')
        with tempfile.TemporaryDirectory(prefix='cv-segment-media-') as folder:
            source=Path(folder)/'fixture.mp4'; target=Path(folder)/'segment.ts'
            subprocess.run([ffmpeg,'-hide_banner','-loglevel','error','-f','lavfi','-i','testsrc2=size=160x90:rate=24',
                '-f','lavfi','-i','sine=frequency=440:sample_rate=48000','-t','3','-c:v','libx264','-preset','ultrafast',
                '-c:a','aac','-threads','2',str(source)],check=True,capture_output=True,timeout=15,
                creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
            audio=[ffmpeg,'-hide_banner','-loglevel','error','-i',str(source),'-vn','-c:a','aac','-f','adts','pipe:1']
            video=[ffmpeg,'-hide_banner','-loglevel','error','-i',str(source),'-f','aac','-i','pipe:0',
                '-map','0:v:0','-map','1:a:0','-c:v','libx264','-preset','ultrafast','-threads','2',
                '-c:a','copy','-t','3','-f','mpegts','pipe:1']
            env=isolated({'_hls_run_split','_adts_frames','_ts_valid'},dict(Path=Path,segment_process=encoder,
                media_storage=SimpleNamespace(_volume=lambda _:'synthetic'),_hls_audio_plan=lambda *_:(audio,0,999)))
            data,code,error=env['_hls_run_split'](video,source,0,0)
            self.assertEqual(code,0,error);self.assertTrue(env['_ts_valid'](data))
            target.write_bytes(data)
            result=subprocess.run([shutil.which('ffprobe'),'-v','error','-show_streams','-of','json',str(target)],
                capture_output=True,check=True,timeout=8,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
            self.assertEqual({s['codec_type'] for s in json.loads(result.stdout)['streams']},{'video','audio'})


if __name__=='__main__':unittest.main(verbosity=2)
