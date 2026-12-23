"""Public highlights from TMDB only. Never join these rows with the household catalog."""
import json
import logging
import re
import threading
import time

_CACHE = "public-cinema:day:v1"
_LIFETIME = 6 * 3600
# One edition per showcase language; the French one keeps its historical cache key.
LANGS = ("fr", "en")
_TMDB_LANG = {"fr": "fr-FR", "en": "en-US"}
_LOCKS = {lang: threading.Lock() for lang in LANGS}
_next_attempt = dict.fromkeys(LANGS, 0)
_IMAGE = re.compile(r"/[a-zA-Z0-9_-]+\.(?:jpg|png|webp)")
_VIDEO = re.compile(r"[a-zA-Z0-9_-]{11}")
log = logging.getLogger(__name__)


def _lang(lang):
    return lang if lang in LANGS else "fr"


def _cache_key(lang):
    return _CACHE if lang == "fr" else f"{_CACHE}:{lang}"


def _params(lang, params=None):
    """French calls keep their old parameters, so their TMDB cache entries stay valid."""
    return {**(params or {}), "language": _TMDB_LANG[lang]} if lang != "fr" else params


def _image(path):
    return path if isinstance(path, str) and _IMAGE.fullmatch(path) else ""


def _videos(info, lang="fr"):
    choices = []
    for video in (info.get("videos") or {}).get("results") or []:
        if (video.get("site") != "YouTube" or video.get("type") not in ("Trailer", "Teaser")
                or not _VIDEO.fullmatch(video.get("key") or "")):
            continue
        if video.get("iso_639_1") not in ("fr", "en"):
            continue
        choices.append(((video.get("iso_639_1") != lang, video["type"] != "Trailer", not video.get("official"),
                         lang == "fr" and "VF" not in (video.get("name") or "").upper()), video["key"]))
    choices.sort(key=lambda v: v[0])
    return list(dict.fromkeys(key for _, key in choices))[:4]


def _logo(client, info, lang):
    images = info.get("images") or {}
    if lang == "en":
        english = [lg for lg in images.get("logos") or [] if lg.get("iso_639_1") == "en"]
        if english:
            images = {**images, "logos": english}
    return _image(client._pick_logo(images))


def _entry(client, kind, item, lang="fr"):
    movie = kind == "movie"
    tid = item["id"]
    info = client._get(f"{kind}/{tid}", _params(lang, {
        "append_to_response": "videos,images,credits",
        "include_image_language": "fr,en,null",
        "include_video_language": "fr,en,null",
    }), max_age=86400) or {}
    artists = ([a for a in (info.get("credits") or {}).get("crew", []) if a.get("job") == "Director"]
               if movie else info.get("created_by") or [])
    mins = info.get("runtime") if movie else None
    duration = f"{mins // 60} h {mins % 60:02d}" if isinstance(mins, int) and mins > 0 else ""
    genre = next((g["name"] for g in info.get("genres") or [] if g.get("name")), "")
    return {
        "id": tid, "kind": kind, "title": item.get("title" if movie else "name"),
        "year": (item.get("release_date" if movie else "first_air_date") or "")[:4],
        "genre": genre, "duration": duration,
        "author": ", ".join(a["name"] for a in artists[:3] if a.get("name")),
        "story": (item.get("overview") or info.get("overview") or "")[:1400],
        "poster": _image(item.get("poster_path")), "scene": _image(item.get("backdrop_path")),
        "logo": _logo(client, info, lang),
        "videos": _videos(info, lang),
    }


def refresh(client, lang="fr"):
    lang = _lang(lang)
    groups = {}
    stamps = []
    for kind in ("movie", "tv"):
        endpoint = f"trending/{kind}/day"
        params = _params(lang)
        data = client._get(endpoint, params, max_age=_LIFETIME) or {}
        # _get can return old data during an outage. Keep its real fetch date.
        record = client.cache.get_api_cache_row(client.cache_key(endpoint, params))
        stamps.append(record[1] if record else int(time.time()))
        eligible = [row for row in data.get("results") or []
                    if not row.get("adult") and isinstance(row.get("id"), int)
                    and row.get("title" if kind == "movie" else "name")
                    and _image(row.get("poster_path")) and _image(row.get("backdrop_path"))]
        if not eligible:
            return None
        groups[kind] = eligible[:12]
    payload = {"updated": min(stamps)}
    for kind, items in groups.items():
        payload[kind] = [_entry(client, kind, item, lang) for item in items]
    client.cache.set_api_cache(_cache_key(lang), json.dumps(payload, ensure_ascii=False))
    return payload


def _background(client, lang):
    try:
        refresh(client, lang)
    except Exception:
        log.warning("Actualisation des tendances CinéVault (%s) indisponible", lang, exc_info=True)
    finally:
        _next_attempt[lang] = time.monotonic() + 300
        _LOCKS[lang].release()


def _edition(client, lang):
    try:
        data = json.loads(client.cache.get_api_cache(_cache_key(lang)) or "{}")
        if data.get("movie") and data.get("tv") and isinstance(data.get("updated"), int):
            return data
    except (ValueError, TypeError, AttributeError):
        pass
    return {}


def snapshot(client, lang="fr"):
    """Serve the previous complete edition while a single worker prepares the next.
    Until the first edition in a language exists, the French one is served (lang says which)."""
    lang = _lang(lang)
    data = _edition(client, lang)
    stale = time.time() - data.get("updated", 0) >= _LIFETIME
    lock = _LOCKS[lang]
    if stale and time.monotonic() >= _next_attempt[lang] and lock.acquire(blocking=False):
        threading.Thread(target=_background, args=(client, lang), name=f"public-cinema-{lang}",
                         daemon=True).start()
    served = lang
    if not data and lang != "fr":
        data, served = _edition(client, "fr"), "fr"
    return {**data, "lang": served, "refreshing": lock.locked(), "stale": stale}

