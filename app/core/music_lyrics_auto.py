"""Préparation durable des paroles, sans import du serveur ni modification des médias.

Le serveur ne charge aucun modèle : un sous-processus parcourt la bibliothèque et
un enfant borné travaille sur le GPU. Les paroles d'origine restent prioritaires.
"""
from __future__ import annotations

import hashlib
from contextlib import contextmanager,closing
import json
import math
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
REVISION = 'gpu-lyrics-v2'
_thread = None
_guard = threading.Lock()


def cache_root(root=ROOT):
    return Path(root) / 'cache/music_lyrics_auto'


@contextmanager
def connection(root=ROOT):
    folder = cache_root(root)
    folder.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(folder / 'jobs.db', timeout=2)
    db.row_factory = sqlite3.Row
    db.execute('PRAGMA journal_mode=WAL')
    db.execute('''CREATE TABLE IF NOT EXISTS jobs (
        id TEXT PRIMARY KEY, fingerprint TEXT, state TEXT, updated REAL,
        next_run REAL DEFAULT 0, attempts INTEGER DEFAULT 0,
        priority REAL DEFAULT 0, reason TEXT DEFAULT '', payload TEXT)''')
    try:
        with db:yield db
    finally:db.close()


def fingerprint(track, media, source=None):
    path = Path(media).absolute()
    from app.core.music_lyrics_alignment import LyricsAlignment
    LyricsAlignment._no_links(path)
    stat = path.stat()
    duration=float(track.get('duration') or 0)
    if not path.is_file() or stat.st_size <= 0 or not math.isfinite(duration) or not 0 <= duration <= 1800:
        raise ValueError('invalid_media')
    if not source or not (source.get('plain') or any(line.get('text','').strip() for line in source.get('lines',[]))):source=None
    value = [REVISION, str(path), stat.st_size, stat.st_mtime_ns, track.get('duration'), source]
    return hashlib.sha256(json.dumps(value, ensure_ascii=False, sort_keys=True, allow_nan=False).encode()).hexdigest()


def request(track, media, source=None, *, root=ROOT, priority=True):
    try:
        key = fingerprint(track, media, source)
        with connection(root) as db:
            row = db.execute('SELECT * FROM jobs WHERE id=?', (track['id'],)).fetchone()
            if row and row['fingerprint'] == key:
                if row['state']=='needs_review' and row['updated']<time.time()-7*86400:
                    db.execute("UPDATE jobs SET state='queued',attempts=0,next_run=0,updated=? WHERE id=?",(time.time(),track['id']))
                    return {'state':'queued','pending':True,'completed':False,'retry_after':8}
                if priority and row['state'] in ('queued', 'running', 'deferred'):
                    db.execute('UPDATE jobs SET priority=? WHERE id=?', (time.time(), track['id']))
                pending = row['state'] in ('queued', 'running', 'deferred')
                return {'state': row['state'], 'pending': pending, 'completed': row['state'] == 'ready',
                        'reason': row['reason'], 'retry_after': 8 if pending else 0}
            db.execute('INSERT OR REPLACE INTO jobs (id,fingerprint,state,updated,priority) VALUES (?,?,?,?,?)',
                       (track['id'], key, 'queued', time.time(), time.time() if priority else 0))
        return {'state': 'queued', 'pending': True, 'completed': False, 'retry_after': 8}
    except (OSError, ValueError, TypeError, sqlite3.Error):
        return {'state': 'deferred', 'pending': False, 'reason': 'media_unavailable', 'retry_after': 60}


def get_cached(track, media, source=None, *, root=ROOT):
    try:
        if not (cache_root(root) / 'jobs.db').is_file(): return None
        key = fingerprint(track, media, source)
        with closing(sqlite3.connect((cache_root(root) / 'jobs.db').as_uri()+'?mode=ro', uri=True, timeout=.3)) as db:
            row = db.execute('SELECT fingerprint,state,payload FROM jobs WHERE id=?', (track['id'],)).fetchone()
        if row and row[0] == key and row[1] == 'ready' and row[2] and len(row[2]) <= 2*1024*1024:
            return json.loads(row[2])
    except (OSError, ValueError, TypeError, sqlite3.Error):
        pass
    return None


def status(root=ROOT):
    try:
        if not (cache_root(root) / 'jobs.db').is_file(): return {'state': 'waiting', 'counts': {}}
        with closing(sqlite3.connect((cache_root(root) / 'jobs.db').as_uri()+'?mode=ro', uri=True, timeout=.3)) as db:
            counts = dict(db.execute('SELECT state,COUNT(*) FROM jobs GROUP BY state'))
        return {'state': 'running' if counts.get('running') else 'idle', 'counts': counts, 'source': 'local_gpu', 'revision': REVISION}
    except sqlite3.Error:
        return {'state': 'busy', 'counts': {}}


