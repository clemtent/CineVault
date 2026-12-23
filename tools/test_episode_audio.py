"""Vérifie les raccords AAC du serveur et, avec --pc, l'enchaînement dans Electron."""
import argparse
import ast
import json
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace

from app.core import segment_process
from tools.test_apk_4k import environment
from tools.test_playback_incident import ROOT, isolated


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, timeout=40,
                          creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0)).stdout


def encoder():
    env = environment()
    constants = {'_HLS_AR', '_HLS_AFR', '_HLS_PREROLL'}
    for node in ast.parse((ROOT / 'server.py').read_text(encoding='utf-8-sig')).body:
        if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name) and node.targets[0].id in constants:
            env[node.targets[0].id] = ast.literal_eval(node.value)
    env.update(segment_process=segment_process, media_storage=SimpleNamespace(_volume=lambda _: 'episode-audio-test'),
               _probe_all=lambda _: {'ok': True}, _pick_audio_idx=lambda _fp, idx: idx,
               _hw_video_encoder=lambda: '', _probe_video_info=lambda _: dict(width=320, height=180))
    return isolated({'_hls_audio_grid', '_hls_audio_plan', '_adts_frames', '_hls_run_split',
                     '_amf_zero_copy'}, env)


def make_segment(env, source, index):
    command = env['_hls_seg_cmd'](source, index, 0, 'native', force_sw=True, split_audio=True)
    data, code, error = env['_hls_run_split'](command, source, index, 0)
    assert code == 0 and data, error
    return data


def audio_packets(path):
    result = run('ffprobe', '-v', 'error', '-select_streams', 'a:0', '-show_packets',
                 '-show_entries', 'packet=pts,duration', '-of', 'json', str(path))
    return json.loads(result)['packets']


def fixture(env, folder, name, frequency, delay):
    source = folder / (name + '.mkv')
    run('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=24',
        '-itsoffset', str(delay), '-f', 'lavfi', '-i', f'sine=frequency={frequency}:sample_rate=48000',
        '-t', '13.5', '-c:v', 'libx264', '-threads', '2', '-preset', 'ultrafast', '-g', '96',
        '-c:a', 'ac3', '-ac', '2', str(source))
    previous_end = 0
    for i in range(3):
        target = folder / f'{name}-{i}.ts'
        target.write_bytes(make_segment(env, source, i))
        packets = audio_packets(target)
        start, end, _ = env['_hls_audio_grid'](i)
        assert packets[0]['pts'] == previous_end, (name, i, previous_end, packets[0])
        if i < 2:
            assert len(packets) == end - start, (name, i, len(packets), end - start)
        previous_end = packets[-1]['pts'] + packets[-1]['duration']
    assert abs(previous_end / 90000 - 13.5) < .05, (name, previous_end)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--pc', action='store_true')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='cv-episode-audio-') as tmp:
        folder = Path(tmp)
        env = encoder()
        fixture(env, folder, 'first', 440, 0)
        fixture(env, folder, 'next', 880, .28)
        print('PASS continuous AAC timestamps, delayed AC3 track and partial final segment', flush=True)
        if args.pc:
            electron = ROOT / 'desktop_app/node_modules/electron/dist/electron.exe'
            process = subprocess.run([str(electron), str(ROOT / 'tools/test_episode_audio.cjs'), tmp],
                                     timeout=75, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
            result = json.loads((folder / 'checked.json').read_text(encoding='utf-8'))
            assert process.returncode == 0 and 'error' not in result, result
            print('PASS Windows Electron decoded audio (Hz)', result)


if __name__ == '__main__':
    main()
