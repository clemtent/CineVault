# -*- coding: utf-8 -*-
"""« Ajouter à ma musique » depuis la radio (contrat R4, design/CONTRATS_V3.md).

Un titre entendu à la radio → son AUDIO depuis YouTube (audio officiel « - Topic » ou
« Official Audio » en priorité, durée comparée à celle de Deezer, jamais un live / une
reprise / un remix si ce n'est pas demandé) → M4A étiqueté (titre, artiste, album, année,
numéro, pochette Deezer) rangé dans la bibliothèque musique <MUSIC_ROOT>\\<Artiste>\\<Album>\\
→ indexé tout de suite (music.index_one) : il apparaît dans Musique sans rescanner.

Passe par la file de téléchargement commune (ytdl.py : type « track », 3 en parallèle,
yt-dlp tenu à jour).
  POST /api/music/grab {artist, title, station?}
  GET  /api/music/grab/<job_id>
"""
from __future__ import annotations

import io
import os
import re
import unicodedata

import requests
from flask import jsonify, request

import ytdl

_cur_user = [lambda: None]
_BAD = re.compile(r"(?i)\b(live|en direct|concert|cover|karaok\w*|instrumental|remix|sped ?up|slowed|8d|"
                  r"nightcore|reverb|reaction|tutorial|lesson|le[cç]on|piano version|guitar cover|sessions?|"
                  r"unplugged|performance|a ?cappella|acapella|medley|mashup)\b")


def _norm(s) -> str:
    s = unicodedata.normalize("NFKD", str(s or "")).casefold()
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def _plain_title(t: str) -> str:
    """« Lose Control (Radio Edit) [feat. X] » → « Lose Control »."""
    return re.sub(r"\s*[\(\[].*?[\)\]]", "", t or "").strip() or (t or "")


_VERSION = re.compile(r"(?i)\b(french|fran[cç]ais\w*|version fr\w*|english|espa[nñ]ol|spanish|acoustic|"
                      r"acoustique|radio edit|remix|live|piano|orchestral|symphonique|duo|feat)\b")


def _version_ok(want_title: str, cand_title: str) -> bool:
    """Chaque mot de VERSION du titre demandé doit se retrouver dans le candidat."""
    need = {m.lower()[:5] for m in _VERSION.findall(want_title or "")} - {"feat"}
    have = {m.lower()[:5] for m in _VERSION.findall(cand_title or "")}
    return need <= have


def _main_artist(a: str) -> str:
    return re.split(r"\s*(?:,|&|\+| feat\.? | ft\.? | featuring | x | et | and | avec )\s*", a or "",
                    maxsplit=1, flags=re.I)[0].strip() or (a or "")


def _safe(name: str, fallback: str = "Inconnu") -> str:
    """Nom de dossier/fichier Windows valide."""
    n = unicodedata.normalize("NFC", str(name or ""))
    n = re.sub(r'[<>:"/\\|?*\x00-\x1f]', " ", n)
    n = re.sub(r"\s{2,}", " ", n).strip(" .")
    return (n[:90].rstrip(" .") or fallback)


# ── métadonnées Deezer (album, année, pochette, durée) ──────────────────────────
def _deezer(artist: str, title: str) -> dict:
    out: dict = {}
    try:
        q = f'artist:"{_main_artist(artist)}" track:"{_plain_title(title)}"'
        d = requests.get("https://api.deezer.com/search", params={"q": q, "limit": 5}, timeout=8).json()
        rows = d.get("data") or []
        if not rows:
            d = requests.get("https://api.deezer.com/search",
                             params={"q": f"{_main_artist(artist)} {_plain_title(title)}", "limit": 5}, timeout=8).json()
            rows = d.get("data") or []
        nt, na = _norm(_plain_title(title)), _norm(_main_artist(artist))
        best = None
        for r in rows:
            rt, ra = _norm(_plain_title(r.get("title") or "")), _norm((r.get("artist") or {}).get("name") or "")
            if rt == nt and (not na or na in ra or ra in na):
                best = r
                break
        best = best or (rows[0] if rows and _norm(_plain_title(rows[0].get("title") or "")) == nt else None)
        if not best:
            return out
        out = {"title": best.get("title") or title, "artist": (best.get("artist") or {}).get("name") or artist,
               "album": (best.get("album") or {}).get("title") or "",
               "cover": (best.get("album") or {}).get("cover_xl") or (best.get("album") or {}).get("cover_big") or "",
               "duration": int(best.get("duration") or 0)}
        try:
            t = requests.get(f"https://api.deezer.com/track/{int(best['id'])}", timeout=8).json()
            out["track_no"] = int(t.get("track_position") or 0)
            out["disc_no"] = int(t.get("disk_number") or 0)
            out["year"] = (t.get("release_date") or (t.get("album") or {}).get("release_date") or "")[:4]
        except Exception:
            pass
    except Exception:
        pass
    return out


