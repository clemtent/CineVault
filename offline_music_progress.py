"""Compte et reprise d'un morceau téléchargé entre clients CinéVault."""

import math
import re
import sqlite3
import time
from contextlib import closing

from flask import jsonify, request


_TRACK = re.compile(r"[A-Za-z0-9_-]{1,160}\Z")


def register_offline_music_progress(app, get_user, db_path, track_exists=None):
    @app.route('/api/music/offline-progress/<tid>', methods=['GET', 'POST'])
    def offline_music_progress(tid):
        user = get_user()
        if not user:
            return jsonify(ok=False, error='auth'), 401
        if not _TRACK.fullmatch(tid) or (track_exists is not None and not track_exists(tid)):
            return jsonify(ok=False, error='track_not_found'), 404
        with closing(sqlite3.connect(db_path, timeout=3)) as connection:
            with connection:
                connection.execute('''CREATE TABLE IF NOT EXISTS offline_music_progress (
                    user_id INTEGER NOT NULL,
                    track_id TEXT NOT NULL,
                    position INTEGER NOT NULL,
                    duration INTEGER NOT NULL,
                    finished INTEGER NOT NULL,
                    client_ms INTEGER NOT NULL,
                    PRIMARY KEY (user_id, track_id)
                )''')
                applied = None
                if request.method == 'POST':
                    data = request.get_json(silent=True)
                    if not isinstance(data, dict):
                        return jsonify(ok=False, error='invalid_progress'), 400
                    try:
                        position = int(data['position'])
                        duration = int(data['duration'])
                        client_ts = float(data['client_ts'])
                        finished = data['finished']
                    except (KeyError, ValueError, TypeError, OverflowError):
                        return jsonify(ok=False, error='invalid_progress'), 400
                    if (not 0 <= position <= duration <= 7 * 86400 or duration < 1
                            or not math.isfinite(client_ts) or not 0 < client_ts <= time.time() + 300
                            or not isinstance(finished, bool)):
                        return jsonify(ok=False, error='invalid_progress'), 400
                    updated = connection.execute('''INSERT INTO offline_music_progress
                        (user_id, track_id, position, duration, finished, client_ms) VALUES (?, ?, ?, ?, ?, ?)
                        ON CONFLICT (user_id, track_id) DO UPDATE SET position=excluded.position,
                            duration=excluded.duration, finished=excluded.finished, client_ms=excluded.client_ms
                        WHERE excluded.client_ms > offline_music_progress.client_ms''',
                        (user['id'], tid, position, duration, finished, round(client_ts * 1000)))
                    applied = updated.rowcount == 1
                saved = connection.execute('''SELECT position, duration, finished, client_ms
                    FROM offline_music_progress WHERE user_id=? AND track_id=?''', (user['id'], tid)).fetchone()
                position, duration, finished, client_ms = saved or (0, 0, 0, 0)
        output = dict(ok=True, position=position, duration=duration, finished=bool(finished),
                      updated_at=client_ms / 1000, resume_at=0 if finished else position)
        if applied is not None:
            output['applied'] = applied
        response = jsonify(output)
        response.headers['Cache-Control'] = 'private, no-store'
        return response
