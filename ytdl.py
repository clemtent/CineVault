# -*- coding: utf-8 -*-
"""Téléchargements YouTube « toujours à jour » : clips musicaux et vidéos YouTube.

yt-dlp À JOUR TOUT SEUL
  YouTube change souvent : un yt-dlp vieux de quelques semaines ne voit plus la 4K, ou
  plus rien du tout. Quelques minutes après le démarrage puis toutes les 24 h (jamais
  pendant un téléchargement) : `pip install -U --no-deps yt-dlp yt-dlp-ejs` (yt-dlp-ejs =
  les scripts qui résolvent les défis JavaScript de YouTube ; --no-deps : on ne touche pas
  aux modules compilés déjà chargés, que Windows verrouille). Après une mise à jour, le
  module est déchargé : le téléchargement suivant importe la nouvelle version, sans
  redémarrer le serveur. Node.js sert de moteur JavaScript (sans moteur, YouTube masque
  une partie des formats, dont souvent la 4K).
  CV_YTDLP_AUTOUPDATE=0 coupe la mise à jour automatique.

FILE DE TÉLÉCHARGEMENT (2 au maximum — CV_YTDL_PARALLEL —, les suivants en file)
  - « clip »  : traité par music.py (dossier des clips/<artiste>/, demande → « ajouté ») ;
  - « video » : lien ou recherche → <dossier YouTube>/<chaîne>/<titre> [id].mp4 + miniature.
  Qualité MAXIMALE : définition, puis images/s ; SDR avant HDR (lisible partout, pas de
  couleurs délavées) ; H.264 > VP9 > AV1 à définition égale ; fusion MP4 par ffmpeg.
  Extraction/recherche/fusion dans des processus séparés à priorité réduite.
  Pendant une lecture : un nouveau téléchargement à la fois, budget réseau partagé
  abaissé automatiquement ; les deux téléchargements déjà lancés partagent ce budget.
"""
from __future__ import annotations

import importlib
import importlib.util
import math
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import unicodedata
import urllib.parse
import uuid
from pathlib import Path
from media_work import YoutubeDL
from download_errors import describe as download_error

# Tri des formats (yt-dlp -S) : vérifié sur une vidéo 4K60 HDR → 315+251 (VP9 2160p60 SDR
# + Opus) au lieu de l'AV1 10 bits HDR, illisible sur beaucoup de téléviseurs.
FORMAT_SORT = ["res", "fps", "hdr:sdr", "vcodec:h264", "br"]
_UPDATE_EVERY = 24 * 3600
_FIRST_UPDATE_DELAY = 180           # laisse le serveur démarrer tranquillement
_MAX_JOBS = 80                      # file totale (terminés compris, les plus vieux sautent)
PARALLEL = max(1, min(2, int(os.environ.get("CV_YTDL_PARALLEL", "2") or 2)))
_MAX_PER_USER = 30                  # demandes en attente par compte
MAX_VIDEO_S = 6 * 3600              # au-delà : pas un « téléchargement de vidéo »

_cfg = {"video_root": "", "ffmpeg_dir": "", "started": False,
        "auto_update": os.environ.get("CV_YTDLP_AUTOUPDATE", "1") != "0"}
_upd = {"version": "", "checked_at": 0.0, "updated_at": 0.0, "last_error": "", "updating": False,
        "started_at": time.time()}
_lock = threading.RLock()
_jobs: list[dict] = []
_seq = [0]
_wake = threading.Event()
_workers: list = []
_handlers: dict = {}
_notice_callback = None
_YT_HOSTS = ("youtube.com", "youtu.be", "youtube-nocookie.com")


def _nw() -> int:
    return subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0


def configure(video_root=None, ffmpeg_path=None) -> None:
    if video_root:
        _cfg["video_root"] = str(video_root)
    if ffmpeg_path:
        p = str(ffmpeg_path)
        _cfg["ffmpeg_dir"] = os.path.dirname(p) if os.path.isfile(p) else ""
    if not _cfg["ffmpeg_dir"]:
        found = shutil.which("ffmpeg")
        _cfg["ffmpeg_dir"] = os.path.dirname(found) if found else ""