# ── choix de la bonne vidéo : l'AUDIO officiel ────────────────────────────────────
def _pick(entries: list, artist: str, title: str, dur: int):
    na, nt = _norm(_main_artist(artist)), _norm(_plain_title(title))
    want_bad = bool(_BAD.search(title or ""))
    best, bs = None, -1e9
    for e in entries:
        if e.get("live"):
            continue
        et, ch = e.get("title") or "", e.get("channel") or ""
        net, nch = _norm(et), _norm(ch)
        s = 0.0
        if nt and nt in net:
            s += 30
        elif nt and all(w in net.split() for w in nt.split()[:4]):
            s += 15
        else:
            s -= 25
        if na and (na in net or na in nch):
            s += 20
        if ch.endswith(" - Topic"):
            s += 35                                  # YouTube Music : l'audio officiel du label
        if re.search(r"(?i)official audio|audio officiel|\(audio\)|\[audio\]", et):
            s += 25
        if re.search(r"(?i)official (music )?video|clip officiel|vid[eé]o officielle|music video", et):
            s -= 8                                   # le clip a souvent une intro / des bruitages
        if re.search(r"(?i)\blyrics?\b|paroles", et):
            s -= 4
        if _BAD.search(et) and not want_bad:
            s -= 60
        if not _version_ok(title, et):
            s -= 40
        d = int(e.get("duration") or 0)
        if dur and d:
            diff = abs(d - dur)
            s -= 60 if diff > 30 else diff * 0.8
        elif d and (d < 80 or d > 900):
            s -= 30
        if s > bs:
            best, bs = e, s
    return best if bs >= 5 else None


def _flat_opts() -> dict:
    return {k: v for k, v in ytdl.base_opts().items() if k not in ("extractor_args", "http_headers")} | {
        "socket_timeout": 20, "skip_download": True}


def _ytmusic_song(artist: str, title: str, dur: int):
    """YouTube Music, onglet « Titres » : ce sont les AUDIOS OFFICIELS des labels. On prend le
    premier dont le titre correspond, puis on vérifie l'artiste et la durée (Deezer ± 30 s)."""
    import urllib.parse
    import yt_dlp
    nt = _norm(_plain_title(title))
    na = _norm(_main_artist(artist))
    url = ("https://music.youtube.com/search?q="
           + urllib.parse.quote(f"{_main_artist(artist)} {_plain_title(title)}") + "#songs")
    try:
        with ytdl.YoutubeDL(_flat_opts() | {"extract_flat": True, "playlistend": 8}) as y:
            info = y.extract_info(url, download=False) or {}
    except Exception:
        return None
    tried = 0
    for e in (info.get("entries") or [])[:8]:
        e = e or {}
        et = _norm(_plain_title(e.get("title") or ""))
        if not nt or not (et == nt or et.startswith(nt + " ")):
            continue
        if not _version_ok(title, e.get("title") or ""):
            continue
        m = re.search(r"v=([\w-]{11})", e.get("url") or "")
        vid = m.group(1) if m else (e.get("id") or "")
        if not re.fullmatch(r"[\w-]{11}", vid or ""):
            continue
        tried += 1
        if tried > 3:
            break
        watch = f"https://www.youtube.com/watch?v={vid}"
        try:
            with ytdl.YoutubeDL(_flat_opts()) as y:
                full = y.extract_info(watch, download=False) or {}
        except Exception:
            continue
        who = _norm(" ".join([full.get("channel") or "", full.get("artist") or "", " ".join(full.get("artists") or [])]))
        if na and na not in who:
            continue
        d = int(full.get("duration") or 0)
        if dur and d and abs(d - dur) > 30:
            continue
        return {"url": watch, "title": full.get("title") or e.get("title") or "", "channel": full.get("channel") or "",
                "duration": d}
    return None


