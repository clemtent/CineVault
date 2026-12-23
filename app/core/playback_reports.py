"""Playback reports and a bounded trace keyed by account and playback session."""

from collections import Counter, OrderedDict, deque
from contextlib import closing
import json
import math
import re
import sqlite3
import threading
import time

from flask import jsonify, request


def clean(value, size):
    value = str(value or '')
    value = re.sub(r'(?i)\b(?:https?://|file://|bearer\s+|(?:token|secret|password|tk)=)\S+', '[masqué]', value)
    return ' '.join(value.split())[:size]


def session_key(value):
    return value if isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9_-]{8,64}', value) else ''


def playback_timeline(events, now):
    if not isinstance(events, list):
        return []
    cleaned = []
    for event in events[:24]:
        if not isinstance(event, dict):
            continue
        kind = event.get('kind')
        if kind not in ('start', 'playing', 'buffer-empty', 'buffer-end', 'seek', 'error', 'mode', 'bandwidth'):
            continue
        age, position = event.get('age_ms'), event.get('position')
        if not isinstance(age, (int, float)) or not 0 <= age <= 86_400_000:
            continue
        if not isinstance(position, (int, float)) or not 0 <= position <= 86400:
            continue
        value = event.get('value')
        if kind in ('error', 'bandwidth'):
            value = value if isinstance(value, (int, float)) and 0 <= value <= 100000 else None
        else:
            value = clean(value, 32) if kind == 'mode' else None
        cleaned.append({'time': now - age / 1000, 'kind': kind, 'position': position, 'value': value})
    return cleaned


class Reports:
    def __init__(self, path):
        self.path = path
        self.traces = OrderedDict()
        self.lock = threading.Lock()

    def record(self, user_id, session, **fields):
        session = session_key(session)
        if not session:
            return
        with self.lock:
            key = (user_id, session)
            trace = self.traces.setdefault(key, deque(maxlen=16))
            self.traces.move_to_end(key)
            trace.append({'time': time.time(), **fields})
            while len(self.traces) > 512:
                self.traces.popitem(last=False)

    def _open(self):
        db = sqlite3.connect(self.path, timeout=2)
        db.execute('''CREATE TABLE IF NOT EXISTS playback_reports (
          id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
          created REAL NOT NULL, data TEXT NOT NULL)''')
        db.execute('CREATE INDEX IF NOT EXISTS playback_reports_user_time ON playback_reports(user_id, created)')
        return db

    def add(self, user, payload):
        session = session_key(payload.get('session_id'))
        with self.lock:
            trace = list(self.traces.get((user['id'], session), ()))
        position = payload.get('position')
        if not isinstance(position, (int, float)) or not math.isfinite(position):
            position = 0
        category = payload.get('category')
        if category not in ('video', 'audio', 'subtitles', 'buffering', 'other'):
            category = 'other'
        report = {'title': clean(payload.get('title'), 200) or 'Lecture', 'position': max(0, min(position, 86400)),
                  'device': clean(payload.get('device'), 64), 'audio': clean(payload.get('audio'), 96),
                  'subtitles': clean(payload.get('subtitles'), 96), 'mode': clean(payload.get('mode'), 64),
                  'category': category, 'note': clean(payload.get('note'), 380),
                  'account': clean(user.get('display_name') or user.get('username'), 60),
                  'session': session, 'trace': trace}
        now = time.time()
        report['timeline'] = playback_timeline(payload.get('timeline'), now)
        with closing(self._open()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            count = db.execute('SELECT count(*) FROM playback_reports WHERE user_id=? AND created>?',
                               (user['id'], now - 60)).fetchone()[0]
            if count >= 5:
                return None
            row = db.execute('INSERT INTO playback_reports(user_id,created,data) VALUES(?,?,?)',
                             (user['id'], now, json.dumps(report, ensure_ascii=False)))
            db.execute('DELETE FROM playback_reports WHERE id <= ? OR created < ?', (row.lastrowid - 1000, now - 90*86400))
            return row.lastrowid

    def recent(self):
        with closing(self._open()) as db:
            return [{'id': row[0], 'time': row[1], **json.loads(row[2])}
                    for row in db.execute('SELECT id,created,data FROM playback_reports ORDER BY id DESC LIMIT 30')]

    def health(self):
        now = time.time()
        result = []
        with closing(self._open()) as db:
            rows = [(created, json.loads(data)) for created, data in db.execute(
                'SELECT created,data FROM playback_reports WHERE created >= ? ORDER BY created DESC LIMIT 1000',
                (now - 30 * 86400,))]
        for days in (7, 30):
            categories, starts = Counter(), {}
            for created, report in rows:
                if created < now - days * 86400:
                    continue
                categories[report.get('category') or 'other'] += 1
                timeline = report.get('timeline') or []
                opened = next((event['time'] for event in timeline if event.get('kind') == 'start'), None)
                playing = next((event['time'] for event in timeline if event.get('kind') == 'playing'), None)
                if opened is not None and playing is not None and 0 <= playing - opened <= 180:
                    starts.setdefault(report.get('device') or 'Appareil inconnu', []).append(playing - opened)
            result.append({
                'days': days, 'total': sum(categories.values()),
                'categories': [{'kind': key, 'count': count} for key, count in categories.most_common()],
                'starts': sorted(({'device': key, 'samples': len(values),
                                   'average': round(sum(values) / len(values), 2)}
                                  for key, values in starts.items()),
                                 key=lambda item: item['average'], reverse=True)[:10],
            })
        return result

    def register(self, app, get_user):
        @app.post('/api/media/report')
        def playback_report():
            user = get_user()
            if not user:
                return jsonify(error='Connexion requise'), 401
            if request.content_length is None or request.content_length > 4096:
                return jsonify(error='Signalement trop volumineux'), 413
            payload = request.get_json(silent=True)
            if not isinstance(payload, dict):
                return jsonify(error='Signalement invalide'), 400
            try:
                report_id = self.add(user, payload)
            except sqlite3.OperationalError:
                return jsonify(error='Serveur occupé. Réessaie dans un instant.'), 503
            if report_id is None:
                return jsonify(error='Trop de signalements. Réessaie dans une minute.'), 429
            return jsonify(ok=True, id=report_id), 201
