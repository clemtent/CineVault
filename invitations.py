"""Public links and Windows activation for invitations and film shares."""

import hashlib
from pathlib import Path
import re
from secrets import token_urlsafe
from urllib.parse import parse_qs, quote, urlsplit

from flask import abort, jsonify, make_response, redirect, render_template_string, request

from server_i18n import request_lang, t

import publicip


_KINDS = {
    'list': ('cvList', re.compile(r'[A-Za-z0-9_-]{1,64}\Z'), 'Liste cinéma'),
    'room': ('cvRoom', re.compile(r'[A-Z0-9]{8}\Z'), 'Salon vidéo'),
    'jam': ('jam', re.compile(r'[A-Z0-9]{6}\Z'), 'Jam musical'),
}
_TMDB_REF = re.compile(r'[1-9][0-9]{0,9}\Z')
_LOCAL_FILM_REF = re.compile(r'p[0-9a-f]{32}\Z')
_LANDING = (Path(__file__).resolve().parent / 'templates' / 'invitation_landing.html').read_text(encoding='utf-8')
_LANDING_COPY = {
    'jam': ('Écoute avec tes amis.', 'Rejoins une écoute synchronisée et ajoute tes morceaux à la file.', 'Rejoindre le Jam'),
    'room': ('Regardez ensemble.', 'Rejoins le salon pour retrouver la lecture synchronisée.', 'Rejoindre le salon'),
    'list': ('Découvre la liste partagée.', 'Retrouve les films et séries qui ont été réunis pour toi.', 'Ouvrir la liste'),
    'film': ('Un film à découvrir.', 'Ouvre sa fiche avec ton compte CinéVault pour retrouver les détails et la lecture.', 'Ouvrir la fiche'),
}


def _normalize(code, kind):
    code = code.strip()
    if kind == 'jam':
        code = ''.join(code.split())
    if kind != 'list':
        code = code.upper()
    return code if _KINDS[kind][1].fullmatch(code) else ''


def invite_code(value, kind):
    """Accept the original code, an older website link or the canonical link."""
    if not isinstance(value, str) or len(value) > 2048:
        return ''
    value = value.strip()
    if '://' not in value:
        return _normalize(value, kind)
    try:
        url = urlsplit(value)
        if url.scheme == 'cinevault' and url.netloc == 'invite' and url.path == f'/{kind}' and not url.fragment:
            matches = parse_qs(url.query, max_num_fields=8).get('code', [])
            return _normalize(matches[0], kind) if len(matches) == 1 else ''
        if url.scheme not in ('http', 'https') or not url.hostname:
            return ''
        prefix = f'/invitation/{kind}/'
        if url.path.startswith(prefix):
            return _normalize(url.path.removeprefix(prefix), kind)
        parameter = _KINDS[kind][0]
        section = url.fragment if kind == 'jam' else url.query
        matches = parse_qs(section, max_num_fields=32).get(parameter, [])
        return _normalize(matches[0], kind) if len(matches) == 1 else ''
    except ValueError:
        return ''


def _windows_invitation(kind, escaped_code, origin):
    return f'cinevault://invite/{kind}?code={escaped_code}&server={quote(origin, safe="")}'


def invite_links(kind, code):
    code = _normalize(code, kind) if code else ''
    origin = publicip.public_url() if code else ''
    if not origin:
        return {'invite_url': '', 'windows_url': ''}
    escaped_code = quote(code, safe='')
    return {'invite_url': f'{origin}/invitation/{kind}/{escaped_code}',
            'windows_url': _windows_invitation(kind, escaped_code, origin)}


def _local_film_reference(path):
    return 'p' + hashlib.sha256(path.encode('utf-8')).hexdigest()[:32]


def _film_reference_valid(reference):
    return bool(_TMDB_REF.fullmatch(reference) or _LOCAL_FILM_REF.fullmatch(reference))


def _windows_film(reference, origin):
    return f'cinevault://film/{reference}?server={quote(origin, safe="")}'


def _film_links(reference):
    origin = publicip.public_url()
    if not origin:
        return jsonify(error='Adresse publique du serveur indisponible.'), 503
    return jsonify(web_url=f'{origin}/partage/film/{reference}', windows_url=_windows_film(reference, origin))


def _windows_browser():
    user_agent = request.user_agent.string
    return 'Windows' in user_agent and 'Electron/' not in user_agent