# ── la tâche « track » (file ytdl) ──────────────────────────────────────────────
def _tag(fp: str, meta: dict, artist: str, title: str, station: str, thumb: str) -> None:
    from mutagen.mp4 import MP4, MP4Cover
    m = MP4(fp)
    if m.tags is None:
        m.add_tags()
    t = m.tags
    t["\xa9nam"] = [meta.get("title") or title]
    t["\xa9ART"] = [meta.get("artist") or artist]
    t["aART"] = [_main_artist(meta.get("artist") or artist)]
    if meta.get("album"):
        t["\xa9alb"] = [meta["album"]]
    if meta.get("year"):
        t["\xa9day"] = [meta["year"]]
    if meta.get("track_no"):
        t["trkn"] = [(int(meta["track_no"]), 0)]
    if meta.get("disc_no"):
        t["disk"] = [(int(meta["disc_no"]), 0)]
    t["\xa9cmt"] = [f"Entendu sur {station} — ajouté par CinéVault" if station else "Ajouté par CinéVault"]
    img = b""
    for u in (meta.get("cover"), thumb):
        if not u:
            continue
        try:
            r = requests.get(u, timeout=10)
            if r.status_code == 200 and r.content:
                from PIL import Image
                im = Image.open(io.BytesIO(r.content)).convert("RGB")
                if im.width != im.height:                     # vignette YouTube 16:9 → carré centré
                    side = min(im.size)
                    im = im.crop(((im.width - side) // 2, (im.height - side) // 2,
                                  (im.width + side) // 2, (im.height + side) // 2))
                im.thumbnail((1000, 1000))
                buf = io.BytesIO()
                im.save(buf, "JPEG", quality=92)
                img = buf.getvalue()
                break
        except Exception:
            continue
    if img:
        t["covr"] = [MP4Cover(img, imageformat=MP4Cover.FORMAT_JPEG)]
    m.save()


def _run_track(job: dict) -> None:
    import yt_dlp
    import music
    artist, title = job.get("artist") or "", job.get("track_title") or ""
    job.update(phase="recherche")
    have = _library_match(artist, title)
    if have:
        job.update(track=have, result=have.get("id") or "", phase="déjà dans ta musique")
        return
    if not os.path.isdir(music.MUSIC_ROOT):
        raise RuntimeError("bibliothèque musique injoignable")
    meta = _deezer(artist, title)
    dur = int(meta.get("duration") or 0)
    pick = _ytmusic_song(artist, title, dur)          # 1) l'audio officiel (YouTube Music)
    ytdl.check_cancel(job)
    if not pick:                                      # 2) sinon recherche YouTube notée
        q = f"{_main_artist(artist)} - {_plain_title(title)}"
        seen, entries = set(), []
        for query in (q + " audio", q):
            for e in ytdl.search(query, 8):
                if e.get("url") and e["url"] not in seen:
                    seen.add(e["url"])
                    entries.append(e)
            ytdl.check_cancel(job)
        pick = _pick(entries, artist, title, dur)
    if not pick:
        raise RuntimeError("titre introuvable sur YouTube")
    job.update(url=pick["url"], channel=pick.get("channel") or "", phase="téléchargement")
    art_dir = _safe(_main_artist(meta.get("artist") or artist))
    alb_dir = _safe(meta.get("album") or "Singles")
    dest = os.path.join(music.MUSIC_ROOT, art_dir, alb_dir)
    os.makedirs(dest, exist_ok=True)
    fname = _safe(meta.get("title") or _plain_title(title) or title, "Titre")
    tmpl = os.path.join(dest, fname + ".%(ext)s")

    def hook(d):
        ytdl.check_cancel(job)
        if d.get("status") == "downloading":
            tot = d.get("total_bytes") or d.get("total_bytes_estimate") or 0
            if tot:
                job["pct"] = min(90, int((d.get("downloaded_bytes") or 0) * 90 / tot))
            job["phase"] = "téléchargement"
        elif d.get("status") == "finished":
            job["phase"] = "conversion"

    opts = ytdl.base_opts() | {
        "format": "bestaudio[ext=m4a]/bestaudio/best",
        "outtmpl": {"default": tmpl}, "windowsfilenames": True, "noplaylist": True,
        "postprocessors": [{"key": "FFmpegExtractAudio", "preferredcodec": "m4a", "preferredquality": "0"}],
        "retries": 5, "fragment_retries": 10, "socket_timeout": 30, "overwrites": True,
        "progress_hooks": [hook],
    }
    with ytdl.YoutubeDL(opts, cancel=lambda: ytdl.check_cancel(job)) as ydl:
        info = ydl.extract_info(pick["url"], download=True)
    fp = os.path.join(dest, fname + ".m4a")
    if not os.path.isfile(fp):
        rd = ((info or {}).get("requested_downloads") or [{}])[0]
        cand = rd.get("filepath") or ""
        fp = os.path.splitext(cand)[0] + ".m4a" if cand else fp
    if not os.path.isfile(fp):
        raise RuntimeError("fichier audio introuvable après la conversion")
    job.update(phase="étiquettes", pct=95)
    thumb = (info or {}).get("thumbnail") or ""
    try:
        _tag(fp, meta, artist, title, job.get("station") or "", thumb)
    except Exception as exc:
        print("[musicgrab] etiquettes : " + ascii(str(exc))[:160], flush=True)
    track = music.index_one(fp)
    if not track:
        raise RuntimeError("titre téléchargé mais non indexé")
    abr = int((info or {}).get("abr") or 0)
    job.update(track=track, result=track.get("id") or "", quality=(f"AAC {abr} kb/s" if abr else "AAC"),
               phase="dans ta musique", title=f"{track.get('artist') or artist} - {track.get('title') or title}")
    print(f"[musicgrab] OK #{job['id']} -> " + ascii(fp)[1:-1][:160], flush=True)


ytdl.register("track", _run_track)


def _library_match(artist: str, title: str):
    try:
        import radio
        return radio._library_match(artist, title)
    except Exception:
        return None


def _job_public(job_id: int) -> dict | None:
    with ytdl._lock:
        j = next((x for x in ytdl._jobs if x["id"] == job_id and x["kind"] == "track"), None)
    if not j:
        return None
    d = ytdl._public(j)                   # (hors verrou : _public le reprend pour la position)
    d.update(artist=j.get("artist") or "", track_title=j.get("track_title") or "", station=j.get("station") or "",
             track=j.get("track"))
    return d


def register_routes(app, current_user=None):
    if current_user:
        _cur_user[0] = current_user

    @app.route("/api/music/grab", methods=["POST"])
    def _music_grab():
        u = _cur_user[0]() or {}
        if not u.get("id"):
            return jsonify({"ok": False, "error": "Connexion requise"}), 401
        b = request.get_json(silent=True) or {}
        artist = str(b.get("artist") or "").strip()[:200]
        title = str(b.get("title") or "").strip()[:200]
        if not artist or not title:
            return jsonify({"ok": False, "error": "artiste et titre requis"}), 400
        have = _library_match(artist, title)
        if have:
            return jsonify({"ok": True, "exists": True, "track": have})
        try:
            j = ytdl.submit("track", user=u.get("username") or "", notify_user_id=int(u["id"]), query=f"{artist} - {title}",
                            title=f"{artist} - {title}", artist=artist, track_title=title,
                            station=str(b.get("station") or "")[:80])
        except (RuntimeError, ValueError) as exc:
            return jsonify({"ok": False, "error": str(exc)}), 429
        return jsonify({"ok": True, "exists": False, "job": _job_public(j["id"]) or j})

    @app.route("/api/music/grab/<int:job_id>")
    def _music_grab_status(job_id):
        j = _job_public(job_id)
        if not j:
            return jsonify({"ok": False, "error": "tâche inconnue"}), 404
        return jsonify({"ok": True, "job": j})
