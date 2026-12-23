"""Résolution réelle sur mire temporaire, sans importer le serveur ni ouvrir de média utilisateur."""
import ast
import json
import shutil
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from flask import Flask, Response
from tools.test_playback_incident import isolated, ROOT


def environment():
    tree = ast.parse((ROOT/'server.py').read_text(encoding='utf-8-sig'))
    values = {}
    for node in tree.body:
        if isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name) and target.id in {'_QUALITY_MAP', '_VBITRATE', '_HLS_SEG'}:
                    values[target.id] = ast.literal_eval(node.value)
    env = dict(Path=Path, **values, _probe_video_info=lambda _: {
        'ok': True, 'codec': 'h264', 'pix_fmt': 'yuv420p', 'width': 3840, 'height': 2160, 'hdr': ''},
        _pick_audio_idx=lambda *_: None, _probe_audio_info=lambda *_: {},
        _hw_hevc_encoder=lambda: 'hevc_nvenc', _hw_video_encoder=lambda: 'h264_nvenc',
        _hw_av1_encoder=lambda: '', _nvenc_adv_ok=lambda *_: False, _src_mbps=lambda _: 0.0,
        _tonemap_ok=lambda: False)
    return isolated({'_stream_plan', '_hls_seg_cmd', '_nvenc_args', '_amf_args', '_amf_zero_copy',
                     '_amf_gpu_decode', '_video_bitrate', '_video_filter', '_color_args', '_direct_ok'}, env)


