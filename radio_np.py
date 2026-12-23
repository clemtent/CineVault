# -*- coding: utf-8 -*-
"""« Ce qui joue » pour les radios dont l'ICY est vide ou inutile (complément de radio.py).

radio.py garde ses sources (Triton/StreamTheWorld, Radio France livemeta, ICY). Ici, chaque
fournisseur interroge UNIQUEMENT un point d'accès public, sans clé ni compte : celui qu'utilise
le lecteur officiel de la station (JSON/XML), ou les métadonnées du flux lui-même (ID3 dans le
HLS). User-Agent honnête, délai 8 s, cache mémoire 15 s par fournisseur (les grilles
d'émissions, qui changent peu, sont gardées plus longtemps), aucune rafale.

API
    PROVIDERS : dict  station_id (ids de radio.CURATED) -> fonction(station_dict=None)
    La fonction renvoie None en cas d'échec (jamais d'exception), sinon :
        {"artist", "title", "artwork", "start", "duration", "program",
         "history": [{"artist", "title", "artwork", "start", "duration"}, ...],
         + selon la source : "end", "program_art", "program_start", "program_end", "source"}
    - start / end / program_* en secondes epoch (0 ou absent = inconnu), duration en secondes ;
    - title vide = pas de chanson en ce moment (pub, parole, émission parlée) : "program"
      peut rester rempli (radios parlées : c'est la seule info) ;
    - history : récent en tête, SANS le titre en cours. Quand la source ne publie pas
      d'historique, ce sont les titres OBSERVÉS par ce module (liste qui se remplit au fil
      des interrogations ; start = instant où le changement a été vu, donc précis à
      l'intervalle d'interrogation près ; 0 pour le tout premier titre vu).

Sources (vérifiées en direct le 30 sept. 2026) :
    NRJ ............ www.nrj.fr/onair.json (lecteur officiel ; id 158 = antenne nationale)
    RTL/RTL2/Fun ... ID3 des segments HLS du lecteur officiel (TIT2/TPE1/TCON + pochette)
                     + émission : /ws/live/live
    Europe 2 / RFM . /cetait-quoi-ce-titre/history (horodatage + durée + historique)
    Europe 1 ....... /service/broadcast/current (émission)
    Nova ........... www.nova.fr/radios-data/www.nova.fr/all.json
    OUI FM/Latina/Voltage/Radio FG  /api/TitleDiffusions (plateforme « Les Indés Radios »)
    Jazz Radio / M Radio   POST /lite/update_onair
    TSF Jazz ....... POST /player/qect (début + durée)
    Radio Meuh ..... /storage/curtrack.json
    Radio Classique  direct-metadata/current.json (CloudFront du site) + « En ce moment »
    Radio-Canada ... GraphQL « liveSchedules » du lecteur OHdio (émission seulement)
    CBC ............ www.cbc.ca/graphql linearScheduleOnNow (émission seulement)
    Radio X ........ api.radiox.com/currently-onair (émission)
    CKUT ........... ckut.ca/currentliveshows.php (émission + morceau saisi par l'animateur)
    CISM ........... admin.cism893.ca/api/v1/live (émission)
    98.5 ........... api.cogecolive.com/shows/queue (émission)
    CJAD, TSN 690, CFRA, Newstalk 1010, TSN 1050 : contenu « on air » iHeart/Bell (émission)
    Z95.3 .......... SoCast /api/v1/music/broadcastHistory
    KEXP ........... api.kexp.org/v2/plays + /shows
    WXPN ........... origin.xpn.org/utils/playlist/json/AAAA-MM-JJ.json
    WWOZ ........... www.wwoz.org/api/playlists/10 + /api/schedule/episode/one/at/<ts>
    KQED ........... media-api.kqed.org/radio-schedules/AAAA-MM-JJ (émission)
    WBEZ ........... grille intégrée à www.wbez.org/schedule (émission)
"""
from __future__ import annotations

import calendar
import copy
import html
import json
import re
import threading
import time
import unicodedata
from datetime import datetime, timedelta, timezone

import requests

try:
    from zoneinfo import ZoneInfo
except Exception:                                   # pragma: no cover
    ZoneInfo = None

__all__ = ["PROVIDERS"]

UA = "CineVault/2.46 (radio familiale privee; titre en cours)"
TIMEOUT = 8
TTL = 15                                            # cache par fournisseur (secondes)
MAX_AGE = 540                                       # titre sans durée : « en cours » 9 min au plus


# ── utilitaires ─────────────────────────────────────────────────────────────────
def _log(msg) -> None:
    print("[radio_np] " + ascii(str(msg))[1:-1][:300], flush=True)   # console cp1252 : ASCII


_err_seen: dict = {}


def _fail(key: str, exc: Exception) -> None:
    """Journalise un échec, au plus une fois toutes les 10 min par source (pas de spam)."""
    now = time.time()
    if now - _err_seen.get(key, 0) > 600:
        _err_seen[key] = now
        _log(f"{key}: {type(exc).__name__}: {exc}")


_tls = threading.local()


def _session() -> requests.Session:
    s = getattr(_tls, "s", None)
    if s is None:
        s = requests.Session()
        s.headers.update({"User-Agent": UA, "Accept": "application/json, text/plain, */*"})
        _tls.s = s
    return s


def _check(r: requests.Response) -> requests.Response:
    if r.status_code >= 400:
        body = re.sub(r"\s+", " ", r.text[:160]) if "html" not in (r.headers.get("content-type") or "") else ""
        raise requests.HTTPError(f"HTTP {r.status_code} {r.url.split('?')[0]} {body}".strip(), response=r)
    return r


def _get(url: str, params=None, **kw) -> requests.Response:
    return _check(_session().get(url, params=params, timeout=kw.pop("timeout", TIMEOUT), **kw))


def _get_json(url: str, params=None, **kw):
    return _get(url, params=params, **kw).json()


def _post_json(url: str, **kw):
    return _check(_session().post(url, timeout=kw.pop("timeout", TIMEOUT), **kw)).json()


_cache: dict = {}
_cache_locks: dict = {}
_cache_glock = threading.Lock()
FAIL_TTL = 30                                        # un échec n'est gardé que 30 s


def _cached(key: str, ttl: float, fn):
    """fn() gardé `ttl` s (un seul appel à la fois par clé). Un échec (None) est gardé aussi,
    mais 30 s au plus : on ne martèle pas une source en panne, sans rester aveugle 5 min."""
    def valid(h):
        return h is not None and time.time() - h[0] < (ttl if h[1] is not None else min(ttl, FAIL_TTL))
    hit = _cache.get(key)
    if valid(hit):
        return hit[1]
    with _cache_glock:
        lock = _cache_locks.setdefault(key, threading.Lock())
    with lock:
        hit = _cache.get(key)
        if valid(hit):
            return hit[1]
        try:
            val = fn()
        except Exception as exc:
            _fail(key, exc)
            val = None
        if len(_cache) > 600:
            for k in sorted(_cache, key=lambda k: _cache[k][0])[:300]:
                _cache.pop(k, None)
        _cache[key] = (time.time(), val)
        return val


def _cache_age(key: str) -> float:
    hit = _cache.get(key)
    return time.time() - hit[0] if hit else 0.0


def _drop(key: str) -> None:
    _cache.pop(key, None)


def _txt(v) -> str:
    """Texte propre : entités HTML décodées, balises retirées, espaces normalisés, et
    UTF-8 lu en cp1252 réparé (« â€“ » -> « – », vu chez Europe 2)."""
    if v is None:
        return ""
    s = html.unescape(str(v))
    if "\u00e2\u20ac" in s or "\u00c3" in s:
        try:
            s = s.encode("cp1252").decode("utf-8")
        except (UnicodeEncodeError, UnicodeDecodeError):
            pass
    s = re.sub(r"<[^>]+>", " ", s)
    return re.sub(r"\s+", " ", s).strip()


