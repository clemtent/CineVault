"""Local, bounded dashboard telemetry with real peaks retained per time bucket."""

from contextlib import closing
import json
import math
from pathlib import Path
import queue
import re
import sqlite3
import threading
import time


HISTORY_BUCKET_SECONDS = {15: 5, 60: 20, 1440: 300}
_RETENTION_HOURS = 48
_RETENTION_SECONDS = _RETENTION_HOURS * 3600
_STEPS = tuple(HISTORY_BUCKET_SECONDS.values())
_GPU_FIELDS = frozenset({'gpu', 'vram', 'vram_total', 'encode', 'decode'})
_FIELDS = _GPU_FIELDS | {
    'cpu', 'ram', 'ram_used', 'ram_total', 'ram_available', 'upload', 'download',
    'waiting', 'disk_read', 'disk_write', 'rps', 'p95', 'errors', 'server_ram',
}
_GPU_ID = re.compile(r'[A-Za-z0-9:_.-]{1,96}')


def _finite(value):
    return type(value) in (float, int) and 0 <= value <= 1e18 and math.isfinite(value)


def _sample(row):
    ts = row.get('ts')
    if not _finite(ts):
        return None
    measurements = {name: value for name, value in row.items() if name in _FIELDS and _finite(value)}
    if not measurements:
        return None
    gpu_id = row.get('gpu_id')
    return ts, gpu_id if isinstance(gpu_id, str) and _GPU_ID.fullmatch(gpu_id) else None, measurements