class Apk4kTests(unittest.TestCase):
    def test_original_hd_keeps_safe_direct_play_without_conversion(self):
        env = environment()
        env.update(DIRECT_EXTS={'.mp4', '.webm'}, _can_direct_stream=lambda _: True,
                   _probe_all=lambda _: {'audio': []})
        for quality in ['native', 'original']:
            self.assertTrue(env['_direct_ok'](Path('safe.mp4'), None, quality))
        self.assertFalse(env['_direct_ok'](Path('safe.mp4'), None, '720p'))

    def test_compatible_uhd_mp4_and_account_audio_carry_the_same_direct_decision(self):
        env = environment()
        video = dict(codec='hevc', tag='hvc1', pix_fmt='yuv420p10le')
        audio = [dict(default=True), dict(default=False)]
        env.update(DIRECT_EXTS={'.mp4'}, _can_direct_stream=lambda _: False,
                   _audio_is_safe=lambda _: True,
                   _probe_all=lambda _: dict(audio=audio, ok=True, video=video),
                   _pick_audio_idx=lambda *_: 0)
        direct = env['_direct_ok']
        self.assertTrue(direct(Path('safe.mp4'), None, 'native', hevc_client=True))
        self.assertFalse(direct(Path('safe.mp4'), None, 'native', hevc_client=False))
        env['_pick_audio_idx'] = lambda *_: 1
        self.assertFalse(direct(Path('safe.mp4'), None, 'native', hevc_client=True))
        env['_pick_audio_idx'] = lambda *_: 0
        video['tag'] = 'hev1'
        self.assertFalse(direct(Path('safe.mp4'), None, 'native', hevc_client=True))

    def test_remote_compatible_uhd_is_copied_before_any_bitrate_ceiling(self):
        env = environment()
        video = dict(ok=True, codec='hevc', pix_fmt='yuv420p10le', width=3840, height=2160, hdr='HDR10')
        env['_probe_video_info'] = lambda _: video
        opts = dict(compat=False, exact=False, quality='native', audio_req=None,
                    hevc_client=True, av1_client=True, lan=False, t=0)
        for codec in ('hevc', 'av1'):
            video['codec'] = codec
            plan = env['_stream_plan'](Path('source.mkv'), opts)
            self.assertEqual((plan['vid_enc'], plan['out_h'], plan['quality_preserved']), ('copy', 2160, True))
            self.assertNotIn('-vf', plan['cmd'])
        lower = env['_stream_plan'](Path('source.mkv'), dict(opts, quality='720p'))
        self.assertEqual((lower['out_h'], lower['quality_preserved']), (720, False))

    def test_remote_original_preserves_uhd_in_both_plans(self):
        env = environment()
        opts = dict(compat=False, exact=False, quality='original', audio_req=None,
                    hevc_client=True, av1_client=False, lan=False, t=0)
        plan = env['_stream_plan'](Path('source.mkv'), opts)
        self.assertEqual(plan['vid_enc'], 'hevc_nvenc'); self.assertEqual(plan['out_h'], 2160)
        self.assertNotIn('-vf', plan['cmd'])
        hls = env['_hls_seg_cmd'](Path('source.mkv'), 0, None, 'original', hevc_ok=True, lan=False)
        self.assertEqual(hls[hls.index('-c:v')+1], 'hevc_nvenc'); self.assertNotIn('-vf', hls)
        opts['quality'] = '720p'
        self.assertEqual(env['_stream_plan'](Path('source.mkv'), opts)['out_h'], 720)

    def test_strict_stream_refuses_video_encode_or_downscale_before_spawning(self):
        app = Flask(__name__)
        opts = dict(copy_only=True)
        plan = dict(vid_enc='libx264', quality_preserved=False)
        env = isolated({'_stream_ffmpeg_response'}, dict(Path=Path, Response=Response,
                       _stream_request_opts=lambda *_: opts, _stream_plan=lambda *_: plan))
        with app.test_request_context():
            copy_response = env['_stream_ffmpeg_response'](Path('source.mkv'))
            self.assertEqual(copy_response.status_code, 422)
            self.assertIn('sans ré-encodage', copy_response.get_data(as_text=True))
            opts['copy_only'] = False
            original_response = env['_stream_ffmpeg_response'](Path('source.mkv'), quality='original')
            self.assertEqual(original_response.status_code, 422)
            self.assertIn('résolution originale', original_response.get_data(as_text=True))

    @unittest.skipUnless(shutil.which('ffmpeg') and shutil.which('ffprobe'), 'ffmpeg/ffprobe requis')
    def test_actual_gpu_encode_and_decode_3840_by_2160(self):
        env = environment()
        def run(args):
            return subprocess.run(args, check=True, capture_output=True, timeout=45,
                                  creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        for h264, hevc, hwaccel in (('h264_nvenc', 'hevc_nvenc', 'cuda'), ('h264_amf', 'hevc_amf', 'd3d11va')):
            try:
                run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=320x240:rate=5',
                     '-frames:v', '1', '-an', '-c:v', hevc, '-f', 'null', '-'])
                break
            except subprocess.CalledProcessError:
                continue
        else:
            self.skipTest('Aucun encodeur matériel HEVC fonctionnel')
        env.update(_hw_hevc_encoder=lambda: hevc, _hw_video_encoder=lambda: h264)
        results = []
        began = time.monotonic()
        with tempfile.TemporaryDirectory(prefix='cv-4k-qa-') as folder:
            folder = Path(folder); source = folder/'mire.mkv'
            run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=3840x2160:rate=24',
                 '-t', '2', '-an', '-c:v', h264, '-pix_fmt', 'yuv420p', str(source)])
            opts = dict(compat=False, exact=False, quality='original', audio_req=None,
                        hevc_client=True, av1_client=False, lan=False, t=0)
            commands = [('mp4', env['_stream_plan'](source, opts)['cmd']),
                        ('ts', env['_hls_seg_cmd'](source, 0, None, 'original', hevc_ok=True, lan=False))]
            for extension, cmd in commands:
                output = folder/f'resultat.{extension}'
                payload = run(cmd).stdout; output.write_bytes(payload)
                info = json.loads(run(['ffprobe', '-v', 'error', '-select_streams', 'v:0',
                                      '-show_streams', '-of', 'json', str(output)]).stdout)['streams'][0]
                self.assertEqual((info['width'], info['height'], info['codec_name']), (3840, 2160, 'hevc'))
                run(['ffmpeg', '-v', 'error', '-hwaccel', hwaccel, '-i', str(output), '-f', 'null', '-'])
                results.append({'container': extension, 'width': info['width'], 'height': info['height'],
                                'codec': info['codec_name'], 'bytes': len(payload), 'gpu_decode_ok': True})
        report = {'ok': True, 'synthetic_only': True, 'elapsed_seconds': round(time.monotonic()-began, 2), 'outputs': results}
        (ROOT/'logs/tv-4k-gpu-report-20261023.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        print(json.dumps(report))


if __name__ == '__main__': unittest.main(verbosity=2)
