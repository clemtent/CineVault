"""Physical film editions and the catalogue filters backed by their stream headers."""

import json
import re
import unicodedata
import uuid


TRACK_FILTERS = frozenset({"vfq", "french_subtitles", "dolby_vision", "surround", "4k_hdr"})
_LANG_CODES = {
    "fra": "fr", "fre": "fr", "eng": "en", "spa": "es", "deu": "de", "ger": "de",
    "ita": "it", "por": "pt", "jpn": "ja", "kor": "ko", "rus": "ru", "zho": "zh",
    "chi": "zh", "cmn": "zh", "yue": "cn", "ara": "ar", "hin": "hi", "tha": "th",
    "pol": "pl", "nld": "nl", "dut": "nl", "dan": "da", "swe": "sv", "fin": "fi",
    "tur": "tr", "ces": "cs", "cze": "cs", "ukr": "uk", "heb": "he", "vie": "vi",
    "hun": "hu", "nor": "no", "ron": "ro", "rum": "ro", "ell": "el", "gre": "el",
    "ind": "id", "cat": "ca", "tam": "ta", "tel": "te", "fas": "fa", "per": "fa",
}
_QUEBEC = re.compile(r"\b(?:vfq|quebec\w*|french canad\w*|canadian french|francais canad\w*|fr ca|fra ca|fre ca|fr qc)\b")
_FRENCH = re.compile(r"\b(?:french|francais|vfq|vff|vf)\b")
_PIN_PREFIX = "catalog_search:"
_MAX_PINS = 24


def _plain(text):
    ascii_text = unicodedata.normalize("NFKD", str(text or "")).encode("ascii", "ignore").decode()
    return " ".join(re.findall(r"[a-z0-9]+", ascii_text.lower()))


def _lang(value):
    code = _plain(value).split(" ", 1)[0]
    return _LANG_CODES.get(code, code) if code not in {"", "und"} else ""


def _french(track):
    return _lang(track.get("lang")) == "fr" or bool(_FRENCH.search(_plain(track.get("title"))))


def _quebec(track):
    lang, title = _plain(track.get("lang")), _plain(track.get("title"))
    return bool(_QUEBEC.search(lang) or _QUEBEC.search(title))


def summarize(probe, original_language):
    video = probe["video"]
    width, height = video["width"], video["height"]
    dv = bool(video.get("dv_profile") or video.get("dolby_vision"))
    hdr = "Dolby Vision" if dv else {"hdr10": "HDR (PQ)", "hlg": "HLG"}.get(video["hdr"], "")
    quality = (
        "4K" if width >= 3700 or height >= 2000 else
        "1440p" if width >= 2480 or height >= 1400 else
        "1080p" if width >= 1860 or height >= 1000 else
        "720p" if width >= 1240 or height >= 680 else "SD" if width or height else ""
    )
    original = _lang(original_language)
    audio = [
        {**track, "vfq": _quebec(track),
         "original": bool(original and (_lang(track.get("lang")) == original or
                                        (original == "fr" and _french(track))))}
        for track in probe["audio"]
    ]
    subtitles = [{**track, "french": _french(track)} for track in probe["subs"]]
    flags = {
        "vfq": any(track["vfq"] for track in audio),
        "french_subtitles": any(track["french"] for track in subtitles),
        "dolby_vision": dv,
        "surround": any(track["channels"] >= 6 and
                        (".1" in track.get("channel_layout", "") or "lfe" in track.get("channel_layout", ""))
                        for track in audio),
        "4k_hdr": quality == "4K" and bool(hdr),
    }
    return {"width": width, "height": height, "quality": quality, "codec": video["codec"],
            "hdr": hdr, "audio": audio, "subtitles": subtitles, "flags": flags}


def cached_probe(conn, path, signature):
    row = conn.execute(
        "SELECT streams FROM movie_stream_metadata WHERE file_path=? AND size=? AND mtime_ns=?",
        (path, *signature),
    ).fetchone()
    if row:
        return json.loads(row[0])
    return None


def store_probe(conn, path, signature, probe):
    streams = {key: probe[key] for key in ("video", "audio", "subs")}
    with conn:
        conn.execute(
            "INSERT INTO movie_stream_metadata(file_path,size,mtime_ns,streams) VALUES(?,?,?,?) "
            "ON CONFLICT(file_path) DO UPDATE SET size=excluded.size,mtime_ns=excluded.mtime_ns,"
            "streams=excluded.streams",
            (path, *signature, json.dumps(streams, ensure_ascii=False)),
        )
    return streams


def _search_spec(data):
    if not isinstance(data, dict):
        raise ValueError("Recherche invalide.")
    name = str(data.get("name") or "").strip()[:80]
    kind, filters, sort = data.get("kind"), data.get("filters"), data.get("sort", "az")
    if not name or kind not in ("movie", "show") or not isinstance(filters, dict):
        raise ValueError("Donne un nom à la recherche et vérifie ses filtres.")
    if sort not in ("az", "recent", "rating", "year", "random"):
        raise ValueError("Tri inconnu.")
    values = {key: value.strip()[:200] for key in ("genre", "search", "source", "watched", "quality")
              if isinstance(value := filters.get(key), str) and value.strip()}
    for key, maximum in (("decade", 2100), ("year", 2100), ("minRating", 10), ("maxRuntime", 600)):
        value = filters.get(key)
        if type(value) is int and 0 < value <= maximum:
            values[key] = value
    tracks = filters.get("tracks")
    if kind == "movie" and isinstance(tracks, list):
        values["tracks"] = [flag for flag in sorted(TRACK_FILTERS) if flag in tracks]
    return {"name": name, "kind": kind, "filters": values, "sort": sort}


def list_pinned(conn, user_id):
    rows = conn.execute(
        "SELECT key,value FROM user_preferences WHERE user_id=? AND key GLOB ? ORDER BY rowid DESC",
        (user_id, _PIN_PREFIX + "*"),
    )
    return [{**json.loads(row[1]), "id": row[0][len(_PIN_PREFIX):]} for row in rows]


def pin_search(conn, user_id, data):
    spec = _search_spec(data)
    key = uuid.uuid4().hex
    with conn:
        result = conn.execute(
            "INSERT INTO user_preferences(user_id,key,value) "
            "SELECT ?,?,? WHERE (SELECT COUNT(*) FROM user_preferences WHERE user_id=? AND key GLOB ?) < ?",
            (user_id, _PIN_PREFIX + key, json.dumps(spec, ensure_ascii=False), user_id,
             _PIN_PREFIX + "*", _MAX_PINS),
        )
    if not result.rowcount:
        raise ValueError("Maximum de 24 recherches épinglées atteint.")
    return {**spec, "id": key}


def unpin_search(conn, user_id, key):
    if not re.fullmatch(r"[0-9a-f]{32}", key):
        return
    with conn:
        conn.execute("DELETE FROM user_preferences WHERE user_id=? AND key=?",
                     (user_id, _PIN_PREFIX + key))