def pause_for(seconds=50, root=ROOT):
    folder = cache_root(root)
    folder.mkdir(parents=True, exist_ok=True)
    target = folder / 'playback.json'
    temp = folder / ('playback-'+str(os.getpid())+'.tmp')
    temp.write_text(json.dumps({'until': time.time()+seconds}), encoding='utf-8')
    os.replace(temp, target)


def paused(root=ROOT):
    try:
        return json.loads((cache_root(root)/'playback.json').read_text())['until'] > time.time()
    except (OSError, ValueError, KeyError, TypeError):
        return False


def start(root=ROOT, busy=None):
    """Moniteur léger ; le verrou interprocessus empêche les doubles travailleurs."""
    global _thread
    from app.core.music_lyrics_alignment import LyricsAlignment
    if not LyricsAlignment(root).enabled: return
    with _guard:
        if _thread and _thread.is_alive(): return
        def monitor():
            process = None
            while True:
                try:
                    if busy and busy(): pause_for(root=root)
                    if process is None or process.poll() is not None:
                        flags = getattr(subprocess, 'CREATE_NO_WINDOW', 0) | getattr(subprocess, 'BELOW_NORMAL_PRIORITY_CLASS', 0)
                        process = subprocess.Popen([sys.executable, str(Path(root)/'tools/prepare_music_lyrics.py'), '--loop'],
                                                   cwd=root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=flags)
                except (OSError, ValueError):
                    pass
                time.sleep(15)
        _thread = threading.Thread(target=monitor, name='cv-lyrics-gpu-monitor', daemon=True)
        _thread.start()


def source_for(track, root=ROOT):
    from app.core.lyrics_timing import read_sidecar_lyrics, plain_lyrics, LyricsFormatError
    from app.core.music_lyrics_catalog import get_cached as community
    local = read_sidecar_lyrics(track['path'])
    if local: return local
    rich = community(track)
    if rich: return rich
    # Même clé que le secours de music.py, lecture seule, aucun réseau ici.
    artist = track.get('primary_artist') or track.get('artist') or ''
    name = hashlib.md5((artist.strip()+'|'+str(track.get('title') or '').strip()).lower().encode()).hexdigest()[:16]
    path = Path(root)/'cache/music_lyrics'/ (name+'.txt')
    try:
        if path.is_file() and path.stat().st_size < 2*1024*1024:
            return plain_lyrics(path.read_text(encoding='utf-8'), 'online')
    except (OSError, LyricsFormatError):
        pass
    return None


def library(root=ROOT, ident=None):
    path = Path(root)/'cache/music.db'
    if not path.is_file(): return []
    with closing(sqlite3.connect(path.as_uri()+'?mode=ro', uri=True, timeout=2)) as db:
        db.row_factory = sqlite3.Row
        sql = 'SELECT id,path,title,artist,primary_artist,album,duration FROM tracks'
        return [dict(row) for row in db.execute(sql+(' WHERE id=?' if ident else ' ORDER BY id'), (ident,) if ident else ())]


def discover(root=ROOT):
    from app.core.music_lyrics_alignment import completion
    counts = {'queued': 0, 'original': 0, 'unavailable': 0}
    for track in library(root):
        try:
            source = source_for(track,root)
            if source and source.get('synced'):
                counts['original'] += 1
                continue  # L’alignement existant traite les LRC et TTML incomplets.
            state = request(track, track['path'], source, root=root, priority=False)
            counts['queued' if state['pending'] else 'unavailable'] += 1
        except (OSError, ValueError, TypeError):
            counts['unavailable'] += 1
    return counts


def valid_payload(payload,track,source):
    """Valide à nouveau la sortie de l’enfant avant toute mise à disposition."""
    from app.core.music_lyrics_alignment import completion
    if not isinstance(payload,dict) or not completion(payload)['complete'] or not payload.get('estimated') or payload.get('source') not in ('local_gpu_transcription','local_gpu_alignment'):
        return False
    lines=payload.get('lines',[])
    duration=track.get('duration') or payload.get('duration')
    if not isinstance(duration,(float,int)) or isinstance(duration,bool) or not math.isfinite(duration) or not 0<duration<=1800:return False
    if not 1<=len(lines)<=2000 or sum(len(l['words']) for l in lines)>20000:return False
    previous=-1
    for line in lines:
        begin,end=line.get('t'),line.get('end')
        if not all(isinstance(v,(float,int)) and not isinstance(v,bool) and math.isfinite(v) for v in (begin,end)) or not previous<=begin<end<=duration+.1:return False
        previous=begin;cursor=begin
        for word in line['words']:
            stop=word.get('end')
            if not isinstance(stop,(int,float)) or isinstance(stop,bool) or not math.isfinite(stop) or not cursor-.02<=word['t']<stop<=end+.02:return False
            cursor=stop
    if source and (source.get('plain') or source.get('lines')):
        import re
        expected=[l['text'] for l in source.get('lines',[]) if l.get('text','').strip()]
        if not expected:expected=[l.strip() for l in source.get('plain','').splitlines() if l.strip()]
        expected=[s for s in expected if not re.fullmatch(r'\s*\[[^\]]{1,80}\]\s*',s)]
        if payload['source']!='local_gpu_alignment' or [l['text'] for l in lines]!=expected:return False
    return True


