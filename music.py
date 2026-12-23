"""music.py — Bibliothèque MUSIQUE de CinéVault (façon Spotify).

Toute la musique est sur D:\\Musique, rangée par Artiste\\Album\\pistes (.m4a/.mp3/.flac…),
avec les tags embarqués (titre, artiste, album, pochette) + un .lrc (paroles synchronisées)
à côté de chaque piste.

On scanne une fois (en fond) → cache/music.db, puis on sert :
  /api/music/status                  → avancement du scan + compteurs
  /api/music/artists                 → liste des artistes (avec compteurs + pochette)
  /api/music/albums?artist=          → albums (d'un artiste, ou tous)
  /api/music/album?key=              → pistes d'un album
  /api/music/search?q=               → recherche titres/artistes/albums
  /api/music/stream/<id>             → flux audio (Range supporté)
  /api/music/cover/<id>              → pochette (tags ou dossier), cachée
  /api/music/lyrics/<id>             → paroles .lrc (brut, le client parse le LRC)

Intégration server.py :
    from music import register_music_routes, prefetch_music
    register_music_routes(app)
    prefetch_music()
"""
from __future__ import annotations

import concurrent.futures
from contextlib import closing
import csv
import hashlib
import io
import json
import os
import math
import re
import sqlite3
import threading
import time
import unicodedata
import urllib.parse
import urllib.request
from pathlib import Path
import media_stream

from app.core.lyrics_timing import empty_lyrics, plain_lyrics, read_sidecar_lyrics, LyricsFormatError
from app.core import music_lyrics_catalog as _lyrics_catalog
from app.core import music_lyrics_alignment as _lyrics_alignment
import music_vinyl_metadata as _vinyl_metadata

from music_catalog import (artist_names, track_credits, init_catalog, sync_catalog,
                           clean_duplicates, recover_pending, resolve_id, QUARANTINE,
                           canonical_album_artist, album_key, resolve_album_keys,
                           equivalent_artist_keys)

from flask import Response, abort, jsonify, redirect, request, send_file

try:
    import mutagen
    from mutagen.mp4 import MP4
    _MUTAGEN_OK = True
except Exception:
    _MUTAGEN_OK = False

from app.core.library_sources import paths as _source_paths, under as _under_source_roots
from app.core import library_sources as _library_sources
if _library_sources.PACKAGED:
    # Paquet autonome : le premier dossier ajouté par l'utilisateur, sinon un dossier
    # « media » du serveur (vide) — jamais les partages de l'installation d'origine.
    _MEDIA_HOME = Path(__file__).resolve().parent / "media"
    MUSIC_ROOT = os.environ.get("CV_MUSIC_ROOT") or _library_sources.first_path("music", str(_MEDIA_HOME / "Musique"))
    VIDEO_ROOT = os.environ.get("CV_MUSICVIDEO_ROOT") or _library_sources.first_path("clips", str(_MEDIA_HOME / "Clips"))
else:
    MUSIC_ROOT = os.environ.get("CV_MUSIC_ROOT", r"\\MON-SERVEUR\musiques")
    VIDEO_ROOT = os.environ.get("CV_MUSICVIDEO_ROOT", r"\\MON-SERVEUR\music Vidéo")
MUSIC_ROOTS = _source_paths("music", [MUSIC_ROOT])
VIDEO_ROOTS = _source_paths("clips", [VIDEO_ROOT])
_BASE      = Path(__file__).resolve().parent
MUSIC_DB   = _BASE / "cache" / "music.db"
COVER_DIR  = _BASE / "cache" / "music_covers"
VTHUMB_DIR = _BASE / "cache" / "music_vthumbs"
ARTIST_DIR = _BASE / "cache" / "music_artists"          # photos d'artistes téléchargées (offline)
ALBUMART_DIR = _BASE / "cache" / "music_albumart"       # pochettes d'album récupérées (Deezer) pour les albums sans image
ARTIST_CACHE = _BASE / "cache" / "artist_profile_cache.json"
BILLBOARD_CACHE = _BASE / "cache" / "billboard_hot100.json"   # tendance US (Billboard Hot 10, hebdo)
CHARTS_DIR   = _BASE / "cache" / "charts"                     # palmarès (Deezer chart/playlist par pays/genre, ~12h)
LYRICS_DIR   = _BASE / "cache" / "music_lyrics"               # paroles récupérées (secours sans .lrc)

# ── Profil d'artiste (photo/bannière/bio/abonnés/genre) — agrégé de 5 sources ──
# Clés : variable d'environnement, sinon clés perso de ce PC (absentes de la version publique).
from app.core.api_keys import key as _api_key
_GENIUS_TOKEN = _api_key("GENIUS_TOKEN", "CV_GENIUS_TOKEN")
_LASTFM_KEY   = _api_key("LASTFM_KEY", "CV_LASTFM_KEY")
_AUDIODB_KEY  = os.environ.get("CV_AUDIODB_KEY", "2")
_artist_cache: dict = {}
_artist_lock = threading.Lock()
_artist_inflight: dict = {}    # name_key -> threading.Event (évite les fetchs concurrents en double)
_LASTFM_SKIP = {
    "seen live", "favorites", "favorite", "awesome", "love", "spotify", "beautiful", "good", "best",
    "masterpiece", "amazing", "cool", "male vocalists", "female vocalists", "singer-songwriter",
    "usa", "uk", "american", "british", "french", "00s", "90s", "80s", "70s", "60s", "10s",
}


def _http_json(url, timeout=6, headers=None):
    try:
        h = {"User-Agent": "CineVault/1.0"}
        if headers:
            h.update(headers)
        req = urllib.request.Request(url, headers=h)
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if resp.status != 200:
                return None
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


def _fallback_lyrics(artist, title):
    """Paroles NON synchronisées (secours pour les titres sans .lrc), avec cache disque.
    Source : lyrics.ovh (gratuit, sans clé). Les échecs sont marqués (.miss) pour ne pas
    re-tenter en boucle (une nouvelle tentative au plus toutes les 24 h)."""
    artist = (artist or "").strip(); title = (title or "").strip()
    if not title:
        return ""
    try:
        LYRICS_DIR.mkdir(parents=True, exist_ok=True)
    except Exception:
        pass
    key = hashlib.md5(("%s|%s" % (artist, title)).lower().encode("utf-8")).hexdigest()[:16]
    hit = LYRICS_DIR / (key + ".txt"); miss = LYRICS_DIR / (key + ".miss")
    if hit.exists():
        try: return hit.read_text(encoding="utf-8", errors="replace")
        except Exception: return ""
    if miss.exists() and (time.time() - miss.stat().st_mtime) < 86400:
        return ""
    txt = ""
    try:
        d = _http_json("https://api.lyrics.ovh/v1/%s/%s" % (urllib.parse.quote(artist), urllib.parse.quote(title)),
                       timeout=8)
        txt = ((d or {}).get("lyrics") or "").strip()
    except Exception:
        txt = ""
    try:
        (hit if txt else miss).write_text(txt, encoding="utf-8")
    except Exception:
        pass
    return txt


def _af_deezer(name):
    try:
        data = _http_json(f"https://api.deezer.com/search/artist?q={urllib.parse.quote(name)}&limit=5")
        if not data or not data.get("data"):
            return None
        items = data["data"]
        exact = next((a for a in items if (a.get("name") or "").strip().lower() == name.strip().lower()), items[0])
        pic = exact.get("picture_xl") or exact.get("picture_big") or exact.get("picture_medium") or exact.get("picture")
        if not pic or "artist/0/picture" in (pic or ""):
            return None
        return {"image": pic, "hero_image": pic, "followers": exact.get("nb_fan", 0),
                "external_url": exact.get("link") or "", "source": "deezer"}
    except Exception:
        return None


def _af_audiodb(name):
    data = _http_json(f"https://www.theaudiodb.com/api/v1/json/{_AUDIODB_KEY}/search.php?s={urllib.parse.quote(name)}")
    if not data or not data.get("artists"):
        return None
    items = data["artists"]
    exact = next((a for a in items if (a.get("strArtist") or "").strip().lower() == name.strip().lower()), items[0])
    website = (exact.get("strWebsite") or "").strip()
    if website and not website.startswith("http"):
        website = "https://" + website
    try:
        followers = int(exact.get("intFans") or 0)
    except Exception:
        followers = 0
    hero = (exact.get("strArtistFanart") or exact.get("strArtistFanart2") or exact.get("strArtistFanart3")
            or exact.get("strArtistFanart4") or exact.get("strArtistThumb"))
    return {"image": exact.get("strArtistThumb") or hero, "hero_image": hero, "followers": followers,
            "bio": exact.get("strBiographyFR") or exact.get("strBiographyEN") or "",
            "genre": exact.get("strGenre") or exact.get("strStyle") or "", "external_url": website, "source": "audiodb"}


def _af_wikipedia(name):
    title = urllib.parse.quote(name.replace(" ", "_"))
    data = _http_json(f"https://fr.wikipedia.org/api/rest_v1/page/summary/{title}")
    if not data:
        data = _http_json(f"https://en.wikipedia.org/api/rest_v1/page/summary/{title}")
    if not data or data.get("type") == "disambiguation":
        return None
    return {"bio": data.get("extract") or "",
            "bio_url": (data.get("content_urls") or {}).get("desktop", {}).get("page") or "",
            "image": (data.get("thumbnail") or {}).get("source") or (data.get("originalimage") or {}).get("source"),
            "hero_image": (data.get("originalimage") or {}).get("source") or (data.get("thumbnail") or {}).get("source"),
            "source": "wikipedia"}


def _af_genius(name):
    try:
        search = _http_json(f"https://api.genius.com/search?q={urllib.parse.quote(name)}",
                            headers={"Authorization": f"Bearer {_GENIUS_TOKEN}"})
        hits = (search or {}).get("response", {}).get("hits", [])
        if not hits:
            return None
        nl = name.strip().lower()
        ad0 = None
        for hit in hits[:5]:
            a = hit.get("result", {}).get("primary_artist", {})
            if (a.get("name") or "").strip().lower() == nl:
                ad0 = a; break
        ad0 = ad0 or hits[0].get("result", {}).get("primary_artist", {})
        if not ad0:
            return None
        image = ad0.get("image_url")
        aid = ad0.get("id")
        if aid:
            detail = _http_json(f"https://api.genius.com/artists/{aid}", headers={"Authorization": f"Bearer {_GENIUS_TOKEN}"})
            ad = (detail or {}).get("response", {}).get("artist", {})
            if ad:
                image = ad.get("image_url") or image
                header = ad.get("header_image_url") or image
                fol = ad.get("followers_count") or 0
                return {"image": image, "hero_image": header or image,
                        "followers": int(fol) if fol else 0, "external_url": ad.get("url") or "", "source": "genius"}
        return {"image": image, "hero_image": image, "followers": 0, "source": "genius"}
    except Exception:
        return None


def _af_lastfm_genre(name):
    try:
        data = _http_json("https://ws.audioscrobbler.com/2.0/"
                          f"?method=artist.gettoptags&artist={urllib.parse.quote(name)}"
                          f"&api_key={_LASTFM_KEY}&format=json&autocorrect=1")
        tags = (data or {}).get("toptags", {}).get("tag", [])
        if isinstance(tags, dict):
            tags = [tags]
        for t in tags:
            nm = (t.get("name") or "").strip()
            if nm and nm.lower() not in _LASTFM_SKIP:
                return nm.title()
        return ""
    except Exception:
        return ""


def _rapidapi_json(host, path, timeout=15, retries=3, backoff=0.4):
    """GET RapidAPI → JSON, avec ré-essais. spotify23 renvoie ~80% de 500 transitoires
    (corps vide, réponse immédiate) → on ré-essaie beaucoup, le backoff est plafonné."""
    import http.client
    if not _RAPIDAPI_KEY:                   # aucune clé RapidAPI sur cette installation
        return None
    for i in range(retries):
        try:
            conn = http.client.HTTPSConnection(host, timeout=timeout)
            conn.request("GET", path, headers={"x-rapidapi-key": _RAPIDAPI_KEY, "x-rapidapi-host": host,
                                               "Content-Type": "application/json"})
            r = conn.getresponse()
            body = r.read().decode("utf-8", "replace")
            try: conn.close()
            except Exception: pass
            if r.status == 200 and body:
                try: return json.loads(body)
                except Exception: return None
            if r.status in (401, 403, 429):     # quota/abonnement/auth → inutile de réessayer
                return None
        except Exception:
            pass
        time.sleep(min(backoff * (i + 1), 0.8))
    return None


def _spotify_artist(name):
    """Données SPOTIFY d'un artiste (auditeurs mensuels, bannière HD, avatar HD, top tracks)."""
    d = _rapidapi_json("spotify23.p.rapidapi.com",
                       f"/search/?q={urllib.parse.quote(name)}&type=artists&limit=1&offset=0", retries=18)
    items = ((d or {}).get("artists") or {}).get("items") or []
    if not items:
        return None
    try:
        aid = items[0]["data"]["uri"].split(":")[-1]
    except Exception:
        return None
    o = _rapidapi_json("spotify23.p.rapidapi.com", f"/artist_overview/?id={aid}", retries=18)
    art = ((o or {}).get("data") or {}).get("artist") or {}
    if not art:
        return None
    vis = art.get("visuals") or {}

    def _big(im):
        ss = (im or {}).get("sources") or []
        return max(ss, key=lambda x: x.get("width", 0)).get("url", "") if ss else ""
    stats = art.get("stats") or {}
    tt = ((art.get("discography") or {}).get("topTracks") or {}).get("items") or []
    return {
        "id": aid,
        "monthly_listeners": stats.get("monthlyListeners") or 0,
        "followers": stats.get("followers") or 0,
        "header": _big(vis.get("headerImage")),
        "avatar": _big(vis.get("avatarImage")),
        "top": [t["track"]["name"] for t in tt if (t.get("track") or {}).get("name")],
    }


# ── PALMARÈS (charts Deezer) : mondial + pays + genres, chacun ~50 titres ──────
# (key, nom affiché, sous-titre, type, ref)  type "chart"=/chart/{genre_id}  "pl"=/playlist/{id}
# IDs de playlists = « Deezer Charts » officiels (vérifiés le 1 juil 2026).
_CHART_DEFS = [
    ("monde",     "Top Monde",       "Classement mondial",   "chart", 0),
    ("france",    "Top France",      "Palmarès France",      "pl", 1109890291),
    ("usa",       "Top USA",         "Palmarès États-Unis",  "pl", 1313621735),
    ("canada",    "Top Canada",      "Palmarès Canada",      "pl", 1652248171),
    ("uk",        "Top Royaume-Uni", "Palmarès UK",          "pl", 1111142221),
    ("bresil",    "Top Brésil",      "Palmarès Brésil",      "pl", 1111141961),
    ("allemagne", "Top Allemagne",   "Palmarès Allemagne",   "pl", 1111143121),
    ("italie",    "Top Italie",      "Palmarès Italie",      "pl", 1116187241),
    ("espagne",   "Top Espagne",     "Palmarès Espagne",     "pl", 1116190041),
    ("mexique",   "Top Mexique",     "Palmarès Mexique",     "pl", 1111142361),
    ("paysbas",   "Top Pays-Bas",    "Palmarès Pays-Bas",    "pl", 1266971851),
    ("japon",     "Top Japon",       "Palmarès Japon",       "pl", 1362508955),
    ("australie", "Top Australie",   "Palmarès Australie",   "pl", 1313616925),
    ("pop",       "Top Pop",         "Le meilleur de la pop","chart", 132),
    ("hiphop",    "Top Hip-Hop",     "Rap & hip-hop",        "chart", 116),
    ("dance",     "Top Dance",       "Dance & électro",      "chart", 113),
    ("rock",      "Top Rock",        "Rock du moment",       "chart", 152),
    ("rnb",       "Top R&B",         "R&B & soul",           "chart", 165),
]
_CHART_BY_KEY = {d[0]: d for d in _CHART_DEFS}


def _chart_fetch(key, limit=50):
    """Lecture immédiate du dernier relevé ; renouvellement réseau hors serveur."""
    return _chart_snapshot(key,limit).get('entries',[])


def _chart_snapshot(key,limit=50):
    if key not in _CHART_BY_KEY:return {"entries":[]}
    from music_charts import service
    return service(_BASE,_CHART_DEFS).snapshot(key,limit)


def _deezer_chart(limit=50):
    """Compat : Top Monde (= palmarès « monde »)."""
    return _chart_fetch("monde", limit)


def _match_chart_to_library(entries):
    """Associe des entrées de palmarès à la bibliothèque (match titre + artiste STRICT) →
    les titres possédés reçoivent id + pochette locale (jouables), les autres gardent cover_url."""
    c = _conn()
    by_title = {}
    for r in c.execute("SELECT id, title, primary_artist, merge_key, has_cover, artist, album, album_key, duration, has_lrc FROM tracks").fetchall():
        nt = _norm_title(r["title"])
        if nt:
            by_title.setdefault(nt, []).append(r)
    c.close()
    out = []
    for e in entries:
        nt = _norm_title(e["title"]); am = _merge_key(e["artist"])
        match = next((r for r in (by_title.get(nt) or []) if r["merge_key"] and am
                      and r["merge_key"]==am), None)
        out.append({
            "rank": e["rank"], "title": e["title"], "artist": match["artist"] if match else e["artist"], "cover_url": e.get("cover_url", ""),
            "album": match["album"] if match else "", "album_key": match["album_key"] if match else "",
            "duration": match["duration"] if match else 0, "has_lrc": bool(match and match["has_lrc"]),
            "id": match["id"] if match else "",
            "cover_id": (match["id"] if (match and match["has_cover"]) else ""),
            "in_library": bool(match),
        })
    return out


def _billboard_hot100(limit=50):
    """Billboard Hot 100 (top `limit`, plafonné à 10 sur ce forfait), caché par SEMAINE.
    Renvoie {"week": "YYYY-MM-DD", "entries": [ {rank,title,artist,last_week,peak,weeks,trend}, ... ]}."""
    import datetime as _dt
    today = _dt.date.today()
    sat = today - _dt.timedelta(days=(today.weekday() - 5) % 7)   # samedi <= aujourd'hui (Billboard date au samedi)
    try:
        if BILLBOARD_CACHE.exists():
            cached = json.loads(BILLBOARD_CACHE.read_text(encoding="utf-8"))
            if cached.get("week") in (sat.isoformat(), (sat - _dt.timedelta(days=7)).isoformat()) and cached.get("entries"):
                return {"week": cached["week"], "entries": cached["entries"][:limit]}
    except Exception:
        pass
    for cand in (sat, sat - _dt.timedelta(days=7)):              # semaine courante, sinon la précédente
        week = cand.isoformat()
        d = _rapidapi_json("billboard-api2.p.rapidapi.com", f"/hot-100?date={week}&range=1-{limit}", retries=5)
        content = (d or {}).get("content") or {}
        entries = []
        for k, v in content.items():
            if not isinstance(v, dict):
                continue
            try:
                rank = int(str(v.get("rank") or k))
            except Exception:
                continue
            entries.append({
                "rank": rank,
                "title": (v.get("title") or "").strip(),
                "artist": (v.get("artist") or "").strip(),
                "last_week": v.get("last week"),
                "peak": v.get("peak position"),
                "weeks": v.get("weeks on chart"),
                "trend": (v.get("detail") or "").strip(),        # up / down / same / new / re-entry
            })
        entries.sort(key=lambda e: e["rank"])
        if entries:
            try:
                BILLBOARD_CACHE.write_text(json.dumps({"week": week, "entries": entries}, ensure_ascii=False),
                                           encoding="utf-8")
            except Exception:
                pass
            return {"week": week, "entries": entries[:limit]}
    return {"week": sat.isoformat(), "entries": []}


def _build_artist_profile(name):
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        fd, fa, fw, fg, fge, fsp = (ex.submit(_af_deezer, name), ex.submit(_af_audiodb, name),
                                    ex.submit(_af_wikipedia, name), ex.submit(_af_genius, name),
                                    ex.submit(_af_lastfm_genre, name), ex.submit(_spotify_artist, name))
        deezer = fd.result() or {}; audiodb = fa.result() or {}; wiki = fw.result() or {}
        genius = fg.result() or {}; genre = fge.result() or ""; sp = fsp.result() or {}
    return {
        "name": name,
        # SPOTIFY prioritaire pour l'avatar (HD) et la BANNIÈRE (header)
        "image": sp.get("avatar") or deezer.get("image") or audiodb.get("image") or genius.get("image") or wiki.get("image"),
        "hero_image": (sp.get("header") or audiodb.get("hero_image") or genius.get("hero_image") or deezer.get("hero_image")
                       or wiki.get("hero_image") or sp.get("avatar") or deezer.get("image") or audiodb.get("image")
                       or genius.get("image") or wiki.get("image")),
        # AUDITEURS MENSUELS Spotify (vrai chiffre) ; sinon fans Deezer
        "monthly_listeners": sp.get("monthly_listeners") or 0,
        "followers": max(sp.get("followers", 0) or 0, deezer.get("followers", 0) or 0,
                         audiodb.get("followers", 0) or 0, genius.get("followers", 0) or 0),
        "genre": genre or audiodb.get("genre") or "",
        "bio": audiodb.get("bio") or wiki.get("bio") or "",
        "bio_url": wiki.get("bio_url") or "",
        "external_url": audiodb.get("external_url") or deezer.get("external_url") or genius.get("external_url") or "",
        "spotify_top": sp.get("top") or [],
        "has_profile": bool(deezer or audiodb or wiki or genius or sp),
        "fetched_at": time.time(),
    }


def _artist_cache_load():
    global _artist_cache
    try:
        if ARTIST_CACHE.exists():
            d = json.loads(ARTIST_CACHE.read_text(encoding="utf-8"))
            if isinstance(d, dict):
                _artist_cache = d
    except Exception:
        pass


def _artist_cache_save():
    try:
        ARTIST_CACHE.write_text(json.dumps(_artist_cache, ensure_ascii=False), encoding="utf-8")
    except Exception:
        pass


def _get_artist_profile(name, allow_fetch=True):
    """Profil d'artiste avec cache disque. allow_fetch=False → ne renvoie que le cache (rapide, offline)."""
    key = (name or "").strip().lower()
    if not key:
        return None
    ev = None; leader = False
    now = time.time()
    with _artist_lock:
        cached = _artist_cache.get(key)
        if cached:
            sp_ok = (cached.get("monthly_listeners") or 0) > 0
            has_img = cached.get("image") or not cached.get("has_profile")
            # cache pleinement valide = Spotify a répondu (auditeurs mensuels réels)
            if sp_ok and has_img:
                return cached
            # Spotify a échoué (l'API renvoie ~80% de 500) → on re-tente, mais pas en boucle :
            # au plus une nouvelle tentative toutes les 2 h par artiste.
            if (now - (cached.get("fetched_at") or 0)) < 7200:
                return cached
        if not allow_fetch:
            return cached
        ev = _artist_inflight.get(key)
        if ev is None:                       # on est le 1er → on fait le fetch
            ev = threading.Event(); _artist_inflight[key] = ev; leader = True
    if not leader:                           # un autre fetch est en cours → on l'attend (évite les doublons Spotify)
        ev.wait(timeout=35)
        with _artist_lock:
            return _artist_cache.get(key) or cached
    prof = _build_artist_profile(name)
    with _artist_lock:
        _artist_cache[key] = prof
        _artist_inflight.pop(key, None)
    ev.set()
    threading.Thread(target=_artist_cache_save, daemon=True).start()
    return prof


def _artist_img_path(name):
    return ARTIST_DIR / (hashlib.md5((name or "").strip().lower().encode("utf-8")).hexdigest()[:16] + ".jpg")


def _ensure_artist_img(name):
    """Télécharge la photo d'artiste sur disque (cache offline, comme les pochettes). Renvoie le chemin ou None."""
    p = _artist_img_path(name)
    if p.exists() and p.stat().st_size > 0:
        return p
    prof = _get_artist_profile(name)
    url = (prof or {}).get("image")
    if not url:
        return None
    try:
        ARTIST_DIR.mkdir(parents=True, exist_ok=True)
        req = urllib.request.Request(url, headers={"User-Agent": "CineVault/1.0"})
        with urllib.request.urlopen(req, timeout=8) as resp:
            data = resp.read()
        if data:
            p.write_bytes(data)
            return p
    except Exception:
        pass
    return None


def _album_art_path(artist, album):
    key = ((artist or "") + "|" + (album or "")).strip().lower()
    return ALBUMART_DIR / (hashlib.md5(key.encode("utf-8")).hexdigest()[:16] + ".jpg")


def _ensure_album_art(artist, album):
    """Pochette d'album récupérée sur Deezer (pour les albums sans image), cachée sur disque."""
    if not album:
        return None
    p = _album_art_path(artist, album)
    if p.exists():
        return p if p.stat().st_size > 0 else None
    url = None
    try:
        q = urllib.parse.quote(f'artist:"{artist}" album:"{album}"' if artist else album)
        data = _http_json(f"https://api.deezer.com/search/album?q={q}&limit=3")
        items = (data or {}).get("data") or []
        if not items and artist:
            data = _http_json(f"https://api.deezer.com/search/album?q={urllib.parse.quote(artist + ' ' + album)}&limit=3")
            items = (data or {}).get("data") or []
        if items:
            al = items[0]
            url = al.get("cover_xl") or al.get("cover_big") or al.get("cover_medium") or al.get("cover")
    except Exception:
        url = None
    ALBUMART_DIR.mkdir(parents=True, exist_ok=True)
    if not url:
        try: p.write_bytes(b"")   # marqueur "rien trouvé" → on ne re-cherche pas en boucle
        except Exception: pass
        return None
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "CineVault/1.0"})
        with urllib.request.urlopen(req, timeout=8) as resp:
            d = resp.read()
        if d:
            p.write_bytes(d); return p
    except Exception:
        pass
    return None

# ── ENRICHISSEMENT métadonnées : Deezer (pochette HD + genre + année) + Shazam (audio) ──
_RAPIDAPI_KEY = _api_key("RAPIDAPI_KEY", "CV_RAPIDAPI_KEY")
# API OFFICIELLE Spotify (Client-Credentials) — pour importer les playlists de PLUS de 100 titres
# de façon FIABLE (l'embed plafonne à 100, RapidAPI est mort). Identifiants d'une app gratuite
# (developer.spotify.com/dashboard). On les lit depuis les variables d'env CV_SPOTIFY_ID /
# CV_SPOTIFY_SECRET, SINON depuis cache/spotify.json (NON versionné → le secret ne fuite pas dans
# git). Vide = repli sur l'embed (100 titres max).
def _load_spotify_creds():
    cid = os.environ.get("CV_SPOTIFY_ID", "")
    sec = os.environ.get("CV_SPOTIFY_SECRET", "")
    if not (cid and sec):
        try:
            d = json.loads((_BASE / "cache" / "spotify.json").read_text(encoding="utf-8"))
            cid = cid or (d.get("id") or "")
            sec = sec or (d.get("secret") or "")
        except Exception:
            pass
    return cid, sec
_SPOTIFY_ID, _SPOTIFY_SECRET = _load_spotify_creds()
_spotify_tok = {"t": "", "exp": 0.0}
_SHAZAM_CAP_FILE = _BASE / "cache" / "shazam_quota.json"
_SHAZAM_DAILY_CAP = int(os.environ.get("CV_SHAZAM_CAP", "90"))
try:
    import shazamio  # local, illimité (lit le fichier) — optionnel
    _SHAZAMIO_OK = True
except Exception:
    _SHAZAMIO_OK = False


_similar_cache: dict = {}

def _deezer_related(name):
    """Artistes similaires (Deezer related) → [{name, image}]. Caché en mémoire."""
    key = (name or "").strip().lower()
    if not key:
        return []
    if key in _similar_cache:
        return _similar_cache[key]
    out = []
    try:
        data = _http_json(f"https://api.deezer.com/search/artist?q={urllib.parse.quote(name)}&limit=1")
        items = (data or {}).get("data") or []
        if items and items[0].get("id"):
            rel = _http_json(f"https://api.deezer.com/artist/{items[0]['id']}/related?limit=12")
            for a in (rel or {}).get("data", []):
                img = a.get("picture_xl") or a.get("picture_big") or a.get("picture_medium")
                if a.get("name") and img and "artist/0/" not in img:
                    out.append({"name": a["name"], "image": img})
    except Exception:
        out = []
    _similar_cache[key] = out
    return out


def _norm_title(t):
    """Normalise un titre pour le matcher (« Espresso (feat. X) » == « Espresso »).

    UNICODE-AWARE : garde le cyrillique / CJK / coréen / arabe (\\W en Py3 est unicode).
    Avant, `[^a-z0-9]` supprimait TOUT caractère non-latin → un titre russe/chinois/coréen
    devenait '' et n'était JAMAIS matché à l'import (« il trouve pas les noms russes… »).
    NFKC replie pleine/demi-chasse + formes composées/décomposées (fréquent entre les tags
    du fichier et les métadonnées Spotify), casefold() plie la casse même hors ASCII."""
    s = unicodedata.normalize('NFKC', (t or "")).casefold()
    s = re.sub(r'[\(\[].*?[\)\]]', '', s)
    s = re.sub(r'\b(feat|ft|remaster(?:ed)?|version|deluxe|live|acoustic|remix|sped up|slowed)\b.*', '', s)
    return re.sub(r'[\W_]+', '', s)


# ── IMPORT de playlist externe (lien Spotify / Deezer) → matché à la bibliothèque ──────────
def _follow_redirect(url):
    """Résout un lien COURT de partage (spotify.link, deezer.page.link…) vers son URL finale."""
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.geturl() or ""
    except Exception:
        return ""


def _parse_playlist_url(url):
    """(source, id) depuis un lien/URI Spotify ou Deezer (web, appli, ou lien COURT), sinon
    (None, None). Gère : open.spotify.com/…/playlist/ID (+ intl-xx/, /user/…/, ?si=…),
    l'URI d'appli `spotify:playlist:ID`, deezer.com/…/playlist/ID, et les liens courts
    (spotify.link/…, deezer.page.link/…) via suivi de redirection."""
    u = (url or "").strip()
    # URI d'appli Spotify (bouton « Partager » du mobile → « Copier le lien Spotify »).
    m = re.search(r'spotify:playlist:([A-Za-z0-9]+)', u)
    if m:
        return ("spotify", m.group(1))
    # URL web Spotify — tolère un préfixe intl-xx/ ou /user/<nom>/ avant playlist/.
    m = re.search(r'open\.spotify\.com/(?:[^/?]+/){0,3}playlist/([A-Za-z0-9]+)', u)
    if m:
        return ("spotify", m.group(1))
    m = re.search(r'deezer\.com/(?:[^/?]+/){0,3}playlist/(\d+)', u)
    if m:
        return ("deezer", m.group(1))
    # Lien COURT de partage (appli mobile) → on suit la redirection puis on re-parse l'URL finale.
    if re.search(r'(spotify\.link|spotify\.app\.link|deezer\.page\.link|dzr\.page\.link|link\.deezer\.com)/', u):
        real = _follow_redirect(u)
        if real and real != u:
            return _parse_playlist_url(real)
    return (None, None)


def _spotify_api_token():
    """Jeton Client-Credentials de l'API OFFICIELLE Spotify (si CV_SPOTIFY_ID/SECRET définis),
    caché ~1 h. Permet d'importer les playlists de TOUTE taille (paginé), contrairement à
    l'embed plafonné à 100. Renvoie '' si pas d'identifiants."""
    if not _SPOTIFY_ID or not _SPOTIFY_SECRET:
        return ""
    now = time.time()
    if _spotify_tok["t"] and _spotify_tok["exp"] > now + 30:
        return _spotify_tok["t"]
    try:
        import base64
        auth = base64.b64encode(f"{_SPOTIFY_ID}:{_SPOTIFY_SECRET}".encode()).decode()
        data = urllib.parse.urlencode({"grant_type": "client_credentials"}).encode()
        req = urllib.request.Request("https://accounts.spotify.com/api/token", data=data,
                                     headers={"Authorization": f"Basic {auth}",
                                              "Content-Type": "application/x-www-form-urlencoded"})
        d = json.loads(urllib.request.urlopen(req, timeout=12).read().decode())
        _spotify_tok["t"] = d.get("access_token") or ""
        _spotify_tok["exp"] = now + int(d.get("expires_in", 3600))
        return _spotify_tok["t"]
    except Exception:
        return ""


def _spotify_api_playlist(pid):
    """Playlist Spotify via l'API OFFICIELLE (paginée → TOUTE taille, fiable). (nom, tracks)
    ou (None, []) si pas d'identifiants ou échec."""
    tok = _spotify_api_token()
    if not tok:
        return (None, [])
    try:
        hdr = {"Authorization": f"Bearer {tok}"}
        req = urllib.request.Request(f"https://api.spotify.com/v1/playlists/{pid}?fields=name", headers=hdr)
        name = json.loads(urllib.request.urlopen(req, timeout=12).read().decode()).get("name") or ""
        tracks, offset = [], 0
        for _ in range(25):                                   # jusqu'à 2500 titres
            u = (f"https://api.spotify.com/v1/playlists/{pid}/tracks?limit=100&offset={offset}"
                 "&fields=items(track(name,artists(name))),next")
            req = urllib.request.Request(u, headers=hdr)
            d = json.loads(urllib.request.urlopen(req, timeout=15).read().decode())
            for it in (d.get("items") or []):
                tr = (it or {}).get("track") or {}
                nm = tr.get("name") or ""
                arts = tr.get("artists") or []
                artist = ", ".join(a.get("name", "") for a in arts if isinstance(a, dict))
                if nm:
                    tracks.append((nm, artist))
            if not d.get("next"):
                break
            offset += 100
        return (name, tracks)
    except Exception:
        return (None, [])