def register(kind: str, handler) -> None:
    """handler(job) : fait le travail, met à jour job (pct, phase, result…), lève en cas d'échec."""
    _handlers[kind] = handler


def configure_notifications(callback):
    global _notice_callback
    _notice_callback = callback


def _notify(job):
    if _notice_callback is not None:
        try:
            # Un nouvel abonné et une fin de tâche ne peuvent pas écraser leurs destinataires.
            with _lock:
                _notice_callback(job)
        except Exception as exc:
            print(f"[notifications] enregistrement différé : {ascii(str(exc))[:120]}", flush=True)


def _subscribe(job, user="", uid=None):
    if user:
        job["_notice_names"] = sorted(set(job.get("_notice_names",[])) | {str(user)})
    if type(uid) is int and uid>0:
        job["_notice_owners"] = sorted(set(job.get("_notice_owners",[])) | {uid})
    _notify(job)


def subscribe(job_id, uid):
    with _lock:
        job = next((job for job in _jobs if job["id"]==job_id),None)
        if job:
            _subscribe(job,uid=uid)


# ── yt-dlp : options communes + mise à jour ─────────────────────────────────────
_node_cache = [None]


def _node() -> str:
    if _node_cache[0] is None:
        _node_cache[0] = shutil.which("node") or ""
    return _node_cache[0]


def _has_ejs() -> bool:
    try:
        return importlib.util.find_spec("yt_dlp_ejs") is not None
    except Exception:
        return False


def base_opts() -> dict:
    """Options à fusionner dans CHAQUE YoutubeDL : moteur JavaScript (Node), scripts EJS
    (paquet local, sinon ceux publiés par yt-dlp sur GitHub), ffmpeg pour les fusions."""
    from youtube_session import options as session_options
    o = {"quiet": True, "no_warnings": True, "noprogress": True, "no_color": True, "creationflags": _nw(),
         # Titres en FRANÇAIS (sinon YouTube renvoie ses titres traduits en anglais)
         "http_headers": {"Accept-Language": "fr-FR,fr;q=0.9,en;q=0.5"},
         "extractor_args": {"youtube": {"lang": ["fr"]}},
         "sleep_interval_requests": 1, **session_options()}
    if _node():
        o["js_runtimes"] = {"node": {"path": _node()}}
    if not _has_ejs():
        o["remote_components"] = ["ejs:github"]
    if _cfg["ffmpeg_dir"]:
        o["ffmpeg_location"] = _cfg["ffmpeg_dir"]
    return o


def version() -> str:
    try:
        import yt_dlp
        return str(yt_dlp.version.__version__)
    except Exception:
        return ""


def _unload() -> None:
    """Oublie yt-dlp déjà importé : le prochain `import yt_dlp` charge la version à jour
    (les téléchargements en cours gardent leurs références, rien ne casse)."""
    for m in list(sys.modules):
        if m in ("yt_dlp", "yt_dlp_ejs") or m.startswith(("yt_dlp.", "yt_dlp_ejs.")):
            sys.modules.pop(m, None)
    importlib.invalidate_caches()


def _busy() -> bool:
    from media_work import busy
    with _lock:
        return busy() or any(j["status"] == "running" for j in _jobs)