def _norm(s) -> str:
    s = unicodedata.normalize("NFKD", str(s or "")).casefold()
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def _url(v) -> str:
    v = str(v or "").strip()
    return v if v.startswith(("http://", "https://")) else ""


def _hms(v) -> int:
    """« 00:03:41 » / « 03:26 » -> secondes."""
    try:
        parts = [int(float(x)) for x in str(v or "").strip().split(":") if x != ""]
    except ValueError:
        return 0
    total = 0
    for p in parts[-3:]:
        total = total * 60 + p
    return total


def _iso(v) -> float:
    """Horodatage ISO 8601 AVEC fuseau (Z, +01:00, -0500) -> epoch ; 0 si illisible."""
    if not v:
        return 0.0
    try:
        dt = datetime.fromisoformat(str(v).strip())
    except ValueError:
        return 0.0
    if dt.tzinfo is None:
        return 0.0                                   # heure locale sans fuseau : voir _local_str
    return dt.timestamp()


# ── fuseaux horaires (zoneinfo, sinon règles d'heure d'été codées en dur) ─────────
_STD = {"Europe/Paris": 3600, "America/Toronto": -18000, "America/Montreal": -18000,
        "America/New_York": -18000, "America/Chicago": -21600, "America/Los_Angeles": -28800,
        "America/Vancouver": -28800}


def _nth_sunday(y: int, m: int, n: int) -> int:
    """Jour du n-ième dimanche du mois (n = -1 : le dernier)."""
    if n > 0:
        first = datetime(y, m, 1).weekday()           # lundi = 0 ... dimanche = 6
        return 1 + (6 - first) % 7 + 7 * (n - 1)
    last = calendar.monthrange(y, m)[1]
    return last - (datetime(y, m, last).weekday() + 1) % 7


def _fallback_offset(name: str, ts: float) -> int:
    std = _STD.get(name, 0)
    if name not in _STD:
        return 0
    y = datetime.fromtimestamp(ts, timezone.utc).year
    if name == "Europe/Paris":                          # dernier dim. de mars / d'octobre, 01:00 UTC
        a = calendar.timegm((y, 3, _nth_sunday(y, 3, -1), 1, 0, 0))
        b = calendar.timegm((y, 10, _nth_sunday(y, 10, -1), 1, 0, 0))
    else:                                               # Amérique du Nord : 2e dim. de mars / 1er dim. de nov., 2 h locale
        a = calendar.timegm((y, 3, _nth_sunday(y, 3, 2), 2, 0, 0)) - std
        b = calendar.timegm((y, 11, _nth_sunday(y, 11, 1), 2, 0, 0)) - (std + 3600)
    return std + 3600 if a <= ts < b else std


def _offset(name: str, ts: float) -> int:
    if ZoneInfo is not None:
        try:
            return int(datetime.fromtimestamp(ts, ZoneInfo(name)).utcoffset().total_seconds())
        except Exception:
            pass
    return _fallback_offset(name, ts)


def _local_now(name: str) -> datetime:
    ts = time.time()
    return datetime.fromtimestamp(ts + _offset(name, ts), timezone.utc).replace(tzinfo=None)


def _local_epoch(dt: datetime, name: str) -> float:
    """Date/heure LOCALE naïve (fuseau `name`) -> epoch."""
    guess = calendar.timegm(dt.timetuple()) + dt.microsecond / 1e6
    return guess - _offset(name, guess - _offset(name, guess))


def _local_str(v, name: str) -> float:
    """« 2026-09-30 04:11:25 » (heure locale) -> epoch ; 0 si illisible."""
    try:
        dt = datetime.strptime(str(v or "").strip()[:19].replace("T", " "), "%Y-%m-%d %H:%M:%S")
    except ValueError:
        return 0.0
    return _local_epoch(dt, name)


def _clock(v) -> int | None:
    """« 06:00:00 », « 6:00 », « 5:00:00 AM », « 7am », « 10:30pm » -> secondes depuis minuit."""
    s = str(v or "").strip().lower().replace(".", "")
    m = re.match(r"^(\d{1,2})(?::(\d{2}))?(?::(\d{2}))?\s*(am|pm)?$", s)
    if not m:
        return None
    h, mi, se = int(m.group(1)), int(m.group(2) or 0), int(m.group(3) or 0)
    if m.group(4):
        h = h % 12 + (12 if m.group(4) == "pm" else 0)
    if h > 24 or mi > 59 or se > 59:
        return None
    return h * 3600 + mi * 60 + se


def _day_span(start, end, name: str) -> tuple:
    """Créneau horaire du jour (heures locales) -> (début, fin) epoch encadrant maintenant."""
    a, z = _clock(start), _clock(end)
    if a is None or z is None:
        return 0.0, 0.0
    today = _local_now(name).replace(hour=0, minute=0, second=0, microsecond=0)
    t0 = _local_epoch(today, name)
    sa, sz = t0 + a, t0 + z
    if z <= a:                                          # passe minuit
        if time.time() >= sa:
            sz += 86400
        else:
            sa -= 86400
    return sa, sz


# ── résultat commun ──────────────────────────────────────────────────────────────
def _track(artist="", title="", artwork="", start=0.0, duration=0, end=0.0) -> dict:
    t = {"artist": _txt(artist), "title": _txt(title), "artwork": _url(artwork),
         "start": round(float(start or 0), 1), "duration": max(0, int(duration or 0))}
    if end:
        t["end"] = round(float(end), 1)
    return t


def _fresh(start: float, duration: int = 0, grace: int = 90, max_age: int = MAX_AGE) -> bool:
    """Un titre commencé à `start` joue-t-il encore ? (sans date : on le croit)"""
    if not start:
        return True
    now = time.time()
    if duration:
        return now <= start + duration + grace
    return now - start <= max_age


def _fill_durations(tracks: list) -> None:
    """Liste récent-en-tête : durée d'un titre = écart avec le suivant (si plausible)."""
    for newer, older in zip(tracks, tracks[1:]):
        if not older.get("duration") and newer.get("start") and older.get("start"):
            d = int(newer["start"] - older["start"])
            if 30 <= d <= 1200:
                older["duration"] = d


def _result(cur, program="", history=None, source="", **extra) -> dict:
    cur = cur or {}
    res = {"artist": cur.get("artist", ""), "title": cur.get("title", ""), "artwork": cur.get("artwork", ""),
           "start": cur.get("start", 0.0) if cur.get("title") else 0.0,
           "duration": cur.get("duration", 0) if cur.get("title") else 0,
           "program": _txt(program), "history": [h for h in (history or []) if h.get("title")][:15],
           "source": source}
    if cur.get("title") and cur.get("end"):
        res["end"] = cur["end"]
    for k, v in extra.items():
        if v:
            res[k] = round(v, 1) if isinstance(v, float) else v
    return res


def _program(title, hosts="") -> str:
    title, hosts = _txt(title), _txt(hosts)
    if hosts and _norm(hosts) not in _norm(title):
        return f"{title} - {hosts}" if title else hosts
    return title


# ── historique OBSERVÉ (sources qui ne publient que le titre en cours) ────────────
_obs: dict = {}
_obs_poll: dict = {}                                        # sid -> dernière interrogation réussie
_obs_lock = threading.Lock()


def _tkey(t: dict) -> tuple:
    return _norm(t.get("artist")), _norm(t.get("title"))


def _close(e: dict, now: float, watched: bool = True) -> None:
    """Titre terminé : durée = fin annoncée (ou instant du changement vu si on suivait)."""
    e["_live"] = False
    if not e.get("duration") and e.get("start") and (e.get("end") or watched):
        d = int(min(now, e.get("end") or now) - e["start"])
        if 20 <= d <= 3 * 3600:
            e["duration"] = d