def _spotify_embed_playlist(pid):
    """Playlist Spotify PUBLIQUE via la page /embed (JSON __NEXT_DATA__) — SANS clé API et
    FIABLE (contrairement à RapidAPI spotify23 qui renvoie ~80% de 500). (nom, [(titre,
    artiste), …]) ou (None, []) si échec. Plafonné à ~100 titres (limite de l'embed)."""
    try:
        req = urllib.request.Request(
            f"https://open.spotify.com/embed/playlist/{pid}",
            headers={"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"})
        html = urllib.request.urlopen(req, timeout=15).read().decode("utf-8", "replace")
        m = re.search(r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', html, re.S)
        if not m:
            return (None, [])
        data = json.loads(m.group(1)) or {}
        ent = (((data.get("props") or {}).get("pageProps") or {}).get("state") or {}) \
            .get("data", {}).get("entity", {}) or {}
        name = ent.get("name") or ent.get("title") or ""
        tracks = []
        for t in (ent.get("trackList") or []):
            title = (t.get("title") or "").strip()
            artist = (t.get("subtitle") or "").strip()
            if title:
                tracks.append((title, artist))
        return (name, tracks)
    except Exception:
        return (None, [])


def _fetch_playlist(src, pid):
    """(nom, [(titre, artiste), ...]) dans l'ORDRE de la playlist externe."""
    if src == "deezer":
        d = _http_json(f"https://api.deezer.com/playlist/{pid}") or {}
        name = d.get("title") or ""
        tracks = [((t.get("title") or ""), ((t.get("artist") or {}).get("name") or ""))
                  for t in ((d.get("tracks") or {}).get("data") or [])]
        return (name, tracks)
    # SPOTIFY : 0) API OFFICIELLE si identifiants configurés → paginée, TOUTE taille (FIABLE).
    name, tracks = _spotify_api_playlist(pid)
    if tracks:
        return (name, tracks)
    # 1) sinon la page /embed (sans clé) — PLAFONNÉE à ~100 titres.
    name, tracks = _spotify_embed_playlist(pid)
    # Si l'embed rend PILE 100 (plafond → il en manque au-delà) OU 0, on tente RapidAPI (paginé,
    # mais souvent mort) pour la playlist complète, et on garde la liste LA PLUS LONGUE.
    if len(tracks) == 100 or not tracks:
        rname, rtracks = _spotify_rapidapi_playlist(pid)
        if len(rtracks) > len(tracks):
            return (rname or name, rtracks)
    return (name, tracks)


def _spotify_rapidapi_playlist(pid):
    """Playlist Spotify via RapidAPI spotify23 (paginé jusqu'à ~500 titres). Souvent en échec
    (~80% de 500 transitoires) → utilisé seulement pour dépasser les 100 titres de l'embed."""
    name = ""
    meta = _rapidapi_json("spotify23.p.rapidapi.com", f"/playlist/?id={pid}", retries=8)
    if isinstance(meta, dict):
        name = meta.get("name") or ""
    tracks, offset = [], 0
    for _ in range(5):                                   # jusqu'à ~500 titres
        d = _rapidapi_json("spotify23.p.rapidapi.com",
                           f"/playlist_tracks/?id={pid}&offset={offset}&limit=100", retries=10)
        items = (d or {}).get("items") or []
        if not items:
            break
        for it in items:
            tr = (it or {}).get("track") or {}
            title = tr.get("name") or ""
            arts = tr.get("artists") or []
            artist = (arts[0].get("name") if arts and isinstance(arts[0], dict) else "") or ""
            if title:
                tracks.append((title, artist))
        if len(items) < 100:
            break
        offset += 100
    return (name, tracks)


def _match_lib(c, title, artist):
    """Trouve l'id du titre LOCAL correspondant (même artiste principal + titre normalisé)."""
    nt = _norm_title(title)
    if not nt:
        return None
    # 1er artiste = on coupe SEULEMENT sur la virgule (le vrai séparateur Spotify) — PAS sur
    # « & » ni « / » qui font partie de noms d'artistes (Au/Ra, AC/DC, Simon & Garfunkel) et
    # cassaient le match (ex. « Au/Ra » → « Au » → titre perdu à l'import).
    a0 = (artist or "").split(",")[0].strip()
    mk = _merge_key(a0)
    if not mk:
        return None
    rows = c.execute("SELECT id, title FROM tracks WHERE id IN (SELECT track_id FROM track_artists WHERE artist_key=?)", (mk,)).fetchall()
    # 1) match EXACT du titre normalisé (le cas courant).
    for r in rows:
        if _norm_title(r["title"]) == nt:
            return r["id"]
    # 2) SECOURS (même artiste déjà garanti) : l'un contient l'autre, à condition que le
    #    plus court fasse ≥5 caractères normalisés → rattrape « Titre (Sped Up) » vs « Titre »,
    #    remix non listés, etc. sans risquer un faux positif court.
    for r in rows:
        rt = _norm_title(r["title"])
        if rt and min(len(rt), len(nt)) >= 5 and (nt in rt or rt in nt):
            return r["id"]
    return None


def _deezer_artist_top_titles(name):
    """Titres les + populaires d'un artiste (classement Deezer) → liste ordonnée de titres."""
    try:
        d = _http_json(f"https://api.deezer.com/search/artist?q={urllib.parse.quote(name)}&limit=1")
        items = (d or {}).get("data") or []
        if not items or not items[0].get("id"):
            return []
        top = _http_json(f"https://api.deezer.com/artist/{items[0]['id']}/top?limit=25")
        return [t.get("title") for t in (top or {}).get("data", []) if t.get("title")]
    except Exception:
        return []


def _deezer_track_info(artist, title):
    """Cherche un titre sur Deezer → {album, pochette HD, genre, année}. Aucune clé requise.
    SÛR : n'accepte le résultat que si l'ARTISTE correspond (évite les faux matchs)."""
    try:
        q = urllib.parse.quote((f"{artist} {title}").strip()[:140])
        data = _http_json(f"https://api.deezer.com/search?q={q}&limit=6")
        items = (data or {}).get("data") or []
        if not items:
            return None
        tl = (title or "").strip().lower()
        amk = _merge_key(artist)
        # exige une correspondance d'ARTISTE (sinon on n'applique rien → pas de Vivaldi sur (G)I-DLE)
        cands = [x for x in items if amk and _merge_key((x.get("artist") or {}).get("name") or "") == amk]
        if not cands:
            return None
        best = next((x for x in cands if (x.get("title") or "").strip().lower() == tl), cands[0])
        al = best.get("album") or {}
        info = {"album": al.get("title") or "", "album_id": al.get("id"), "year": "", "genre": "",
                "cover": al.get("cover_xl") or al.get("cover_big") or al.get("cover_medium") or ""}
        if al.get("id"):
            ad = _http_json(f"https://api.deezer.com/album/{al['id']}")
            if ad:
                info["year"] = (ad.get("release_date") or "")[:4]
                gl = ((ad.get("genres") or {}).get("data") or [])
                info["genre"] = (gl[0].get("name") if gl else "") or ""
        return info
    except Exception:
        return None


def _shazam_quota_left():
    import datetime as _dt
    today = _dt.date.today().isoformat()
    try:
        d = json.loads(_SHAZAM_CAP_FILE.read_text(encoding="utf-8")) if _SHAZAM_CAP_FILE.exists() else {}
    except Exception:
        d = {}
    if d.get("date") != today:
        d = {"date": today, "used": 0}
    return max(0, _SHAZAM_DAILY_CAP - int(d.get("used", 0))), d


def _shazam_quota_bump(d):
    d["used"] = int(d.get("used", 0)) + 1
    try:
        _SHAZAM_CAP_FILE.write_text(json.dumps(d), encoding="utf-8")
    except Exception:
        pass


def _extract_segment(path, start=45, dur=8):
    """Extrait un court extrait audio (mono 16kHz) au milieu du morceau, pour la reconnaissance."""
    try:
        import subprocess, tempfile
        out = Path(tempfile.gettempdir()) / f"cv_shz_{hashlib.md5(path.encode()).hexdigest()[:10]}.mp3"
        nw = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
        subprocess.run([FFMPEG, "-y", "-ss", str(start), "-t", str(dur), "-i", path,
                        "-ac", "1", "-ar", "16000", "-f", "mp3", str(out)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=nw, timeout=30)
        return out if out.exists() and out.stat().st_size > 0 else None
    except Exception:
        return None


def _shazam_recognize(path):
    """Reconnaît un fichier audio → {title, artist, album?, cover?}. shazamio (local) sinon RapidAPI (capé)."""
    seg = _extract_segment(path)
    # 1) shazamio (local, pas de quota) si installé
    if _SHAZAMIO_OK and seg:
        try:
            import asyncio
            from shazamio import Shazam
            async def _go():
                return await Shazam().recognize(str(seg))
            out = asyncio.new_event_loop().run_until_complete(_go())
            tr = (out or {}).get("track") or {}
            if tr.get("title"):
                return {"title": tr.get("title"), "artist": tr.get("subtitle") or "",
                        "cover": (tr.get("images") or {}).get("coverarthq") or (tr.get("images") or {}).get("coverart") or ""}
        except Exception:
            pass
    # 2) RapidAPI (capé 90/jour) — 2 hôtes en secours l'un de l'autre
    left, q = _shazam_quota_left()
    if not seg or left <= 0 or not _RAPIDAPI_KEY:
        return None
    import base64
    b64 = base64.b64encode(seg.read_bytes()).decode("ascii")
    for host in ("shazam-api-free.p.rapidapi.com", "shazam-api6.p.rapidapi.com"):
        try:
            import http.client
            conn = http.client.HTTPSConnection(host, timeout=20)
            conn.request("POST", "/shazam/recognize/", "upload_file=" + urllib.parse.quote(b64),
                         {"x-rapidapi-key": _RAPIDAPI_KEY, "x-rapidapi-host": host,
                          "Content-Type": "application/x-www-form-urlencoded"})
            resp = json.loads(conn.getresponse().read().decode("utf-8"))
            tr = (resp or {}).get("track") or {}
            if tr.get("title"):
                _shazam_quota_bump(q)
                return {"title": tr.get("title"), "artist": tr.get("subtitle") or "",
                        "cover": (tr.get("images") or {}).get("coverarthq") or (tr.get("images") or {}).get("coverart") or ""}
        except Exception:
            continue
    _shazam_quota_bump(q)
    return None

_enrich_state = {"running": False, "done": 0, "total": 0, "fixed": 0, "covers": 0, "phase": "", "shazam": 0}


def _enrich_run(limit=400, use_shazam=False):
    """Complète pochette HD + genre + année (Deezer) sur les titres incomplets. use_shazam :
    reconnaît AUSSI l'audio (shazamio/RapidAPI capé) pour corriger les titres introuvables."""
    _enrich_state.update(running=True, done=0, fixed=0, covers=0, shazam=0, phase="Deezer")
    c = _conn()

    def _apply(r, info):
        upd = {}
        if (not r["genre"]) and info.get("genre"):
            upd["genre"] = info["genre"]
        if (not r["year"]) and info.get("year"):
            upd["year"] = info["year"]
        if not r["has_cover"] and info.get("cover"):
            try:
                req = urllib.request.Request(info["cover"], headers={"User-Agent": "CineVault/1.0"})
                with urllib.request.urlopen(req, timeout=8) as resp:
                    img = resp.read()
                if img:
                    (COVER_DIR / f"{r['id']}.img").write_bytes(img)
                    upd["has_cover"] = 1; _enrich_state["covers"] += 1
            except Exception:
                pass
        if upd:
            c.execute(f"UPDATE tracks SET {', '.join(k + '=?' for k in upd)} WHERE id=?", list(upd.values()) + [r["id"]])
            _enrich_state["fixed"] += 1

    try:
        COVER_DIR.mkdir(parents=True, exist_ok=True)
        # 1) Passe DEEZER : titres jamais tentés ET incomplets (idempotent : marqués enriched=1)
        rows = c.execute("""SELECT id, path, title, artist, primary_artist, has_cover, genre, year
            FROM tracks WHERE COALESCE(enriched,0)=0 AND (has_cover=0 OR genre IS NULL OR genre='' OR year IS NULL OR year='')
            ORDER BY has_cover ASC, id LIMIT ?""", (limit,)).fetchall()
        # 2) Passe SHAZAM (si demandée) : encore incomplets, jamais shazamés, dans la limite du quota
        shz = []
        if use_shazam:
            left, _ = _shazam_quota_left()
            if left > 0:
                shz = c.execute("""SELECT id, path, title, artist, primary_artist, has_cover, genre, year
                    FROM tracks WHERE COALESCE(enriched,0)=1 AND COALESCE(shazam_tried,0)=0
                      AND (has_cover=0 OR genre IS NULL OR genre='' OR year IS NULL OR year='')
                    ORDER BY id LIMIT ?""", (left,)).fetchall()
        _enrich_state["total"] = len(rows) + len(shz)
        for r in rows:
            if not _enrich_state["running"]:
                break
            _enrich_state["done"] += 1
            info = _deezer_track_info((r["primary_artist"] or r["artist"] or "").strip(), (r["title"] or "").strip())
            if info:
                _apply(r, info)
            c.execute("UPDATE tracks SET enriched=1 WHERE id=?", (r["id"],))
            if _enrich_state["done"] % 15 == 0:
                c.commit()
        c.commit()
        _enrich_state["phase"] = "Shazam"
        for r in shz:
            if not _enrich_state["running"]:
                break
            _enrich_state["done"] += 1
            rec = _shazam_recognize(r["path"])
            if rec and rec.get("title"):
                _enrich_state["shazam"] += 1
                info = _deezer_track_info(rec.get("artist") or (r["primary_artist"] or r["artist"]), rec["title"]) \
                       or {"cover": rec.get("cover") or "", "genre": "", "year": ""}
                if info:
                    _apply(r, info)
            c.execute("UPDATE tracks SET shazam_tried=1 WHERE id=?", (r["id"],))
            c.commit()
        c.commit()
    finally:
        c.close()
        _enrich_state.update(running=False, phase="terminé")


AUDIO_EXT  = {".m4a", ".mp3", ".flac", ".opus", ".ogg", ".wav", ".aac", ".wma"}
VIDEO_EXT  = {".mp4", ".webm", ".mkv", ".m4v", ".mov", ".avi"}
FFMPEG     = os.environ.get("CV_FFMPEG", r"C:\ffmpeg\bin\ffmpeg.exe")

# ── Téléchargement de clips : qualité MAXIMALE ────────────────────────────────
# Hauteur max acceptée (2160 = 4K). Réglable par CV_CLIP_MAX_HEIGHT.
CLIP_MAX_H = int(os.environ.get("CV_CLIP_MAX_HEIGHT", "2160"))
# Clé RapidAPI (youtube-video-fast-downloader) : filet de secours quand yt-dlp se
# fait bloquer par YouTube. Surchargeable par CV_RAPIDAPI_KEY.
RAPIDAPI_KEY  = _api_key("RAPIDAPI_KEY", "CV_RAPIDAPI_KEY")
RAPIDAPI_HOST = "youtube-video-fast-downloader-24-7.p.rapidapi.com"

_scan = {"running": False, "done": False, "tracks": 0, "scanned": 0, "phase": "—"}
_lock = threading.Lock()
# Anti-rafale de /api/music/rescan (non-admin) : un rescan incrémental par minute.
_RESCAN_MIN_GAP = 60.0
_rescan_gate = {"ts": 0.0, "lock": threading.Lock()}
_dl_state = {"running": False, "pct": 0, "title": "", "phase": "—", "error": ""}
_dl_lock = threading.Lock()
_clip_index_lock = threading.Lock()   # ré-indexation des clips après téléchargement (une à la fois)


def _tid(path: str) -> str:
    return hashlib.md5(path.lower().encode("utf-8", "replace")).hexdigest()[:16]


def _primary(name: str) -> str:
    """First credited artist; punctuation in Au/Ra and AC/DC belongs to the name."""
    return next(iter(artist_names(name)), "Inconnu")


def _strip_parens(s: str) -> str:
    """Enlève le contenu entre () [] {} (même imbriqué) : « (G)I-DLE((여자)아이들) » → « I-DLE »."""
    prev = None
    while prev != s and ("(" in s or "[" in s or "{" in s):
        prev = s
        s = re.sub(r'[\(\[\{][^\(\)\[\]\{\}]*[\)\]\}]', '', s)
    return s


def _merge_key(name: str) -> str:
    """Clé de FUSION d'artiste : regroupe toutes les variantes d'écriture d'un même
    artiste (parenthèses, ponctuation, casse, espaces) → un seul artiste."""
    s = _strip_parens((name or "").lower())
    s = re.sub(r'\b(feat|ft|featuring|with|prod|vs)\b', '', s)
    s = re.sub(r'[\W_]+', '', s)            # garde alphanumérique (unicode : coréen/cyrillique OK)
    return s or (name or "").lower().strip() or "x"


# Mots-outils français fréquents — servent à deviner la LANGUE d'un titre.
_FR_HINT_WORDS = {
    "le", "la", "les", "un", "une", "des", "du", "de", "au", "aux", "et", "ou", "est",
    "es", "suis", "je", "tu", "il", "elle", "nous", "vous", "ils", "elles", "ne",
    "pas", "plus", "rien", "tout", "toute", "tous", "mon", "ma", "mes", "ton", "ta", "tes",
    "son", "sa", "ses", "notre", "votre", "leur", "pour", "avec", "sans", "dans", "sur",
    "sous", "chez", "vers", "depuis", "toujours", "jamais", "encore", "aussi", "tres",
    "trop", "bien", "amour", "coeur", "coeurs", "toi", "moi", "lui", "nuit", "nuits",
    "jour", "jours", "vie", "reve", "reves", "monde", "ciel", "belle", "beau", "bebe",
    "cherie", "pourquoi", "comment", "quand", "parce", "fille", "oui", "non", "merci",
}

def _guess_lang(title, artist="", genre=""):
    """Devine la langue d'un titre ('fr' | 'other') — heuristique volontairement prudente
    (accents typiquement français + mots-outils français), utilisée pour les
    listes « chansons françaises » / « hits anglais »."""
    g = (genre or "").lower()
    if any(k in g for k in ("franc", "chanson", "variété", "variete", "francophone")):
        return "fr"
    t = (title or "").lower()
    if any(ch in t for ch in "àâäçéèêëîïôöûùüœæ"):
        return "fr"
    words = re.findall(r"[a-zàâäçéèêëîïôöûùüœæ']+", t)
    hits = sum(1 for w in words if w in _FR_HINT_WORDS)
    if hits >= 2 or (hits >= 1 and 0 < len(words) <= 5):
        return "fr"
    return "other"


_lib_artist_keys_cache = {"keys": None, "count": -1}

def _library_artist_keys():
    """Ensemble des clés d'artiste (merge_key) PRÉSENTS dans la bibliothèque locale.
    Caché ; invalidé quand le nombre de titres change (après un scan)."""
    c = _conn()
    try:
        n = c.execute("SELECT COUNT(*) FROM tracks").fetchone()[0]
        if _lib_artist_keys_cache["keys"] is not None and _lib_artist_keys_cache["count"] == n:
            return _lib_artist_keys_cache["keys"]
        keys = {r[0] for r in c.execute(
            "SELECT DISTINCT artist_key FROM track_artists").fetchall()}
        _lib_artist_keys_cache["keys"] = keys
        _lib_artist_keys_cache["count"] = n
        return keys
    finally:
        c.close()


_GENRE_MAP = {
    "pop": "Pop", "indie-pop": "Pop", "indie pop": "Pop", "indie": "Pop",
    "alternative & indie": "Alternative & Indie", "alternative en indie": "Alternative & Indie",
    "alternative": "Alternative & Indie", "alternatif": "Alternative & Indie",
    "dance": "Dance", "electronic": "Électro", "électronique": "Électro", "edm": "Dance", "house": "Dance",
    "hip-hop/rap": "Hip-Hop / Rap", "hip-hop": "Hip-Hop / Rap", "hip hop": "Hip-Hop / Rap",
    "rap": "Hip-Hop / Rap", "trap": "Hip-Hop / Rap",
    "rock": "Rock", "soundtrack": "Bandes originales", "bande originale": "Bandes originales",
    "contemporary r&b": "R&B", "r&b": "R&B", "rnb": "R&B", "soul": "R&B",
    "country": "Country", "jazz": "Jazz", "classical": "Classique", "classique": "Classique",
    "metal": "Metal", "punk": "Rock", "folk": "Folk",
}

def _album_norm(name: str) -> str:
    """Clé de regroupement d'album : « Awake » == « Awake (Deluxe Version) » == « Awake - 2017 Remaster »."""
    s = (name or "").lower()
    s = re.sub(r'\b(deluxe|expanded|special|anniversary|remaster(?:ed)?|extended|bonus|explicit|clean|version|edition|single|ep|reissue|mixtape)\b', '', s)
    s = re.sub(r'\((?:feat|with)[^)]*\)', '', s)
    s = re.sub(r'[\W_]+', '', s)
    return s or (name or "").strip().lower() or "x"


def _norm_genre(g: str) -> str:
    """Genre normalisé/groupé (tags très sales : « pop »/« Pop », « Electronic, Pop, Dance »…)."""
    if not g:
        return ""
    g = g.replace("\\", "")                     # tags sales : « R\&B »
    s = re.split(r'[,/;|]', g)[0].strip()      # 1er segment seulement
    low = s.lower()
    if low in _GENRE_MAP:
        return _GENRE_MAP[low]
    return (s[:1].upper() + s[1:]) if s else ""


# ══════════════════════════════════════════════════════════════════════════════
#  MOTEUR DE RECO v3 — fondation données.
#  Pourquoi : la radio « sautait » (BO de film → rap → rock en 3 titres) car 45 %
#  des titres n'ont AUCUN tag genre, les tags sont sales (« Films/Games » classé
#  pop faute de bucket), et un « fond aléatoire » de 120 titres entrait dans chaque
#  lot. Ici on consolide UNE FOIS (au boot + après scan, AUCUN réseau) :
#    • tracks.bucket : style canonique (pop/rap/electro/…/soundtrack/kids) déduit du
#      tag complet, sinon de la MAJORITÉ de l'artiste, sinon du profil artiste caché
#      (Last.fm/Deezer), sinon de l'album — plus de joker qui matche tout ;
#    • tracks.lang : fr/other lissé PAR ARTISTE (un artiste chante ~une langue) ;
#    • tracks.era  : année (int), sinon médiane de l'artiste ;
#    • artist_sim  : artistes similaires Deezer PERSISTÉS en DB (offline ensuite).
# ══════════════════════════════════════════════════════════════════════════════
_RECO_VER = "5"          # bump → reconsolide bucket/lang/era/energy/mood au prochain boot

_BUCKET_KEYS = (
    (("soundtrack", "films", "game", "bande original", "bandes original", "musique de film", "epic", "score"), "soundtrack"),
    (("classical", "classique", "opera", "opéra", "orchestr"), "classical"),
    (("kids", "enfant", "children", "comptine"), "kids"),
    (("rap", "hip-hop", "hip hop", "trap", "drill", "grime"), "rap"),
    (("dance", "electro", "électro", "house", "techno", "edm", "dubstep", "trance", "drum", "dnb", "eurodance", "big room"), "electro"),
    (("r&b", "rnb", "soul", "funk", "new jack"), "rnb"),
    (("metal", "djent"), "metal"),
    (("rock", "punk", "grunge"), "rock"),
    (("alternative", "indie", "singer & songwriter", "singer/songwriter", "songwriter"), "indie"),
    (("jazz", "blues", "acoustic", "ambient", "lo-fi", "lofi", "folk", "downtempo"), "chill"),
    (("latin", "reggae", "afro", "dancehall", "salsa", "reggaeton"), "latin"),
    (("country",), "country"),
    (("pop", "variét", "chanson", "k-pop", "kpop", "j-pop", "asian", "schlager"), "pop"),
)

# Styles VOISINS (transition acceptable) — tout le reste est un « grand écart ».
# Les BO de film ne voisinent QUE le classique, kids ne voisine RIEN : fini le
# thème de film enchaîné sur du rap.
_BUCKET_ADJ = {
    "pop":        ("indie", "electro", "rnb", "latin"),
    "indie":      ("pop", "rock", "chill"),
    "electro":    ("pop", "latin", "rap"),
    "rap":        ("rnb", "electro", "latin"),
    "rnb":        ("rap", "pop", "chill"),
    "rock":       ("indie", "metal"),
    "metal":      ("rock",),
    "chill":      ("indie", "rnb", "country", "classical"),
    "country":    ("chill", "rock"),
    "latin":      ("pop", "electro", "rap"),
    "soundtrack": ("classical",),
    "classical":  ("soundtrack", "chill"),
    "kids":       (),
}


def _bucket_of(g: str) -> str:
    """Bucket de style canonique depuis le tag genre COMPLET (tous les segments,
    pas seulement le 1er : « Electronic, Pop, Dance » → electro)."""
    low = (g or "").lower()
    if not low.strip():
        return ""
    for keys, name in _BUCKET_KEYS:
        if any(k in low for k in keys):
            return name
    return ""     # inconnu → l'inférence artiste/album prendra le relais


# ── MOOD + ÉNERGIE par titre ──────────────────────────────────────────────────
# energy ∈ [0,1] : base par style, ajustée par les mots-clés du titre (remix/club
# vs acoustic/piano) puis AFFINÉE par le vrai BPM Deezer quand le backfill l'a
# récupéré. mood : couleur émotionnelle (banger/dance/feelgood/love/chill/sad/
# dark/epic/noel, "" = neutre). Les moods VOISINS se suivent bien ; noël est
# TUÉ hors saison (fini « Jingle Bells » dans une radio de juillet).
_ENERGY_BASE = {"electro": 0.78, "rap": 0.68, "metal": 0.85, "rock": 0.70, "latin": 0.75,
                "pop": 0.60, "indie": 0.52, "rnb": 0.45, "country": 0.42, "chill": 0.25,
                "classical": 0.15, "soundtrack": 0.35, "kids": 0.55, "": 0.50}

_MOOD_ADJ = {
    "banger":   ("dance", "dark"),
    "dance":    ("banger", "feelgood"),
    "feelgood": ("dance", "love"),
    "love":     ("feelgood", "chill"),
    "chill":    ("love", "sad"),
    "sad":      ("chill", "dark"),
    "dark":     ("sad", "banger"),
    "epic":     ("dark", "chill"),
    "noel":     ("feelgood",),
}
# énergie cible quand un mood est demandé explicitement (param ?mood=)
_MOOD_ENERGY = {"banger": 0.85, "dance": 0.70, "feelgood": 0.60, "love": 0.45,
                "chill": 0.25, "sad": 0.30, "dark": 0.55, "epic": 0.40, "noel": 0.55}

def _kw_rx(words):
    """Regex à FRONTIÈRES DE MOTS (évite « Santana » → santa, « clone » → lone…)."""
    return re.compile(r"\b(" + "|".join(re.escape(w) for w in words) + r")\b")

_RX_NOEL = _kw_rx(("christmas", "noël", "noel", "santa", "jingle", "mistletoe", "sapin", "xmas", "snowman", "sleigh"))
_RX_SAD = _kw_rx(("sad", "cry", "tears", "lonely", "alone", "goodbye", "hurt", "sorry", "broken", "miss you",
                  "without you", "triste", "pleure", "larmes", "seul", "adieu", "me manque", "chagrin"))
_RX_LOVE = _kw_rx(("love", "heart", "kiss", "amour", "aime", "cœur", "coeur", "embrasse", "valentine", "mon ange"))
_RX_DARK = _kw_rx(("dark", "demon", "devil", "hell", "death", "dead", "kill", "blood", "nightmare", "evil",
                   "sombre", "démon", "enfer", "la mort", "cauchemar", "diable"))
_RX_PARTY = _kw_rx(("party", "club", "remix", "dance", "danser", "fiesta", "soirée", "bounce", "festival",
                    "rave", "hardstyle", "sped up", "nightcore", "extended mix", "club mix"))
_RX_CALM = _kw_rx(("acoustic", "acoustique", "piano", "unplugged", "stripped", "slowed", "reverb", "lullaby",
                   "berceuse", "interlude", "ballad", "ballade", "orchestral version"))


def _energy_mood_of(bucket: str, title: str, genre: str = "", bpm=None):
    """(energy, mood) d'un titre — heuristique locale instantanée, affinée par le
    BPM réel quand il est connu. Toujours un energy ; mood '' si rien de marqué."""
    t = (title or "").lower()
    g = (genre or "").lower()
    e = _ENERGY_BASE.get(bucket or "", 0.5)
    party, calm = bool(_RX_PARTY.search(t)), bool(_RX_CALM.search(t))
    if party:
        e = min(1.0, e + 0.18)
    if calm:
        e = max(0.0, e - 0.22)
    if bpm and bpm > 0:
        e = 0.5 * e + 0.5 * max(0.0, min(1.0, (float(bpm) - 60.0) / 120.0))
    # mood par priorité : noël > triste > sombre > amour > fête > épique > par énergie
    if _RX_NOEL.search(t) or "christmas" in g or "noel" in g:
        return e, "noel"
    if _RX_SAD.search(t):
        return max(0.0, e - 0.1), "sad"
    if _RX_DARK.search(t):
        return e, "dark"
    if _RX_LOVE.search(t):
        return e, "love"
    if party:
        return e, ("banger" if e >= 0.72 else "dance")
    if bucket in ("soundtrack", "classical") or "epic" in g:
        return e, "epic"
    if calm or e < 0.3:
        return e, "chill"
    if e >= 0.74:
        return e, "banger"
    if e >= 0.62 and bucket in ("electro", "latin"):
        return e, "dance"
    return e, ""                      # neutre : la plupart des titres


def _noel_season() -> bool:
    lt = time.localtime()
    return lt.tm_mon == 12 or (lt.tm_mon == 11 and lt.tm_mday >= 20) or (lt.tm_mon == 1 and lt.tm_mday <= 3)


_reco_state = {"building": False, "backfill": False}


def _apply_audio_energy(rows):
    """Remplace l'énergie/mood heuristiques (mots du titre + style) par une MESURE audio quand elle existe.
    Rang centile sur toute la bibliothèque → seuils stables (0.30 = parmi les 30 % les plus calmes),
    sans valeur magique. Les couleurs émotionnelles tirées du titre (noël, triste, sombre, amour, épique)
    restent : l'audio seul ne dit pas si c'est triste, il dit si ça PÈSE."""
    have = [t for t in rows if t.get("a_flux") is not None and t.get("a_loud") is not None]
    if len(have) < 200:
        return
    import numpy as np

    def pct(key, sign=1.0):
        v = np.array([sign * float(t.get(key) or 0.0) for t in have])
        return v.argsort().argsort() / max(1, len(v) - 1)
    loud, flux, bass, crest, bright = pct("a_loud"), pct("a_flux"), pct("a_bass"), pct("a_crest", -1.0), pct("a_bright")
    bpm = np.array([min(172.0, max(70.0, float(t.get("a_bpm") or 110.0))) for t in have])
    ea = 0.30 * loud + 0.30 * flux + 0.20 * (bpm - 70.0) / 102.0 + 0.10 * bass + 0.10 * crest
    er = ea.argsort().argsort() / max(1, len(ea) - 1)
    for t, e, br in zip(have, er, bright):
        e = float(e)
        t["_en"] = 0.8 * e + 0.2 * float(t["_en"])
        if t["_m"] in ("noel", "sad", "dark", "love", "epic"):
            continue
        beat = float(t.get("a_beat") or 0.0)
        if e >= 0.80:
            t["_m"] = "banger"
        elif e >= 0.62 and beat >= 0.30:
            t["_m"] = "dance"
        elif e <= 0.30:
            t["_m"] = "chill"
        elif 0.45 <= e < 0.72 and br >= 0.55:
            t["_m"] = "feelgood"
        else:
            t["_m"] = ""


def _build_reco(force: bool = False):
    """Consolide bucket/lang/era sur TOUS les titres. Rapide (12k lignes, aucun
    réseau : tags locaux + cache disque des profils artistes). Idempotent — ne
    refait le travail que si la version change ou si le scan a ajouté des titres."""
    if _reco_state["building"]:
        return
    _reco_state["building"] = True
    c = None
    try:
        from collections import Counter, defaultdict
        c = _conn(); _init_db(c)
        ver = c.execute("SELECT val FROM reco_meta WHERE key='ver'").fetchone()
        n_new = c.execute("SELECT COUNT(*) FROM tracks WHERE bucket IS NULL").fetchone()[0]
        if not force and ver and ver["val"] == _RECO_VER and n_new == 0:
            return
        rows = [dict(r) for r in c.execute(
            "SELECT id, title, artist, primary_artist, merge_key, album_key, genre, year, bpm, "
            "a_bpm, a_beat, a_flux, a_loud, a_bass, a_bright, a_crest FROM tracks").fetchall()]
        try:                      # style appris via Deezer (voir _artist_style_enrich)
            style_by_mk = {r["mk"]: r["bucket"] for r in c.execute(
                "SELECT mk, bucket FROM artist_style WHERE COALESCE(bucket,'')!=''")}
        except sqlite3.Error:
            style_by_mk = {}
        byart = defaultdict(list)
        for t in rows:
            t["_b"] = _bucket_of(t.get("genre") or "")
            try:
                y = int(str(t.get("year") or "")[:4])
                t["_e"] = y if 1900 <= y <= 2100 else 0
            except Exception:
                t["_e"] = 0
            t["_l"] = _guess_lang(t.get("title") or "", t.get("artist") or "", t.get("genre") or "")
            byart[t.get("merge_key") or ""].append(t)
        # lissage PAR ARTISTE : bucket majoritaire (sinon profil artiste caché),
        # langue dominante (l'heuristique par titre est bruitée), ère médiane
        for mk, ts in byart.items():
            if not mk:
                continue
            bc = Counter(t["_b"] for t in ts if t["_b"])
            best = bc.most_common(1)[0][0] if bc else ""
            if not best:
                nm = ts[0].get("primary_artist") or ts[0].get("artist") or ""
                prof = _get_artist_profile(nm, allow_fetch=False) or {}
                best = _bucket_of(prof.get("genre") or "") or style_by_mk.get(mk, "")
            if best:
                for t in ts:
                    if not t["_b"]:
                        t["_b"] = best
        # Artistes encore sans style : vote de leurs artistes SIMILAIRES (graphe Deezer persisté),
        # pondéré par le rang de similarité. Deux passes : le 1er remplissage aide le 2e.
        try:
            sims = defaultdict(list)
            for r in c.execute("SELECT mk, sim_mk, rank FROM artist_sim"):
                sims[r["mk"]].append((r["sim_mk"], r["rank"] or 1))
            for _pass in (1, 2):
                art_b = {mk: Counter(t["_b"] for t in ts if t["_b"]) for mk, ts in byart.items() if mk}
                filled = 0
                for mk, ts in byart.items():
                    if not mk or art_b.get(mk) or mk not in sims:
                        continue
                    votes = Counter()
                    for s_mk, rk in sims[mk]:
                        for b, n in (art_b.get(s_mk) or {}).items():
                            votes[b] += n / (1.0 + rk)
                    if votes:
                        best = votes.most_common(1)[0][0]
                        for t in ts:
                            if not t["_b"]:
                                t["_b"] = best
                        filled += 1
                if not filled:
                    break
        except sqlite3.Error:
            pass
        # langue dominante (l'heuristique par titre est bruitée) et ère médiane, PAR ARTISTE
        for mk, ts in byart.items():
            if not mk:
                continue
            fr = sum(1 for t in ts if t["_l"] == "fr")
            lang = "fr" if (fr >= max(3, 0.6 * len(ts)) or fr >= max(2, 0.34 * len(ts))) else ("other" if fr <= 0.15 * len(ts) else None)
            if lang:
                for t in ts:
                    t["_l"] = lang
            eras = sorted(t["_e"] for t in ts if t["_e"])
            med = eras[len(eras) // 2] if eras else 0
            if med:
                for t in ts:
                    if not t["_e"]:
                        t["_e"] = med
        # album majoritaire pour les buckets encore vides
        byalb = defaultdict(list)
        for t in rows:
            byalb[t.get("album_key") or ""].append(t)
        for ak, ts in byalb.items():
            if not ak:
                continue
            bc = Counter(t["_b"] for t in ts if t["_b"])
            if bc:
                best = bc.most_common(1)[0][0]
                for t in ts:
                    if not t["_b"]:
                        t["_b"] = best
        # énergie + mood (heuristique instantanée, affinée par le BPM déjà backfillé)
        for t in rows:
            t["_en"], t["_m"] = _energy_mood_of(t["_b"], t.get("title") or "", t.get("genre") or "", t.get("bpm"))
        # 75 % des titres n'ont pas de BPM Deezer : leur énergie ne vient que du style. On l'affine avec
        # l'énergie MESURÉE des autres titres du même artiste (un artiste garde une couleur de tempo).
        real = defaultdict(list)
        for t in rows:
            if (t.get("bpm") or 0) > 0 and t.get("merge_key"):
                real[t["merge_key"]].append(t["_en"])
        for t in rows:
            got = real.get(t.get("merge_key") or "")
            if got and len(got) >= 2 and not ((t.get("bpm") or 0) > 0):
                t["_en"] = 0.65 * t["_en"] + 0.35 * (sum(got) / len(got))
        _apply_audio_energy(rows)
        c.executemany("UPDATE tracks SET bucket=?, lang=?, era=?, energy=?, mood=? WHERE id=?",
                      [(t["_b"], t["_l"], t["_e"], round(t["_en"], 3), t["_m"], t["id"]) for t in rows])
        c.execute("INSERT INTO reco_meta(key,val) VALUES('ver',?) ON CONFLICT(key) DO UPDATE SET val=?",
                  (_RECO_VER, _RECO_VER))
        c.commit()
        nb = sum(1 for t in rows if t["_b"])
        nm = sum(1 for t in rows if t["_m"])
        print(f"[music] reco v4 : {nb}/{len(rows)} titres avec style ({nb * 100 // max(1, len(rows))} %), {nm} avec mood")
    except Exception as exc:
        print(f"[music] reco build erreur: {exc}")
    finally:
        try:
            if c is not None:
                c.close()
        except Exception:
            pass
        _reco_state["building"] = False


def _sim_artists(c, name, mk=None):
    """merge_keys des artistes SIMILAIRES à `name` — graphe Deezer PERSISTÉ en DB
    (1er appel : fetch réseau puis stockage ; ensuite : lecture locale, offline OK).
    Le cache mémoire de _deezer_related évite de marteler l'API en cas d'échec."""
    mk = mk or _merge_key(name or "")
    if not mk:
        return set()
    got = [r["sim_mk"] for r in c.execute(
        "SELECT sim_mk FROM artist_sim WHERE mk=? ORDER BY rank", (mk,)).fetchall()]
    if got:
        return set(got)
    pairs = []
    for i, a in enumerate((_deezer_related(name or "") or [])[:16]):
        smk = _merge_key(a.get("name") or "")
        if smk and smk != mk:
            pairs.append((mk, smk, i))
    if pairs:
        try:
            c.executemany("INSERT OR IGNORE INTO artist_sim(mk, sim_mk, rank) VALUES(?,?,?)", pairs)
            c.commit()
        except Exception:
            pass
    return set(p[1] for p in pairs)


def _audio_backfill(batch_pause=0.35):
    """BACKFILL AUDIO Deezer (tâche de fond, résumable) : pour chaque titre jamais
    tenté (bpm IS NULL), cherche le morceau sur Deezer (match d'ARTISTE strict) →
    stocke bpm + dz_rank (popularité 0-1M) et RECALCULE energy/mood avec le vrai
    BPM. Échec/introuvable → bpm=-1 (on ne retente pas à chaque boot). ~2 appels
    par titre, cadence douce → la biblio entière se remplit en quelques heures,
    la reco s'affine au fur et à mesure (elle marche déjà sans)."""
    if _reco_state["backfill"]:
        return
    _reco_state["backfill"] = True
    done = fail = 0
    try:
        c = _conn()
        # priorité : titres écoutés/aimés d'abord, puis le reste
        rows = [dict(r) for r in c.execute("""
            SELECT t.id, t.title, t.artist, t.primary_artist, t.bucket, t.genre,
                   (SELECT COUNT(*) FROM plays p WHERE p.item_id=t.id) np
            FROM tracks t WHERE t.bpm IS NULL ORDER BY np DESC, RANDOM()""").fetchall()]
        for t in rows:
            if _scan["running"]:
                time.sleep(10)
            bpm, rank = -1.0, None
            try:
                q = urllib.parse.quote((f"{t['primary_artist'] or t['artist']} {t['title']}").strip()[:140])
                data = _http_json(f"https://api.deezer.com/search?q={q}&limit=5")
                items = (data or {}).get("data") or []
                amk = _merge_key(t["primary_artist"] or t["artist"] or "")
                tl = (t["title"] or "").strip().lower()
                cands = [x for x in items if amk and _merge_key((x.get("artist") or {}).get("name") or "") == amk]
                best = next((x for x in cands if (x.get("title") or "").strip().lower() == tl), cands[0] if cands else None)
                if best:
                    rank = best.get("rank")
                    det = _http_json(f"https://api.deezer.com/track/{best['id']}")
                    b = (det or {}).get("bpm") or 0
                    if b and b > 30:
                        bpm = float(b)
            except Exception:
                pass
            if bpm > 0:
                en, mo = _energy_mood_of(t.get("bucket") or "", t.get("title") or "", t.get("genre") or "", bpm)
                c.execute("UPDATE tracks SET bpm=?, dz_rank=?, energy=?, mood=? WHERE id=?",
                          (bpm, rank, round(en, 3), mo, t["id"]))
                done += 1
            else:
                c.execute("UPDATE tracks SET bpm=-1, dz_rank=? WHERE id=?", (rank, t["id"]))
                fail += 1
            # Un commit PAR titre : avant, la transaction restait ouverte sur 40 titres × 2 appels
            # Deezer (plusieurs minutes), et tout le monde
            # (« database is locked » → « Oups, petit souci technique ») — attendait le verrou.
            c.commit()
            time.sleep(batch_pause)
        c.commit(); c.close()
        if done or fail:
            print(f"[music] backfill audio : {done} bpm récupérés, {fail} introuvables")
    except Exception as exc:
        print(f"[music] backfill audio erreur: {exc}")
    finally:
        _reco_state["backfill"] = False


def _apply_years(c) -> int:
    """Année de sortie la plus ANCIENNE trouvée pour l'album, sinon pour le titre, chez cet artiste (sortie d'origine)."""
    rows = c.execute("""SELECT t.id, t.merge_key mk, t.title, t.album FROM tracks t
        WHERE (t.year IS NULL OR t.year='' OR t.year='0') AND COALESCE(t.missing,0)=0""").fetchall()
    cache = {}
    upd = []
    for r in rows:
        mk = r["mk"]
        if mk not in cache:
            row = c.execute("SELECT albums FROM artist_years WHERE mk=?", (mk,)).fetchone()
            m = {}
            for nt, y in (json.loads(row["albums"]) if row and row["albums"] else []):
                if nt and (nt not in m or y < m[nt]):
                    m[nt] = y
            cache[mk] = m
        m = cache[mk]
        y = m.get(_norm_title(r["album"] or "")) or m.get(_norm_title(r["title"] or ""))
        if y:
            upd.append((str(y), r["id"]))
    if upd:
        c.executemany("UPDATE tracks SET year=? WHERE id=? AND (year IS NULL OR year='' OR year='0')", upd)
        c.commit()
    return len(upd)


def _artist_years_enrich(pause: float = 0.22):
    """85 % des titres n'ont AUCUNE année (tags absents) : « des années 90 » était impossible. Pour chaque artiste, la
    discographie Deezer (titre d'album + date de sortie) est mémorisée (`artist_years`, hors-ligne ensuite), puis
    l'année est déduite par le titre de l'ALBUM, sinon par le titre du MORCEAU (les singles portent le nom du titre).
    ~2 appels par artiste, cadence douce, reprise possible."""
    if _reco_state.get("years"):
        return
    _reco_state["years"] = True
    filled = 0
    try:
        c = _conn()
        c.execute("""CREATE TABLE IF NOT EXISTS artist_years(
            mk TEXT PRIMARY KEY, name TEXT, albums TEXT, fetched_at REAL)""")
        c.commit()
        now = time.time()
        todo = [dict(r) for r in c.execute("""
            SELECT t.merge_key mk, MAX(t.primary_artist) name, COUNT(*) n
            FROM tracks t LEFT JOIN artist_years y ON y.mk=t.merge_key
            WHERE t.merge_key!='' AND COALESCE(t.missing,0)=0 AND (t.year IS NULL OR t.year='' OR t.year='0')
              AND (y.mk IS NULL OR y.fetched_at<?)
            GROUP BY t.merge_key ORDER BY n DESC""", (now - 90 * 86400,)).fetchall()]
        def _fetch(a):
            nm = a["name"] or ""
            albums = []
            try:
                q = urllib.parse.quote(nm[:80])
                found = (_http_json(f"https://api.deezer.com/search/artist?q={q}&limit=5") or {}).get("data") or []
                hit = next((x for x in found if _merge_key(x.get("name") or "") == a["mk"]), None)
                if hit:
                    url = f"https://api.deezer.com/artist/{hit['id']}/albums?limit=100"
                    for _page in range(3):
                        data = _http_json(url) or {}
                        for al in data.get("data") or []:
                            try:
                                y = int(str(al.get("release_date") or "")[:4])
                            except ValueError:
                                continue
                            if 1900 < y < 2100:
                                albums.append([_norm_title(al.get("title") or ""), y])
                        url = data.get("next")
                        if not url:
                            break
            except Exception:
                pass
            time.sleep(pause)
            return a, nm, albums

        from concurrent.futures import ThreadPoolExecutor
        done_n = 0
        with ThreadPoolExecutor(max_workers=3) as pool:
            for a, nm, albums in pool.map(_fetch, todo):
                c.execute("INSERT OR REPLACE INTO artist_years(mk,name,albums,fetched_at) VALUES(?,?,?,?)",
                          (a["mk"], nm, json.dumps(albums, ensure_ascii=True), time.time()))
                done_n += 1
                if done_n % 120 == 0:
                    c.commit()
                    filled += _apply_years(c)    # les années arrivent progressivement, sans attendre la fin
        c.commit()
        filled += _apply_years(c)
        c.close()
        if filled:
            print(f"[music] années : {filled} titres datés via Deezer", flush=True)
            _build_reco(force=True)
    except Exception as exc:
        print(f"[music] années erreur: {exc}", flush=True)
    finally:
        _reco_state["years"] = False


def _audio_features_job(workers: int = 2):
    """Analyse AUDIO de toute la bibliothèque en tâche de fond (voir audio_features.py) : ~0,2 s par titre,
    2 ffmpeg en priorité basse. Reprise automatique (a_at renseigné dès qu'un titre a été tenté), titres
    écoutés/aimés d'abord. Reconsolide le style/énergie tous les ~1500 titres pour que les suggestions s'affinent
    pendant le travail."""
    if _reco_state.get("audio"):
        return
    _reco_state["audio"] = True
    try:
        import audio_features as af
        from concurrent.futures import ThreadPoolExecutor
        c = _conn(); _init_db(c)
        total_done = 0
        since_rebuild = 0
        while True:
            while _scan["running"]:
                time.sleep(15)
            rows = [dict(r) for r in c.execute("""
                SELECT t.id, t.path, t.duration,
                       (SELECT COUNT(*) FROM plays p WHERE p.item_id=t.id) np
                FROM tracks t WHERE t.a_at IS NULL AND COALESCE(t.missing,0)=0
                ORDER BY np DESC, RANDOM() LIMIT 120""").fetchall()]
            if not rows:
                break

            def work(r):
                if os.name == "nt" and not getattr(threading.current_thread(), "_cv_low", False):
                    try:        # le calcul numpy tourne dans CE processus : priorité basse pour ne pas gêner la lecture
                        import ctypes
                        k = ctypes.windll.kernel32
                        k.SetThreadPriority(k.GetCurrentThread(), -2)       # THREAD_PRIORITY_LOWEST
                        threading.current_thread()._cv_low = True
                    except Exception:
                        pass
                return r["id"], af.analyze_file(FFMPEG, r["path"], r["duration"])
            with ThreadPoolExecutor(max_workers=workers) as pool:
                results = list(pool.map(work, rows))
            now = time.time()
            for tid, f in results:
                if f:
                    c.execute("""UPDATE tracks SET a_bpm=?, a_beat=?, a_flux=?, a_loud=?, a_bass=?, a_bright=?,
                                 a_crest=?, a_at=? WHERE id=?""",
                              (f["bpm"], f["beat"], f["flux"], f["loud"], f["bass"], f["bright"], f["crest"], now, tid))
                else:
                    c.execute("UPDATE tracks SET a_at=? WHERE id=?", (now, tid))
            c.commit()
            total_done += len(rows); since_rebuild += len(rows)
            if since_rebuild >= 1500:
                since_rebuild = 0
                _build_reco(force=True)
        c.close()
        if total_done:
            print(f"[music] analyse audio : {total_done} titres mesurés", flush=True)
            _build_reco(force=True)
    except Exception as exc:
        print(f"[music] analyse audio erreur: {exc}", flush=True)
    finally:
        _reco_state["audio"] = False


_dz_genre_names: dict = {}


def _dz_genre_name(gid) -> str:
    """Nom d'un genre Deezer (« Rap/Hip Hop », « Dance »…), mémorisé."""
    try:
        gid = int(gid)
    except (TypeError, ValueError):
        return ""
    if gid <= 0:
        return ""
    if gid not in _dz_genre_names:
        d = _http_json(f"https://api.deezer.com/genre/{gid}") or {}
        _dz_genre_names[gid] = d.get("name") or ""
    return _dz_genre_names[gid]


def _artist_style_enrich(pause: float = 0.25):
    """STYLE des artistes inconnus (≈ un tiers de la bibliothèque n'a ni tag de genre ni style
    déduit : Odesza, DJ Khaled, Bring Me The Horizon…). Une fois par artiste, Deezer donne les
    genres de ses albums ; on en tire un bucket, mémorisé dans `artist_style` (hors-ligne ensuite),
    puis la consolidation `_build_reco` en profite. Cadence douce, reprise possible."""
    if _reco_state.get("style"):
        return
    _reco_state["style"] = True
    updated = 0
    try:
        from collections import Counter
        c = _conn()
        c.execute("""CREATE TABLE IF NOT EXISTS artist_style(
            mk TEXT PRIMARY KEY, name TEXT, genres TEXT, bucket TEXT, fetched_at REAL)""")
        c.commit()
        now = time.time()
        todo = [dict(r) for r in c.execute("""
            SELECT t.merge_key mk, MAX(t.primary_artist) name, COUNT(*) n
            FROM tracks t LEFT JOIN artist_style s ON s.mk=t.merge_key
            WHERE COALESCE(t.bucket,'')='' AND t.merge_key!='' AND (s.mk IS NULL OR s.fetched_at<?)
            GROUP BY t.merge_key ORDER BY n DESC""", (now - 60 * 86400,)).fetchall()]
        for a in todo:
            nm = a["name"] or ""
            genres, bucket = [], ""
            try:
                q = urllib.parse.quote(nm[:80])
                found = (_http_json(f"https://api.deezer.com/search/artist?q={q}&limit=5") or {}).get("data") or []
                hit = next((x for x in found if _merge_key(x.get("name") or "") == a["mk"]), None)
                if hit:
                    albums = (_http_json(f"https://api.deezer.com/artist/{hit['id']}/albums?limit=12") or {}).get("data") or []
                    cnt = Counter(al.get("genre_id") for al in albums if (al.get("genre_id") or 0) > 0)
                    for gid, _n in cnt.most_common(3):
                        nmg = _dz_genre_name(gid)
                        if nmg:
                            genres.append(nmg)
                    bucket = _bucket_of(", ".join(genres))
                    # pas de mauvaise surprise : un « Pop » générique ne l'emporte pas sur un style précis
                    for g in genres:
                        b2 = _bucket_of(g)
                        if b2 and b2 != "pop":
                            bucket = b2
                            break
            except Exception:
                pass
            c.execute("INSERT OR REPLACE INTO artist_style(mk,name,genres,bucket,fetched_at) VALUES(?,?,?,?,?)",
                      (a["mk"], nm, ", ".join(genres), bucket, time.time()))
            c.commit()
            if bucket:
                updated += 1
            time.sleep(pause)
        c.close()
        if updated:
            print(f"[music] style d'artistes : {updated} artistes classés via Deezer", flush=True)
            _build_reco(force=True)
    except Exception as exc:
        print(f"[music] style d'artistes erreur: {exc}", flush=True)
    finally:
        _reco_state["style"] = False


def _reco_prefetch():
    """Au boot : consolide bucket/lang/era (après le scan), puis CHAUFFE le graphe
    d'artistes similaires pour les artistes qui comptent (tes écoutes + les plus
    gros de la biblio) — doucement, pour ne pas marteler Deezer."""
    time.sleep(6)
    for _ in range(900):                      # attend la fin d'un éventuel scan
        if not _scan["running"]:
            break
        time.sleep(2)
    _build_reco()
    threading.Thread(target=_artist_style_enrich, daemon=True, name="cv-artist-style").start()
    threading.Thread(target=_artist_years_enrich, daemon=True, name="cv-artist-years").start()
    threading.Thread(target=_audio_features_job, daemon=True, name="cv-audio-features").start()
    try:
        c = _conn()
        played = [r["pa"] for r in c.execute("""
            SELECT (SELECT primary_artist FROM tracks WHERE id=p.item_id) pa
            FROM plays p GROUP BY pa ORDER BY COUNT(*) DESC LIMIT 60""").fetchall()]
        big = [r["primary_artist"] for r in c.execute("""
            SELECT primary_artist, COUNT(*) n FROM tracks
            GROUP BY merge_key ORDER BY n DESC LIMIT 150""").fetchall()]
        for nm in dict.fromkeys([*played, *big]):
            if not nm:
                continue
            mk = _merge_key(nm)
            if c.execute("SELECT 1 FROM artist_sim WHERE mk=? LIMIT 1", (mk,)).fetchone():
                continue
            _sim_artists(c, nm, mk)
            time.sleep(0.7)
        c.close()
    except Exception as exc:
        print(f"[music] warm artist_sim erreur: {exc}")
    _audio_backfill()          # puis BPM/popularité Deezer (longue tâche résumable)


# Colonnes renvoyées par le moteur (mêmes clés qu'avant pour les clients + le
# contexte bucket/lang/era, ignoré par les anciens clients).
_RECO_COLS = """t.id, t.title, t.artist, t.album, t.album_key, t.duration, t.has_cover,
    t.has_lrc, t.merge_key, t.bucket, t.lang, t.era, t.energy, t.mood, t.bpm, t.dz_rank,
    (SELECT t2.id FROM tracks t2 WHERE t2.album_key=t.album_key AND t2.has_cover=1 LIMIT 1) AS cover_id"""


def _reco_radio(c, uid, seed_id="", artist_seed="", genre_seed="", exclude_ids=(), limit=12,
                mode="", mood_seed=""):
    """MOTEUR DE RECO v4 — la file « à la suite » devient COHÉRENTE (style + MOOD).

    Ancre = titre courant (poids double) + ~6 derniers titres entendus (l'exclude
    des clients est en ordre de lecture) → profil de session : styles dominants,
    langue, époque, ÉNERGIE moyenne, MOOD dominant, popularité, artistes récents.
    Chaque candidat est SCORÉ contre l'ancre :
      +4.0·style (même bucket > 2e bucket > voisin ; BO/kids ne voisinent presque rien)
      +2.6·artiste similaire (graphe Deezer) / +2.2 même artiste (PLAFONNÉ, plus banni)
      +1.8·énergie (proximité 0-1, BPM réel Deezer quand backfillé, sinon heuristique)
      +1.2·mood (même couleur > voisine _MOOD_ADJ ; noël TUÉ hors saison)
      +1.4·langue  +1.2·époque  +0.6·popularité (mainstream↔mainstream, pépite↔pépite)
      ±score perso  +découverte/familier selon le mode  +léger hasard
      −fatigue (artiste tout juste entendu −3.2, déjà entendu −1.4, même album −1.0)
    L'heure teinte légèrement l'énergie cible (matin/fin de soirée → plus calme).
    ?mood=banger|dance|feelgood|love|chill|sad|dark|epic force la couleur du lot.
    Sélection = meilleurs scores sous contraintes (≤2 titres/artiste, ≥70 % du lot
    dans les styles de l'ancre), puis ORDONNANCEMENT en chaîne fluide (style, BPM,
    énergie et mood proches du titre précédent → aucun grand écart dans le lot)."""
    import random as _rnd
    from collections import Counter
    rng = _rnd.Random()
    exclude_ids = [x for x in exclude_ids if x]
    seen = set(exclude_ids)
    if seed_id:
        seen.add(seed_id)
    if uid:   # titres régulièrement skippés → jamais proposés
        for r in c.execute("SELECT item_id FROM track_scores WHERE user_id=? AND score<=-3", (uid,)).fetchall():
            seen.add(r["item_id"])
        # artistes BLOQUÉS (« ne plus recommander ») → aucun de leurs titres dans la file
        for r in c.execute("""SELECT t.id FROM tracks t
            JOIN blocked_artists b ON b.merge_key=t.merge_key WHERE b.user_id=?""", (uid,)).fetchall():
            seen.add(r["id"])
        try:   # titres bloqués (« ne plus recommander ce titre »)
            for r in c.execute("SELECT item_id FROM blocked_tracks WHERE user_id=?", (uid,)).fetchall():
                seen.add(r["item_id"])
        except sqlite3.Error:
            pass

    # ── ANCRE DE SESSION ─────────────────────────────────────────────────────
    anchor_rows = []
    tail = exclude_ids[-6:]
    if tail:
        ph = ",".join("?" * len(tail))
        got = {r["id"]: dict(r) for r in c.execute(
            f"SELECT id, merge_key, bucket, lang, era, energy, mood, bpm, dz_rank, album_key, primary_artist FROM tracks WHERE id IN ({ph})",
            tail).fetchall()}
        anchor_rows = [got[i] for i in tail if i in got]
    seed = None
    if seed_id:
        r0 = c.execute("SELECT id, merge_key, bucket, lang, era, energy, mood, bpm, dz_rank, album_key, primary_artist FROM tracks WHERE id=?",
                       (seed_id,)).fetchone()
        if r0:
            seed = dict(r0)
            anchor_rows += [seed, seed]           # le titre COURANT pèse double
    if artist_seed:
        amk = _merge_key(artist_seed)
        arows = [dict(r) for r in c.execute(
            "SELECT id, merge_key, bucket, lang, era, energy, mood, bpm, dz_rank, album_key, primary_artist FROM tracks WHERE id IN (SELECT track_id FROM track_artists WHERE artist_key=?) LIMIT 12",
            (amk,)).fetchall()]
        anchor_rows += arows or [{"merge_key": amk, "bucket": "", "lang": "", "era": 0,
                                  "album_key": "", "primary_artist": artist_seed}]
        if seed is None and arows:
            seed = dict(arows[0])
    if genre_seed and not anchor_rows:
        anchor_rows = [{"merge_key": "", "bucket": _bucket_of(genre_seed), "lang": "", "era": 0,
                        "album_key": "", "primary_artist": ""}]
    if not anchor_rows and uid:                   # radio perso sans seed → tes dernières écoutes
        anchor_rows = [dict(r) for r in c.execute("""
            SELECT t.id, t.merge_key, t.bucket, t.lang, t.era, t.energy, t.mood, t.bpm, t.dz_rank, t.album_key, t.primary_artist
            FROM plays p JOIN tracks t ON t.id=p.item_id
            WHERE p.user_id=? ORDER BY p.played_at DESC LIMIT 8""", (uid,)).fetchall()]

    bcount = Counter(r.get("bucket") or "" for r in anchor_rows if r.get("bucket"))
    top_buckets = [b for b, _ in bcount.most_common(2)]
    bset = set(top_buckets)
    lcount = Counter(r.get("lang") or "" for r in anchor_rows if r.get("lang"))
    lang_dom = ""
    if lcount:
        l0, n0 = lcount.most_common(1)[0]
        if n0 >= 0.7 * sum(lcount.values()):
            lang_dom = l0                          # session clairement fr (ou clairement pas)
    eras = [r["era"] for r in anchor_rows if r.get("era")]
    era_c = sum(eras) / len(eras) if eras else 0
    # ── énergie moyenne, mood dominant, popularité de la session ─────────────
    ens = [r["energy"] for r in anchor_rows if r.get("energy") is not None]
    e_anchor = sum(ens) / len(ens) if ens else 0.55
    h = time.localtime().tm_hour
    if 5 <= h < 10:
        e_anchor = max(0.15, e_anchor - 0.07)      # matin : un peu plus doux
    elif h >= 23 or h < 5:
        e_anchor = max(0.15, e_anchor - 0.05)      # fin de soirée : on redescend
    mcount = Counter(r.get("mood") or "" for r in anchor_rows if r.get("mood"))
    mood_dom = mcount.most_common(1)[0][0] if mcount and mcount.most_common(1)[0][1] >= 2 else ""
    if mood_seed in _MOOD_ENERGY:                  # ?mood= explicite → il commande
        mood_dom = mood_seed
        e_anchor = _MOOD_ENERGY[mood_seed]
    ranks = [r["dz_rank"] for r in anchor_rows if r.get("dz_rank")]
    rank_c = (sum(ranks) / len(ranks) / 1e6) if ranks else None   # 0-1 (1 = très mainstream)
    noel_ok = _noel_season()
    anchor_arts = [r["merge_key"] for r in anchor_rows if r.get("merge_key")]
    recent_arts = set(anchor_arts[-4:])            # tout juste entendus (fin = plus récent)
    ex_arts = set()
    if exclude_ids:
        ph = ",".join("?" * len(exclude_ids))
        ex_arts = {r["merge_key"] for r in c.execute(
            f"SELECT DISTINCT merge_key FROM tracks WHERE id IN ({ph})", exclude_ids).fetchall() if r["merge_key"]}
    anchor_albs = {r.get("album_key") or "" for r in anchor_rows} - {""}

    # artistes SIMILAIRES aux 3 artistes les plus récents de l'ancre (graphe persisté)
    sim_arts = set()
    aset = set(anchor_arts)
    for mk in list(dict.fromkeys(reversed(anchor_arts)))[:3]:
        nm = next((r.get("primary_artist") for r in reversed(anchor_rows)
                   if r.get("merge_key") == mk and r.get("primary_artist")), "")
        if nm:
            sim_arts |= _sim_artists(c, nm, mk)
    sim_arts -= aset

    # ── CANDIDATS (pool ciblé — PAS de fond aléatoire sauf biblio trop pauvre) ──
    pool = {}
    def add(rows):
        for r in rows:
            d = dict(r)
            if d["id"] not in seen and d["id"] not in pool:
                pool[d["id"]] = d
    for b in top_buckets:
        add(c.execute(f"SELECT {_RECO_COLS} FROM tracks t WHERE t.bucket=? AND t.has_cover=1 ORDER BY RANDOM() LIMIT 160",
                      (b,)).fetchall())
    if genre_seed:                                 # radio de GENRE explicite : le tag brut compte aussi
        add(c.execute(f"SELECT {_RECO_COLS} FROM tracks t WHERE t.genre LIKE ? AND t.has_cover=1 ORDER BY RANDOM() LIMIT 120",
                      (f"%{genre_seed}%",)).fetchall())
    if mood_seed in _MOOD_ENERGY:                  # couleur demandée → candidats du bon mood
        add(c.execute(f"SELECT {_RECO_COLS} FROM tracks t WHERE t.mood=? AND t.has_cover=1 ORDER BY RANDOM() LIMIT 100",
                      (mood_seed,)).fetchall())
    if sim_arts:
        ph = ",".join("?" * len(sim_arts))
        add(c.execute(f"SELECT {_RECO_COLS} FROM tracks t WHERE t.merge_key IN ({ph}) AND t.has_cover=1 ORDER BY RANDOM() LIMIT 90",
                      list(sim_arts)).fetchall())
    if anchor_arts:                                # même artiste : autorisé, plafonné à la sélection
        aa = list(dict.fromkeys(anchor_arts))[:4]
        ph = ",".join("?" * len(aa))
        add(c.execute(f"SELECT {_RECO_COLS} FROM tracks t WHERE t.merge_key IN ({ph}) AND t.has_cover=1 ORDER BY RANDOM() LIMIT 30",
                      aa).fetchall())
    bs = [b for b in top_buckets if b]
    if uid and bs:                                 # coups de cœur + découverte DANS l'ambiance
        ph = ",".join("?" * len(bs))
        add(c.execute(f"""SELECT {_RECO_COLS} FROM tracks t JOIN track_scores s ON s.item_id=t.id AND s.user_id=?
            WHERE s.score>=2 AND t.bucket IN ({ph}) AND t.has_cover=1 ORDER BY RANDOM() LIMIT 25""",
            [uid] + bs).fetchall())
        add(c.execute(f"""SELECT {_RECO_COLS} FROM tracks t WHERE t.bucket IN ({ph}) AND t.has_cover=1
            AND t.id NOT IN (SELECT item_id FROM plays WHERE user_id=?) ORDER BY RANDOM() LIMIT 60""",
            bs + [uid]).fetchall())
    if len(pool) < limit * 3:                      # secours : petite biblio / style rare
        add(c.execute(f"SELECT {_RECO_COLS} FROM tracks t WHERE t.has_cover=1 ORDER BY RANDOM() LIMIT ?",
                      (limit * 6,)).fetchall())

    uscore, played_ids = {}, set()
    if uid and pool:
        ids = list(pool.keys())
        ph = ",".join("?" * len(ids))
        for r in c.execute(f"SELECT item_id, score FROM track_scores WHERE user_id=? AND item_id IN ({ph})",
                           [uid] + ids).fetchall():
            uscore[r["item_id"]] = r["score"] or 0
        played_ids = {r["item_id"] for r in c.execute(
            "SELECT DISTINCT item_id FROM plays WHERE user_id=?", (uid,)).fetchall()}

    # ── SCORE de chaque candidat contre l'ancre ──────────────────────────────
    def bucket_aff(b):
        if not bset:
            return 0.6                             # session sans style détecté → neutre
        if b in bset:
            return 1.0 if b == top_buckets[0] else 0.85
        if not b:
            return 0.3                             # style inconnu : possible mais rare
        return 0.45 if any(b in _BUCKET_ADJ.get(x, ()) for x in bset) else 0.05

    w_disc = 1.6 if mode == "discover" else (0.35 if mode == "familiar" else 0.8)
    w_fam = 1.4 if mode == "familiar" else 0.25
    scored = []
    for d in pool.values():
        b, mk = d.get("bucket") or "", d.get("merge_key") or ""
        s = 4.0 * bucket_aff(b)
        if mk in sim_arts:
            s += 2.6
        elif mk in aset:
            s += 2.2
        if lang_dom and (d.get("lang") or "") == lang_dom:
            s += 1.4
        if era_c and d.get("era"):
            s += 1.2 * (1 - min(abs(d["era"] - era_c), 18) / 18.0)
        # ── énergie + mood + popularité ──────────────────────────────────────
        en = d.get("energy")
        if en is not None:
            s += 1.8 * (1 - abs(en - e_anchor))
        m = d.get("mood") or ""
        # mood DEMANDÉ (?mood=) → il commande (poids fort) ; mood déduit de la
        # session → simple teinte (la plupart des titres sont neutres).
        explicit = mood_seed in _MOOD_ENERGY
        mood_w = 2.8 if explicit else 1.2
        if m == "noel" and not noel_ok:
            s -= 8.0                               # chant de Noël hors saison : éliminé
        elif mood_dom:
            if m == mood_dom:
                s += mood_w
            elif m and m in _MOOD_ADJ.get(mood_dom, ()):
                s += mood_w * 0.5
            elif not m:
                s += 0.0 if explicit else 0.25     # neutre : ok en session, pas si demandé
            else:
                s -= 1.2 if explicit else 0.5      # couleur opposée
        if rank_c is not None and d.get("dz_rank"):
            s += 0.6 * (1 - abs(d["dz_rank"] / 1e6 - rank_c))
        s += max(-2.0, min(1.8, uscore.get(d["id"], 0) * 0.35))
        s += w_disc if d["id"] not in played_ids else w_fam
        if mk in recent_arts:
            s -= 3.2
        elif mk in ex_arts:
            s -= 1.4
        if (d.get("album_key") or "") in anchor_albs:
            s -= 1.0
        s += rng.random() * 0.9                    # variété entre deux appels identiques
        scored.append((s, d))
    scored.sort(key=lambda x: -x[0])

    # ── SÉLECTION sous contraintes ───────────────────────────────────────────
    out, per_art, off_bucket, tkeys = [], Counter(), 0, set()
    # couleur demandée explicitement → elle prime sur le style (plus de hors-bucket permis)
    max_off = max(1, int(limit * (0.6 if mood_seed in _MOOD_ENERGY else 0.3)))
    for s, d in scored:
        if len(out) >= limit:
            break
        mk = d.get("merge_key") or ""
        if per_art[mk] >= 2:
            continue
        k = ((d.get("title") or "").strip().lower(), (d.get("artist") or "").strip().lower())
        if k in tkeys:
            continue
        off = bool(bset) and (d.get("bucket") or "") not in bset
        if off and off_bucket >= max_off:
            continue
        tkeys.add(k); per_art[mk] += 1
        if off:
            off_bucket += 1
        out.append(d)

    # ── ORDONNANCEMENT fluide : chaque titre proche du précédent ────────────
    def compat(a, b):
        v = 0.0
        ba, bb = a.get("bucket") or "", b.get("bucket") or ""
        if ba and ba == bb:
            v += 2.0
        elif bb in _BUCKET_ADJ.get(ba, ()):
            v += 1.0
        if (a.get("merge_key") or "x") == (b.get("merge_key") or "y"):
            v -= 2.5                               # jamais 2× le même artiste d'affilée
        if a.get("era") and b.get("era"):
            v += 0.6 * (1 - min(abs(a["era"] - b["era"]), 18) / 18.0)
        if (a.get("lang") or "") == (b.get("lang") or ""):
            v += 0.4
        ea, eb = a.get("energy"), b.get("energy")
        if ea is not None and eb is not None:
            v += 0.8 * (1 - abs(ea - eb))          # pas de douche froide énergétique
        pa, pb = a.get("bpm") or 0, b.get("bpm") or 0
        if pa > 0 and pb > 0:
            v += 0.5 * (1 - min(abs(pa - pb), 40) / 40.0)   # transition BPM de DJ
        ma, mb = a.get("mood") or "", b.get("mood") or ""
        if ma and ma == mb:
            v += 0.4
        elif mb and mb in _MOOD_ADJ.get(ma, ()):
            v += 0.2
        return v

    ordered, rest = [], out[:]
    prev = seed
    while rest:
        nxt = rest.pop(0) if prev is None else max(rest, key=lambda d: compat(prev, d))
        if nxt in rest:
            rest.remove(nxt)
        ordered.append(nxt)
        prev = nxt
    return ordered


def _folder_artist(path: str) -> str:
    """Dossier d'artiste (top-niveau sous MUSIC_ROOT) — plus propre que le tag pour grouper."""
    root = next((r.rstrip("\\/") for r in MUSIC_ROOTS if _under_source_roots(path,[r])), MUSIC_ROOT.rstrip("\\/"))
    if path.lower().startswith(root.lower()):
        rel = path[len(root):].lstrip("\\/")
        parts = rel.replace("/", "\\").split("\\")
        # saute un dossier « Spotify » redondant (D:\Musique\Spotify\<Artiste>\<Album>\…)
        if len(parts) >= 3 and parts[0].lower() == "spotify":
            parts = parts[1:]
        if len(parts) >= 2:        # <artiste>\<album>\fichier
            return parts[0]
    return ""


def _sort_key(name: str) -> str:
    """Clé de tri : ignore les symboles/début (« (G)I-DLE » trié sous G), insensible casse,
    « Inconnu » à la fin."""
    if (name or "") == "Inconnu":
        return "￿"
    s = re.sub(r'^[^0-9A-Za-zÀ-ÿ]+', '', (name or '')).lower()
    return s or (name or '').lower()


def _artist_for(path: str, tag: str) -> str:
    """Tags identify the performer; folders are the fallback for untagged audio."""
    return _primary(tag) if artist_names(tag) else _primary(_folder_artist(path))


def _akey(artist: str, album: str) -> str:
    return album_key(canonical_album_artist(artist), album)


def _song_sig(title, artist) -> str:
    """Signature d'un MORCEAU (titre sans « remaster/deluxe… » + artiste principal) : bloquer un titre bloque aussi
    ses rééditions / doublons d'album."""
    from app.core.music_memory import song_key
    return "%s|%s" % (song_key({"title": title or "", "primary_artist": artist or ""})[0], _merge_key(artist or ""))


def _conn():
    MUSIC_DB.parent.mkdir(parents=True, exist_ok=True)
    c = sqlite3.connect(MUSIC_DB, check_same_thread=False, timeout=30)
    c.row_factory = sqlite3.Row
    return c


def _init_db(c):
    try:
        # WAL : lecteurs et écrivain ne se bloquent plus (movies.db et users.db l'utilisent déjà).
        # En mode « delete », chaque écriture longue (scan, BPM, paroles…) verrouillait TOUTE la base.
        c.execute("PRAGMA journal_mode=WAL")
        c.execute("PRAGMA synchronous=NORMAL")
    except sqlite3.Error:
        pass
    c.execute("""CREATE TABLE IF NOT EXISTS tracks(
        id TEXT PRIMARY KEY, path TEXT UNIQUE, title TEXT, artist TEXT, album TEXT,
        album_artist TEXT, album_key TEXT, track_no INTEGER, disc_no INTEGER,
        year TEXT, genre TEXT, duration REAL, has_cover INTEGER, has_lrc INTEGER, mtime REAL,
        primary_artist TEXT, merge_key TEXT)""")
    c.execute("CREATE INDEX IF NOT EXISTS ix_tracks_artist ON tracks(artist)")
    c.execute("CREATE INDEX IF NOT EXISTS ix_tracks_album ON tracks(album_key)")
    # Accueil musique : une quinzaine de requêtes « pochettes d'un artiste / d'un album » filtrent
    # par merge_key puis regroupent par album ; sans index chacune parcourait les 16 000 titres.
    c.execute("CREATE INDEX IF NOT EXISTS ix_tracks_merge ON tracks(merge_key, album_key, has_cover, id)")
    c.execute("""CREATE TABLE IF NOT EXISTS videos(
        id TEXT PRIMARY KEY, path TEXT UNIQUE, artist TEXT, title TEXT, dedup_key TEXT,
        ext TEXT, size INTEGER, mtime REAL, primary_artist TEXT, merge_key TEXT)""")
    c.execute("CREATE INDEX IF NOT EXISTS ix_videos_artist ON videos(artist)")
    c.execute("CREATE INDEX IF NOT EXISTS ix_videos_dedup ON videos(dedup_key)")
    c.execute("""CREATE TABLE IF NOT EXISTS playlists(
        id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER, name TEXT, kind TEXT, created_at REAL)""")
    c.execute("""CREATE TABLE IF NOT EXISTS playlist_items(
        playlist_id INTEGER, item_id TEXT, position INTEGER, added_at REAL,
        PRIMARY KEY(playlist_id, item_id))""")
    c.execute("""CREATE TABLE IF NOT EXISTS playlist_history(
        id INTEGER PRIMARY KEY AUTOINCREMENT, playlist_id INTEGER NOT NULL,
        created REAL NOT NULL, action TEXT NOT NULL, name TEXT NOT NULL, items TEXT NOT NULL)""")
    c.execute("CREATE INDEX IF NOT EXISTS ix_playlist_history_list ON playlist_history(playlist_id,id DESC)")
    c.execute("""CREATE TABLE IF NOT EXISTS mv_requests(
        id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER, username TEXT, query TEXT,
        status TEXT, note TEXT, created_at REAL)""")
    c.execute("""CREATE TABLE IF NOT EXISTS plays(
        user_id INTEGER, item_id TEXT, played_at REAL)""")
    c.execute("CREATE INDEX IF NOT EXISTS ix_plays_user ON plays(user_id, played_at)")
    # Après la table : sur une base NEUVE (première installation), l'index créé avant
    # faisait échouer toute l'initialisation (« no such table: plays »).
    c.execute("CREATE INDEX IF NOT EXISTS ix_plays_item ON plays(item_id)")
    # apprentissage : score par titre (écoute complète +, skip rapide -, like +)
    c.execute("""CREATE TABLE IF NOT EXISTS track_scores(
        user_id INTEGER, item_id TEXT, score REAL DEFAULT 0,
        PRIMARY KEY(user_id, item_id))""")
    # ── reco v3 : graphe d'artistes SIMILAIRES persisté (Deezer related, appris une
    #    fois → offline ensuite) + méta de version de la consolidation bucket/lang/era.
    c.execute("""CREATE TABLE IF NOT EXISTS artist_sim(
        mk TEXT, sim_mk TEXT, rank INTEGER, PRIMARY KEY(mk, sim_mk))""")
    c.execute("CREATE TABLE IF NOT EXISTS reco_meta(key TEXT PRIMARY KEY, val TEXT)")
    # ── Artistes BLOQUÉS (« ne plus recommander ») : aucun de leurs titres en reco/radio. ──
    c.execute("""CREATE TABLE IF NOT EXISTS blocked_artists(
        user_id INTEGER, merge_key TEXT, name TEXT,
        PRIMARY KEY(user_id, merge_key))""")
    # ── TITRES BLOQUÉS (« ne plus recommander ce titre ») : plus jamais proposés par la radio, les mix ni
    #    l'accueil (restent jouables à la main : recherche, album, playlist). ──
    c.execute("""CREATE TABLE IF NOT EXISTS blocked_tracks(
        user_id INTEGER NOT NULL, item_id TEXT NOT NULL, title TEXT, artist TEXT, blocked_at REAL DEFAULT 0,
        PRIMARY KEY(user_id, item_id))""")
    # ── TITRES LIKÉS (♥ EXPLICITE) : table dédiée, SÉPARÉE du score (qui monte aussi via les
    #    écoutes complètes) → « Titres likés » = seulement ce que l'utilisateur a mis en cœur. ──
    c.execute("""CREATE TABLE IF NOT EXISTS music_liked(
        user_id INTEGER, item_id TEXT, added_at REAL DEFAULT 0,
        PRIMARY KEY(user_id, item_id))""")
    # ── CLIPS : anti-doublon + suggestions à télécharger (contrat C-S1) ──
    #    clip_src = lien YouTube d'origine → fichier téléchargé (« ce lien est déjà là ») ;
    #    clip_suggest = vivier des titres dont le clip manque + clip officiel trouvé (clipsuggest.py) ;
    #    clip_suggest_hide = suggestions masquées par compte.
    c.execute("""CREATE TABLE IF NOT EXISTS clip_src(
        yt_id TEXT PRIMARY KEY, path TEXT, artist TEXT, title TEXT, added_at REAL)""")
    c.execute("""CREATE TABLE IF NOT EXISTS clip_suggest(
        key TEXT PRIMARY KEY, mk TEXT, artist TEXT, title TEXT, track_id TEXT, source TEXT,
        prio REAL, status TEXT, yt_id TEXT, yt_title TEXT, channel TEXT, duration INTEGER,
        views INTEGER, checked_at REAL)""")
    c.execute("CREATE INDEX IF NOT EXISTS ix_clipsug_status ON clip_suggest(status, prio)")
    c.execute("CREATE INDEX IF NOT EXISTS ix_clipsug_mk ON clip_suggest(mk)")
    c.execute("""CREATE TABLE IF NOT EXISTS clip_suggest_hide(
        user_id INTEGER, key TEXT, PRIMARY KEY(user_id, key))""")
    for col, typ in (("bucket", "TEXT"), ("lang", "TEXT"), ("era", "INTEGER"),
                     ("bpm", "REAL"), ("dz_rank", "INTEGER"), ("energy", "REAL"), ("mood", "TEXT"),
                     ("a_bpm", "REAL"), ("a_beat", "REAL"), ("a_flux", "REAL"), ("a_loud", "REAL"),
                     ("a_bass", "REAL"), ("a_bright", "REAL"), ("a_crest", "REAL"), ("a_at", "REAL")):
        try:
            c.execute(f"ALTER TABLE tracks ADD COLUMN {col} {typ}")
        except Exception:
            pass                                   # colonne déjà présente
    try:
        c.execute("ALTER TABLE playlists ADD COLUMN cover TEXT")   # cover PERSO (id de titre ou 'pl<pid>')
    except Exception:
        pass
    init_catalog(c)
    c.commit()


def _strip_glued_artist(title: str, *artists) -> str:
    """Répare les titres COLLÉS à l'artiste (téléch. Spotify sans séparateur dans le nom de
    fichier) : « Last One You LoveNom ArtisteNom Artiste » → « Last One You Love ».
    On ne retire que si c'est collé (pas d'espace avant) → on ne touche pas aux vrais titres."""
    t = (title or "").strip()
    changed = True
    while changed:
        changed = False
        for a in artists:
            a = (a or "").strip()
            if a and len(t) > len(a) and t.endswith(a):
                before = t[:-len(a)]
                if before and before[-1] not in " -_·–—":   # collé = corrompu
                    t = before.rstrip(" -_·–—"); changed = True
    return t.strip() or (title or "")


def _strip_dup_title(title: str) -> str:
    """« 7Days (7Days) » → « 7Days » ; « Doll (Doll) » → « Doll ». (Titre dupliqué entre parenthèses.)"""
    t = (title or "").strip()
    m = re.match(r'^(.*?)\s*[\(\[]\s*(.*?)\s*[\)\]]\s*$', t)
    if m and m.group(1) and m.group(1).strip().lower() == (m.group(2) or "").strip().lower():
        return m.group(1).strip()
    return t


def _clean_glued_titles(c) -> int:
    """Nettoie en base les titres collés à l'artiste + titres dupliqués. Idempotent."""
    fixed = 0
    for r in c.execute("SELECT id, title, artist, primary_artist FROM tracks").fetchall():
        nt = _strip_glued_artist(r["title"], r["artist"], r["primary_artist"])
        nt = _strip_dup_title(nt)
        if nt and nt != (r["title"] or ""):
            c.execute("UPDATE tracks SET title=? WHERE id=?", (nt, r["id"])); fixed += 1
    if fixed:
        c.commit()
    return fixed


def _migrate_primary(c):
    """Ajoute + remplit `primary_artist` (artiste principal) et `merge_key` (fusion des
    variantes) sur tracks/videos — backfill rapide depuis les CHEMINS. Idempotent."""
    for tbl in ("tracks", "videos"):
        cols = [r[1] for r in c.execute(f"PRAGMA table_info({tbl})")]
        for col in ("primary_artist", "merge_key"):
            if col not in cols:
                try:
                    c.execute(f"ALTER TABLE {tbl} ADD COLUMN {col} TEXT"); c.commit()
                except Exception:
                    pass
    # flags d'enrichissement (idempotence : ne jamais re-tenter un titre déjà traité)
    tcols = [r[1] for r in c.execute("PRAGMA table_info(tracks)")]
    for col in ("enriched", "shazam_tried"):
        if col not in tcols:
            try:
                c.execute(f"ALTER TABLE tracks ADD COLUMN {col} INTEGER DEFAULT 0"); c.commit()
            except Exception:
                pass
    for r in c.execute("SELECT path, artist FROM tracks WHERE primary_artist IS NULL OR primary_artist='' OR merge_key IS NULL OR merge_key=''").fetchall():
        pa = _artist_for(r["path"], r["artist"])
        c.execute("UPDATE tracks SET primary_artist=?, merge_key=? WHERE path=?", (pa, _merge_key(pa), r["path"]))
    # corrige le double-nesting « Spotify\Spotify\… » (306 titres groupés à tort sous « Spotify »)
    for r in c.execute("SELECT path, artist FROM tracks WHERE primary_artist='Spotify'").fetchall():
        pa = _artist_for(r["path"], r["artist"])
        if pa and pa != "Spotify":
            c.execute("UPDATE tracks SET primary_artist=?, merge_key=? WHERE path=?", (pa, _merge_key(pa), r["path"]))
    for r in c.execute("SELECT id, artist FROM videos WHERE primary_artist IS NULL OR primary_artist='' OR merge_key IS NULL OR merge_key=''").fetchall():
        pa = _primary(r["artist"])
        c.execute("UPDATE videos SET primary_artist=?, merge_key=? WHERE id=?", (pa, _merge_key(pa), r["id"]))
    c.commit()
    _clean_glued_titles(c)
    sync_catalog(c, _merge_key, _folder_artist)
    _lib_artist_keys_cache["keys"] = None


def _clean_vtitle(t: str) -> str:
    """Titre d'affichage : enlève les suffixes parasites (Official Music Video), (1)…"""
    t = (t or "").strip()
    t = re.sub(r'\s*[\(\[][^\)\]]*?(official|lyric|music video|visuali|audio only|hd|4k|mv|clip officiel|paroles)[^\)\]]*[\)\]]', '', t, flags=re.I)
    t = re.sub(r'\s*\((\d+)\)\s*$', '', t)          # « (1) » des doublons
    t = re.sub(r'\s{2,}', ' ', t).strip(' -_')
    return t or "Inconnu"


def _vdedup_key(artist: str, title: str) -> str:
    """Clé de dédup (artiste+titre normalisés) → on garde la MEILLEURE qualité par clé."""
    s = f"{artist} {title}".lower()
    s = re.sub(r'[\(\[][^\)\]]*[\)\]]', ' ', s)     # tout ce qui est entre () []
    s = re.sub(r'\b(official|offical|lyric[s]?|music|video|audio|visualizer|hd|4k|mv|clip|officiel|paroles?|feat|ft|with|prod)\b', ' ', s)
    s = re.sub(r'[^a-z0-9]+', '', s)
    return s[:64] or "x"


def _parse_video(fp: str) -> tuple[str, str]:
    """(artiste, titre d'affichage) depuis le sidecar .json, sinon « Artiste - Titre »,
    sinon dossier d'artiste parent."""
    p = Path(fp)
    in_folder = p.parent.resolve() != Path(VIDEO_ROOT).resolve()
    folder = p.parent.name
    stem = p.stem
    j_art = j_tit = ""
    js = p.with_suffix(".json")
    if js.exists():
        try:
            d = json.loads(js.read_text(encoding="utf-8", errors="replace"))
            j_art = (d.get("artist") or d.get("creator") or d.get("uploader") or d.get("channel") or "").strip()
            j_tit = (d.get("track") or d.get("title") or "").strip()
        except Exception:
            pass
    a = t = ""
    if " - " in stem:
        a, t = stem.split(" - ", 1)
        a, t = a.strip(), t.strip()
    else:
        t = stem.strip()
    artist = j_art or a or (folder if in_folder else "") or "Inconnu"
    title = _clean_vtitle(j_tit or t or stem)
    return artist.strip() or "Inconnu", title


def _read_tags(fp: str) -> dict | None:
    """Lit les tags d'une piste (titre/artiste/album/pochette/durée). Repli arbo dossier."""
    p = Path(fp)
    folder_artist = p.parent.parent.name if p.parent.parent != p.anchor else ""
    folder_album  = p.parent.name
    title = artist = album = album_artist = genre = year = ""
    track_no = disc_no = 0
    duration = 0.0
    has_cover = 0
    if _MUTAGEN_OK:
        try:
            ext = p.suffix.lower()
            if ext in (".m4a", ".aac", ".mp4"):
                m = MP4(fp); t = m.tags or {}
                def g(k):
                    v = t.get(k); return (v[0] if v else "")
                title = str(g("\xa9nam")); artist = "; ".join(str(v) for v in (t.get("\xa9ART") or [])); album = str(g("\xa9alb"))
                album_artist = "; ".join(str(v) for v in (t.get("aART") or [])); genre = str(g("\xa9gen")); year = str(g("\xa9day"))[:4]
                if t.get("trkn"): track_no = t["trkn"][0][0]
                if t.get("disk"): disc_no = t["disk"][0][0]
                has_cover = 1 if t.get("covr") else 0
                duration = float(getattr(m.info, "length", 0) or 0)
            else:
                m = mutagen.File(fp)
                if m is not None:
                    def gg(*keys):
                        for k in keys:
                            v = m.tags.get(k) if m.tags else None
                            if v: return str(v[0])
                        return ""
                    def artists(*keys):
                        for k in keys:
                            v = m.tags.get(k) if m.tags else None
                            if v:
                                values = getattr(v, "text", v)
                                return "; ".join(str(x) for x in values) if isinstance(values, (list, tuple)) else str(values)
                        return ""
                    title = gg("title", "TIT2"); artist = artists("artist", "TPE1")
                    album = gg("album", "TALB"); album_artist = artists("albumartist", "TPE2")
                    genre = gg("genre", "TCON"); year = gg("date", "year", "TDRC")[:4]
                    tn = gg("tracknumber", "TRCK")
                    if tn:
                        try: track_no = int(str(tn).split("/")[0])
                        except Exception: pass
                    dn = gg("discnumber", "TPOS")
                    try: disc_no = int(str(dn).split("/")[0]) if dn else 0
                    except (ValueError, TypeError): pass
                    duration = float(getattr(m.info, "length", 0) or 0)
                    # pochette embarquée (mp3 APIC / flac pictures)
                    try:
                        if getattr(m, "pictures", None): has_cover = 1
                        elif m.tags and any(k.startswith("APIC") for k in m.tags.keys()): has_cover = 1
                    except Exception: pass
        except Exception:
            pass
    title  = (title or p.stem).strip()
    artist = (artist or _folder_artist(fp) or folder_artist or "Inconnu").strip()
    album  = (album or folder_album or "Inconnu").strip()
    if not has_cover:  # pochette de dossier ?
        for nm in ("cover.jpg", "folder.jpg", "cover.png", "folder.png"):
            if (p.parent / nm).exists(): has_cover = 1; break
    has_lrc = 1 if any(p.with_suffix(ext).is_file() for ext in (".lrc", ".ttml")) else 0
    album_artist = canonical_album_artist(album_artist or _folder_artist(fp), artist)
    return {
        "title": title, "artist": artist, "album": album,
        "album_artist": (album_artist or artist).strip(),
        "album_key": _akey(album_artist or artist, album), "track_no": track_no or 0,
        "disc_no": disc_no or 0, "year": year or "", "genre": genre or "",
        "duration": duration, "has_cover": has_cover, "has_lrc": has_lrc,
    }


def _scan_library(force: bool = False):
    """Scanne MUSIC_ROOT → music.db (incrémental par mtime)."""
    with _lock:
        if _scan["running"]:
            return
        _scan.update(running=True, done=False, phase="recensement", scanned=0, tracks=0)
    try:
        c = _conn(); _init_db(c)
        available_roots = [r for r in MUSIC_ROOTS if os.path.isdir(r)]
        if not available_roots:
            _scan["phase"] = "disque musique indisponible"
            return
        recover_pending(c, MUSIC_ROOT)
        known = {r["path"]: r["mtime"] for r in c.execute("SELECT path, mtime FROM tracks")}
        tags_version = c.execute("SELECT val FROM reco_meta WHERE key='music_tags_version'").fetchone()
        reread_tags = force or not tags_version or tags_version[0] != "credits-v2"
        files = []
        if available_roots:
            from itertools import chain
            for root, _dirs, names in chain.from_iterable(os.walk(base, onerror=lambda exc: (_ for _ in ()).throw(exc)) for base in available_roots):
                _dirs[:] = [d for d in _dirs if d != QUARANTINE]
                for n in names:
                    if os.path.splitext(n)[1].lower() in AUDIO_EXT:
                        files.append(os.path.join(root, n))
        _scan["tracks"] = len(files)
        _scan["phase"] = "lecture des tags"
        seen = set()
        batch = 0
        for fp in files:
            seen.add(fp)
            try:
                mt = os.path.getmtime(fp)
            except Exception:
                continue
            if not reread_tags and known.get(fp) == mt:
                _scan["scanned"] += 1
                continue
            meta = _read_tags(fp)
            if meta:
                _pa = _artist_for(fp, meta["artist"])
                c.execute("""INSERT INTO tracks
                    (id, path, title, artist, album, album_artist, album_key, track_no, disc_no,
                     year, genre, duration, has_cover, has_lrc, mtime, primary_artist, merge_key)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET path=excluded.path, title=excluded.title, artist=excluded.artist, album=excluded.album, album_artist=excluded.album_artist, album_key=excluded.album_key, track_no=excluded.track_no, disc_no=excluded.disc_no, year=COALESCE(NULLIF(excluded.year,''),tracks.year), genre=COALESCE(NULLIF(excluded.genre,''),tracks.genre), duration=excluded.duration, has_cover=MAX(tracks.has_cover,excluded.has_cover), has_lrc=excluded.has_lrc, mtime=excluded.mtime, primary_artist=excluded.primary_artist, merge_key=excluded.merge_key""",
                    (_tid(fp), fp, meta["title"], meta["artist"], meta["album"], meta["album_artist"],
                     meta["album_key"], meta["track_no"], meta["disc_no"], meta["year"], meta["genre"],
                     meta["duration"], meta["has_cover"], meta["has_lrc"], mt, _pa, _merge_key(_pa)))
                batch += 1
                if batch % 300 == 0:
                    c.commit()
            _scan["scanned"] += 1
        # purge des fichiers disparus
        if known:
            gone = [p for p in known if p not in seen and (_under_source_roots(p, available_roots) or not _under_source_roots(p,MUSIC_ROOTS))]
            for p in gone:
                c.execute("DELETE FROM tracks WHERE path=?", (p,))
        c.execute("INSERT OR REPLACE INTO reco_meta VALUES('music_tags_version','credits-v2')")
        c.commit()
        _migrate_primary(c)
        _scan["phase"] = "vérification des doublons audio"
        def _progress(done, total):
            _scan.update(scanned=done, tracks=total)
        if os.environ.get("CV_MUSIC_AUTOCLEAN", "1") != "0":
            _scan["cleanup"] = clean_duplicates(c, MUSIC_ROOT, FFMPEG, _merge_key, _progress)
        _scan["tracks"] = c.execute("SELECT COUNT(*) FROM tracks").fetchone()[0]
        _scan["scanned"] = _scan["tracks"]
        cleanup = _scan.setdefault("cleanup", {})
        cleanup["removed_total"] = c.execute("SELECT COUNT(*) FROM music_duplicates").fetchone()[0]
        (_BASE / "cache" / "music_cleanup_last.json").write_text(
            json.dumps(cleanup, ensure_ascii=False, indent=2), encoding="utf-8")
        _lib_artist_keys_cache["keys"] = None
        _scan_videos(c, force)
        c.commit()
        c.close(); c = None
        _scan["phase"] = "terminé"; _scan["done"] = True
        print(f"[music] scan terminé : {_scan['tracks']} pistes, {cleanup.get('removed', 0)} copies identiques écartées")
        _vinyl_metadata.notify_library_changed()
        # reco v3 : consolide bucket/lang/era des titres ajoutés (idempotent, rapide)
        threading.Thread(target=_build_reco, daemon=True).start()
    except Exception as exc:
        _scan["phase"] = f"erreur: {exc}"
        print(f"[music] scan erreur: {exc}")
    finally:
        if "c" in locals() and c is not None: c.close()
        _scan["running"] = False


def index_one(fp: str) -> dict | None:
    """Indexe UN fichier audio tout juste ajouté (ex. titre entendu à la radio, téléchargé) :
    même traitement qu'une piste du scan, sans rescanner les 12 000 titres. Renvoie la ligne
    {id, title, artist, album, duration, has_cover} ou None."""
    if not fp or not os.path.isfile(fp) or os.path.splitext(fp)[1].lower() not in AUDIO_EXT:
        return None
    meta = _read_tags(fp)
    if not meta:
        return None
    try:
        mt = os.path.getmtime(fp)
    except Exception:
        mt = time.time()
    _pa = _artist_for(fp, meta["artist"])
    c = _conn(); _init_db(c)
    try:
        c.execute("""INSERT INTO tracks
            (id, path, title, artist, album, album_artist, album_key, track_no, disc_no,
             year, genre, duration, has_cover, has_lrc, mtime, primary_artist, merge_key)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET path=excluded.path, title=excluded.title, artist=excluded.artist, album=excluded.album, album_artist=excluded.album_artist, album_key=excluded.album_key, track_no=excluded.track_no, disc_no=excluded.disc_no, year=COALESCE(NULLIF(excluded.year,''),tracks.year), genre=COALESCE(NULLIF(excluded.genre,''),tracks.genre), duration=excluded.duration, has_cover=MAX(tracks.has_cover,excluded.has_cover), has_lrc=excluded.has_lrc, mtime=excluded.mtime, primary_artist=excluded.primary_artist, merge_key=excluded.merge_key""",
            (_tid(fp), fp, meta["title"], meta["artist"], meta["album"], meta["album_artist"],
             meta["album_key"], meta["track_no"], meta["disc_no"], meta["year"], meta["genre"],
             meta["duration"], meta["has_cover"], meta["has_lrc"], mt, _pa, _merge_key(_pa)))
        c.commit()
        sync_catalog(c, _merge_key, _folder_artist, [_tid(fp)])
        _lib_artist_keys_cache["keys"] = None
        r = c.execute("SELECT id, title, artist, album, duration, has_cover FROM tracks WHERE id=?",
                      (_tid(fp),)).fetchone()
    finally:
        c.close()
    threading.Thread(target=_build_reco, daemon=True).start()
    _vinyl_metadata.notify_library_changed()
    return dict(r) if r else None


def _scan_videos(c, force: bool = False):
    """Scanne VIDEO_ROOT → table videos. DÉDUP : pour un même (artiste, titre), on ne
    garde QUE le fichier de meilleure qualité (plus gros = meilleure résolution/bitrate)."""
    _scan["phase"] = "clips vidéo"
    available_roots = [r for r in VIDEO_ROOTS if os.path.isdir(r)]
    if not available_roots:
        return
    best: dict[str, dict] = {}   # dedup_key -> meilleur fichier
    from itertools import chain
    for root, _dirs, names in chain.from_iterable(os.walk(base) for base in available_roots):
        for n in names:
            if os.path.splitext(n)[1].lower() not in VIDEO_EXT:
                continue
            fp = os.path.join(root, n)
            try:
                size = os.path.getsize(fp)
            except Exception:
                continue
            artist, title = _parse_video(fp)
            dk = _vdedup_key(artist, title)
            cur = best.get(dk)
            if cur is None or size > cur["size"]:
                best[dk] = {"path": fp, "artist": artist, "title": title, "dedup_key": dk,
                            "ext": os.path.splitext(n)[1].lower().lstrip("."), "size": size}
    for row in c.execute("SELECT path FROM videos").fetchall():
        if _under_source_roots(row[0], available_roots) or not _under_source_roots(row[0], VIDEO_ROOTS):
            c.execute("DELETE FROM videos WHERE path=?", (row[0],))
    for v in best.values():
        try:
            mt = os.path.getmtime(v["path"])
        except Exception:
            mt = 0
        _vpa = _primary(v["artist"])
        c.execute("""INSERT OR REPLACE INTO videos (id, path, artist, title, dedup_key, ext, size, mtime, primary_artist, merge_key)
                     VALUES (?,?,?,?,?,?,?,?,?,?)""",
                  (_tid(v["path"]), v["path"], v["artist"], v["title"], v["dedup_key"], v["ext"], v["size"], mt,
                   _vpa, _merge_key(_vpa)))
    c.commit()
    _clip_idx["at"] = 0.0           # index « déjà là » (anti-doublon) relu au prochain appel
    print(f"[music] clips : {len(best)} vidéos (après dédup meilleure qualité)")


def _index_downloaded_clip(c, fp):
    """Un seul fichier ajouté : aucune suppression/réanalyse de la vidéothèque."""
    path = Path(fp).resolve()
    if not path.is_relative_to(Path(VIDEO_ROOT).resolve()) or not path.is_file() or path.suffix.lower() not in VIDEO_EXT:
        raise ValueError("Fichier du clip téléchargé introuvable")
    artist, title = _parse_video(str(path))
    key, stat = _vdedup_key(artist, title), path.stat()
    previous = c.execute("SELECT path,size FROM videos WHERE dedup_key=?", (key,)).fetchall()
    if any((r["size"] or 0) >= stat.st_size and Path(r["path"]).is_file() for r in previous):
        return
    primary = _primary(artist)
    with c:
        c.execute("DELETE FROM videos WHERE dedup_key=?", (key,))
        c.execute("""INSERT OR REPLACE INTO videos
            (id,path,artist,title,dedup_key,ext,size,mtime,primary_artist,merge_key)
            VALUES(?,?,?,?,?,?,?,?,?,?)""", (_tid(str(path)), str(path), artist, title, key,
            path.suffix.lower().lstrip("."), stat.st_size, stat.st_mtime, primary, _merge_key(primary)))
    _clip_idx["at"] = 0.0


def _path_of(tid: str) -> str | None:
    c = _conn()
    tid = resolve_id(c, tid)
    r = c.execute("SELECT path FROM tracks WHERE id=?", (tid,)).fetchone()
    if not r:
        r = c.execute("SELECT path FROM videos WHERE id=?", (tid,)).fetchone()
    c.close()
    return r["path"] if r else None


def _extract_cover(fp: str) -> bytes | None:
    """Pochette : tags embarqués (mutagen) sinon image du dossier."""
    p = Path(fp)
    if _MUTAGEN_OK:
        try:
            ext = p.suffix.lower()
            if ext in (".m4a", ".aac", ".mp4"):
                t = (MP4(fp).tags or {})
                if t.get("covr"): return bytes(t["covr"][0])
            else:
                m = mutagen.File(fp)
                if getattr(m, "pictures", None):
                    return m.pictures[0].data
                if m and m.tags:
                    for k in m.tags.keys():
                        if k.startswith("APIC"):
                            return m.tags[k].data
        except Exception:
            pass
    for nm in ("cover.jpg", "folder.jpg", "cover.png", "folder.png"):
        f = p.parent / nm
        if f.exists():
            try: return f.read_bytes()
            except Exception: pass
    return None


def register_music_routes(app, admin_check=None, current_user=None):
    """admin_check : callable () -> bool (admin courant). current_user : callable () -> dict|None
    (l'utilisateur courant, pour les playlists + demandes). Fournis par server.py."""
    _is_admin = admin_check or (lambda: False)
    _cur = current_user or (lambda: None)
    _vinyl_metadata.register_routes(app, root=_BASE, music_db=MUSIC_DB,
                                    current_user=_cur, resolve_id=resolve_id)

    try:                                   # garantit le schéma + l'artiste principal au démarrage
        _c0 = _conn(); _init_db(_c0); _migrate_primary(_c0); _c0.close()
    except Exception:
        pass
    _artist_cache_load()
    @app.before_request
    def _music_aliases():
        if not request.path.startswith("/api/music/") or request.path in ("/api/music/delete-track", "/api/music/entities"):
            return
        if request.path.startswith("/api/music/saved-sessions"):
            return
        args = request.view_args or {}
        data = request.get_json(silent=True) if request.is_json else None
        if "tid" in args or isinstance(data, dict):
            c = _conn()
            try:
                if "tid" in args: args["tid"] = resolve_id(c, args["tid"])
                if isinstance(data, dict):
                    for key in ("id", "item_id", "cover_id", "seed_id"):
                        if isinstance(data.get(key), str): data[key] = resolve_id(c, data[key])
                    for key in ("ids", "exclude"):
                        if isinstance(data.get(key), list):
                            data[key] = [resolve_id(c, item) if isinstance(item, str) else item for item in data[key]]
            finally:
                c.close()

    # AUTO-ENRICHISSEMENT toutes les 24h (sans bouton) : se souvient de la dernière exécution,
    # idempotent (flags enriched/shazam_tried → ne re-tente jamais un titre déjà traité).
    def _auto_enrich():
        try:
            mk = _BASE / "cache" / "enrich_last.json"
            last = 0
            if mk.exists():
                try: last = float(json.loads(mk.read_text()).get("ts", 0))
                except Exception: last = 0
            if time.time() - last < 86400 or _enrich_state["running"]:
                return
            mk.write_text(json.dumps({"ts": time.time()}))
            time.sleep(20)              # laisse le serveur démarrer tranquillement
            _enrich_run(800, use_shazam=True)
        except Exception:
            pass
    threading.Thread(target=_auto_enrich, daemon=True).start()

    def _warm_charts():
        """Pré-remplit le cache des palmarès (18 classements) au démarrage → le 1er
        chargement de l'accueil À DISTANCE est instantané (pas 18 appels Deezer en direct)."""
        try:
            time.sleep(8)
            from music_charts import service
            service(_BASE,_CHART_DEFS)
        except Exception:
            pass
    threading.Thread(target=_warm_charts, daemon=True).start()
    def _uid():
        u = _cur() or {}
        return u.get("id")

    @app.route("/api/music/artist-similar")
    def _m_artist_similar():
        name = (request.args.get("name") or "").strip()
        if not name:
            return jsonify([])
        rel = _deezer_related(name)
        # « Fans aiment aussi » = UNIQUEMENT des artistes présents dans MA bibliothèque
        # (pas de suggestions externes non jouables). Match par clé de fusion.
        lib = _library_artist_keys()
        out = [a for a in rel if _merge_key(a.get("name", "")) in lib]
        return jsonify(out)

    # ── Profil + photo d'artiste (Deezer/AudioDB/Wikipedia/Genius/Last.fm, caché) ──
    @app.route("/api/music/artist-profile")
    def _m_artist_profile():
        name = (request.args.get("name") or "").strip()
        if not name:
            return jsonify({"error": "missing name"}), 400
        prof = _get_artist_profile(name) or {"name": name, "has_profile": False}
        return jsonify(prof)

    @app.route("/api/music/artist-image")
    def _m_artist_image():
        """Photo d'artiste cachée sur disque (sert le fichier local → offline + rapide)."""
        name = (request.args.get("name") or "").strip()
        if not name:
            return abort(404)
        p = _artist_img_path(name)
        if not (p.exists() and p.stat().st_size > 0):
            p = _ensure_artist_img(name)
        if p and Path(p).exists():
            return send_file(str(p), mimetype="image/jpeg", conditional=True, max_age=2592000)
        return abort(404)

    @app.route("/api/music/album-art")
    def _m_album_art():
        """Pochette d'album de secours (Deezer) pour les albums sans image embarquée.
        NON BLOQUANT : si pas en cache, on télécharge en arrière-plan et on répond 404
        (le client affiche le dégradé, la pochette apparaîtra au prochain chargement)."""
        artist = (request.args.get("artist") or "").strip()
        album = (request.args.get("album") or "").strip()
        if not album:
            return abort(404)
        p = _album_art_path(artist, album)
        if p.exists():
            if p.stat().st_size > 0:
                return send_file(str(p), mimetype="image/jpeg", conditional=True, max_age=2592000)
            return abort(404)
        threading.Thread(target=lambda: _ensure_album_art(artist, album), daemon=True).start()
        return abort(404)

    @app.route("/api/music/status")
    def _m_status():
        c = _conn()
        try:
            n = c.execute("SELECT COUNT(*) FROM tracks").fetchone()[0]
            na = c.execute("SELECT COUNT(DISTINCT artist_key) FROM track_artists").fetchone()[0]
            nb = c.execute("SELECT COUNT(DISTINCT album_key) FROM track_albums").fetchone()[0]
        except Exception:
            n = na = nb = 0
        try:
            nv  = c.execute("SELECT COUNT(*) FROM videos").fetchone()[0]
            nva = c.execute("SELECT COUNT(DISTINCT artist) FROM videos").fetchone()[0]
        except Exception:
            nv = nva = 0
        c.close()
        try: admin = bool(_is_admin())
        except Exception: admin = False
        return jsonify({"available": _MUTAGEN_OK, "root_ok": os.path.isdir(MUSIC_ROOT),
                        "video_root_ok": os.path.isdir(VIDEO_ROOT), "is_admin": admin,
                        "tracks": n, "artists": na, "albums": nb,
                        "videos": nv, "video_artists": nva,
                        "scanning": _scan["running"], "phase": _scan["phase"],
                        "scanned": _scan["scanned"], "total": _scan["tracks"],
                        "cleanup": _scan.get("cleanup", {})})

    @app.route("/api/music/rescan", methods=["POST"])
    def _m_rescan():
        """Rescan de la bibliothèque musique. Compte obligatoire : l'APK l'appelle
        après un téléchargement (compte non-admin possible) → tout compte connecté
        peut lancer un rescan INCRÉMENTAL, au plus une fois par minute (anti-rafale).
        Le rescan FORCÉ (vide la table puis relit ~12 000 fichiers) = admin seulement."""
        if not _cur():
            return jsonify({"ok": False, "error": "auth",
                            "reason": "Connexion requise."}), 401
        force = bool((request.get_json(silent=True) or {}).get("force"))
        try:
            admin = bool(_is_admin())
        except Exception:
            admin = False
        if force and not admin:
            return jsonify({"ok": False, "error": "forbidden",
                            "reason": "Rescan complet réservé à l'administrateur."}), 403
        now = time.time()
        with _rescan_gate["lock"]:
            if _scan["running"]:
                return jsonify({"ok": True, "queued": False, "reason": "déjà en cours"})
            if not admin and now - _rescan_gate["ts"] < _RESCAN_MIN_GAP:
                return jsonify({"ok": True, "queued": False, "reason": "rescan récent"})
            _rescan_gate["ts"] = now
        threading.Thread(target=lambda: _scan_library(force=force), daemon=True).start()
        return jsonify({"ok": True, "queued": True})

    # ── ENRICHISSEMENT (admin) : pochettes HD + genre + année (Deezer) + Shazam audio ──
    @app.route("/api/music/enrich", methods=["POST"])
    def _m_enrich():
        try:
            if not _is_admin():
                return jsonify({"error": "forbidden"}), 403
        except Exception:
            pass
        if _enrich_state["running"]:
            return jsonify({"running": True})
        b = request.get_json(silent=True) or {}
        limit = max(1, min(2000, int(b.get("limit") or 400)))
        use_shazam = bool(b.get("shazam"))
        threading.Thread(target=lambda: _enrich_run(limit, use_shazam), daemon=True).start()
        return jsonify({"ok": True})

    @app.route("/api/music/enrich-status")
    def _m_enrich_status():
        left, _ = _shazam_quota_left()
        st = dict(_enrich_state)
        st["shazam_left"] = left
        st["shazamio"] = _SHAZAMIO_OK
        return jsonify(st)

    @app.route("/api/music/enrich-stop", methods=["POST"])
    def _m_enrich_stop():
        try:
            admin = bool(_is_admin())
        except Exception:
            admin = False
        if not admin:                           # comme /api/music/enrich : admin seul
            return jsonify({"error": "forbidden"}), 403
        _enrich_state["running"] = False
        return jsonify({"ok": True})

    @app.route("/api/music/artists")
    def _m_artists():
        c = _conn()
        rows = c.execute("""
            SELECT a.name AS pa, a.artist_key AS mk,
                   COUNT(DISTINCT t.id) AS n, COUNT(DISTINCT r.album_key) AS albums,
                   MAX(CASE WHEN t.has_cover=1 THEN t.id END) AS cover
            FROM track_artists a JOIN tracks t ON t.id=a.track_id
            JOIN track_albums r ON r.track_id=t.id
            GROUP BY a.artist_key""").fetchall()
        c.close()
        return _directory_page(_group_by_merge(rows,"albums"),"artists")

    def _group_by_merge(rows, count2=None):
        """Fusionne les variantes d'un même artiste (par merge_key) → 1 entrée, nom
        canonique = la variante avec le + de titres."""
        groups = {}
        for r in rows:
            pa = r["pa"]
            if not pa:
                continue
            mk = r["mk"] or _merge_key(pa)
            g = groups.get(mk)
            if g is None:
                g = groups[mk] = {"name": pa, "tracks": 0, "cover_id": "", "_best": -1}
                if count2:
                    g[count2] = 0
            g["tracks"] += r["n"]
            if count2:
                g[count2] += (r[count2] or 0)
            if r["cover"] and not g["cover_id"]:
                g["cover_id"] = r["cover"]
            if r["n"] > g["_best"]:
                g["_best"] = r["n"]; g["name"] = pa
        res = [{k: v for k, v in g.items() if k != "_best"} for g in groups.values()]
        res.sort(key=lambda a: _sort_key(a["name"]))
        return res

    def _directory_page(items, kind):
        """Optional bounded pages; existing album/artist consumers keep their array contract."""
        if "limit" not in request.args and "offset" not in request.args:
            return jsonify(items)
        try:
            limit = max(1,min(120,int(request.args.get("limit",60))))
            offset = max(0,int(request.args.get("offset",0)))
        except (TypeError,ValueError):
            return jsonify({"error":"invalid pagination"}),400
        fold = lambda v: "".join(x for x in unicodedata.normalize("NFKD",str(v or "")).casefold() if not unicodedata.combining(x))
        natural = lambda v: tuple((0,int(part)) if part.isdigit() else (1,part) for part in re.split(r"(\d+)",fold(v)))
        words = fold(request.args.get("q","")).split()
        fields = ("name",) if kind == "artists" else ("album","artist","year")
        items = [item for item in items if all(word in fold(" ".join(str(item.get(f) or "") for f in fields)) for word in words)]
        formats=None
        if kind=="albums":
            from music_physical_editions import available_formats,select_format
            supports=lambda item:available_formats(item.get('physical') or {}) or ['unknown']
            formats={"all":len(items),"vinyl":0,"cd":0,"unknown":0}
            for item in items:
                for media_type in supports(item):formats[media_type]+=1
            selected=request.args.get("format","all")
            if selected not in formats:return jsonify({"error":"invalid format"}),400
            if selected!='all':items=[{**item,'physical':select_format(item.get('physical') or {},selected)} for item in items if selected in supports(item)]
        sort = request.args.get("sort") or ("name" if kind == "artists" else "title")
        allowed = ("name","name-desc","tracks","albums") if kind == "artists" else ("title","title-desc","artist","year-desc","year-asc","added")
        if sort not in allowed: return jsonify({"error":"invalid sort"}),400
        if kind == "artists":
            key = lambda item: natural(item["name"])
            if sort in ("tracks","albums"): key = lambda item: (-int(item.get(sort) or 0),natural(item["name"]))
        else:
            title = lambda item: (natural(item["album"]),natural(item["artist"]),item["key"])
            key = title
            if sort == "artist": key = lambda item: (natural(item["artist"]),title(item))
            if sort == "added": key = lambda item: (-float(item.get("added_at") or 0),title(item))
            if sort.startswith("year"):
                def key(item):
                    match = re.match(r"\d{4}",str(item.get("year") or ""))
                    year = int(match[0]) if match else 0
                    return (not bool(year),year if sort == "year-asc" else -year,title(item))
        items.sort(key=key,reverse=sort in ("name-desc","title-desc"))
        total = len(items); page = items[offset:offset+limit]; next_offset = min(total,offset+len(page))
        result={kind:page,"total":total,"next_offset":next_offset,"has_more":next_offset<total}
        if formats is not None:result["formats"]=formats
        return jsonify(result)

    @app.route("/api/music/albums")
    def _m_albums():
        artist = (request.args.get("artist") or "").strip()
        c = _conn()
        keys = equivalent_artist_keys(c,artist,_merge_key(artist)) if artist else []
        where = "WHERE r.album_key IN (SELECT ar.album_key FROM track_albums ar JOIN track_artists a ON a.track_id=ar.track_id WHERE a.artist_key IN ("+",".join("?" for _ in keys)+"))" if artist else ""
        rows = c.execute(f"""
            SELECT r.album_key, r.album, r.artist, MAX(r.year) AS year,
                   COUNT(DISTINCT t.id) AS n, MAX(r.mtime) AS added_at,
                   JSON_GROUP_ARRAY(DISTINCT NULLIF(TRIM(t.genre),'')) AS genres,
                   MAX(CASE WHEN t.has_cover=1 THEN t.id END) AS cover_id
            FROM track_albums r JOIN tracks t ON t.id=r.track_id {where}
            GROUP BY r.album_key ORDER BY r.album COLLATE NOCASE""",
            keys).fetchall()
        credits = {}
        if request.args.get("credits") == "1":
            # Les collaborations viennent du catalogue de crédits, jamais d'un découpage de noms.
            names = {}
            for credit in c.execute("SELECT artist_key,name,COUNT(*) AS n FROM track_artists GROUP BY artist_key,name ORDER BY n DESC,name COLLATE NOCASE"):
                names.setdefault(credit["artist_key"],credit["name"])
            for credit in c.execute("SELECT DISTINCT r.album_key,a.artist_key FROM track_albums r JOIN track_artists a ON a.track_id=r.track_id ORDER BY a.artist_key"):
                if names.get(credit["artist_key"]):
                    credits.setdefault(credit["album_key"],[]).append({"key":credit["artist_key"],"name":names[credit["artist_key"]]})
        c.close()
        out = [{"key":r["album_key"], "album":r["album"], "artist":r["artist"], "album_artist":r["artist"],
                "genres":sorted({genre for raw in json.loads(r["genres"] or "[]") if (genre := _norm_genre(raw or ""))},key=str.casefold),
                "year":r["year"] or "", "tracks":r["n"], "cover_id":r["cover_id"] or "", "added_at":r["added_at"] or 0} for r in rows]
        if request.args.get("credits") == "1":
            for album in out:
                album["artist_credits"] = credits.get(album["key"],[])
        if artist:
            out.sort(key=lambda d: int(str(d["year"])[:4]) if str(d["year"])[:4].isdigit() else 0, reverse=True)
        from music_physical_editions import enrich_albums
        enrich_albums(_BASE,out)
        return _directory_page(out,"albums")

    @app.route("/api/music/album")
    def _m_album():
        key = (request.args.get("key") or "").strip()
        if not key: return abort(400)
        c = _conn()
        keys = resolve_album_keys(c,key)
        marks = ",".join("?" for _ in keys)
        rows = c.execute(f"""
            SELECT t.id,t.title,t.artist,r.album,r.track_no,r.disc_no,t.duration,t.has_cover,t.has_lrc,r.year
            FROM track_albums r JOIN tracks t ON t.id=r.track_id
            WHERE r.album_key IN ({marks}) GROUP BY t.id
            ORDER BY r.disc_no,r.track_no,t.title COLLATE NOCASE""", keys).fetchall()
        c.close()
        return jsonify([dict(r) for r in rows])

    @app.route("/api/music/entities", methods=["POST"])
    def _m_entities():
        """Authoritative credits and album appearances for visible track links."""
        data = request.get_json(silent=True) or {}
        ids = data.get("ids") if isinstance(data, dict) else None
        if not isinstance(ids, list) or len(ids) > 100 or any(not isinstance(t, str) or len(t) > 160 for t in ids):
            return jsonify({"error": "invalid ids"}), 400
        if not ids:
            return jsonify({})
        c = _conn()
        try:
            aliases = {tid: resolve_id(c, tid) for tid in dict.fromkeys(ids)}
            keys = list(dict.fromkeys(aliases.values()))
            marks = ",".join("?" for _ in keys)
            out = {r["id"]: {"id":r["id"], "artists":[], "albums":[], "album_key":r["album_key"]}
                   for r in c.execute(f"SELECT id,album_key FROM tracks WHERE id IN ({marks})", keys)}
            for r in c.execute(f"SELECT track_id,name FROM track_artists WHERE track_id IN ({marks}) ORDER BY position,name", keys):
                if r["track_id"] in out:
                    out[r["track_id"]]["artists"].append(r["name"])
            for r in c.execute(f"""SELECT r.track_id,r.album_key AS key,r.album,r.artist,r.year,
                    (SELECT t2.id FROM track_albums r2 JOIN tracks t2 ON t2.id=r2.track_id
                     WHERE r2.album_key=r.album_key AND t2.has_cover=1 LIMIT 1) AS cover_id
                    FROM track_albums r WHERE r.track_id IN ({marks}) ORDER BY r.album,r.album_key""", keys):
                if r["track_id"] in out:
                    out[r["track_id"]]["albums"].append({k:r[k] or "" for k in ("key","album","artist","year","cover_id")})
            return jsonify({original:out[tid] for original,tid in aliases.items() if tid in out})
        finally:
            c.close()

    @app.route("/api/music/artist-tracks")
    def _m_artist_tracks():
        name = (request.args.get("name") or "").strip()
        if not name: return jsonify([])
        c = _conn()
        keys = equivalent_artist_keys(c,name,_merge_key(name))
        slots = ",".join("?" for _ in keys)
        rows = c.execute(f"""
            SELECT t.id,t.title,t.artist,t.album,t.duration,t.has_cover,t.has_lrc,t.track_no,t.disc_no,t.year
            FROM tracks t WHERE EXISTS(
                SELECT 1 FROM track_artists a WHERE a.track_id=t.id AND a.artist_key IN ({slots}))
            ORDER BY t.title COLLATE NOCASE,t.album COLLATE NOCASE,t.id""", keys).fetchall()
        c.close()
        return jsonify([dict(r) for r in rows])

    @app.route("/api/music/search")
    def _m_search():
        q = (request.args.get("q") or "").strip()
        if len(q) < 2:
            return jsonify({"tracks": [], "artists": [], "albums": []})
        like = f"%{q}%"
        c = _conn()
        # ── TITRES : recherche MULTI-CHAMPS (titre + artiste + album + genre), TOKENISÉE
        #    (chaque mot doit toucher un champ → « juno carpenter » marche), DÉDOUBLONNÉE
        #    (1 ligne par morceau, plus de doublons « collés ») et CLASSÉE (titres d'abord,
        #    puis artiste ; correspondance en préfixe remontée). Avant : `title LIKE ?` seul
        #    → taper un ARTISTE ou un GENRE ne renvoyait aucun titre.
        toks = [t for t in re.split(r"\s+", q) if t]
        tclauses, tparams = [], []
        for tok in toks:
            lk = f"%{tok}%"
            tclauses.append("(title LIKE ? OR primary_artist LIKE ? OR artist LIKE ? OR album LIKE ? OR genre LIKE ? OR EXISTS(SELECT 1 FROM track_artists a WHERE a.track_id=tracks.id AND a.name LIKE ?) OR EXISTS(SELECT 1 FROM track_albums r WHERE r.track_id=tracks.id AND r.album LIKE ?))")
            tparams += [lk, lk, lk, lk, lk, lk, lk]
        twhere = " AND ".join(tclauses) or "1"
        pref = f"{q}%"
        tr = c.execute(f"""SELECT id, title, artist, album, duration, has_cover, has_lrc
            FROM tracks WHERE {twhere}
            ORDER BY
              CASE WHEN title LIKE ? THEN 0
                   WHEN (primary_artist LIKE ? OR artist LIKE ?) THEN 1 ELSE 2 END,
              CASE WHEN title LIKE ? THEN 0 ELSE 1 END,
              title COLLATE NOCASE
            LIMIT 40""", tparams + [like, like, like, pref]).fetchall()
        ar = c.execute("""
            SELECT a.name AS pa,a.artist_key AS mk,COUNT(DISTINCT t.id) AS n,
                   MAX(CASE WHEN t.has_cover=1 THEN t.id END) AS cover
            FROM track_artists a JOIN tracks t ON t.id=a.track_id WHERE a.name LIKE ?
            GROUP BY a.artist_key LIMIT 60""", (like,)).fetchall()
        al = c.execute("""SELECT r.album_key AS key,r.album,r.artist,
            MAX(CASE WHEN t.has_cover=1 THEN t.id END) AS cover_id
            FROM track_albums r JOIN tracks t ON t.id=r.track_id WHERE r.album LIKE ?
            GROUP BY r.album_key ORDER BY r.album COLLATE NOCASE LIMIT 20""", (like,)).fetchall()
        c.close()
        artists = [{"name": g["name"], "tracks": g["tracks"], "cover_id": g["cover_id"]} for g in _group_by_merge(ar)][:20]
        return jsonify({
            "tracks":  [dict(r) for r in tr],
            "artists": artists,
            "albums":  [{"key": r["key"], "album": r["album"], "artist": r["artist"], "cover_id": r["cover_id"] or ""} for r in al],
        })

    @app.route("/api/music/stream/<tid>")
    def _m_stream(tid):
        import media_storage
        fp = _path_of(tid)
        if not fp or not media_storage.exists(fp):
            return abort(404)
        ext = os.path.splitext(fp)[1].lower()
        mime = {".m4a": "audio/mp4", ".aac": "audio/aac", ".mp3": "audio/mpeg",
                ".flac": "audio/flac", ".opus": "audio/ogg", ".ogg": "audio/ogg",
                ".wav": "audio/wav", ".wma": "audio/x-ms-wma"}.get(ext, "audio/mpeg")
        return media_stream.send_file(fp, mimetype=mime, conditional=True)

    @app.route("/api/music/download/<tid>")
    def _m_download(tid):
        """Téléchargement d'un titre pour l'écoute HORS-LIGNE, avec choix de QUALITÉ :
          • high (défaut) : fichier d'ORIGINE (meilleure qualité, + gros) ;
          • normal        : ré-encodé AAC ~128 kbps (≈ 2× plus léger) ;
          • low           : ré-encodé AAC ~96 kbps (le plus léger).
        Les versions ré-encodées sont MISES EN CACHE (cache/music_dl/<id>_<q>.m4a) → transcodage
        une seule fois. En cas d'échec ffmpeg, on renvoie l'original (jamais d'erreur bloquante)."""
        from app.core import hidden_subprocess as subprocess
        import media_storage
        q = (request.args.get("q") or "high").lower()
        fp = _path_of(tid)
        if not fp or not media_storage.exists(fp):
            return abort(404)
        ext = os.path.splitext(fp)[1].lower()
        _orig_mime = {".m4a": "audio/mp4", ".aac": "audio/aac", ".mp3": "audio/mpeg",
                      ".flac": "audio/flac", ".opus": "audio/ogg", ".ogg": "audio/ogg",
                      ".wav": "audio/wav", ".wma": "audio/x-ms-wma"}.get(ext, "audio/mpeg")
        if q not in ("normal", "low"):
            return media_stream.send_file(fp, mimetype=_orig_mime, conditional=True)
        br = "96k" if q == "low" else "128k"
        dl_dir = _BASE / "cache" / "music_dl"
        dl_dir.mkdir(parents=True, exist_ok=True)
        out = dl_dir / f"{tid}_{q}.m4a"
        if not out.exists() or out.stat().st_size == 0:
            try:
                nw = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
                subprocess.run([FFMPEG, "-y", "-i", fp, "-vn", "-map", "0:a:0", "-c:a", "aac",
                                "-b:a", br, "-movflags", "+faststart", str(out)],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                               creationflags=nw, timeout=120)
            except Exception:
                return media_stream.send_file(fp, mimetype=_orig_mime, conditional=True)
        if not out.exists() or out.stat().st_size == 0:
            return media_stream.send_file(fp, mimetype=_orig_mime, conditional=True)
        return media_stream.send_file(str(out), mimetype="audio/mp4", conditional=True)

    @app.route("/api/music/cover/<tid>")
    def _m_cover(tid):
        COVER_DIR.mkdir(parents=True, exist_ok=True)
        cached = COVER_DIR / f"{tid}.img"
        if cached.exists():
            return send_file(str(cached), mimetype="image/jpeg", conditional=True)
        fp = _path_of(tid)
        if not fp:
            return abort(404)
        data = _extract_cover(fp)
        if not data:
            return abort(404)
        try: cached.write_bytes(data)
        except Exception: pass
        ct = "image/png" if data[:8] == b"\x89PNG\r\n\x1a\n" else "image/jpeg"
        return Response(data, content_type=ct)

    @app.route("/api/music/lyrics-preparation")
    def _m_lyrics_preparation():
        if not _is_admin():
            return jsonify({"error": "forbidden"}), 403
        from app.core import music_lyrics_auto
        return jsonify({**_lyrics_alignment.status(), 'automatic': music_lyrics_auto.status()})

    @app.route("/api/music/lyrics/<tid>")
    def _m_lyrics(tid):
        fp = _path_of(tid)
        try:
            exists = bool(fp) and Path(fp).is_file()
        except OSError:
            exists = False
        if not exists:
            return jsonify(empty_lyrics())
        local = read_sidecar_lyrics(fp)
        original_rich = local is not None and (local.get('source') == 'sidecar_ttml' or local.get('sync_level') == 'word')
        if original_rich:
            coverage = _lyrics_alignment.completion(local)
            if coverage['complete']:
                return jsonify({**local, 'alignment_pending': False, 'alignment_status': {
                    'state': 'ready', 'pending': False, 'completed': True,
                    'aligned_lines': coverage['aligned_lines'], 'total_lines': coverage['total_lines'],
                    'source': local.get('source')}})
        # Keep usable line lyrics visible while an exact-match community lookup runs.
        c = _conn()
        try:
            r = c.execute("SELECT id, title, primary_artist, artist, album, duration FROM tracks WHERE id=?", (tid,)).fetchone()
        finally:
            c.close()
        track = dict(r) if r else {}
        def prepared(source):
            from app.core import music_lyrics_auto
            # Aucun modèle ni attente GPU dans le thread HTTP.
            known = music_lyrics_auto.source_for({**track,'path':fp}) or source
            cached = music_lyrics_auto.get_cached(track,fp,known)
            state = music_lyrics_auto.request(track,fp,known)
            return {**(cached or source), 'alignment_pending': bool(state.get('pending')),
                    'alignment_status': state}
        rich = local if original_rich else _lyrics_catalog.get_cached(track)
        if rich is not None:
            coverage = _lyrics_alignment.completion(rich)
            if coverage['complete']:
                return jsonify({**rich, 'alignment_pending': False, 'alignment_status': {
                    'state': 'ready', 'pending': False, 'completed': True,
                    'aligned_lines': coverage['aligned_lines'], 'total_lines': coverage['total_lines'],
                    'source': rich.get('source')}})
            if not rich.get('synced'):
                return jsonify(prepared(rich))
            # A rich source can still contain untimed lines. Resume only those;
            # the alignment worker keeps the source's original words and voices.
            aligned = _lyrics_alignment.get_cached(track, fp, rich)
            status = _lyrics_alignment.request(track, fp, rich)
            return jsonify({**(aligned or rich), 'alignment_pending': bool(status and status.get('pending')),
                            'alignment_status': status})
        pending = _lyrics_catalog.request(track)
        if local is not None:
            if not local.get('synced') or local.get('sync_level') != 'line':
                return jsonify({**prepared(local), 'rich_pending': pending})
            aligned = _lyrics_alignment.get_cached(track, fp, local)
            status = _lyrics_alignment.request(track, fp, local)
            return jsonify({**(aligned or local), 'rich_pending': pending,
                            'alignment_pending': bool(status and status.get('pending')),
                            'alignment_status': status})
        plain = _fallback_lyrics((r["primary_artist"] or r["artist"]) if r else "", r["title"] if r else "")
        try:
            return jsonify({**prepared(plain_lyrics(plain, "online")), 'rich_pending': pending})
        except LyricsFormatError:
            return jsonify({**prepared(empty_lyrics()), 'rich_pending': pending})

    # ── CLIPS VIDÉO (D:\musique_server\Vidéo) ──────────────────────────────────
    @app.route("/api/music/video-artists")
    def _mv_artists():
        c = _conn()
        rows = c.execute("""SELECT COALESCE(NULLIF(primary_artist,''), artist) AS pa, merge_key AS mk,
            COUNT(*) AS n, MAX(CASE WHEN 1 THEN id END) AS cover
            FROM videos GROUP BY COALESCE(NULLIF(primary_artist,''), artist)""").fetchall()
        c.close()
        merged = _group_by_merge(rows)
        return jsonify([{"name": g["name"], "videos": g["tracks"], "sample": g["cover_id"]} for g in merged])

    @app.route("/api/music/videos")
    def _mv_list():
        artist = (request.args.get("artist") or "").strip()
        c = _conn()
        if artist:
            rows = c.execute("""SELECT id, artist, title, ext FROM videos
                WHERE merge_key=? ORDER BY title COLLATE NOCASE""", (_merge_key(artist),)).fetchall()
        else:
            rows = c.execute("SELECT id, artist, title, ext FROM videos ORDER BY artist COLLATE NOCASE, title COLLATE NOCASE LIMIT 1000").fetchall()
        c.close()
        return jsonify([dict(r) for r in rows])

    @app.route("/api/music/video-search")
    def _mv_search():
        q = (request.args.get("q") or "").strip()
        if len(q) < 2:
            return jsonify([])
        c = _conn()
        rows = c.execute("""SELECT id, artist, title, ext FROM videos
            WHERE title LIKE ? OR artist LIKE ? ORDER BY artist COLLATE NOCASE, title COLLATE NOCASE LIMIT 60""",
            (f"%{q}%", f"%{q}%")).fetchall()
        c.close()
        return jsonify([dict(r) for r in rows])

    @app.route("/api/music/video-library")
    def _mv_library():
        """Page Clips du site (static_next/js/clips.js) : TOUT le catalogue des clips en un
        appel, avec ce que /api/music/videos ne donne pas — date d'ajout (mtime), artiste
        principal + clé de fusion, et, quand la bibliothèque MUSIQUE les connaît, le genre
        dominant de l'artiste puis l'année / l'énergie / l'humeur du MÊME titre (même
        artiste, titre normalisé). Sert « Nouveautés » et les rangées par genre, décennie
        et énergie. Lecture seule (~60 ms pour 700 clips)."""
        import re as _re

        def _tn(s):
            s = unicodedata.normalize("NFKC", s or "").casefold()
            s = _re.sub(r"\(.*?\)|\[.*?\]", " ", s)
            s = _re.sub(r"\b(feat|ft|featuring|with|remix|version|clip|official|video|audio|lyrics?|hd|4k)\b.*", " ", s)
            return _re.sub(r"[\W_]+", " ", s).strip()

        c = _conn()
        try:
            vids = c.execute("""SELECT id, artist, title, mtime,
                COALESCE(NULLIF(primary_artist,''), artist) AS pa, merge_key AS mk
                FROM videos ORDER BY mtime DESC""").fetchall()
            keys = {v["mk"] for v in vids}
            genre = {}                        # genre DOMINANT de l'artiste (ses titres audio)
            for r in c.execute("""SELECT merge_key mk, genre g, COUNT(*) n FROM tracks
                    WHERE genre IS NOT NULL AND genre != '' GROUP BY merge_key, genre"""):
                if r["mk"] in keys and (r["mk"] not in genre or r["n"] > genre[r["mk"]][1]):
                    genre[r["mk"]] = (r["g"], r["n"])
            try:
                rows = c.execute("SELECT merge_key mk, title, year, energy, mood FROM tracks").fetchall()
            except Exception:                 # base d'avant la reco v4 (ni énergie ni humeur)
                rows = c.execute("SELECT merge_key mk, title, year, NULL AS energy, '' AS mood FROM tracks").fetchall()
            meta = {}                         # (artiste, titre normalisé) → année, énergie, humeur
            for r in rows:
                if r["mk"] not in keys:
                    continue
                m = meta.setdefault((r["mk"], _tn(r["title"])), {"year": 0, "energy": None, "mood": ""})
                try:
                    y = int(str(r["year"] or "")[:4] or 0)
                except ValueError:
                    y = 0
                if y > 1900 and (not m["year"] or y < m["year"]):
                    m["year"] = y             # plus ancienne édition = année de sortie
                if m["energy"] is None and r["energy"] is not None:
                    m["energy"] = round(float(r["energy"]), 2)
                if not m["mood"] and r["mood"]:
                    m["mood"] = r["mood"]
        finally:
            c.close()
        out = []
        for v in vids:
            m = meta.get((v["mk"], _tn(v["title"]))) or {}
            out.append({"id": v["id"], "title": v["title"], "artist": v["artist"], "pa": v["pa"],
                        "mk": v["mk"], "added": int(v["mtime"] or 0),
                        "genre": (genre.get(v["mk"]) or ("",))[0], "year": m.get("year") or 0,
                        "energy": m.get("energy"), "mood": m.get("mood") or ""})
        # Artistes dont la photo est DÉJÀ en cache : la page ne demande que celles-là dans
        # ses rangées (pas de 404 ni de recherche réseau bloquante pour les autres).
        photos = []
        for n in sorted({v["pa"] for v in vids if v["pa"]}):
            try:
                p = _artist_img_path(n)
                if p.exists() and p.stat().st_size > 0:
                    photos.append(n)
            except Exception:
                pass
        return jsonify({"videos": out, "count": len(out), "photos": photos})

    @app.route("/api/music/video-for-track")
    def _mv_for_track():
        """Y a-t-il un CLIP vidéo pour ce titre en lecture ? → {id: ...} sinon {}.
        Sert le bouton « Passer au clip » (masqué s'il n'y a pas de clip)."""
        import re as _re
        title = (request.args.get("title") or "").strip()
        artist = (request.args.get("artist") or "").strip()
        if not title:
            return jsonify({})
        def _norm(s: str) -> str:
            s = unicodedata.normalize('NFKC', (s or "")).casefold()   # unicode-aware (titres russes/CJK/coréens)
            s = _re.sub(r"\(.*?\)|\[.*?\]", " ", s)        # enlève (feat…), [remix]…
            s = _re.sub(r"\b(feat|ft|featuring|with|remix|version|clip|official|video|audio|lyrics?|hd|4k)\b.*", " ", s)
            s = _re.sub(r"[\W_]+", " ", s).strip()          # garde le non-latin (\W = unicode en Py3)
            return s
        nt = _norm(title)
        if len(nt) < 2:
            return jsonify({})
        # MÊME artiste principal OBLIGATOIRE. Avant, l'artiste n'était qu'un bonus de score →
        # on affichait le clip d'un AUTRE artiste dont le titre « contenait » le nom (ex.
        # « you » ⊂ « your » : "Lose Your Love" → clip "You"). On compare le 1er artiste
        # normalisé ; sans artiste fiable, aucun clip (mieux que le mauvais).
        def _first(s):
            return (s or "").split(",")[0].strip()   # virgule seule (Au/Ra, AC/DC gardés entiers)
        na = _merge_key(_first(artist)) if artist else ""
        if not na:
            return jsonify({})
        c = _conn()
        rows = c.execute("SELECT id, artist, title FROM videos").fetchall()
        c.close()
        best = None  # (score, id)
        for r in rows:
            if _merge_key(_first(r["artist"] or "")) != na:
                continue
            vt = _norm(r["title"])
            if not vt:
                continue
            exact = vt == nt
            # « contient » seulement si le plus court fait ≥5 lettres normalisées (évite les
            # faux positifs courts) — sûr car déjà restreint au même artiste.
            contains = min(len(nt), len(vt)) >= 5 and (nt in vt or vt in nt)
            if not (exact or contains):
                continue
            score = 2 if exact else 1
            if best is None or score > best[0]:
                best = (score, r["id"])
        return jsonify({"id": best[1]} if best else {})

    @app.route("/api/music/clip-exists")
    def _mv_clip_exists():
        """Contrat C-S1 : ce clip est-il DÉJÀ dans les clips ? `?q=Artiste - Titre`,
        `?artist=&title=` ou `?url=<lien YouTube>` → {exists, video, match}. Une requête qui
        n'est qu'un nom d'artiste n'est jamais « déjà là » (ambigu)."""
        q = (request.args.get("q") or "").strip()[:300]
        artist = (request.args.get("artist") or "").strip()[:200]
        title = (request.args.get("title") or "").strip()[:200]
        url = (request.args.get("url") or "").strip()[:300]
        if not (q or url or (artist and title)):
            return jsonify({"exists": False, "video": None, "match": None,
                            "error": "q, artist+title ou url attendu"}), 400
        have = _clip_lookup(query=q or None, artist=artist or None, title=title or None, url=url or None)
        if not have:
            return jsonify({"exists": False, "video": None, "match": None})
        return jsonify({"exists": True, "match": have["match"],
                        "video": {k: have[k] for k in ("id", "title", "artist")}})

    @app.route("/api/music/video/stream/<tid>")
    def _mv_stream(tid):
        c = _conn()
        r = c.execute("SELECT path FROM videos WHERE id=?", (tid,)).fetchone()
        c.close()
        import media_storage
        if not r or not media_storage.exists(r["path"]):
            return abort(404)
        ext = os.path.splitext(r["path"])[1].lower()
        mime = {".mp4": "video/mp4", ".webm": "video/webm", ".mkv": "video/x-matroska",
                ".m4v": "video/mp4", ".mov": "video/quicktime", ".avi": "video/x-msvideo"}.get(ext, "video/mp4")
        return media_stream.send_file(r["path"], mimetype=mime, conditional=True)

    @app.route("/api/music/video/thumb/<tid>")
    def _mv_thumb(tid):
        VTHUMB_DIR.mkdir(parents=True, exist_ok=True)
        cached = VTHUMB_DIR / f"{tid}.jpg"
        if cached.exists():
            return send_file(str(cached), mimetype="image/jpeg", conditional=True)
        c = _conn()
        r = c.execute("SELECT path FROM videos WHERE id=?", (tid,)).fetchone()
        c.close()
        if not r or not os.path.exists(r["path"]):
            return abort(404)
        # Vignette = 1 frame à ~15 s via ffmpeg (lazy, cachée).
        try:
            import subprocess
            nw = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
            subprocess.run([FFMPEG, "-y", "-ss", "15", "-i", r["path"], "-frames:v", "1",
                            "-vf", "scale=480:-1", str(cached)],
                           timeout=30, creationflags=nw,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception:
            pass
        if cached.exists():
            return send_file(str(cached), mimetype="image/jpeg", conditional=True)
        return abort(404)

    # ── ADMIN : ajouter un clip (recherche YouTube par nom → confirmer → DL ; ou lien) ──
    @app.route("/api/music/yt-search")
    def _mv_ytsearch():
        if not _is_admin():
            return jsonify({"error": "forbidden"}), 403
        q = (request.args.get("q") or "").strip()
        if len(q) < 2:
            return jsonify([])
        try:
            import ytdl
            res = ytdl.search(q, 20)
        except ImportError:
            return jsonify({"error": "yt-dlp manquant"}), 500
        except Exception as exc:
            return jsonify({"error": str(exc)}), 500
        # « Déjà là » pour chaque résultat : même lien déjà téléchargé, sinon même artiste +
        # titre (découpés du titre YouTube) → l'app grise / marque « Déjà dans tes clips ».
        idx, src = _clip_index(), _clip_src_map()
        out = []
        for e in res:
            vid = e.get("id") or ""
            have = _clip_by_yt(vid, idx, src)
            if not have:
                a, t = ytdl.split_artist_title(e.get("title") or "", e)
                have = _clip_have(a, t, idx) if a and a != "Divers" and t else None
            out.append({"id": vid, "title": e.get("title") or "", "channel": e.get("channel") or "",
                        "duration": e.get("duration") or 0, "views": e.get("views") or 0,
                        "url": e.get("url") or (f"https://www.youtube.com/watch?v={vid}" if vid else ""),
                        "thumb": e.get("thumb") or (f"https://i.ytimg.com/vi/{vid}/mqdefault.jpg" if vid else ""),
                        "have": have})
        return jsonify(out)

    @app.route("/api/music/yt-qualities")
    def _mv_ytqualities():
        """Définitions réellement disponibles pour une vidéo → l'app propose un choix
        DYNAMIQUE (4K seulement si la 4K existe vraiment)."""
        if not _is_admin():
            return jsonify({"error": "forbidden"}), 403
        url = (request.args.get("url") or "").strip()
        if not url:
            return jsonify({"error": "lien manquant"}), 400
        qs = _yt_qualities(url)
        return jsonify({"best": qs[0]["height"] if qs else 0, "qualities": qs})

    @app.route("/api/music/yt-download", methods=["POST"])
    def _mv_ytdownload():
        if not _is_admin():
            return jsonify({"error": "forbidden"}), 403
        body = request.get_json(silent=True) or {}
        url = (body.get("url") or "").strip()
        artist = (body.get("artist") or "").strip()
        title = (body.get("title") or "").strip()
        # quality = hauteur voulue (2160, 1080…) ; absent ou 0 = le maximum disponible.
        try:
            max_h = int(body.get("quality") or 0)
        except (TypeError, ValueError):
            max_h = 0
        if not url:
            return jsonify({"ok": False, "error": "lien manquant"}), 400
        import ytdl
        if not ytdl.is_youtube_url(url):
            return jsonify({"ok": False, "error": "lien YouTube attendu"}), 400
        force = bool(body.get("force"))
        yid = ytdl.video_id(url)
        # ANTI-DOUBLON : ce lien (ou ce même artiste + titre) est déjà dans les clips → on le
        # dit au lieu de retélécharger ; `force: true` = télécharger quand même.
        if not force:
            have = _clip_lookup(url=url, artist=(artist if artist != "Divers" else ""), title=title)
            if have:
                return jsonify({"ok": False, "exists": True, "match": have["match"],
                                "video": {k: have[k] for k in ("id", "title", "artist")}})
        jb = _clip_active_job(yt_id=yid)
        if jb:                              # même vidéo déjà en file / en cours : pas de doublon
            ytdl.subscribe(jb["id"],int((_cur() or {}).get("id") or 0))
            return jsonify({"ok": True, "exists": False, "already_queued": True, "job": jb})
        # File unique (un téléchargement à la fois, yt-dlp tenu à jour) : ytdl.py
        job = ytdl.submit("clip", user=(_cur() or {}).get("username", ""), notify_user_id=int((_cur() or {}).get("id") or 0), url=url, yt_id=yid,
                          artist=artist, clip_title=title, max_h=max_h, force=force,
                          title=(f"{artist} - {title}" if title else url))
        return jsonify({"ok": True, "job": job, "exists": False})

    @app.route("/api/music/dl-status")
    def _mv_dlstatus():
        """État du téléchargement de clip : la DERNIÈRE tâche « clip » de la file (en file
        d'attente, en cours, terminée ou en échec) — format historique conservé."""
        import ytdl
        with _dl_lock:
            st = dict(_dl_state)
        jb = ytdl.job_for("clip")
        if jb:
            st.update(title=jb.get("title") or st.get("title", ""), quality=jb.get("quality") or st.get("quality", ""))
            if jb["status"] in ("queued", "running"):
                st.update(running=True, pct=jb.get("pct") or 0, error="",
                          phase=jb.get("phase") or "téléchargement", position=jb.get("position", 0))
            elif jb["status"] == "done":
                st.update(running=False, pct=100, phase="terminé", error="")
            else:
                st.update(running=False, phase="erreur", error=jb.get("error") or "échec")
        st["queue"] = [j for j in ytdl.jobs(admin=True) if j["kind"] == "clip"][:10]
        return jsonify(st)

    # ── PLAYLISTS (musique ou clips) ───────────────────────────────────────────
    # Contrat C1 : une playlist MUSIQUE accepte aussi des clips vidéo, notés « clip:<id> »
    # (id de la table videos) ; une playlist de clips (kind video) garde des ids nus.
    def _clip_id(item_id):
        s = str(item_id or "")
        return s[5:] if s.startswith("clip:") else s

    def _clip_item(v, item_id=None):
        """Élément « clip » d'une playlist (format C1), URLs relatives (le client ajoute tk)."""
        vid = v["id"]
        return {"kind": "clip", "id": vid, "item_id": item_id or f"clip:{vid}",
                "title": v.get("title") or "", "artist": v.get("artist") or "",
                "duration": 0, "ext": v.get("ext") or "",
                "thumb": f"/api/music/video/thumb/{vid}",
                "stream": f"/api/music/video/stream/{vid}"}

    def _pl_cover(c, kind, pid):
        # Cover PERSO choisie par l'utilisateur (id d'un titre, ou 'pl<pid>' = image uploadée
        # servie par la route /api/music/cover/<id> depuis COVER_DIR/pl<pid>.img).
        try:
            cust = c.execute("SELECT cover FROM playlists WHERE id=?", (pid,)).fetchone()
            if cust and cust["cover"]:
                return cust["cover"]
        except Exception:
            pass
        if kind == "video":
            row = c.execute("""SELECT i.item_id FROM playlist_items i WHERE i.playlist_id=?
                               ORDER BY i.position LIMIT 1""", (pid,)).fetchone()
            return _clip_id(row["item_id"]) if row else ""   # vignette = l'id du clip
        # Playlist musique : pochette du premier TITRE (les clips « clip:<id> » n'en ont pas)
        row = c.execute("""SELECT i.item_id FROM playlist_items i WHERE i.playlist_id=?
                           AND i.item_id NOT LIKE 'clip:%' ORDER BY i.position LIMIT 1""", (pid,)).fetchone()
        if not row:
            return ""
        r = c.execute("SELECT id FROM tracks WHERE id=? AND has_cover=1", (row["item_id"],)).fetchone()
        return r["id"] if r else row["item_id"]

    @app.route("/api/music/playlists")
    def _pl_list():
        uid = _uid()
        if not uid:
            return jsonify([])
        kind = (request.args.get("kind") or "").strip()
        c = _conn()
        q = "SELECT id, name, kind, created_at FROM playlists WHERE user_id=?"
        a = [uid]
        if kind:
            q += " AND kind=?"; a.append(kind)
        q += " ORDER BY created_at DESC"
        out = []
        for p in c.execute(q, a).fetchall():
            n = c.execute("SELECT COUNT(*) FROM playlist_items WHERE playlist_id=?", (p["id"],)).fetchone()[0]
            covers = []
            if p["kind"] == "music":               # mosaïque de 4 pochettes DISTINCTES pour les cartes
                covers = list(dict.fromkeys(r[0] for r in c.execute("""
                    SELECT COALESCE((SELECT t2.id FROM tracks t2 WHERE t2.album_key=t.album_key AND t2.has_cover=1 LIMIT 1), '')
                    FROM playlist_items i JOIN tracks t ON t.id=i.item_id
                    WHERE i.playlist_id=? ORDER BY i.position LIMIT 24""", (p["id"],)).fetchall() if r[0]))[:4]
            out.append({"id": p["id"], "name": p["name"], "kind": p["kind"], "count": n,
                        "cover_id": _pl_cover(c, p["kind"], p["id"]), "covers": covers})
        c.close()
        return jsonify(out)

    @app.route("/api/music/playlists", methods=["POST"])
    def _pl_create():
        uid = _uid()
        if not uid:
            return jsonify({"error": "connexion requise"}), 403
        b = request.get_json(silent=True) or {}
        name = (b.get("name") or "").strip()[:80]
        kind = "video" if b.get("kind") == "video" else "music"
        if not name:
            return jsonify({"error": "nom manquant"}), 400
        c = _conn()
        cur = c.execute("INSERT INTO playlists (user_id, name, kind, created_at) VALUES (?,?,?,?)",
                        (uid, name, kind, time.time()))
        c.commit(); pid = cur.lastrowid; c.close()
        return jsonify({"ok": True, "id": pid})

    def _pl_checkpoint(c, pid, action):
        name = c.execute("SELECT name FROM playlists WHERE id=?", (pid,)).fetchone()["name"]
        rows = c.execute("""SELECT item_id,added_at FROM playlist_items
                            WHERE playlist_id=? ORDER BY position,item_id""", (pid,)).fetchall()
        c.execute("INSERT INTO playlist_history(playlist_id,created,action,name,items) VALUES(?,?,?,?,?)",
                  (pid, time.time(), action, name, json.dumps([tuple(row) for row in rows], ensure_ascii=False)))
        c.execute("""DELETE FROM playlist_history WHERE playlist_id=? AND id IN (
                     SELECT id FROM playlist_history WHERE playlist_id=? ORDER BY id DESC LIMIT -1 OFFSET 30)""", (pid, pid))

    @app.get("/api/music/playlist/<int:pid>/history")
    def _pl_history(pid):
        uid = _uid()
        with closing(_conn()) as c:
            if uid is None or not c.execute("SELECT 1 FROM playlists WHERE id=? AND user_id=?", (pid, uid)).fetchone():
                return jsonify(error="Playlist introuvable"), 404
            rows = c.execute("""SELECT id,created,action,name,items FROM playlist_history
                                WHERE playlist_id=? ORDER BY id DESC LIMIT 30""", (pid,)).fetchall()
        return jsonify([{"id": r["id"], "created": r["created"], "action": r["action"],
                         "name": r["name"], "count": len(json.loads(r["items"]))} for r in rows])

    @app.post("/api/music/playlist/<int:pid>/history/<int:revision>")
    def _pl_restore(pid, revision):
        uid = _uid()
        with closing(_conn()) as c, c:
            c.execute("BEGIN IMMEDIATE")
            if uid is None or not c.execute("SELECT 1 FROM playlists WHERE id=? AND user_id=?", (pid, uid)).fetchone():
                return jsonify(error="Playlist introuvable"), 404
            state = c.execute("SELECT name,items FROM playlist_history WHERE playlist_id=? AND id=?", (pid, revision)).fetchone()
            if not state:
                return jsonify(error="Révision introuvable"), 404
            mode = (request.get_json(silent=True) or {}).get("mode", "restore")
            entries = json.loads(state["items"])
            if mode == "restore":
                _pl_checkpoint(c, pid, "restore")
                c.execute("UPDATE playlists SET name=? WHERE id=?", (state["name"], pid))
                c.execute("DELETE FROM playlist_items WHERE playlist_id=?", (pid,))
                c.executemany("INSERT INTO playlist_items(playlist_id,item_id,position,added_at) VALUES(?,?,?,?)",
                              [(pid, item, pos, added) for pos, (item, added) in enumerate(entries)])
            elif mode == "missing":
                current = {r["item_id"] for r in c.execute("SELECT item_id FROM playlist_items WHERE playlist_id=?", (pid,))}
                missing = [(item, added) for item, added in entries if item not in current]
                if not missing:
                    return jsonify(ok=True, restored=0)
                _pl_checkpoint(c, pid, "restore")
                base = c.execute("SELECT coalesce(max(position), -1) FROM playlist_items WHERE playlist_id=?", (pid,)).fetchone()[0] + 1
                c.executemany("INSERT INTO playlist_items(playlist_id,item_id,position,added_at) VALUES(?,?,?,?)",
                              [(pid, item, base + offset, added) for offset, (item, added) in enumerate(missing)])
                return jsonify(ok=True, restored=len(missing))
            else:
                return jsonify(error="Action inconnue"), 400
        return jsonify(ok=True)

    @app.route("/api/music/playlists/<int:pid>", methods=["DELETE"])
    def _pl_delete(pid):
        uid = _uid()
        c = _conn()
        owns = c.execute("SELECT 1 FROM playlists WHERE id=? AND user_id=?", (pid, uid)).fetchone()
        if not owns:
            c.close(); return jsonify({"error": "introuvable"}), 404
        c.execute("DELETE FROM playlist_items WHERE playlist_id=?", (pid,))
        c.execute("DELETE FROM playlist_history WHERE playlist_id=?", (pid,))
        c.execute("DELETE FROM playlists WHERE id=?", (pid,))
        c.commit(); c.close()
        return jsonify({"ok": True})

    @app.route("/api/music/playlists/<int:pid>/rename", methods=["POST"])
    def _pl_rename(pid):
        uid = _uid()
        name = ((request.get_json(silent=True) or {}).get("name") or "").strip()[:80]
        if not name:
            return jsonify({"error": "nom manquant"}), 400
        c = _conn()
        c.execute("BEGIN IMMEDIATE")
        existing = c.execute("SELECT name FROM playlists WHERE id=? AND user_id=?", (pid, uid)).fetchone()
        if existing and existing["name"] != name:
            _pl_checkpoint(c, pid, "rename")
        c.execute("UPDATE playlists SET name=? WHERE id=? AND user_id=?", (name, pid, uid))
        c.commit(); c.close()
        return jsonify({"ok": True})

    # IMAGE de playlist : upload d'une image PERSO (multipart 'file') OU pochette d'un titre
    # (json {cover_id}) ; cover_id vide = revenir à la mosaïque auto.
    @app.route("/api/music/playlists/<int:pid>/cover", methods=["POST"])
    def _pl_set_cover(pid):
        uid = _uid()
        c = _conn()
        if not c.execute("SELECT 1 FROM playlists WHERE id=? AND user_id=?", (pid, uid)).fetchone():
            c.close(); return jsonify({"error": "introuvable"}), 404
        f = request.files.get("file")
        if f and getattr(f, "filename", ""):
            COVER_DIR.mkdir(parents=True, exist_ok=True)
            dst = COVER_DIR / f"pl{pid}.img"
            try:
                from PIL import Image
                img = Image.open(f.stream).convert("RGB")
                img.thumbnail((640, 640))
                img.save(str(dst), "JPEG", quality=85)
            except Exception:
                try:
                    f.stream.seek(0)
                except Exception:
                    pass
                dst.write_bytes(f.read())
            c.execute("UPDATE playlists SET cover=? WHERE id=?", (f"pl{pid}", pid))
            c.commit(); c.close()
            return jsonify({"ok": True, "cover_id": f"pl{pid}"})
        cid = ((request.get_json(silent=True) or {}).get("cover_id") or "").strip()
        c.execute("UPDATE playlists SET cover=? WHERE id=?", (cid or None, pid))
        c.commit(); c.close()
        return jsonify({"ok": True, "cover_id": cid})

    @app.route("/api/music/playlist/<int:pid>")
    def _pl_get(pid):
        uid = _uid()
        c = _conn()
        p = c.execute("SELECT id, name, kind, user_id FROM playlists WHERE id=?", (pid,)).fetchone()
        if not p or p["user_id"] != uid:
            c.close(); return jsonify({"error": "introuvable"}), 404
        ids = [r["item_id"] for r in c.execute(
            "SELECT item_id FROM playlist_items WHERE playlist_id=? ORDER BY position", (pid,)).fetchall()]
        items = []
        if ids:
            # Clips : ids nus dans une playlist de clips, « clip:<id> » dans une playlist musique
            is_video = p["kind"] == "video"
            vids = [_clip_id(i) for i in ids if is_video or str(i).startswith("clip:")]
            tids = [] if is_video else [i for i in ids if not str(i).startswith("clip:")]
            vrows, trows = {}, {}
            for chunk in range(0, len(vids), 500):
                part = vids[chunk:chunk + 500]
                vrows.update({r["id"]: dict(r) for r in c.execute(
                    f"SELECT id, artist, title, ext FROM videos WHERE id IN ({','.join('?' * len(part))})", part)})
            for chunk in range(0, len(tids), 500):
                part = tids[chunk:chunk + 500]
                trows.update({r["id"]: dict(r) for r in c.execute(
                    f"SELECT id, title, artist, album, duration, has_cover, has_lrc FROM tracks "
                    f"WHERE id IN ({','.join('?' * len(part))})", part)})
            for i in ids:                                  # conserve l'ordre
                if is_video or str(i).startswith("clip:"):
                    v = vrows.get(_clip_id(i))
                    if v:
                        items.append(_clip_item(v, i))
                elif i in trows:
                    items.append({**trows[i], "kind": "track", "item_id": i})
        c.close()
        return jsonify({"id": p["id"], "name": p["name"], "kind": p["kind"], "items": items})

    @app.get("/api/music/playlist/<int:pid>/export")
    def _pl_export(pid):
        uid = _uid()
        if not uid:
            return jsonify(error="Connexion requise"), 401
        fmt = request.args.get("format", "csv")
        if fmt not in ("m3u", "csv"):
            return jsonify(error="Format inconnu"), 400
        c = _conn()
        try:
            playlist = c.execute("SELECT kind FROM playlists WHERE id=? AND user_id=?", (pid, uid)).fetchone()
            if not playlist:
                return jsonify(error="Playlist introuvable"), 404
            rows = c.execute("""
                SELECT i.item_id,
                       coalesce(t.title, v.title) AS title, coalesce(t.artist, v.artist) AS artist,
                       t.album, t.duration, coalesce(t.path, v.path) AS path
                FROM playlist_items i
                LEFT JOIN tracks t ON ? != 'video' AND i.item_id NOT LIKE 'clip:%' AND t.id=i.item_id
                LEFT JOIN videos v ON v.id = CASE
                      WHEN i.item_id LIKE 'clip:%' THEN substr(i.item_id, 6)
                      WHEN ? = 'video' THEN i.item_id END
                WHERE i.playlist_id=? ORDER BY i.position, i.item_id
            """, (playlist["kind"], playlist["kind"], pid)).fetchall()
        finally:
            c.close()
        import media_storage

        def line(value):
            return " ".join(str(value or "").split())

        def csv_cell(value):
            cell = line(value)
            return "'" + cell if cell.startswith(("=", "+", "-", "@")) else cell

        output = io.StringIO(newline="")
        writer = csv.writer(output)
        if fmt == "csv":
            writer.writerow(["Position", "Titre", "Artiste", "Album", "Durée en secondes", "État", "Identifiant"])
        else:
            output.write("#EXTM3U\n")
        missing = 0
        for index, row in enumerate(rows, start=1):
            path = row["path"]
            available = False
            state = "Fichier manquant"
            if path and Path(path).is_absolute() and not any(char in path for char in ("\r", "\n", "\x00")):
                try:
                    available = media_storage.exists(path)
                except media_storage.Unavailable:
                    state = "Stockage injoignable"
            title, artist = line(row["title"]), line(row["artist"])
            duration = int(row["duration"] or 0)
            if not available:
                missing += 1
            if fmt == "csv":
                writer.writerow([index, csv_cell(title), csv_cell(artist), csv_cell(row["album"]), duration,
                                 "Disponible" if available else state, csv_cell(row["item_id"])])
            elif available:
                output.write(f"#EXTINF:{duration or -1},{artist + ' - ' if artist else ''}{title}\n{path}\n")
            else:
                output.write(f"#CINEVAULT-MANQUANT:{index} {title or line(row['item_id'])}\n")
        mime = "audio/x-mpegurl" if fmt == "m3u" else "text/csv"
        return Response(output.getvalue().encode("utf-8-sig" if fmt == "csv" else "utf-8"),
                        content_type=f"{mime}; charset=utf-8", headers={
                            "Content-Disposition": f'attachment; filename="CineVault-Playlist-{pid}.{fmt}"',
                            "X-CineVault-Missing": str(missing), "Cache-Control": "private, no-store",
                        })

    @app.route("/api/music/playlist/<int:pid>/items", methods=["POST"])
    def _pl_add(pid):
        uid = _uid()
        item_id = ((request.get_json(silent=True) or {}).get("item_id") or "").strip()
        if not item_id:
            return jsonify({"error": "item manquant"}), 400
        c = _conn()
        c.execute("BEGIN IMMEDIATE")
        pl = c.execute("SELECT kind FROM playlists WHERE id=? AND user_id=?", (pid, uid)).fetchone()
        if not pl:
            c.close(); return jsonify({"error": "introuvable"}), 404
        # Clip (contrat C1) : « clip:<id> » dans une playlist musique, id nu dans une
        # playlist de clips ; l'élément doit exister (sinon la playlist garderait un fantôme).
        if pl["kind"] == "video" or item_id.startswith("clip:"):
            vid = _clip_id(item_id)
            if not c.execute("SELECT 1 FROM videos WHERE id=?", (vid,)).fetchone():
                c.close(); return jsonify({"error": "clip introuvable"}), 404
            item_id = vid if pl["kind"] == "video" else f"clip:{vid}"
        elif not c.execute("SELECT 1 FROM tracks WHERE id=?", (item_id,)).fetchone():
            c.close(); return jsonify({"error": "titre introuvable"}), 404
        dup = c.execute("SELECT 1 FROM playlist_items WHERE playlist_id=? AND item_id=?", (pid, item_id)).fetchone()
        if not dup:
            _pl_checkpoint(c, pid, "add")
        mx = c.execute("SELECT COALESCE(MAX(position),-1) FROM playlist_items WHERE playlist_id=?", (pid,)).fetchone()[0]
        c.execute("INSERT OR IGNORE INTO playlist_items (playlist_id, item_id, position, added_at) VALUES (?,?,?,?)",
                  (pid, item_id, mx + 1, time.time()))
        if not dup and uid and pl["kind"] != "video" and not item_id.startswith("clip:"):
            # ranger un titre dans une playlist = il te plaît : même poids qu'un demi-like
            c.execute("""INSERT INTO track_scores(user_id, item_id, score) VALUES(?,?,2)
                ON CONFLICT(user_id, item_id) DO UPDATE SET score=MAX(-6, MIN(12, score+2))""", (uid, item_id))
        c.commit(); c.close()
        return jsonify({"ok": True, "item_id": item_id, "already": bool(dup)})

    @app.route("/api/music/playlist/<int:pid>/items/<item_id>", methods=["DELETE"])
    def _pl_remove(pid, item_id):
        uid = _uid()
        c = _conn()
        c.execute("BEGIN IMMEDIATE")
        if not c.execute("SELECT 1 FROM playlists WHERE id=? AND user_id=?", (pid, uid)).fetchone():
            c.close(); return jsonify({"error": "introuvable"}), 404
        if c.execute("SELECT 1 FROM playlist_items WHERE playlist_id=? AND item_id=?", (pid, item_id)).fetchone():
            _pl_checkpoint(c, pid, "remove")
        c.execute("DELETE FROM playlist_items WHERE playlist_id=? AND item_id=?", (pid, item_id))
        c.commit(); c.close()
        return jsonify({"ok": True})

    # ── IMPORT d'une playlist externe (lien Spotify / Deezer) → matchée à la biblio ──────
    @app.route("/api/music/import-playlist", methods=["POST"])
    def _pl_import():
        uid = _uid()
        if not uid:
            return jsonify({"error": "Connexion requise"}), 401
        if request.content_length and request.content_length > 3 * 1024 * 1024:
            return jsonify({"error": "Le fichier dépasse 2 Mo."}), 413
        body = request.get_json(silent=True) or {}
        from playlist_imports import create
        from app.core import playlist_worker
        try:
            if "track_ids" in body:
                c = _conn()
                try:
                    c.execute("PRAGMA busy_timeout=750")
                    return jsonify(create(c, uid, body))
                finally:
                    c.close()
            # Aucun import réseau ni parcours de catalogue dans le moteur de lecture.
            payload = {k: body[k] for k in ("url", "content", "filename", "name") if k in body}
            payload["db"] = str(MUSIC_DB)
            try:
                result = json.loads(playlist_worker.run(payload))
            except playlist_worker.Busy as error:
                return jsonify({"error": str(error), "retry_after": 2}), 503, {"Retry-After": "2"}
            if not result.get("ok"):
                return jsonify(result), 400
            if body.get("preview"):
                return jsonify(result)
            # Compatibilité avec les APK déjà installées : import direct par lien.
            if not result["track_ids"]:
                return jsonify({"error": "Aucun titre de cette playlist n’est présent dans ta bibliothèque.",
                                "missing": result["missing"], "warnings": result["warnings"]}), 400
            c = _conn()
            try:
                made = create(c, uid, result)
            finally:
                c.close()
            made.update(total=result["total"], missing=result["missing"], warnings=result["warnings"], source=result["source"])
            return jsonify(made)
        except ValueError as error:
            return jsonify({"error": str(error)}), 400

    # ── DEMANDES DE CLIP (utilisateurs → l'admin accepte/refuse) ───────────────
    @app.route("/api/music/requests", methods=["GET"])
    def _req_list():
        u = _cur() or {}
        uid = u.get("id")
        admin = _is_admin()
        c = _conn()
        if admin:
            rows = c.execute("SELECT * FROM mv_requests ORDER BY (status='pending') DESC, created_at DESC").fetchall()
        elif uid:
            rows = c.execute("SELECT * FROM mv_requests WHERE user_id=? ORDER BY created_at DESC", (uid,)).fetchall()
        else:
            rows = []
        c.close()
        # Téléchargement automatique en cours (file ytdl) : état en direct sur la demande
        import ytdl
        out = []
        for r in rows:
            d = dict(r)
            jb = ytdl.job_for("clip", req_id=d["id"])
            if jb and jb["status"] in ("queued", "running"):
                d["job"] = {"status": jb["status"], "pct": jb.get("pct") or 0,
                            "phase": jb.get("phase") or "", "position": jb.get("position") or 0}
            out.append(d)
        return jsonify({"is_admin": admin, "requests": out})

    @app.route("/api/music/requests", methods=["POST"])
    def _req_create():
        u = _cur() or {}
        uid = u.get("id")
        if not uid:
            return jsonify({"error": "connexion requise"}), 403
        import ytdl
        b = request.get_json(silent=True) or {}
        q = str(b.get("query") or "").strip()[:200]
        url = str(b.get("url") or "").strip()[:300]
        artist = str(b.get("artist") or "").strip()[:200]
        title = str(b.get("title") or "").strip()[:200]
        if url and not (ytdl.is_youtube_url(url) and ytdl.video_id(url)):
            url = ""                        # lien inutilisable → recherche du clip comme avant
        if not q:
            q = (f"{artist} - {title}" if artist and title else (title or artist or url))[:200]
        if not q:
            return jsonify({"error": "vide"}), 400
        # ANTI-DOUBLON : le clip est déjà là (même lien, ou même artiste + titre) → rien à créer
        have = _clip_lookup(query=q, url=url or None, artist=artist or None, title=title or None)
        if have:
            return jsonify({"ok": True, "exists": True, "match": have["match"],
                            "video": {k: have[k] for k in ("id", "title", "artist")}})
        yid = ytdl.video_id(url) if url else ""
        jb = _clip_active_job(yt_id=yid, query="" if url else q)
        if jb:                              # déjà en file / en cours : pas de 2e demande
            ytdl.subscribe(jb["id"],int(uid))
            return jsonify({"ok": True, "exists": False, "already_queued": True,
                            "id": jb.get("req_id"), "auto": True, "job": jb})
        c = _conn()
        cur = c.execute("INSERT INTO mv_requests (user_id, username, query, status, note, created_at) VALUES (?,?,?,?,?,?)",
                        (uid, u.get("username", ""), q, "pending", "", time.time()))
        rid = cur.lastrowid
        c.commit(); c.close()
        # Téléchargé TOUT DE SUITE (clip officiel, qualité max) — l'admin n'a plus rien à faire.
        # Avec un lien YouTube : ce clip-là directement (pas de nouvelle recherche).
        job = None
        try:
            if url:
                job = ytdl.submit("clip", user=u.get("username", ""), notify_user_id=int(uid), url=url, yt_id=yid, query=q,
                                  artist=artist, clip_title=title, req_id=rid,
                                  title=(f"{artist} - {title}" if artist and title else q))
            else:
                job = ytdl.submit("clip", user=u.get("username", ""), notify_user_id=int(uid), query=q, req_id=rid)
        except Exception as exc:
            _req_mark(rid, None, f"Recherche automatique : {exc}"[:200])
        return jsonify({"ok": True, "id": rid, "auto": bool(job), "job": job, "exists": False})

    @app.route("/api/music/requests/<int:rid>", methods=["POST"])
    def _req_update(rid):
        action = ((request.get_json(silent=True) or {}).get("action") or "").strip()
        if not _is_admin():
            return jsonify({"error": "forbidden"}), 403
        status = {"accept": "accepted", "refuse": "refused", "done": "done"}.get(action)
        if not status:
            return jsonify({"error": "action invalide"}), 400
        c = _conn()
        c.execute("UPDATE mv_requests SET status=? WHERE id=?", (status, rid))
        c.commit(); c.close()
        return jsonify({"ok": True})

    @app.route("/api/music/requests/<int:rid>", methods=["DELETE"])
    def _req_delete(rid):
        u = _cur() or {}
        c = _conn()
        r = c.execute("SELECT user_id FROM mv_requests WHERE id=?", (rid,)).fetchone()
        if not r or (r["user_id"] != u.get("id") and not _is_admin()):
            c.close(); return jsonify({"error": "forbidden"}), 403
        c.execute("DELETE FROM mv_requests WHERE id=?", (rid,))
        c.commit(); c.close()
        return jsonify({"ok": True})

    # ── ACCUEIL façon Spotify : historique, mixes perso, découvertes ───────────
    _TRACK_COLS = "id, title, artist, album, duration, has_cover, has_lrc"

    def _tracks_by_ids(c, ids):
        if not ids:
            return []
        ph = ",".join("?" * len(ids))
        # cover_id = pochette de l'ALBUM (un autre titre de l'album qui en a une) → plus de
        # cartes noires pour les titres sans pochette embarquée.
        rows = {r["id"]: dict(r) for r in c.execute(f"""
            SELECT t.id, t.title, t.artist, t.album, t.duration, t.has_cover, t.has_lrc,
                   (SELECT t2.id FROM tracks t2 WHERE t2.album_key=t.album_key AND t2.has_cover=1 LIMIT 1) AS cover_id
            FROM tracks t WHERE t.id IN ({ph})""", ids)}
        return [rows[i] for i in ids if i in rows]

    def _resolve_saved_session_tracks(ids):
        c = _conn()
        try:
            aliases = {tid: resolve_id(c, tid) for tid in dict.fromkeys(ids)}
            resolved_ids = list(dict.fromkeys(aliases.values()))
            tracks = {}
            for start in range(0, len(resolved_ids), 400):
                tracks.update((row["id"], row) for row in _tracks_by_ids(c, resolved_ids[start:start + 400]))
            return {tid: tracks[key] for tid, key in aliases.items() if key in tracks}
        finally:
            c.close()

    from music_saved_sessions import register_music_saved_sessions
    register_music_saved_sessions(app, _cur, _BASE / "cache" / "users.db", _resolve_saved_session_tracks)

    @app.route("/api/music/played", methods=["POST"])
    def _m_played():
        uid = _uid()
        body = request.get_json(silent=True) or {}
        item = str(body.get("id") or "").strip()
        if not uid or not item:
            return jsonify({"ok": False})
        c = _conn()
        c.execute("PRAGMA busy_timeout=750")
        from app.core.music_memory import remember
        prev = c.execute("SELECT MAX(played_at) FROM plays WHERE user_id=? AND item_id=?", (uid, item)).fetchone()[0]
        changed = remember(c, uid, item, "start", body.get("session_id"))
        if changed:
            c.execute("INSERT INTO plays (user_id, item_id, played_at) VALUES (?,?,?)", (uid, item, time.time()))
            if prev and time.time() - float(prev) < 1800:      # il le remet dans la demi-heure : il lui plaît
                c.execute("""INSERT INTO track_scores(user_id, item_id, score) VALUES(?,?,1)
                    ON CONFLICT(user_id, item_id) DO UPDATE SET score=MAX(-6, MIN(12, score+1))""", (uid, item))
        # garde l'historique borné (200 dernières lignes par user)
        c.execute("""DELETE FROM plays WHERE user_id=? AND played_at < (
            SELECT MIN(played_at) FROM (SELECT played_at FROM plays WHERE user_id=? ORDER BY played_at DESC LIMIT 200))""", (uid, uid))
        c.commit(); c.close()
        return jsonify({"ok": True, "changed": changed})

    # APPRENTISSAGE : ajuste le score d'un titre (écoute complète / skip rapide / like)
    _FEEDBACK = {"complete": 1, "skip": -1, "like": 3, "unlike": -3, "dislike": -2}

    def _score_add(c, uid, item, d):
        c.execute("""INSERT INTO track_scores(user_id, item_id, score) VALUES(?,?,?)
            ON CONFLICT(user_id, item_id) DO UPDATE SET score=MAX(-6, MIN(12, score+?))""", (uid, item, d, d))

    def _listen_signal(seconds, duration, reason):
        """Retour IMPLICITE d'une écoute interrompue → (signal, action mémoire, delta de score).
        ≥ 85 % : écouté jusqu'au bout ; 60-85 % : écouté en grande partie (il plaît) ; ensuite seulement si l'utilisateur
        a PASSÉ le titre (« suivant ») : < 10 s ou < 8 % = zapping instantané (il n'aime pas), < 30 % = skip, sinon neutre.
        Cliquer un autre titre / « précédent » ne dit rien de négatif."""
        ratio = min(1.0, seconds / duration) if duration > 0 else 0.0
        if ratio >= .85:
            return "complete", "complete", 1.0
        if ratio >= .60:
            return "most", "complete", .5
        if reason != "next":
            return "neutral", None, 0.0
        if seconds < 10 or ratio < .08:
            return "hard_skip", "hard_skip", -2.0
        if ratio < .30:
            return "skip", "skip", -1.0
        return "partial", None, 0.0

    @app.route("/api/music/feedback", methods=["POST"])
    def _m_feedback():
        uid = _uid()
        b = request.get_json(silent=True) or {}
        item = (b.get("id") or "").strip()
        action = (b.get("action") or "").strip()
        if action == "listened":
            try:
                sec = max(0.0, float(b.get("seconds") or 0)); dur = float(b.get("duration") or 0)
            except (TypeError, ValueError):
                return jsonify({"ok": False})
            if not uid or not item or dur < 20:
                return jsonify({"ok": False})
            signal, kind, d = _listen_signal(sec, dur, str(b.get("reason") or "next"))
            changed = False
            c = _conn()
            if kind:
                from app.core.music_memory import remember
                changed = remember(c, uid, item, kind, b.get("session_id"))
                if changed and d:
                    _score_add(c, uid, item, d)
            c.commit(); c.close()
            return jsonify({"ok": True, "changed": bool(changed), "signal": signal})
        d = _FEEDBACK.get(action, 0)
        if not uid or not item or not d:
            return jsonify({"ok": False})
        c = _conn()
        # « Titres likés » = ♥ EXPLICITE uniquement (table dédiée), séparé du score.
        # Le score ne bouge que si le ♥ a RÉELLEMENT changé : un double-clic, deux
        # onglets ou un client désynchronisé qui renvoie « like » sur un titre déjà liké
        # gonflaient le score (+3 à chaque fois) sans rien changer à la liste.
        changed = True
        if action in ("complete", "skip"):
            from app.core.music_memory import remember
            changed = remember(c, uid, item, action, b.get("session_id"))
        if action == "like":
            changed = c.execute("INSERT OR IGNORE INTO music_liked(user_id, item_id, added_at) VALUES(?,?,?)",
                                (uid, item, time.time())).rowcount > 0
        elif action == "unlike":
            changed = c.execute("DELETE FROM music_liked WHERE user_id=? AND item_id=?",
                                (uid, item)).rowcount > 0
        elif action == "dislike":      # « pas pour moi » : compte comme un zapping immédiat (freine aussi l'artiste/style)
            from app.core.music_memory import remember
            remember(c, uid, item, "hard_skip", b.get("session_id"))
        if changed:
            _score_add(c, uid, item, d)
        c.commit(); c.close()
        out = {"ok": True, "changed": bool(changed)}
        if action in ("like", "unlike"):
            out["liked"] = action == "like"
        return jsonify(out)

    # ── « Ne plus recommander ce titre » : bloque/débloque + liste (gérable). ─────────────────────────
    def _block_track(c, uid, item):
        row = c.execute("SELECT id, title, primary_artist, artist FROM tracks WHERE id=?", (item,)).fetchone()
        if not row:
            return None
        name = row["primary_artist"] or row["artist"] or ""
        c.execute("INSERT OR REPLACE INTO blocked_tracks(user_id, item_id, title, artist, blocked_at) VALUES(?,?,?,?,?)",
                  (uid, item, row["title"], name, time.time()))
        c.execute("""INSERT INTO track_scores(user_id, item_id, score) VALUES(?,?,-6)
            ON CONFLICT(user_id, item_id) DO UPDATE SET score=-6""", (uid, item))
        return {"id": item, "title": row["title"], "artist": name}

    @app.route("/api/music/block-track", methods=["POST"])
    def _m_block_track():
        uid = _uid()
        item = str((request.get_json(silent=True) or {}).get("id") or "").strip()
        if not uid or not item:
            return jsonify({"ok": False})
        c = _conn()
        info = _block_track(c, uid, item)
        c.commit(); c.close()
        return jsonify({"ok": bool(info), "track": info})

    @app.route("/api/music/unblock-track", methods=["POST"])
    def _m_unblock_track():
        uid = _uid()
        item = str((request.get_json(silent=True) or {}).get("id") or "").strip()
        if not uid or not item:
            return jsonify({"ok": False})
        c = _conn()
        c.execute("DELETE FROM blocked_tracks WHERE user_id=? AND item_id=?", (uid, item))
        c.execute("UPDATE track_scores SET score=0 WHERE user_id=? AND item_id=? AND score<0", (uid, item))
        c.commit(); c.close()
        return jsonify({"ok": True})

    @app.route("/api/music/blocked-tracks")
    def _m_blocked_tracks():
        uid = _uid()
        if not uid:
            return jsonify([])
        c = _conn()
        rows = c.execute("""SELECT item_id AS id, title, artist FROM blocked_tracks WHERE user_id=?
            ORDER BY blocked_at DESC""", (uid,)).fetchall()
        c.close()
        return jsonify([dict(r) for r in rows])

    # ── « Ne plus recommander cet artiste » : bloque/débloque + liste (gérable). ──────────
    @app.route("/api/music/block-artist", methods=["POST"])
    def _m_block_artist():
        uid = _uid()
        name = ((request.get_json(silent=True) or {}).get("name") or "").strip()
        if not uid or not name:
            return jsonify({"ok": False})
        c = _conn()
        c.execute("INSERT OR REPLACE INTO blocked_artists(user_id, merge_key, name) VALUES(?,?,?)",
                  (uid, _merge_key(name), name))
        c.commit(); c.close()
        return jsonify({"ok": True})

    @app.route("/api/music/unblock-artist", methods=["POST"])
    def _m_unblock_artist():
        uid = _uid()
        name = ((request.get_json(silent=True) or {}).get("name") or "").strip()
        if not uid or not name:
            return jsonify({"ok": False})
        c = _conn()
        c.execute("DELETE FROM blocked_artists WHERE user_id=? AND merge_key=?", (uid, _merge_key(name)))
        c.commit(); c.close()
        return jsonify({"ok": True})

    @app.route("/api/music/blocked-artists")
    def _m_blocked_artists():
        uid = _uid()
        if not uid:
            return jsonify([])
        c = _conn()
        rows = c.execute("SELECT name FROM blocked_artists WHERE user_id=? ORDER BY name COLLATE NOCASE", (uid,)).fetchall()
        c.close()
        return jsonify([r["name"] for r in rows])

    def _day_seed(uid=0):
        """Graine stable sur 24h (change chaque jour, identique aux refresh du jour)."""
        import datetime as _dt
        return int(_dt.date.today().strftime("%Y%j")) * 1000 + (int(uid or 0) % 997)

    def _week_seed(uid=0):
        """Graine stable sur 7 jours : change le LUNDI, identique toute la semaine
        (pour l'« hebdomadaire » façon Discover Weekly)."""
        import datetime as _dt
        monday = _dt.date.today() - _dt.timedelta(days=_dt.date.today().weekday())
        return int(monday.strftime("%Y%j")) * 1000 + (int(uid or 0) % 997)

    def _day_start():
        """Timestamp de MINUIT aujourd'hui (local). Les mix du jour se basent sur les écoutes
        AVANT ce point → ce que j'ai écouté « la veille » ; jouer aujourd'hui ne les change plus
        (stables jusqu'à minuit)."""
        import datetime as _dt
        return int(_dt.datetime.combine(_dt.date.today(), _dt.time.min).timestamp())

    def _week_start():
        """Timestamp de MINUIT lundi (local) → base des mix hebdomadaires."""
        import datetime as _dt
        monday = _dt.date.today() - _dt.timedelta(days=_dt.date.today().weekday())
        return int(_dt.datetime.combine(monday, _dt.time.min).timestamp())

    def _user_top_genres(c, uid, k=5, before=None):
        """Genres préférés de l'utilisateur (normalisés, ordonnés par nombre d'écoutes), avec
        repli sur les genres les + fournis de la biblio si peu/pas d'historique. `before` =
        cutoff d'écoutes (ex. minuit) pour un résultat stable sur la période."""
        seen, out, rows = set(), [], []
        if uid:
            if before:
                rows += c.execute("""SELECT t.genre g, COUNT(*) n FROM plays p JOIN tracks t ON t.id=p.item_id
                    WHERE p.user_id=? AND p.played_at<? AND t.genre!='' AND t.genre IS NOT NULL
                    GROUP BY t.genre ORDER BY n DESC LIMIT 40""", (uid, before)).fetchall()
            else:
                rows += c.execute("""SELECT t.genre g, COUNT(*) n FROM plays p JOIN tracks t ON t.id=p.item_id
                    WHERE p.user_id=? AND t.genre!='' AND t.genre IS NOT NULL
                    GROUP BY t.genre ORDER BY n DESC LIMIT 40""", (uid,)).fetchall()
        rows += c.execute("""SELECT genre g, COUNT(*) n FROM tracks WHERE genre!='' AND genre IS NOT NULL
            GROUP BY genre ORDER BY n DESC LIMIT 40""").fetchall()
        for r in rows:
            g = _norm_genre(r["g"])
            if not g or g.lower() in seen or len(g) > 24:
                continue
            if c.execute("SELECT COUNT(*) FROM tracks WHERE genre LIKE ? AND has_cover=1", (f"%{g}%",)).fetchone()[0] < 12:
                continue                       # trop peu de titres → pas un vrai mix
            seen.add(g.lower()); out.append(g)
            if len(out) >= k:
                break
        return out

    def _seeded_ids(c, where_sql, params, seed, n):
        """Tire n ids de titres de façon DÉTERMINISTE : pool complet (ordre SQL stable) mélangé
        avec `seed`. Même graine → même liste (fini le ORDER BY RANDOM() qui rebrassait à chaque
        lecture). Représentatif car on mélange TOUT le pool, pas les 1ers ids."""
        import random as _rnd
        ids = [r[0] for r in c.execute(f"SELECT id FROM tracks WHERE {where_sql}", params).fetchall()]
        _rnd.Random(seed).shuffle(ids)
        return ids[:n]

    def _daily_genre_mix(c, uid, genre, seed, n=50):
        """Daily Mix façon Spotify : titres d'un genre, en privilégiant ce que l'utilisateur
        AIME (score) puis mélange stable par graine → cohérent, personnalisé, stable 24h."""
        import random as _rnd
        ids = [r[0] for r in c.execute("""SELECT t.id FROM tracks t
            LEFT JOIN track_scores s ON s.user_id=? AND s.item_id=t.id
            WHERE t.genre LIKE ? AND t.has_cover=1
            ORDER BY COALESCE(s.score,0) DESC, t.id LIMIT 140""", (uid or 0, f"%{genre}%")).fetchall()]
        _rnd.Random(seed).shuffle(ids)
        return _tracks_by_ids(c, ids[:n])

    def _dedup_songs(tracks, limit=None):
        """Enlève les doublons de MÊME chanson (titre+artiste), garde le 1er (= + récent/meilleur).
        Retire AUSSI les artistes bloqués (« ne plus recommander ») → point commun de sortie des
        mix / accueil / palmarès, donc le blocage s'applique partout d'un coup."""
        blocked = set()
        blocked_ids, blocked_sigs = set(), set()
        try:
            uid = _uid()
            if uid:
                bc = _conn()
                blocked = {r[0] for r in bc.execute(
                    "SELECT merge_key FROM blocked_artists WHERE user_id=?", (uid,)).fetchall()}
                for r in bc.execute("SELECT item_id, title, artist FROM blocked_tracks WHERE user_id=?", (uid,)).fetchall():
                    blocked_ids.add(r[0]); blocked_sigs.add(_song_sig(r[1], r[2]))
                bc.close()
        except Exception:
            blocked = set()
        seen, out = set(), []
        for t in tracks:
            if blocked_ids and (str(t.get("id")) in blocked_ids or
                                _song_sig(t.get("title"), (track_credits(t.get("artist"), t.get("title")) or [t.get("artist") or ""])[0]) in blocked_sigs):
                continue              # titre bloqué → jamais recommandé
            if blocked:
                if any(_merge_key(n) in blocked for n in track_credits(t.get("artist"), t.get("title"))):
                    continue          # artiste bloqué → jamais recommandé
            k = ((t.get("title") or "").strip().lower(), (t.get("artist") or "").strip().lower())
            if k in seen:
                continue
            seen.add(k); out.append(t)
            if limit and len(out) >= limit:
                break
        return out

    @app.route("/api/music/mix")
    def _m_mix():
        kind = (request.args.get("kind") or "discover").strip()
        value = (request.args.get("value") or "").strip()
        c = _conn()
        if kind == "artist" and value:
            # MIX D'ARTISTE façon Spotify : l'artiste + des ARTISTES SIMILAIRES (même style,
            # via Deezer related) → ~50 titres tissés (≈3 du principal pour 2 des liés).
            import random as _rnd
            rng = _rnd.Random(_day_seed(_uid()) + (abs(hash(value.lower())) % 9973))
            own_ids = [r[0] for r in c.execute("SELECT id FROM tracks WHERE id IN (SELECT track_id FROM track_artists WHERE artist_key=?)", (_merge_key(value),)).fetchall()]
            rng.shuffle(own_ids)
            rel_ids = []
            for a in _deezer_related(value)[:12]:            # artistes liés (déjà cachés)
                rids = [r[0] for r in c.execute("SELECT id FROM tracks WHERE merge_key=? LIMIT 8",
                                                (_merge_key(a["name"]),)).fetchall()]
                rng.shuffle(rids); rel_ids += rids[:3]
            rng.shuffle(rel_ids)
            order, oi, ri = [], 0, 0
            while len(order) < 50 and (oi < len(own_ids) or ri < len(rel_ids)):
                for _ in range(3):
                    if oi < len(own_ids): order.append(own_ids[oi]); oi += 1
                for _ in range(2):
                    if ri < len(rel_ids): order.append(rel_ids[ri]); ri += 1
                if oi >= len(own_ids) and ri >= len(rel_ids): break
            rows = _tracks_by_ids(c, order)
            c.close(); return jsonify(_dedup_songs(rows, 50))
        elif kind == "genre" and value:
            # STABLE 24h (graine du jour + valeur) — avant : ORDER BY RANDOM() rebrassait à chaque lecture
            ids = _seeded_ids(c, "genre LIKE ? AND has_cover=1", (f"%{value}%",),
                              _day_seed(_uid()) + (abs(hash(value.lower())) % 9973), 80)
            rows = _tracks_by_ids(c, ids)
            c.close(); return jsonify(_dedup_songs(rows, 60))
        elif kind.startswith("daily") and kind[5:].isdigit():
            # DAILY MIX 1-5 façon Spotify : un mix par GENRE préféré, stable 24h, personnalisé.
            n = int(kind[5:]); uid = _uid()
            genre = value
            if not genre:
                tg = _user_top_genres(c, uid, 7, before=_day_start())
                genre = tg[n - 1] if 1 <= n <= len(tg) else ""
            if not genre:
                c.close(); return jsonify([])
            rows = _daily_genre_mix(c, uid, genre, _day_seed(uid) + n * 7919, 50)
            c.close(); return jsonify(_dedup_songs(rows, 50))
        elif kind == "weekly":
            # HEBDOMADAIRE (Discover Weekly) : titres jamais écoutés dans mes genres, STABLE 7j
            # (change le lundi). Base = écoutes AVANT lundi → intra-semaine ne le bouge pas.
            uid = _uid(); genres = _user_top_genres(c, uid, 6, before=_week_start())
            like = "(" + " OR ".join(["genre LIKE ?"] * len(genres)) + ")" if genres else "1"
            gp = [f"%{g}%" for g in genres]
            if uid:
                where = f"has_cover=1 AND {like} AND id NOT IN (SELECT item_id FROM plays WHERE user_id=? AND played_at<?)"
                ids = _seeded_ids(c, where, gp + [uid, _week_start()], _week_seed(uid), 60)
            else:
                ids = _seeded_ids(c, f"has_cover=1 AND {like}", gp, _week_seed(0), 60)
            rows = _tracks_by_ids(c, ids)
            c.close(); return jsonify(_dedup_songs(rows, 50))
        elif kind == "newforyou":
            # NOUVEAUTÉ : les titres RÉCEMMENT AJOUTÉS qui collent à mes genres préférés, stable 24h
            uid = _uid(); genres = _user_top_genres(c, uid, 6, before=_day_start())
            like = "(" + " OR ".join(["genre LIKE ?"] * len(genres)) + ")" if genres else "1"
            gp = [f"%{g}%" for g in genres]
            import random as _rnd
            ids = [r[0] for r in c.execute(f"""SELECT id FROM tracks WHERE has_cover=1 AND {like}
                ORDER BY mtime DESC LIMIT 160""", gp).fetchall()]
            _rnd.Random(_day_seed(uid)).shuffle(ids)
            rows = _tracks_by_ids(c, ids[:50])
            c.close(); return jsonify(_dedup_songs(rows, 50))
        elif kind == "fresh":
            # découverte : uniquement des titres JAMAIS écoutés par l'utilisateur ; STABLE 24h
            uid = _uid()
            if uid:
                ids = _seeded_ids(c, "has_cover=1 AND id NOT IN (SELECT item_id FROM plays WHERE user_id=? AND played_at<?)",
                                  (uid, _day_start()), _day_seed(uid), 90)
            else:
                ids = _seeded_ids(c, "has_cover=1", (), _day_seed(0), 90)
            rows = _tracks_by_ids(c, ids)
            c.close(); return jsonify(_dedup_songs(rows, 60))
        elif kind == "decade" and value.isdigit():
            d = int(value)
            ids = _seeded_ids(c, "CAST(year AS INTEGER) BETWEEN ? AND ? AND has_cover=1", (d, d + 9),
                              _day_seed(_uid()) + d, 90)
            rows = _tracks_by_ids(c, ids)
            c.close(); return jsonify(_dedup_songs(rows, 60))
        elif kind == "daily":
            # mix du jour : artistes les + écoutés AVANT aujourd'hui ; STABLE sur 24h (graine du jour)
            import random as _rnd
            uid = _uid(); rng = _rnd.Random(_day_seed(uid)); ids = []
            if uid:
                arts = [r[0] for r in c.execute("""SELECT t.merge_key FROM plays p JOIN tracks t ON p.item_id=t.id
                    WHERE p.user_id=? AND p.played_at<? AND t.merge_key IS NOT NULL
                    GROUP BY t.merge_key ORDER BY COUNT(*) DESC LIMIT 8""", (uid, _day_start())).fetchall()]
                for mk in arts:
                    # apprentissage : on privilégie les titres au + haut score (likés / écoutés en entier)
                    pool = [r[0] for r in c.execute("""SELECT t.id FROM tracks t
                        LEFT JOIN track_scores s ON s.user_id=? AND s.item_id=t.id
                        WHERE t.merge_key=? ORDER BY COALESCE(s.score,0) DESC, t.id LIMIT 16""", (uid, mk)).fetchall()]
                    rng.shuffle(pool); ids += pool[:8]
            rows = _tracks_by_ids(c, ids) if ids else [dict(r) for r in c.execute(f"SELECT {_TRACK_COLS} FROM tracks WHERE has_cover=1 ORDER BY id").fetchall()]
            c.close()
            if not ids:
                rng.shuffle(rows); rows = rows[:60]
            else:
                rng.shuffle(rows)
            return jsonify(_dedup_songs(rows, 60))
        else:
            # découverte générale : STABLE 24h (graine du jour) au lieu de rebrasser à chaque appel
            ids = _seeded_ids(c, "has_cover=1", (), _day_seed(_uid()), 80)
            rows = _tracks_by_ids(c, ids)
            c.close(); return jsonify(_dedup_songs(rows, 60))

    _RCOLS = """t.id, t.title, t.artist, t.album, t.duration, t.has_cover, t.has_lrc,
        (SELECT t2.id FROM tracks t2 WHERE t2.album_key=t.album_key AND t2.has_cover=1 LIMIT 1) AS cover_id"""

    @app.route("/api/music/artist-top")
    def _m_artist_top():
        """Titres POPULAIRES d'un artiste — VRAIE popularité (classement Deezer) appliquée à la
        bibliothèque locale ; complétée par les écoutes/score si besoin. Pochette résolue."""
        name = (request.args.get("name") or "").strip()
        if not name:
            return jsonify([])
        c = _conn()
        keys = equivalent_artist_keys(c,name,_merge_key(name))
        slots = ",".join("?" for _ in keys)
        locals_ = [dict(r) for r in c.execute(f"""
            SELECT {_RCOLS},
                   COALESCE((SELECT COUNT(*) FROM plays p WHERE p.item_id=t.id),0) AS plays,
                   COALESCE((SELECT SUM(score) FROM track_scores s WHERE s.item_id=t.id),0) AS score
            FROM tracks t WHERE EXISTS(SELECT 1 FROM track_artists a WHERE a.track_id=t.id AND a.artist_key IN ({slots}))""", keys).fetchall()]
        c.close()
        by_title = {}
        for d in locals_:
            by_title.setdefault(_norm_title(d.get("title")), d)
        out, seen = [], set()
        # ordre = VRAIE popularité : top Spotify d'abord, puis top Deezer
        prof = _get_artist_profile(name, allow_fetch=True) or {}
        ranked = list(prof.get("spotify_top") or [])
        ranked += _deezer_artist_top_titles(name)
        for tt in ranked:
            k = _norm_title(tt)
            d = by_title.get(k)
            if d and d["id"] not in seen:
                seen.add(d["id"]); out.append(d)
        # complète avec les + écoutés/notés localement
        for d in sorted(locals_, key=lambda x: (x.get("plays", 0) * 2 + x.get("score", 0), x.get("has_cover", 0)), reverse=True):
            if len(out) >= 8:
                break
            if d["id"] not in seen:
                seen.add(d["id"]); out.append(d)
        return jsonify(_dedup_songs(out, 8))

    @app.route("/api/music/radio")
    def _m_radio():
        """RADIO / file « à la suite » — MOTEUR DE RECO v3 (voir _reco_radio).

        Session COHÉRENTE : le lot est ancré sur le titre courant + les derniers
        titres entendus (style/langue/époque/artistes), scoré puis ordonné en
        chaîne fluide. Fini les grands écarts BO de film → rap → rock.
        Params : id | artist | genre, exclude, limit, mode (discover/familiar),
        mood (banger/dance/feelgood/love/chill/sad/dark/epic → force la couleur)."""
        sid = (request.args.get("id") or "").strip()
        artist_seed = (request.args.get("artist") or "").strip()   # radio d'un ARTISTE
        genre_seed = (request.args.get("genre") or "").strip()     # radio d'un GENRE
        mode = (request.args.get("mode") or "").strip().lower()    # "" | discover | familiar
        mood_seed = (request.args.get("mood") or "").strip().lower()
        exclude_ids = [x for x in (request.args.get("exclude") or "").split(",") if x]
        try:
            limit = max(1, min(40, int(request.args.get("limit") or 12)))
        except ValueError:
            limit = 12
        c = _conn()
        try:
            out = _reco_radio(c, _uid(), seed_id=sid, artist_seed=artist_seed,
                              genre_seed=genre_seed, exclude_ids=exclude_ids,
                              limit=limit, mode=mode, mood_seed=mood_seed)
        finally:
            c.close()
        return jsonify(_dedup_songs(out, limit))

    # « TITRES LIKÉS » = playlist auto VIRTUELLE (score>=3 dans track_scores, alimentée par le
    # cœur du lecteur). Toujours disponible même vide → l'app affiche sa carte partout.
    @app.route("/api/music/liked")
    def _m_liked():
        uid = _uid()
        if not uid:
            return jsonify([])
        c = _conn()
        ids = [r["item_id"] for r in c.execute(
            "SELECT item_id FROM music_liked WHERE user_id=? ORDER BY added_at DESC LIMIT 2000",
            (uid,)).fetchall()]
        tracks = _tracks_by_ids(c, ids)
        c.close()
        return jsonify(tracks)

    @app.route("/api/music/liked-ids")
    def _m_liked_ids():
        # Ensemble des ids likés (♥) → l'app connaît l'état du cœur de chaque titre.
        uid = _uid()
        if not uid:
            return jsonify([])
        c = _conn()
        ids = [r["item_id"] for r in c.execute("SELECT item_id FROM music_liked WHERE user_id=?", (uid,)).fetchall()]
        c.close()
        return jsonify(ids)

    @app.route("/api/music/recent")
    def _m_recent():
        """Bounded history pages; the first page fixes the cutoff for later scrolling."""
        try:
            offset = max(0, int(request.args.get("offset") or 0))
            limit = max(1, min(60, int(request.args.get("limit") or 30)))
            as_of = float(request.args.get("as_of") or time.time())
            if not math.isfinite(as_of):
                raise ValueError("Invalid cutoff")
            as_of = min(time.time(), as_of)
        except (ValueError, OverflowError):
            return jsonify({"error": "Pagination invalide"}), 400
        uid = _uid()
        if not uid:
            return jsonify({"tracks": [], "total": 0, "has_more": False, "offset": offset, "next_offset": offset, "as_of": as_of})
        c = _conn()
        try:
            ids = [r["id"] for r in c.execute("""SELECT t.id, MAX(p.played_at) last_play
                FROM plays p JOIN tracks t ON t.id=p.item_id
                WHERE p.user_id=? AND p.played_at<=? GROUP BY t.id
                ORDER BY last_play DESC, t.id LIMIT ? OFFSET ?""", (uid, as_of, limit + 1, offset))]
            total = c.execute("""SELECT COUNT(DISTINCT t.id) FROM plays p
                JOIN tracks t ON t.id=p.item_id WHERE p.user_id=? AND p.played_at<=?""", (uid, as_of)).fetchone()[0]
            tracks = _tracks_by_ids(c, ids[:limit])
            return jsonify({"tracks": tracks, "total": total, "has_more": len(ids) > limit,
                            "offset": offset, "next_offset": offset + len(tracks), "as_of": as_of})
        finally:
            c.close()

    _home_cache = {}                     # uid -> (clé de révision, instant, charge utile)
    _home_locks = {}
    _home_locks_guard = threading.Lock()

    @app.route("/api/music/home")
    def _m_home():
        """Accueil musique. Le résultat est stable sur la journée (tirages graînés) et ne change
        que si l'utilisateur écoute/ajoute quelque chose : on le garde donc 60 s par compte.
        Avant : ~1,4 s de CPU à CHAQUE appel, et les clients l'appellent 2 fois d'affilée."""
        uid = _uid()
        c = _conn()
        try:
            rev = (uid, time.localtime().tm_hour >= 18, _day_seed(uid),
                   c.execute("SELECT COUNT(*), COALESCE(MAX(mtime),0) FROM tracks").fetchone()[:2],
                   c.execute("SELECT COUNT(*), COALESCE(MAX(played_at),0) FROM plays WHERE user_id=?", (uid,)).fetchone()[:2],
                   c.execute("SELECT COUNT(*), COALESCE(SUM(score),0) FROM track_scores WHERE user_id=?", (uid,)).fetchone()[:2])
        except Exception:
            rev = None
        finally:
            c.close()
        if rev is not None:
            with _home_locks_guard:
                lock = _home_locks.setdefault(uid, threading.Lock())
            with lock:                   # le 2e appel simultané attend le 1er, puis lit le cache
                hit = _home_cache.get(uid)
                if hit and hit[0] == rev and time.time() - hit[1] < 60:
                    return jsonify(hit[2])
                payload = _m_home_build()
                _home_cache[uid] = (rev, time.time(), payload)
                return jsonify(payload)
        return jsonify(_m_home_build())

    def _m_home_build():
        import datetime as _dt, random as _rnd
        uid = _uid()
        u = _cur() or {}
        name = (u.get("display_name") or u.get("username") or "").strip()
        c = _conn()
        h = _dt.datetime.now().hour
        greeting = "Bonjour" if h < 18 else "Bonsoir"
        rng = _rnd.Random(_day_seed(uid))      # sélections aléatoires STABLES sur 24h
        # 1) Récemment écouté (chansons DISTINCTES — jamais 2× la même)
        recent = []
        played_arts = []
        if uid:
            rids = [r["item_id"] for r in c.execute(
                "SELECT item_id, MAX(played_at) pa FROM plays WHERE user_id=? GROUP BY item_id ORDER BY pa DESC LIMIT 80", (uid,)).fetchall()]
            recent = _dedup_songs(_tracks_by_ids(c, rids), 15)
            played_arts = [{"mk": r["mk"], "name": r["pa"], "cover": r["cover"], "n": r["n"]} for r in c.execute("""
                SELECT t.merge_key mk, MAX(t.primary_artist) pa, COUNT(*) n,
                       MAX(CASE WHEN t.has_cover=1 THEN t.id END) cover
                FROM plays p JOIN tracks t ON p.item_id=t.id
                WHERE p.user_id=? AND t.merge_key IS NOT NULL AND t.merge_key!=''
                GROUP BY t.merge_key ORDER BY n DESC LIMIT 14""", (uid,)).fetchall()]
        # mosaïque = 1 pochette PAR ALBUM (images toutes différentes, jamais de trous)
        def _alb_covers(where, params, n=4):
            pool = [r[0] for r in c.execute(f"""SELECT MAX(CASE WHEN has_cover=1 THEN id END) cid
                FROM tracks WHERE {where} GROUP BY album_key HAVING cid IS NOT NULL LIMIT 60""", params).fetchall()]
            rng.shuffle(pool)
            return pool[:n]

        # 2) Mixes perso : artistes écoutés, complétés par un tirage STABLE du jour
        mixes = []
        for a in played_arts[:12]:
            mixes.append({"title": f"Mix {a['name']}", "subtitle": "D'après tes écoutes", "kind": "artist",
                          "value": a["name"], "cover_id": a["cover"] or ""})
        if len(mixes) < 12:
            used = {m["value"] for m in mixes}
            pool = [r for r in c.execute("""SELECT primary_artist pa, COUNT(*) n, MAX(CASE WHEN has_cover=1 THEN id END) cover
                FROM tracks WHERE primary_artist NOT IN ('','Inconnu','Spotify') GROUP BY merge_key
                HAVING n>=6 AND cover IS NOT NULL ORDER BY merge_key""").fetchall() if r["pa"] not in used]
            rng.shuffle(pool)
            for r in pool[:12 - len(mixes)]:
                mixes.append({"title": f"Mix {r['pa']}", "subtitle": "À découvrir", "kind": "artist",
                              "value": r["pa"], "cover_id": r["cover"] or ""})
        daily_cover = (recent[0]["id"] if recent else (mixes[0]["cover_id"] if mixes else ""))
        mixes.insert(0, {"title": "Mix du jour", "subtitle": "Rien que pour toi", "kind": "daily", "value": "", "cover_id": daily_cover})
        # Mix Découverte : uniquement des titres JAMAIS écoutés par l'utilisateur
        if uid:
            fresh_covers = _alb_covers("id NOT IN (SELECT item_id FROM plays WHERE user_id=?)", (uid,))
            if len(fresh_covers) >= 4:
                mixes.insert(1, {"title": "Mix Découverte", "subtitle": "Des titres jamais écoutés", "kind": "fresh",
                                 "value": "", "cover_id": fresh_covers[0], "covers": fresh_covers})
        # 2 bis) Seven daily selections, one per preferred genre, stable for the day.
        #        jour selon ce que j'ai écouté la veille) — + Hebdomadaire (lundi) + Nouveauté.
        daily_mixes = []
        for g in _user_top_genres(c, uid, 12, before=_day_start()):
            gp = _alb_covers("genre LIKE ? AND has_cover=1", (f"%{g}%",))
            if not gp:
                continue
            i = len(daily_mixes) + 1
            daily_mixes.append({"title": f"Daily Mix {i}", "subtitle": g, "kind": f"daily{i}",
                                "value": g, "cover_id": gp[0], "covers": gp})
            if len(daily_mixes) == 7:
                break
        if uid:
            wk_covers = _alb_covers("has_cover=1 AND id NOT IN (SELECT item_id FROM plays WHERE user_id=? AND played_at<?)",
                                    (uid, _week_start()))
            if len(wk_covers) >= 4:
                mixes.insert(min(2, len(mixes)), {"title": "Découvertes de la semaine",
                             "subtitle": "Rien que pour toi · nouveau chaque lundi", "kind": "weekly",
                             "value": "", "cover_id": wk_covers[0], "covers": wk_covers})
        new_covers = [r[0] for r in c.execute("""SELECT MAX(CASE WHEN has_cover=1 THEN id END) cid FROM tracks
            WHERE album!='' GROUP BY album_key HAVING cid IS NOT NULL ORDER BY MAX(mtime) DESC LIMIT 4""").fetchall()]
        if len(new_covers) >= 2:
            mixes.insert(min(3, len(mixes)), {"title": "Nouveautés pour toi", "subtitle": "Les derniers ajouts dans tes genres",
                         "kind": "newforyou", "value": "", "cover_id": new_covers[0], "covers": new_covers})
        # mosaïque de pochettes pour chaque mix (cartes riches côté client)
        for m in mixes:
            if m["kind"] == "artist":
                m["covers"] = _alb_covers("merge_key=?", (_merge_key(m["value"]),))
            elif m["kind"] == "daily":
                seen_c = []
                for t in recent[:12]:
                    cid = t["id"] if t.get("has_cover") else t.get("cover_id")
                    if cid and cid not in seen_c:
                        seen_c.append(cid)
                    if len(seen_c) >= 4:
                        break
                m["covers"] = seen_c
        # 3) Top artistes (écoutés sinon tirage stable du jour)
        top_artists = [{"name": a["name"], "cover_id": a["cover"] or "", "tracks": a["n"]} for a in played_arts[:8]]
        if len(top_artists) < 8:
            seen = {a["name"] for a in top_artists}
            pool = [r for r in c.execute("""SELECT primary_artist pa, COUNT(*) n, MAX(CASE WHEN has_cover=1 THEN id END) cover
                FROM tracks WHERE primary_artist NOT IN ('','Inconnu','Spotify') GROUP BY merge_key
                HAVING n>=8 AND cover IS NOT NULL ORDER BY merge_key""").fetchall() if r["pa"] not in seen]
            rng.shuffle(pool)
            for r in pool:
                top_artists.append({"name": r["pa"], "cover_id": r["cover"] or "", "tracks": r["n"]})
                if len(top_artists) >= 8:
                    break
        # 4) Récemment ajoutés (albums par mtime)
        recently_added = [{"key": r["album_key"], "album": r["album"], "artist": r["artist"], "year": r["year"] or "",
                           "cover_id": r["cover"] or ""} for r in c.execute("""
            SELECT album_key, MAX(album) album, MAX(primary_artist) artist, MAX(year) year, MAX(mtime) mt,
                   MAX(CASE WHEN has_cover=1 THEN id END) cover
            FROM tracks WHERE album!='' GROUP BY album_key ORDER BY mt DESC LIMIT 14""").fetchall()]
        # 5) À découvrir (albums — tirage STABLE du jour)
        disc_pool = c.execute("""SELECT album_key, MAX(album) album, MAX(primary_artist) artist,
                MAX(CASE WHEN has_cover=1 THEN id END) cover FROM tracks WHERE album!=''
                GROUP BY album_key HAVING cover IS NOT NULL ORDER BY album_key""").fetchall()
        rng.shuffle(disc_pool)
        discover = [{"key": r["album_key"], "album": r["album"], "artist": r["artist"], "cover_id": r["cover"] or ""}
                    for r in disc_pool[:14]]
        # 6) Playlists de l'utilisateur (avec mosaïque de 4 pochettes)
        playlists = []
        if uid:
            for p in c.execute("SELECT id, name, kind FROM playlists WHERE user_id=? AND kind='music' ORDER BY created_at DESC LIMIT 10", (uid,)).fetchall():
                n = c.execute("SELECT COUNT(*) FROM playlist_items WHERE playlist_id=?", (p["id"],)).fetchone()[0]
                cov4 = list(dict.fromkeys(r[0] for r in c.execute("""
                    SELECT COALESCE((SELECT t2.id FROM tracks t2 WHERE t2.album_key=t.album_key AND t2.has_cover=1 LIMIT 1), '')
                    FROM playlist_items i JOIN tracks t ON t.id=i.item_id
                    WHERE i.playlist_id=? ORDER BY i.position LIMIT 24""", (p["id"],)).fetchall() if r[0]))
                playlists.append({"id": p["id"], "name": p["name"], "count": n,
                                  "cover_id": _pl_cover(c, "music", p["id"]), "covers": cov4[:4]})
        # 7) EN BOUCLE : les + écoutés des 30 derniers jours
        now = int(time.time())
        most_played = []
        if uid:
            rows = c.execute("""SELECT item_id, COUNT(*) n FROM plays
                WHERE user_id=? AND played_at>=? GROUP BY item_id ORDER BY n DESC LIMIT 40""",
                (uid, now - 30 * 86400)).fetchall()
            byid = {r["item_id"]: r["n"] for r in rows}
            most_played = _dedup_songs(_tracks_by_ids(c, [r["item_id"] for r in rows]), 14)
            for t in most_played:
                t["plays"] = byid.get(t["id"], 0)
        # 8) COUPS DE CŒUR : meilleurs scores (likes / écoutes complètes répétées)
        favorites = []
        if uid:
            fids = [r["item_id"] for r in c.execute("""SELECT item_id FROM track_scores
                WHERE user_id=? AND score>=3 ORDER BY score DESC LIMIT 40""", (uid,)).fetchall()]
            favorites = _dedup_songs(_tracks_by_ids(c, fids), 14)
        # 9) À REDÉCOUVRIR : écoutés plusieurs fois autrefois, plus depuis 60 jours
        forgotten = []
        if uid:
            rows = c.execute("""SELECT item_id, COUNT(*) n, MAX(played_at) last FROM plays
                WHERE user_id=? GROUP BY item_id HAVING n>=2 AND last<? ORDER BY n DESC LIMIT 40""",
                (uid, now - 60 * 86400)).fetchall()
            forgotten = _dedup_songs(_tracks_by_ids(c, [r["item_id"] for r in rows]), 14)
        # 10) MIX PAR GENRE : tes genres les + écoutés, complétés par ceux de la biblio
        genre_mixes, gseen = [], set()
        grows = []
        if uid:
            grows += c.execute("""SELECT t.genre g, COUNT(*) n FROM plays p JOIN tracks t ON t.id=p.item_id
                WHERE p.user_id=? AND t.genre!='' AND t.genre IS NOT NULL
                GROUP BY t.genre ORDER BY n DESC LIMIT 40""", (uid,)).fetchall()
        grows += c.execute("""SELECT genre g, COUNT(*) n FROM tracks WHERE genre!='' AND genre IS NOT NULL
            GROUP BY genre ORDER BY n DESC LIMIT 40""").fetchall()
        for r in grows:
            g = _norm_genre(r["g"])
            if not g or g.lower() in gseen or len(g) > 24:
                continue
            gseen.add(g.lower())
            pool = _alb_covers("genre LIKE ? AND has_cover=1", (f"%{g}%",))
            ntr = c.execute("SELECT COUNT(*) FROM tracks WHERE genre LIKE ?", (f"%{g}%",)).fetchone()[0]
            if ntr < 8 or not pool:                # trop peu de titres → pas de mix
                continue
            genre_mixes.append({"title": f"Mix {g}", "subtitle": f"{ntr} titres du genre", "kind": "genre",
                                "value": g, "cover_id": pool[0], "covers": pool})
            if len(genre_mixes) >= 8:
                break
        # 10 bis) MIX PAR DÉCENNIE : voyage dans le temps (années avec assez de titres)
        decade_mixes = []
        for r in c.execute("""SELECT (CAST(year AS INTEGER)/10)*10 d, COUNT(*) n FROM tracks
                WHERE CAST(year AS INTEGER) BETWEEN 1950 AND 2029
                GROUP BY d ORDER BY d DESC""").fetchall():
            d = int(r["d"])
            pool = _alb_covers("CAST(year AS INTEGER) BETWEEN ? AND ?", (d, d + 9))
            if not pool:
                continue
            decade_mixes.append({"title": f"Années {d}", "subtitle": f"{r['n']} titres · {d}-{str(d + 9)[2:]}",
                                 "kind": "decade", "value": str(d), "cover_id": pool[0], "covers": pool})
            if len(decade_mixes) == 7:
                break
        # 11) STATS de la semaine (hero) : écoutes, minutes, artiste n°1
        stats = {"plays": 0, "minutes": 0, "top_artist": ""}
        if uid:
            w7 = now - 7 * 86400
            r = c.execute("""SELECT COUNT(*) n, COALESCE(SUM(t.duration),0) s FROM plays p
                JOIN tracks t ON t.id=p.item_id WHERE p.user_id=? AND p.played_at>=?""", (uid, w7)).fetchone()
            stats["plays"] = r["n"] or 0
            stats["minutes"] = int((r["s"] or 0) // 60)
            r = c.execute("""SELECT MAX(t.primary_artist) a, COUNT(*) n FROM plays p JOIN tracks t ON t.id=p.item_id
                WHERE p.user_id=? AND p.played_at>=? AND t.primary_artist NOT IN ('','Inconnu','Spotify')
                GROUP BY t.merge_key ORDER BY n DESC LIMIT 1""", (uid, w7)).fetchone()
            stats["top_artist"] = (r["a"] if r else "") or ""
        c.close()
        return {"greeting": greeting, "name": name, "recent": recent, "mixes": mixes, "top_artists": top_artists,
                "recently_added": recently_added, "discover": discover, "playlists": playlists,
                "most_played": most_played, "favorites": favorites, "forgotten": forgotten,
                "genre_mixes": genre_mixes, "decade_mixes": decade_mixes, "daily_mixes": daily_mixes,
                "stats": stats, "logged_in": bool(uid)}

    @app.route("/api/music/top50")
    def _m_top50():
        """Top mondial daté, variations calculées dans ce même classement."""
        data=_chart_snapshot('monde',50);out=_match_chart_to_library(data.get('entries',[]))
        for result,source in zip(out,data.get('entries',[])):
            result.update(trend=source.get('trend',''),last_week=source.get('last_week'))
        response=jsonify({**{k:v for k,v in data.items() if k!='entries'},"entries":out});response.headers['Cache-Control']='private, no-store';return response

    @app.route("/api/music/charts")
    def _m_charts():
        """Liste des PALMARÈS disponibles (Monde/pays/genres) avec une mosaïque de pochettes
        pour la carte. Les palmarès sont récupérés en parallèle (cachés 12 h ensuite)."""
        def _meta(d):
            key, name, sub, _kind, _ref = d
            data=_chart_snapshot(key,50);entries=data.get('entries',[])
            covers = [e["cover_url"] for e in entries if e.get("cover_url")][:4]
            top = entries[0] if entries else None
            return {**{k:v for k,v in data.items() if k!='entries'},"key": key, "name": name, "subtitle": sub, "covers": covers,
                    "sample": (top["artist"] if top else ""), "count": len(entries)}
        out = []
        out = [r for r in map(_meta, _CHART_DEFS) if r['count']]
        response=jsonify({"charts":out});response.headers['Cache-Control']='private, no-store';return response

    @app.route("/api/music/chart")
    def _m_chart():
        """Un palmarès = ~50 titres (playlist auto), matchés à la bibliothèque (jouables si possédés)."""
        key = (request.args.get("key") or "monde").strip()
        d = _CHART_BY_KEY.get(key)
        if not d:
            return jsonify({"error": "palmarès inconnu"}), 404
        data=_chart_snapshot(key,50);out=_match_chart_to_library(data.get('entries',[]))
        for result,source in zip(out,data.get('entries',[])):result.update(trend=source.get('trend',''),last_week=source.get('last_week'))
        response=jsonify({**{k:v for k,v in data.items() if k!='entries'},"key":key,"name":d[1],"subtitle":d[2],"entries":out});response.headers['Cache-Control']='private, no-store';return response

    # ── CATALOGUE : recherche + tri multi-critères + filtres + vues ────────────
    _SORTS = {
        "title":  "title COLLATE NOCASE",
        "artist": "primary_artist COLLATE NOCASE, album COLLATE NOCASE, track_no",
        "album":  "album COLLATE NOCASE, track_no",
        "duration": "duration",
        "added":  "mtime",
        "plays":  "_pc",          # nombre d'écoutes (jointure ci-dessous)
    }
    _SORT_LETTER_COL = {"title": "title", "artist": "primary_artist", "album": "album"}

    @app.route("/api/music/catalog")
    def _m_catalog():
        q = (request.args.get("q") or "").strip()
        sort = request.args.get("sort") or "title"
        if sort not in _SORTS:
            sort = "title"
        order = "DESC" if (request.args.get("order") or "asc").lower() == "desc" else "ASC"
        # plays/added/duration sont plus parlants en DESC par défaut
        if "order" not in request.args and sort in ("plays", "added", "duration"):
            order = "DESC"
        letter = (request.args.get("letter") or "").strip().upper()
        genre = (request.args.get("genre") or "").strip()
        only_lrc = request.args.get("lrc") == "1"
        try:
            limit = max(1, min(500, int(request.args.get("limit") or 120)))
            offset = max(0, int(request.args.get("offset") or 0))
        except ValueError:
            limit, offset = 120, 0

        c = _conn()
        lcol = _SORT_LETTER_COL.get(sort, "title")
        # filtres de BASE (sans la lettre) — réutilisés pour la facette des lettres
        base_where, base_params = [], []
        artist = (request.args.get("artist") or "").strip()
        if artist:
            keys = equivalent_artist_keys(c,artist,_merge_key(artist))
            base_where.append("EXISTS (SELECT 1 FROM track_artists a WHERE a.track_id=tracks.id AND a.artist_key IN ("+",".join("?" for _ in keys)+"))")
            base_params.extend(keys)
        if q:
            like = f"%{q}%"
            base_where.append("(title LIKE ? OR primary_artist LIKE ? OR artist LIKE ? OR album LIKE ? OR genre LIKE ? OR EXISTS(SELECT 1 FROM track_albums r WHERE r.track_id=tracks.id AND r.album LIKE ?))")
            base_params += [like, like, like, like, like, like]
        if only_lrc:
            base_where.append("has_lrc=1")
        if genre:
            raws = [r["genre"] for r in c.execute("SELECT DISTINCT genre FROM tracks WHERE genre!='' AND genre IS NOT NULL")
                    if _norm_genre(r["genre"]) == genre]
            if raws:
                base_where.append("genre IN (%s)" % ",".join("?" * len(raws)))
                base_params += raws
            else:
                base_where.append("0")
        # + filtre lettre (s'applique à la colonne de tri)
        where, params = list(base_where), list(base_params)
        if letter == "#":
            where.append(f"substr(upper({lcol}),1,1) NOT GLOB '[A-Z]'")
        elif letter:
            where.append(f"upper(substr({lcol},1,1))=?")
            params.append(letter)
        wsql = (" WHERE " + " AND ".join(where)) if where else ""

        join = ("LEFT JOIN (SELECT item_id, COUNT(*) _pc FROM plays GROUP BY item_id) pc ON pc.item_id=tracks.id"
                if sort == "plays" else "")
        sel = f"SELECT {_TRACK_COLS}, year, genre" + (", COALESCE(_pc,0) AS plays" if sort == "plays" else "")
        order_sql = _SORTS[sort].replace("_pc", "COALESCE(_pc,0)") + f" {order}"

        total = c.execute(f"SELECT COUNT(*) FROM tracks {join} {wsql}", params).fetchone()[0]
        rows = c.execute(f"{sel} FROM tracks {join} {wsql} ORDER BY {order_sql}, title COLLATE NOCASE, id LIMIT ? OFFSET ?",
                         params + [limit, offset]).fetchall()
        tracks = [dict(r) for r in rows]

        facets = {}
        if offset == 0:
            # genres disponibles (groupés/normalisés, ≥3 titres)
            gc = {}
            for r in c.execute("SELECT genre, COUNT(*) n FROM tracks WHERE genre!='' AND genre IS NOT NULL GROUP BY genre"):
                ng = _norm_genre(r["genre"])
                if ng:
                    gc[ng] = gc.get(ng, 0) + r["n"]
            facets["genres"] = [{"name": k, "count": v} for k, v in sorted(gc.items(), key=lambda x: -x[1]) if v >= 3]
            # lettres présentes (filtres de base appliqués, mais PAS la lettre courante)
            bwsql = (" WHERE " + " AND ".join(base_where)) if base_where else ""
            letters = set()
            for r in c.execute(f"SELECT DISTINCT upper(substr({lcol},1,1)) L FROM tracks {bwsql}", base_params):
                ch = (r["L"] or "").strip()
                if ch:
                    letters.add(ch if ch.isalpha() else "#")
            facets["letters"] = sorted(x for x in letters if x != "#") + (["#"] if "#" in letters else [])
        c.close()
        return jsonify({"tracks": tracks, "total": total, "limit": limit, "offset": offset, "facets": facets})

    # ── GESTION DES DOUBLONS (admin) : voir / comparer / supprimer les vrais doublons ──────
    _DUP_T = "lower(trim(title))"
    _DUP_A = "lower(trim(COALESCE(NULLIF(primary_artist,''), artist)))"
    # Écart de durée MAX (secondes) pour considérer deux fichiers comme le MÊME
    # enregistrement. Au-delà = versions différentes (radio edit / album / extended /
    # live) → surtout PAS un doublon à supprimer.
    _DUP_DUR_TOL = 4.0
    # Plafond de groupes (titre, artiste) évalués. Large marge sur les ~1500 réels ; si
    # jamais atteint, la réponse porte `truncated=True` (pas de troncature silencieuse).
    _DUP_GROUP_LIMIT = 6000

    @app.route("/api/music/duplicates")
    def _m_duplicates():
        if not _is_admin():
            return jsonify({"groups": [], "error": "admin requis"}), 403
        import time as _t
        t0 = _t.time()
        c = _conn()
        grp = c.execute(f"""SELECT {_DUP_T} tk, {_DUP_A} ak, COUNT(*) n
            FROM tracks GROUP BY {_DUP_T}, {_DUP_A} HAVING n > 1
            ORDER BY title COLLATE NOCASE LIMIT {_DUP_GROUP_LIMIT}""").fetchall()
        # Si on frôle le plafond, on le signale (au lieu de masquer des doublons en silence).
        truncated = len(grp) >= _DUP_GROUP_LIMIT
        groups = []
        for g in grp:
            trs = c.execute(f"""SELECT id, title, artist, album, path, duration, has_cover, has_lrc
                FROM tracks WHERE {_DUP_T}=? AND {_DUP_A}=?
                ORDER BY COALESCE(duration, 0)""", (g["tk"], g["ak"])).fetchall()
            # Sous-groupes par proximité de DURÉE : un même titre+artiste avec des durées
            # éloignées = enregistrements DIFFÉRENTS, pas des doublons. On ne regroupe que
            # les fichiers dont la durée est quasi identique (≤ _DUP_DUR_TOL s d'écart).
            clusters = []
            for t in trs:
                d = t["duration"] or 0
                if d <= 0:
                    # Durée inconnue (0/NULL) : impossible de confirmer que c'est le MÊME
                    # enregistrement → jamais regroupée (évite de flaguer des morceaux
                    # différents non encore analysés).
                    clusters.append([t]); continue
                # On compare au PLUS PETIT du cluster courant (trié croissant → cl[0]) : la
                # largeur totale d'un cluster reste ≤ _DUP_DUR_TOL, donc pas de « dérive » qui
                # fusionnerait deux masters différents via une chaîne de petits écarts.
                anchor = clusters[-1][0]["duration"] if clusters else None
                if anchor and (d - anchor) <= _DUP_DUR_TOL:
                    clusters[-1].append(t)
                else:
                    clusters.append([t])
            for cl in clusters:
                if len(cl) < 2:
                    continue
                items = []
                for t in cl:
                    p = t["path"] or ""
                    sz, ex = 0, False
                    try:
                        if p and os.path.exists(p):
                            sz = os.path.getsize(p); ex = True
                    except Exception:
                        pass
                    items.append({"id": t["id"], "title": t["title"] or "", "artist": t["artist"] or "",
                                  "album": t["album"] or "", "path": p, "duration": t["duration"] or 0,
                                  "has_cover": t["has_cover"] or 0, "has_lrc": t["has_lrc"] or 0,
                                  "size": sz, "exists": ex})
                # « Meilleure » version : un fichier PRÉSENT prime toujours (sinon on garderait
                # un fantôme et proposerait à la suppression le seul vrai fichier !), puis
                # pochette > paroles > la plus longue > la plus grosse.
                best = max(items, key=lambda x: (x["exists"], x["has_cover"], x["has_lrc"],
                                                 x["duration"], x["size"]))
                for it in items:
                    it["best"] = (it["id"] == best["id"])
                groups.append({"title": cl[0]["title"] or "", "artist": cl[0]["artist"] or "",
                               "count": len(items), "items": items})
        c.close()
        extra = sum(g["count"] - 1 for g in groups)
        reclaim = sum(sum(i["size"] for i in g["items"] if not i["best"]) for g in groups)
        dt = int((_t.time() - t0) * 1000)
        print(f"[music/dup] {len(groups)} groupes de vrais doublons · {extra} fichier(s) en trop · "
              f"{reclaim/1048576:.0f} Mo récupérables ({dt} ms)"
              + (f" ⚠ LISTE TRONQUÉE à {_DUP_GROUP_LIMIT} groupes" if truncated else ""), flush=True)
        return jsonify({"groups": groups, "group_count": len(groups),
                        "extra": extra, "reclaimable": reclaim, "truncated": truncated})

    @app.route("/api/music/delete-track", methods=["POST"])
    def _m_delete_track():
        if not _is_admin():
            return jsonify({"ok": False, "error": "admin requis"}), 403
        data = request.get_json(force=True) or {}
        ids = data.get("ids")
        if not ids and data.get("id") is not None:
            ids = [data.get("id")]
        ids = [str(x) for x in (ids or [])]
        try:
            who = (_cur() or {}).get("username", "?")
        except Exception:
            who = "?"
        # GARDE-FOU : si le dossier musique est injoignable (disque débranché / partage hors
        # ligne), on ANNULE TOUT — sinon on croirait les fichiers « disparus » et on purgerait
        # des morceaux parfaitement valides du catalogue.
        if not os.path.isdir(MUSIC_ROOT):
            print(f"[music/delete] ANNULÉ : dossier musique injoignable ({MUSIC_ROOT})", flush=True)
            return jsonify({"ok": False, "deleted": 0, "freed": 0,
                            "error": "Dossier musique injoignable — suppression annulée."}), 503
        print(f"[music/delete] « {who} » demande la suppression de {len(ids)} fichier(s)…", flush=True)
        c = _conn()
        # Racine AVEC séparateur final : « D:\\Musique\\ » ne matche pas « D:\\Musique2\\… ».
        root = os.path.join(os.path.abspath(MUSIC_ROOT).lower(), "")
        deleted, freed, errors = 0, 0, []
        for tid in ids:
            row = c.execute("SELECT path, title, artist FROM tracks WHERE id=?", (tid,)).fetchone()
            if not row:
                print(f"[music/delete]   ⚠ id {tid} introuvable en base (déjà supprimé ?)", flush=True)
                continue
            p = row["path"] or ""
            label = f"{row['artist'] or '?'} — {row['title'] or '?'}"
            under = bool(p) and os.path.abspath(p).lower().startswith(root)
            try:
                if under and os.path.exists(p):
                    sz = os.path.getsize(p)
                    os.remove(p)
                    freed += sz
                    c.execute("DELETE FROM tracks WHERE id=?", (tid,))
                    deleted += 1
                    print(f"[music/delete]   ✓ SUPPRIMÉ  {p}  ({sz/1048576:.1f} Mo)  [{label}]", flush=True)
                elif under:
                    # Dossier musique joignable (vérifié plus haut) mais CE fichier absent →
                    # vrai fantôme : on nettoie juste la ligne, sans rien supprimer sur disque.
                    c.execute("DELETE FROM tracks WHERE id=?", (tid,))
                    deleted += 1
                    print(f"[music/delete]   – déjà absent, ligne fantôme nettoyée : {p or '(vide)'}", flush=True)
                else:
                    # Chemin HORS du dossier musique : on ne touche NI au fichier NI à la base.
                    print(f"[music/delete]   ⚠ IGNORÉ (hors dossier musique) : {p or '(vide)'}", flush=True)
            except Exception as e:
                errors.append(str(e))
                print(f"[music/delete]   ✗ ÉCHEC {p} : {e}", flush=True)
        c.commit(); c.close()
        print(f"[music/delete] terminé : {deleted} supprimé(s), {freed/1048576:.1f} Mo libérés, "
              f"{len(errors)} erreur(s)", flush=True)
        return jsonify({"ok": True, "deleted": deleted, "freed": freed, "errors": errors})

    # ── CLIPS À TÉLÉCHARGER (suggestions, contrat C-S1) : module dédié clipsuggest.py ──
    #    Purement additif : s'il échoue, le reste de la musique tourne comme avant.
    try:
        import clipsuggest
        clipsuggest.register_routes(app, admin_check=_is_admin, current_user=_cur)
        import clipwatch
        clipwatch.register_routes(app, admin_check=_is_admin)
    except Exception as _cs_err:
        print(f"[music] suggestions de clips non chargees : {ascii(str(_cs_err))[:160]}", flush=True)


def _ffmpeg_dir() -> str:
    """Dossier contenant ffmpeg — indispensable à yt-dlp pour FUSIONNER vidéo + audio.
    Sans lui, yt-dlp ne peut prendre qu'un flux « progressif » (déjà muxé), et YouTube
    ne propose ceux-là qu'en 360p : c'est LA recette du clip tout pixelisé. On cherche
    donc pour de vrai au lieu de supposer un chemin en dur."""
    import shutil
    if os.path.isfile(FFMPEG):
        return os.path.dirname(FFMPEG)
    found = shutil.which("ffmpeg")
    if found:
        return os.path.dirname(found)
    print("[music] ⚠ ffmpeg introuvable → fusion impossible, la qualité sera limitée.")
    return ""


def _yt_id(url: str) -> str:
    """Identifiant de la vidéo YouTube dans une URL (watch?v=, youtu.be/, shorts/…)."""
    m = re.search(r"(?:v=|youtu\.be/|/shorts/|/embed/)([A-Za-z0-9_-]{11})", url or "")
    if m:
        return m.group(1)
    return url.strip() if re.fullmatch(r"[A-Za-z0-9_-]{11}", (url or "").strip()) else ""


# Sélecteur de format : la MEILLEURE définition disponible, point.
# L'ancien sélecteur exigeait [ext=mp4] sur la vidéo ET m4a sur l'audio ; dès que
# YouTube ne publiait pas cette combinaison exacte (très fréquent au-dessus de 720p,
# où seuls VP9/AV1 existent), yt-dlp retombait sur `best[ext=mp4]` = le flux progressif
# 360p. D'où des clips illisibles alors que la source est en 1080p ou 4K.
def _clip_format(max_h: int) -> str:
    return (
        # 1) meilleure vidéo (n'importe quel codec) + meilleur audio, fusionnés
        f"bestvideo[height<=?{max_h}]+bestaudio/"
        # 2) idem sans plafond (vidéo plus haute que prévu : on la prend quand même)
        "bestvideo+bestaudio/"
        # 3) en dernier recours seulement : un flux déjà muxé
        f"best[height<=?{max_h}]/best"
    )


def _rapidapi_clip(video_id: str, dest_no_ext: Path, cap_h: int = 2160, job=None) -> Path | None:
    """Filet de secours quand yt-dlp échoue (YouTube qui bloque, signature, âge…).
    On demande le MEILLEUR itag vidéo à l'API, puis on attend que le fichier soit
    préparé (l'API annonce 20 à 300 s) avant de le rapatrier."""
    import json as _json
    import urllib.request as _rq
    import http.client as _hc
    if not (RAPIDAPI_KEY and video_id):
        return None
    hdr = {"x-rapidapi-key": RAPIDAPI_KEY, "x-rapidapi-host": RAPIDAPI_HOST}

    def _api(path: str):
        conn = _hc.HTTPSConnection(RAPIDAPI_HOST, timeout=90)
        try:
            conn.request("GET", path, headers=hdr)
            r = conn.getresponse()
            return r.status, r.read().decode("utf-8", "replace")
        finally:
            try: conn.close()
            except Exception: pass

    with _dl_lock:
        _dl_state.update(phase="secours (API)", pct=0)
    st, body = _api(f"/get_available_quality/{video_id}?response_mode=default")
    if st != 200:
        raise RuntimeError(f"API qualités: HTTP {st}")
    fmts = _json.loads(body)

    def _h(f):
        try:
            return int(str(f.get("quality") or "0").rstrip("pP") or 0)
        except Exception:
            return 0

    vids = [f for f in fmts if f.get("type") == "video" and _h(f) <= cap_h]
    if not vids:
        raise RuntimeError("API : aucun format vidéo")
    best = max(vids, key=lambda f: (_h(f), int(f.get("bitrate") or 0)))
    st, body = _api(f"/download_video/{video_id}?quality={best['id']}")
    if st != 200:
        raise RuntimeError(f"API téléchargement: HTTP {st}")
    info = _json.loads(body)
    links = [u for u in (info.get("file"), info.get("reserved_file")) if u]
    if not links:
        raise RuntimeError("API : aucun lien de fichier")

    dest = dest_no_ext.with_suffix(".mp4")
    # Le fichier est PRÉPARÉ à la demande : tant qu'il n'est pas prêt, c'est un 404.
    deadline = time.time() + 330
    while time.time() < deadline:
        for link in links:
            try:
                import media_work
                import ytdl
                def progress(data):
                    total = data.get("total_bytes") or 0
                    if total:
                        pct = min(99, int(data.get("downloaded_bytes", 0)*100/total))
                        with _dl_lock:
                            _dl_state["pct"] = pct
                        if job is not None:
                            job.update(pct=pct, phase="téléchargement")
                media_work.transfer(link, dest, hook=progress,
                    cancel=(lambda: ytdl.check_cancel(job)) if job is not None else None)
                if dest.exists() and dest.stat().st_size > 100000:
                    print(f"[music] clip via API ({best.get('quality')}) : {dest.name}")
                    return dest
            except Exception:
                if job is not None:
                    ytdl.check_cancel(job)
                pass          # pas encore prêt (404) ou lien mort → on retente
        time.sleep(10)
    raise RuntimeError("API : fichier jamais prêt")


def _quality_label(h: int) -> str:
    """Nom lisible d'une definition."""
    return {2160: "4K", 1440: "1440p", 1080: "1080p (Full HD)",
            720: "720p (HD)", 480: "480p", 360: "360p", 240: "240p", 144: "144p"}.get(h, f"{h}p")


def _rapidapi_qualities(video_id: str) -> list:
    """Definitions disponibles selon l'API de secours (memes champs que yt-dlp)."""
    import json as _json
    import http.client as _hc
    if not (RAPIDAPI_KEY and video_id):
        return []
    conn = _hc.HTTPSConnection(RAPIDAPI_HOST, timeout=60)
    try:
        conn.request("GET", f"/get_available_quality/{video_id}?response_mode=default",
                     headers={"x-rapidapi-key": RAPIDAPI_KEY, "x-rapidapi-host": RAPIDAPI_HOST})
        r = conn.getresponse()
        if r.status != 200:
            return []
        data = _json.loads(r.read().decode("utf-8", "replace"))
    except Exception:
        return []
    finally:
        try: conn.close()
        except Exception: pass
    best: dict = {}
    for f in data:
        if f.get("type") != "video":
            continue
        try:
            h = int(str(f.get("quality") or "0").rstrip("pP") or 0)
        except Exception:
            h = 0
        if not h:
            continue
        size = int(f.get("size") or 0)
        cur = best.get(h)
        if not cur or size > cur["size"]:
            best[h] = {"height": h, "label": _quality_label(h), "fps": 0,
                       "vcodec": (f.get("mime") or "").split('"')[-2] if '"' in (f.get("mime") or "") else "",
                       "size": size, "source": "api"}
    return [best[h] for h in sorted(best, reverse=True)]


def _yt_qualities(url: str) -> list:
    """Definitions REELLEMENT disponibles pour cette video (la plus haute d'abord).
    yt-dlp d'abord ; si YouTube bloque, on retombe sur l'API. C'est ce qui alimente le
    choix de qualite dans l'app : rien n'est propose qui n'existe pas vraiment."""
    try:
        import yt_dlp
        import ytdl
        with ytdl.YoutubeDL({**ytdl.base_opts(), "socket_timeout": 25, "noplaylist": True}) as ydl:
            info = ydl.extract_info(url, download=False)
        dur = float(info.get("duration") or 0)
        # Meilleur debit audio : il s'ajoute a la taille de la video (flux separes).
        abr = max([float(f.get("abr") or 0) for f in (info.get("formats") or [])] or [0])
        a_size = int(abr * 1000 * dur / 8) if (abr and dur) else 0
        best: dict = {}
        for f in (info.get("formats") or []):
            h = int(f.get("height") or 0)
            vc = f.get("vcodec") or "none"
            if not h or vc == "none":
                continue
            size = int(f.get("filesize") or f.get("filesize_approx") or 0)
            if not size and f.get("tbr") and dur:
                size = int(float(f["tbr"]) * 1000 * dur / 8)
            fps = int(f.get("fps") or 0)
            cur = best.get(h)
            if not cur or (fps, size) > (cur["fps"], cur["size"]):
                best[h] = {"height": h, "label": _quality_label(h), "fps": fps,
                           "vcodec": vc.split(".")[0], "size": size + a_size, "source": "yt-dlp"}
        out = [best[h] for h in sorted(best, reverse=True)]
        if out:
            return out
    except Exception as exc:
        print(f"[music] qualites yt-dlp: {exc}")
    return _rapidapi_qualities(_yt_id(url))


def _download_clip(url: str, artist: str, title: str, max_h: int = 0, job: dict | None = None):
    """Télécharge un clip dans VIDEO_ROOT/<artiste>/ puis re-scanne les vidéos.
    Qualité MAXIMALE : yt-dlp (fusion vidéo+audio par ffmpeg), et si YouTube bloque,
    repli sur l'API RapidAPI. Plus jamais de repli silencieux sur du 360p.
    Appelé par la file ytdl (`job`) : la progression y est recopiée et un échec LÈVE
    une exception (la tâche passe « en échec » au lieu d'un faux « terminé »)."""
    global _dl_state
    # max_h = 0 → « le maximum disponible » (4K comprise). Sinon on plafonne à la
    # définition choisie dans l'app.
    cap_h = int(max_h) if max_h and max_h > 0 else CLIP_MAX_H
    with _dl_lock:
        _dl_state = {"running": True, "pct": 0, "title": title or url,
                     "phase": "téléchargement", "error": "", "quality": "",
                     "asked": f"{cap_h}p" if max_h else "max"}
    failure = None
    try:
        import yt_dlp
        import ytdl
        safe_artist = re.sub(r'[<>:"/\\|?*]', '', artist).strip(" .") or "Divers"
        dest_dir = Path(VIDEO_ROOT) / safe_artist
        dest_dir.mkdir(parents=True, exist_ok=True)
        base = re.sub(r'[<>:"/\\|?*]', '', f"{artist} - {title}".strip(" -")) if title else "%(title)s"
        nw = __import__("subprocess").CREATE_NO_WINDOW if os.name == "nt" else 0
        ffdir = _ffmpeg_dir()

        def hook(d):
            if job is not None:
                ytdl.check_cancel(job)            # « Annuler » dans la file de téléchargement
            if d.get("status") == "downloading":
                tot = d.get("total_bytes") or d.get("total_bytes_estimate") or 0
                if tot:
                    with _dl_lock:
                        _dl_state["pct"] = int((d.get("downloaded_bytes") or 0) * 100 / tot)
                    if job is not None:
                        job["pct"] = min(99, _dl_state["pct"]); job["phase"] = "téléchargement"
            elif d.get("status") == "finished":
                with _dl_lock:
                    _dl_state["phase"] = "fusion"
                if job is not None:
                    job["phase"] = "assemblage"

        opts = {
            # Node (moteur JavaScript) + scripts EJS : sans eux YouTube cache des formats
            **ytdl.base_opts(),
            "format": _clip_format(cap_h),
            # La DÉFINITION passe avant tout, puis les images/s ; SDR avant HDR (lisible
            # partout) ; à définition égale H.264 (lu partout) avant VP9 / AV1.
            "format_sort": list(ytdl.FORMAT_SORT),
            "merge_output_format": "mp4",
            "outtmpl": str(dest_dir / f"{base}.%(ext)s"),
            "quiet": True, "no_warnings": True, "socket_timeout": 30,
            "noplaylist": True, "progress_hooks": [hook], "creationflags": nw,
            "retries": 5, "fragment_retries": 10,
        }
        if ffdir:
            opts["ffmpeg_location"] = ffdir

        # 1) yt-dlp SANS client imposé : c'est ce qui expose le plus de formats HD.
        # 2) Si ça casse, on retente avec les clients android/web (ancien comportement).
        last = None
        got_id, got_path = "", ""          # source YouTube + fichier final → clip_src (anti-doublon)
        for extra in ({}, {"extractor_args": {"youtube": {"player_client": ["android", "web"]}}}):
            try:
                o = dict(opts); o.update(extra)
                with ytdl.YoutubeDL(o, cancel=(lambda: ytdl.check_cancel(job)) if job is not None else None) as ydl:
                    info = ydl.extract_info(url, download=True)
                    final_name = ydl.prepare_filename(info) if info else ""
                got_id = (info or {}).get("id") or ""
                got_path = (((info or {}).get("requested_downloads") or [{}])[0].get("filepath")
                            or (info or {}).get("filepath") or "")
                for candidate in (final_name, got_path):
                    if candidate and Path(candidate).with_suffix(".mp4").is_file():
                        got_path = str(Path(candidate).with_suffix(".mp4")); break
                    if candidate and Path(candidate).is_file():
                        got_path = candidate; break
                h = 0
                for f in (info.get("requested_formats") or [info]):
                    h = max(h, int(f.get("height") or 0))
                with _dl_lock:
                    _dl_state["quality"] = f"{h}p" if h else ""
                # On ne crie au scandale que si on visait haut et qu'on a eu du bas de
                # gamme (l'ancien bug du flux progressif 360p). Si l'utilisateur a CHOISI
                # du 360p, c'est son droit.
                if h and h < 480 and cap_h > 480:
                    raise RuntimeError(f"qualité trop basse ({h}p)")
                last = None
                break
            except Exception as exc:
                if job is not None:
                    ytdl.check_cancel(job)
                last = exc
        if last is not None:
            # 3) Dernier recours : l'API (elle rend un mp4 déjà muxé, en HD).
            print(f"[music] yt-dlp a échoué ({last}) → repli API")
            vid = _yt_id(url)
            out = _rapidapi_clip(vid, dest_dir / (base if title else vid), cap_h, job=job)
            if not out:
                raise last
            got_id, got_path = vid, str(out)

        with _dl_lock:
            _dl_state.update(phase="indexation")
        if job is not None:
            job.update(phase="indexation", quality=_dl_state.get("quality") or "")
        # Indexation ciblée du nouveau fichier ; les lectures gardent leur catalogue.
        with _clip_index_lock:
            c = _conn()
            try:
                _index_downloaded_clip(c, got_path or _clip_guess_path(dest_dir, base))
            finally:
                c.close()
        # Mémoire de la SOURCE : ce lien YouTube → ce fichier (jamais retéléchargé ensuite)
        got_id = got_id or _yt_id(url)
        _clip_src_add(got_id, got_path or _clip_guess_path(dest_dir, base), artist, title)
        if job is not None and got_id:
            job["yt_id"] = got_id
        with _dl_lock:
            _dl_state.update(running=False, pct=100, phase="terminé")
    except Exception as exc:
        failure = exc
        with _dl_lock:
            _dl_state.update(running=False, error=str(exc), phase="erreur")
        print(f"[music] download clip: {ascii(str(exc))[:200]}")
    if failure is not None and job is not None:
        raise failure


# ── Clips : « ce clip est-il DÉJÀ là ? » (anti-doublon, contrat C-S1) ─────────────
# Un clip est « déjà là » quand la table videos a le MÊME artiste — le principal, ou un
# artiste crédité des deux côtés (« Selena Gomez, Marshmello - Wolves » couvre aussi
# « Marshmello - Wolves ») — ET le même titre normalisé (accents, (feat…), [Official
# Video], « - Remastered 2011 », #hashtags, nom de l'artiste recollé devant… retirés),
# ou l'un contenu dans l'autre (mots entiers) si le plus court fait ≥ 5 caractères.
# Le lien YouTube d'origine de chaque clip téléchargé est retenu (table clip_src) : un
# lien déjà téléchargé n'est jamais repris, même sous un autre nom.
_CLIP_ART_SPLIT = re.compile(r"\s*[,;&+]\s*|\s+(?:x|vs\.?|feat\.?|ft\.?|featuring|with)\s+", re.I)
_CLIP_NO_ARTIST = {"inconnu", "divers", "unknown", "unknownartist", "variousartists", "various", "va",
                   "artistesdivers", "multiinterpretes", "x", "youtube"}
# Partie « technique » après un tiret : « Titre - Remastered 2011 », « - Live », « - From "Film" »…
_CLIP_DECOR_RX = re.compile(
    r"\b(remaster(?:ed)?|edit|version|mix|remix|rmx|live|acoustic|acoustique|unplugged|instrumental|"
    r"karaoke|demo|mono|stereo|explicit|clean|bonus|single|radio|extended|original|from|feat|ft|"
    r"featuring|with|prod|official|officiel|officielle|video|audio|lyrics?|clip|visuali[sz]er|sped|"
    r"slowed|reverb|nightcore|cover|sessions?|soundtrack|ost|deluxe|anniversary|paroles|hd|4k|mv)\b")
# Mots parasites EN FIN de titre (« Red Flag # Official Video », « …-official-lyric-video »)
_CLIP_TAIL_RX = re.compile(
    r"(?:\s+(?:official|officiel|officielle|music|musical|video|clip|lyrics?|paroles|audio|hd|hq|"
    r"4k|uhd|mv|m v|visuali[sz]er|explicit|clean))+$")
_CLIP_JOIN_WORDS = {"x", "and", "et", "feat", "ft", "featuring", "with", "vs", "y", "e"}
_clip_idx = {"sig": None, "at": 0.0, "data": None}
_clip_idx_lock = threading.Lock()


def _clip_norm(s) -> str:
    """Texte comparable : sans accents, casse pliée, apostrophes retirées, ponctuation →
    espaces. Garde le coréen / cyrillique / CJK (\\W est unicode en Py3)."""
    s = unicodedata.normalize("NFKD", str(s or "")).casefold()
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    s = re.sub(r"[’'`´‘]", "", s)
    return re.sub(r"[\W_]+", " ", s).strip()


def _clip_artists(name: str) -> list:
    """Tous les artistes CRÉDITÉS : « A, B & C feat. D » → [A, B, C, D] (principal en tête)."""
    out = []
    for p in _CLIP_ART_SPLIT.split(name or ""):
        p = (p or "").strip(" -·")
        if p and p not in out:
            out.append(p)
    pa = _primary(name or "")
    if pa and pa != "Inconnu" and pa not in out:
        out.insert(0, pa)
    return out


def _clip_akey(name: str) -> str:
    """Clé d'artiste des clips : clé de fusion, sans « VEVO » / « Official » de chaîne."""
    k = _merge_key(name or "")
    k2 = re.sub(r"(?:vevo|official|officiel)+$", "", k)
    return k2 if len(k2) >= 2 else k


def _clip_tnorm(title, artists=()) -> str:
    """Titre comparable (clip ↔ titre audio ↔ demande) : « Selena Gomez - Fetish ft. Gucci
    Mane (Official Music Video) » → « fetish » ; « nom-artiste-titre-official-lyric-video »
    → « skin » ; « Song - Remastered 2011 » → « song »."""
    raw = unicodedata.normalize("NFKC", str(title or ""))
    s = re.sub(r"(?:^|\s)#[^\s#]{2,}", " ", raw)                  # #hashtags
    s = _strip_parens(s)                                           # (feat…) [Official Video] (2021)…
    names = {_clip_norm(a) for a in artists if a} - {""}
    keep = []
    for p in re.split(r"\s+[-–—|]\s+", s):
        np_ = _clip_norm(p)
        if not np_ or np_ in names:                                # « Artiste - Titre » : l'artiste
            continue
        if keep and _CLIP_DECOR_RX.search(np_):                    # « - Remastered 2011 », « - Live »
            continue
        keep.append(p)
    s = " ".join(keep) if keep else s
    s = re.sub(r"\s(?:feat|ft|featuring)\b.*$", "", s, flags=re.I)  # « Titre feat. X »
    s = _clip_norm(s)
    # nom d'artiste recollé DEVANT (fichier sans « - », « Zedd Maren Morris Beauz Make You Say »)
    for _ in range(4):
        hit = next((n for n in sorted(names, key=len, reverse=True) if s.startswith(n + " ")), None)
        if not hit:
            break
        s = s[len(hit) + 1:]
        while " " in s and s.split(" ", 1)[0] in _CLIP_JOIN_WORDS:
            s = s.split(" ", 1)[1]
    t = _CLIP_TAIL_RX.sub("", s).strip()
    return t or s or _clip_norm(raw)


_CLIP_SEG_SPLIT = re.compile(r"\s+[-–—]\s*|\s*[-–—]\s+|\s*[|｜/⧸_~:]+\s*")


def _clip_segs(title) -> set:
    """Morceaux d'un titre séparés par « - », « | », « / », « _ »… (normalisés) :
    « ILLENIUM and iann dior- First Time » → {illenium and iann dior, first time}."""
    s = _strip_parens(re.sub(r"(?:^|\s)#[^\s#]{2,}", " ", unicodedata.normalize("NFKC", str(title or ""))))
    out = set()
    for p in _CLIP_SEG_SPLIT.split(s):
        n = _clip_norm(p)
        n = _CLIP_TAIL_RX.sub("", n).strip() or n
        if n:
            out.add(n)
    return out


def _clip_tmatch(tn: str, segs: set, vt: str, vsegs: set, art_words: set) -> int:
    """2 = titres égaux ; 1 = l'un contient l'autre (mots entiers, plus court ≥ 5 caractères)
    ET le plus court est un MORCEAU entier du plus long, ou les mots en trop ne sont que des
    noms d'artistes (« Alone, Pt. II » ≠ « Alone », « Promise Ring » ≠ « Promise ») ; 0 sinon."""
    if not tn or not vt:
        return 0
    if tn == vt:
        return 2
    short, long_, lsegs = (tn, vt, vsegs) if len(tn) <= len(vt) else (vt, tn, segs)
    if len(short.replace(" ", "")) < 5 or f" {short} " not in f" {long_} ":
        return 0
    if short in lsegs:
        return 1
    extra = f" {long_} ".replace(f" {short} ", " ", 1).split()
    return 1 if extra and all(w in art_words for w in extra) else 0


def _clip_guess_artist(title: str, keys: set) -> tuple:
    """Clip rangé SANS artiste (« halsey-colors.mp4 », « SEREBRO – СЛОМАНА ») : artiste
    retrouvé par un tiret séparateur, sinon par un nom d'artiste connu en tête du titre."""
    s = _strip_parens(unicodedata.normalize("NFKC", str(title or ""))).strip()
    m = re.match(r"^(.{2,60}?)(?:\s+[-–—]\s*|\s*[-–—]\s+)(.+)$", s)
    if m and _clip_akey(m.group(1)) not in _CLIP_NO_ARTIST:
        return m.group(1).strip(), m.group(2).strip()
    words = _clip_norm(s).split()
    for i in range(min(len(words) - 1, 5), 0, -1):
        if _clip_akey(" ".join(words[:i])) in keys:
            return " ".join(words[:i]), " ".join(words[i:])
    return "", ""


def _clip_pkey(p: str) -> str:
    """Chemin comparable (casse + séparateurs ignorés sous Windows)."""
    return os.path.normcase(os.path.normpath(unicodedata.normalize("NFC", str(p or "")))) if p else ""


def _clip_index(force: bool = False) -> dict:
    """Index MÉMOIRE des clips (table videos) : par clé d'artiste (crédité / principal) et
    par chemin. Reconstruit seulement quand les vidéos changent (nombre, date, taille)."""
    now = time.time()
    with _clip_idx_lock:
        if not force and _clip_idx["data"] is not None and now - _clip_idx["at"] < 2.0:
            return _clip_idx["data"]
    c = _conn()
    try:
        try:
            n, mt, sz = c.execute("SELECT COUNT(*), MAX(mtime), SUM(size) FROM videos").fetchone()
        except sqlite3.OperationalError:                           # base neuve : pas encore de table
            _init_db(c)
            n, mt, sz = 0, 0, 0
        sig = (str(MUSIC_DB), n, mt, sz)
        with _clip_idx_lock:
            if not force and _clip_idx["data"] is not None and _clip_idx["sig"] == sig:
                _clip_idx["at"] = now
                return _clip_idx["data"]
        rows = c.execute("SELECT id, path, artist, title FROM videos").fetchall() if n else []
        lib_keys = set()
        if any(_clip_akey(_primary(r["artist"] or "")) in _CLIP_NO_ARTIST for r in rows):
            lib_keys = {r[0] for r in c.execute(
                "SELECT DISTINCT merge_key FROM tracks WHERE merge_key IS NOT NULL AND merge_key!=''")}
    finally:
        c.close()
    known = lib_keys | {_clip_akey(_primary(r["artist"] or "")) for r in rows}
    by_any, by_primary, paths = {}, {}, {}
    for r in rows:
        artist, title = r["artist"] or "", r["title"] or ""
        if _clip_akey(_primary(artist)) in _CLIP_NO_ARTIST:     # « Inconnu » : l'artiste est dans le titre
            ga, gt = _clip_guess_artist(title, known - _CLIP_NO_ARTIST)
            if ga:
                artist, title = ga, gt
        names = _clip_artists(artist)
        prim = _clip_akey(_primary(artist))
        keys = {_clip_akey(x) for x in names} | {prim}
        e = {"id": r["id"], "title": r["title"] or "", "artist": r["artist"] or "", "prim": prim,
             "tn": _clip_tnorm(title, names + [artist]), "segs": _clip_segs(title),
             "aw": set(_clip_norm(" ".join([artist, *names])).split())}
        for k in keys:
            by_any.setdefault(k, []).append(e)
        by_primary.setdefault(prim, []).append(e)
        paths[_clip_pkey(r["path"])] = e
    data = {"by_any": by_any, "by_primary": by_primary, "paths": paths,
            "keys": set(by_any) - _CLIP_NO_ARTIST, "count": len(rows)}
    with _clip_idx_lock:
        _clip_idx.update(sig=sig, at=now, data=data)
    return data


def _clip_vid(e: dict) -> dict:
    return {"id": e["id"], "title": e["title"], "artist": e["artist"]}


def _clip_have(artist: str, title: str, idx: dict | None = None) -> dict | None:
    """Le clip de ce titre est-il déjà dans les clips ? → {id, title, artist} ou None.
    Même artiste (principal, ou crédité des deux côtés) ET titre normalisé égal — ou l'un
    contenu dans l'autre (cf. _clip_tmatch : morceau entier ou noms d'artistes en plus)."""
    if not (artist or "").strip() or not (title or "").strip():
        return None
    idx = idx or _clip_index()
    names = _clip_artists(artist)
    qp = _clip_akey(_primary(artist))
    if qp in _CLIP_NO_ARTIST:
        return None
    qall = {_clip_akey(x) for x in names} | {qp}
    seen, cands = set(), []
    for e in [*idx["by_any"].get(qp, ()), *(v for k in qall for v in idx["by_primary"].get(k, ()))]:
        if e["id"] not in seen:
            seen.add(e["id"])
            cands.append(e)
    if not cands:
        return None
    tn = _clip_tnorm(title, names + [artist])
    if len(tn.replace(" ", "")) < 2:
        return None
    segs = _clip_segs(title)
    qaw = set(_clip_norm(" ".join([artist, *names])).split()) | _CLIP_JOIN_WORDS
    best = None
    for e in cands:
        m = _clip_tmatch(tn, segs, e["tn"], e["segs"], qaw | e["aw"])
        if m == 2:
            return _clip_vid(e)
        if m == 1 and best is None:
            best = e
    return _clip_vid(best) if best else None


def _clip_src_map() -> dict:
    """yt_id → chemin du fichier, pour TOUS les clips téléchargés depuis YouTube."""
    c = _conn()
    try:
        return {r[0]: r[1] for r in c.execute("SELECT yt_id, path FROM clip_src")}
    except sqlite3.OperationalError:
        return {}
    finally:
        c.close()


def _clip_by_yt(yt_id: str, idx: dict | None = None, src: dict | None = None) -> dict | None:
    """Ce lien YouTube a-t-il déjà été téléchargé ET le fichier est-il encore dans les clips ?"""
    if not yt_id:
        return None
    if src is None:
        c = _conn()
        try:
            r = c.execute("SELECT path FROM clip_src WHERE yt_id=?", (yt_id,)).fetchone()
        except sqlite3.OperationalError:
            r = None
        finally:
            c.close()
        p = r[0] if r else ""
    else:
        p = src.get(yt_id) or ""
    if not p:
        return None
    e = (idx or _clip_index())["paths"].get(_clip_pkey(p))
    return _clip_vid(e) if e else None


def _clip_split_query(q: str, idx: dict) -> tuple:
    """Demande en texte libre → (artiste, titre). « Artiste - Titre » / « Artiste, Titre » ;
    sans séparateur, un artiste des clips en TÊTE ou en FIN (« Dove Cameron when in Rome »).
    Une demande qui n'est QU'UN nom d'artiste → ("", "") : ambigu, jamais « déjà là »."""
    import ytdl
    q = re.sub(r"\s+", " ", (q or "").strip())
    a, t = ytdl.split_artist_title(q)
    if not (a == "Divers" and t == q):
        return a, t
    words = q.split(" ")
    if len(words) < 2:
        return "", ""
    keys = idx["keys"]
    for i in range(len(words) - 1, 0, -1):                          # plus long préfixe d'abord
        if _clip_akey(" ".join(words[:i])) in keys:
            return " ".join(words[:i]), " ".join(words[i:])
    for i in range(1, len(words)):
        if _clip_akey(" ".join(words[i:])) in keys:
            return " ".join(words[i:]), " ".join(words[:i])
    return "", ""


def _clip_lookup(query=None, artist=None, title=None, url=None) -> dict | None:
    """« Déjà là ? » pour une demande / un lien / un artiste + titre →
    {id, title, artist, match: "yt"|"title"} ou None. Le lien d'abord (vidéo YouTube déjà
    téléchargée), puis artiste + titre, puis la requête libre découpée."""
    import ytdl
    idx = _clip_index()
    q = (query or "").strip()
    yid = ""
    for u in (url, q):
        u = (u or "").strip()
        if u and (ytdl.is_youtube_url(u) or re.fullmatch(r"[A-Za-z0-9_-]{11}", u)):
            yid = ytdl.video_id(u) or _yt_id(u)
            if yid:
                break
    if yid:
        hit = _clip_by_yt(yid, idx)
        if hit:
            return {**hit, "match": "yt"}
    if artist and title:
        hit = _clip_have(artist, title, idx)
        if hit:
            return {**hit, "match": "title"}
    if q and not ytdl.is_youtube_url(q):
        a, t = _clip_split_query(q, idx)
        if a and t:
            hit = _clip_have(a, t, idx) or _clip_have(t, a, idx)
            if hit:
                return {**hit, "match": "title"}
    return None


def _clip_src_add(yt_id: str, path: str, artist: str = "", title: str = "") -> None:
    """Retient la SOURCE d'un clip téléchargé : ce lien YouTube → ce fichier."""
    if not (yt_id and path):
        return
    c = _conn()
    try:
        _init_db(c)
        c.execute("INSERT OR REPLACE INTO clip_src(yt_id, path, artist, title, added_at) VALUES(?,?,?,?,?)",
                  (yt_id, path, artist or "", title or "", time.time()))
        c.execute("UPDATE clip_suggest SET status='have' WHERE yt_id=?", (yt_id,))
        c.commit()
    except Exception as exc:
        print(f"[music] clip_src : {ascii(str(exc))[:160]}", flush=True)
    finally:
        c.close()


def _clip_src_backfill() -> int:
    """Clips déjà présents dont le .json voisin (ancien outil d'import) donne le lien YouTube
    d'origine → clip_src. Une lecture de petit .json par clip encore inconnu."""
    idx = _clip_index()
    c = _conn()
    n = 0
    try:
        _init_db(c)
        known = {}
        for r in c.execute("SELECT yt_id, path FROM clip_src"):
            known[r[0]] = _clip_pkey(r[1])
        have_paths = set(known.values())
        for r in c.execute("SELECT path, artist, title FROM videos").fetchall():
            pk = _clip_pkey(r["path"])
            if pk in have_paths:
                continue
            js = Path(r["path"]).with_suffix(".json")
            try:
                if not js.is_file():
                    continue
                d = json.loads(js.read_text(encoding="utf-8", errors="replace"))
            except Exception:
                continue
            if not isinstance(d, dict):
                continue
            u = str(d.get("youtube_url") or d.get("webpage_url") or d.get("original_url") or "")
            yid = _yt_id(u) or (str(d.get("id") or "") if re.fullmatch(r"[A-Za-z0-9_-]{11}", str(d.get("id") or "")) else "")
            if not yid:
                continue
            old = known.get(yid)
            if old and old in idx["paths"]:                         # lien déjà associé à un clip présent
                continue
            c.execute("INSERT OR REPLACE INTO clip_src(yt_id, path, artist, title, added_at) VALUES(?,?,?,?,?)",
                      (yid, r["path"], r["artist"] or "", r["title"] or "", time.time()))
            known[yid] = pk
            have_paths.add(pk)
            n += 1
        if n:
            c.commit()
    finally:
        c.close()
    return n


def _clip_active_jobs() -> dict:
    """yt_id → tâche « clip » EN FILE ou EN COURS (copie publique)."""
    try:
        import ytdl
        with ytdl._lock:
            act = [j for j in ytdl._jobs if j["kind"] == "clip" and j["status"] in ("queued", "running")]
            out = {}
            for j in act:
                yid = j.get("yt_id") or ytdl.video_id(j.get("url") or "")
                if yid and yid not in out:
                    out[yid] = ytdl._public(j)
        return out
    except Exception:
        return {}


def _clip_active_job(yt_id: str = "", query: str = "") -> dict | None:
    """Tâche « clip » déjà en file / en cours pour cette vidéo (ou cette demande texte)."""
    try:
        import ytdl
        qk = ytdl.norm(query) if query else ""
        with ytdl._lock:
            for j in reversed(ytdl._jobs):
                if j["kind"] != "clip" or j["status"] not in ("queued", "running"):
                    continue
                if yt_id and (j.get("yt_id") == yt_id or ytdl.video_id(j.get("url") or "") == yt_id):
                    return ytdl._public(j)
                if qk and j.get("key") == qk:          # même demande texte (lien trouvé ou non)
                    return ytdl._public(j)
    except Exception:
        pass
    return None


def _clip_guess_path(dest_dir: Path, base: str) -> str:
    """Fichier tout juste téléchargé quand yt-dlp ne l'a pas dit (repli)."""
    try:
        if "%(" not in base:
            for ext in (".mp4", ".webm", ".mkv", ".m4v", ".mov"):
                f = dest_dir / f"{base}{ext}"
                if f.is_file():
                    return str(f)
        recent = [f for f in dest_dir.iterdir()
                  if f.suffix.lower() in VIDEO_EXT and time.time() - f.stat().st_mtime < 3600]
        if recent:
            return str(max(recent, key=lambda f: f.stat().st_mtime))
    except Exception:
        pass
    return ""


# ── Clips : téléchargement AUTOMATIQUE (file ytdl) ──────────────────────────────
# Une demande de clip (« Stromae - Alors on danse ») part tout de suite dans la file :
# recherche du clip OFFICIEL sur YouTube, téléchargement en qualité max, rangement
# dans VIDEO_ROOT/<artiste>/, puis la demande passe à « ajoutée ». En cas d'échec, la
# demande reste « en attente » avec la raison : l'admin peut l'ajouter à la main.
def _clip_in_library(query: str):
    """Clip déjà présent : tous les mots de la demande dans « artiste titre » d'un clip."""
    import ytdl
    qt = [t for t in ytdl.norm(query).split() if len(t) > 1 or not t.isascii()]
    if not qt:
        return None
    c = _conn()
    try:
        for r in c.execute("SELECT id, artist, title FROM videos").fetchall():
            hay = f" {ytdl.norm(r['artist'])} {ytdl.norm(r['title'])} "
            if all(f" {w} " in hay for w in qt):
                return dict(r)
    finally:
        c.close()
    return None


def _req_mark(rid, status, note):
    if not rid:
        return
    c = _conn()
    try:
        if status:
            c.execute("UPDATE mv_requests SET status=?, note=? WHERE id=?", (status, note, rid))
        else:
            c.execute("UPDATE mv_requests SET note=? WHERE id=?", (note, rid))
        c.commit()
    finally:
        c.close()


def _clip_job_have(job: dict, rid, have: dict) -> None:
    """Le clip est DÉJÀ là : rien à télécharger, la demande est close (« Déjà dans la
    bibliothèque ») et la tâche se termine sur cette phase (final_phase, cf. ytdl._loop)."""
    job.update(result=have["id"], exists=True, phase="déjà dans la bibliothèque",
               final_phase="déjà dans la bibliothèque")
    _req_mark(rid, "done", "Déjà dans la bibliothèque")


def _clip_download_identity(url: str, artist: str = "", title: str = "") -> tuple:
    """Identifier le clip AVANT de créer son dossier ; garder le nom déjà en bibliothèque."""
    import yt_dlp
    import ytdl
    try:
        with ytdl.YoutubeDL({**ytdl.base_opts(), "skip_download": True, "noplaylist": True,
                               "socket_timeout": 20, "retries": 1}) as ydl:
            info = ydl.extract_info(url, download=False) or {}
    except Exception:
        # Garder le secours de téléchargement existant si le dossier est déjà choisi.
        if artist and artist != "Divers":
            return artist, title
        info = {"title": title}
    guessed_artist, guessed_title = ytdl.split_artist_title("", {
        "title": info.get("title") or title, "channel": info.get("channel") or info.get("uploader") or ""})
    automatic = not artist or artist == "Divers"
    if automatic:
        names = info.get("artists") or []
        artist = info.get("artist") or (names[0] if names else "") or guessed_artist
        artist = _primary(artist).strip()
        key = _clip_akey(artist)
        if not any(ch.isalnum() for ch in key) or key in _CLIP_NO_ARTIST:
            raise RuntimeError("L'artiste n'a pas pu être identifié. Indique son nom puis réessaie.")
        c = _conn()
        try:
            rows = c.execute("SELECT DISTINCT COALESCE(NULLIF(primary_artist,''),artist) FROM videos "
                             "UNION ALL SELECT DISTINCT COALESCE(NULLIF(primary_artist,''),artist) FROM tracks")
            artist = next((r[0] for r in rows if r[0] and _clip_akey(r[0]) == key), artist)
        finally:
            c.close()
    if automatic or not title:
        title = info.get("track") or guessed_title or title or info.get("title") or "Clip"
    return artist, title


def _clip_job(job: dict):
    """Tâche « clip » de la file ytdl : lien donné par l'admin, OU demande « Artiste -
    Titre » → recherche du clip officiel → téléchargement → demande marquée ajoutée.
    ANTI-DOUBLON : jamais de téléchargement si le clip est déjà là (même lien YouTube, ou
    même artiste + titre) — vérifié avant la recherche ET juste avant de télécharger
    (sauf `force`, téléchargement imposé par l'admin)."""
    import ytdl
    rid = job.get("req_id")
    q = (job.get("query") or "").strip()
    url = (job.get("url") or "").strip()
    artist = (job.get("artist") or "").strip()
    title = (job.get("clip_title") or "").strip()
    force = bool(job.get("force"))
    try:
        if not url:
            have = None if force else _clip_lookup(query=q)
            if have:
                _clip_job_have(job, rid, have)
                return
            job["phase"] = "recherche du clip officiel"
            picked = ytdl.pick_clip(ytdl.search(f"{q} official music video", 10), q) \
                or ytdl.pick_clip(ytdl.search(q, 10), q)
            if not picked:
                raise RuntimeError("aucun clip officiel trouvé sur YouTube")
            url = picked["url"]
            a, t = ytdl.split_artist_title(q, picked)
            artist, title = (a if not artist or artist == "Divers" else artist), title or t
            job.update(url=url, yt_id=ytdl.video_id(url), channel=picked.get("channel") or "",
                       title=f"{artist} - {title}")
        elif not ytdl.is_youtube_url(url):
            raise RuntimeError("lien YouTube invalide")
        if not artist or artist == "Divers" or not title:
            job["phase"] = "identification de l'artiste et classement"
            artist, title = _clip_download_identity(url, artist, title)
            job.update(artist=artist, clip_title=title, title=f"{artist} - {title}")
        if not force:
            # le clip choisi (ou le lien donné) est-il déjà là, éventuellement sous un autre nom ?
            have = _clip_lookup(url=url, artist=(artist if artist != "Divers" else ""), title=title)
            if have:
                _clip_job_have(job, rid, have)
                return
        _download_clip(url, artist or "Divers", title, int(job.get("max_h") or 0), job=job)
        q_txt = f" · {job['quality']}" if job.get("quality") else ""
        _req_mark(rid, "done", f"Ajouté automatiquement{q_txt}")
    except Exception as exc:
        _req_mark(rid, None, f"Recherche automatique : {exc}"[:200])
        raise


def _enqueue_pending_requests():
    """Au démarrage : les demandes de clip encore en attente (jamais tentées) partent
    dans la file — 20 au plus, les plus récentes d'abord."""
    import ytdl
    try:
        c = _conn()
        rows = c.execute("""SELECT id, query, username FROM mv_requests
                            WHERE status='pending' AND COALESCE(note,'')=''
                            ORDER BY created_at DESC LIMIT 20""").fetchall()
        # Demandes nées d'une SUGGESTION de clip (C-S1) : on retrouve leur lien YouTube
        # (« Artiste - Titre » = la suggestion) → même clip, sans nouvelle recherche.
        sug = {}
        try:
            for s in c.execute("SELECT artist, title, yt_id FROM clip_suggest WHERE yt_id IS NOT NULL AND yt_id!=''"):
                sug.setdefault(f"{s['artist']} - {s['title']}", (s["yt_id"], s["artist"], s["title"]))
        except sqlite3.OperationalError:
            pass
        c.close()
        for r in rows:
            try:
                hit = sug.get(r["query"] or "")
                if hit:
                    ytdl.submit("clip", user=r["username"] or "", url=f"https://www.youtube.com/watch?v={hit[0]}",
                                yt_id=hit[0], query=r["query"], artist=hit[1], clip_title=hit[2], req_id=r["id"],
                                title=r["query"])
                else:
                    ytdl.submit("clip", user=r["username"] or "", query=r["query"], req_id=r["id"])
            except Exception:
                pass
        if rows:
            print(f"[music] {len(rows)} demande(s) de clip en file de telechargement", flush=True)
    except Exception as exc:
        print(f"[music] demandes de clip : {ascii(str(exc))[:160]}", flush=True)


try:
    import ytdl as _ytdl_mod
    _ytdl_mod.register("clip", _clip_job)
except Exception as _e:
    print(f"[music] file ytdl indisponible : {_e}")


def _lyrics_alignment_candidates(cursor=""):
    """Read one bounded inventory page or one pending track, without mutations."""
    focused = cursor.get('track_id') if isinstance(cursor, dict) else None
    if focused is not None and (not isinstance(focused, str) or not 0 < len(focused) <= 200):
        return {"cursor": "", "done": True, "total": 0, "scanned": 0, "candidates": [], "observed": []}
    if not MUSIC_DB.is_file():
        return {"cursor": cursor, "done": True, "total": 0, "candidates": [], "observed": []}
    with sqlite3.connect(MUSIC_DB.as_uri() + "?mode=ro", uri=True, timeout=5) as connection:
        connection.row_factory = sqlite3.Row
        if focused is not None:
            rows = connection.execute(
                "SELECT id,path,title,primary_artist,artist,album,duration FROM tracks WHERE id=? LIMIT 1",
                (focused,)).fetchall()
        else:
            rows = connection.execute(
                "SELECT id,path,title,primary_artist,artist,album,duration FROM tracks "
                "WHERE id>? ORDER BY id LIMIT 24", (str(cursor),)).fetchall()
        total = connection.execute("SELECT COUNT(*) FROM tracks").fetchone()[0]
    candidates, observed = [], []
    for row in rows:
        track = dict(row)
        try:
            available = Path(track['path']).is_file()
        except (OSError, ValueError, TypeError):
            available = False
        if not available:
            observed.append({'id': track['id'], 'state': 'unsupported'})
            continue
        local = read_sidecar_lyrics(track['path'])
        if local and _lyrics_alignment.completion(local)['complete']:
            observed.append({'id': track['id'], 'state': 'completed', 'source': 'original'})
            continue
        if local and local.get('synced') and (local.get('source') == 'sidecar_ttml' or local.get('sync_level') == 'word'):
            candidates.append({'track': track, 'media': track['path'], 'lyrics': local})
            continue
        rich = _lyrics_catalog.get_cached(track)
        if rich is not None:
            if _lyrics_alignment.completion(rich)['complete']:
                observed.append({'id': track['id'], 'state': 'completed', 'source': 'community'})
            elif rich.get('synced'):
                candidates.append({'track': track, 'media': track['path'], 'lyrics': rich})
            else:
                observed.append({'id': track['id'], 'state': 'partial', 'source': 'community'})
            continue
        if not local or not local.get('synced') or local.get('sync_level') != 'line':
            observed.append({'id': track['id'], 'state': 'partial' if local and local.get('sync_level') == 'word' else 'needs_lyrics', 'source': 'original'})
            continue
        if local.get('source') not in ('sidecar_lrc', 'lrc'):
            observed.append({'id': track['id'], 'state': 'partial', 'source': 'original'})
            continue
        candidates.append({'track': track, 'media': track['path'], 'lyrics': local})
    return {"cursor": str(rows[-1]['id']) if rows else str(focused or cursor),
            "done": len(rows) < 24, "total": total, "scanned": len(rows), "candidates": candidates, "observed": observed}


def start_lyrics_alignment(busy=None):
    """Started by server.py after bootstrap, independently of any Codex session."""
    from app.core import music_lyrics_auto
    music_lyrics_auto.start(root=_BASE,busy=busy)
    return _lyrics_alignment.start(root=_BASE, busy=busy,
                                    candidate_provider=_lyrics_alignment_candidates)


def start_music_vinyl_metadata():
    """Éditions et scans physiques : sous-processus, priorité basse, pause en lecture."""
    from media_work import playback_active
    return _vinyl_metadata.start(root=_BASE, music_db=MUSIC_DB,
                                 busy=lambda: bool(_scan["running"]) or playback_active())


def prefetch_music():
    """Scan en arrière-plan au démarrage (non bloquant) + fondation reco v3
    (consolidation bucket/lang/era puis préchauffage du graphe d'artistes similaires)
    + fil des suggestions de clips (clipsuggest.py : attend ~90 s, puis ne travaille que
    dans le VRAI serveur, quand la file de téléchargement ytdl a démarré)."""
    def scan_and_notify():
        try:
            _scan_library(force=False)
        finally:
            _lyrics_alignment.notify_library_changed()
    threading.Thread(target=scan_and_notify, daemon=True).start()
    threading.Thread(target=_reco_prefetch, daemon=True).start()
    try:
        import clipsuggest
        clipsuggest.start()
    except Exception as exc:
        print(f"[music] suggestions de clips : {ascii(str(exc))[:160]}", flush=True)