def update_now(force: bool = False) -> dict:
    """Met yt-dlp (et yt-dlp-ejs) à jour via pip. Refusé pendant un téléchargement."""
    with _lock:
        if _upd["updating"]:
            return update_status()
        if _busy() and not force:
            return update_status() | {"postponed": True}
        _upd["updating"] = True
    before = version()
    err = ""
    try:
        r = subprocess.run([sys.executable, "-m", "pip", "install", "-U", "--no-deps",
                            "--disable-pip-version-check", "--no-input", "yt-dlp", "yt-dlp-ejs"],
                           capture_output=True, text=True, encoding="utf-8", errors="replace",
                           timeout=600, creationflags=_nw())
        if r.returncode != 0:
            err = ((r.stderr or "") + (r.stdout or ""))[-500:].strip()
    except Exception as exc:
        err = str(exc)[:500]
    _unload()
    after = version()
    now = time.time()
    with _lock:
        _upd.update(updating=False, checked_at=now, version=after, last_error=err)
        if after and after != before:
            _upd["updated_at"] = now
    if err:
        print(f"[ytdl] mise a jour yt-dlp impossible : {ascii(err[-200:])}", flush=True)
    elif after != before:
        print(f"[ytdl] yt-dlp mis a jour : {before or '?'} -> {after}", flush=True)
    else:
        print(f"[ytdl] yt-dlp deja a jour ({after})", flush=True)
    return update_status()


def update_status() -> dict:
    with _lock:
        d = dict(_upd)
    d["version"] = d.get("version") or version()
    d["auto_update"] = _cfg["auto_update"]
    d["js_runtime"] = "node" if _node() else ""
    d["ejs"] = _has_ejs()
    d["next_check_at"] = (d["checked_at"] or (d["started_at"] + _FIRST_UPDATE_DELAY - _UPDATE_EVERY)) + _UPDATE_EVERY
    return d


def _update_due() -> bool:
    # Seulement dans le VRAI serveur (start()), jamais dans un outil qui importe server.py
    if not _cfg["auto_update"] or not _cfg["started"]:
        return False
    now = time.time()
    if not _upd["checked_at"]:
        return now - _upd["started_at"] >= _FIRST_UPDATE_DELAY
    return now - _upd["checked_at"] >= _UPDATE_EVERY


# ── Recherche + choix du bon résultat ─────────────────────────────────────────
def is_youtube_url(url: str) -> bool:
    m = re.match(r"^https?://([^/?#]+)", (url or "").strip(), re.I)
    if not m:
        return False
    host = m.group(1).lower().split("@")[-1].split(":")[0]
    return any(host == h or host.endswith("." + h) for h in _YT_HOSTS)


def video_id(url: str) -> str:
    m = re.search(r"(?:v=|youtu\.be/|/shorts/|/embed/|/live/)([A-Za-z0-9_-]{11})", url or "")
    return m.group(1) if m else ""


def search(query: str, n: int = 8) -> list:
    """Résultats YouTube (sans téléchargement) : id, titre, chaîne, durée, vues, miniature."""
    import yt_dlp
    # Recherche SANS la langue française : en « fr », yt-dlp lit « 619 M de vues » comme 619
    opts = {k: v for k, v in base_opts().items() if k not in ("extractor_args", "http_headers")}
    opts |= {"socket_timeout": 20, "extract_flat": "in_playlist", "skip_download": True}
    with YoutubeDL(opts) as ydl:
        info = ydl.extract_info(f"ytsearch{max(1, min(20, n))}:{query}", download=False) or {}
    out = []
    for e in info.get("entries") or []:
        vid = (e or {}).get("id") or ""
        if not vid:
            continue
        out.append({
            "id": vid, "title": e.get("title") or "",
            "channel": e.get("channel") or e.get("uploader") or "",
            "duration": int(e.get("duration") or 0), "views": int(e.get("view_count") or 0),
            "url": f"https://www.youtube.com/watch?v={vid}",
            "thumb": f"https://i.ytimg.com/vi/{vid}/hqdefault.jpg",
            "live": (e.get("live_status") or "") in ("is_live", "is_upcoming"),
        })
    return out


def norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", str(s or "")).casefold()
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    s = re.sub(r"[’'`]", "", s)
    return re.sub(r"[\W_]+", " ", s).strip()


_CLIP_BAD = ("lyric", "lyrics", "paroles", "letra", "cover", "reaction", "karaoke", "instrumental",
             "8d", "sped up", "slowed", "nightcore", "remix", "live", "concert", "tutorial",
             "fan made", "fanmade", "teaser", "trailer", "visualizer", "visualiser", "extended",
             "1 hour", "10 hours", "hour loop", "shorts", "behind the scenes", "making of")


