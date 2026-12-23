"""Complète en arrière-plan les métadonnées des demandes déjà enregistrées."""
import json
import re


def _cached(tmdb, endpoint, params=None):
    row = tmdb.cache.get_api_cache_row(tmdb.cache_key(endpoint, params))
    if row is None:
        return {}
    try:
        data = json.loads(row[0])
    except (TypeError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _pick(data, *keys):
    for key in keys:
        value = data.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    return ''


def _metadata(english, localized):
    original = _pick(english, 'original_title', 'original_name') or _pick(localized, 'original_title', 'original_name')
    title_en = _pick(english, 'title', 'name')
    if not title_en and localized.get('original_language') == 'en':
        title_en = original
    poster = _pick(localized, 'poster_path') or _pick(english, 'poster_path')
    if not re.fullmatch(r'/[A-Za-z0-9_-]+\.(?:jpg|jpeg|png|webp)', poster, flags=re.IGNORECASE):
        poster = ''
    date = _pick(localized, 'release_date', 'first_air_date') or _pick(english, 'release_date', 'first_air_date')
    year = re.match(r'([0-9]{4})-', date)
    imdb_id = ''
    for details in (english, localized):
        external_ids = details.get('external_ids')
        value = _pick(details, 'imdb_id') or (_pick(external_ids, 'imdb_id') if isinstance(external_ids, dict) else '')
        if re.fullmatch(r'tt[0-9]{5,12}', value):
            imdb_id = value
            break
    return {'original_title': original, 'title_en': title_en, 'poster_path': poster,
            'year': int(year[1]) if year else 0, 'imdb_id': imdb_id}


def fill_request_metadata(db, tmdb, rows, *, network_budget=8):
    """Les demandes du même titre se partagent une lecture du cache et un seul appel TMDB."""
    details = {}
    attempted = set()
    english_params = {'language': 'en-US'}
    checked_count = 0
    for row in rows:
        kind = 'tv' if row['media_type'] == 'tv' else 'movie'
        endpoint = f'{kind}/{int(row["tmdb_id"])}'
        if endpoint not in details:
            details[endpoint] = (_cached(tmdb, endpoint, english_params), _cached(tmdb, endpoint))
        english, localized = details[endpoint]
        fields = _metadata(english, localized)
        needs_network = any(not row.get(key) and not fields[key]
                            for key in ('original_title', 'title_en', 'poster_path', 'year'))
        if needs_network and endpoint not in attempted and len(attempted) < network_budget:
            attempted.add(endpoint)
            try:
                response = tmdb._get(endpoint, english_params)
            except Exception:
                response = None
            if isinstance(response, dict) and response:
                details[endpoint] = (response, localized)
                fields = _metadata(response, localized)
        checked = not needs_network or endpoint in attempted
        if checked or any(value and not row.get(key) for key, value in fields.items()):
            db.fill_request_metadata(row['id'], fields, checked=checked)
        checked_count += int(checked)
    return checked_count
