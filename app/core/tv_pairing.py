"""Short-lived, one-time approval for signing in on a television."""

from collections import defaultdict, deque
import re
import secrets
from threading import Lock
from time import monotonic

from flask import jsonify, request


def register(app, current_user, sign_in, client_ip, verification_origin, *, observe_sign_in=None):
    lock = Lock()
    sessions = {}
    codes = {}
    attempts = defaultdict(deque)
    lifetime = 300

    def cleanup(now):
        for token, entry in list(sessions.items()):
            if entry['until'] <= now:
                if codes.get(entry['code']) == token:
                    codes.pop(entry['code'])
                sessions.pop(token)
        for key, times in list(attempts.items()):
            while times and times[0] <= now - 60:
                times.popleft()
            if not times:
                attempts.pop(key)

    def limit(key, maximum, now):
        if key not in attempts and len(attempts) >= 1024:
            return False
        times = attempts[key]
        if len(times) >= maximum:
            return False
        times.append(now)
        return True

    def reply(data, status=200):
        return jsonify(data), status, {'Cache-Control': 'no-store'}

    def body():
        value = request.get_json(silent=True)
        return value if isinstance(value, dict) else {}

    @app.post('/api/auth/tv-pair/start')
    def tv_pair_start():
        name = str(body().get('device_name') or 'Android TV').strip()[:60]
        now = monotonic()
        with lock:
            cleanup(now)
            if len(sessions) >= 128 or not limit(('start', client_ip()), 5, now):
                return reply({'error': 'Trop de tentatives. Réessaie dans une minute.'}, 429)
            code = f'{secrets.randbelow(1_000_000):06d}'
            while code in codes:
                code = f'{secrets.randbelow(1_000_000):06d}'
            token = secrets.token_urlsafe(32)
            sessions[token] = {'until': now + lifetime, 'code': code, 'name': name, 'user': None}
            codes[code] = token
        return reply({'code': code, 'poll_token': token, 'expires_in': lifetime,
                      'verify_url': f'{verification_origin().rstrip("/")}/?tv_pair={code}'})

    @app.post('/api/auth/tv-pair/approve')
    def tv_pair_approve():
        user = current_user()
        if not user:
            return reply({'error': 'Connexion requise'}, 401)
        code = str(body().get('code', '')).strip()
        if not re.fullmatch(r'[0-9]{6}', code):
            return reply({'error': 'Entre le code à six chiffres affiché sur la TV.'}, 400)
        now = monotonic()
        with lock:
            cleanup(now)
            if not limit(('approve', user['id']), 8, now) or not limit(('approve-total',), 40, now):
                return reply({'error': 'Trop de tentatives. Réessaie dans une minute.'}, 429)
            token = codes.pop(code, None)
            if not token:
                return reply({'error': 'Ce code a expiré ou a déjà été utilisé.'}, 410)
            sessions[token]['user'] = user
            return reply({'ok': True, 'device_name': sessions[token]['name']})

    @app.post('/api/auth/tv-pair/poll')
    def tv_pair_poll():
        token = body().get('poll_token')
        if not isinstance(token, str) or len(token) != 43:
            return reply({'error': 'Code de connexion expiré'}, 410)
        with lock:
            cleanup(monotonic())
            entry = sessions.get(token)
            if not entry:
                return reply({'error': 'Code de connexion expiré'}, 410)
            if not entry['user']:
                return reply({'status': 'pending'})
            result = sign_in(entry['user'])
            sessions.pop(token)
        if result is None:
            return reply({'error': 'Code de connexion expiré'}, 410)
        if observe_sign_in is not None:
            try:
                observe_sign_in(entry['user'], entry['name'])
            except Exception:
                # La livraison du jeton ne dépend pas de l'audit de connexion.
                pass
        return reply({'status': 'approved', 'ok': True, **result})
