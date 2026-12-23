"""Personal calendar backed by local history and cached TMDB air dates."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import date, datetime, timedelta
import sqlite3
import threading
import time

from flask import jsonify, request


class ViewingCalendar:
    def __init__(self, path, resolve, get_details, notices, allowed):
        self.path, self.resolve, self.get_details = path, resolve, get_details
        self.notices, self.allowed = notices, allowed
        self.lock = threading.Lock()
        self.cached, self.pending = {}, set()
        self.pool = ThreadPoolExecutor(3, 'cv-calendar')

    def db(self):
        db = sqlite3.connect(self.path, timeout=2)
        db.row_factory = sqlite3.Row
        db.execute('''CREATE TABLE IF NOT EXISTS cv_calendar_follows (
          user_id INTEGER NOT NULL, tmdb_id INTEGER NOT NULL, followed REAL NOT NULL,
          PRIMARY KEY(user_id,tmdb_id))''')
        return db

    def _schedule(self, ids):
        now = time.monotonic()
        with self.lock:
            dirty = [tid for tid in ids if tid not in self.pending and self.cached.get(tid, (0, None))[0] <= now]
            for tid in dirty[:max(0, 36 - len(self.pending))]:
                self.pending.add(tid)
                self.pool.submit(self._refresh, tid)

    def _refresh(self, tid):
        result = None
        try:
            result = self.get_details(tid) or None
        except Exception:
            pass
        finally:
            with self.lock:
                previous = self.cached.get(tid, (0, None))[1]
                self.cached[tid] = (time.monotonic() + (4*3600 if result else 600), result or previous)
                self.pending.discard(tid)
                if len(self.cached) > 300:
                    self.cached.pop(next(iter(self.cached)))

    def _show_events(self, tid):
        with self.lock:
            detail = self.cached.get(tid, (0, None))[1]
        if not detail:
            return []
        today = date.today()
        events = []
        for field in ('last_episode_to_air', 'next_episode_to_air'):
            ep = detail.get(field) or {}
            try:
                airing = date.fromisoformat(ep.get('air_date') or '')
            except (TypeError, ValueError):
                continue
            if not today-timedelta(days=14) <= airing <= today+timedelta(days=90):
                continue
            events.append({'kind': 'episode', 'date': airing.isoformat(), 'tmdb_id': tid,
                           'title': detail.get('name') or 'Série', 'episode_title': ep.get('name') or '',
                           'season': ep.get('season_number'), 'episode': ep.get('episode_number')})
        return list({(e['season'], e['episode']): e for e in events}.values())

    def register(self, app, get_user):
        @app.route('/api/me/calendar', methods=['GET', 'POST'])
        def viewing_calendar():
            user = get_user()
            if not user:
                return jsonify(error='Connexion requise'), 401
            series_allowed = self.allowed('series', user)
            if not series_allowed and (request.method == 'POST' or request.args.get('show_key')):
                return jsonify(error='Bibliothèque de séries indisponible'), 403
            uid = user['id']
            with closing(self.db()) as db, db:
                if request.method == 'POST':
                    payload = request.get_json(silent=True)
                    key = payload.get('show_key') if isinstance(payload, dict) else None
                    if not isinstance(key, str) or not 0 < len(key) <= 700 or not isinstance(payload.get('follow'), bool):
                        return jsonify(error='Série invalide'), 400
                    tid = self.resolve(key)
                    if not tid:
                        return jsonify(error='Série introuvable'), 404
                    if payload['follow']:
                        db.execute('BEGIN IMMEDIATE')
                        count = db.execute('SELECT count(*) FROM cv_calendar_follows WHERE user_id=?', (uid,)).fetchone()[0]
                        exists = db.execute('SELECT 1 FROM cv_calendar_follows WHERE user_id=? AND tmdb_id=?', (uid, tid)).fetchone()
                        if count >= 24 and not exists:
                            return jsonify(error='Tu suis déjà 24 séries.'), 409
                        db.execute('INSERT OR IGNORE INTO cv_calendar_follows VALUES (?,?,?)', (uid, tid, time.time()))
                    else:
                        db.execute('DELETE FROM cv_calendar_follows WHERE user_id=? AND tmdb_id=?', (uid, tid))
                    return jsonify(ok=True, following=payload['follow'])
                if request.args.get('show_key'):
                    tid = self.resolve(request.args.get('show_key')[:700])
                    followed = db.execute('SELECT 1 FROM cv_calendar_follows WHERE user_id=? AND tmdb_id=?', (uid, tid)).fetchone()
                    return jsonify(following=bool(followed))
                follows = recent = []
                if series_allowed:
                    follows = [r[0] for r in db.execute('SELECT tmdb_id FROM cv_calendar_follows WHERE user_id=? ORDER BY followed DESC', (uid,))]
                    recent = [r[0] for r in db.execute('''SELECT tmdb_id FROM watch_history WHERE user_id=? AND
                              media_type='episode' AND tmdb_id > 0 GROUP BY tmdb_id ORDER BY max(watched_at) DESC LIMIT 8''', (uid,))]
                requests = [dict(r) for r in db.execute('''SELECT title, id, status, updated_at, media_type
                            FROM movie_requests WHERE user_id=? AND status IN ('accepted','added') ORDER BY updated_at DESC LIMIT 25''', (uid,))]
            ids = list(dict.fromkeys(follows + recent))
            self._schedule(ids)
            events = [event for tid in ids for event in self._show_events(tid)]
            for row in requests:
                if self.allowed('series' if row['media_type'] in ('series','tv','episode') else 'movies', user):
                    changed = datetime.fromtimestamp(row['updated_at']).date() if row['updated_at'] else date.today()
                    events.append({'kind': 'request', 'title': row['title'], 'status': row['status'],
                                   'date': changed.isoformat()})
            with self.lock:
                loading = any(tid in self.pending for tid in ids)
            return jsonify(items=sorted(events, key=lambda e: e['date']), followed=follows, loading=loading)

    def start(self, get_user_by_id):
        def worker():
            while True:
                time.sleep(300)
                try:
                    with closing(self.db()) as db:
                        rows = db.execute('SELECT * FROM cv_calendar_follows ORDER BY followed DESC LIMIT 500').fetchall()
                    self._schedule(dict.fromkeys(r['tmdb_id'] for r in rows))
                    today = date.today().isoformat()
                    for row in rows:
                        user = get_user_by_id(row['user_id'])
                        if not user or not self.allowed('series', user):
                            continue
                        for event in self._show_events(row['tmdb_id']):
                            if event['date'] == today:
                                self.notices.calendar_episode(row['user_id'], event)
                except (OSError, sqlite3.Error):
                    continue
        threading.Thread(target=worker, name='cv-calendar-notifications', daemon=True).start()
