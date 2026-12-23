"""Mesures de bibliothèque consultables sans attendre les disques ni le catalogue."""
from contextlib import closing
import os
import sqlite3
import threading
import time

import media_storage
from app.core.console_volume_health import VolumeHealth


_CATALOGS = {
    'movies.db': {'movies': ('movies', 'file_path'), 'series': ('episodes', 'file_path')},
    'music.db': {'music': ('tracks', 'path'), 'clips': ('videos', 'path')},
}


def _normalized(path):
    return os.path.normcase(os.path.normpath(path))


class SourceStorage:
    def __init__(self, root, closed):
        self.root = root.absolute()
        self.closed = closed
        self.volume_health = VolumeHealth()
        self._lock = threading.Lock()
        self._refreshing = False
        self._samples = {}
        self._counts = {}
        self._count_signature = frozenset()
        self._count_expiry = 0

    def enrich(self, rows):
        paths = {_normalized(row['path']): row['path'] for row in rows}
        roots = frozenset((row['kind'], _normalized(row['path'])) for row in rows)
        with self._lock:
            now = time.monotonic()
            self._samples = {key: value for key, value in self._samples.items() if key in paths}
            expiry = {key: self._samples.get(key, (0, {}))[0] for key in paths}
            due = sorted((key for key, at in expiry.items() if at <= now), key=expiry.__getitem__)
            refresh_counts = roots != self._count_signature or self._count_expiry <= now
            samples = {
                key: {**value, 'stale': True} if at <= now and 'checked_at' in value else value
                for key, (at, value) in self._samples.items()
            }
            counts = self._counts.copy()
            if not self._refreshing and not self.closed.is_set() and (due or refresh_counts):
                self._refreshing = True
                threading.Thread(target=self._refresh, args=(paths, due, roots, refresh_counts),
                                 name='cv-console-source-storage', daemon=True).start()

        enriched = []
        for row in rows:
            path = row['path']
            key = _normalized(path)
            storage = {**self.volume_health.metadata(path), **samples.get(key, {'status': 'unknown'})}
            item = {**row, 'storage': storage}
            count = counts.get((row['kind'], key))
            if count is not None:
                item['indexed_count'] = count
            enriched.append(item)
        return enriched

    def _refresh(self, paths, due, roots, refresh_counts):
        try:
            if refresh_counts:
                counts = self._read_counts(roots)
                with self._lock:
                    self._counts = counts
                    self._count_signature = roots
                    self._count_expiry = time.monotonic() + 60
            deadline = time.monotonic() + 5
            for key in due:
                if self.closed.is_set() or time.monotonic() >= deadline:
                    return
                value, ttl = self._measure(paths[key])
                with self._lock:
                    if value is None:
                        previous = self._samples.get(key, (0, {'status': 'unknown'}))[1]
                        value = {**previous, 'stale': True} if 'checked_at' in previous else previous
                    self._samples[key] = (time.monotonic() + ttl, value)
        finally:
            with self._lock:
                self._refreshing = False

    @staticmethod
    def _measure(path):
        try:
            usage = media_storage.volume_usage(path)
        except media_storage.ProbeTimeout:
            return {'status': 'slow', 'timed_out': True, 'checked_at': time.time()}, 30
        except (media_storage.Unavailable, ValueError):
            return None, 10
        except PermissionError:
            return {'status': 'denied', 'checked_at': time.time()}, 30
        except OSError:
            return {'status': 'offline', 'checked_at': time.time()}, 30
        return {**usage, 'status': 'slow' if usage['latency_ms'] >= 500 else 'online',
                'timed_out': False, 'checked_at': time.time()}, 30

    def _read_counts(self, roots):
        counts = {}
        for filename, tables in _CATALOGS.items():
            if self.closed.is_set():
                break
            active = [(kind, prefix) for kind, prefix in roots if kind in tables]
            if not active:
                continue
            uri = (self.root / 'cache' / filename).as_uri() + '?mode=ro'
            try:
                with closing(sqlite3.connect(uri, uri=True, timeout=.05)) as connection:
                    deadline = time.monotonic() + .5
                    connection.set_progress_handler(
                        lambda: int(self.closed.is_set() or time.monotonic() >= deadline), 2000)
                    for kind, (table, column) in tables.items():
                        prefixes = {prefix: prefix.rstrip('/\\') + os.sep for entry, prefix in active if entry == kind}
                        if not prefixes:
                            continue
                        try:
                            values = self._count_paths(connection, table, column, prefixes)
                        except sqlite3.Error:
                            continue
                        counts.update({(kind, prefix): value for prefix, value in values.items()})
            except sqlite3.Error:
                continue
        return counts

    @staticmethod
    def _count_paths(connection, table, column, prefixes):
        # Table and column come exclusively from _CATALOGS. Older catalogs may omit missing.
        columns = {column_info[1] for column_info in connection.execute(f'PRAGMA table_info({table})')}
        where = ' WHERE COALESCE(missing, 0) = 0' if 'missing' in columns else ''
        values = dict.fromkeys(prefixes, 0)
        for (path,) in connection.execute(f'SELECT {column} FROM {table}{where}'):
            if isinstance(path, str) and path:
                normalized = _normalized(path)
                for key, prefix in prefixes.items():
                    if normalized.startswith(prefix):
                        values[key] += 1
        return values
