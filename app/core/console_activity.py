"""Présence web/EXE bornée, distincte des appareils télécommandables."""
from contextlib import closing
from functools import lru_cache
import math
from pathlib import Path
import re
import sqlite3
import threading
import time
from urllib.parse import parse_qs, urlencode, urlsplit

from app.core.console_journal import _label as _media_label
from app.core.console_management import account_avatar_fields
from app.core.console_playing_file import media_identifier, playing_file

_lock = threading.Lock()
_items = {}

_DEVICE_ID = re.compile(r'[A-Za-z0-9._:-]{1,120}')
_LOCAL_COVER = re.compile(r'/api/music/cover/(?:[0-9a-f]{16}|pl[0-9]{1,16})', re.IGNORECASE)
_TMDB_RASTER = re.compile(r'/[A-Za-z0-9_-]{1,100}\.(?:jpg|jpeg|png|webp)', re.IGNORECASE)
_TMDB_CDN = re.compile(r'/t/p/(?:original|w\d+|h\d+)(/[A-Za-z0-9_-]{1,100}\.(?:jpg|jpeg|png|webp))', re.IGNORECASE)
_TVMAZE_RASTER = re.compile(r'/uploads/images/(?:[A-Za-z0-9_-]+/)*[0-9]+\.(?:jpg|jpeg|png|webp)', re.IGNORECASE)
_EPISODE_CODE = re.compile(r'\s+S\d+E\d+$', re.IGNORECASE)
_STATES = {'idle', 'paused', 'playing', 'buffering'}


def _text(value, maximum=240):
    return ' '.join(value[:maximum].split()) if isinstance(value, str) else ''


def _seconds(value):
    try:
        number = float(value)
        return max(0, min(10**8, number)) if math.isfinite(number) else 0
    except (ValueError, TypeError, OverflowError):
        return 0


def _split_image(value):
    if (not isinstance(value, str) or len(value) > 800 or '\\' in value
            or any(ord(char) < 32 for char in value)):
        return None
    try:
        url = urlsplit(value)
        if url.username is not None or url.password is not None:
            return None
        if (value.startswith('/') and not value.startswith('//')
                or url.scheme in ('http', 'https') and url.hostname):
            return url
    except ValueError:
        pass
    return None


def artwork_url(value):
    """Projette les références connues vers le serveur local, sans hôte ni jeton client."""
    url = _split_image(value)
    if url is None:
        return None
    if _LOCAL_COVER.fullmatch(url.path):
        return url.path
    source = url
    if url.path == '/api/image':
        source = _split_image(parse_qs(url.query).get('path', [''])[0])
        if source is None:
            return None
    if not source.netloc and _TMDB_RASTER.fullmatch(source.path):
        path = source.path
    elif source.hostname == 'image.tmdb.org' and (poster := _TMDB_CDN.fullmatch(source.path)):
        path = poster.group(1)
    elif source.hostname == 'static.tvmaze.com' and _TVMAZE_RASTER.fullmatch(source.path):
        path = f'https://static.tvmaze.com{source.path}'
    else:
        return None
    return '/api/image?' + urlencode({'path': path, 'size': 'w185'})


def _project_now(raw):
    if not isinstance(raw, dict) or not raw:
        return None
    if raw.get('kind') == 'private':
        return {'kind': 'private'}
    now = {}
    for key in ('title', 'artist', 'kind', 'subtitle', 'series_title', 'code'):
        if label := _media_label(raw.get(key)):
            now[key] = label
    now.update({key: _seconds(raw.get(key)) for key in ('position', 'duration')})
    for key in ('artwork_url', 'poster', 'poster_path'):
        if url := artwork_url(raw.get(key)):
            now['artwork_url'] = url
            break
    return now


def record(user, payload):
    if not isinstance(payload, dict) or not payload.get("client"):
        return
    client = _text(payload['client'], 80)
    if not client:
        return
    key = f"{user['id']}:{client}"
    raw = payload.get('now')
    now = _project_now(raw)
    item = {"device": key, "name": "Application Windows" if payload.get("desktop") else "Navigateur web",
            "username": user.get("display_name") or user.get("username") or "Membre",
            "kind": "web", "state": "playing" if payload.get("active") else "paused" if now else "idle",
            "now": now, "view": _media_label(payload.get('view')), "user_id": user['id'],
            "last_seen": time.time(), **account_avatar_fields(user)}
    reference = media_identifier(raw)
    if reference:
        item['media_reference'] = reference
    if isinstance(raw, dict) and raw.get('server_file') is False:
        item['no_server_file'] = True
    device = payload.get('device')
    if isinstance(device, str) and _DEVICE_ID.fullmatch(device):
        item['heartbeat_device'] = device
    with _lock:
        _items[key] = item
        for old in [k for k,v in _items.items() if time.time()-v["last_seen"] > 90]:
            _items.pop(old, None)
        while len(_items) > 500:
            _items.pop(next(iter(_items)))


