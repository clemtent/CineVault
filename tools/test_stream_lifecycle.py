"""Lectures, coupures et I/O bloquées : fichiers temporaires, jamais le serveur réel."""
import ast
import gc
from concurrent.futures import ThreadPoolExecutor
import http.client
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from flask import Flask, g, request, send_file
from waitress import create_server, wasyncore
import psutil

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import media_stream as stream
import media_storage as storage
from app.core.http_capacity import CapacityDispatcher


class FileTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='cv-reader-test-')
        self.path = Path(self.temp.name)/'musique.bin'
        self.body = bytes(range(256))*8192
        self.path.write_bytes(self.body)
        self.app = Flask(__name__)
        @self.app.get('/file')
        def media(): return stream.send_file(self.path, mimetype='application/octet-stream')

    def tearDown(self):
        self.assertEqual(stream.status()['active'], 0)
        self.temp.cleanup()

    def get(self, headers=None, method='GET'):
        response = self.app.test_client().open('/file', headers=headers, method=method)
        try: return response.status_code, dict(response.headers), response.get_data()
        finally: response.close()

    def test_full_file_and_all_range_forms_preserve_exact_bytes(self):
        code, headers, body = self.get()
        self.assertEqual((code, body), (200, self.body))
        self.assertEqual(headers['Accept-Ranges'],'bytes')
        for value, expected in [('bytes=0-1', self.body[:2]),
            ('bytes=65530-65549', self.body[65530:65550]),
            ('bytes=-25', self.body[-25:]), ('bytes=2097100-', self.body[2097100:])]:
            code, headers, body = self.get({'Range':value})
            self.assertEqual((code, body), (206, expected))
            self.assertEqual(int(headers['Content-Length']), len(expected))
            self.assertTrue(headers['Content-Range'].startswith('bytes '))
        self.assertEqual(self.get({'Range':'bytes=9999999-'})[0], 416)

    def test_head_and_not_modified_never_open_a_reader_process(self):
        with patch.object(stream.subprocess, 'Popen') as launch:
            status, headers, body = self.get(method='HEAD')
            self.assertEqual((status, body), (200,b''))
            self.assertEqual(int(headers['Content-Length']), len(self.body))
            self.assertEqual(headers['Accept-Ranges'],'bytes')
            self.assertEqual(self.get({'If-None-Match':headers['ETag']})[0], 304)
            self.assertEqual(self.get({'If-Modified-Since':headers['Last-Modified']})[0], 304)
            launch.assert_not_called()

    def test_if_range_honors_current_and_stale_etag(self):
        _, headers, _ = self.get(method='HEAD')
        self.assertEqual(self.get({'Range':'bytes=0-15','If-Range':headers['ETag']})[2], self.body[:16])
        self.assertEqual(self.get({'Range':'bytes=0-15','If-Range':'"stale"'})[2], self.body)

    def test_media_file_is_never_opened_in_http_process(self):
        import builtins
        real_open = builtins.open
        def checked(path, *args, **kwargs):
            if os.fspath(path) == str(self.path):
                raise AssertionError('Ouverture du média dans le parent HTTP')
            return real_open(path, *args, **kwargs)
        with patch('builtins.open', side_effect=checked):
            self.assertEqual(self.get({'Range':'bytes=0-2047'})[2], self.body[:2048])

    def test_reader_timeout_kills_own_child_and_next_file_still_plays(self):
        original_popen = stream.subprocess.Popen
        original_pipe = stream.BoundedPipe
        children = []
        def sleeping(*args, **kwargs):
            child = original_popen([sys.executable,'-c','import time;time.sleep(30)'], **kwargs)
            children.append(child)
            return child
        file = stream.MediaFile(self.path, len(self.body))
        started = time.monotonic()
        with patch.object(stream.subprocess, 'Popen', side_effect=sleeping), \
             patch.object(stream, 'BoundedPipe', side_effect=lambda *a, **kw: original_pipe(*a, timeout=.1, **kw)):
            try:
                with self.assertRaises(stream.ReadUnavailable): file.read(1024)
            finally: file.close()
        self.assertLess(time.monotonic()-started, 1)
        self.assertTrue(all(child.poll() is not None for child in children))
        self.assertEqual(self.get({'Range':'bytes=0-1023'})[2], self.body[:1024])

    def test_disconnect_closes_reader_and_releases_capacity(self):
        file = stream.MediaFile(self.path, len(self.body), disconnected=lambda:True)
        try:
            with self.assertRaises(stream.ReadUnavailable): file.read(8192)
        finally: file.close()

    def test_first_read_timeout_is_an_http_error_before_sending_a_false_200(self):
        self.app.register_error_handler(stream.ReadUnavailable,
            lambda error: ({'status':'storage_busy'},503))
        popen, pipe = stream.subprocess.Popen, stream.BoundedPipe
        def sleeping(*args,**kwargs):
            return popen([sys.executable,'-c','import time;time.sleep(30)'],**kwargs)
        with patch.object(stream.subprocess,'Popen',side_effect=sleeping), \
             patch.object(stream,'BoundedPipe',side_effect=lambda *a,**kw:pipe(*a,timeout=.05,**kw)):
            self.assertEqual(self.get()[0],503)

    def test_pending_windows_kill_is_counted_and_other_volume_can_play(self):
        gate = threading.Event()
        class Blocked:
            def read(self, _): gate.wait(3); return b''
            def close(self): pass
        class Pending:
            stdin, stdout = io.BytesIO(), Blocked()
            returncode = None
            def poll(self): return self.returncode
            def kill(self): pass
            def wait(self, **kwargs): raise stream.subprocess.TimeoutExpired('fictif',.2)
        pending = Pending()
        file = stream.MediaFile(r'\\stuck\films\film.mp4', 4096)
        original_pipe = stream.BoundedPipe
        try:
            with patch.object(stream.subprocess,'Popen',return_value=pending), \
                 patch.object(stream,'BoundedPipe',side_effect=lambda *a,**kw:original_pipe(*a,timeout=.05,**kw)):
                with self.assertRaises(stream.ReadUnavailable): file.read(1024)
            self.assertEqual(stream.status()['pending_stop'], 1)
            second = stream.MediaFile(r'\\stuck\films\autre.mp4',4096)
            try:
                with self.assertRaises(stream.ReadUnavailable): second.read(1024)
            finally: second.close()
            self.assertEqual(self.get({'Range':'bytes=0-1023'})[2], self.body[:1024])
        finally:
            pending.returncode = -9
            gate.set()
            file.close()
            stream._reap()


