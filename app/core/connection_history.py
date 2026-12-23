"""Journal local et borné des authentifications observées par le serveur."""

from collections.abc import Mapping
from contextlib import closing
import ipaddress
import json
from pathlib import Path
import queue
import re
import sqlite3
import threading
import time

from app.core.connection_geo import ConnectionGeo


_RETENTION_DAYS = 30
_ROW_LIMIT = 2000
_METHODS = {'password', 'registration', 'tv_pair'}
_STOP = object()

_BROWSERS = (
    ('Samsung Internet', r'samsungbrowser/(\d{1,4})'),
    ('Edge', r'edg(?:e|a|ios)?/(\d{1,4})'),
    ('Opera', r'(?:opr|opera)/(\d{1,4})'),
    ('Firefox', r'(?:firefox|fxios)/(\d{1,4})'),
    ('Chrome', r'(?:chrome|crios)/(\d{1,4})'),
    ('Safari', r'version/(\d{1,4}).*safari/'),
)
_DECLARED_CLIENTS = {
    'windows': ('Application Windows', 'Windows'),
    'android': ('Application Android', 'Android'),
    'android-tv': ('Application Android TV', 'Android TV'),
    'ios': ('Application iOS', 'iOS'),
    'lite': ('CinéVault Lite déclaré', ''),
}


def _address(value):
    try:
        ip = ipaddress.ip_address(value.strip().split('%', 1)[0])
    except (AttributeError, ValueError):
        return ''
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    return str(ip)


def _account(value):
    if not isinstance(value, str):
        return ''
    return value if re.fullmatch(r'[\w@\.\- ]{1,80}', value) else ''


def _device_name(value):
    if not isinstance(value, str):
        return ''
    text = ' '.join(value[:80].split())
    if re.search(r'\b(?:bearer|token|secret|password|authorization)\b', text, re.I):
        return ''
    return text if re.fullmatch(r"[\w .()'’\-]{1,80}", text) else ''


def describe_device(user_agent='', client='', name='', method='password'):
    """Résume les indices annoncés par le client, sans garder l'agent brut."""
    ua = user_agent[:500].lower() if isinstance(user_agent, str) else ''
    app, platform = _DECLARED_CLIENTS.get(client, ('', '')) if isinstance(client, str) else ('', '')
    if not platform:
        for label, markers in (
            ('iOS', ('iphone', 'ipad', 'ipod')),
            ('Android TV', ('android tv', 'googletv')),
            ('Tizen', ('tizen',)),
            ('webOS', ('webos',)),
            ('Android', ('android',)),
            ('Windows', ('windows',)),
            ('ChromeOS', ('cros',)),
            ('macOS', ('macintosh', 'mac os x')),
            ('Linux', ('linux',)),
        ):
            if any(marker in ua for marker in markers):
                platform = label
                break

    browser = ''
    if not app:
        if re.search(r'\belectron/', ua):
            app = 'Application Electron'
        elif re.search(r'\bdart/', ua):
            app = 'Client Dart'
        else:
            for label, pattern in _BROWSERS:
                match = re.search(pattern, ua)
                if match:
                    browser = f'{label} {match[1]}'
                    break

    if method == 'tv_pair':
        device = _device_name(name) or 'Télévision'
        app = app or 'Connexion TV par code'
    elif app and client in _DECLARED_CLIENTS:
        device = app
    elif 'ipad' in ua:
        device = 'iPad'
    elif 'iphone' in ua:
        device = 'iPhone'
    elif platform == 'Android TV':
        device = 'Télévision Android'
    elif platform in ('Tizen', 'webOS') or 'smart-tv' in ua:
        device = 'Télévision connectée'
    elif platform == 'Android':
        device = 'Appareil Android'
    elif platform:
        device = f'Appareil {platform}'
    else:
        device = 'Appareil non déterminé'
    return device, platform, browser, app