class TelemetryHistory:
    def __init__(self, path, *, clock=time.time):
        self.path = Path(path).absolute()
        self.clock = clock
        self._pending = queue.Queue(maxsize=256)
        self._closed = threading.Event()
        self._unavailable = threading.Event()
        self._thread = None

    def start(self):
        self._thread = threading.Thread(target=self._write, name='cv-dashboard-history', daemon=True)
        self._thread.start()

    def stop(self):
        self._closed.set()
        if self._thread is not None:
            self._thread.join(timeout=1)

    def record(self, row):
        observation = _sample(row)
        if observation is None or self._closed.is_set():
            return
        try:
            self._pending.put_nowait(observation)
        except queue.Full:
            # A stalled disk must not delay the live sampler or grow the queue.
            pass

    def _open_writer(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(self.path, timeout=.4)
        try:
            db.execute('PRAGMA journal_mode=WAL')
            db.execute('PRAGMA synchronous=NORMAL')
            db.execute('''CREATE TABLE IF NOT EXISTS dashboard_buckets (
                step INTEGER NOT NULL, bucket INTEGER NOT NULL,
                first_ts REAL NOT NULL, last_ts REAL NOT NULL,
                gpu_id TEXT, metrics TEXT NOT NULL,
                PRIMARY KEY(step, bucket)
            ) WITHOUT ROWID''')
            return db
        except sqlite3.Error:
            db.close()
            raise

    def _write(self):
        db = None
        next_prune = 0
        try:
            while not self._closed.is_set() or not self._pending.empty():
                try:
                    batch = [self._pending.get(timeout=.25)]
                except queue.Empty:
                    continue
                while len(batch) < 64:
                    try:
                        batch.append(self._pending.get_nowait())
                    except queue.Empty:
                        break
                try:
                    if db is None:
                        db = self._open_writer()
                    now = self.clock()
                    with db:
                        for row in batch:
                            if now - _RETENTION_SECONDS <= row[0] <= now + 5:
                                self._append(db, row)
                        if now >= next_prune:
                            self._prune(db, now)
                            next_prune = now + 300
                    self._unavailable.clear()
                except (OSError, sqlite3.Error, ValueError):
                    self._unavailable.set()
                    if db is not None:
                        db.close()
                        db = None
        finally:
            if db is not None:
                db.close()

    @staticmethod
    def _append(db, row):
        ts, current_gpu, values = row
        for step in _STEPS:
            bucket = int(ts) // step * step
            previous = db.execute('''SELECT first_ts, last_ts, gpu_id, metrics FROM dashboard_buckets
                                      WHERE step = ? AND bucket = ?''', (step, bucket)).fetchone()
            first_ts, last_ts, gpu_id, metrics = ts, ts, current_gpu, {}
            if previous is not None:
                first_ts, last_ts, gpu_id, encoded = previous
                metrics = json.loads(encoded)
                first_ts = min(first_ts, ts)
                if current_gpu is not None and current_gpu != gpu_id and ts >= last_ts:
                    gpu_id = current_gpu
                    for field in _GPU_FIELDS:
                        metrics.pop(field, None)
                last_ts = max(last_ts, ts)
            for key, value in values.items():
                if key in _GPU_FIELDS and current_gpu != gpu_id:
                    continue
                if key not in metrics:
                    metrics[key] = [value, ts, value, value, ts]
                    continue
                latest, latest_ts, low, peak, peak_ts = metrics[key]
                if ts >= latest_ts:
                    latest, latest_ts = value, ts
                if value > peak or (value == peak and ts < peak_ts):
                    peak, peak_ts = value, ts
                metrics[key] = [latest, latest_ts, min(low, value), peak, peak_ts]
            db.execute('''INSERT INTO dashboard_buckets VALUES (?, ?, ?, ?, ?, ?)
                          ON CONFLICT(step, bucket) DO UPDATE SET
                          first_ts = excluded.first_ts, last_ts = excluded.last_ts,
                          gpu_id = excluded.gpu_id, metrics = excluded.metrics''',
                       (step, bucket, first_ts, last_ts, gpu_id, json.dumps(metrics, separators=(',', ':'))))

    @staticmethod
    def _prune(db, now):
        for step in _STEPS:
            cutoff = int(now - _RETENTION_SECONDS) // step * step
            db.execute('DELETE FROM dashboard_buckets WHERE step = ? AND bucket < ?', (step, cutoff))

    def read(self, minutes):
        step = HISTORY_BUCKET_SECONDS[minutes]
        end = self.clock()
        # Align the left edge to the storage interval so no reported peak falls
        # outside the exact displayed time domain. The current bucket stays live.
        start = int(end - minutes * 60) // step * step
        result = {'items': [], 'start_ts': start, 'end_ts': end, 'bucket_s': step,
                  'retention_hours': _RETENTION_HOURS, 'known_since': None}
        if not self.path.exists():
            if self._unavailable.is_set():
                raise OSError('Dashboard history storage is unavailable')
            return result
        with closing(sqlite3.connect(self.path.as_uri() + '?mode=ro', uri=True, timeout=.4)) as db:
            first_step = _STEPS[0]
            cutoff = int(end - _RETENTION_SECONDS) // first_step * first_step
            earliest = db.execute('''SELECT first_ts FROM dashboard_buckets
                                     WHERE step = ? AND bucket >= ? AND last_ts <= ?
                                     ORDER BY bucket LIMIT 1''', (first_step, cutoff, end)).fetchone()
            if earliest is not None:
                result['known_since'] = earliest[0]
            rows = db.execute('''SELECT last_ts, gpu_id, metrics FROM dashboard_buckets
                                 WHERE step = ? AND bucket >= ? AND last_ts <= ? ORDER BY bucket''',
                              (step, start, end)).fetchall()
        for ts, gpu_id, encoded in rows:
            metrics = json.loads(encoded)
            row = {'ts': ts, **{key: values[0] for key, values in metrics.items()},
                   'value_ts': {key: values[1] for key, values in metrics.items()},
                   'min': {key: values[2] for key, values in metrics.items()},
                   'max': {key: values[3] for key, values in metrics.items()},
                   'peak_ts': {key: values[4] for key, values in metrics.items()}}
            if gpu_id is not None:
                row['gpu_id'] = gpu_id
            result['items'].append(row)
        return result