def _observe(sid: str, cur: dict | None, known: bool = True) -> list:
    """Mémorise le titre en cours (complète cur["start"] si le changement a été vu) et renvoie
    les titres précédents observés, récent en tête. known=False : source muette ce coup-ci,
    on ne conclut rien."""
    now = time.time()
    with _obs_lock:
        h = _obs.setdefault(sid, [])
        last = _obs_poll.get(sid, 0)
        watched = now - last < 180                                  # on suivait la station : changement daté
        if known:
            _obs_poll[sid] = now
        if known and cur and cur.get("title"):
            if h and h[0].get("_live") and _tkey(h[0]) == _tkey(cur):
                top = h[0]
                for f in ("artwork", "start", "duration", "end"):
                    if cur.get(f) and not top.get(f):
                        top[f] = cur[f]
                top["_seen"] = now
            else:
                prev = h[0] if h else None
                if prev is not None and prev.get("_live"):
                    _close(prev, now, watched)
                e = {k: cur[k] for k in ("artist", "title", "artwork", "start", "duration", "end") if cur.get(k)}
                pe = (prev or {}).get("end") or 0
                if not e.get("start") and pe and last and last - 30 <= pe <= now + 5:
                    e["start"] = round(pe, 1)                        # fin annoncée du précédent = début exact
                elif not e.get("start") and watched:
                    e["start"] = round(now, 1)
                e["_live"], e["_seen"] = True, now
                h.insert(0, e)
                del h[25:]
            if not cur.get("start") and h[0].get("start"):
                cur["start"] = h[0]["start"]
        elif known and h and h[0].get("_live"):
            _close(h[0], now, watched)
        return [{"artist": e.get("artist", ""), "title": e.get("title", ""), "artwork": e.get("artwork", ""),
                 "start": e.get("start", 0.0), "duration": e.get("duration", 0)}
                for e in h if not e.get("_live")][:15]


# ── NRJ : onair.json du lecteur officiel ─────────────────────────────────────────
# (Chérie FM, Nostalgie, Rire & Chansons : leur onair.json est derrière un défi Cloudflare
#  et l'ICY ne porte que des identifiants internes -> non couverts.)
_NRJ_ONAIR = "https://www.nrj.fr/onair.json"
_NRJ = {"fr-nrj": "158"}


def _nrj(sid: str, st: dict):
    data = _cached("nrj:onair", TTL, lambda: _get_json(_NRJ_ONAIR))
    if not isinstance(data, list):
        return None
    wid = _NRJ[sid]
    radio = next((r for r in data if isinstance(r, dict) and str(r.get("id")) == wid), None)
    if radio is None:
        return None
    now, cur = time.time(), None
    for item in radio.get("playlist") or []:
        song = item.get("song") or {}
        end = float(item.get("end_timestamp") or 0)
        if end and end < now - 5:
            continue                                     # déjà terminé (liste en cache CDN 60 s)
        jingle = str(song.get("id") or "0") == "0" or "nrj" in (_norm(song.get("title")), _norm(song.get("artist")))
        if song.get("title") and not jingle:             # id 0 « NRJ / Hit Music Only ! » = habillage
            cur = _track(song.get("artist"), song.get("title"), song.get("img_url"), end=end)
        break
    hist = _observe(sid, cur)
    if cur and cur.get("start") and cur.get("end"):
        cur["duration"] = int(cur["end"] - cur["start"])
    return _result(cur, history=hist, source="nrj-onair")


# ── RTL, RTL2, Fun Radio : ID3 des segments HLS du lecteur officiel ──────────────
_M6 = {"fr-rtl": "https://www.rtl.fr", "fr-rtl2": "https://www.rtl2.fr", "fr-funradio": "https://www.funradio.fr"}
_m6_state: dict = {}


def _ss(b: bytes) -> int:                                # entier « synchsafe » ID3v2
    return (b[0] << 21) | (b[1] << 14) | (b[2] << 7) | b[3]


def _id3_text(data: bytes) -> str:
    if not data:
        return ""
    codec = {0: "latin-1", 1: "utf-16", 2: "utf-16-be", 3: "utf-8"}.get(data[0], "latin-1")
    return data[1:].decode(codec, "replace").replace("\x00", " ").strip()


def _id3_wxxx(data: bytes) -> tuple:
    if not data:
        return "", ""
    enc, body = data[0], data[1:]
    if enc in (1, 2):                                     # UTF-16 : description terminée par 00 00
        i = 0
        while i + 1 < len(body) and body[i:i + 2] != b"\x00\x00":
            i += 2
        desc = body[:i].decode("utf-16" if enc == 1 else "utf-16-be", "replace")
        url = body[i + 2:]
    else:
        i = body.find(b"\x00")
        desc = body[:i].decode("utf-8" if enc == 3 else "latin-1", "replace") if i >= 0 else ""
        url = body[i + 1:] if i >= 0 else body
    return desc.strip(), url.decode("latin-1", "replace").strip("\x00 ").strip()


def _id3_frames(tag: bytes) -> dict:
    ver, flags = tag[3], tag[5]
    pos, end = 10, len(tag)
    if flags & 0x40 and end >= 14:                        # en-tête étendu
        pos += _ss(tag[10:14]) if ver == 4 else 4 + int.from_bytes(tag[10:14], "big")
    out = {"art": {}}
    while pos + 10 <= end:
        fid = tag[pos:pos + 4]
        if not fid.strip(b"\x00") or not fid.isalnum():
            break
        size = _ss(tag[pos + 4:pos + 8]) if ver == 4 else int.from_bytes(tag[pos + 4:pos + 8], "big")
        data = tag[pos + 10:pos + 10 + size]
        name = fid.decode("latin-1")
        if name == "WXXX":
            d, u = _id3_wxxx(data)
            if u:
                out["art"][d] = u
        elif name[0] == "T" and name != "TXXX":
            out[name] = _id3_text(data)
        pos += 10 + size
    return out


def _find_id3(buf: bytes):
    """Premier tag ID3v2 complet de `buf` -> trames ; None si absent ou incomplet."""
    pos = 0
    while True:
        i = buf.find(b"ID3", pos)
        if i < 0 or i + 10 > len(buf):
            return None
        if buf[i + 3] in (3, 4) and buf[i + 4] == 0 and all(x < 0x80 for x in buf[i + 6:i + 10]):
            size = _ss(buf[i + 6:i + 10])
            if i + 10 + size > len(buf):
                return None                                # lire plus loin
            return _id3_frames(buf[i:i + 10 + size])
        pos = i + 3


def _ts_payloads(buf: bytes) -> dict:
    """Démultiplexage MPEG-TS minimal : charge utile concaténée par PID."""
    out: dict = {}
    i = buf.find(b"\x47")
    while 0 <= i and i + 188 <= len(buf):
        if buf[i] != 0x47:
            i = buf.find(b"\x47", i + 1)
            continue
        pid = ((buf[i + 1] & 0x1F) << 8) | buf[i + 2]
        afc = (buf[i + 3] >> 4) & 3
        off = i + 4 + (1 + buf[i + 4] if afc in (2, 3) else 0)
        if afc in (1, 3) and off < i + 188 and pid not in (0x0000, 0x1FFF):
            out.setdefault(pid, bytearray()).extend(buf[off:i + 188])
        i += 188
    return out


def _m6_live(site: str):
    return _cached("m6:live:" + site, 60, lambda: _get_json(site + "/ws/live/live"))