def pick_clip(entries: list, query: str):
    """Meilleur CLIP officiel parmi des résultats de recherche : les mots demandés
    présents (titre + chaîne), « official video / clip officiel », chaîne VEVO ou
    officielle, vues ; pénalités pour paroles, reprises, live, remix… (sauf si demandés)."""
    q = norm(query)
    qt = [t for t in q.split() if len(t) > 1 or not t.isascii()]
    best, bs = None, -1e9
    for i, e in enumerate(entries or []):
        if e.get("live"):
            continue
        d = int(e.get("duration") or 0)
        if d and (d < 60 or d > 1200):
            continue
        t, ch = norm(e.get("title")), norm(e.get("channel"))
        hay = f" {t} {ch} "
        cov = (sum(1 for w in qt if f" {w} " in hay or (len(w) >= 4 and w in hay)) / len(qt)) if qt else 0
        if cov < 0.6:
            continue
        s = cov * 10 - i * 0.4
        if re.search(r"\b(official (music )?video|clip officiel|video officielle|official mv|m ?v)\b", t):
            s += 4
        if ch.endswith("vevo") or "official" in ch or "officiel" in ch:
            s += 3
        if ch.endswith(" topic"):
            s -= 4                                     # chaîne « - Topic » = son seul, image fixe
        for b in _CLIP_BAD:
            if f" {b} " in f" {t} " and f" {b} " not in f" {q} ":
                s -= 6
        v = int(e.get("views") or 0)
        if v > 0:
            s += min(3.0, math.log10(v) / 3)
        if s > bs:
            best, bs = e, s
    return best if best is not None and bs >= 5 else None


def split_artist_title(query: str, picked: dict | None = None) -> tuple:
    """« Stromae - Alors on danse » / « Stromae, Alors on danse » → (artiste, titre). Sinon
    le titre YouTube « Artiste - Titre (Official Video) », sinon la chaîne."""
    q = (query or "").strip()
    for sep in (" - ", " – ", " — ", " : ", ", "):
        if sep in q:
            a, t = q.split(sep, 1)
            if a.strip() and t.strip():
                return a.strip(), t.strip()
    if picked:
        yt = re.sub(r"\s*[\(\[][^)\]]*(official|officiel|clip|video|vidéo|audio|lyric|hd|4k)[^)\]]*[\)\]]",
                    "", picked.get("title") or "", flags=re.I).strip()
        for sep in (" - ", " – ", " — "):
            if sep in yt:
                a, t = yt.split(sep, 1)
                return a.strip(), t.strip()
        # « BTS (방탄소년단) 'Dynamite' Official MV » : titre entre guillemets, artiste avant
        m = re.match(r"^(.+?)\s*['\"‘“「『](.+?)['\"’”」』]", yt)
        if m:
            a = re.sub(r"\s*\([^)]*\)\s*$", "", m.group(1)).strip()
            if a:
                return a, m.group(2).strip()
        ch = re.sub(r"(?i)\s*(vevo|official|officiel| - topic)\s*$", "", picked.get("channel") or "").strip()
        if ch:
            return ch, (yt or q)
    return "Divers", q


def resolve_channel(q: str) -> dict | None:
    """Lien de chaîne, « @pseudo » ou simple NOM → {name, url} (onglet Vidéos). Le nom passe
    par la recherche de CHAÎNES de YouTube (1er résultat = la chaîne principale)."""
    import yt_dlp
    q = (q or "").strip()
    if not q:
        return None
    url = ""
    if is_youtube_url(q):
        m = re.search(r"youtube\.com/(@[^/?#]+|channel/[^/?#]+|c/[^/?#]+|user/[^/?#]+)", q)
        if m:
            url = f"https://www.youtube.com/{m.group(1)}"
        elif video_id(q):
            # lien d'une VIDÉO : sa chaîne
            with YoutubeDL(base_opts() | {"skip_download": True, "socket_timeout": 20}) as ydl:
                info = ydl.extract_info(q, download=False, process=False) or {}
            url = info.get("channel_url") or info.get("uploader_url") or ""
    elif q.startswith("@") and " " not in q:
        url = f"https://www.youtube.com/{q}"
    if not url:
        sp = "https://www.youtube.com/results?search_query=" + urllib.parse.quote(q) + "&sp=EgIQAg%3D%3D"
        with YoutubeDL(base_opts() | {"extract_flat": "in_playlist", "skip_download": True,
                                             "playlistend": 3, "socket_timeout": 20}) as ydl:
            info = ydl.extract_info(sp, download=False) or {}
        first = next((e for e in (info.get("entries") or []) if e and (e.get("channel_url") or e.get("url"))), None)
        if not first:
            return None
        url = first.get("channel_url") or first.get("url")
    return {"url": url.rstrip("/"), "name": ""}


