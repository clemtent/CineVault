"""Indexed media behind a fresh playback, for the private Windows console."""
from contextlib import closing
from dataclasses import dataclass
from functools import lru_cache
import hashlib
import hmac
import os
from pathlib import Path
import re
import sqlite3
import stat
import threading
import time

import media_storage
from app.core import library_sources


TRACK_ID = re.compile(r'[0-9a-fA-F]{16}')
SESSION_ID = re.compile(r'[A-Za-z0-9._:-]{1,64}')
_AUDIO = {'.mp3', '.flac', '.m4a', '.aac', '.ogg', '.opus', '.wav', '.wma', '.alac', '.aiff', '.aif', '.m4b', '.ape', '.mp4'}
_VIDEO = {'.mp4', '.mkv', '.avi', '.mov', '.wmv', '.webm', '.m4v', '.ts', '.mts', '.m2ts', '.mpg', '.mpeg', '.flv', '.vob', '.asf', '.3gp', '.ogv'}
_FRESH_SECONDS = 45
_lock = threading.Lock()
_sessions = {}


def _clean(value):
    return ' '.join(value.split()).casefold() if isinstance(value, str) else ''


def _local_file(path, kind):
    if not isinstance(path, str) or not path or len(path) > 1024 or any(ord(c) < 32 for c in path):
        return None
    if not os.path.isabs(path):
        return None
    drive, remainder = os.path.splitdrive(path)
    normalized = path.replace('/', '\\')
    if normalized.startswith(('\\\\?\\', '\\\\.\\', '\\??\\')) or ':' in remainder:
        return None
    if os.name == 'nt' and not drive:
        return None
    if any(piece in ('.', '..') for piece in re.split(r'[/\\]', remainder)):
        return None
    if os.path.splitext(path)[1].lower() not in (_AUDIO if kind == 'music' else _VIDEO):
        return None
    return os.path.normpath(path)


def remember_video(user_id, session_id, path, kind, title, code='', episode_title=''):
    """Called only after an authenticated and accepted indexed progress update."""
    if (type(user_id) is not int or kind not in ('movie', 'episode')
            or not isinstance(session_id, str) or not SESSION_ID.fullmatch(session_id)):
        return
    valid = _local_file(path, kind)
    if not valid:
        return
    labels = {_clean(title), _clean(episode_title), _clean(f'{title} {code}')}
    now = time.time()
    with _lock:
        _sessions.pop((user_id, session_id), None)
        _sessions[user_id, session_id] = (now, valid, kind, labels - {''})
        while _sessions and (len(_sessions) > 512 or now - next(iter(_sessions.values()))[0] > 14400):
            _sessions.pop(next(iter(_sessions)))


def media_identifier(now):
    if not isinstance(now, dict):
        return None
    kind = now.get('kind')
    value = now.get('track_id') if kind == 'music' else now.get('session_id')
    pattern = TRACK_ID if kind == 'music' else SESSION_ID if kind in ('movie', 'episode') else None
    return value if pattern and isinstance(value, str) and pattern.fullmatch(value) else None


@lru_cache(maxsize=256)
def _indexed_track_file(db_uri, track_id, title, artist, refresh_period):
    try:
        with closing(sqlite3.connect(db_uri, uri=True, timeout=.04)) as db:
            if track_id:
                row = db.execute('SELECT path, title, artist FROM tracks WHERE id=?', (track_id,)).fetchone()
                if row:
                    if (_clean(row[1]) == _clean(title) and _clean(row[2]) == _clean(artist)):
                        return _local_file(row[0], 'music')
                    return None
            rows = db.execute('SELECT path FROM tracks WHERE artist=? AND title=? LIMIT 2', (artist, title)).fetchall()
            return _local_file(rows[0][0], 'music') if len(rows) == 1 else None
    except sqlite3.Error:
        return None


def _video_file(user_id, session, kind, title, now):
    if not session:
        return None
    with _lock:
        receipt = _sessions.get((user_id, session))
    if not receipt:
        return None
    ts, path, known_kind, labels = receipt
    if now - ts > 14400 or known_kind != kind:
        return None
    # Certains lecteurs réutilisent leur session pour l'épisode suivant. Le
    # titre doit encore correspondre au reçu de la progression authentifiée.
    label = _clean(title)
    primary = re.split(r'\s+[·–—]\s+|\s+\(\d{4}\)$', label, maxsplit=1)[0]
    return path if label in labels or primary in labels else None


@dataclass(frozen=True)
class PlayingFile:
    path: str
    kind: str
    last_seen: float
    key: str

    def authorize(self, key, roots, library_of_path=None):
        if time.time() - self.last_seen > _FRESH_SECONDS or not hmac.compare_digest(self.key, key):
            return None
        inside = [root for root in roots if library_sources.under(self.path, [root])]
        if not inside or (library_of_path and library_of_path(self.path) == 'other'):
            return None
        actual = _local_file(media_storage.realpath(self.path), self.kind)
        if not actual or (library_of_path and library_of_path(actual) == 'other'):
            return None
        if not library_sources.under(actual, inside):
            resolved = [str(media_storage.realpath(root)) for root in inside]
            if not library_sources.under(actual, resolved):
                return None
        if not stat.S_ISREG(media_storage.stat(actual).st_mode):
            return None
        return {'path': self.path, 'directory': os.path.dirname(self.path), 'name': os.path.basename(self.path)}


def playing_file(row, now, root, sampled_at, secret):
    if not now or row.get('state') not in ('playing', 'paused', 'buffering'):
        return None
    raw = row.get('now')
    if row.get('no_server_file') or isinstance(raw, dict) and raw.get('server_file') is False:
        return None
    seen = row.get('last_seen')
    if type(seen) not in (int, float) or not 0 <= sampled_at - seen <= _FRESH_SECONDS:
        return None
    kind = now.get('kind')
    identifier = row.get('media_reference') or media_identifier(raw)
    if kind == 'music' and root is not None and now.get('title') and now.get('artist'):
        uri = (Path(root) / 'cache' / 'music.db').absolute().as_uri() + '?mode=ro'
        path = _indexed_track_file(uri, identifier, now['title'], now['artist'], int(sampled_at // 30))
    elif kind in ('movie', 'episode'):
        path = _video_file(row.get('user_id'), identifier, kind, now.get('title'), sampled_at)
    else:
        return None
    if not path:
        return None
    message = f'{row.get("device")}\0{path}'.encode('utf-8')
    key = hmac.new(secret.encode('utf-8'), message, hashlib.sha256).hexdigest()[:24]
    return PlayingFile(path, kind, seen, key)
