"""Régressions de l'incident PC : stockage lent et fin HLS, sans serveur importé."""
from contextlib import nullcontext
import errno
from pathlib import Path
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
from flask import Flask, Response, request, send_file
from werkzeug.exceptions import abort
from tools.test_playback_incident import isolated
import media_storage as storage
from app.core.server_console import redact


class PlaybackMetadataTests(unittest.TestCase):
    def setUp(self):
        storage.set_playback_priority(False)
        with storage._lock:
            storage._cache.clear(); storage._last_stat.clear(); storage._cooldown.clear()

    def tearDown(self):
        storage.set_playback_priority(False)

    def remember(self, path='episode.mkv', age=35):
        value=dict(st_size=1234,st_mtime_ns=42,st_mtime=1,st_mode=0)
        storage._last_stat[path]=(time.monotonic()-age,value)
        return value

    def test_exact_known_file_can_keep_playing_when_metadata_is_temporarily_unavailable(self):
        self.remember();storage.set_playback_priority(True)
        with patch.object(storage,'_call',side_effect=storage.Unavailable()):
            self.assertEqual(storage.stat('episode.mkv').st_size,1234)
            with self.assertRaises(storage.Unavailable):storage.stat('other.mkv')

    def test_background_expired_unknown_and_real_access_errors_are_not_bypassed(self):
        self.remember()
        with patch.object(storage,'_call',side_effect=storage.Unavailable()):
            with self.assertRaises(storage.Unavailable):storage.stat('episode.mkv')
            storage.set_playback_priority(True);self.remember(age=121)
            with self.assertRaises(storage.Unavailable):storage.stat('episode.mkv')
        self.remember()
        for code in [errno.ENOENT,errno.EACCES]:
            with patch.object(storage,'_call',side_effect=OSError(code,'missing or denied')):
                with self.assertRaises(OSError) as error:storage.stat('episode.mkv')
                self.assertEqual(error.exception.errno,code)

    def test_playback_refreshes_less_often_without_extending_error_cache(self):
        value=self.remember(age=10)
        storage._cache[('stat','episode.mkv')]=(time.monotonic()-5,value,None)
        runner=Mock(return_value=value)
        with patch.object(storage,'_run',runner):
            storage.set_playback_priority(True)
            for _ in range(20):self.assertEqual(storage.stat('episode.mkv').st_size,1234)
            runner.assert_not_called()
            storage.set_playback_priority(False);storage.stat('episode.mkv');runner.assert_called_once()
        storage._cache[('stat','new.mkv')]=(time.monotonic()-1,None,storage.Unavailable())
        with patch.object(storage,'_run',return_value=value) as runner:
            storage.set_playback_priority(True);storage.stat('new.mkv');runner.assert_called_once()

    def test_success_is_remembered_but_deletion_remains_visible(self):
        with tempfile.TemporaryDirectory() as folder:
            p=Path(folder)/'media';p.write_bytes(b'safe')
            self.assertEqual(storage.stat(p).st_size,4)
            self.assertIn(str(p),storage._last_stat)
            p.unlink();storage._cache.clear();storage.set_playback_priority(True)
            self.assertFalse(storage.exists(p))

    def test_console_never_exposes_net_use_argv_credentials(self):
        secret='unique-test-password'
        self.assertNotIn(secret,redact("Command '['net', 'use', '\\\\nas\\share', '"+secret+"', '/user:test']' timed out"))
        self.assertNotIn(secret,redact('token='+secret))


class EndOfPlaylistTests(unittest.TestCase):
    def test_prefetch_stops_at_last_real_segment_on_actual_flask_route(self):
        # 1344.093 s = 225 segments, dernier index 224 ; 225+ n'existent pas.
        app=Flask('episode-last-segment');built=[];scheduled=[];cached=set()
        with tempfile.TemporaryDirectory() as folder:
            def build(fp,i,*args,**kw):
                built.append(i)
                # Le préchargeur s'arrête seulement quand le segment fabriqué est en cache.
                if kw.get('prefetch'):cached.add(Path(folder)/f'{i}.ts')
                return b'valid'
            env=dict(Path=Path,request=request,abort=abort,Response=Response,send_file=send_file,
                threading=threading,time=time,_pick_audio_idx=lambda *_:0,
                media_storage=SimpleNamespace(exists=lambda _:True),_effective_quality=lambda *args:'native',
                _client_hevc_ok=lambda:False,_client_is_lan=lambda:True,_hls_prepare_cache=lambda:None,
                _file_sig=lambda _:(1,2),_hls_seg_file=lambda *args:Path(folder)/f'{args[-1]}.ts',
                _probe_duration=lambda _:1344.093,_HLS_SEG=6.,_HLS_PREFETCH=3,_HLS_PRE_SEM=None,
                _hls_cached=lambda path:path in cached,_hls_touch=lambda _:None,
                _is_readable=lambda _:True,_hls_build_seg=build,_HlsDemand=nullcontext,
                _hls_viewer=lambda:'test',_hls_prefetch_target={},_HLS_VIEWER_TTL=900,
                _HLS_PREFETCH_WORKERS=2,_hls_demand=0,_hls_build_lock=threading.Lock(),_hls_building=set(),
                _HLS_SEM=None,_hls_gc_tick=0,_schedule_hls_prefetch=lambda key,fn:scheduled.append(fn))
            # Le vrai préchargeur est exécuté : c'est lui qui doit s'arrêter au dernier segment.
            isolated({'api_hls_seg','_hls_set_target','_hls_windows','_hls_prefetch_runner'},env)
            app.add_url_rule('/seg',view_func=env['api_hls_seg'])
            with app.test_client() as client:
                self.assertEqual(client.get('/seg?path=episode.mkv&i=223').status_code,200)
                scheduled.pop()();self.assertEqual(built,[223,224])
                built.clear();cached.clear()
                self.assertEqual(client.get('/seg?path=episode.mkv&i=224').status_code,200)
                scheduled.pop()();self.assertEqual(built,[224])


if __name__=='__main__':unittest.main()
