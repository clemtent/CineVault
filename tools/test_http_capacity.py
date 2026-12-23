"""Vrai Waitress éphémère, application factice : aucun import de server/music."""
import concurrent.futures
import http.client
from pathlib import Path
import sys
import threading
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.core.http_capacity import CapacityDispatcher, lane_for
from waitress import create_server


class IsolationTest(unittest.TestCase):
    def setUp(self):
        self.release = threading.Event()
        self.dispatcher = CapacityDispatcher(interactive=2, playback=2, events=3, work=1)
        def application(env, start):
            start('200 OK', [('Content-Type', 'text/plain')])
            if env['PATH_INFO'] not in ('/api/me', '/api/stream/check', '/api/hls', '/api/hls/seg'):
                yield b'ready\n'
                self.release.wait(5)
            yield b'ok'
        self.server = create_server(application, host='127.0.0.1', port=0,
                                    _dispatcher=self.dispatcher, channel_request_lookahead=1)
        self.thread = threading.Thread(target=self.server.run, daemon=True)
        self.thread.start()
        self.pool = concurrent.futures.ThreadPoolExecutor(25)

    def tearDown(self):
        self.release.set()
        self.pool.shutdown(wait=True)
        from waitress import wasyncore
        wasyncore.close_all(map=self.server._map)
        self.dispatcher.shutdown(timeout=1)

    def get(self, path):
        con = http.client.HTTPConnection('127.0.0.1', self.server.effective_port, timeout=7)
        try:
            con.request('GET', path)
            result = con.getresponse()
            return result.status, result.getheader('Retry-After'), result.read()
        finally: con.close()

    def wait_active(self, lane, n):
        until = time.monotonic()+3
        while time.monotonic()<until:
            if next(s for s in self.dispatcher.snapshot() if s['name']==lane)['active']>=n: return
            time.sleep(.01)
        self.fail('Le test factice ne reçoit pas ses connexions')

    def test_events_streams_and_search_do_not_starve_interface(self):
        for path, n in [('/api/devices/listen',3),('/api/stream',2),('/api/music/search',1),
                        ('/api/duration',4),('/api/image',6)]:
            for _ in range(n): self.pool.submit(self.get, path)
            self.wait_active(lane_for(path),n)
        started=time.monotonic()
        for _ in range(20): self.assertEqual(self.get('/api/me')[0],200)
        elapsed=time.monotonic()-started
        self.assertLess(elapsed,1.5)
        print(f'20 réponses interface avec 16 connexions bloquées : {elapsed:.3f} s')

    def test_bounded_overload_returns_retry_instead_of_long_queue(self):
        self.pool.submit(self.get,'/api/admin/slow')
        self.wait_active('work',1)
        for _ in range(8): self.pool.submit(self.get,'/api/admin/slow')
        until=time.monotonic()+2
        while len(self.dispatcher.pools['work'].queue)<8 and time.monotonic()<until: time.sleep(.01)
        status,retry,_=self.get('/api/admin/slow')
        self.assertEqual((status,retry),(503,'2'))
        self.assertEqual(self.get('/api/me')[0],200)

    def test_path_classification(self):
        self.assertEqual(lane_for('/api/stream/check'),'preparation')
        self.assertEqual(lane_for('/api/hls'),'preparation')
        self.assertEqual(lane_for('/api/music/video/hls/123'),'preparation')
        self.assertEqual(lane_for('/api/hls/seg'),'segments')
        self.assertEqual(lane_for('/api/music/stream/123'),'playback')
        self.assertEqual(lane_for('/api/admin/logs/stream'),'events')
        self.assertEqual(lane_for('/api/music/search'),'work')
        self.assertEqual(lane_for('/api/me'),'interactive')

    def test_new_playback_and_segments_continue_with_all_stream_workers_busy(self):
        for path in ('/api/stream?path=film-a', '/api/music/stream/album-b'):
            self.pool.submit(self.get, path)
        self.wait_active('playback', 2)
        started = time.monotonic()
        for _ in range(12):
            for path in ('/api/stream/check', '/api/hls', '/api/hls/seg', '/api/me'):
                self.assertEqual(self.get(path)[0], 200)
        elapsed = time.monotonic() - started
        self.assertLess(elapsed, 2)
        print(f'48 préparations/segments/interface avec tous les flux occupés : {elapsed:.3f} s')


if __name__=='__main__': unittest.main()