def channel_latest(q: str, count: int = 1) -> tuple:
    """(chaîne, [vidéos]) : les `count` DERNIÈRES vidéos publiées (onglet Vidéos : ni Shorts
    ni directs), de la plus récente à la plus ancienne."""
    import yt_dlp
    ch = resolve_channel(q)
    if not ch:
        return None, []
    count = max(1, min(10, int(count or 1)))
    with YoutubeDL(base_opts() | {"extract_flat": "in_playlist", "skip_download": True,
                                         "playlistend": count + 6, "socket_timeout": 25}) as ydl:
        info = ydl.extract_info(ch["url"] + "/videos", download=False) or {}
    ch["name"] = info.get("channel") or info.get("uploader") or info.get("title") or ""
    vids = []
    for e in info.get("entries") or []:
        if not e or not e.get("id"):
            continue
        if (e.get("live_status") or "") in ("is_live", "is_upcoming", "post_live"):
            continue
        u = e.get("url") or f"https://www.youtube.com/watch?v={e['id']}"
        if "/shorts/" in u:
            continue
        vids.append({"id": e["id"], "url": f"https://www.youtube.com/watch?v={e['id']}",
                     "title": e.get("title") or "", "duration": int(e.get("duration") or 0),
                     "channel": ch["name"]})
        if len(vids) >= count:
            break
    return ch, vids


# ── File de téléchargement ─────────────────────────────────────────────────────
def submit(kind: str, user: str = "", **fields) -> dict:
    """Ajoute un téléchargement à la file (dédoublonné). Renvoie la tâche (copie)."""
    if kind not in _handlers:
        raise ValueError(f"type inconnu : {kind}")
    key = (fields.get("url") and video_id(fields["url"])) or norm(fields.get("query") or "")
    with _lock:
        for j in _jobs:
            if j["kind"] == kind and j["key"] == key and j["status"] in ("queued", "running"):
                _subscribe(j,user,fields.get("notify_user_id"))
                return _public(j)
        if user and sum(1 for j in _jobs if j.get("user") == user and j["status"] == "queued") >= _MAX_PER_USER:
            raise RuntimeError("Trop de téléchargements en attente pour ce compte")
        _seq[0] += 1
        job = {"id": _seq[0], "kind": kind, "key": key, "user": user, "status": "queued",
               "pct": 0, "phase": "en file d'attente", "error": "", "created": time.time(),
               "started": 0.0, "finished": 0.0, "result": "", "quality": "",
               "title": fields.get("title") or fields.get("query") or fields.get("url") or ""}
        job.update(fields)
        if not job.get("yt_id"):
            job["yt_id"] = video_id(job.get("url") or "")
        job["_notice_token"] = uuid.uuid4().hex
        _jobs.append(job)
        _subscribe(job,user,fields.get("notify_user_id"))
        done = [j for j in _jobs if j["status"] in ("done", "error", "cancelled")]
        while len(_jobs) > _MAX_JOBS and done:
            _jobs.remove(done.pop(0))
        _ensure_worker()
    _wake.set()
    return _public(job)


