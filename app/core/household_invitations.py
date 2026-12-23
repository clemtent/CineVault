"""One-use invitation links for this server's local accounts and libraries."""

from collections import OrderedDict
import hashlib
import ipaddress
import json
import re
import secrets
import threading
import time
from urllib.parse import urlsplit

from app.core.library_access import LIBRARIES


_TOKEN = re.compile(r'[A-Za-z0-9_-]{43}')
_USERNAME = re.compile(r'[A-Za-z0-9_.-]{3,40}')
_EMAIL = re.compile(r"[A-Za-z0-9.!#$%&'*+/=_`{}|~^?-]{1,64}@[A-Za-z0-9.-]{1,189}")
_LABEL = re.compile(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?')
_EXPIRES_DAYS = (1, 3, 7)
_MAX_PENDING = 100
_MAX_PAST = 200
_DETAIL_COLUMNS = 'id,email,libraries,created_at,expires_at,accepted_at,revoked_at'


class InvitationError(ValueError):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def canonical_origin(raw):
    if (not isinstance(raw, str) or not raw.strip() or len(raw) > 2048
            or any(ch.isspace() or ord(ch) < 33 or ord(ch) == 127 or ch in '\\?#' for ch in raw)):
        return ''
    try:
        parsed = urlsplit(raw)
        host, port = parsed.hostname, parsed.port
        if (parsed.scheme not in ('http', 'https') or not host or port == 0
                or parsed.username is not None or parsed.path not in ('', '/')):
            return ''
        try:
            address = ipaddress.ip_address(host)
        except ValueError:
            host = host.rstrip('.').encode('idna').decode('ascii').lower()
            if len(host) > 253 or not all(_LABEL.fullmatch(label) for label in host.split('.')):
                return ''
        else:
            if address.is_unspecified or address.is_multicast or '%' in host:
                return ''
            host = f'[{address.compressed}]' if address.version == 6 else address.compressed
        default = 80 if parsed.scheme == 'http' else 443
        suffix = f':{port}' if port is not None and port != default else ''
        return f'{parsed.scheme}://{host}{suffix}'
    except (ValueError, UnicodeError):
        return ''


def public_origin():
    from publicip import public_url

    return canonical_origin(public_url()) or None


def _item(row, now):
    if row['accepted_at'] is not None:
        status = 'accepted'
    elif row['revoked_at'] is not None:
        status = 'revoked'
    else:
        status = 'expired' if row['expires_at'] <= now else 'pending'
    return {'id': row['id'], 'email': row['email'], 'library_access': json.loads(row['libraries']),
            'created_at': row['created_at'], 'expires_at': row['expires_at'], 'status': status,
            'accepted_at': row['accepted_at'], 'revoked_at': row['revoked_at']}


def _conditions(now):
    return ('accepted_at IS NULL AND revoked_at IS NULL AND expires_at > ?', (now,))


def list_invitations(db, *, clock=time.time, libraries=LIBRARIES):
    now = int(clock())
    rows = db._conn().execute(f'SELECT {_DETAIL_COLUMNS} FROM household_invitations ORDER BY id DESC').fetchall()
    return {'ok': True, 'items': [_item(row, now) for row in rows], 'public_origin': public_origin(),
            'libraries': libraries}


def create_invitation(db, payload, *, clock=time.time, libraries=LIBRARIES):
    if not isinstance(payload, dict):
        raise InvitationError(400, 'Les renseignements de l’invitation sont invalides.')
    supplied_origin = payload.get('origin')
    origin = canonical_origin(supplied_origin) if supplied_origin else public_origin()
    if not origin:
        raise InvitationError(400, 'Entre une adresse HTTP ou HTTPS utilisable par la personne invitée.')
    expires_days = payload.get('expires_days', 3)
    if type(expires_days) is not int or expires_days not in _EXPIRES_DAYS:
        raise InvitationError(400, 'Choisis une durée de 1, 3 ou 7 jours.')
    grants = payload.get('library_access')
    ids = {row['id'] for row in libraries}
    if not isinstance(grants, dict) or any(key not in ids or type(value) is not bool for key, value in grants.items()):
        raise InvitationError(400, 'Les accès aux bibliothèques sont invalides.')
    allowed = {key: grants.get(key, False) for key in ids}
    email = payload.get('email') or ''
    if not isinstance(email, str) or (email.strip() and not _EMAIL.fullmatch(email.strip())):
        raise InvitationError(400, 'L’adresse courriel est invalide.')
    now = int(clock())
    condition, cutoff = _conditions(now)
    token = secrets.token_urlsafe(32)
    digest = hashlib.sha256(token.encode('ascii')).hexdigest()
    with db._conn() as conn:
        conn.execute('BEGIN IMMEDIATE')
        if db.owner_setup_required():
            raise InvitationError(409, 'Crée d’abord le compte administrateur dans Régie.')
        conn.execute(f'''DELETE FROM household_invitations WHERE id IN (
            SELECT id FROM household_invitations WHERE NOT ({condition})
            ORDER BY id DESC LIMIT -1 OFFSET ?)''', (*cutoff, _MAX_PAST))
        pending = conn.execute(f'SELECT count(*) FROM household_invitations WHERE {condition}', cutoff).fetchone()[0]
        if pending >= _MAX_PENDING:
            raise InvitationError(409, 'Il y a déjà 100 invitations en attente.')
        record = conn.execute('''INSERT INTO household_invitations
            (token_hash,email,libraries,created_at,expires_at) VALUES (?,?,?,?,?)''',
            (digest, email.strip(), json.dumps(allowed, separators=(',', ':')), now, now + expires_days * 86400))
        row = conn.execute(f'SELECT {_DETAIL_COLUMNS} FROM household_invitations WHERE id=?',
                           (record.lastrowid,)).fetchone()
    return {'ok': True, 'invitation': _item(row, now), 'link': f'{origin}/rejoindre#{token}'}


def revoke_invitation(db, payload, *, clock=time.time):
    record_id = payload.get('id') if isinstance(payload, dict) else None
    if type(record_id) is not int or not 0 < record_id < 2**63:
        raise InvitationError(400, 'Invitation invalide.')
    now = int(clock())
    condition, cutoff = _conditions(now)
    with db._conn() as conn:
        conn.execute('BEGIN IMMEDIATE')
        changed = conn.execute(f'UPDATE household_invitations SET revoked_at=? WHERE id=? AND {condition}',
                               (now, record_id, *cutoff)).rowcount
        row = conn.execute(f'SELECT {_DETAIL_COLUMNS} FROM household_invitations WHERE id=?', (record_id,)).fetchone()
        if row is None:
            raise InvitationError(404, 'Cette invitation est introuvable.')
        if not changed and row['revoked_at'] is None:
            raise InvitationError(409, 'Cette invitation n’est plus en attente.')
    return {'ok': True, 'invitation': _item(row, now)}


def _active(conn, digest, now):
    condition, cutoff = _conditions(now)
    return conn.execute(f'SELECT id,libraries FROM household_invitations WHERE token_hash=? AND {condition}',
                        (digest, *cutoff)).fetchone()


def accept_invitation(db, payload, *, clock=time.time):
    if not isinstance(payload, dict):
        raise InvitationError(400, 'Les renseignements du compte sont invalides.')
    token = payload.get('token')
    if not isinstance(token, str) or not _TOKEN.fullmatch(token):
        raise InvitationError(410, 'Cette invitation est invalide ou n’est plus disponible.')
    digest = hashlib.sha256(token.encode('ascii')).hexdigest()
    conn = db._conn()
    if _active(conn, digest, int(clock())) is None:
        raise InvitationError(410, 'Cette invitation est invalide ou n’est plus disponible.')
    mode = payload.get('mode')
    username = payload.get('username')
    password = payload.get('password')
    if (mode not in ('create', 'existing') or not isinstance(username, str) or not 1 <= len(username.strip()) <= 128
            or not isinstance(password, str) or not 1 <= len(password) <= 128):
        raise InvitationError(400, 'Les renseignements du compte sont invalides.')
    username = username.strip()
    if mode == 'create':
        name = payload.get('display_name')
        if not _USERNAME.fullmatch(username):
            raise InvitationError(400, 'Utilise de 3 à 40 lettres, chiffres, points, tirets ou traits de soulignement.')
        if not isinstance(name, str) or not 1 <= len(name.strip()) <= 80 or len(password) < 8:
            raise InvitationError(400, 'Le nom affiché doit contenir de 1 à 80 caractères et le mot de passe au moins 8.')
        password_hash = db._account_password_hash(username, password)
    else:
        candidate = conn.execute('SELECT id,password_hash FROM users WHERE username=?', (username,)).fetchone()
        if candidate is None or not db._verify_pw(password, candidate['password_hash']):
            raise InvitationError(401, 'Identifiant ou mot de passe incorrect.')

    with conn:
        conn.execute('BEGIN IMMEDIATE')
        now = int(clock())
        invitation = _active(conn, digest, now)
        if invitation is None:
            raise InvitationError(410, 'Cette invitation est invalide ou n’est plus disponible.')
        grants = json.loads(invitation['libraries'])
        if mode == 'create':
            try:
                user_id = db._insert_user(conn, username, name, password_hash, '#64c8ff')
            except ValueError:
                raise InvitationError(409, 'Cet identifiant est déjà utilisé.') from None
        else:
            user_id = candidate['id']
            current = conn.execute('SELECT password_hash FROM users WHERE id=?', (user_id,)).fetchone()
            if current is None or current['password_hash'] != candidate['password_hash']:
                raise InvitationError(401, 'Identifiant ou mot de passe incorrect.')
            grants = {key: True for key, allowed in grants.items() if allowed}
        db._write_library_access(conn, user_id, grants)
        conn.execute('UPDATE household_invitations SET accepted_at=?,accepted_by=? WHERE id=?',
                     (now, user_id, invitation['id']))
    return user_id


class AcceptanceRate:
    """Bound password verification on the public redemption route."""

    def __init__(self, *, clock=time.monotonic):
        self._clock = clock
        self._attempts = OrderedDict()
        self._lock = threading.Lock()

    def allow(self, address, token):
        now = self._clock()
        keys = [('ip', str(address)[:100])]
        if isinstance(token, str) and _TOKEN.fullmatch(token):
            keys.append(('invite', hashlib.sha256(token.encode('ascii')).digest()))
        with self._lock:
            for key in list(self._attempts):
                if self._attempts[key][0] <= now:
                    del self._attempts[key]
            for key in keys:
                limit = 30 if key[0] == 'ip' else 15
                if self._attempts.get(key, (0, 0))[1] >= limit:
                    return False
            for key in keys:
                expiry, previous = self._attempts.get(key, (now + 600, 0))
                self._attempts[key] = (expiry, previous + 1)
                self._attempts.move_to_end(key)
            while len(self._attempts) > 1024:
                self._attempts.popitem(last=False)
        return True