def snapshot():
    with _lock:
        return [dict(v) for v in _items.values() if time.time()-v["last_seen"] < 90]


@lru_cache(maxsize=256)
def _indexed_cover(db_uri, title, artist, refresh_period):
    """Le client d'avant la pochette peut encore la retrouver dans l'index local."""
    try:
        with closing(sqlite3.connect(db_uri, uri=True, timeout=.05)) as conn:
            rows = conn.execute('SELECT id, album_key, has_cover FROM tracks '
                                'WHERE artist=? AND title=? LIMIT 21', (artist, title)).fetchall()
            if not rows or len(rows) > 20:
                return None
            album_keys = {album_key for _, album_key, _ in rows}
            if len(rows) > 1 and (len(album_keys) != 1 or not rows[0][1]):
                return None
            cover = next((track_id for track_id, _, has_cover in rows if has_cover), None)
            if cover is None and rows[0][1]:
                row = conn.execute('SELECT id FROM tracks WHERE album_key=? AND has_cover=1 LIMIT 1',
                                   (rows[0][1],)).fetchone()
                cover = row[0] if row else None
            return artwork_url(f'/api/music/cover/{cover}') if cover else None
    except sqlite3.Error:
        return None


def _recent_title_matches(now, prior):
    title = _text(now.get('title')).casefold()
    label = _text(prior.get('label')).casefold()
    if not title or not label:
        return False
    if label == title:
        return True
    return now.get('kind') == 'episode' and _EPISODE_CODE.sub('', label) == title.split(' · ', 1)[0]


def project_devices(native, web, watching, root, sampled_at, *, files=None, secret=None):
    """Garde les métadonnées autorisées et rapproche les deux signaux du même lecteur."""
    linked = {(row.get('user_id'), row.get('heartbeat_device')) for row in web
              if row.get('heartbeat_device') and sampled_at - row['last_seen'] <= 30}
    rows = [row for row in native if row.get('kind') not in ('web', 'pc')
            or (row.get('user_id'), row.get('device')) not in linked] + web
    devices = []
    for row in rows:
        state = row.get('state')
        state = state if isinstance(state, str) and state in _STATES else 'idle'
        name = _text(row.get('display_name'), 120) or _text(row.get('username'), 120)
        now = _project_now(row.get('now'))
        seen = row.get('last_seen')
        age = sampled_at - seen if isinstance(seen, (int, float)) else math.inf
        if now and not now.get('artwork_url') and state != 'idle' and age <= 45:
            kind = now.get('kind')
            prior = watching.get(row.get('user_id'), {})
            art = None
            if kind in ('movie', 'episode') and _recent_title_matches(now, prior):
                art = artwork_url(prior.get('poster'))
            elif kind == 'music' and root is not None and now.get('title') and now.get('artist'):
                db_uri = (Path(root) / 'cache' / 'music.db').absolute().as_uri() + '?mode=ro'
                art = _indexed_cover(db_uri, now['title'], now['artist'], int(sampled_at // 120))
            if art:
                now['artwork_url'] = art
        device = _text(row.get('device'), 150)
        if device and files is not None and secret is not None:
            file = playing_file(row, now, root, sampled_at, secret)
            if file:
                files[device] = file
                now['file_available'] = True
                now['file_key'] = file.key
        devices.append({
            'device': device, 'name': _text(row.get('name'), 120),
            'kind': _text(row.get('kind'), 32), 'state': state, 'now': now,
            'username': name, 'display_name': name, 'last_seen': seen,
            'view': _media_label(row.get('view')),
            **account_avatar_fields(row),
        })
    return devices


def project_watching(row):
    result = {'username': _text(row.get('username')), 'label': _media_label(row.get('label'))}
    result.update({key: _seconds(row.get(key)) for key in ('position', 'duration')})
    result['ts'] = row['ts']
    result['poster'] = artwork_url(row.get('poster')) or ''
    return result