def run_once(root=ROOT, runner=None):
    """Un seul titre, résultat validé puis écriture atomique en cache uniquement."""
    if paused(root): return 'playback'
    now = time.time()
    with connection(root) as db:
        row = db.execute("SELECT * FROM jobs WHERE next_run<=? AND state IN ('queued','deferred','running') ORDER BY priority DESC,updated LIMIT 1", (now,)).fetchone()
    if not row: return 'idle'
    tracks = library(root, row['id'])
    if not tracks:
        with connection(root) as db:db.execute("UPDATE jobs SET state='unsupported',reason='track_removed' WHERE id=?",(row['id'],))
        return 'missing'
    track = tracks[0]
    source = source_for(track,root)
    try:
        key = fingerprint(track, track['path'], source)
        if key != row['fingerprint']:
            request(track, track['path'], source, root=root, priority=False)
            return 'changed'
        from app.core.music_lyrics_alignment import LyricsAlignment
        owner = LyricsAlignment(root)
        with owner._file_lock('.inference.lock') as acquired:
            if not acquired: return 'gpu_busy'
            with connection(root) as db:
                db.execute("UPDATE jobs SET state='running',updated=? WHERE id=?", (now, track['id']))
            if runner:
                result = runner(track, source)
            else:
                message = {'media': track['path'], 'duration': track['duration'], 'source': source,
                           'runtime_path': owner.options['runtime_path'] if owner.options else '',
                           'pause_file': str(cache_root(root)/'playback.json')}
                process = subprocess.Popen([sys.executable, str(Path(root)/'app/core/music_lyrics_generate.py')],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                    creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0)|getattr(subprocess, 'BELOW_NORMAL_PRIORITY_CLASS', 0))
                handle = LyricsAlignment._kill_on_close(process)
                try:
                    output, _ = process.communicate(json.dumps(message).encode(), timeout=300)
                    if process.returncode or len(output)>2*1024*1024: raise ValueError('worker_failed')
                    result = json.loads(output)
                finally:
                    if process.poll() is None: process.kill(); process.wait(timeout=10)
                    if handle:
                        import ctypes
                        from ctypes import wintypes
                        ctypes.windll.kernel32.CloseHandle(wintypes.HANDLE(handle))
        if fingerprint(track, track['path'], source_for(track,root)) != key: return 'changed'
        state = result.get('state', 'failed')
        if state not in ('ready', 'needs_review', 'no_vocals', 'busy', 'failed'): state = 'failed'
        payload = result.get('payload') if state == 'ready' else None
        if payload:
            if not valid_payload(payload,track,source):
                raise ValueError('invalid_payload')
        attempts = row['attempts']+(state not in ('busy',))
        if state in ('failed','busy'):
            state = 'deferred' if attempts < 3 else 'needs_review'
        next_run = now + (60 if result.get('state') == 'busy' else 300*max(1, attempts))
        with connection(root) as db:
            db.execute('UPDATE jobs SET state=?,updated=?,next_run=?,attempts=?,reason=?,payload=? WHERE id=? AND fingerprint=?',
                       (state, time.time(), next_run, attempts, str(result.get('reason',''))[:120],
                        json.dumps(payload,ensure_ascii=False) if payload else None, track['id'], key))
        print('[music-lyrics-gpu] '+json.dumps({'id':track['id'],'state':state,'reason':result.get('reason',''),'device':result.get('device','')},ensure_ascii=True), flush=True)
        return state
    except (OSError, ValueError, TypeError, sqlite3.Error, subprocess.SubprocessError):
        with connection(root) as db:
            db.execute("UPDATE jobs SET state=?,next_run=?,attempts=attempts+1,reason='worker_failed' WHERE id=?",
                       ('deferred' if row['attempts']<2 else 'needs_review',now+300,track['id']))
        return 'failed'