class ConnectionHistory:
    def __init__(self, root, *, geo=None, clock=time.time):
        self.path = Path(root).resolve() / 'cache' / 'connection_history.db'
        self.geo = geo if geo is not None else ConnectionGeo(root)
        self.clock = clock
        self._lock = threading.Lock()
        self._queue = queue.Queue(maxsize=256)
        self._thread = None
        self._closed = False

    def record(self, *, status, method, ip, user_agent='', client='', name='', account=''):
        if status not in ('success', 'failure') or method not in _METHODS:
            return
        device = describe_device(user_agent, client, name, method)
        row = (self.clock(), status, method, _account(account) if status == 'success' else '',
               _address(ip), *device)
        with self._lock:
            if self._closed:
                return
            if self._thread is None:
                worker = threading.Thread(target=self._write, name='cv-connection-history', daemon=True)
                worker.start()
                self._thread = worker
            try:
                self._queue.put_nowait(row)
            except queue.Full:
                # Une pointe de tentatives ne retient jamais un worker d'authentification.
                return

    def _open(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(self.path, timeout=.5)
        try:
            db.execute('PRAGMA journal_mode=WAL')
            db.execute('PRAGMA synchronous=NORMAL')
            db.execute('''CREATE TABLE IF NOT EXISTS connections(
                seq INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL,
                status TEXT NOT NULL, method TEXT NOT NULL, account TEXT NOT NULL,
                ip TEXT NOT NULL, device TEXT NOT NULL, platform TEXT NOT NULL,
                browser TEXT NOT NULL, app TEXT NOT NULL, location TEXT NOT NULL)''')
            return db
        except sqlite3.Error:
            db.close()
            raise

    def _prune(self, db):
        db.execute('DELETE FROM connections WHERE ts < ?',
                   (self.clock() - _RETENTION_DAYS * 86400,))
        db.execute('''DELETE FROM connections WHERE seq <= (
            SELECT seq FROM connections ORDER BY seq DESC LIMIT 1 OFFSET ?)''', (_ROW_LIMIT,))

    def _write(self):
        db = None
        last_purge = 0
        try:
            while True:
                try:
                    row = self._queue.get(timeout=3600)
                except queue.Empty:
                    if db is not None:
                        try:
                            with db:
                                self._prune(db)
                        except sqlite3.Error:
                            pass
                    continue
                if row is _STOP:
                    break
                try:
                    if db is None:
                        db = self._open()
                    try:
                        place = self.geo.lookup(row[4])
                    except (OSError, RuntimeError, ValueError):
                        place = {'scope': 'unknown'}
                    with db:
                        db.execute('''INSERT INTO connections
                            (ts,status,method,account,ip,device,platform,browser,app,location)
                            VALUES (?,?,?,?,?,?,?,?,?,?)''', (*row, json.dumps(place)))
                        now = self.clock()
                        if now - last_purge >= 300:
                            self._prune(db)
                            last_purge = now
                        elif db.execute('SELECT count(*) FROM connections').fetchone()[0] > _ROW_LIMIT:
                            self._prune(db)
                except (OSError, sqlite3.Error, ValueError):
                    if db is not None:
                        db.close()
                        db = None
        finally:
            if db is not None:
                db.close()

    def page(self, *, limit=100, since=None, before=None):
        threshold = self.clock() - _RETENTION_DAYS * 86400
        clauses = ['ts >= ?']
        parameters = [threshold]
        if since is not None:
            clauses.append('seq > ?')
            parameters.append(since)
        if before is not None:
            clauses.append('seq < ?')
            parameters.append(before)
        items = []
        if self.path.is_file():
            order = 'ASC' if since is not None else 'DESC'
            sql = f"SELECT * FROM connections WHERE {' AND '.join(clauses)} ORDER BY seq {order} LIMIT ?"
            with closing(sqlite3.connect(self.path.as_uri() + '?mode=ro', uri=True, timeout=.5)) as db:
                db.row_factory = sqlite3.Row
                for row in db.execute(sql, (*parameters, limit + 1)):
                    item = {key: row[key] for key in row.keys() if key != 'location' and row[key] != ''}
                    item['location'] = json.loads(row['location'])
                    items.append(item)
        has_more = len(items) > limit
        items = items[:limit]
        if since is not None:
            items.reverse()
        return {
            'items': items,
            'last_seq': items[0]['seq'] if items else since or 0,
            'has_more': has_more,
            'next_before': items[-1]['seq'] if has_more and since is None else None,
            'retention_days': _RETENTION_DAYS,
            'location_available': self.geo.available(),
        }

    def close(self):
        with self._lock:
            if self._closed:
                return
            self._closed = True
            worker = self._thread
        if worker is not None:
            self._queue.put(_STOP, timeout=2)
            worker.join(timeout=3)
        self.geo.close()