def _m6_sync(site: str) -> dict | None:
    """Playlist HLS (longue : ~2500 segments) lue au plus toutes les 20 min : on en garde le
    dernier segment et son heure (PROGRAM-DATE-TIME) pour prédire le numéro du segment courant."""
    live = _m6_live(site) or {}
    master = (live.get("audio") or {}).get("path")
    if not master:
        return None
    m = _get(master)
    variant = next((l.strip() for l in m.text.splitlines() if l.strip() and not l.startswith("#")), "")
    if not variant:
        return None
    variant = requests.compat.urljoin(m.url, variant)
    p = _get(variant)
    t, dur, name, end = None, 5.76, "", None
    for line in p.text.splitlines():
        line = line.strip()
        if line.startswith("#EXT-X-PROGRAM-DATE-TIME:"):
            t = _iso(line.split(":", 1)[1]) or None
        elif line.startswith("#EXTINF:"):
            try:
                dur = float(line.split(":", 1)[1].split(",")[0])
            except ValueError:
                pass
        elif line and not line.startswith("#"):
            name = line
            if t is not None:
                t += dur
                end = t
    mm = re.match(r"^(.*?)(\d+)(\.ts)$", name.split("?")[0])
    if not mm:
        return None
    return {"base": requests.compat.urljoin(p.url, mm.group(1)).split("?")[0], "suf": mm.group(3),
            "seq": int(mm.group(2)), "t": end or time.time(), "dur": dur or 5.76, "lag": 1,
            "synced": time.time()}


def _m6_tag(state: dict, seq: int):
    """Début du segment `seq` jusqu'au tag ID3 complet -> trames ; None si indisponible."""
    r = _session().get(f"{state['base']}{seq}{state['suf']}", stream=True, timeout=TIMEOUT)
    try:
        if r.status_code != 200:
            return None
        buf = b""
        for chunk in r.iter_content(8192):
            buf += chunk
            for data in _ts_payloads(buf).values():
                if b"ID3" in data:
                    tag = _find_id3(bytes(data))
                    if tag is not None:
                        return tag
            if len(buf) >= 98304:
                break
        return {"art": {}}                                  # segment lu, sans ID3
    finally:
        r.close()