class PipeTests(unittest.TestCase):
    def test_blocked_read_has_deadline_without_blocking_parent(self):
        gate = threading.Event()
        class Source:
            def read(self, _): gate.wait(2); return b''
        pipe = stream.BoundedPipe(Source(), timeout=.08)
        started = time.monotonic()
        try:
            with self.assertRaises(stream.ReadUnavailable): pipe.next()
            self.assertLess(time.monotonic()-started, .4)
        finally:
            gate.set(); pipe.close()

    def test_backpressure_keeps_only_two_blocks_queued_and_close_stops_pump(self):
        calls = []
        class Source:
            def read(self, _): calls.append(1); return b'a'*stream.BLOCK
        pipe = stream.BoundedPipe(Source())
        time.sleep(.04)
        self.assertEqual(pipe.messages.qsize(), 2)
        self.assertLessEqual(len(calls), 3)
        pipe.close()
        self.assertFalse(pipe.thread.is_alive())


class RealNetworkTests(unittest.TestCase):
    def test_blocked_file_does_not_run_in_waitress_network_loop(self):
        gate, blocked = threading.Event(), threading.Event()
        readers = []
        class SlowFile(io.BytesIO):
            def read(self, count=-1):
                readers.append(threading.current_thread().name)
                if self.tell() > 0:
                    blocked.set(); gate.wait(3)
                return super().read(count)
        tree = ast.parse((ROOT/'server.py').read_text(encoding='utf-8'))
        node = next(n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=='_access_log_start')
        node.decorator_list=[]
        env=dict(media_storage=storage,request=request,g=g,time=time,_ACCESS_LOG=False)
        exec(compile(ast.Module(body=[node],type_ignores=[]),'<garde isolée>','exec'),env)
        app = Flask(__name__)
        app.before_request(env['_access_log_start'])
        @app.get('/api/stream')
        def slow():
            response = send_file(SlowFile(b'a'*32768), mimetype='application/octet-stream', conditional=False)
            return response
        @app.get('/health')
        def health(): return 'OK'
        dispatcher=CapacityDispatcher(interactive=1,playback=1,events=1,work=1,metadata=1,artwork=1,preparation=1,segments=1)
        server=create_server(app,host='127.0.0.1',port=0,_dispatcher=dispatcher,channel_request_lookahead=1)
        runner=threading.Thread(target=server.run,daemon=True); runner.start()
        slow_con=http.client.HTTPConnection('127.0.0.1',server.effective_port,timeout=3)
        try:
            slow_con.request('GET','/api/stream')
            response=slow_con.getresponse()
            self.assertEqual(response.read(1), b'a')
            self.assertTrue(blocked.wait(1))
            control=http.client.HTTPConnection('127.0.0.1',server.effective_port,timeout=1)
            started=time.monotonic()
            control.request('GET','/health')
            reply=control.getresponse()
            self.assertEqual(reply.read(),b'OK');control.close()
            self.assertLess(time.monotonic()-started,.5)
            self.assertTrue(all(name.startswith('cv-http-playback') for name in readers), readers)
        finally:
            gate.set()
            if 'response' in locals(): response.read()
            slow_con.close()
            until=time.monotonic()+1
            while any(p['active'] for p in dispatcher.snapshot()) and time.monotonic()<until:time.sleep(.02)
            wasyncore.close_all(map=server._map);dispatcher.shutdown(timeout=2)
            storage.set_playback_priority(False)

    def test_repeated_full_range_and_interrupted_reads_leave_no_readers(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'video.bin';body=bytes(range(256))*4096;path.write_bytes(body)
            app=Flask(__name__)
            @app.get('/api/stream')
            def video():return stream.send_file(path,mimetype='video/mp4')
            dispatcher=CapacityDispatcher(interactive=1,playback=4,events=1,work=1,metadata=1,artwork=1,preparation=1,segments=1)
            server=create_server(app,host='127.0.0.1',port=0,_dispatcher=dispatcher,
                channel_request_lookahead=1,outbuf_high_watermark=65536,outbuf_overflow=131072)
            runner=threading.Thread(target=server.run,daemon=True);runner.start()
            process=psutil.Process()
            initial_handles=process.num_handles() if os.name=='nt' else process.num_fds()
            def cycle(index):
                con=http.client.HTTPConnection('127.0.0.1',server.effective_port,timeout=4)
                try:
                    headers={'Range':f'bytes={index*17}-{index*17+2047}'} if index%3==0 else {}
                    con.request('GET','/api/stream',headers=headers)
                    result=con.getresponse()
                    self.assertEqual(result.status,206 if headers else 200)
                    if index%3==1: result.read(128)  # Départ immédiat du lecteur.
                    else:
                        expected=body[index*17:index*17+2048] if headers else body
                        self.assertEqual(result.read(),expected)
                finally:con.close()
            try:
                handle_samples=[]
                soak_seconds=max(0,float(os.environ.get('CV_STREAM_SOAK_SECONDS','0')))
                began=time.monotonic()
                rounds=0
                with ThreadPoolExecutor(4) as pool:
                    while rounds<4 or time.monotonic()-began<soak_seconds:
                        start=rounds*32
                        list(pool.map(cycle,range(start,start+32)))
                        until=time.monotonic()+2
                        while (stream.status()['active'] or server.active_channels or
                               any(p['active'] for p in dispatcher.snapshot()) or
                               any(t.name=='cv-media-pipe' for t in threading.enumerate())) and time.monotonic()<until:time.sleep(.02)
                        self.assertEqual(stream.status()['active'],0)
                        gc.collect()
                        handle_samples.append(process.num_handles() if os.name=='nt' else process.num_fds())
                        rounds+=1
                        if soak_seconds:
                            print(f'Banc prolongé : {rounds*32} cycles, {time.monotonic()-began:.1f} s, lecteurs 0, handles {handle_samples[-1]}',flush=True)
                until=time.monotonic()+3
                while (stream.status()['active'] or server.active_channels) and time.monotonic()<until:time.sleep(.05)
                self.assertEqual(stream.status()['active'],0)
                gc.collect()
                final_handles=process.num_handles() if os.name=='nt' else process.num_fds()
                # Comparer le régime établi : les threads/pipes Windows sont créés
                # au premier lot, puis aucune croissance par lecture n'est admise.
                self.assertLessEqual(handle_samples[-1]-handle_samples[0],4,handle_samples)
                self.assertLessEqual(sum(t.name=='cv-media-pipe' for t in threading.enumerate()),1)
                elapsed=time.monotonic()-began
                print(f'{rounds*32} cycles réseau lecture/Range/déconnexion : lecteurs restants 0, handles par lot {handle_samples}, variation totale {final_handles-initial_handles}')
                if soak_seconds:
                    (ROOT/'logs/stream-lifecycle-soak.json').write_text(json.dumps({
                        'ok':True,'cycles':rounds*32,'elapsed_seconds':round(elapsed,2),
                        'readers_remaining':0,'handle_samples':handle_samples,
                        'handle_growth_after_warmup':handle_samples[-1]-handle_samples[0],
                        'production_server_used':False},indent=2),encoding='utf-8')
            finally:
                wasyncore.close_all(map=server._map);dispatcher.shutdown(timeout=2)


if __name__=='__main__': unittest.main(verbosity=2)