def _public(j: dict) -> dict:
    keys = ("id", "kind", "user", "status", "pct", "phase", "error", "created", "started",
            "finished", "result", "quality", "title", "channel", "url", "query", "req_id",
            "yt_id", "exists", "error_code", "retryable")
    # (« cancel » reste interne)
    d = {k: j.get(k) for k in keys if k in j}
    d["position"] = 0
    if j["status"] == "queued":
        with _lock:
            d["position"] = 1 + sum(1 for x in _jobs if x["status"] == "queued" and x["id"] < j["id"])
    return d


def jobs(user: str = "", admin: bool = False, limit: int = 30) -> list:
    with _lock:
        sel = [j for j in _jobs if admin or not user or j.get("user") == user]
        return [_public(j) for j in sorted(sel, key=lambda x: -x["id"])[:limit]]


def job_for(kind: str, **match) -> dict | None:
    """Dernière tâche de ce type dont les champs correspondent (ex. req_id=12)."""
    with _lock:
        for j in reversed(_jobs):
            if j["kind"] == kind and all(j.get(k) == v for k, v in match.items()):
                return _public(j)
    return None


def _ensure_worker() -> None:
    """PARALLEL travailleurs : chacun prend la prochaine tâche en file."""
    _workers[:] = [t for t in _workers if t.is_alive()]
    while len(_workers) < PARALLEL:
        t = threading.Thread(target=_loop, args=(len(_workers),), name=f"ytdl-worker-{len(_workers)}",
                             daemon=True)
        _workers.append(t)
        t.start()


def cancel(job_id: int, user: str = "", admin: bool = False) -> bool:
    """Annule une tâche : en file → retirée tout de suite ; en cours → arrêtée au prochain
    morceau reçu (le crochet de progression lève DownloadCancelled)."""
    with _lock:
        j = next((x for x in _jobs if x["id"] == job_id), None)
        if not j or (not admin and user and j.get("user") != user):
            return False
        if j["status"] == "queued":
            j.update(status="cancelled", phase="annulé", finished=time.time())
            _notify(j)
            return True
        if j["status"] == "running":
            j["cancel"] = True
            j["phase"] = "annulation…"
            return True
    return False


def check_cancel(job: dict) -> None:
    """À appeler dans les crochets de progression : lève si l'utilisateur a annulé."""
    if job.get("cancel"):
        import yt_dlp
        raise yt_dlp.utils.DownloadCancelled("annulé")


def start() -> None:
    """Démarre le travailleur (mise à jour quotidienne de yt-dlp comprise)."""
    with _lock:
        _cfg["started"] = True
        _upd["started_at"] = time.time()
        _ensure_worker()


def _loop(slot: int = 0) -> None:
    while True:
        job = None
        with _lock:
            job = next((j for j in _jobs if j["status"] == "queued"), None)
            if job:
                job.update(status="running", started=time.time(), phase="préparation")
        if job is None:
            # La mise à jour de yt-dlp : un seul travailleur, et seulement si RIEN ne tourne
            if slot == 0 and _update_due() and not _busy():
                try:
                    update_now()
                except Exception as exc:
                    print(f"[ytdl] mise a jour : {ascii(str(exc))[:160]}", flush=True)
            _wake.wait(60)
            _wake.clear()
            continue
        try:
            _notify(job)
            _handlers[job["kind"]](job)
            from library_updates import bump
            bump({"clip":"clips","track":"music"}.get(job["kind"],"youtube"))
            with _lock:
                # final_phase : la tâche peut finir sur sa propre phase (ex. « déjà dans la
                # bibliothèque » : rien téléchargé, le clip était déjà là)
                job.update(status="done", pct=100, phase=job.get("final_phase") or "terminé",
                           finished=time.time())
        except Exception as exc:
            failure = download_error(str(exc).strip() or exc.__class__.__name__)
            msg = failure["message"]
            with _lock:
                if job.get("cancel"):
                    job.update(status="cancelled", phase="annulé", finished=time.time())
                else:
                    job.update(status="error", error=msg, error_code=failure["code"], retryable=failure["retryable"],
                               phase="connexion YouTube requise" if failure["code"] == "youtube_auth" else "échec", finished=time.time())
            if not job.get("cancel"):
                print(f"[ytdl] echec {job['kind']} #{job['id']} : {ascii(msg)[:200]}", flush=True)
        _notify(job)
        _wake.set()