def _m6_now(site: str):
    deadline = time.time() + 10                             # budget total : on ne bloque pas l'appelant
    st = _m6_state.get(site)
    if not st or time.time() - st["synced"] > 1200:
        st = _m6_sync(site)
        if not st:
            return None
        _m6_state[site] = st
    k = int((time.time() - st["t"]) // st["dur"])
    cand = st["seq"] + max(k, 0) - st["lag"]
    for back in range(3):                                   # un à trois segments derrière le direct
        if time.time() > deadline:
            return None
        tag = _m6_tag(st, cand - back)
        if tag is not None:
            if back:
                st["lag"] = min(st["lag"] + back, 4)
            return tag
    if time.time() > deadline:
        return None
    st = _m6_sync(site)                                     # désynchronisé : on relit la playlist
    if not st:
        return None
    _m6_state[site] = st
    return _m6_tag(st, st["seq"])


def _m6(sid: str, st: dict):
    site = _M6[sid]
    live = _m6_live(site) or {}
    tag = _cached("m6:tag:" + site, TTL, lambda: _m6_now(site))
    if tag is None and not live:
        return None
    cur = None                                     # sans TCON « song », l'ID3 porte l'émission (TIT2) et l'animateur (TPE1)
    if tag and tag.get("TIT2") and (tag.get("TCON") or "").strip().lower() == "song":
        arts = tag.get("art") or {}
        art = arts.get("artworkURL_600x600") or arts.get("artworkURL_400x400") or next(iter(arts.values()), "")
        if "/fallback/" in art:
            art = ""                                         # visuel générique de la station
        title = re.sub(r"\s*\*+\s*$", "", _txt(tag.get("TIT2")))                       # « FINIR PAR EN RIRE * »
        title = re.sub(r"(?i)^(?:pwr\s+)?son de la semaine\s*[:\-]?\s*", "", title)    # « PWR SON DE LA SEMAINE ... »
        cur = _track(tag.get("TPE1"), title or tag.get("TIT2"), art)
    hist = _observe(sid, cur, known=tag is not None)
    sched = live.get("schedule") or {}
    return _result(cur, program=_program(live.get("title"), live.get("hosts")), history=hist,
                   source="m6-hls-id3", program_art=_url(live.get("cover2x") or live.get("cover")),
                   program_start=float(sched.get("start") or 0) / 1000, program_end=float(sched.get("end") or 0) / 1000)


# ── Europe 2, RFM (Lagardère) : « C'était quoi ce titre » ; Europe 1 : émission ───
_LAG = {"fr-europe2": "https://www.europe2.fr", "fr-rfm": "https://www.rfm.fr"}


def _lagardere(sid: str, st: dict):
    """/cetait-quoi-ce-titre/history : titres horodatés + durée (le plus frais) ;
    /cache/titrage/1 : émission en cours, et « display_type: program » quand on parle à l'antenne
    (sert aussi de secours si history tombe ; ce fichier-là peut retarder d'un titre)."""
    site = _LAG[sid]
    d = _cached("lag:hist:" + site, TTL, lambda: _get_json(
        site + "/cetait-quoi-ce-titre/history",
        params={"idplayer": 1, "player_id": 1, "limit": 12, "ts": "", "date_diffusion": ""}))
    tit = _cached("lag:titrage:" + site, 30, lambda: _get_json(site + "/cache/titrage/1"))
    tit = tit if isinstance(tit, dict) else {}
    rows = d.get("nowplaying") if isinstance(d, dict) else None
    if not isinstance(rows, list):
        if not tit:
            return None
        rows = [dict(r, raw={"type": "song"}) for r in (tit.get("nowplaying") or []) + (tit.get("history") or [])]
    cur, hist, seen = None, [], set()
    for r in rows:
        raw = r.get("raw") or {}
        if (raw.get("type") or "song") != "song" or not r.get("title"):
            continue
        start = _iso(r.get("time") or raw.get("time")) or float(r.get("timestamp") or 0)
        t = _track(r.get("artist"), r.get("title"), r.get("imageUrl"), start, _hms(raw.get("duration")))
        key = (_tkey(t), int(t["start"]))
        if key in seen:
            continue
        seen.add(key)
        if r.get("status") == "playing" and cur is None and _fresh(t["start"], t["duration"]):
            cur = t
        else:
            hist.append(t)
    # titrage retarde de 30 à 60 s sur history au début d'un titre : il ne l'emporte que s'il annonce
    # encore l'émission bien après le début (titre coupé) ; la fin normale est vue par la durée.
    talk = tit.get("display_type") == "program" and float(tit.get("mtime") or 0) > (cur or {}).get("start", 0) + 150
    if cur and talk:                                          # l'antenne est repassée à l'émission
        hist.append(cur)
        cur = None
    hist.sort(key=lambda x: x["start"], reverse=True)
    prog = tit.get("program") if isinstance(tit.get("program"), dict) else {}
    title = re.sub(r"(?i)\s*[\u2013\u2014-]\s*\d{1,2}h\d{0,2}\s*-\s*\d{1,2}h\d{0,2}\s*$", "", _txt(prog.get("title")))
    return _result(cur, program=title, history=hist, source="lagardere-history",
                   program_art=_url(prog.get("image")), program_start=_iso(prog.get("starts_at")),
                   program_end=_iso(prog.get("ends_at")))


def _europe1(sid: str, st: dict):
    d = _cached("e1:current", TTL, lambda: _get_json("https://www.europe1.fr/service/broadcast/current"))
    if not isinstance(d, dict) or not d.get("title"):
        return None
    hosts = []
    for a in d.get("author") or []:
        hosts.append(_txt(a.get("name") or a.get("title") or a.get("label") if isinstance(a, dict) else a))
    a, z = _day_span(d.get("start_at"), d.get("end_at"), "Europe/Paris")
    return _result(None, program=_program(d.get("title"), ", ".join(h for h in hosts if h)),
                   source="europe1-broadcast", program_art=_url(d.get("image")), program_start=a, program_end=z)


# ── Radio Nova ───────────────────────────────────────────────────────────────────
def _nova(sid: str, st: dict):
    data = _cached("nova:all", TTL, lambda: _get_json("https://www.nova.fr/radios-data/www.nova.fr/all.json"))
    if not isinstance(data, list):
        return None
    radio = next((x for x in data if ((x or {}).get("radio") or {}).get("code") == "radio-nova"), None)
    if radio is None:
        return None
    ct = radio.get("currentTrack") or {}
    start, dur = _local_str(ct.get("diffusion_date"), "Europe/Paris"), _hms(ct.get("duration"))
    cur = None
    if ct.get("title") and _fresh(start, dur):
        cur = _track(ct.get("artist"), ct.get("title"), ct.get("image") or ct.get("media_url"), start, dur)
    show = radio.get("currentShow")
    program = ""
    if isinstance(show, dict):
        program = _program(show.get("title") or show.get("name"), show.get("host") or show.get("animateur"))
    elif isinstance(show, str):
        program = show
    return _result(cur, program=program, history=_observe(sid, cur), source="nova-radios-data")


# ── OUI FM, Latina, Voltage (plateforme « Les Indés Radios ») ────────────────────
_INDES = {"fr-ouifm": ("https://www.ouifm.fr", "2174546520932614531"),
          "fr-latina": ("https://www.latina.fr", "2174546520932614634"),
          "fr-voltage": ("https://www.voltage.fr", "2174546520932614870"),
          "fr-fg": ("https://www.radiofg.com", "2174546520932614607")}


def _indes(sid: str, st: dict):
    site, rid = _INDES[sid]

    def fetch():
        minute_ms = int(time.time() // 60 * 60 * 1000)        # comme le lecteur : arrondi à la minute
        return _get_json(site + "/api/TitleDiffusions", params={"size": 8, "radioStreamId": rid, "date": minute_ms})
    rows = _cached("indes:" + sid, TTL, fetch)
    if not isinstance(rows, list):
        return None
    tracks = []
    for r in rows:
        t = (r or {}).get("title") or {}
        art = (t.get("coverUrl") or "").replace("&width=200", "&width=400")
        tr = _track(t.get("artist"), t.get("title"), art, _iso(r.get("timestamp")))
        if tr["title"]:
            tracks.append(tr)
    tracks.sort(key=lambda x: x["start"], reverse=True)
    _fill_durations(tracks)
    cur = tracks[0] if tracks and _fresh(tracks[0]["start"]) else None
    return _result(cur, history=tracks[1:] if cur else tracks, source="indes-titlediffusions")


# ── Jazz Radio, M Radio (même plateforme : /lite/update_onair) ───────────────────
_EGAD = {"fr-jazzradio": ("https://www.jazzradio.fr", "JAZZ RADIO"), "fr-mradio": ("https://mradio.fr", "M RADIO")}


def _egad(sid: str, st: dict):
    site, brand = _EGAD[sid]
    d = _cached("egad:" + site, TTL, lambda: _post_json(site + "/lite/update_onair", json={"radio_ids": ["1"]}))
    info = (d or {}).get("1") if isinstance(d, dict) else None
    if not isinstance(info, dict):
        return None

    def song(a, t, c):
        if not t or _norm(a) == _norm(brand):               # habillage « JAZZ RADIO - JAZZ & SOUL »
            return None
        c = c or ""
        return _track(a, t, "" if c.endswith("/media/pochette.jpg") else c)
    cur = song(info.get("artist"), info.get("title"), info.get("cover"))
    observed = {_tkey(h): h for h in _observe(sid, cur)}
    hist = []
    for p in info.get("previous") or []:
        t = song(p.get("artist"), p.get("title"), p.get("cover"))
        if t:
            o = observed.get(_tkey(t))
            if o:                                              # heure vue par ce module, si on l'a
                t["start"], t["duration"] = o.get("start", 0.0), o.get("duration", 0)
            hist.append(t)
    return _result(cur, history=hist, source="egad-update-onair")


# ── TSF Jazz ─────────────────────────────────────────────────────────────────────
def _tsfjazz(sid: str, st: dict):
    d = _cached("tsf:qect", TTL, lambda: _post_json("https://www.tsfjazz.com/player/qect"))
    c = (d or {}).get("current") if isinstance(d, dict) else None
    if not isinstance(c, dict):
        return None
    start, dur = float(c.get("start_time") or 0), int(float(c.get("duration") or 0))
    cur = None
    if c.get("title") and _fresh(start, dur):
        cur = _track(c.get("artist"), c.get("title"), c.get("cover"), start, dur)
        if cur["artwork"] and not _cached("head:" + cur["artwork"], 86400, lambda: _head_ok(cur["artwork"])):
            cur["artwork"] = ""                                 # le lecteur officiel vérifie aussi (HEAD)
    return _result(cur, history=_observe(sid, cur), source="tsfjazz-qect")


def _head_ok(url: str) -> bool:
    r = _session().head(url, timeout=TIMEOUT, allow_redirects=True)
    return r.status_code == 200 and "image" in (r.headers.get("content-type") or "")


# ── Radio Meuh ───────────────────────────────────────────────────────────────────
def _meuh(sid: str, st: dict):
    d = _cached("meuh:cur", TTL, lambda: _get_json("https://www.radiomeuh.com/storage/curtrack.json"))
    row = d[0] if isinstance(d, list) and d else d
    if not isinstance(row, dict) or not row.get("titre"):
        return None
    start, secs = 0.0, _clock(row.get("time"))
    if secs is not None:
        today = _local_now("Europe/Paris").replace(hour=0, minute=0, second=0, microsecond=0)
        start = _local_epoch(today, "Europe/Paris") + secs
        if start > time.time() + 120:
            start -= 86400
    dur, left = 0, int(float(row.get("expire") or 0))
    if start and left > 0:                                    # « expire » = secondes restantes
        dur = int(time.time() - _cache_age("meuh:cur") - start + left)
        if not 30 <= dur <= 3600:
            dur = 0
    cur = _track(row.get("artist"), row.get("titre"), row.get("imgSrc"), start, dur)
    if not _fresh(cur["start"], cur["duration"], max_age=900):
        cur = None
    return _result(cur, history=_observe(sid, cur), source="radiomeuh-curtrack")


# ── Radio Classique : métadonnées du direct (compositeur / œuvre) + « En ce moment » ─
def _rclassique(sid: str, st: dict):
    d = _cached("rcl:cur", TTL, lambda: _get_json("https://d3gf3bsqck8svl.cloudfront.net/direct-metadata/current.json"))
    push = _cached("rcl:push", 120, lambda: _get("https://www.radioclassique.fr/grille-des-programmes/push/",
                                                  headers={"Accept": "text/html"}).text)
    if not isinstance(d, dict) and not push:
        return None
    cur = None
    if isinstance(d, dict):
        who = _txt(d.get("auteur")).rstrip(" :-\u2013")              # « Rachmaninov : »
        what = _txt(d.get("titre")).lstrip(" :-\u2013")              # « - Concerto pour piano n°1 ... »
        promo = not re.search(r"[^\W\d_]", who) or "radio classique" in _norm(what)   # « :-) » + message
        if what and not promo:
            cur = _track(who, what)
    program, art = "", ""
    if isinstance(push, str):
        block = push.split("En ce moment", 1)[-1]
        m = re.search(r"<strong>(.*?)</strong>", block, re.S)
        host = re.search(r"<em>(.*?)</em>", block, re.S)
        program = _program(m.group(1) if m else "", host.group(1) if host else "")
        bg = re.search(r"background-image:url\('([^']+)'\)", push)
        art = _url(bg.group(1)) if bg else ""
    return _result(cur, program=program, history=_observe(sid, cur, known=isinstance(d, dict)),
                   source="radioclassique-direct", program_art=art)


# ── Radio-Canada (OHdio) : grille en direct, émission seulement ──────────────────
# Identifiant de requête persistée du lecteur OHdio (empreinte publique de la requête,
# pas une clé) : s'il change après une mise à jour du site, le fournisseur renvoie None.
_RC_HASH = "82ee968b8282fc3281e07c49d737358d1fb2ca7fea32b9c523d74155a1998327"
_RC = {"ici-premiere-mtl": (8, 3), "ici-musique-mtl": (8, 4), "ici-classique": (8, 16), "ici-premiere-qc": (9, 3)}


def _rc_fetch(region: int):
    ext = json.dumps({"persistedQuery": {"version": 1, "sha256Hash": _RC_HASH}}, separators=(",", ":"))
    var = json.dumps({"params": {"regionId": region}}, separators=(",", ":"))
    # Serveur Apollo : sans en-tête content-type JSON, un GET est refusé (anti-CSRF des
    # navigateurs) ; c'est l'en-tête qu'envoie tout client Apollo, et que l'erreur demande.
    return _get_json("https://services.radio-canada.ca/bff/audio/graphql",
                     params={"opname": "liveSchedules", "extensions": ext, "variables": var},
                     headers={"Content-Type": "application/json"})


def _radiocanada(sid: str, st: dict):
    region, net = _RC[sid]
    d = _cached(f"rc:{region}", 300, lambda: _rc_fetch(region))
    schedules = ((((d or {}).get("data") or {}).get("liveSchedules") or {}).get("schedules")) or []
    sch = next((s for s in schedules if ((s or {}).get("broadcastingNetwork") or {}).get("id") == net), None)
    if not sch:
        return None
    now = time.time()
    for b in sch.get("broadcasts") or []:
        a, z = _iso(b.get("startTime")), _iso(b.get("endTime"))
        if a <= now < z:
            pic = ((b.get("picture") or {}).get("pattern") or "").replace("{width}", "600").replace("{ratio}", "1x1")
            return _result(None, program=_program(b.get("title"), b.get("hosts")), source="radio-canada-ohdio",
                           program_art=_url(pic), program_start=a, program_end=z)
    return _result(None, source="radio-canada-ohdio")


# ── CBC : GraphQL du lecteur CBC Listen, émission seulement ──────────────────────
# (CBC ne publie les titres musicaux qu'après diffusion, dans les « playlogs » par émission.)
_CBC = {"cbc-one-mtl": "CBC_R1_MTL", "cbc-one-to": "CBC_R1_TOR", "cbc-music": "CBC_R2_TOR",
        "cbc-music-pacific": "CBC_R2_VCR"}
_CBC_Q = '{ onNow: linearScheduleOnNow(callSign: "%s") { programTitle startTime endTime program { thumbnail } } }'


def _cbc(sid: str, st: dict):
    cs = _CBC[sid]
    key = "cbc:" + cs
    hit = _cache.get(key)
    if hit and isinstance(hit[1], dict):                      # émission terminée : on relit sans attendre
        on0 = ((hit[1].get("data") or {}).get("onNow")) or {}
        if on0.get("endTime") and time.time() * 1000 >= on0["endTime"]:
            _drop(key)
    d = _cached(key, 60, lambda: _post_json("https://www.cbc.ca/graphql", json={"query": _CBC_Q % cs},
                                            headers={"X-Cache-By-Country": "true"}))
    on = (((d or {}).get("data") or {}).get("onNow")) if isinstance(d, dict) else None
    if not isinstance(on, dict) or not on.get("programTitle"):
        return None
    return _result(None, program=on.get("programTitle"), source="cbc-graphql",
                   program_art=_url((on.get("program") or {}).get("thumbnail")),
                   program_start=float(on.get("startTime") or 0) / 1000, program_end=float(on.get("endTime") or 0) / 1000)


# ── Radio X 98.1 (Québec) ────────────────────────────────────────────────────────
def _radiox(sid: str, st: dict):
    d = _cached("radiox", 60, lambda: _get_json("https://api.radiox.com/currently-onair"))
    data = (d or {}).get("data") if isinstance(d, dict) else None
    if not isinstance(data, dict) or not data.get("title"):
        return None
    a, z = _day_span(data.get("start_time"), data.get("end_time"), "America/Toronto")
    return _result(None, program=_program(data.get("title"), data.get("description")), source="radiox-onair",
                   program_art=_url(data.get("image")), program_start=a, program_end=z)


# ── CKUT 90.3 (Montréal) ─────────────────────────────────────────────────────────
def _ckut(sid: str, st: dict):
    d = _cached("ckut", TTL, lambda: _get_json("https://ckut.ca/currentliveshows.php", params={"c": 1, "json": 1}))
    if not isinstance(d, dict):
        return None
    prog, seg, ep = d.get("program") or {}, d.get("segment") or {}, d.get("episode") or {}
    cur = None
    if seg.get("title_html") and not seg.get("set_break_flag") and ep.get("live_indicator_flag", True):
        cur = _track(seg.get("artist_html"), seg.get("title_html"), seg.get("image"))
    a, z = _day_span(prog.get("start_time_mmss"), prog.get("end_time_mmss"), "America/Toronto")
    return _result(cur, program=_txt(prog.get("title_html")), history=_observe(sid, cur), source="ckut-kenzo",
                   program_start=a, program_end=z)


# ── CISM 89.3 (Montréal) ─────────────────────────────────────────────────────────
def _cism(sid: str, st: dict):
    d = _cached("cism", 60, lambda: _get_json("https://admin.cism893.ca/api/v1/live"))
    data = (d or {}).get("data") if isinstance(d, dict) else None
    if not isinstance(data, dict) or not (data.get("current") or {}).get("title"):
        return None
    cur, nxt = data["current"], data.get("upcoming") or {}
    start = end = 0.0
    try:                                                          # « diff » = secondes depuis le début
        start = time.time() - _cache_age("cism") - float(cur.get("diff"))
        span = float(nxt.get("datetime")) - float(cur.get("datetime"))
        end = start + span if 0 < span <= 6 * 3600 else 0.0
    except (TypeError, ValueError):
        pass
    return _result(None, program=cur.get("title"), source="cism-live", program_start=start, program_end=end)


# ── 98.5 Montréal (Cogeco) ───────────────────────────────────────────────────────
_COGECO = {"985": 4}


def _cogeco(sid: str, st: dict):
    n = _COGECO[sid]

    def fetch():
        asked = _local_now("America/Toronto").strftime("%Y-%m-%d-%H-%M")
        return _get_json("https://api.cogecolive.com/shows/queue",
                         params={"stationId": n, "limit": 3, "with": "images,trueschedule", "timeAsked": asked})
    d = _cached(f"cogeco:{n}", 60, fetch)
    if not isinstance(d, dict) or not d.get("shows"):
        return None
    now_local = _local_now("America/Toronto").strftime("%Y-%m-%d %H:%M:%S")
    for s in d["shows"]:
        ts = s.get("trueschedule") or {}
        if str(ts.get("begin") or "") <= now_local <= str(ts.get("end") or ""):
            imgs = s.get("images") or {}
            art = (imgs.get("profile") or {}).get("ori") or (imgs.get("banner") or {}).get("ori")
            return _result(None, program=s.get("displayName") or s.get("name"), source="cogeco-queue",
                           program_art=_url(art), program_start=_local_str(ts.get("begin"), "America/Toronto"),
                           program_end=_local_str(ts.get("end"), "America/Toronto") + 1)
    return _result(None, source="cogeco-queue")


# ── Bell Media (iHeartRadio Canada) : émission en ondes des radios parlées ───────
_BELL = {"cjad": "cjad-am", "tsn690": "ckgm-am", "cfra": "cfra-am", "newstalk-1010": "cfrb-am", "tsn-1050": "chum-am"}
_BELL_URL = "https://www.cjad800.com/pf/api/v3/content/fetch/iheart-current-show-on-air-custom"


def _bell(sid: str, st: dict):
    slug = _BELL[sid]
    q = json.dumps({"stationSlug": slug}, separators=(",", ":"))
    d = _cached("bell:" + slug, 60, lambda: _get_json(_BELL_URL, params={"query": q, "_website": "cjad-800"}))
    find = ((((d or {}).get("data") or {}).get("sites") or {}).get("find")) if isinstance(d, dict) else None
    cur = ((find or {}).get("onAirSchedule") or {}).get("current") or {}
    if not cur.get("name"):
        return None
    a, z = float(cur.get("startMs") or 0) / 1000, float(cur.get("stopMs") or 0) / 1000
    if z and time.time() > z + 120:                                # grille en cache dépassée
        _drop("bell:" + slug)
    thumb = ((cur.get("destination") or {}).get("thumbnail") or {}).get("originalImage")
    return _result(None, program=cur.get("name"), source="iheart-bell-onair", program_art=_url(thumb),
                   program_start=a, program_end=z)


# ── Z95.3 (Vancouver) : SoCast ───────────────────────────────────────────────────
_SOCAST = {"z953": ("https://www.z953.ca", 740)}
_SOCAST_TALK = {"talk", "news", "weather", "traffic", "commercial", "z95 3", "z953"}


def _socast(sid: str, st: dict):
    site, player = _SOCAST[sid]
    d = _cached("socast:" + sid, TTL, lambda: _get_json(site + "/api/v1/music/broadcastHistory",
                                                         params={"day": 0, "playerID": player}))
    songs = (((d or {}).get("data") or {}).get("songs")) if isinstance(d, dict) else None
    if not isinstance(songs, list):
        return None
    tracks = []
    for s in songs[:16]:
        art = (s.get("image") or s.get("itunes_img") or "").replace("100x100bb", "600x600bb")
        t = _track(s.get("artist_name"), s.get("song_name"), art, float(s.get("last_played") or 0))
        if t["title"] and _norm(t["artist"]) not in _SOCAST_TALK:   # « TALK - TIME MACHINE » = chronique
            tracks.append(t)
    tracks.sort(key=lambda x: x["start"], reverse=True)
    _fill_durations(tracks)
    cur = tracks[0] if tracks and _fresh(tracks[0]["start"]) else None
    return _result(cur, history=tracks[1:] if cur else tracks, source="socast-history")


# ── KEXP (Seattle) ───────────────────────────────────────────────────────────────
def _kexp(sid: str, st: dict):
    d = _cached("kexp:plays", TTL, lambda: _get_json("https://api.kexp.org/v2/plays/",
                                                      params={"limit": 12, "ordering": "-airdate"}))
    plays = (d or {}).get("results") if isinstance(d, dict) else None
    if not isinstance(plays, list):
        return None
    tracks = []
    for p in plays:
        if p.get("play_type") == "trackplay" and p.get("song"):
            tracks.append(_track(p.get("artist"), p.get("song"), p.get("thumbnail_uri") or p.get("image_uri"),
                                 _iso(p.get("airdate"))))
    _fill_durations(tracks)
    live = bool(plays) and plays[0].get("play_type") == "trackplay"     # sinon : pause antenne (airbreak)
    cur = tracks[0] if live and tracks and _fresh(tracks[0]["start"], max_age=900) else None
    program, art = "", ""
    show_id = next((p.get("show") for p in plays if p.get("show")), None)
    if show_id:
        sh = _cached(f"kexp:show:{show_id}", 900, lambda: _get_json(f"https://api.kexp.org/v2/shows/{int(show_id)}/"))
        if isinstance(sh, dict):
            program = _program(sh.get("program_name"), ", ".join(sh.get("host_names") or []))
            art = _url(sh.get("image_uri"))
    return _result(cur, program=program, history=tracks[1:] if cur else tracks, source="kexp-api", program_art=art)


# ── WXPN (Philadelphie) : liste du jour publiée pour le lecteur du site ──────────
def _xpn_day(day: str):
    return _cached("xpn:" + day, TTL, lambda: _get_json(f"https://origin.xpn.org/utils/playlist/json/{day}.json"))


def _wxpn(sid: str, st: dict):
    today = _local_now("America/New_York")
    rows = _xpn_day(today.strftime("%Y-%m-%d"))
    if isinstance(rows, list) and len(rows) < 12:                     # peu après minuit : la veille aussi
        prev = _cached("xpn:prev:" + today.strftime("%Y-%m-%d"), 1800,
                       lambda: _get_json("https://origin.xpn.org/utils/playlist/json/"
                                         + (today - timedelta(days=1)).strftime("%Y-%m-%d") + ".json"))
        rows = rows + (prev if isinstance(prev, list) else [])
    if not isinstance(rows, list):
        return None
    tracks = []
    for r in rows[:16]:
        t = _track(r.get("artist"), r.get("song"), r.get("image"), _local_str(r.get("timeslice"), "America/New_York"))
        if t["title"]:
            tracks.append(t)
    tracks.sort(key=lambda x: x["start"], reverse=True)
    _fill_durations(tracks)
    cur = tracks[0] if tracks and _fresh(tracks[0]["start"]) else None
    return _result(cur, history=tracks[1:] if cur else tracks, source="xpn-playlist")


# ── WWOZ (La Nouvelle-Orléans) : Spinitron via l'API du site + grille ────────────
def _wwoz(sid: str, st: dict):
    rows = _cached("wwoz:pl", TTL, lambda: _get_json("https://www.wwoz.org/api/playlists/10"))
    if not isinstance(rows, list):
        return None
    now, tracks, seen = time.time(), [], set()
    for r in rows:
        if r.get("id") in seen or not (r.get("song") or r.get("SongName")):
            continue
        seen.add(r.get("id"))
        t = _track(r.get("artist") or r.get("ArtistName"), r.get("song") or r.get("SongName"), r.get("image"),
                   _iso(r.get("start")), int(r.get("duration") or 0), _iso(r.get("end")))
        if t["start"] and t["start"] > now - 6 * 3600:                 # la saisie de la nuit ne compte plus
            tracks.append(t)
    tracks.sort(key=lambda x: x["start"], reverse=True)
    cur = None
    if tracks and tracks[0]["start"] <= now + 60 and _fresh(tracks[0]["start"], tracks[0]["duration"], grace=60):
        cur = tracks[0]
    key = "wwoz:sched"
    hit = _cache.get(key)
    if hit and isinstance(hit[1], dict):
        fin = float(((hit[1].get("finish") or {}).get("timestamp")) or 0)
        if fin and now >= fin:
            _drop(key)
    ep = _cached(key, 900, lambda: _get_json(f"https://www.wwoz.org/api/schedule/episode/one/at/{int(time.time())}"))
    program, a, z = "", 0.0, 0.0
    if isinstance(ep, dict) and ep.get("title"):
        program = _program(ep.get("title"), (ep.get("showhost") or {}).get("name"))
        a = float((ep.get("start") or {}).get("timestamp") or 0)
        z = float((ep.get("finish") or {}).get("timestamp") or 0)
    return _result(cur, program=program, history=tracks[1:] if cur else tracks, source="wwoz-api",
                   program_start=a, program_end=z)


# ── KQED (San Francisco) : grille du jour, émission seulement ────────────────────
def _kqed_day(day: str):
    return _cached("kqed:" + day, 600, lambda: _get_json(f"https://media-api.kqed.org/radio-schedules/{day}"))


def _kqed(sid: str, st: dict):
    today = _local_now("America/Los_Angeles")
    now = time.time()
    items = []
    for day in (today - timedelta(days=1), today):
        d = _kqed_day(day.strftime("%Y-%m-%d"))
        items += ((((d or {}).get("data") or {}).get("attributes") or {}).get("schedule") or []) if isinstance(d, dict) else []
    items = sorted((i for i in items if i.get("startTime")), key=lambda i: i["startTime"])
    if not items:
        return None
    cur = None
    for i, it in enumerate(items):
        if it["startTime"] <= now:
            cur = (it, items[i + 1]["startTime"] if i + 1 < len(items) else (it.get("endTime") or 0))
    if not cur:
        return _result(None, source="kqed-schedule")
    it, end = cur
    return _result(None, program=it.get("programTitle"), source="kqed-schedule",
                   program_start=float(it["startTime"]), program_end=float(end or 0),
                   program_episode=_txt(it.get("episodeTitle")))


# ── WBEZ (Chicago) : grille hebdomadaire intégrée à la page /schedule ────────────
_WBEZ_DAY = re.compile(r'\{\s*"weekDay":\s*"(\w+)",\s*"startTime":\s*"([^"]+)",\s*"endTime":\s*"([^"]+)"\s*\}')


def _wbez_programs(raw: str) -> list:
    """Le JSON de la page n'est pas toujours valide (guillemets non échappés dans « content ») :
    json.loads d'abord, sinon lecture tolérante champ par champ."""
    try:
        progs = json.loads(raw)
        if isinstance(progs, list):
            return progs
    except ValueError:
        pass
    out = []
    marks = list(re.finditer(r'"programName":\s*"((?:[^"\\]|\\.)*)"', raw))
    for i, m in enumerate(marks):
        chunk = raw[m.start():marks[i + 1].start() if i + 1 < len(marks) else len(raw)]

        def field(name, c=chunk):
            f = re.search(r'"' + name + r'":\s*"((?:[^"\\]|\\.)*)"', c)
            return json.loads('"' + f.group(1) + '"') if f else ""
        out.append({"programName": json.loads('"' + m.group(1) + '"'), "streamUrl": field("streamUrl"),
                    "coverArtL": field("coverArtL"), "coverArtS": field("coverArtS"),
                    "weeklySchedule": [{"weekDay": a, "startTime": b, "endTime": c}
                                       for a, b, c in _WBEZ_DAY.findall(chunk)]})
    return out


def _wbez_fetch():
    page = _get("https://www.wbez.org/schedule", headers={"Accept": "text/html"}).text
    for m in re.finditer(r'data-schedule="([^"]+)"', page):
        progs = _wbez_programs(html.unescape(m.group(1)))
        if progs and any("/wbez" in (p.get("streamUrl") or "") for p in progs):
            return progs
    return None


def _wbez(sid: str, st: dict):
    progs = _cached("wbez:sched", 6 * 3600, _wbez_fetch)
    if not isinstance(progs, list):
        return None
    loc = _local_now("America/Chicago")
    day = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")[loc.weekday()]
    secs = loc.hour * 3600 + loc.minute * 60 + loc.second           # (pas strftime("%A") : dépend de la locale)
    midnight = _local_epoch(loc.replace(hour=0, minute=0, second=0, microsecond=0), "America/Chicago")
    for p in progs:
        for w in p.get("weeklySchedule") or []:
            a, z = _clock(w.get("startTime")), _clock(w.get("endTime"))
            if w.get("weekDay") == day and a is not None and z is not None and a <= secs <= z:
                return _result(None, program=p.get("programName"), source="wbez-schedule",
                               program_art=_url(p.get("coverArtL") or p.get("coverArtS")),
                               program_start=midnight + a, program_end=midnight + z + 1)
    return _result(None, source="wbez-schedule")


# ── table publique ───────────────────────────────────────────────────────────────
_res_cache: dict = {}


def _provider(sid: str, fn):
    def run(station: dict | None = None):
        hit = _res_cache.get(sid)
        if hit and time.time() - hit[0] < TTL:
            return copy.deepcopy(hit[1])
        try:
            res = fn(sid, station or {})
        except Exception as exc:                                     # jamais d'exception vers l'appelant
            _fail("provider:" + sid, exc)
            res = None
        _res_cache[sid] = (time.time(), res)
        return copy.deepcopy(res)
    run.__name__ = "now_playing_" + re.sub(r"[^0-9a-zA-Z]+", "_", sid)
    run.__doc__ = f"Titre en cours de {sid} via {fn.__name__.lstrip('_')} (None si indisponible)."
    return run


PROVIDERS: dict = {}
for _ids, _fn in ((_NRJ, _nrj), (_M6, _m6), (_LAG, _lagardere), ({"fr-europe1": 1}, _europe1),
                  ({"fr-nova": 1}, _nova), (_INDES, _indes), (_EGAD, _egad), ({"fr-tsfjazz": 1}, _tsfjazz),
                  ({"fr-meuh": 1}, _meuh), ({"fr-classique": 1}, _rclassique), (_RC, _radiocanada), (_CBC, _cbc), ({"radiox-qc": 1}, _radiox),
                  ({"ckut": 1}, _ckut), ({"cism": 1}, _cism), (_COGECO, _cogeco), (_BELL, _bell),
                  (_SOCAST, _socast), ({"us-kexp": 1}, _kexp), ({"us-wxpn": 1}, _wxpn), ({"us-wwoz": 1}, _wwoz),
                  ({"us-kqed": 1}, _kqed), ({"us-wbez": 1}, _wbez)):
    for _sid in _ids:
        PROVIDERS[_sid] = _provider(_sid, _fn)
del _ids, _fn, _sid


# ── essai en direct : python radio_np.py [station_id ...] [--watch SECONDES] ─────
if __name__ == "__main__":
    import sys

    args = sys.argv[1:]
    watch = 0
    if "--watch" in args:
        i = args.index("--watch")
        watch = int(args[i + 1]) if i + 1 < len(args) else 120
        del args[i:i + 2]
    ids = [a for a in args if a in PROVIDERS] or list(PROVIDERS)

    def age(t):
        return f"{int(time.time() - t)}s" if t else "?"

    while True:
        ok = 0
        print(time.strftime("=== %Y-%m-%d %H:%M:%S"), f"({len(ids)} stations)")
        for sid in ids:
            t0 = time.time()
            r = PROVIDERS[sid]({"id": sid})
            ms = int((time.time() - t0) * 1000)
            if r is None:
                print(f"{sid:18} ECHEC ({ms} ms)")
                continue
            ok += 1
            song = f"{r['artist']} - {r['title']}" if r["title"] else "(pas de titre en cours)"
            extra = f" | debut il y a {age(r['start'])}" if r["title"] else ""
            if r["title"] and r.get("duration"):
                extra += f", duree {r['duration']}s"
            prog = f" | emission: {r['program']}" if r.get("program") else ""
            print(ascii(f"{sid:18} {song}{extra}{prog} | hist {len(r['history'])} | {r['source']} ({ms} ms)")[1:-1])
            for h in r["history"][:2]:
                print(ascii(f"{'':20}avant: {h['artist']} - {h['title']} ({age(h['start'])})")[1:-1])
        print(f"--- {ok}/{len(ids)} sources OK")
        if not watch:
            break
        time.sleep(watch)
