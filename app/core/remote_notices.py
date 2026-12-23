"""Account-scoped job cursor and opt-in encrypted browser notifications."""

from contextlib import closing
from importlib.util import find_spec
import json
import os
import re
import sqlite3
import threading
import time
from urllib.parse import urlsplit

from flask import jsonify, request


def _subscription(value):
    if not isinstance(value, dict):
        return None
    endpoint = value.get('endpoint')
    if not isinstance(endpoint, str) or len(endpoint) > 2048:
        return None
    try:
        uri = urlsplit(endpoint)
        host = uri.hostname or ''
        valid_host = host in ('fcm.googleapis.com', 'updates.push.services.mozilla.com', 'web.push.apple.com') or host.endswith('.notify.windows.com')
        if (not valid_host or uri.scheme != 'https' or uri.port not in (None, 443)
                or uri.username or uri.password or uri.fragment or not uri.path.startswith('/')):
            return None
    except ValueError:
        return None
    keys = value.get('keys')
    if not isinstance(keys, dict):
        return None
    for field, length in (('p256dh', 87), ('auth', 22)):
        key = keys.get(field)
        if not isinstance(key, str) or len(key.rstrip('=')) != length or not re.fullmatch(r'[A-Za-z0-9_-]+={0,2}', key):
            return None
    return {'endpoint': endpoint, 'keys': {k: keys[k].rstrip('=') for k in ('p256dh', 'auth')}}


class RemoteNotices:
    def __init__(self, store):
        self.store = store
        self.public_key = os.getenv('CV_WEB_PUSH_PUBLIC_KEY', '').strip()
        self.private_key = os.getenv('CV_WEB_PUSH_PRIVATE_KEY', '').strip()
        self.contact = os.getenv('CV_WEB_PUSH_CONTACT', '').strip()
        self.enabled = bool(self.public_key and self.private_key and self.contact and find_spec('pywebpush'))

    def db(self):
        db = self.store.connect()
        db.execute('''CREATE TABLE IF NOT EXISTS cv_web_push (
          endpoint TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
          subscription TEXT NOT NULL, cursor INTEGER NOT NULL, checked REAL NOT NULL)''')
        return db

    @staticmethod
    def _cursor(db, uid, after):
        max_id = db.execute('SELECT coalesce(max(id),0) FROM cv_notifications WHERE user_id=?', (uid,)).fetchone()[0]
        count = 0 if after < 0 else db.execute('''SELECT count(*) FROM cv_notifications WHERE user_id=?
            AND id>? AND deleted_at IS NULL AND read_at IS NULL AND
            (source='calendar' OR (source='request' AND state IN ('accepted','added')))''', (uid, after)).fetchone()[0]
        return max(max_id, after), count

    def register(self, app, get_user):
        @app.get('/api/notifications/mobile')
        def mobile_notices():
            user = get_user()
            if not user:
                return jsonify(error='Connexion requise'), 401
            try:
                after = min(2**63-1, int(request.args.get('after', -1)))
            except ValueError:
                return jsonify(error='Curseur invalide'), 400
            with closing(self.store.connect()) as db:
                cursor, count = self._cursor(db, user['id'], after)
            return jsonify(cursor=cursor, count=count)

        @app.route('/api/notifications/push', methods=['GET', 'POST', 'DELETE'])
        def web_notices():
            user = get_user()
            if not user:
                return jsonify(error='Connexion requise'), 401
            if request.method == 'GET':
                return jsonify(enabled=self.enabled, public_key=self.public_key if self.enabled else '')
            if (request.content_length or 0) > 4096:
                return jsonify(error='Abonnement trop volumineux'), 413
            data = request.get_json(silent=True)
            if not isinstance(data, dict):
                return jsonify(error='Abonnement invalide'), 400
            uid = user['id']
            with closing(self.db()) as db, db:
                if request.method == 'DELETE':
                    db.execute('DELETE FROM cv_web_push WHERE user_id=? AND endpoint=?', (uid, str(data.get('endpoint') or '')[:2048]))
                    return jsonify(ok=True)
                if not self.enabled:
                    return jsonify(error='Notifications Web à configurer sur le serveur.'), 503
                subscription = _subscription(data)
                if not subscription:
                    return jsonify(error='Abonnement invalide'), 400
                db.execute('BEGIN IMMEDIATE')
                cursor, _ = self._cursor(db, uid, -1)
                db.execute('''INSERT INTO cv_web_push VALUES (?,?,?,?,0) ON CONFLICT(endpoint) DO UPDATE SET
                  user_id=excluded.user_id, subscription=excluded.subscription,
                  cursor=CASE WHEN excluded.user_id=cv_web_push.user_id THEN cv_web_push.cursor ELSE excluded.cursor END''',
                    (subscription['endpoint'], uid, json.dumps(subscription), cursor))
                db.execute('DELETE FROM cv_web_push WHERE user_id=? AND endpoint IN (SELECT endpoint FROM cv_web_push WHERE user_id=? ORDER BY rowid DESC LIMIT -1 OFFSET 12)', (uid, uid))
            return jsonify(ok=True)

    def start(self):
        if not self.enabled:
            return
        threading.Thread(target=self._loop, name='cv-web-push', daemon=True).start()

    def _loop(self):
        from pywebpush import WebPushException, webpush
        from requests import Session

        class PushSession(Session):
            def post(self, *args, **kwargs):
                return super().post(*args, **{**kwargs, 'allow_redirects': False})

        with PushSession() as session:
            while True:
                time.sleep(30)
                try:
                    with closing(self.db()) as db:
                        rows = db.execute('SELECT * FROM cv_web_push ORDER BY checked LIMIT 32').fetchall()
                    for row in rows:
                        with closing(self.db()) as db, db:
                            cursor, count = self._cursor(db, row['user_id'], row['cursor'])
                            db.execute('UPDATE cv_web_push SET checked=? WHERE endpoint=? AND user_id=?', (time.time(), row['endpoint'], row['user_id']))
                        if count:
                            try:
                                webpush(json.loads(row['subscription']), data=json.dumps({'count': count}),
                                        vapid_private_key=self.private_key, vapid_claims={'sub': self.contact},
                                        requests_session=session, timeout=6, ttl=3600)
                            except WebPushException as error:
                                status = getattr(error.response, 'status_code', None)
                                if status in (404, 410):
                                    with closing(self.db()) as db, db:
                                        db.execute('DELETE FROM cv_web_push WHERE endpoint=? AND user_id=?', (row['endpoint'], row['user_id']))
                                continue
                            except Exception:
                                continue
                        if cursor > row['cursor']:
                            with closing(self.db()) as db, db:
                                db.execute('UPDATE cv_web_push SET cursor=? WHERE endpoint=? AND user_id=?', (cursor, row['endpoint'], row['user_id']))
                except sqlite3.Error:
                    continue