def _landing(kind, title, web_url, app_links, *, code=None, autostart=False):
    web = (web_url, t('Continuer dans le navigateur'), 'web')
    preferred = 'windows' if autostart else 'android' if 'Android' in request.user_agent.string else 'web'
    primary = next((link for link in app_links if link[2] == preferred), web)
    alternate = [link for link in app_links if link != primary]
    heading, description, action_title = (t(text) for text in _LANDING_COPY[kind])
    nonce = token_urlsafe(18) if autostart else ''
    response = make_response(render_template_string(
        _LANDING, kind=kind, title=t(title), heading=heading, description=description,
        lang=request_lang(), code_label=t('Code d’invitation'),
        launch_help=t('Si CinéVault ne s’ouvre pas, utilise le bouton Windows ou continue dans le navigateur.'),
        action_title=action_title, code=code, web=web, primary=primary, alternate=alternate, nonce=nonce,
    ))
    response.headers['Cache-Control'] = 'no-store'
    response.headers['Referrer-Policy'] = 'no-referrer'
    policy = "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'"
    if nonce:
        policy += f"; script-src 'nonce-{nonce}'"
    response.headers['Content-Security-Policy'] = policy
    return response


def register_invitation_route(app, current_user=None, resolve_movie=None, movie_catalog=None):
    @app.get('/invitation/<kind>/<code>')
    def invitation_landing(kind, code):
        if kind not in _KINDS:
            abort(404)
        code = _normalize(code, kind)
        if not code:
            abort(404)
        parameter, _, title = _KINDS[kind]
        origin = publicip.public_url()
        escaped = quote(code, safe='')
        marker = '#' if kind == 'jam' else '?'
        web_url = f'{origin}/{marker}{parameter}={escaped}'
        fallback = f'S.browser_fallback_url={quote(web_url, safe="")};' if origin else ''
        intent = (f'intent://invite/{kind}?code={escaped}#Intent;scheme=cinevault;'
                  f'package=com.cinevault.app;{fallback}end')
        app_links = [(intent, t('Ouvrir CinéVault sur Android'), 'android')]
        autostart = bool(origin and _windows_browser())
        if origin:
            windows_url = _windows_invitation(kind, escaped, origin)
            app_links.append((windows_url, t('Ouvrir CinéVault sur Windows'), 'windows'))
        return _landing(kind, title, web_url, app_links, code=code, autostart=autostart)

    @app.get('/partage/film/<reference>')
    def film_landing(reference):
        if not _film_reference_valid(reference):
            abort(404)
        origin = publicip.public_url()
        web_url = f'/?cvFilm={reference}&cvWeb=1'
        if not origin or not _windows_browser():
            response = redirect(web_url)
            response.headers['Cache-Control'] = 'no-store'
            return response
        return _landing('film', 'Film partagé', web_url,
                        [(_windows_film(reference, origin), t('Ouvrir CinéVault sur Windows'), 'windows')], autostart=True)

    @app.before_request
    def open_legacy_shared_film():
        if request.path != '/' or request.method != 'GET' or request.args.get('cvWeb') == '1' or not _windows_browser():
            return None
        references = request.args.getlist('cvFilm')
        if len(references) == 1 and _film_reference_valid(references[0]) and publicip.public_url():
            return film_landing(references[0])
        return None

    if current_user is None:
        return

    @app.get('/api/movie/<reference>/share')
    def share_catalog_film(reference):
        user = current_user()
        if not user:
            return jsonify(error='Connexion requise.'), 401
        if not _TMDB_REF.fullmatch(reference) or not resolve_movie(user, 'tmdb:' + reference):
            return jsonify(error='Film indisponible pour ce compte.'), 404
        return _film_links(reference)

    @app.post('/api/movies/share')
    def share_local_film():
        user = current_user()
        if not user:
            return jsonify(error='Connexion requise.'), 401
        data = request.get_json(silent=True)
        path = data.get('path') if isinstance(data, dict) else None
        if not isinstance(path, str) or not path or len(path) > 4096:
            return jsonify(error='Film invalide.'), 400
        movie = resolve_movie(user, path)
        if not movie or not movie['file_path']:
            return jsonify(error='Film indisponible pour ce compte.'), 404
        reference = str(movie.get('tmdb_id') or '')
        if not _TMDB_REF.fullmatch(reference):
            reference = _local_film_reference(movie['file_path'])
        return _film_links(reference)

    @app.get('/api/movies/share/<reference>')
    def resolve_shared_local_film(reference):
        user = current_user()
        if not user:
            return jsonify(error='Connexion requise.'), 401
        if _LOCAL_FILM_REF.fullmatch(reference):
            for movie in movie_catalog(user):
                path = movie['file_path']
                if path and _local_film_reference(path) == reference:
                    return jsonify(file_path=path)
        return jsonify(error='Film indisponible pour ce compte.'), 404