# ── Tâche « video » : une vidéo YouTube dans le dossier YouTube ────────────────
def _run_video(job: dict) -> None:
    import yt_dlp
    root = _cfg["video_root"]
    if not root:
        raise RuntimeError("dossier YouTube non configuré")
    url = (job.get("url") or "").strip()
    if not url:
        job.update(phase="recherche")
        res = [e for e in search(job.get("query") or "", 5) if not e.get("live")
               and (not e.get("duration") or e["duration"] <= MAX_VIDEO_S)]
        if not res:
            raise RuntimeError("aucune vidéo trouvée")
        url = res[0]["url"]
        job.update(url=url, yt_id=video_id(url), title=res[0]["title"], channel=res[0]["channel"])
    if not is_youtube_url(url):
        raise RuntimeError("lien YouTube invalide")
    Path(root).mkdir(parents=True, exist_ok=True)

    def hook(d):
        check_cancel(job)
        st = d.get("status")
        with _lock:
            if st == "downloading":
                tot = d.get("total_bytes") or d.get("total_bytes_estimate") or 0
                if tot:
                    job["pct"] = min(99, int((d.get("downloaded_bytes") or 0) * 100 / tot))
                job["phase"] = "téléchargement"
            elif st == "finished":
                job["phase"] = "assemblage"

    def refuse(info, *, incomplete=False):
        if (info.get("live_status") or "") in ("is_live", "is_upcoming"):
            return "vidéo en direct : impossible à télécharger"
        d = info.get("duration") or 0
        if d and d > MAX_VIDEO_S:
            return "vidéo trop longue (plus de 6 h)"
        return None

    tmpl = os.path.join(root, "%(channel,uploader|YouTube)s", "%(title).150B [%(id)s].%(ext)s")
    opts = base_opts() | {
        "format": "bv*+ba/b", "format_sort": FORMAT_SORT, "merge_output_format": "mp4",
        "outtmpl": {"default": tmpl}, "windowsfilenames": True,
        "writethumbnail": True,
        "postprocessors": [{"key": "FFmpegThumbnailsConvertor", "format": "jpg", "when": "before_dl"}],
        "noplaylist": True, "retries": 5, "fragment_retries": 10, "socket_timeout": 30,
        "concurrent_fragment_downloads": 1, "overwrites": False,
        "progress_hooks": [hook], "match_filter": refuse,
    }
    job.update(phase="analyse")
    with YoutubeDL(opts, cancel=lambda: check_cancel(job)) as ydl:
        info = ydl.extract_info(url, download=True)
        final_name = ydl.prepare_filename(info) if info else ""
    if not info:
        raise RuntimeError("vidéo refusée")
    fmts = info.get("requested_formats") or [info]
    h = max([int(f.get("height") or 0) for f in fmts] or [0])
    rd = (info.get("requested_downloads") or [{}])[0]
    result = rd.get("filepath") or ""
    for candidate in (info.get("filepath"), final_name, rd.get("filepath")):
        if not candidate:
            continue
        for path in (Path(candidate).with_suffix(".mp4"), Path(candidate)):
            if path.is_file() and path.resolve().is_relative_to(Path(root).resolve()):
                result = str(path)
                break
        else:
            continue
        break
    if result and Path(result).is_file() and Path(result).resolve().is_relative_to(Path(root).resolve()):
        try:
            from youtubewatch import save_metadata
            save_metadata(result, info)
        except Exception as exc:
            print(f"[ytdl] métadonnées vidéo différées : {str(exc)[:140]}", flush=True)
    job.update(result=result, yt_id=info.get("id") or video_id(url), title=info.get("title") or job.get("title"),
               channel=info.get("channel") or info.get("uploader") or "",
               quality=(f"{h}p" if h else ""))
    print(f"[ytdl] video OK #{job['id']} {h}p", flush=True)


register("video", _run_video)
