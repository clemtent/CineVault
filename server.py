"""
CinéVault — Flask backend
Serves the SPA + REST API + video streaming (with ffmpeg remux for MKV).
"""
from __future__ import annotations

# Réserver le port AVANT tout import qui pourrait démarrer un scan ou un worker.
if __name__ == "__main__":
    from app.core.server_instance import startup_listener as _startup_listener
    _server_listener = _startup_listener(__file__)

import base64
import json
import os
import queue
import re
import sqlite3
from app.core import hidden_subprocess as subprocess
import threading
import time
import urllib.parse
from pathlib import Path


def _ensure_tool_paths():
    """ffmpeg/ffprobe installés par winget ne sont dans le PATH que des NOUVELLES sessions
    Windows : un serveur lancé depuis une session ouverte avant l'installation ne les verrait
    pas. On les retrouve donc nous-mêmes (une seule fois, au démarrage)."""
    import shutil as _sh
    # 1) ffmpeg LIVRÉ avec CinéVault (paquet autonome : runtimefmpeg à côté du dossier
    #    serveur, ou CV_RUNTIME_DIR). Prioritaire : l'utilisateur n'a rien à installer et on
    #    sert toujours la version testée (AMF/NVENC/QSV + libx264).
    here = Path(__file__).resolve().parent
    runtime_dirs = [Path(os.environ["CV_RUNTIME_DIR"]) / "ffmpeg"] if os.environ.get("CV_RUNTIME_DIR") else []
    runtime_dirs += [here / "runtime" / "ffmpeg", here.parent / "runtime" / "ffmpeg"]
    for bundled in runtime_dirs:
        exe, probe = bundled / "ffmpeg.exe", bundled / "ffprobe.exe"
        if exe.is_file() and probe.is_file():
            os.environ["PATH"] = str(bundled) + os.pathsep + os.environ.get("PATH", "")
            os.environ["CV_FFMPEG"] = str(exe)
            os.environ["CV_FFPROBE"] = str(probe)
            os.environ["CV_FFMPEG_BUNDLED"] = "1"
            return
    # 2) Sinon, un ffmpeg déjà présent sur le PC (PATH, winget, C:fmpeg, CV_FFMPEG).
    if not (_sh.which("ffmpeg") and _sh.which("ffprobe")):
        root = Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "WinGet" / "Packages"
        try:
            for exe in sorted(root.glob("Gyan.FFmpeg*/*/bin/ffmpeg.exe"), reverse=True):
                os.environ["PATH"] = str(exe.parent) + os.pathsep + os.environ.get("PATH", "")
                break
        except OSError:
            pass
    # Le code historique pointe C:\ffmpeg\bin\ffmpeg.exe (ancien PC) : sans ce fichier, les
    # vignettes de la barre de lecture (/api/frame), les clips et les sous-titres IA échouaient
    # en silence. CV_FFMPEG est lu par server.py, music.py, whisper_engine et les paroles.
    if not os.environ.get("CV_FFMPEG") and not os.path.isfile(r"C:\ffmpeg\bin\ffmpeg.exe"):
        found = _sh.which("ffmpeg")
        if found:
            os.environ["CV_FFMPEG"] = found
    configured = Path(os.environ.get("CV_FFMPEG") or "")
    if configured.name.lower() in ("ffmpeg.exe", "ffmpeg") and configured.is_file():
        # Les commandes du lecteur résolvent aussi « ffmpeg » par le PATH.
        os.environ["PATH"] = str(configured.absolute().parent) + os.pathsep + os.environ.get("PATH", "")


_ensure_tool_paths()
try:                                   # ~600 ms de CPU économisées par connexion HTTPS (voir fast_tls)
    from app.core import fast_tls as _fast_tls
    _fast_tls.install()
except Exception as _tls_exc:
    print(f"[tls] contexte partagé indisponible : {_tls_exc}", flush=True)
import media_work
import media_storage
import media_stream
from app.core import segment_process

from flask import (
    Flask, Response, abort, g, jsonify, make_response, request,
    send_file, send_from_directory, stream_with_context,
)
from flask_cors import CORS

# ── App factory ──────────────────────────────────────────────────────────────
BASE = Path(__file__).parent
STATIC = BASE / "static"
from app.core.connection_history import ConnectionHistory
from app.core.video_cache import configured_hls_dir as _configured_hls_dir
from app.core.video_cache import ensure_hls_dir as _ensure_hls_dir

_connection_history = ConnectionHistory(BASE)

app = Flask(__name__, static_folder=str(STATIC), static_url_path="/static")
import server_i18n                     # messages FR/EN selon X-CV-Lang (filet JSON : server_i18n.install)
server_i18n.install(app)
app.config["SEND_FILE_MAX_AGE_DEFAULT"] = 0   # never cache JS/CSS in browser
CORS(app)

# ── JOURNAUX CENTRAUX (CMD + web + APK) ──────────────────────────────────────
# On ne réécrit PAS les ~45 print() : on pose un TEE sur sys.stdout/stderr qui (a)
# laisse la sortie CMD intacte, (b) accumule chaque ligne dans un anneau mémoire lu
# par /api/admin/logs (web + app), (c) l'append dans un fichier tournant.
import collections as _collections
import sys as _sys
_LOG_RING = _collections.deque(maxlen=4000)
_LOG_LOCK = threading.Lock()
_log_seq  = 0
_LOG_FILE_LOGGER = None      # défini plus bas si le fichier tournant s'initialise
_LOG_TAG_RE = re.compile(r"^\s*\[([a-zA-Z0-9_/.\-]+)\]")

def _log_level(msg: str) -> str:
    m = msg.lower()
    if any(k in m for k in ("traceback", "error", "erreur", "✗", "exception", "échec", "echec", "failed")):
        return "error"
    if any(k in m for k in ("warn", "⚠", "attention")):
        return "warn"
    return "info"

def _log_push(line: str):
    global _log_seq
    line = line.rstrip("\n")
    if not line:
        return
    mt = _LOG_TAG_RE.match(line)
    rec = {"seq": 0, "ts": time.time(), "level": _log_level(line),
           "tag": (mt.group(1) if mt else ""), "msg": line}
    with _LOG_LOCK:
        _log_seq += 1
        rec["seq"] = _log_seq
        _LOG_RING.append(rec)
    if _LOG_FILE_LOGGER is not None:
        try: _LOG_FILE_LOGGER.info(line)
        except Exception: pass

class _LogTee:
    """Duplique une sortie standard vers le vrai flux + l'anneau (ligne par ligne)."""
    def __init__(self, real):
        self._real = real
        self._buf = ""
    def write(self, s):
        try:
            self._real.write(s)
        except Exception:
            pass
        try:
            self._buf += s
            while "\n" in self._buf:
                line, self._buf = self._buf.split("\n", 1)
                _log_push(line)
        except Exception:
            self._buf = ""
        return len(s)
    def flush(self):
        try:
            self._real.flush()
        except Exception:
            pass
    def isatty(self):
        return getattr(self._real, "isatty", lambda: False)()

try:
    # Fichier tournant (logs/cinevault.log), best-effort.
    try:
        import logging, logging.handlers

        class _SafeRotatingHandler(logging.handlers.RotatingFileHandler):
            """Rotation TOLÉRANTE : sous Windows, si un 2e process (script, 2e
            instance) tient le fichier ouvert, os.rename lève WinError 32. Sans
            garde-fou, chaque ligne de log produit alors une erreur et inonde la
            console. Ici on renonce simplement à tourner et on continue d'écrire."""
            def doRollover(self):
                try:
                    super().doRollover()
                except Exception:
                    try:
                        if not self.stream:
                            self.stream = self._open()
                    except Exception:
                        self.stream = None
            def handleError(self, record):
                pass            # un journal ne doit JAMAIS casser le serveur

        _logdir = BASE / "logs"; _logdir.mkdir(exist_ok=True)
        _flog = logging.getLogger("cinevault.file")
        _flog.setLevel(logging.INFO)
        _flog.propagate = False
        _fh = _SafeRotatingHandler(
            str(_logdir / "cinevault.log"), maxBytes=2_000_000, backupCount=5,
            encoding="utf-8", delay=True)
        _fh.setFormatter(logging.Formatter("%(asctime)s %(message)s"))
        _flog.addHandler(_fh)
        _LOG_FILE_LOGGER = _flog
    except Exception:
        pass
    _sys.stdout = _LogTee(_sys.stdout)
    _sys.stderr = _LogTee(_sys.stderr)
except Exception:
    pass

# ── TV EN DIRECT (chaînes FR + info, flux résolus via yt-dlp) ──────────────────
# Enveloppé : une erreur de livetv ne doit jamais empêcher le serveur de démarrer.
try:
    from livetv import register_livetv_routes, prefetch_channels
    register_livetv_routes(app, admin_check=lambda: _is_admin(_get_user()),
                           current_user=lambda: _get_user())
    prefetch_channels()          # pré-résout les flux en fond (non bloquant)
except Exception as _lt_err:
    print(f"[livetv] non chargé : {_lt_err}")

# MUSIQUE (façon Spotify, bibliothèque D:\Musique) — idem, ne bloque pas le démarrage.
try:
    from music import register_music_routes, prefetch_music
    register_music_routes(app, admin_check=lambda: _is_admin(_get_user()),
                          current_user=lambda: _get_user())
    prefetch_music()             # scanne la biblio musique en fond (non bloquant)
except Exception as _mu_err:
    print(f"[music] non chargé : {_mu_err}")

# JAM — écouter la musique À PLUSIEURS, en même temps (web + app), file partagée.
# Purement additif : si ça échoue, le reste tourne comme avant.
try:
    from jam import register_jam_routes
    register_jam_routes(app, current_user=lambda: _get_user())
except Exception as _jam_err:
    print(f"[jam] non charge : {_jam_err}")

# RADIO EN DIRECT (contrat R2) : annuaire de radios VÉRIFIÉES (Montréal, Québec, Canada,
# France, États-Unis), morceau en cours, logos, 3 radios épinglées sur l'accueil.
# Purement additif : si ça échoue, le reste tourne comme avant.
_radio = None
try:
    import radio as _radio
    _radio.register_radio_routes(app, current_user=lambda: _get_user(),
                                 music_allowed=lambda: _lib_allowed("music"))
except Exception as _rd_err:
    _radio = None
    print(f"[radio] non charge : {_rd_err}")

# « Ajouter à ma musique » depuis la radio (R4) : l'AUDIO YouTube du titre, étiqueté, rangé
# dans la bibliothèque musique et indexé (file ytdl commune, type « track »).
try:
    import musicgrab as _musicgrab
    _musicgrab.register_routes(app, current_user=lambda: _get_user())
except Exception as _mg_err:
    print(f"[musicgrab] non charge : {_mg_err}")

# Adresse PUBLIQUE de la maison (N1) : la box change d'IP de temps en temps ; le serveur la
# surveille et l'appli la réapprend à chaque connexion (GET /api/server/addresses).
_publicip = None
try:
    import publicip as _publicip
    _publicip.register_routes(app, current_user=lambda: _get_user())
except Exception as _pi_err:
    _publicip = None
    print(f"[ip] non charge : {_pi_err}")

# Lazy-loaded singletons
_cache         = None
_tmdb          = None
_segments_db   = None        # cache/segments.db (segments à sauter, persistés)
_segments_worker = None      # worker d'analyse audio des génériques (démarré au boot)
_autopilot     = None        # pilote automatique (surveille les partages, indexe tout seul)
_user_db       = None
_lock          = threading.Lock()
_trailer_cache = {}          # "movie_123" → (ts, ttl, yt_key, candidates) — voir api_trailer
_detail_enrich = {}          # tmdb_id → (ts, ttl, extra TMDB SANS collection_movies) — voir _detail_extra

# Durées de vie des caches MÉMOIRE (cache-09) : avant, tout était gardé jusqu'au
# redémarrage, échecs compris (un hoquet TMDB effaçait studio/saga/certification
# d'une fiche pour des jours ; la rangée « Saga » gardait d'anciens chemins).
_MEM_TTL_OK   = 24 * 3600    # réponse complète
_MEM_TTL_FAIL = 10 * 60      # échec / réponse vide : on réessaie vite
_MEM_MAX_ENTRIES = 5000      # garde-fou mémoire par dict
# Réponses DÉRIVÉES de TMDB mises en cache disque par le serveur (tvcast:, tvsim:,
# epcast:) : 7 j (castings/recommandations bougent), au lieu de « à vie ».
_TMDB_DERIVED_TTL = 7 * 86400


def _mem_get(d: dict, key):
    """Valeur encore fraîche d'un cache mémoire {clé: (ts, ttl, *valeur)} ou None."""
    e = d.get(key)
    if e and time.time() - e[0] <= e[1]:
        return e
    return None


def _mem_put(d: dict, key, ttl: float, *value):
    if len(d) >= _MEM_MAX_ENTRIES:
        now = time.time()
        for k in [k for k, e in list(d.items()) if now - e[0] > e[1]]:
            d.pop(k, None)
        if len(d) >= _MEM_MAX_ENTRIES:          # encore plein : on vide le plus ancien quart
            for k, _e in sorted(list(d.items()), key=lambda kv: kv[1][0])[:_MEM_MAX_ENTRIES // 4]:
                d.pop(k, None)
    d[key] = (time.time(), ttl) + tuple(value)


def _detail_extra(tid) -> dict | None:
    """Champs TMDB enrichis d'un film (cache mémoire valide), ou None."""
    try:
        e = _mem_get(_detail_enrich, int(tid))
    except (TypeError, ValueError):
        return None
    return e[2] if e and e[2] else None


def _cached_certification(tid) -> str:
    """Classification d'âge (FR, sinon US, GB) SANS aucun appel réseau : cache mémoire
    des fiches, sinon réponse TMDB « release_dates » déjà en base (api_cache, quel que
    soit son âge). '' si inconnue — le hero de l'accueil ne doit jamais attendre TMDB."""
    ex = _detail_extra(tid)
    if ex and ex.get("certification"):
        return ex["certification"]
    try:
        from app.api.tmdb import TMDBClient as _TC
        key = _TC.cache_key(f"movie/{int(tid)}/release_dates")
    except Exception:
        try:
            key = get_tmdb().cache_key(f"movie/{int(tid)}/release_dates")
        except Exception:
            return ""
    try:
        row = get_cache().get_api_cache_row(key)
        data = json.loads(row[0]) if row and row[0] else {}
    except Exception:
        return ""
    by_cc = {e.get("iso_3166_1"): e.get("release_dates", []) for e in (data or {}).get("results", [])}
    for cc in ("FR", "US", "GB"):
        for r in by_cc.get(cc, []):
            if r.get("certification"):
                return r["certification"]
    return ""

# Clés des services externes : variable d'environnement (CV_TMDB_KEY passée par la Régie…),
# sinon clés perso de ce PC (app/core/personal_keys.py, jamais livré dans la version publique).
from app.core.api_keys import key as _api_key, tmdb_credentials as _tmdb_credentials
TMDB_API_KEY = _tmdb_credentials()[0]

SPOTIFY_CLIENT_ID     = _api_key("SPOTIFY_CLIENT_ID", "SPOTIFY_CLIENT_ID")
SPOTIFY_CLIENT_SECRET = _api_key("SPOTIFY_CLIENT_SECRET", "SPOTIFY_CLIENT_SECRET")
_spotify_token = {"token": None, "exp": 0.0}

# Shazam (RapidAPI) — reconnaissance audio des BO. ⚠️ Clé côté serveur uniquement.
SHAZAM_RAPIDAPI_KEY  = _api_key("RAPIDAPI_KEY", "SHAZAM_RAPIDAPI_KEY")
SHAZAM_RAPIDAPI_HOST = "shazam-song-recognition-api.p.rapidapi.com"

def _is_admin(user) -> bool:
    return bool(user) and get_user_db().is_administrator(user.get("id"))


def _library_tmdb_ids():
    """(movie_ids, tv_ids) présents dans la bibliothèque, pour bloquer les demandes en double.
    Seules comptent les copies ENCORE LÀ (missing=0) : un film qui n'existe plus que sur
    un disque mort doit redevenir « à demander » (cache-16), pas « Dans la bibliothèque ».
    tv_shows n'a pas de colonne missing → série présente = au moins un épisode vivant."""
    try:
        conn = get_cache()._conn()
        mids = {r[0] for r in conn.execute(
            "SELECT DISTINCT tmdb_id FROM movies WHERE tmdb_id IS NOT NULL AND tmdb_id>0 "
            "AND COALESCE(missing,0)=0")}
        tids = {r[0] for r in conn.execute(
            "SELECT DISTINCT t.tmdb_id FROM tv_shows t WHERE t.tmdb_id IS NOT NULL AND t.tmdb_id>0 "
            "AND EXISTS (SELECT 1 FROM episodes e WHERE e.show_key=t.show_key "
            "AND COALESCE(e.missing,0)=0)")}
        return mids, tids
    except Exception as e:
        print(f"[library_tmdb_ids] {e}")
        return set(), set()


def get_user_db():
    global _user_db
    if _user_db is None:
        from app.core.userdb import UserDB
        _user_db = UserDB()
    return _user_db


# ══════════════════════════════════════════════════════════════════════════════
# SÉCURITÉ DES MÉDIAS (contrat C1) — jeton, requêtes distantes, liste blanche
# ══════════════════════════════════════════════════════════════════════════════
# Le jeton de session est accepté de 3 façons, dans CET ordre :
#   1. en-tête X-Auth-Token (API web + APK, anciens APK compris) ;
#   2. paramètre ?tk=  (URL remise à <video>, ExoPlayer, Cast, téléchargeur…,
#      qui ne savent pas poser d'en-tête) ;
#   3. cookie HttpOnly cv_token (posé à la connexion : <img>/<video>/EventSource
#      du web l'envoient d'eux-mêmes, même sans &tk=).
import ipaddress as _ipaddress
import socket as _socket

_TOKEN_COOKIE = "cv_token"
_TOKEN_COOKIE_AGE = 30 * 24 * 3600          # 30 jours (= durée de vie des sessions)
_NOTSET = object()


def _token_candidates() -> list:
    """Jetons présentés par la requête, dans l'ordre de priorité (sans doublon)."""
    out: list = []
    try:
        h = (request.headers.get("X-Auth-Token") or "").strip()
        q = (request.args.get("tk") or "").strip()
        c = (request.cookies.get(_TOKEN_COOKIE) or "").strip()
        # Cookie IGNORÉ hors de la page CineVault elle-même (anti-CSRF) :
        # - requête cross-site OU same-site : un AUTRE sous-domaine du même site
        #   (ex. un autre tunnel *.trycloudflare.com) pourrait sinon déclencher une
        #   action avec la session de la famille ;
        # - méthodes non sûres (POST/DELETE…) : le web et l'APK y posent TOUJOURS
        #   X-Auth-Token ; le cookie ne sert qu'aux <video>/<img>/EventSource (GET).
        sfs = (request.headers.get("Sec-Fetch-Site") or "").lower()
        if c and (sfs not in ("", "same-origin", "none")
                  or request.method not in ("GET", "HEAD")):
            c = ""
    except RuntimeError:                     # hors requête HTTP
        return out
    for t in (h, q, c):
        if t and len(t) <= 256 and t not in out:
            out.append(t)
    return out


def _get_user():
    """Utilisateur authentifié (dict) ou None. Jeton : en-tête X-Auth-Token, puis
    ?tk=, puis cookie cv_token (contrat C1). Résultat mémorisé pour la requête
    (évite 2-3 lectures users.db quand la garde média ET la route l'appellent)."""
    cached = g.get("_cv_user", _NOTSET)
    if cached is not _NOTSET:
        return cached
    user, used = None, ""
    cands = _token_candidates()
    if cands:
        udb = get_user_db()
        for tok in cands:
            user = udb.validate_token(tok)
            if user:
                used = tok
                break
    g._cv_user = user
    g._cv_token = used
    if user:
        _remember_remote_ip(user)
    return user


def _request_token() -> str:
    """Jeton VALIDE utilisé par la requête (après _get_user), sinon ''."""
    _get_user()
    return g.get("_cv_token", "") or ""


# ══════════════════════════════════════════════════════════════════════════════
# ACCÈS AUX BIBLIOTHÈQUES PAR COMPTE (admin : Paramètres → Comptes et accès)
# Tous les comptes voient toutes les bibliothèques publiques, sauf retrait explicite par l'admin ;
# la bibliothèque privée « Autre » n'est vue que des comptes à qui l'admin l'a donnée (et de l'admin).
# ══════════════════════════════════════════════════════════════════════════════
from app.core import library_access as _libacc
from app.core import theme_music
from app.core import mixed_library
from app.core.library_preferences import LibraryPreferences, LibraryPreferenceError
from app.core import custom_libraries
from app.core.media_relocation import reconcile_moves

_library_preferences = LibraryPreferences(BASE)
_custom_catalog = custom_libraries.Catalog()
_user_libs_cache: dict = {}
_USER_LIBS_TTL = 4.0


def _libs_cache_clear() -> None:
    _user_libs_cache.clear()


def _account_library_rights(user) -> frozenset:
    """Droits sauvegardés du compte, indépendamment de la publication globale."""
    if not user:
        return frozenset()
    uid = user.get("id")
    now = time.time()
    hit = _user_libs_cache.get(uid)
    if hit and now - hit[0] < _USER_LIBS_TTL:
        return hit[1]
    try:
        overrides = get_user_db().library_overrides(uid)
    except Exception:
        overrides = {}
    res = _libacc.effective(overrides, _is_admin(user), _library_preferences.account_labels())
    _user_libs_cache[uid] = (now, res)
    return res


def _libraries_for(user) -> frozenset:
    return _account_library_rights(user) & _library_preferences.active_ids()


def _lib_allowed(lib: str, user=_NOTSET) -> bool:
    """La requête courante peut-elle accéder à la bibliothèque `lib` ? Sans compte identifié (LAN
    permissif, anciens clients sans jeton) : bibliothèques publiques permises, privées jamais."""
    if user is _NOTSET:
        user = _get_user()
    if not user:
        return lib in _libacc.IDS and lib not in _libacc.PRIVATE and lib in _library_preferences.active_ids()
    return lib in _libraries_for(user)


_lib_roots_state = {"ts": 0.0, "roots": {}}
_LIB_ORDER = ("other", "youtube", "clips", "music", "series", "movies")      # le plus spécifique d'abord
_lib_path_cache: dict = {}


def _norm_lib_root(path) -> str:
    """Racine normalisée, lecteur ENTIER accepté (« d: ») ; '' si inutilisable."""
    raw = str(path or "").strip().replace("/", "\\")
    if not raw:
        return ""
    n = os.path.normcase(os.path.normpath(raw)).rstrip("\\")
    if n.startswith("\\\\"):
        parts = n.split("\\")
        return n if len(parts) >= 4 and parts[2] and parts[3] else ""
    return n if re.match(r"^[a-z]:", n) else ""


def _library_roots() -> dict:
    """{bibliothèque: racines normalisées}, relues toutes les 2 min (ajouts faits par l'admin)."""
    st = _lib_roots_state
    if st["roots"] and time.time() - st["ts"] < 120.0:
        return st["roots"]
    from app.core.library_sources import entries, paths as _sp

    def _shares(mod, attr):
        try:
            return list(getattr(__import__(mod, fromlist=[attr]), attr))
        except Exception:
            return []
    _mu = _sys.modules.get("music")
    raw = {
        "movies": _shares("app.core.scanner", "NETWORK_SHARES"),
        "series": _shares("app.core.series_scanner", "SERIES_SHARES"),
        "music": list(getattr(_mu, "MUSIC_ROOTS", None)
                      or [getattr(_mu, "MUSIC_ROOT", None) or os.environ.get("CV_MUSIC_ROOT", r"\\MON-SERVEUR\musiques")]),
        "clips": list(getattr(_mu, "VIDEO_ROOTS", None) or [])
                 + [getattr(_mu, "VIDEO_ROOT", None) or os.environ.get("CV_MUSICVIDEO_ROOT", r"\\MON-SERVEUR\music Vidéo")],
        "youtube": list(_sp("youtube", [str(globals().get("YT_DOWNLOADS") or r"D:\CineVault\downloads")])),
        "other": list(_sp("other", [])),
    }
    for row in entries():
        if custom_libraries.is_custom_id(row['kind']) and row.get('enabled', True) and row.get('path'):
            raw.setdefault(row['kind'], []).append(row['path'])
    roots = {lib: tuple(sorted({n for n in (_norm_lib_root(r) for r in rs) if n}, key=len, reverse=True))
             for lib, rs in raw.items()}
    st["roots"], st["ts"] = roots, time.time()
    _lib_path_cache.clear()
    return roots


def _library_of_path(raw):
    """Bibliothèque d'un chemin de fichier (racines configurées, puis base pour les partages renumérotés)."""
    try:
        text = str(raw).strip().replace("/", "\\")
        norm = os.path.normcase(os.path.normpath(text))
    except Exception:
        return None
    hit = _lib_path_cache.get(norm)
    if hit is not None:
        return hit or None
    roots = _library_roots()
    lib = next((name for name, paths in roots.items() if custom_libraries.is_custom_id(name)
                and _under_roots(norm, paths)), None)
    if lib is None:
        lib = next((name for name in _LIB_ORDER if _under_roots(norm, roots.get(name, ()))), None)
    if lib in ("movies", "series") and mixed_library.is_mixed_file(norm):
        lib = "movies" if mixed_library.file_kind(norm) == "movie" else "series"
    if lib is None:
        try:
            conn = get_cache()._conn()
            if conn.execute("SELECT 1 FROM episodes WHERE file_path=? LIMIT 1", (text,)).fetchone():
                lib = "series"
            elif conn.execute("SELECT 1 FROM movies WHERE file_path=? LIMIT 1", (text,)).fetchone():
                lib = "movies"
        except Exception:
            pass
    if len(_lib_path_cache) > 20000:
        _lib_path_cache.clear()
    _lib_path_cache[norm] = lib or ""
    return lib


def _user_payload(user):
    """Compte + ses bibliothèques accessibles (les applis masquent ce qui n'est pas permis)."""
    if not user:
        return user
    out = dict(user)
    out["libraries"] = sorted(_libraries_for(user))
    return out


def _ip_obj(s: str):
    """ipaddress (IPv4 « démappée » si IPv6 ::ffff:a.b.c.d) ou None si invalide."""
    try:
        ip = _ipaddress.ip_address((s or "").strip().split("%", 1)[0])
    except ValueError:
        return None
    if ip.version == 6 and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    return ip


# Réseau LOCAL = plages privées RFC 1918, boucle locale, lien-local, IPv6 ULA.
# (Pas `ip.is_private` : il inclut aussi des plages « documentation »/réservées qui
# n'ont rien d'un LAN ; le CGNAT 100.64/10 reste lui aussi « distant ».)
_LAN_NETS = tuple(_ipaddress.ip_network(n) for n in (
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8", "169.254.0.0/16",
    "::1/128", "fc00::/7", "fe80::/10"))


def _ip_is_local(s: str) -> bool:
    """Adresse du réseau LOCAL (privée RFC 1918, boucle locale, lien-local, ULA) ?"""
    ip = _ip_obj(s)
    return ip is not None and any(ip.version == n.version and ip in n for n in _LAN_NETS)


def _behind_tunnel() -> bool:
    """Requête arrivée par le tunnel Cloudflare ? (cloudflared ajoute TOUJOURS ces
    en-têtes.)"""
    return bool(request.headers.get("CF-Connecting-IP") or request.headers.get("Cf-Ray"))


# En-têtes qu'ajoute un relais (Caddy, Nginx, Apache, Traefik…). Ils n'atteignent
# l'application que parce que waitress est réglé pour ne pas les effacer.
_PROXY_HEADERS = ("X-Forwarded-For", "X-Forwarded-Host", "X-Forwarded-Proto", "X-Real-IP", "Forwarded")


def _behind_proxy() -> bool:
    """Requête passée par un relais ? Installé à la maison, il se connecte depuis une
    adresse locale : sans ce test, tout Internet passerait pour la maison. Un relais qui
    n'ajoute AUCUN de ces en-têtes reste indétectable (Nginx nu : voir le guide)."""
    return any(request.headers.get(h) for h in _PROXY_HEADERS)


def _is_remote_request() -> bool:
    """Requête DISTANTE = passée par le tunnel ou un relais OU pair non privé. Ces
    en-têtes ne font que rendre plus strict : en forger ne donne aucun droit, et un
    client d'Internet ne peut pas se faire passer pour le LAN (le pair TCP est réel)."""
    if _behind_tunnel() or _behind_proxy():
        return True
    return not _ip_is_local(request.remote_addr or "")


def _client_ip() -> str:
    """IP RÉELLE du client, pour les journaux, les libellés LAN/distant et la clé de
    flux. Les en-têtes de proxy ne sont crus QUE si le pair est la boucle locale
    (cloudflared tourne sur ce PC) : sinon n'importe qui pourrait les forger.
    Dans X-Forwarded-For, seule la DERNIÈRE adresse vient du relais : les précédentes
    sont celles que le visiteur a bien voulu écrire."""
    peer = (request.remote_addr or "").strip()
    ip = _ip_obj(peer)
    if ip is not None and ip.is_loopback:
        for h in ("CF-Connecting-IP", "X-Forwarded-For", "X-Real-IP"):
            v = (request.headers.get(h) or "").split(",")[-1].strip()
            if _ip_obj(v) is not None:
                return v
    return peer or "?"


def _request_is_https() -> bool:
    if request.is_secure:
        return True
    if _behind_tunnel():
        return "https" in (request.headers.get("CF-Visitor") or "").lower() \
            or (request.headers.get("X-Forwarded-Proto") or "").lower() == "https"
    return False


def _set_token_cookie(resp, token: str):
    """Cookie de session HttpOnly SameSite=Lax (30 j). Sans effet pour les anciens
    clients (l'APK ne gère pas les cookies) ; pour le web, <video>/<img>/EventSource
    s'authentifient alors tout seuls."""
    try:
        resp.set_cookie(_TOKEN_COOKIE, token, max_age=_TOKEN_COOKIE_AGE, path="/",
                        httponly=True, samesite="Lax", secure=_request_is_https())
    except Exception:
        pass
    return resp


# ── Période de grâce par IP (TRANSITION anciens APK) ──────────────────────────
# Les APK déjà installés n'ajoutent PAS de jeton aux URL média (ExoPlayer, vignettes,
# Cast). À distance, ils se verraient refuser la lecture. Mais ils appellent l'API AVEC
# X-Auth-Token (accueil, fiche, sauvegarde de progression toutes les ~10 s) : on retient
# donc l'IP publique qui vient de s'authentifier, et on accepte les requêtes média SANS
# jeton venant de CETTE IP pendant une durée limitée (glissante). Un inconnu d'Internet
# (autre IP) reste refusé. CV_MEDIA_IP_GRACE=0 désactive (quand tous les APK sont à jour).
try:
    _MEDIA_IP_GRACE_S = max(0, int(os.environ.get("CV_MEDIA_IP_GRACE", str(3 * 3600))))
except ValueError:
    _MEDIA_IP_GRACE_S = 3 * 3600
_remote_ip_seen: dict = {}
_remote_ip_lock = threading.Lock()


def _grace_ip_is_reliable() -> bool:
    """Peut-on reconnaître UN visiteur à son adresse ? Pair distant direct : oui. Pair
    local (relais ou tunnel) : seulement cloudflared sur ce PC. Derrière un autre relais,
    tous les visiteurs peuvent partager la même adresse : la grâce ouvrirait à tous."""
    peer = request.remote_addr or ""
    if not _ip_is_local(peer):
        return True
    return _ip_obj(peer).is_loopback and bool(request.headers.get("CF-Connecting-IP"))


def _remember_remote_ip(user):
    if _MEDIA_IP_GRACE_S <= 0 or not user:
        return
    try:
        if not _is_remote_request() or not _grace_ip_is_reliable():
            return
        ip = _client_ip()
        if _ip_obj(ip) is None:
            return
        now = time.time()
        with _remote_ip_lock:
            _remote_ip_seen[ip] = now
            if len(_remote_ip_seen) > 2048:          # borne mémoire : purge des périmées
                for k in [k for k, t in _remote_ip_seen.items() if now - t > _MEDIA_IP_GRACE_S]:
                    _remote_ip_seen.pop(k, None)
    except Exception:
        pass


def _remote_ip_recently_authed() -> bool:
    if _MEDIA_IP_GRACE_S <= 0 or not _grace_ip_is_reliable():
        return False
    ip = _client_ip()
    with _remote_ip_lock:
        t = _remote_ip_seen.get(ip)
    return bool(t) and time.time() - t <= _MEDIA_IP_GRACE_S


def _media_auth_denied():
    """None si l'accès média est permis, sinon la réponse 401. LAN = permissif
    (anciens APK, Chromecast) ; DISTANT = compte valide exigé (contrat C1)."""
    if not _is_remote_request():
        return None
    if _get_user() or _remote_ip_recently_authed():
        return None
    return jsonify({"ok": False, "error": "auth",
                    "reason": "Connexion requise pour lire ce média à distance."}), 401


# ── Liste blanche des chemins médias ──────────────────────────────────────────
# Toute route qui ouvre un chemin fourni par le client (lecture, HLS, téléchargement,
# sous-titres, vignettes, sondes ffprobe…) n'accepte QUE des fichiers situés sous une
# racine connue : partages films/séries (configurés + ceux réellement présents en base,
# ex. anciens partages \\192.168.1.50\…), musique, clips, YouTube, sous-titres Whisper
# et caches internes. Tout le reste (C:\Windows, cache\users.db, server.py, ..\..) = 403.
_MEDIA_ROOTS_TTL = 600.0
_media_roots_state = {"ts": 0.0, "roots": (), "files": frozenset(), "internal": (), "base": ""}
_media_roots_lock = threading.Lock()
_media_path_cache: dict = {}
_MEDIA_PATH_TTL = 300.0
_media_exts_cache: dict = {}
_DOT_SEG_RE = re.compile(r"^[.\s]+$")
_DRIVE_ABS_RE = re.compile(r"^[A-Za-z]:\\")


def _norm_media_root(p) -> str:
    """Racine normalisée (normcase, sans séparateur final) ; '' si inutilisable.
    Un lecteur ENTIER (« J:\\ ») n'est jamais accepté comme racine."""
    s = str(p or "").strip().replace("/", "\\")
    if not s:
        return ""
    s = os.path.normcase(os.path.normpath(s)).rstrip("\\")
    if s.startswith("\\\\"):
        parts = s.split("\\")
        return s if len(parts) >= 4 and parts[2] and parts[3] else ""
    if not _DRIVE_ABS_RE.match(s + "\\") or len(s) <= 2:
        return ""
    return s


def _under_roots(p: str, roots) -> bool:
    for r in roots:
        if p == r or p.startswith(r + "\\"):
            return True
    return False


def _media_exts(kind: str) -> frozenset:
    got = _media_exts_cache.get(kind)
    if got is not None:
        return got
    if kind == "sub":
        exts = {".srt", ".vtt", ".ass", ".ssa", ".sub", ".smi"} | set(globals().get("_SUB_EXTS") or ())
    else:
        exts = {".mkv", ".mp4", ".m4v", ".avi", ".webm", ".mov", ".wmv", ".flv", ".ts",
                ".m2ts", ".mts", ".mpg", ".mpeg", ".vob", ".ogv", ".ogg", ".3gp", ".divx",
                ".rm", ".rmvb", ".asf", ".f4v"}
        for name in ("REMUX_EXTS", "DIRECT_EXTS", "_YT_VIDEO_EXTS"):
            exts |= set(globals().get(name) or ())
        for mod in ("app.core.scanner", "app.core.series_scanner"):
            try:
                exts |= set(getattr(_sys.modules.get(mod), "VIDEO_EXTENSIONS", ()) or ())
            except Exception:
                pass
    fz = frozenset(e.lower() for e in exts)
    _media_exts_cache[kind] = fz
    return fz


def _build_media_roots() -> dict:
    raw_roots: list = []
    try:
        from app.core.scanner import NETWORK_SHARES as _ns
    except Exception:
        _ns = []
    try:
        from app.core.series_scanner import SERIES_SHARES as _ss
    except Exception:
        _ss = []
    raw_roots += list(_ns) + list(_ss)
    # Les disques films/séries sont des disques locaux entiers (« D:\ ») : un lecteur
    # entier n'est jamais accepté comme racine générique (voir _norm_media_root), mais
    # il l'est ici car l'administrateur l'a configuré comme partage films/séries.
    # Les extensions vidéo/sous-titres restent filtrées par _media_exts.
    drive_roots = set()
    try:
        from app.core.library_sources import paths as _sp_other
        _other_src = list(_sp_other("other", []))
    except Exception:
        _other_src = []
    for _r in list(_ns) + list(_ss) + _other_src:
        _d = os.path.normcase(str(_r or "").strip().replace("/", "\\"))
        if len(_d) in (2, 3) and _d[1] == ":" and _d[0].isalpha() and _d[2:] in ("", "\\"):
            drive_roots.add(_d[:2])
    # Musique + clips : racines de music.py (déjà importé au démarrage ; on ne le
    # ré-importe pas s'il a échoué, on retombe sur ses valeurs par défaut).
    _mu = _sys.modules.get("music")
    raw_roots.extend(getattr(_mu, "MUSIC_ROOTS", None) or [getattr(_mu,"MUSIC_ROOT",None) or os.environ.get("CV_MUSIC_ROOT", r"\\MON-SERVEUR\musiques")])
    raw_roots.extend(getattr(_mu, "VIDEO_ROOTS", None) or [])
    from app.core.library_sources import paths as _source_paths
    raw_roots.extend(_source_paths("youtube", []))
    raw_roots.extend(_other_src)
    raw_roots.append(getattr(_mu, "VIDEO_ROOT", None)
                     or os.environ.get("CV_MUSICVIDEO_ROOT", r"\\MON-SERVEUR\music Vidéo"))
    raw_roots.append(str(globals().get("YT_DOWNLOADS") or r"D:\CineVault\downloads"))
    raw_roots.append(r"D:\Sous-titres")                   # sous-titres Whisper SDH
    internal = [str(_configured_hls_dir(BASE)), str(BASE / "cache" / "frames")]
    raw_roots += internal

    roots, files = set(), set()
    for r in raw_roots:
        n = _norm_media_root(r)
        if not n:
            continue
        roots.add(n)
        # Les alias déjà connus ne font aucun accès réseau sous le verrou global.
        # Un lecteur mappé est résolu à la demande, dans un processus à délai borné.
        if not n.startswith("\\\\"):
            try:
                rn = _norm_media_root(media_storage.cached_realpath(r))
                if rn:
                    roots.add(rn)
            except (OSError, ValueError):
                pass
    roots.update(drive_roots)                             # « d: » → couvre « d:\… »
    # Partages RÉELLEMENT présents en base (renumérotations MON-SERVEUR, anciens
    # partages par IP…) : racine \\hôte\partage de chaque fichier indexé. Un chemin
    # local (lecteur) n'ouvre pas tout le disque : seul le fichier exact est admis.
    try:
        conn = get_cache()._conn()
        for tbl in ("movies", "episodes"):
            for row in conn.execute(
                    f"SELECT file_path FROM {tbl} WHERE file_path IS NOT NULL AND file_path!=''"):
                s = str(row[0])
                if s.startswith("\\\\"):
                    parts = s.split("\\")
                    if len(parts) >= 5 and parts[2] and parts[3]:
                        n = _norm_media_root("\\\\" + parts[2] + "\\" + parts[3])
                        if n:
                            roots.add(n)
                else:
                    files.add(os.path.normcase(os.path.normpath(s)))
    except Exception as exc:
        print(f"[securite] racines media depuis la base : {exc}", flush=True)
    try:
        base_n = os.path.normcase(os.path.realpath(str(BASE)))
    except (OSError, ValueError):
        base_n = os.path.normcase(os.path.normpath(str(BASE)))
    return {"ts": time.time(), "roots": tuple(sorted(roots, key=len, reverse=True)),
            "files": frozenset(files),
            "internal": tuple(n for n in (_norm_media_root(i) for i in internal) if n),
            "base": base_n}


def _media_roots() -> dict:
    st = _media_roots_state
    if st["roots"] and time.time() - st["ts"] < _MEDIA_ROOTS_TTL:
        return st
    # Premier appel : on attend la construction. Ensuite, le rafraîchissement se fait
    # par UN seul thread ; les autres continuent avec l'instantané courant.
    acquired = (_media_roots_lock.acquire(timeout=.25) if not st["roots"]
                else _media_roots_lock.acquire(blocking=False))
    if not acquired:
        if not st["roots"]:
            raise media_storage.Unavailable("La bibliothèque prépare ses accès. Réessaie dans quelques secondes.")
        return st
    try:
        if not st["roots"] or time.time() - st["ts"] >= _MEDIA_ROOTS_TTL:
            st.update(_build_media_roots())
    finally:
        _media_roots_lock.release()
    return st


def _allowed_media_path(raw, kind: str = "video"):
    """Chemin média AUTORISÉ → forme résolue (realpath + normcase) ; sinon None (→ 403).
    kind : 'video' (films, épisodes, clips, YouTube) ou 'sub' (fichier de sous-titres).
    Refuse : chemin relatif ou « C:truc », '..' (et segments de points), préfixes
    \\\\?\\ et \\\\.\\, flux NTFS (« : »), extension hors liste, et tout ce qui n'est
    pas sous une racine autorisée — avant ET après résolution des liens (realpath)."""
    if not raw or not isinstance(raw, str) or len(raw) > 1024:
        return None
    ck = (raw, kind)
    hit = _media_path_cache.get(ck)
    now = time.time()
    if hit and now - hit[0] < _MEDIA_PATH_TTL:
        return hit[1]
    res = _allowed_media_path_uncached(raw, kind)
    if len(_media_path_cache) > 8192:
        _media_path_cache.clear()
    _media_path_cache[ck] = (now, res)
    return res


def _path_in_library(p: str) -> bool:
    """Chemin EXACT d'un film/épisode indexé (clé primaire → lecture instantanée).
    Seul le scan écrit ces tables : un client ne peut pas s'y ajouter."""
    if not p:
        return False
    cands = {p, p.replace("/", "\\")}
    try:
        conn = get_cache()._conn()
        for tbl in ("movies", "episodes"):
            for c in cands:
                if conn.execute(f"SELECT 1 FROM {tbl} WHERE file_path=? LIMIT 1", (c,)).fetchone():
                    return True
    except Exception:
        pass
    return False


def _allowed_media_path_uncached(raw: str, kind: str):
    s = raw.strip().replace("/", "\\")
    if not s or "\x00" in s:
        return None
    if s.startswith(("\\\\?\\", "\\\\.\\", "\\??\\")):
        return None
    if ":" in s[2:]:                                      # flux NTFS / chemin bizarre
        return None
    if s.startswith("\\\\"):
        segs = s[2:].split("\\")
        if len(segs) < 3 or not segs[0] or not segs[1]:
            return None
    elif _DRIVE_ABS_RE.match(s):
        segs = s[3:].split("\\")
    else:
        return None                                       # relatif, « C:truc », « \truc »
    if any(seg and _DOT_SEG_RE.match(seg) for seg in segs):
        return None
    if os.path.splitext(s)[1].lower() not in _media_exts(kind):
        return None
    norm = os.path.normcase(os.path.normpath(s))
    st = _media_roots()
    roots, files = st["roots"], st["files"]
    # Fichier indexé APRÈS le dernier calcul des racines (partage renuméroté puis
    # scanné : la nouvelle racine n'apparaît qu'au rafraîchissement, 10 min) → on
    # regarde la base directement (clé primaire, instantané). Sinon ces fichiers
    # neufs répondraient 403 jusqu'à 15 min (racines + cache des refus).
    indexed = False
    if not (_under_roots(norm, roots) or norm in files):
        indexed = kind == "video" and _path_in_library(raw.strip())
        if not indexed:
            return None
    try:
        rp = os.path.normcase(media_storage.realpath(s))
    except media_storage.Unavailable:
        raise                         # indisponibilité temporaire, jamais un accès non vérifié
    except (OSError, ValueError):
        rp = norm        # partage injoignable / accès refusé : la route répondra 404
    if rp.startswith("\\\\?\\"):
        return None
    if rp != norm and not (_under_roots(rp, roots) or rp in files):
        # Un lecteur mappé peut devenir une UNC. On résout aussi sa racine connue,
        # sans autoriser un lien dont la destination sort de cette racine réelle.
        aliases = tuple(_norm_media_root(media_storage.realpath(r)) for r in roots
                        if not r.startswith("\\\\") and _under_roots(norm, (r,)))
        if not _under_roots(rp, tuple(r for r in aliases if r)):
            return None
    if st["base"] and _under_roots(rp, (st["base"],)) and not _under_roots(rp, st["internal"]):
        return None      # jamais le dossier de l'app (cache\users.db, server.py…)
    return rp


# Routes qui ouvrent un chemin fourni par le client : {paramètre: type de fichier}.
# Vérifiées par _media_access_guard AVANT la route (impossible d'en oublier une ligne
# plus bas). Toute NOUVELLE route de ce genre doit être ajoutée ici.
_MEDIA_PATH_ROUTES = {
    "/api/stream":                  {"path": "video"},
    "/api/stream/check":            {"path": "video"},     # contrat C2 (sonde légère)
    "/api/hls":                     {"path": "video"},
    "/api/hls/seg":                 {"path": "video"},
    "/api/download":                {"path": "video"},
    "/api/frame":                   {"path": "video"},
    "/api/chapters":                {"path": "video"},
    "/api/duration":                {"path": "video"},
    "/api/audio-tracks":            {"path": "video"},
    "/api/quality-tracks":          {"path": "video"},
    "/api/skip-segments":           {"path": "video"},
    "/api/subtitles":               {"path": "video"},
    "/api/subtitle":                {"path": "sub", "vpath": "video"},
    "/api/subtitle/ai":             {"path": "video"},
    "/api/movies/location":         {"path": "video"},
    "/api/youtube-downloads/thumb": {"path": "video"},
    "/api/other/thumb":             {"path": "video"},     # bibliothèque privée « Autre »
}
# Médias SANS chemin (servis par identifiant) : seule l'authentification distante s'applique.
_MEDIA_AUTH_EXACT = frozenset({"/api/youtube-downloads", "/api/soundtrack/audio", "/api/movies/track-filter"})
_MEDIA_AUTH_PREFIXES = ("/api/music/stream/", "/api/music/video/stream/",
                        "/api/music/video/hls/",         # clip transcodé en HLS (lecteur web v2)
                        "/api/music/download/",          # fichier audio complet
                        "/api/music/video/thumb/",       # vignette générée par ffmpeg
                        "/api/music/yt-thumb/",          # vignette YouTube d'un clip suggéré (C-S1)
                        "/api/trailer-proxy/",
                        "/api/livetv/p/",                # relais TV en direct (navigateur)
                        "/api/livetv/cc/",               # sous-titres en direct générés par IA
                        "/api/livetv/ts/",               # retour en arrière (capture du direct)
                        "/api/livetv/rec/",              # enregistrements de la TV
                        "/api/radio/relay/")             # relais d'un flux radio (navigateur)


def _url_is_public(url: str) -> bool:
    """URL http(s) dont l'hôte ne pointe QUE vers des adresses publiques (anti-SSRF LAN)."""
    try:
        u = urllib.parse.urlsplit(url)
        if u.scheme not in ("http", "https") or not u.hostname:
            return False
        infos = _socket.getaddrinfo(u.hostname, u.port or (443 if u.scheme == "https" else 80),
                                    proto=_socket.IPPROTO_TCP)
        ips = {_ip_obj(i[4][0]) for i in infos}
        return bool(ips) and all(ip is not None and ip.is_global for ip in ips)
    except Exception:
        return False


def _migrate_watched_once():
    """UNE SEULE FOIS : reprend l'ancien « vu » GLOBAL dans le compte ADMIN (admin)
    pour ne pas perdre son historique en passant au « vu » par compte."""
    try:
        udb = get_user_db()
        if udb.any_watched():
            return                                  # déjà migré
        admin = next((u for u in udb.list_users() if _is_admin(u)), None)
        if not admin:
            return
        conn = get_cache()._conn()
        paths = set()
        for tbl in ("movies", "episodes"):
            for r in conn.execute(
                    f"SELECT file_path FROM {tbl} WHERE watch_status='watched' "
                    "AND file_path IS NOT NULL AND file_path!=''"):
                paths.add(r["file_path"])
        for p in paths:
            udb.set_watched(admin["id"], p, True)
        print(f"[watched] migration : {len(paths)} titres 'vus' repris pour {admin.get('username')}", flush=True)
    except Exception as e:
        print(f"[watched] migration echouee : {e}", flush=True)


def _migrate_favorites_once():
    """UNE SEULE FOIS (contrat C6) : les anciens favoris GLOBAUX (movies.user_favorite,
    communs à toute la famille) deviennent ceux du compte ADMIN (admin). Drapeau
    dans users.db/app_meta — PAS « la table est vide ? » : un favori ajouté entre-temps
    par un autre compte bloquerait sinon la reprise. La colonne globale n'est pas
    remise à zéro (retour arrière possible) ; elle ne sert plus qu'à l'accès anonyme."""
    try:
        udb = get_user_db()
        if udb.get_meta("favorites_migrated_v1"):
            return
        admin = next((u for u in udb.list_users() if _is_admin(u)), None)
        if not admin:
            return                                  # réessayé au prochain démarrage
        paths = get_cache().get_global_favorite_paths()
        n = udb.import_favorites(admin["id"], "movie", paths)
        udb.set_meta("favorites_migrated_v1", str(int(time.time())))
        print(f"[favoris] migration : {n} favoris globaux repris pour {admin.get('username')}", flush=True)
    except Exception as e:
        print(f"[favoris] migration echouee : {e}", flush=True)


def get_cache():
    global _cache
    if _cache is None:
        from app.core.cache import MovieCache
        _cache = MovieCache()
    return _cache


def get_tmdb():
    global _tmdb
    if _tmdb is None:
        from app.api.tmdb import TMDBClient
        _tmdb = TMDBClient(get_cache())
    return _tmdb


def get_segments_db():
    """Base des segments à sauter (récap/intro/générique/post-générique).
    Persistée : cf. app/core/segments_db.py."""
    global _segments_db
    if _segments_db is None:
        from app.core.segments_db import get_segments_db as _get
        _segments_db = _get()
    return _segments_db


def _streams_active() -> bool:
    """Quelqu'un transcode-t-il un film EN CE MOMENT ? (met le worker en pause)."""
    with _active_streams_lock:
        return len(_active_streams) > 0


def _background_should_yield():
    return media_work.background_deferred() or _streams_active()


def start_autopilot():
    """PILOTE AUTOMATIQUE : surveille les partages toutes les 10 s et indexe/enrichit
    tout seul les nouveaux films, séries et épisodes. CV_NO_AUTOPILOT=1 pour couper,
    CV_AUTOPILOT_TICK pour changer la cadence (secondes)."""
    global _autopilot
    if _autopilot is not None:
        return _autopilot
    if os.environ.get("CV_NO_AUTOPILOT") == "1":
        print("[auto] pilote automatique desactive (CV_NO_AUTOPILOT=1)", flush=True)
        return None
    try:
        from app.core.autopilot import AutoPilot
        try:
            tick = float(os.environ.get("CV_AUTOPILOT_TICK") or 10)
        except ValueError:
            tick = 10.0
        _autopilot = AutoPilot(
            roots_fn=_reachable_shares,
            scan_fn=library_scan,
            enrich_fn=_bg_enrich_all,
            is_busy=_background_should_yield,
            log=lambda m: print(str(m).encode("ascii", "replace").decode("ascii"), flush=True),
            tick_s=tick,
        )
        _autopilot.start()
        print(f"[auto] pilote automatique demarre (verification toutes les {tick:.0f}s)", flush=True)
    except Exception as e:
        print(f"[auto] pilote non demarre : {e}", flush=True)
    return _autopilot


@app.route("/api/admin/autopilot")
def api_admin_autopilot():
    """État du pilote automatique (admin)."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    if _autopilot is None:
        return jsonify({"running": False, "phase": "désactivé"})
    return jsonify(_autopilot.stats)


def start_segments_worker():
    """Démarre le worker d'analyse audio des génériques (une seule fois).
    Détecte intro / générique de fin / scène post-générique par empreinte croisée
    entre épisodes d'une même saison, saison par saison, en tâche de fond."""
    global _segments_worker
    if _segments_worker is not None:
        return _segments_worker
    if os.environ.get("CV_NO_SEGMENTS") == "1":
        print("[segments] worker désactivé (CV_NO_SEGMENTS=1)", flush=True)
        return None
    try:
        from app.core.segments_worker import SegmentsWorker
        # _reachable_shares() lance des `net use` : on met son résultat en cache court
        # (le worker le consulte à chaque tour de boucle).
        _reach_cache = {"t": 0.0, "v": True}
        def _reachable_cached():
            now = time.time()
            if now - _reach_cache["t"] > 120:
                _reach_cache["v"] = bool(_reachable_shares())
                _reach_cache["t"] = now
            return _reach_cache["v"]
        # log ASCII-safe : la console Windows (cp1252) planterait sur un titre non latin.
        def _seg_log(m):
            print(str(m).encode("ascii", "replace").decode("ascii"), flush=True)
        _segments_worker = SegmentsWorker(
            get_cache, get_segments_db,
            is_busy=_background_should_yield,
            ffmpeg=FFMPEG_PATH if _FFMPEG_OK else "ffmpeg",
            ffprobe="ffprobe",
            reachable=_reachable_cached,
            night_only=(os.environ.get("CV_SEGMENTS_NIGHT") == "1"),
            log=_seg_log,
        )
        _segments_worker.start()
        print("[segments] worker démarré (analyse audio des génériques en fond)", flush=True)
    except Exception as e:
        print(f"[segments] worker non démarré : {e}", flush=True)
    return _segments_worker


def _ep_incomplete(e: dict) -> bool:
    """Épisode dont les métadonnées manquent (titre vide/placeholder, affiche ou synopsis
    vide) — même s'il porte un titre générique « Épisode 6 »."""
    import re as _re
    t = (e.get("title") or "").strip()
    if not t or _re.match(r"^(épisode|episode)\s+\d+$", t, _re.I):
        return True
    return not (e.get("still_path") or "").strip() or not (e.get("overview") or "").strip()


def _bg_enrich_all():
    """Enrichit en fond les épisodes INCOMPLETS (titre/affiche/synopsis manquants) via
    TMDB puis TVMaze. Pour les SAISONS RÉCENTES, on ré-interroge TMDB (cache court) car
    un épisode fraîchement diffusé était souvent « Épisode 6 » sans affiche au 1er fetch,
    figé ensuite dans un cache permanent. 100 % automatique, aucune intervention."""
    try:
        from app.api.tvmaze import enrich_show_episodes
        import time as _t
        cache = get_cache()
        conn  = cache._conn()
        shows = [dict(r) for r in conn.execute(
            "SELECT show_key, name, tmdb_id, number_of_seasons FROM tv_shows ORDER BY name"
        ).fetchall()]

        for show in shows:
            sk      = show["show_key"]
            name    = show["name"]
            tmdb_id = show.get("tmdb_id") or 0
            n_seasons = show.get("number_of_seasons") or 0

            eps = cache.get_episodes_for_show(sk)
            incomplete = [e for e in eps if _ep_incomplete(e)]
            if not incomplete:
                continue

            if tmdb_id:
                try:
                    tmdb    = get_tmdb()
                    # Nombre de saisons FRAIS (fiche TMDB ≤ 24 h) : la colonne persistée au
                    # scan restait figée → une saison N+1 n'était jamais vue « récente ».
                    try:
                        det = tmdb.get_tv_details(tmdb_id, max_age=86400) or {}
                        fresh_n = int(det.get("number_of_seasons") or 0)
                        if fresh_n and fresh_n != n_seasons:
                            conn.execute("UPDATE tv_shows SET number_of_seasons=? WHERE show_key=?",
                                         (fresh_n, sk))
                            conn.commit()
                            n_seasons = fresh_n
                    except Exception:
                        pass
                    seasons = sorted({e["season_number"] for e in incomplete})
                    for sn in seasons:
                        # Saison RÉCENTE (2 dernières) → cache 12 h max pour capter les
                        # épisodes qui viennent d'être nommés/illustrés sur TMDB. Les
                        # autres : durée automatique du client TMDB (plus jamais « à vie »).
                        recent = n_seasons and sn >= (n_seasons - 1)
                        tmdb_eps = tmdb.get_tv_season(tmdb_id, sn, max_age=43200 if recent else None)
                        for te in tmdb_eps:
                            # met à jour TOUTES les copies de cet épisode (une série peut
                            # exister en 2 dossiers → 2 fichiers pour le même E06).
                            locals_ = [e for e in incomplete
                                       if e["season_number"] == sn
                                       and e["episode_number"] == te["episode_number"]]
                            for local in locals_:
                                cache.update_episode_tmdb(
                                    local["file_path"],
                                    te["title"], te["overview"], te["still_path"],
                                    te["air_date"], te["runtime"], te["vote_average"],
                                )
                                local.update({"title": te["title"], "still_path": te["still_path"],
                                              "overview": te["overview"]})
                except Exception as _e:
                    print(f"[bg_enrich] TMDB {name}: {_e}")

            # TVMaze fallback pour ce qui reste incomplet
            still = [e for e in incomplete if _ep_incomplete(e)]
            if still:
                try:
                    enrich_show_episodes(cache, name, still)
                except Exception as _e:
                    print(f"[bg_enrich] TVMaze {name}: {_e}")

    except Exception as _global:
        print(f"[bg_enrich] Erreur globale: {_global}")


# ── Journal d'accès (terminal) ───────────────────────────────────────────────
# Trace CHAQUE requête utile dans la console du serveur : IP, méthode, chemin,
# code de réponse et durée. On saute juste le bruit très volumineux (assets
# statiques + pochettes) pour garder le terminal lisible. Coupe avec CV_ACCESS_LOG=0.
_ACCESS_LOG = os.environ.get("CV_ACCESS_LOG", "1") != "0"
_LOG_SKIP = ("/static/", "/api/music/cover", "/favicon")


@app.before_request
def _access_log_start():
    # Le wrapper fichier de Waitress déplace read() dans sa boucle réseau unique.
    # Un disque lent ne doit jamais bloquer cette boucle, même pour un send_file.
    request.environ.pop("wsgi.file_wrapper", None)
    media_storage.set_playback_priority(request.path.startswith(
        ("/api/stream", "/api/hls", "/api/music/stream/", "/api/music/video/stream/",
         "/api/music/video/hls/", "/api/youtube/stream", "/api/yt-stream/",
         "/api/livetv/stream/", "/api/livetv/p/", "/api/livetv/ts/", "/api/livetv/rec/",
         "/api/radio/relay/")))
    if _ACCESS_LOG:
        g._t0 = time.monotonic()   # horloge monotone : insensible aux sauts NTP/heure


@app.teardown_request
def _storage_priority_end(_error):
    media_storage.set_playback_priority(False)
    # Les threads HTTP sont réutilisés : une erreur SQL, même interceptée par une
    # route, ne doit pas laisser la base des comptes verrouillée pour les suivants.
    if _user_db is not None:
        _user_db.rollback_pending()


from app.core.userdb import DuplicateMovieRequest, ProgressBusy


@app.errorhandler(ProgressBusy)
def _progress_busy(exc):
    # 503 explicite, jamais un succès fictif : l'APK garde son envoi hors-ligne,
    # le web sauvegarde à nouveau. Aucune interruption du flux multimédia.
    return jsonify({"ok": False, "applied": False, "status": "progress_busy",
                    "error": str(exc), "retry_after": 1}), 503, {"Retry-After": "1"}


@app.errorhandler(media_work.Busy)
def _media_work_busy(exc):
    return jsonify({"error": str(exc), "retry_after": 3}), 503, {"Retry-After": "3"}


@app.errorhandler(media_storage.Unavailable)
def _media_storage_busy(exc):
    return jsonify({"ok": False, "status": "storage_busy", "error": exc.strerror,
                    "reason": exc.strerror, "direct": False, "http": 503,
                    "retry_after": exc.retry_after}), 503, {"Retry-After": str(exc.retry_after)}


@app.errorhandler(media_stream.ReadUnavailable)
@app.errorhandler(segment_process.Unavailable)
def _media_read_busy(exc):
    return jsonify({"ok": False, "status": "storage_busy", "error": str(exc),
                    "http": 503, "retry_after": 2}), 503, {"Retry-After": "2"}


@app.route("/api/media/activity", methods=["POST"])
def _media_playback_activity():
    user = _get_user()
    if not user:
        return jsonify({"error": "Connexion requise"}), 401
    payload = request.get_json(silent=True)
    payload = payload if isinstance(payload, dict) else {}
    if payload.get("active", True):
        from app.core.restart_gate import gate
        if not gate.playback():
            return jsonify(error='Redémarrage du serveur'), 503, {'Retry-After': '5'}
    from app.core.console_activity import record as _record_activity
    _record_activity(user, payload)
    return jsonify({"ok": True})


@app.after_request
def _media_playback_budget(response):
    if response.status_code in (200, 206) and request.method == "GET" and request.path.startswith(
            ("/api/music/stream/", "/api/music/video/stream/", "/api/hls/", "/api/stream", "/api/youtube/stream")):
        if request.path != "/api/stream/check":
            media_work.touch_playback()
    session = request.args.get('cv_session')
    if session and request.path in ('/api/stream', '/api/stream/check', '/api/hls', '/api/hls/seg'):
        user = _get_user()
        if user and (request.path != '/api/hls/seg' or response.status_code >= 400):
            result = response.get_json(silent=True) if response.is_json else None
            result = result if isinstance(result, dict) else {}
            _playback_reports.record(user['id'], session, route=request.path,
                http=result.get('http', response.status_code), result=result.get('status', getattr(g, '_cv_stream_result', '')),
                mode=response.headers.get('X-Stream-Mode', result.get('mode', '')),
                ms=round((time.monotonic() - getattr(g, '_t0', time.monotonic())) * 1000))
    return response


@app.after_request
def _access_log_end(resp):
    try:
        if _ACCESS_LOG:
            p = request.path
            if not (p.startswith(_LOG_SKIP) or p.endswith((".jpg", ".png", ".webp", ".ico"))):
                dt = int((time.monotonic() - getattr(g, "_t0", time.monotonic())) * 1000)
                # IP RÉELLE (CF-Connecting-IP derrière le tunnel) : le pair seul
                # afficherait 127.0.0.1 pour tout distant.
                ip = _client_ip()
                q = ("?" + request.query_string.decode("utf-8", "ignore")) if request.query_string else ""
                # Jamais de jeton de session en clair dans les journaux (fichier + /api/admin/logs).
                q = _TK_LOG_RE.sub(r"\1tk=***", q)
                print(f"[req] {ip} {request.method} {p}{q} → {resp.status_code} ({dt} ms)", flush=True)
    except Exception:
        pass
    return resp


_TK_LOG_RE = re.compile(r"([?&])tk=[^&]*")


def _canonical_media_path(raw):
    """Repair a stale moved-file link only after checking both allowed paths."""
    from app.core.media_relocation import indexed_move, relocated_movie
    conn = get_cache()._conn()
    target = indexed_move(conn, raw) or relocated_movie(conn, raw)
    if not target:return raw
    if _allowed_media_path(raw,'video') is None or _allowed_media_path(target,'video') is None:
        return raw
    if _library_of_path(raw) != _library_of_path(target):
        return raw
    return target if media_storage.exists(target) else raw


@app.before_request
def _media_access_guard():
    """Garde d'entrée des routes MÉDIA (contrat C1), avant toute route :
    1. à distance, compte valide exigé (401) — le LAN reste permissif ;
    2. tout chemin fourni (path / vpath) doit être dans la liste blanche (403),
       LAN compris."""
    if request.method == "OPTIONS":
        return None
    p = request.path
    spec = _MEDIA_PATH_ROUTES.get(p)
    if spec is None and p not in _MEDIA_AUTH_EXACT and not p.startswith(_MEDIA_AUTH_PREFIXES):
        # (L'ancien proxy générique /api/livetv/proxy a été supprimé de livetv.py.)
        return None
    # /api/stream/check répond TOUJOURS au format C2 (le client lit status/direct
    # quel que soit le code HTTP) : même les refus de la garde en portent les champs.
    c2 = p == "/api/stream/check"
    denied = _media_auth_denied()
    if denied is not None:
        if c2:
            return jsonify({"ok": False, "error": "auth", "status": "forbidden",
                            "direct": False, "http": 401,
                            "reason": "Connexion requise pour lire ce média à distance."}), 401
        return denied
    # La préparation compte déjà comme lecture : les enrichissements et
    # téléchargements cèdent leurs ressources avant la première image.
    if p in {"/api/stream/check", "/api/stream", "/api/hls", "/api/hls/seg"} or p.startswith(
            ("/api/music/stream/", "/api/music/video/stream/", "/api/music/video/hls/",
             '/api/livetv/stream/', '/api/livetv/p/', '/api/radio/relay/')):
        from app.core.restart_gate import gate
        if not gate.playback():
            return jsonify(error='Redémarrage du serveur'), 503, {'Retry-After': '5'}
    if spec:
        for param, kind in spec.items():
            raw = request.args.get(param, "")
            if raw and _allowed_media_path(raw, kind) is None:
                print(f"[securite] 403 {p} {param}={ascii(raw[:160])} depuis {_client_ip()}",
                      flush=True)
                body = {"ok": False, "error": "forbidden", "reason": "Chemin non autorisé."}
                if c2:
                    body.update(status="forbidden", direct=False, http=403)
                return jsonify(body), 403
        # An old desktop tab may still hold the path from before a file moved.
        # Stream, HLS, audio and subtitles must all resolve to the same live copy.
        args=request.args.copy()
        changed=False
        for param,kind in spec.items():
            raw=args.get(param,'')
            if raw and kind=='video':
                target=_canonical_media_path(raw)
                if target!=raw:
                    args[param]=target;changed=True
        if changed:
            from werkzeug.datastructures import ImmutableMultiDict
            request.args=ImmutableMultiDict(args)
    return None


# Préfixes d'API → bibliothèque. Les chemins de progression (génériques, par fichier) restent libres : ils
# servent aussi à YouTube / « Autre ».
_LIB_ROUTES = (
    ("/api/music/video", "clips"),
    ("/api/music", "music"),
    ("/api/movies", "movies"),
    ("/api/series", "series"),
    ("/api/episode/", "series"),
    ("/api/youtube-downloads", "youtube"),
    ("/api/youtube/", "youtube"),
    ("/api/yt-stream/", "youtube"),
    ("/api/other", "other"),
)
_LIB_ROUTE_EXEMPT = ("/api/movies/progress", "/api/series/progress", "/api/movies/watch-status",
                     "/api/series/watch-status")
_LIB_EMPTY_LIST_ROUTES = frozenset({"/api/movies", "/api/series", "/api/youtube-downloads"})


def _route_library(path: str):
    if path.startswith(_LIB_ROUTE_EXEMPT):
        return None
    for prefix, lib in _LIB_ROUTES:
        if path.startswith(prefix):
            return lib
    return None


def _library_denied_response(lib: str, path: str):
    enabled = lib in _library_preferences.active_ids()
    body = {"ok": False, "error": "library_denied", "library": lib, "label": _libacc.label(lib),
            "reason": "L'accès à cette bibliothèque est désactivé pour ton compte." if enabled
            else "Cette bibliothèque est désactivée sur le serveur."}
    if path == "/api/stream/check":                       # contrat C2 : status / direct / http
        body.update(status="forbidden", direct=False, http=403)
    return jsonify(body), 403


@app.before_request
def _library_access_guard():
    """Refuse (403) tout ce qui touche une bibliothèque non permise au compte : routes dédiées
    (films, séries, musique, clips, YouTube, Autre) ET fichiers servis par chemin (flux, HLS, vignettes…)."""
    if request.method == "OPTIONS":
        return None
    p = request.path
    if not p.startswith("/api/"):
        return None
    lib = _route_library(p)
    spec = _MEDIA_PATH_ROUTES.get(p)
    if lib is None and spec is None:
        return None
    user = _get_user()
    if lib is not None and not _lib_allowed(lib, user):
        if request.method == "GET" and p in _LIB_EMPTY_LIST_ROUTES:
            return jsonify([])                           # l'appli affiche simplement une section vide
        return _library_denied_response(lib, p)
    if spec:
        for param in spec:
            raw = request.args.get(param, "")
            if not raw:
                continue
            owner = _library_of_path(raw)
            if owner and not _lib_allowed(owner, user):
                return _library_denied_response(owner, p)
    return None


# Réponses qui mélangent plusieurs bibliothèques : on en retire ce que le compte n'a pas le droit de voir.
_LIB_FILTERED_ROUTES = ("/api/home", "/api/favorites", "/api/in-progress", "/api/essentials", "/api/most-watched",
                        "/api/trending", "/api/new-content", "/api/recommendations", "/api/users/",
                        "/api/me/history", "/api/me/profile-full")
_LIB_COLLECTIONS = {
    '/api/home': {'movies': {'featured', 'new_movies', 'top_rated', 'by_genre', 'genres', 'top10'},
                  'series': {'new_shows', 'new_episodes', 'top10_shows'}},
    '/api/favorites': {'movies': {'movies'}, 'series': {'shows'}},
    '/api/trending': {'movies': {'movies'}, 'series': {'shows'}},
    '/api/new-content': {'movies': {'movies'}, 'series': {'episodes'}},
}


def _lib_item_denied(item, denied) -> bool:
    if not isinstance(item, dict):
        return False
    fp = item.get("file_path") or item.get("path")
    if isinstance(fp, str) and len(fp) > 3 and (fp[1:2] == ":" or fp.startswith("\\\\")):
        lib = _library_of_path(fp)
        if lib and lib in denied:
            return True
    return "series" in denied and bool(item.get("show_key"))


def _lib_strip(obj, denied):
    if isinstance(obj, list):
        return [_lib_strip(v, denied) for v in obj if not _lib_item_denied(v, denied)]
    if isinstance(obj, dict):
        return {k: _lib_strip(v, denied) for k, v in obj.items()}
    return obj


def _lib_strip_response(body, path, denied, unpublished):
    fields = _LIB_COLLECTIONS.get(path)
    if fields and isinstance(body, dict):
        for library in unpublished:
            for name in fields.get(library, ()):
                if name in body:
                    body[name] = {} if isinstance(body[name], dict) else []
    body = _lib_strip(body, denied)
    if isinstance(body, dict) and path == '/api/favorites':
        body['count'] = len(body.get('movies', ())) + len(body.get('shows', ()))
    elif isinstance(body, dict) and path == '/api/new-content':
        body['total'] = len(body.get('movies', ())) + len(body.get('episodes', ()))
    return body


def _library_filter(resp):
    # (enregistré APRÈS _gzip_text : les after_request s'exécutent en ordre inverse, donc il voit le JSON non compressé)
    try:
        if request.method != "GET" or resp.status_code != 200 or resp.mimetype != "application/json":
            return resp
        p = request.path
        if not p.startswith(_LIB_FILTERED_ROUTES):
            return resp
        user = _get_user()
        active = _library_preferences.active_ids()
        allowed = active & _account_library_rights(user) if user else active & (set(_libacc.IDS) - _libacc.PRIVATE)
        roots = _library_roots()
        private = _libacc.PRIVATE | (set(roots) - set(_libacc.IDS))
        denied = set(_libacc.IDS) - allowed
        # « Autre » (privée) n'apparaît JAMAIS dans ces listes — Reprendre, accueil, Ma liste, historique des
        # membres — pour personne, même le compte qui y a droit : elle reste à part, dans sa propre page.
        denied |= private
        body = resp.get_data(as_text=True)
        if denied <= private:                    # cas courant : on ne parse que si un chemin privé y figure
            private_roots = (path for lib in private for path in roots.get(lib, ()))
            low = body.lower()
            if not any(r + "\\\\" in low for r in private_roots):
                return resp
        unpublished = set(_libacc.IDS) - active
        resp.set_data(json.dumps(_lib_strip_response(json.loads(body), p, denied, unpublished), ensure_ascii=False))
    except Exception as exc:
        print(f"[bibliotheques] filtre : {exc}", flush=True)
    return resp


@app.after_request
def _auth_cookie_sync(resp):
    """Session web déjà ouverte AVANT l'arrivée du cookie : dès qu'un appel API
    s'authentifie par l'en-tête X-Auth-Token, on (re)pose le cookie cv_token. Les
    <video>/<img>/EventSource du web s'authentifient ensuite tout seuls (distant)."""
    try:
        user = g.get("_cv_user", None)
        tok = g.get("_cv_token", "") or ""
        ua = request.headers.get("User-Agent") or ""
        if (user and tok and request.headers.get("X-Auth-Token", "").strip() == tok
                and request.cookies.get(_TOKEN_COOKIE) != tok
                and not ua.startswith("Dart/")):          # l'APK (Dio) ignore les cookies
            _set_token_cookie(resp, tok)
    except Exception:
        pass
    return resp


# ── SPA entry point ──────────────────────────────────────────────────────────
# Politique de cache navigateur des fichiers web (cache-15 / WC-15) :
#   • /static/…?v=XXX (CSS/JS versionnés par index.html) → IMMUABLE 1 an : le
#     navigateur ne les redemande même plus. Un changement = nouveau ?v= dans
#     index.html, donc nouvelle URL ⇒ ⚠️ toute modif d'un CSS/JS DOIT changer son ?v=.
#   • index.html (« / ») et /static/ non versionné (vendor, uploads, imports ES) →
#     « no-cache » + ETag/Last-Modified : revalidé à CHAQUE chargement, réponse 304
#     sans corps si rien n'a changé (plus jamais de JS/CSS périmé, sans tout
#     retélécharger comme le faisait l'ancien no-store).
_STATIC_IMMUTABLE = "public, max-age=31536000, immutable"


@app.after_request
def _static_cache_headers(resp):
    """En-têtes de cache des fichiers web (voir politique ci-dessus)."""
    try:
        p = request.path
        if not (p == "/" or p.startswith("/static/")):
            return resp
        for h in ("Pragma", "Expires"):
            resp.headers.pop(h, None)
        versioned = (p.startswith("/static/") and bool(request.args.get("v"))
                     and resp.status_code in (200, 206, 304))
        if versioned:
            resp.headers["Cache-Control"] = _STATIC_IMMUTABLE
        else:
            # 404 inclus : un fichier absent ne doit pas rester « absent » en cache.
            resp.headers["Cache-Control"] = "no-cache"
    except Exception:
        pass
    return resp


# ── Compression gzip des réponses TEXTE (JSON d'API + HTML/CSS/JS) ───────────
# Catalogue films ~1 Mo → ~150 Ko ; style.css 481 Ko + app.js 340 Ko → ~1/5. Les
# fichiers statiques passent par send_file (direct_passthrough=True) : on les lit
# explicitement et on garde leur version compressée EN MÉMOIRE par (chemin, ETag),
# pour ne pas regzipper 480 Ko à chaque visite. JAMAIS : vidéo/audio/image, flux
# générés (SSE, /api/stream…), réponses partielles (Range/206), HEAD, 304.
# (flask-compress est installé mais écarté : il compresse aussi les 206 et les
# réponses en flux, ce qui casserait la lecture par plages et les SSE.)
import gzip as _gzip_mod
_GZ_TYPES = frozenset((
    "application/json", "text/css", "text/javascript", "application/javascript",
    "application/x-javascript", "text/html", "text/plain", "image/svg+xml",
    "application/manifest+json", "text/xml", "application/xml",
))
_GZ_MIN = 1024
_GZ_FILE_MAX = 8 * 1024 * 1024          # au-delà on sert tel quel (fichier atypique)
_GZ_SKIP_PREFIXES = ("/api/stream", "/api/hls", "/api/download", "/api/frame",
                     "/api/music/stream", "/api/music/cover")
_GZ_CACHE: "_collections.OrderedDict[tuple, bytes]" = _collections.OrderedDict()
_GZ_CACHE_MAX = 48 * 1024 * 1024        # 48 Mo de statiques compressés en mémoire, LRU
_gz_cache_bytes = 0
_GZ_LOCK = threading.Lock()


def _accepts_gzip() -> bool:
    """Accept-Encoding contient gzip (ou *) avec q > 0."""
    for part in (request.headers.get("Accept-Encoding") or "").split(","):
        tok, _, q = part.strip().partition(";")
        if tok.strip().lower() in ("gzip", "*"):
            q = q.strip().lower()
            if q.startswith("q="):
                try:
                    return float(q[2:]) > 0
                except ValueError:
                    return False
            return True
    return False


def _gz_cache_get(key):
    with _GZ_LOCK:
        v = _GZ_CACHE.get(key)
        if v is not None:
            _GZ_CACHE.move_to_end(key)
        return v


def _gz_cache_put(key, data: bytes):
    global _gz_cache_bytes
    if len(data) > _GZ_CACHE_MAX // 4:
        return
    with _GZ_LOCK:
        old = _GZ_CACHE.pop(key, None)
        if old is not None:
            _gz_cache_bytes -= len(old)
        _GZ_CACHE[key] = data
        _gz_cache_bytes += len(data)
        while _gz_cache_bytes > _GZ_CACHE_MAX and _GZ_CACHE:
            _k, _v = _GZ_CACHE.popitem(last=False)
            _gz_cache_bytes -= len(_v)


def _gz_cache_clear() -> int:
    global _gz_cache_bytes
    with _GZ_LOCK:
        n = len(_GZ_CACHE)
        _GZ_CACHE.clear()
        _gz_cache_bytes = 0
    return n


@app.after_request
def _gzip_text(resp):
    """Compresse en gzip les réponses texte > 1 Ko quand le client l'accepte.
    Content-Encoding/Length/Vary = en-têtes END-TO-END (OK waitress)."""
    try:
        # POST inclus (l'ancien _gzip_json compressait déjà /api/progress/batch & co) ;
        # jamais HEAD (pas de corps : un Content-Length « gzip » serait faux).
        if resp.status_code != 200 or request.method not in ("GET", "POST"):
            return resp
        if (resp.mimetype or "").lower() not in _GZ_TYPES:
            return resp
        if "Content-Encoding" in resp.headers or request.path.startswith(_GZ_SKIP_PREFIXES):
            return resp
        resp.vary.add("Accept-Encoding")          # les caches doivent distinguer les 2 versions
        if request.headers.get("Range") or not _accepts_gzip():
            return resp
        if resp.is_streamed and not resp.direct_passthrough:
            return resp                           # générateur (SSE, flux) : jamais bufferisé
        is_file = bool(resp.direct_passthrough)
        if is_file:
            clen = resp.content_length
            if clen is None or clen <= _GZ_MIN or clen > _GZ_FILE_MAX:
                return resp
        etag, _weak = resp.get_etag()
        ckey = (request.path, etag) if (is_file and etag) else None
        comp = _gz_cache_get(ckey) if ckey else None
        if comp is None:
            resp.direct_passthrough = False       # sinon get_data() refuse (send_file)
            data = resp.get_data()
            if len(data) <= _GZ_MIN:
                return resp
            comp = _gzip_mod.compress(data, compresslevel=6)
            if len(comp) >= len(data):
                return resp
            if ckey:
                _gz_cache_put(ckey, comp)
        else:
            old = resp.response
            resp.direct_passthrough = False
            try:
                close = getattr(old, "close", None)
                if close:
                    close()                       # on ne lit pas le fichier : on le ferme
            except Exception:
                pass
        resp.set_data(comp)
        resp.headers["Content-Encoding"] = "gzip"
        resp.headers["Content-Length"] = str(len(comp))
        resp.headers.pop("Accept-Ranges", None)   # les plages portent sur la version brute
        if etag:
            # ETag FAIBLE (comme nginx) : même contenu, autre encodage ; send_file
            # compare If-None-Match en mode faible → la revalidation 304 marche.
            resp.set_etag(etag, weak=True)
    except Exception:
        pass
    return resp


app.after_request(_library_filter)     # APRÈS _gzip_text → exécuté AVANT lui (ordre inverse)


@app.route("/v2")
@app.route("/v2/")
def index_v2():
    """Nouvelle interface web (aperçu) : static/v2. L'ancienne reste sur « / »."""
    return make_response(send_from_directory(str(STATIC / "v2"), "index.html"))


@app.route("/api/features")
def api_features():
    """Offre du serveur et options activées. Base des futures options « CinéVault Plus » :
    aujourd'hui tout est gratuit et rien n'est verrouillé (plan « free »)."""
    return jsonify({"plan": "free", "features": {
        "offline_downloads": False, "remote_relay": False, "family_controls": False,
        "auto_subtitles": False, "advanced_stats": False,
    }})


@app.route("/")
def index():
    # « no-cache » (+ ETag) posé par _static_cache_headers : toujours revalidé,
    # mais 304 sans corps quand index.html n'a pas changé.
    return make_response(send_from_directory(str(STATIC), "index.html"))


@app.get('/cv-notifications-sw.js')
def notifications_worker_script():
    response = send_from_directory(str(STATIC / 'js'), 'notifications-sw.js')
    response.headers['Cache-Control'] = 'no-cache'
    return response


# ── Movies ───────────────────────────────────────────────────────────────────

def _quality_score(file_path: str) -> int:
    """Rank file quality by resolution keywords in the path (higher = better)."""
    name = (file_path or "").lower()
    if any(k in name for k in ("2160p", "4k", "uhd", "4klight")): return 4
    if "1080p" in name: return 3
    if "720p" in name:  return 2
    return 1


def _copy_rank(m: dict) -> tuple:
    """Rang d'une COPIE d'un film pour choisir celle que l'app sert : la définition
    RÉELLE mesurée (video_height) d'abord, le nom du fichier ensuite. Avant, seul le
    nom comptait : « Film (2019).avi » (384 lignes) passait devant la copie 1080p
    « Film (2019).mkv » parce qu'aucun des deux noms ne disait « 1080p »."""
    fp = m.get("file_path", "")
    s = _quality_score(fp)
    h = int(m.get("height") or m.get("video_height") or 0)
    return (h or {4: 2160, 3: 1080, 2: 720}.get(s, 0), s)


def _quality_from_height(h: int) -> str:
    """Libellé à partir de la VRAIE hauteur de l'image (source de vérité)."""
    if h >= 2000: return "4K"
    if h >= 1400: return "1440p"
    if h >= 1000: return "1080p"
    if h >= 680:  return "720p"
    if h >= 440:  return "480p"
    if h > 0:     return "SD"
    return ""


def _quality_label(file_path: str, height: int = 0) -> str:
    """Libellé de qualité : 4K / 1440p / 1080p / 720p / 480p / SD.

    La HAUTEUR RÉELLE (mesurée par ffprobe et stockée en base) prime : le nom de
    fichier ment souvent (un « 1080p » qui est en fait du 720p, ou aucun marqueur du
    tout — ce qui affichait « SD » sur des films parfaitement HD). Le nom ne sert plus
    que de repli tant que le fichier n'a pas été mesuré."""
    if height and height > 0:
        return _quality_from_height(height)
    name = (file_path or "").lower()
    if any(k in name for k in ("2160p", "4k", "uhd", "4klight")): return "4K"
    if "1440p" in name: return "1440p"
    if "1080p" in name: return "1080p"
    if "720p" in name:  return "720p"
    if "480p" in name:  return "480p"
    return ""            # inconnu → pas de badge (mieux qu'un « SD » faux)


def _is_junk_entry(name: str, path: str) -> bool:
    """Écarte les entrées parasites du système de fichiers (corbeille, .bin…)
    qui auraient pu être indexées par un ancien scan."""
    s = f"{name or ''} {path or ''}".upper()
    name = (name or "").strip()
    return (
        "$RECYCLE" in s
        or "RECYCLE.BIN" in s
        or "SYSTEM VOLUME INFORMATION" in s
        or "FOUND.000" in s
        or name.startswith("$")
        or name.startswith("#")
        or (path or "").lower().endswith(".bin")
    )


def _added_at_of(row: dict):
    """added_at (int, s unix) d'une ligne films/épisodes, None si encore inconnu."""
    try:
        v = int(row.get("added_at") or 0)
    except (TypeError, ValueError):
        v = 0
    return v if v > 0 else None


def _added_ts(row: dict) -> float:
    """Horodatage d'ajout pour TRIER les nouveautés : added_at, sinon cached_at
    (ISO, réécrit à chaque rescan : simple repli tant que le rattrapage tourne)."""
    v = _added_at_of(row)
    if v:
        return float(v)
    try:
        from datetime import datetime as _dt
        return _dt.fromisoformat(str(row.get("cached_at") or "")).timestamp()
    except (TypeError, ValueError):
        return 0.0


def _get_movies_list() -> list:
    """Liste des films RÉELLEMENT servis (après filtre déchet + dédoublonnage tmdb_id) —
    factorisé pour que /api/library-stats compte EXACTEMENT ce qui est servi ailleurs
    (sinon les deux affichent des nombres différents, ce qui perd l'utilisateur)."""
    cache = get_cache()
    movies = cache.get_all_movies()
    # Lightweight list (no overview/cast to keep payload small)
    result = []
    for m in movies:
        if _is_junk_entry(m.get("title") or m.get("title_guess", ""), m.get("file_path", "")):
            continue
        result.append({
            "file_path":     m.get("file_path", ""),
            "title":         m.get("title") or m.get("title_guess", ""),
            "year":          m.get("year", 0),
            "tmdb_id":       m.get("tmdb_id", 0),
            "poster_path":   m.get("poster_path", ""),
            "backdrop_path": m.get("backdrop_path", ""),
            "vote_average":  round(float(m.get("vote_average") or 0), 1),
            "genres":        _parse_json(m.get("genres", "[]")),
            "watch_status":  m.get("watch_status", ""),
            "favorite":      bool(m.get("favorite", 0) or m.get("user_favorite", 0)),
            "source_name":   m.get("source_name", ""),
            # Liste de ~1 600 films : synopsis coupé proprement (fin de phrase, sinon
            # fin de mot + « … »), jamais au milieu d'un mot. Texte complet : fiche.
            "overview":      _clip_overview(m.get("overview") or "", 300),
            "runtime":       m.get("runtime", 0),
            "cached_at":     m.get("cached_at", ""),
            # Date d'ajout RÉELLE (s unix, 1re vue du fichier) — badge NOUVEAU < 14 j.
            # null = pas encore connue (rattrapage en fond) → repli client sur cached_at.
            "added_at":      _added_at_of(m),
            "filename":      m.get("filename", ""),
            "title_guess":   m.get("title_guess", ""),
            "height":        int(m.get("video_height") or 0),
            "quality":       _quality_label(m.get("file_path", ""), int(m.get("video_height") or 0)),
        })

    # ── Deduplicate by tmdb_id: keep highest-quality file ───────────────────
    seen_tmdb: dict = {}   # tmdb_id → index in deduped
    deduped  : list = []
    for m in result:
        tid = m.get("tmdb_id")
        if not tid:
            deduped.append(m)
            continue
        if tid not in seen_tmdb:
            seen_tmdb[tid] = len(deduped)
            deduped.append(m)
        else:
            existing_idx = seen_tmdb[tid]
            existing     = deduped[existing_idx]
            # Date d'ajout du FILM = celle de sa copie la plus ancienne (une 2e version
            # ne le fait pas repasser « NOUVEAU »).
            _ad = [x for x in (m.get("added_at"), existing.get("added_at")) if x]
            if _ad:
                m["added_at"] = existing["added_at"] = min(_ad)
            if _copy_rank(m) > _copy_rank(existing):
                deduped[existing_idx] = m  # upgrade to better file
                # preserve user data from whichever copy has it
                if not m.get("watch_status") and existing.get("watch_status"):
                    deduped[existing_idx]["watch_status"] = existing["watch_status"]
                if not m.get("favorite") and existing.get("favorite"):
                    deduped[existing_idx]["favorite"] = True

    return deduped


@app.route("/api/movies")
def api_movies():
    _ensure_added_at_backfill()
    movies = _get_movies_list()
    user = _get_user()
    if user:
        # « Vu » et « Ma liste » PROPRES À CE COMPTE, résolus par chemin ET par
        # tmdb_id (la copie servie n'est pas forcément celle qu'on a regardée/ajoutée).
        marks = _user_movie_marks(user["id"])
        for m in movies:
            _annotate_movie(m, marks)
    return jsonify(movies)


@app.get("/api/movies/missing")
def api_missing_movies():
    q = request.args.get("q", "").strip()[:200]
    return jsonify(search_missing(get_cache()._conn(), q, _is_junk_entry))


def _split_unc(path: str) -> dict:
    r"""\\192.168.1.50\Films3\1996\Film.mkv → {disk:'Films3', folder:'1996', file:'Film.mkv'}."""
    p = (path or "").replace("/", "\\").strip("\\")
    parts = [x for x in p.split("\\") if x]
    if len(parts) >= 2 and parts[0].count(".") == 3:      # \\host\share\...
        disk = parts[1]
        rest = parts[2:]
    else:
        disk = parts[0] if parts else ""
        rest = parts[1:]
    file = rest[-1] if rest else ""
    folder = "\\".join(rest[:-1]) if len(rest) > 1 else (rest[0] if rest and not file else "")
    if rest and file:
        folder = "\\".join(rest[:-1])
    return {"disk": disk, "folder": folder, "file": file}


def _human_size(n: int) -> str:
    if not n or n <= 0:
        return ""
    for unit in ("o", "Ko", "Mo", "Go", "To"):
        if n < 1024:
            return f"{n:.0f} {unit}" if unit == "o" else f"{n:.1f} {unit}"
        n /= 1024.0
    return f"{n:.1f} To"


def _safe_size(path: str) -> int:
    """Taille d'un fichier (0 si injoignable). Ne bloque pas si le disque est absent."""
    try:
        if os.path.exists(path):
            return os.path.getsize(path)
    except OSError:
        pass
    return 0


_catalogue_probe_slot = threading.Lock()


def _movie_copy_rows(conn, path, user):
    seed = conn.execute(
        "SELECT tmdb_id FROM movies WHERE file_path=? AND COALESCE(missing,0)=0", (path,)
    ).fetchone()
    if not seed or not _lib_allowed(_library_of_path(path) or "movies", user):
        return []
    column, value = ("tmdb_id", seed["tmdb_id"]) if seed["tmdb_id"] else ("file_path", path)
    rows = conn.execute(
        f"SELECT file_path,title,video_height,original_language FROM movies WHERE {column}=? "
        "AND COALESCE(missing,0)=0 ORDER BY file_path", (value,)
    ).fetchall()
    return [row for row in rows if not _is_junk_entry(row["title"], row["file_path"])
            and _lib_allowed(_library_of_path(row["file_path"]) or "movies", user)]


def _movie_copy_metadata(conn, row, *, catalogue=False):
    from app.core import movie_editions

    path = row["file_path"]
    try:
        safe_path = _allowed_media_path(path, "video")
        if not safe_path:
            return None, "unavailable", 0
        signature = _file_sig(safe_path)
    except media_storage.Unavailable:
        return None, "unavailable", 0
    if not signature:
        return None, "unavailable", 0
    cached = movie_editions.cached_probe(conn, path, signature)
    if cached is not None:
        return movie_editions.summarize(cached, row["original_language"]), "ready", signature[0]
    if catalogue and (_background_should_yield() or not _catalogue_probe_slot.acquire(blocking=False)):
        return None, "deferred", signature[0]
    try:
        probe = _probe_all(safe_path, low_priority=catalogue)
    except media_storage.Unavailable:
        return None, "unavailable", 0
    finally:
        if catalogue:
            _catalogue_probe_slot.release()
    if not probe["ok"] or not probe["video"]["codec"]:
        return None, "unavailable", signature[0]
    streams = movie_editions.store_probe(conn, path, signature, probe)
    return movie_editions.summarize(streams, row["original_language"]), "ready", signature[0]


@app.route("/api/movies/location")
def api_movie_location():
    """Emplacement et métadonnées de chaque copie présente et accessible."""
    fp = request.args.get("path", "")
    if not fp:
        return jsonify({})
    conn = get_cache()._conn()
    versions = []
    for row in _movie_copy_rows(conn, fp, _get_user()):
        path = row["file_path"]
        metadata, status, size = _movie_copy_metadata(conn, row)
        if not size:
            continue
        location = _split_unc(path)
        versions.append({
            "file_path": path, "filename": location["file"], "disk": location["disk"],
            "folder": location["folder"], "size": _human_size(size), "size_bytes": size,
            "quality": _quality_from_height(row["video_height"] or 0),
            "metadata_status": status, **(metadata or {}),
        })
    versions.sort(key=lambda v: (v.get("width", 0), v.get("height", 0), v["size_bytes"]), reverse=True)
    selected = next((v for v in versions if v["file_path"] == fp), {})
    return jsonify({**_split_unc(fp), "size": selected.get("size", ""),
                    "size_bytes": selected.get("size_bytes", 0),
                    "versions": versions, "copies": len(versions)})


@app.get("/api/admin/movie-duplicates")
def api_admin_movie_duplicates():
    """List indexed duplicate films without touching their drives."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify(error="forbidden"), 403
    offset = request.args.get("offset", 0, type=int)
    if not 0 <= offset <= 10000:
        return jsonify(error="Page invalide."), 400
    query = request.args.get("q", "").strip()[:120]
    conn = get_cache()._conn()
    groups = conn.execute(
        "SELECT tmdb_id, MIN(title) AS title, MAX(year) AS year FROM movies "
        "WHERE tmdb_id>0 AND COALESCE(missing,0)=0 GROUP BY tmdb_id "
        "HAVING COUNT(*)>1 AND INSTR(LOWER(MIN(title)),LOWER(?))>0 "
        "ORDER BY title COLLATE NOCASE,tmdb_id LIMIT 25 OFFSET ?", (query, offset)
    ).fetchall()
    result = []
    for group in groups[:24]:
        rows = conn.execute(
            "SELECT file_path,title FROM movies WHERE tmdb_id=? AND COALESCE(missing,0)=0",
            (group["tmdb_id"],),
        )
        paths = [row["file_path"] for row in rows if not _is_junk_entry(row["title"], row["file_path"])
                 and _lib_allowed(_library_of_path(row["file_path"]) or "movies", user)]
        if len(paths) > 1:
            result.append({"tmdb_id": group["tmdb_id"], "title": group["title"], "year": group["year"],
                           "copies": len(paths), "path": paths[0]})
    return jsonify(groups=result, next_offset=offset + 24 if len(groups) > 24 else None)


@app.post("/api/movies/track-filter")
def api_movie_track_filter():
    """Match all selected flags against the SAME accessible copy of each film."""
    from app.core.movie_editions import TRACK_FILTERS

    if (request.content_length or 0) > 256 * 1024:
        return jsonify(error="Trop de chemins."), 413
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        return jsonify(error="Filtres invalides."), 400
    paths, filters, cursor = data.get("paths"), data.get("filters"), data.get("cursor", 0)
    if (not isinstance(paths, list) or not 0 < len(paths) <= 48
            or any(not isinstance(p, str) or not p or len(p) > 1024 for p in paths)
            or not isinstance(filters, list) or len(filters) > len(TRACK_FILTERS)
            or any(not isinstance(f, str) or f not in TRACK_FILTERS for f in filters)
            or type(cursor) is not int or not 0 <= cursor < len(paths)):
        return jsonify(error="Filtres ou chemins invalides."), 400
    conn, user = get_cache()._conn(), _get_user()
    matches, facets = [], {}
    unchecked = retry_after = 0
    deadline = time.monotonic() + 1.5
    while cursor < len(paths):
        path = paths[cursor]
        uncertain = deferred = False
        for row in _movie_copy_rows(conn, path, user):
            metadata, status, _size = _movie_copy_metadata(conn, row, catalogue=True)
            if metadata and all(metadata["flags"][flag] for flag in filters):
                matches.append(path)
                facets[path] = {
                    "width": metadata["width"], "height": metadata["height"], "quality": metadata["quality"],
                    "hdr": metadata["hdr"] or "SDR",
                    "audio": [label for track in metadata["audio"]
                              if (label := ("VFQ" if track["vfq"] else track.get("lang"))) and label != "und"],
                }
                break
            uncertain |= status == "unavailable"
            deferred |= status == "deferred"
        else:
            if deferred:
                retry_after = 4
                break
            unchecked += int(uncertain)
        cursor += 1
        if time.monotonic() >= deadline:
            break
    return jsonify(matches=matches, facets=facets, next_cursor=cursor if cursor < len(paths) else None,
                   unchecked=unchecked, retry_after=retry_after)


@app.route("/api/me/catalog-searches", methods=["GET", "POST", "DELETE"])
def api_catalog_searches():
    from app.core import movie_editions

    user = _get_user()
    if not user:
        return jsonify(error="auth"), 401
    if request.headers.get("X-CV-User-ID", str(user["id"])) != str(user["id"]):
        return jsonify(error="account_changed"), 409
    conn, uid = get_user_db()._conn(), user["id"]
    if request.method == "POST":
        if (request.content_length or 0) > 8192:
            return jsonify(error="Recherche trop longue."), 413
        try:
            movie_editions.pin_search(conn, uid, request.get_json(silent=True))
        except ValueError as exc:
            return jsonify(error=str(exc)), 400
    elif request.method == "DELETE":
        movie_editions.unpin_search(conn, uid, request.args.get("id", ""))
    return jsonify(searches=movie_editions.list_pinned(conn, uid)), {"Cache-Control": "private, no-store"}


@app.route("/api/series/location")
def api_series_location():
    """Disque + dossier + POIDS TOTAL (somme des épisodes présents) d'une série."""
    key = request.args.get("key", "")
    if not key:
        return jsonify({})
    cache = get_cache()
    disks, folder, total, n = set(), "", 0, 0
    try:
        # tous les show_key du même tmdb_id (série en plusieurs dossiers)
        tid = 0
        row = cache._conn().execute("SELECT tmdb_id FROM tv_shows WHERE show_key=?", (key,)).fetchone()
        if row:
            tid = row["tmdb_id"] or 0
        keys = [key]
        if tid:
            keys = [r["show_key"] for r in cache._conn().execute(
                "SELECT show_key FROM tv_shows WHERE tmdb_id=?", (tid,))] or [key]
        ph = ",".join("?" * len(keys))
        for e in cache._conn().execute(
                f"SELECT file_path, smb_share FROM episodes WHERE show_key IN ({ph}) "
                f"AND COALESCE(missing,0)=0", keys):
            loc = _split_unc(e["smb_share"] or e["file_path"])
            if loc["disk"]:
                disks.add(loc["disk"])
            if not folder and loc["folder"]:
                folder = loc["folder"].split("\\")[0]
            sz = _safe_size(e["file_path"])
            if sz:
                total += sz; n += 1
    except Exception:
        pass
    return jsonify({"disks": sorted(disks), "folder": folder,
                    "size": _human_size(total), "size_bytes": total, "episodes_sized": n})


@app.route("/api/movies/detail")
def api_movie_detail():
    fp = request.args.get("path", "")
    if not fp:
        return abort(400)
    fp = _canonical_media_path(fp)
    cache = get_cache()
    m = cache.get_movie(fp)
    if not m:
        return abort(404)
    d = dict(m)
    d["genres"]   = _parse_json(d.get("genres", "[]"))
    d["keywords"] = _parse_json(d.get("keywords", "[]"))
    d["cast"]     = _parse_json(d.get("cast", "[]"))
    d["crew"]     = _parse_json(d.get("crew", "[]"))
    d["similar"]  = []
    if d.get("tmdb_id"):
        try:
            sim = get_tmdb().get_similar_movies(d["tmdb_id"])
            if sim:
                # Mark which similar movies are in the local library
                conn = get_cache()._conn()
                from app.core.media_relocation import playable_movie_paths
                lib = playable_movie_paths(conn)
                for s in sim:
                    tid = s.get("tmdb_id", 0)
                    if tid and tid in lib:
                        s["in_library"] = True
                        s["file_path"]  = lib[tid]
                    else:
                        s["in_library"] = False
                        s["file_path"]  = None
                d["similar"] = sim[:12]
        except Exception:
            pass

    # ── Enrichissement TMDB (Studio, collection, age, date, budget…) ──────────
    tid = d.get("tmdb_id")
    if tid:
        # Cache mémoire 24 h de la SEULE partie TMDB. Jamais d'échec gardé plus de
        # 10 min : TMDB._get avale les erreurs et renvoie None, on teste donc le
        # résultat vide (pas une exception). `collection_movies` n'est PLUS figé :
        # recalculé à chaque requête contre la bibliothèque ACTUELLE (chemins après
        # renommage/réanalyse, « Demander » d'un film ajouté depuis).
        ent = _mem_get(_detail_enrich, tid)
        extra = ent[2] if ent else None
        if ent is None:
            extra = None
            ttl = _MEM_TTL_FAIL
            try:
                full = get_tmdb().get_details(tid) or {}
                if not full:
                    raise LookupError("TMDB muet")
                extra = {}
                ttl = _MEM_TTL_OK
                extra["original_title"]       = full.get("original_title") or ""
                extra["release_date"]         = full.get("release_date") or ""
                extra["imdb_id"]              = full.get("imdb_id") or ""
                extra["homepage"]             = full.get("homepage") or ""
                extra["budget"]               = full.get("budget") or 0
                extra["revenue"]              = full.get("revenue") or 0
                extra["tmdb_vote"]            = full.get("vote_average") or 0
                extra["production_companies"] = [c.get("name") for c in (full.get("production_companies") or []) if c.get("name")]
                # Pays en FRANÇAIS (TMDB les renvoie en anglais même en fr-FR).
                try:
                    extra["production_countries"] = get_tmdb().countries_fr(full.get("production_countries") or [])
                except Exception:
                    extra["production_countries"] = [c.get("name") for c in (full.get("production_countries") or []) if c.get("name")]
                # Logo-titre TMDB (fr > en, "" sinon) pour le billboard de la fiche.
                try:
                    extra["logo_path"] = get_tmdb().logo_path("movie", tid) or ""
                except Exception:
                    extra["logo_path"] = ""
                extra["spoken_languages"]     = [(lg.get("name") or lg.get("english_name")) for lg in (full.get("spoken_languages") or []) if (lg.get("name") or lg.get("english_name"))]
                coll = full.get("belongs_to_collection")
                if coll:
                    extra["collection"] = {"id": coll.get("id"), "name": coll.get("name"),
                                           "poster_path": coll.get("poster_path"), "backdrop_path": coll.get("backdrop_path")}
                else:
                    extra["collection"] = None
                cert = ""
                rds = get_tmdb()._get(f"movie/{tid}/release_dates")
                if rds is None:
                    ttl = _MEM_TTL_FAIL       # certification inconnue ≠ « tous publics » : on réessaiera
                by_cc = {e.get("iso_3166_1"): e.get("release_dates", []) for e in (rds or {}).get("results", [])}
                for cc in ("FR", "US", "GB"):
                    for r in by_cc.get(cc, []):
                        if r.get("certification"):
                            cert = r["certification"]
                            break
                    if cert:
                        break
                extra["certification"] = cert
            except Exception:
                ttl = _MEM_TTL_FAIL           # fiche partielle : resservie 10 min au plus
            _mem_put(_detail_enrich, tid, ttl, extra)
        if extra:
            d.update(extra)
            coll_id = (extra.get("collection") or {}).get("id")
            d["collection_movies"] = _collection_movies(coll_id, exclude=tid) if coll_id else []
        else:
            # TMDB injoignable : on garde les valeurs de la base et on complète juste la
            # FORME de la réponse (les clients lisent ces clés sans garde).
            for k, v in (("original_title", ""), ("release_date", ""), ("imdb_id", ""),
                         ("production_companies", []), ("collection", None),
                         ("collection_movies", []), ("certification", ""), ("tmdb_vote", 0)):
                d.setdefault(k, v)
            # Pays de la base (noms anglais) traduits sans réseau (table en cache /
            # intégrée) ; logo seulement s'il est déjà connu.
            try:
                # Noms anglais de la base → code ISO (_NAME2CODE) pour que la table
                # intégrée traduise aussi quand la liste TMDB n'est pas en cache.
                d["production_countries"] = get_tmdb().countries_fr(
                    [{"iso_3166_1": _NAME2CODE.get(c.strip(), ""), "name": c}
                     if isinstance(c, str) else c
                     for c in (d.get("production_countries") or [])])
            except Exception:
                pass
            try:
                d["logo_path"] = get_tmdb().logo_path("movie", tid, network=False) or ""
            except Exception:
                d["logo_path"] = ""
    else:
        d["logo_path"] = ""
    d["added_at"] = _added_at_of(d)
    if tid:                                   # même règle que /api/movies : 1re copie
        try:
            _r = cache._conn().execute(
                "SELECT MIN(added_at) FROM movies WHERE tmdb_id=? AND added_at>0", (tid,)).fetchone()
            if _r and _r[0]:
                d["added_at"] = min(int(_r[0]), d["added_at"] or int(_r[0]))
        except Exception:
            pass
    # « Vu » et « Ma liste » PROPRES AU COMPTE (la ligne movies.db ne porte que
    # l'ancien état GLOBAL) — résolus sur toutes les copies du film (tmdb_id).
    _u = _get_user()
    if _u:
        _annotate_movie(d, _user_movie_marks(_u["id"]))
        d["user_favorite"] = d["favorite"]       # champ lu par la fiche web
    else:
        d["favorite"] = bool(d.get("user_favorite"))
    return jsonify(d)


# ── « Qui regarde quoi » (live, in-memory) ──────────────────────────────────
_now_watching: dict = {}  # user_id -> {username, label, position, duration, poster, ts}

def _track_watching(user, title, code, position, duration, poster=""):
    """Mémorise la lecture en cours d'un user (présence live, expire après ~2,5 min)."""
    if not user:
        return
    label = f"{title} {code}".strip() if code else (title or "?")
    _now_watching[user["id"]] = {
        "username": user.get("display_name") or user.get("username") or "?",
        "label":    label,
        "position": int(position or 0),
        "duration": int(duration or 0),
        "poster":   poster or "",
        "ts":       time.time(),
    }


def _clear_memory_caches(tmdb_id: int | None = None, kind: str = "movie") -> dict:
    """Vide les caches MÉMOIRE (fiches enrichies, bandes-annonces, saisons manquantes,
    index des sagas, index biblio, statiques compressés). tmdb_id → ce titre seul."""
    global _saga_idx_cache
    out = {}
    if tmdb_id:
        tid = int(tmdb_id)
        out["detail"] = 1 if (kind != "tv" and _detail_enrich.pop(tid, None) is not None) else 0
        out["trailer"] = 1 if _trailer_cache.pop(f"{'tv' if kind == 'tv' else 'movie'}_{tid}", None) is not None else 0
        out["series_missing"] = 1 if (kind == "tv" and _series_missing_cache.pop(tid, None) is not None) else 0
        _lib_tmdb_memo[0], _lib_tmdb_memo[1] = 0.0, None
        return out
    out["detail"] = len(_detail_enrich);  _detail_enrich.clear()
    out["trailer"] = len(_trailer_cache); _trailer_cache.clear()
    out["series_missing"] = len(_series_missing_cache); _series_missing_cache.clear()
    out["saga_index"] = 1 if _saga_idx_cache is not None else 0
    _saga_idx_cache = None
    try:                                      # noms de pays FR (relus depuis TMDB)
        from app.api.tmdb import TMDBClient as _TC
        _TC._countries_memo = None
    except Exception:
        pass
    _lib_tmdb_memo[0], _lib_tmdb_memo[1] = 0.0, None
    out["gzip_static"] = _gz_cache_clear()
    return out


# Réponses dérivées de TMDB stockées par le SERVEUR (hors client TMDB) : purgées
# avec le cache TMDB. rt:/ost3:/theme:/trendpage: ne sont PAS du TMDB « fiche ».
_TMDB_DERIVED_PREFIXES = ("tmdb:", "tvcast:", "tvsim:", "epcast:", "tmdblogo:",
                          "tmdbcountries:")


@app.route("/api/admin/clear-cache", methods=["POST"])
@app.route("/api/cache/clear", methods=["POST"])       # ancienne URL du bouton web
def api_admin_clear_cache():
    """Vide les caches (ADMIN). Corps JSON (tout est facultatif) :
      {"scope": "tmdb"}   (défaut) réponses TMDB + dérivées + caches mémoire ;
      {"scope": "memory"} caches mémoire seulement (instantané, sans refetch massif) ;
      {"scope": "title", "type": "movie"|"tv", "tmdb_id": 123}
                          UN titre : ses réponses TMDB (toutes langues, saisons
                          comprises) + ses entrées mémoire → la fiche se re-télécharge ;
      {"scope": "all"}    TOUT api_cache (TMDB, RT, Spotify, tendances…) + mémoire.
    Réponse : {"ok": true, "scope", "cleared": <lignes api_cache>, "memory": {…}}."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"ok": False, "error": "forbidden",
                        "reason": "Réservé à l'administrateur."}), 403
    body = request.get_json(silent=True) or {}
    scope = str(body.get("scope") or request.args.get("scope") or "tmdb").lower()
    cache = get_cache()
    cleared = 0
    if scope == "memory":
        mem = _clear_memory_caches()
    elif scope == "title":
        kind = "tv" if str(body.get("type") or "") == "tv" else "movie"
        try:
            tid = int(body.get("tmdb_id") or 0)
        except (TypeError, ValueError):
            tid = 0
        if tid <= 0:
            return jsonify({"ok": False, "error": "bad_request",
                            "reason": "tmdb_id manquant ou invalide."}), 400
        keys = get_tmdb().title_cache_keys(kind, tid)
        cleared = cache.delete_api_cache(keys)
        if kind == "tv":
            cleared += cache.delete_api_cache([f"tvcast:{tid}", f"tvsim:{tid}"])
            cleared += cache.delete_api_cache_like([f"epcast:{tid}:%"])
        mem = _clear_memory_caches(tid, kind)
    elif scope == "all":
        cleared = cache.clear_api_cache()
        mem = _clear_memory_caches()
    elif scope == "tmdb":
        cleared = cache.clear_api_cache(list(_TMDB_DERIVED_PREFIXES))
        mem = _clear_memory_caches()
    else:
        return jsonify({"ok": False, "error": "bad_request",
                        "reason": "scope inconnu (memory, tmdb, title, all)."}), 400
    print(f"[cache] purge admin scope={scope} par {user.get('username')} : "
          f"{cleared} réponse(s) API, mémoire={mem}", flush=True)
    return jsonify({"ok": True, "scope": scope, "cleared": cleared, "memory": mem})


@app.route("/api/admin/clear-api-cache", methods=["POST"])
def api_clear_api_cache():
    """Historique : vide TOUT le cache des réponses API (TMDB/Spotify/RT…) + les
    caches mémoire → re-fetch frais. Préférer /api/admin/clear-cache (scopes)."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    n = get_cache().clear_api_cache()
    mem = _clear_memory_caches()
    return jsonify({"ok": True, "cleared": n, "memory": mem})


# ── MÉNAGE DISQUE (cache-13) ─────────────────────────────────────────────────
# Tourne en fond (10 min après le démarrage puis toutes les 6 h) et à la demande
# (admin). Ne touche QU'À des copies/caches recréables — jamais aux bases vivantes
# ni aux fichiers des utilisateurs :
#   • cache/_sauvegarde_<famille>_AAAAMMJJ_HHMMSS : garde les CV_BACKUP_KEEP (3) plus
#     récentes PAR famille ; la plus récente n'est JAMAIS supprimée (0 = rotation off) ;
#   • cache/frames (vignettes de seek) : > 30 j, puis plafond 500 Mo (plus vieux d'abord) ;
#   • cache vidéo configuré (segments transcodés) : inactifs > 6 h, budget souple 8 Gio ;
#   • cache/yt_thumbs/*.fail (échecs ffmpeg) : > 7 j → on retentera ;
#   • api_cache tmdb: jamais relu depuis 120 j ; table images plafonnée (LRU).
_HK_BACKUP_KEEP = 3
try:
    _HK_BACKUP_KEEP = max(0, int(os.environ.get("CV_BACKUP_KEEP", "3")))
except ValueError:
    pass
_HK_IMAGES_MAX_MB = 3072
try:
    _HK_IMAGES_MAX_MB = max(0, int(os.environ.get("CV_IMAGES_MAX_MB", "3072")))
except ValueError:
    pass
_HK_FRAMES_MAX_AGE = 30 * 86400
_HK_FRAMES_MAX_BYTES = 500 * 1024 * 1024
_HK_HLS_MAX_AGE = 6 * 3600
_HK_FAIL_MARK_AGE = 7 * 86400
_HK_INTERVAL = 6 * 3600
_BACKUP_DIR_RE = re.compile(r"^(_sauvegarde_[A-Za-z]+(?:_[A-Za-z]+)*)_(\d{8}_\d{6})$")
_hk_lock = threading.Lock()
_hk_last: dict = {}


def _is_link_or_junction(p: str) -> bool:
    try:
        if os.path.islink(p):
            return True
        isj = getattr(os.path, "isjunction", None)      # Python ≥ 3.12
        return bool(isj and isj(p))
    except OSError:
        return True


def _tree_size(p: str) -> int:
    """Poids d'un dossier (sans suivre liens/jonctions)."""
    total = 0
    try:
        for e in os.scandir(p):
            try:
                if e.is_symlink():
                    continue
                if e.is_dir(follow_symlinks=False):
                    if not _is_link_or_junction(e.path):
                        total += _tree_size(e.path)
                else:
                    total += e.stat(follow_symlinks=False).st_size
            except OSError:
                pass
    except OSError:
        pass
    return total


def _mb(n: float) -> float:
    return round((n or 0) / 1048576, 1)


_HK_BACKUP_DUP_GAP = 600        # s : deux sauvegardes plus proches = doublon


def _hk_backup_gap(ts_a: str, ts_b: str) -> float:
    """Écart (s) entre deux horodatages AAAAMMJJ_HHMMSS ; illisible → infini."""
    try:
        from datetime import datetime as _dtm
        return abs((_dtm.strptime(ts_b, "%Y%m%d_%H%M%S")
                    - _dtm.strptime(ts_a, "%Y%m%d_%H%M%S")).total_seconds())
    except (TypeError, ValueError):
        return float("inf")


def _hk_rotate_backups(cdir: Path, keep: int, dry: bool) -> dict:
    out = {"keep_per_family": keep, "kept": [], "deleted": [], "freed_mb": 0.0, "errors": []}
    fams: dict = {}
    try:
        entries = list(os.scandir(cdir))
    except OSError as e:
        out["errors"].append(str(e))
        return out
    for e in entries:
        m = _BACKUP_DIR_RE.match(e.name)
        if not m:
            continue
        try:
            if not e.is_dir(follow_symlinks=False) or _is_link_or_junction(e.path):
                continue
        except OSError:
            continue
        fams.setdefault(m.group(1), []).append((m.group(2), e.path, e.name))
    root = os.path.normcase(os.path.realpath(str(cdir)))
    for fam, items in fams.items():
        items.sort()                                   # horodatage AAAAMMJJ_HHMMSS = ordre chrono
        # Doublons d'abord : deux sauvegardes à moins de 10 min d'écart = le MÊME
        # événement (double clic sur « Réanalyser » : 23/09 08:45:19 et 08:45:44). On
        # retire la plus ancienne des deux AVANT de sacrifier la plus vieille sauvegarde
        # distincte — souvent l'état d'avant la toute première réanalyse (20/09).
        # La plus récente n'est jamais un doublon (rien après elle) ni supprimée.
        dups, distinct = [], []
        for i, it in enumerate(items):
            if i + 1 < len(items) and _hk_backup_gap(it[0], items[i + 1][0]) < _HK_BACKUP_DUP_GAP:
                dups.append(it)
            else:
                distinct.append(it)
        excess = len(items) - keep if (keep > 0 and len(items) > keep) else 0
        victims = (dups + distinct)[:excess]
        vset = {v[1] for v in victims}
        for ts, path, name in items:
            size = _tree_size(path)
            rec = {"name": name, "mb": _mb(size)}
            if path not in vset:
                out["kept"].append(rec)
                continue
            real = os.path.normcase(os.path.realpath(path))
            if os.path.dirname(real) != root:          # garde-fou : enfant DIRECT de cache/
                out["errors"].append(f"{name}: hors du dossier cache, ignoré")
                continue
            if not dry:
                import shutil as _sh
                try:
                    _sh.rmtree(path)
                except OSError as e:
                    out["errors"].append(f"{name}: {e}")
                    continue
            out["deleted"].append(rec)
            out["freed_mb"] += rec["mb"]
    out["freed_mb"] = round(out["freed_mb"], 1)
    return out


def _hk_gc_dir(d: Path, exts: tuple, max_age: float, max_bytes: float, dry: bool) -> dict:
    """Purge d'un dossier de cache PLAT : par âge (mtime), puis par plafond de taille
    (plus vieux d'abord, jusqu'à 90 %). Un fichier ouvert (Windows) est simplement sauté."""
    out = {"files": 0, "mb": 0.0, "deleted": 0, "freed_mb": 0.0}
    if not d.is_dir():
        return out
    files = []
    try:
        for e in os.scandir(d):
            try:
                if e.is_file(follow_symlinks=False) and e.name.lower().endswith(exts):
                    st = e.stat(follow_symlinks=False)
                    files.append([st.st_mtime, st.st_size, e.path])
            except OSError:
                pass
    except OSError:
        return out
    total = sum(f[1] for f in files)
    out["files"], out["mb"] = len(files), _mb(total)
    now = time.time()
    freed = deleted = 0
    files.sort()
    keep_files = []
    for mt, size, path in files:
        if max_age and now - mt > max_age:
            if dry:
                ok = True
            else:
                try:
                    os.remove(path)
                    ok = True
                except OSError:
                    ok = False
            if ok:
                freed += size; deleted += 1; total -= size
                continue
        keep_files.append((mt, size, path))
    if max_bytes and total > max_bytes:
        for mt, size, path in keep_files:
            if total <= max_bytes * 0.9:
                break
            if not dry:
                try:
                    os.remove(path)
                except OSError:
                    continue
            freed += size; deleted += 1; total -= size
    out["deleted"], out["freed_mb"] = deleted, _mb(freed)
    return out


def _housekeeping(dry: bool = False) -> dict:
    """Ménage disque + rapport des tailles. dry=True : n'efface rien, dit ce qui le serait."""
    if not _hk_lock.acquire(blocking=False):
        return {"ok": False, "busy": True, "reason": "Ménage déjà en cours."}
    t0 = time.time()
    try:
        cdir = BASE / "cache"
        rep: dict = {"ok": True, "dry_run": bool(dry), "at": int(t0)}
        rep["backups"] = _hk_rotate_backups(cdir, _HK_BACKUP_KEEP, dry)
        rep["frames"] = _hk_gc_dir(cdir / "frames", (".jpg",), _HK_FRAMES_MAX_AGE,
                                   _HK_FRAMES_MAX_BYTES, dry)
        rep["hls"] = _hls_gc_report(dry=dry)
        rep["yt_thumbs_fail"] = _hk_gc_dir(cdir / "yt_thumbs", (".fail",), _HK_FAIL_MARK_AGE, 0, dry)
        cache = get_cache()
        try:
            from app.api.tmdb import STALE_KEEP as _stale
        except Exception:
            _stale = 120 * 86400
        rep["api_cache_purged"] = cache.purge_api_cache_older("tmdb:", _stale, dry=dry)
        if not dry:
            cache.flush_image_touches()
        rep["images_prune"] = cache.prune_images(_HK_IMAGES_MAX_MB, dry=dry)
        # ── Rapport des tailles (Mo) ──
        sizes: dict = {}
        for name in ("movies.db", "segments.db", "users.db", "music.db"):
            f = cdir / name
            try:
                sizes[name] = _mb(f.stat().st_size + ((cdir / (name + "-wal")).stat().st_size
                                                     if (cdir / (name + "-wal")).exists() else 0))
            except OSError:
                pass
        sizes["images_table"] = cache.images_stats()
        sizes["api_cache"] = cache.api_cache_stats()
        if isinstance(rep.get("hls", {}).get("remaining_bytes"), (int, float)):
            sizes["hls"] = _mb(rep["hls"]["remaining_bytes"])
        rep["video_cache_path"] = str(_configured_hls_dir(BASE))
        for sub in ("frames", "yt_thumbs", "soundtracks", "music_covers", "music_vthumbs"):
            p = cdir / sub
            if p.is_dir():
                sizes[sub] = _mb(_tree_size(str(p)))
        try:
            sizes["logs"] = _mb(_tree_size(str(BASE / "logs")))
        except Exception:
            pass
        rep["sizes_mb"] = sizes
        # Copies isolées (ex. movies.db.bak-115to135) : jamais effacées automatiquement.
        manual = []
        try:
            for e in os.scandir(cdir):
                if e.is_file(follow_symlinks=False) and ".bak" in e.name.lower():
                    manual.append({"name": e.name, "mb": _mb(e.stat().st_size)})
        except OSError:
            pass
        rep["manual_review"] = manual
        rep["took_s"] = round(time.time() - t0, 2)
        _hk_last.clear(); _hk_last.update(rep)
        return rep
    except Exception as e:
        return {"ok": False, "error": str(e)}
    finally:
        _hk_lock.release()


def _housekeeping_loop():
    """Fil de fond : flush LRU des images toutes les 10 min, ménage complet toutes les 6 h
    (premier passage 10 min après le démarrage, pour ne pas gêner le scan initial)."""
    last_full = 0.0
    while True:
        time.sleep(600)
        try:
            get_cache().flush_image_touches()
        except Exception:
            pass
        if time.time() - last_full < _HK_INTERVAL:
            continue
        last_full = time.time()
        rep = _housekeeping(dry=False)
        try:
            b = rep.get("backups") or {}
            print(f"[menage] sauvegardes suppr.={len(b.get('deleted') or [])} "
                  f"({b.get('freed_mb', 0)} Mo) | frames -{(rep.get('frames') or {}).get('freed_mb', 0)} Mo"
                  f" | hls -{(rep.get('hls') or {}).get('freed_mb', 0)} Mo"
                  f" | api_cache -{rep.get('api_cache_purged', 0)} | images -"
                  f"{(rep.get('images_prune') or {}).get('freed_mb', 0)} Mo"
                  f"{' | ERREUR ' + str(rep.get('error')) if rep.get('error') else ''}", flush=True)
        except Exception:
            pass


def start_housekeeping():
    threading.Thread(target=_housekeeping_loop, daemon=True, name="cv-housekeeping").start()
    # Le serveur assure aussi les echeances hebdomadaires/mensuelles et le cache,
    # meme si Codex est ferme ou si une tache Windows a manque son declenchement.
    # Les deux points d'entree partagent les memes verrous et journaux durables.
    try:
        from app.core.server_maintenance import start as _start_maintenance
        _start_maintenance(BASE, logger=_log_ascii)
    except Exception as exc:
        _log_ascii(f"[maintenance] demarrage du superviseur differe : {exc}")


@app.route("/api/admin/cache-status")
def api_admin_cache_status():
    """Tailles des caches + ce que le ménage supprimerait (SIMULATION, rien n'est effacé)."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"ok": False, "error": "forbidden"}), 403
    rep = _housekeeping(dry=True)
    rep["last_run"] = {k: _hk_last.get(k) for k in ("at", "took_s")} if _hk_last else None
    rep["memory"] = {"detail": len(_detail_enrich), "trailer": len(_trailer_cache),
                     "series_missing": len(_series_missing_cache),
                     "gzip_static_mb": _mb(_gz_cache_bytes)}
    return jsonify(rep)


@app.route("/api/admin/housekeeping", methods=["POST"])
def api_admin_housekeeping():
    """Lance le ménage disque MAINTENANT. Corps : {"dry_run": true} pour simuler."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"ok": False, "error": "forbidden"}), 403
    body = request.get_json(silent=True) or {}
    dry = bool(body.get("dry_run", False))
    rep = _housekeeping(dry=dry)
    print(f"[menage] lancé par {user.get('username')} (simulation={dry})", flush=True)
    return jsonify(rep), (200 if rep.get("ok") else 409 if rep.get("busy") else 500)


# ── Outils ADMIN : corriger un mauvais match TMDB + scanner ──────────────────
def _tmdb_candidates(q: str, typ: str = "movie") -> list:
    """Candidats TMDB (film/série) pour corriger une fiche mal reconnue.
    Partagé par l'API admin du site et par la console du serveur."""
    q = (q or "").strip()
    if not q:
        return []
    ep = "search/tv" if typ == "tv" else "search/movie"
    # Recherche « corriger le match » : l'admin veut du FRAIS (1 h max), pas la
    # réponse figée d'une recherche ratée d'il y a des semaines.
    data = get_tmdb()._get(ep, {"query": q}, max_age=3600) or {}
    out = []
    for it in (data.get("results") or [])[:12]:
        if typ == "tv":
            name = it.get("name") or it.get("original_name", "")
            date = it.get("first_air_date") or ""
        else:
            name = it.get("title") or it.get("original_title", "")
            date = it.get("release_date") or ""
        out.append({
            "tmdb_id":     it.get("id"),
            "name":        name,
            "year":        date[:4],
            "poster_path": it.get("poster_path") or "",
            "overview":    (it.get("overview") or "")[:200],
            "vote_count":  it.get("vote_count", 0),
        })
    return out


@app.route("/api/admin/tmdb-search")
def api_admin_tmdb_search():
    """Cherche des candidats TMDB (film/série) pour corriger une fiche mal reconnue."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"results": []}), 403
    return jsonify({"results": _tmdb_candidates(request.args.get("q") or "", request.args.get("type", "movie"))})


def _apply_fix_match(kind: str, key: str, tmdb_id: int) -> dict:
    """Applique le BON match TMDB → ré-enrichit fiche + épisodes (nom, année, affiche,
    synopsis, titres d'épisodes). Partagé par l'API admin et la console du serveur.
    Lève ValueError si les paramètres sont invalides."""
    if kind not in ("movie", "series") or not key or not tmdb_id:
        raise ValueError("Paramètres de correspondance invalides")
    cache, tmdb = get_cache(), get_tmdb()

    if kind == "movie":
        d = tmdb.fetch_full_by_id(tmdb_id)
        if not d:
            return {"ok": False, "error": "TMDB introuvable"}
        # UPDATE des champs TMDB seulement (préserve favori / statut vu / source).
        cache._conn().execute(
            "UPDATE movies SET tmdb_id=?,title=?,year=?,overview=?,tagline=?,vote_average=?,"
            "vote_count=?,genres=?,runtime=?,poster_path=?,backdrop_path=?,cast_json=?,director=?,"
            "writer=?,composer=?,original_language=?,production_countries=?,keywords_json=?,"
            "images_cached=0 WHERE file_path=?",
            (d["tmdb_id"], d["title"], d["year"], d["overview"], d.get("tagline", ""),
             d["vote_average"], d.get("vote_count", 0), json.dumps(d["genres"]), d.get("runtime", 0),
             d["poster_path"], d["backdrop_path"], json.dumps(d["cast"]), d.get("director", ""),
             d.get("writer", ""), d.get("composer", ""), d.get("original_language", ""),
             json.dumps(d.get("production_countries", [])), json.dumps(d.get("keywords", [])), key))
        cache._conn().commit()
        try:                                  # une demande de ce film → « Ajoutée »
            _requests_autocomplete(force=True)
        except Exception:
            pass
        return {"ok": True, "name": d["title"], "year": d["year"]}

    if kind == "series":
        show = cache.get_tv_show(key)
        if not show:
            return {"ok": False, "error": "série introuvable"}
        det = tmdb.get_tv_details(tmdb_id)
        if not det:
            return {"ok": False, "error": "TMDB introuvable"}
        cache.save_tv_show({
            "show_key": key, "source_name": show.get("source_name", ""),
            "show_name": show.get("show_name", ""), "tmdb_id": tmdb_id,
            "name": det.get("name") or show.get("show_name", ""),
            "poster_path": det.get("poster_path") or "", "backdrop_path": det.get("backdrop_path") or "",
            "overview": det.get("overview", ""), "vote_average": det.get("vote_average", 0.0),
            "genres": [g["name"] for g in det.get("genres", [])],
            "first_air_date": det.get("first_air_date", ""),
            "number_of_seasons": det.get("number_of_seasons", 0),
        })
        # Ré-enrichit les titres d'épisodes depuis la BONNE série.
        eps = cache.get_episodes_for_show(key)
        updated = 0
        for sn in sorted({e.get("season_number", 0) for e in eps}):
            try:
                tmdb_eps = tmdb.get_tv_season(tmdb_id, sn)
            except Exception:
                continue
            for te in tmdb_eps:
                local = next((e for e in eps if e.get("season_number") == sn
                              and e.get("episode_number") == te.get("episode_number")), None)
                if local and local.get("file_path"):
                    cache.update_episode_tmdb(local["file_path"], te.get("title", ""),
                        te.get("overview", ""), te.get("still_path", ""), te.get("air_date", ""),
                        te.get("runtime", 0), te.get("vote_average", 0.0))
                    updated += 1
        try:                                  # une demande de cette série → « Ajoutée »
            _requests_autocomplete(force=True)
        except Exception:
            pass
        return {"ok": True, "name": det.get("name"), "episodes_updated": updated}

    raise ValueError("Type de fiche inconnu")


@app.route("/api/admin/fix-match", methods=["POST"])
def api_admin_fix_match():
    """Applique le BON match TMDB choisi par l'admin (voir _apply_fix_match)."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    body = request.get_json(force=True) or {}
    try:
        tmdb_id = int(body.get("tmdb_id", 0) or 0)
    except (TypeError, ValueError):
        tmdb_id = 0
    try:
        return jsonify(_apply_fix_match(body.get("kind"), body.get("key", ""), tmdb_id))
    except ValueError:
        return abort(400)


def _reachable_shares() -> list[str]:
    """Racines de partage réellement JOIGNABLES maintenant (film + séries).
    Sert de garde-fou : on ne masque des fichiers « disparus » QUE sous une racine
    joignable → un disque simplement débranché ne vide jamais la bibliothèque."""
    roots: list[str] = []
    try:
        from app.core.scanner import NETWORK_SHARES, _connect_share
    except Exception:
        NETWORK_SHARES, _connect_share = [], (lambda s: False)
    try:
        from app.core.series_scanner import SERIES_SHARES
    except Exception:
        SERIES_SHARES = []
    for share in list(NETWORK_SHARES) + list(SERIES_SHARES):
        try:
            if _connect_share(share) and Path(str(share)).exists():
                roots.append(str(share))
        except Exception:
            pass
    return roots


def _reach_without(reach, skipped) -> list:
    """Racines joignables MOINS les partages que le scanner séries a REFUSÉS
    (SeriesScanner.skipped_shares : racine films, rangement par années pendant une
    renumérotation…). Un partage refusé n'a rien renvoyé VOLONTAIREMENT : le traiter
    comme joignable ferait masquer (sync_missing) ou supprimer (force) ses épisodes."""
    def _n(p):
        return os.path.normcase(os.path.normpath(str(p or ""))).rstrip("\\/")
    bad = {_n(s) for s in (skipped or {}) if s}
    return [r for r in (reach or []) if _n(r) not in bad]


def _prune_orphan_episodes(cache, found_paths, roots) -> int:
    """Mode FORCE du scan séries : masque les lignes `episodes` dont le fichier n'a
    pas été retrouvé (anciens noms de fichiers). Remplace l'ancien
    « DELETE … WHERE file_path NOT IN (…) » qui, avec une liste VIDE (partage
    débranché, scan refusé), vidait TOUTE la table — et qui, sinon, effaçait aussi
    les épisodes des partages simplement injoignables.
    Garde-fous : on ne touche qu'aux lignes situées sous une racine JOIGNABLE et non
    refusée (`roots`), et jamais sous une racine où le scan n'a presque rien trouvé
    alors que la base y connaît beaucoup d'épisodes (disque détaché : même règle que
    cache.sync_missing). Rien trouvé du tout → rien supprimé. Renvoie le nombre."""
    def _n(p):
        return os.path.normcase(os.path.normpath(str(p or "")))
    present = {_n(p) for p in (found_paths or ()) if p}
    rts = [_n(r).rstrip("\\/") + os.sep for r in (roots or []) if r]
    if not present or not rts:
        print("[scan] force : aucun episode trouve / aucune racine sure -> rien supprime",
              flush=True)
        return 0
    conn = cache._conn()
    rows = conn.execute(
        "SELECT file_path FROM episodes WHERE file_path IS NOT NULL AND file_path!=''"
    ).fetchall()
    known = {r: 0 for r in rts}
    seen = {r: 0 for r in rts}
    cand: dict = {}
    for (fp,) in rows:
        np_ = _n(fp)
        root = next((r for r in rts if np_.startswith(r)), None)
        if root is None:
            continue                        # racine injoignable / refusée : intouchable
        known[root] += 1
        if np_ in present:
            seen[root] += 1
        else:
            cand.setdefault(root, []).append(fp)
    victims: list = []
    for root, fps in cand.items():
        if seen[root] == 0 or (known[root] >= 20 and seen[root] < known[root] * 0.05):
            print(f"[scan] force : racine suspecte {ascii(root)} ({seen[root]}/{known[root]}"
                  f" retrouves) -> rien supprime dessous", flush=True)
            continue
        victims.extend(fps)
    if not victims:
        return 0
    with conn:
        marked = conn.executemany("UPDATE episodes SET missing=1,missing_since=COALESCE(missing_since,unixepoch()) "
                                  "WHERE file_path=? AND COALESCE(missing,0)=0", [(v,) for v in victims]).rowcount
    print(f"[scan] force : {marked} episode(s) absent(s)", flush=True)
    return marked


def _movie_roots():
    from app.core.scanner import movie_scan_roots
    return movie_scan_roots()


def _movies_changed(gone, back):
    global _movie_presence_version, _saga_idx_cache
    with _valid_lock:
        if _valid_paths:
            _valid_paths.difference_update(p.lower() for p in gone)
            _valid_paths.update(p.lower() for p in back)
        _movie_presence_version += 1
    _sched_cache.clear()
    for p in back:
        _chan_bad_paths.pop(p.lower(), None)
        _unreadable_roots.discard(_share_root(p.lower()))
    _saga_idx_cache = None
    _req_lib_memo[:] = [0.0, None]
    _lib_tmdb_memo[:] = [0.0, None]
    with _resume_cache_lock:
        _resume_cache.clear()


from app.core.movie_presence import MoviePresence, search_missing
from app.core.storage_alerts import StorageAlerts
_movie_presence_version = 0
_storage_alerts = StorageAlerts(_movie_roots, lambda: _notifications)
_movie_presence = MoviePresence(get_cache, _movie_roots, _movies_changed, on_report=_storage_alerts.report)


@app.route("/api/movies/storage", methods=["GET", "POST"])
def api_movie_storage():
    user = _get_user()
    enabled = scope = None
    if request.method == "POST":
        if not user:
            return jsonify({"error": "Connexion requise"}), 401
        data = request.get_json(silent=True)
        if (not isinstance(data, dict) or type(data.get("watch")) is not bool
                or data.get("scope") not in ("disk", "file")):
            return jsonify({"error": "Demande de suivi invalide"}), 400
        fp, enabled, scope = data.get("path"), data["watch"], data["scope"]
    else:
        fp = request.args.get("path")
    if not isinstance(fp, str) or not fp or len(fp) > 4096:
        return jsonify({"error": "Chemin du film requis"}), 400
    movie = get_cache()._conn().execute(
        "SELECT file_path,title,missing FROM movies WHERE file_path=? COLLATE NOCASE", (fp,)).fetchone()
    if not movie:
        return jsonify({"state": "unmonitored"}), 404
    response = jsonify(_storage_alerts.status(movie, user["id"] if user else None, enabled, scope))
    response.headers["Cache-Control"] = "private, no-store"
    response.vary.update(["Cookie", "X-Auth-Token"])
    return response


def prefetch_library():
    """Scan films + séries au DÉMARRAGE (en fond, non bloquant) : rafraîchit la biblio,
    MASQUE les fichiers disparus (disque mort) et AFFICHE le nombre — exactement comme la
    musique (« [music] scan terminé : N pistes ») et les clips."""
    def _run():
        try:
            cache, tmdb = get_cache(), get_tmdb()
            reach = _reachable_shares()
            try:
                from app.core.scanner import Scanner
                Scanner(cache, tmdb).scan_all(force=False)
            except Exception as e:
                print(f"[library] scan films : {e}", flush=True)
            try:
                from app.core.series_scanner import SeriesScanner
                sscan = SeriesScanner()
                episodes = sscan.scan_all()
                sreach = _reach_without(reach, sscan.skipped_shares)
                if sreach:
                    paths = {ep["file_path"] for ep in episodes}
                    known = {r[0] for r in cache._conn().execute("SELECT file_path FROM episodes")}
                    new_episodes = [ep for ep in episodes if ep["file_path"] not in known]
                    from app.core.series_scanner import index_series_group
                    for key, eps in cache.group_scanned_episodes(new_episodes).items():
                        index_series_group(cache, tmdb, key, eps)
                    cache.sync_missing("episodes", paths, sreach)
                    reconcile_moves(cache, "episodes", paths, sreach)
            except Exception as e:
                print(f"[library] scan séries : {e}", flush=True)
            try:
                conn = cache._conn()
                # Compte les FILMS UNIQUES (sémantique Plex), pas les lignes-fichiers :
                # un même film en plusieurs copies/versions = 1 film.
                nm = conn.execute(
                    "SELECT COUNT(DISTINCT CASE WHEN tmdb_id>0 THEN tmdb_id ELSE file_path END) "
                    "FROM movies WHERE COALESCE(missing,0)=0").fetchone()[0]
                ns = conn.execute("SELECT COUNT(DISTINCT show_key) FROM episodes "
                                  "WHERE COALESCE(missing,0)=0 AND file_path IS NOT NULL AND file_path!=''").fetchone()[0]
                ne = conn.execute("SELECT COUNT(*) FROM episodes WHERE COALESCE(missing,0)=0").fetchone()[0]
                print(f"[library] scan terminé : {nm} films · {ns} séries · {ne} épisodes", flush=True)
            except Exception as e:
                print(f"[library] compte : {e}", flush=True)
            _invalidate_valid_paths()        # l'anti-fantômes suit le scan de démarrage
            try:                             # demandes dont le titre est arrivé → « Ajoutée »
                _requests_autocomplete(force=True)
            except Exception as e:
                print(f"[library] demandes : {e}", flush=True)
            # ── Ré-enrichissement AUTO des épisodes incomplets (titre/affiche manquants) :
            #    répare tout seul les nouveaux épisodes (Rick & Morty…) sans rien demander.
            try:
                inc = cache.get_incomplete_episodes(only_aired=True)
                if inc:
                    print(f"[library] {len(inc)} épisodes incomplets → enrichissement en fond", flush=True)
                    threading.Thread(target=_bg_enrich_all, daemon=True).start()
            except Exception as e:
                print(f"[library] enrich auto : {e}", flush=True)
        except Exception as e:
            print(f"[library] prefetch : {e}", flush=True)
    threading.Thread(target=_run, daemon=True).start()


_admin_scan = {"running": False, "phase": "—", "movies": 0, "series": 0,
               "removed": 0, "error": ""}

def library_scan(kind: str = "all", force: bool = False):
    """Scan + PERSISTANCE + enrichissement TMDB de la bibliothèque.
    Extrait de /api/admin/scan pour être réutilisable par le PILOTE AUTOMATIQUE
    (app/core/autopilot.py) : une seule implémentation, aucun risque de divergence."""
    _admin_scan.update(running=True, phase="démarrage", movies=0, series=0,
                       removed=0, error="")
    try:
        cache, tmdb = get_cache(), get_tmdb()
        reach = _reachable_shares()   # garde-fou anti-suppression massive
        if kind in ("all", "movies"):
            from app.core.scanner import Scanner
            _admin_scan["phase"] = "films"
            res = Scanner(cache, tmdb).scan_all(force=force)
            _admin_scan["movies"] = len(res or [])
            _admin_scan["removed"] += _movie_presence.check_all()
        if kind in ("all", "series"):
            from app.core.series_scanner import SeriesScanner
            _admin_scan["phase"] = "séries"
            sscan = SeriesScanner()
            episodes = sscan.scan_all()
            # Partages REFUSÉS par le scanner (racine films, rangement par années) :
            # ni masqués ni supprimés — ils n'ont rien renvoyé volontairement.
            sreach = _reach_without(reach, sscan.skipped_shares)
            if sreach:
                try:
                    st = cache.sync_missing("episodes", {ep["file_path"] for ep in episodes}, sreach)
                    _admin_scan["removed"] += st.get("gone", 0)
                except Exception as _pe:
                    print(f"[scan] prune séries: {_pe}")
            shows = cache.group_scanned_episodes(episodes)
            if force:
                try:
                    _admin_scan["removed"] += _prune_orphan_episodes(
                        cache, {ep["file_path"] for ep in episodes}, sreach)
                except Exception as _pe:
                    print(f"[scan] orphelins séries: {_pe}")
            from app.core.series_scanner import index_series_group
            for show_key, eps in shows.items():
                index_series_group(cache, tmdb, show_key, eps, force)
                _admin_scan["series"] = len(shows)
            reconcile_moves(cache, "episodes", (ep["file_path"] for ep in episodes), sreach)
    except Exception as e:
        _admin_scan["error"] = str(e)
    finally:
        _admin_scan["running"] = False
        _admin_scan["phase"] = "terminé"
        # Nouveaux fichiers / fichiers disparus : l'anti-fantômes (_valid_paths) doit
        # suivre tout de suite (chaînes, « Reprendre »), pas 30 min plus tard.
        _invalidate_valid_paths()
        # Demandes (contrat R1) : un titre demandé vient peut-être d'arriver → « Ajoutée ».
        try:
            _requests_autocomplete(force=True)
        except Exception as _re:
            print(f"[scan] demandes : {_re}")


@app.route("/api/admin/scan", methods=["POST"])
def api_admin_scan():
    """Lance un scan de la bibliothèque en fond (admin). Statut via /api/admin/scan-status."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    if _admin_scan["running"]:
        return jsonify({"ok": False, "msg": "déjà en cours"})
    body  = request.get_json(silent=True) or {}
    force = bool(body.get("force"))
    kind  = body.get("kind", "all")   # all | movies | series

    threading.Thread(target=lambda: library_scan(kind, force), daemon=True).start()
    return jsonify({"ok": True})


@app.route("/api/admin/scan-status")
def api_admin_scan_status():
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    return jsonify(_admin_scan)


# ── RÉANALYSE COMPLÈTE ────────────────────────────────────────────────────────
# Le scan normal DÉCOUVRE les nouveaux fichiers ; il ne répare pas l'existant.
# Un fichier renommé laisse une fiche au chemin mort (« indisponible ») + un
# doublon. La réanalyse recolle tout ça : voir app/core/reanalyze.py.
_deep_rescan = {"running": False, "phase": "—", "detail": "",
                "report": None, "error": "", "dry": True}


def _run_deep_rescan(kinds, dry, check_readable=False):
    _deep_rescan.update(running=True, phase="démarrage", detail="",
                        report=None, error="", dry=bool(dry))
    try:
        from app.core.reanalyze import deep_rescan

        def prog(phase, detail):
            _deep_rescan["phase"] = phase
            _deep_rescan["detail"] = detail or ""

        _deep_rescan["report"] = deep_rescan(
            get_cache(), get_tmdb(), kinds=tuple(kinds), dry=bool(dry),
            check_readable=bool(check_readable), progress=prog)
        _deep_rescan["phase"] = "terminé"
    except Exception as exc:
        _deep_rescan["error"] = str(exc)
        _deep_rescan["phase"] = "erreur"
        print(f"[reanalyse] {exc}")
    finally:
        _deep_rescan["running"] = False
        if not dry:
            # Chemins fusionnés / recollés / masqués : l'anti-fantômes repart de zéro.
            _invalidate_valid_paths()


@app.route("/api/admin/deep-rescan", methods=["POST"])
def api_admin_deep_rescan():
    """Réanalyse films / séries / musique. `dry` est VRAI par défaut : la
    réanalyse fusionne et masque des fiches, on ne l'exécute pour de vrai que
    si l'admin l'a explicitement confirmé (l'interface montre d'abord le bilan)."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    if _deep_rescan["running"] or _admin_scan["running"]:
        return jsonify({"ok": False, "msg": "un scan est déjà en cours"})
    body  = request.get_json(silent=True) or {}
    kinds = [k for k in (body.get("kinds") or ["movies", "series", "music"])
             if k in ("movies", "series", "music")] or ["movies", "series", "music"]
    dry   = bool(body.get("dry", True))
    # Contrôle de lisibilité RÉELLE : un aller-retour SMB par fichier (~7 min pour
    # 13 000 fichiers), mais c'est le seul moyen de ne proposer que ce qui se lit.
    chk   = bool(body.get("check_readable"))
    threading.Thread(target=lambda: _run_deep_rescan(kinds, dry, chk),
                     daemon=True).start()
    return jsonify({"ok": True, "dry": dry, "kinds": kinds, "check_readable": chk})


@app.route("/api/admin/deep-rescan-status")
def api_admin_deep_rescan_status():
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    return jsonify(_deep_rescan)


@app.route("/api/admin/logs")
def api_admin_logs():
    """Journaux serveur (admin) : ?since=<seq>&limit=500&level=&tag= → nouveaux records."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    try:
        since = int(request.args.get("since") or 0)
    except Exception:
        since = 0
    try:
        limit = min(2000, max(1, int(request.args.get("limit") or 500)))
    except Exception:
        limit = 500
    lvl = (request.args.get("level") or "").strip()
    tag = (request.args.get("tag") or "").strip()
    with _LOG_LOCK:
        items = [r for r in _LOG_RING if r["seq"] > since]
        last = _log_seq
    if lvl:
        items = [r for r in items if r["level"] == lvl]
    if tag:
        items = [r for r in items if r["tag"] == tag]
    if len(items) > limit:
        items = items[-limit:]
    return jsonify({"items": items, "last_seq": last})


@app.route("/api/admin/logs/stream")
def api_admin_logs_stream():
    """Flux TEMPS RÉEL des journaux (SSE). Pas d'en-tête hop-by-hop (piège waitress)."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    def gen(cursor):
        yield "retry: 3000\n\n"
        while True:
            with _LOG_LOCK:
                new = [r for r in _LOG_RING if r["seq"] > cursor]
                cursor = _log_seq
            for r in new:
                yield f"data: {json.dumps(r, ensure_ascii=False)}\n\n"
            yield ": hb\n\n"          # heartbeat
            time.sleep(1.0)
    try:
        start = int(request.args.get("since") or _log_seq)
    except Exception:
        start = _log_seq
    return Response(stream_with_context(gen(start)), mimetype="text/event-stream")


@app.route("/api/admin/segments-status")
def api_admin_segments_status():
    """Progression de l'analyse audio des génériques (admin)."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    sdb = get_segments_db()
    conn = get_cache()._conn()
    total_eps = conn.execute(
        "SELECT COUNT(*) n FROM episodes WHERE COALESCE(missing,0)=0").fetchone()["n"]
    done = sdb._conn().execute(
        "SELECT COUNT(*) n FROM analysis WHERE detector='audiofp' AND status IN ('ok','none')"
    ).fetchone()["n"]
    out = {
        "stats": sdb.stats(),
        "worker": (_segments_worker.stats if _segments_worker else {"running": False}),
        "episodes_total": total_eps,
        "episodes_analysed": done,
        "percent": round(100 * done / total_eps, 1) if total_eps else 0,
    }
    return jsonify(out)


@app.route("/api/admin/library-access", methods=["GET", "POST"])
def api_admin_library_access():
    """Admin : qui a accès à quelle bibliothèque. GET → matrice comptes × bibliothèques ;
    POST {user_id, library, allowed} → change un droit. L'admin garde toujours tout."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    udb = get_user_db()
    if request.method == "POST":
        body = request.get_json(silent=True) or {}
        lib = str(body.get("library") or "")
        try:
            uid = int(body.get("user_id"))
        except (TypeError, ValueError):
            return jsonify({"error": "user_id"}), 400
        if lib not in {row['id'] for row in _library_preferences.account_labels()}:
            return jsonify({"error": "library"}), 400
        target = udb.get_user_by_id(uid)
        if not target:
            return jsonify({"error": "user"}), 404
        if _is_admin(target):
            return jsonify({"error": "admin_locked", "reason": "Le compte administrateur garde toujours tous les accès."}), 400
        udb.set_library_access(uid, lib, bool(body.get("allowed")))
        _libs_cache_clear()
        print(f"[bibliotheques] {user.get('username')} : {target.get('username')} / {lib} = "
              f"{'autorisé' if body.get('allowed') else 'retiré'}", flush=True)
    overrides = udb.all_library_overrides()
    libraries = _library_preferences.account_labels()
    rows = []
    for u in udb.list_users():
        adm = _is_admin(u)
        eff = _libacc.effective(overrides.get(u["id"], {}), adm, libraries)
        rows.append({"id": u["id"], "username": u.get("username"), "display_name": u.get("display_name"),
                     "avatar_color": u.get("avatar_color"), "is_admin": adm,
                     "access": {r['id']: r['id'] in eff for r in libraries}})
    return jsonify({"libraries": libraries, "users": rows})


@app.get('/api/libraries')
def api_libraries():
    """Bibliothèques publiées et permises pour ce lecteur, sans chemins serveur."""
    headers = {'Cache-Control': 'private, no-store'}
    user, refused = _auth_state()
    if refused:
        response, code = _auth_refused()
        return response, code, headers
    allowed = _account_library_rights(user) if user else frozenset(_libacc.IDS) - _libacc.PRIVATE
    try:
        return jsonify(libraries=_library_preferences.public(allowed)), 200, headers
    except LibraryPreferenceError as exc:
        return jsonify(error=str(exc)), exc.status, headers


custom_libraries.register_routes(app, _library_preferences, lambda: _auth_state(), _lib_allowed, _custom_catalog)


# ── Bibliothèque privée « Autre » : vidéos des dossiers configurés (library_sources, genre « other ») ────────
_other_cache = {"ts": 0.0, "items": []}
_other_cache_lock = threading.Lock()
_OTHER_TTL = 20.0
_OTHER_MAX_DEPTH = 3
_other_thumb_sem = threading.Semaphore(2)

# Noms de fichiers → titres lisibles : « fr.faphouse.com-deepthroat-masterclass-p1080 » devient « Deepthroat masterclass »
# (le site d'origine passe en sous-titre, la résolution est lue dans le fichier). Les noms sans valeur (identifiants
# aléatoires, « 240P_400K_144015842 ») deviennent « Vidéo … ».
_OTHER_SITE_RX = re.compile(r"^(?:www\.)?((?:[a-z0-9][a-z0-9-]*\.)+(?:com|net|org|tv|xxx|fr|cc|co|me|to|io|porn|sex|club|info|biz|us|uk|de|es|it))(?=[-_ ]+)", re.I)
_OTHER_TECH = r"(?:p?(?:2160|1440|1080|720|576|480|360|240)p?|4k|uhd|fhd|hd|sd|hq|mp4|mkv|x264|h264|h\.?265|hevc|webrip|web-?dl|hdrip|\d{3,4}k|full[ _-]?hd)"
_OTHER_TECH_TAIL = re.compile(r"[\s._-]+" + _OTHER_TECH + r"$", re.I)
_OTHER_TECH_HEAD = re.compile(r"^" + _OTHER_TECH + r"[\s._-]+", re.I)
_OTHER_BRACKET_TECH = re.compile(r"\s*[\[(][^\])]*(?:\d{3,4}p|\b4k\b|\bhd\b|web|x26[45]|hevc|\.com)[^\])]*[\])]", re.I)
_OTHER_STRIP = " -_.,´`'\""


def _other_clean_title(stem: str):
    """(titre lisible, site d'origine) d'après le nom de fichier sans extension."""
    s = (stem or "").strip()
    site = ""
    # « Natallie N_video_46_2025-12-27 21_00_02 » → « Natallie N · Vidéo 46 », daté « 27 déc. 2025 · 21:00 »
    dm = re.fullmatch(r"(.+?)[ _]video[ _](\d+)[ _](\d{4})-(\d{2})-(\d{2})[ _](\d{2})[ _](\d{2})[ _]\d{2}", s, re.I)
    if dm and 1 <= int(dm.group(4)) <= 12:
        mois = ("janv.", "févr.", "mars", "avr.", "mai", "juin", "juil.", "août", "sept.", "oct.", "nov.", "déc.")
        return (f"{dm.group(1).replace('_', ' ').strip()} · Vidéo {int(dm.group(2))}",
                f"{int(dm.group(5))} {mois[int(dm.group(4)) - 1]} {dm.group(3)} · {dm.group(6)}:{dm.group(7)}")
    m = _OTHER_SITE_RX.match(s)
    if m:
        site = m.group(1).lower()
        parts = site.split(".")
        if len(parts) > 2 and len(parts[0]) <= 3:        # « fr.faphouse.com » → « faphouse.com »
            site = ".".join(parts[1:])
        s = s[m.end():].lstrip(_OTHER_STRIP)
    s = _OTHER_BRACKET_TECH.sub("", s)
    s = re.sub(r"[._-]+", " ", s) if " " not in s.strip() else s.replace("_", " ")
    s = re.sub(r"\s+", " ", s).strip(_OTHER_STRIP)
    for _ in range(4):                                  # « … masterclass p1080 », « 240P 400K … »
        n = _OTHER_TECH_HEAD.sub("", _OTHER_TECH_TAIL.sub("", s)).strip(_OTHER_STRIP)
        if n == s:
            break
        s = n
    if not s or re.fullmatch(r"[\d\s]+", s):
        s = ("Vidéo " + re.sub(r"\D", "", stem or "")[-9:]).strip()
    elif re.fullmatch(r"[A-Za-z0-9]{10,}", s) and re.search(r"[a-z]", s) and re.search(r"[A-Z]", s):
        s = "Vidéo " + s[:8]                            # identifiant aléatoire
    return s[:1].upper() + s[1:], site


def _other_scan() -> list:
    from app.core.library_sources import paths as _sp
    exts = _media_exts("video")
    items = []
    for root in _sp("other", []):
        stack = [(str(root), 0)]
        while stack:
            folder, depth = stack.pop()
            try:
                it = os.scandir(folder)
            except OSError:
                continue
            with it:
                for entry in it:
                    name = entry.name
                    if name.startswith(("$", ".")) or name.lower() in ("system volume information", "$recycle.bin"):
                        continue
                    try:
                        if entry.is_dir(follow_symlinks=False):
                            if depth < _OTHER_MAX_DEPTH:
                                stack.append((entry.path, depth + 1))
                        elif entry.is_file(follow_symlinks=False) and os.path.splitext(name)[1].lower() in exts:
                            st = entry.stat()
                            rel = os.path.relpath(folder, str(root))
                            stem = os.path.splitext(name)[0]
                            nice, site = _other_clean_title(stem)
                            items.append({"file_path": entry.path, "title": stem, "display_title": nice, "site": site,
                                          "filename": name, "folder": "" if rel == "." else rel,
                                          "size": st.st_size, "modified": st.st_mtime})
                    except OSError:
                        continue
    items.sort(key=lambda x: x["modified"], reverse=True)
    return items


# Durée / définition de chaque vidéo : lues UNE fois (ffprobe) puis gardées sur disque (cache/other_meta.db),
# en tâche de fond, sans jamais retarder l'affichage de la liste.
_other_meta_running = threading.Lock()


def _other_meta_db():
    import sqlite3 as _sq
    path = BASE / "cache" / "other_meta.db"
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = _sq.connect(str(path), timeout=10)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("""CREATE TABLE IF NOT EXISTS meta(path TEXT PRIMARY KEY, size INTEGER, mtime REAL,
                    duration REAL, width INTEGER, height INTEGER, probed_at REAL)""")
    return conn


def _other_meta_load() -> dict:
    try:
        conn = _other_meta_db()
        try:
            return {r[0]: (r[1], r[2], r[3], r[4], r[5]) for r in conn.execute(
                "SELECT path,size,mtime,duration,width,height FROM meta")}
        finally:
            conn.close()
    except Exception:
        return {}


def _other_probe_one(item: dict):
    """(durée s, largeur, hauteur) d'une vidéo, (0, 0, 0) si illisible."""
    try:
        r = subprocess.run(
            ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
             "stream=width,height:format=duration", "-of", "json", item["file_path"]],
            capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=20,
            creationflags=(subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0))
        data = json.loads(r.stdout or "{}") if r.returncode == 0 else {}
        st = (data.get("streams") or [{}])[0]
        return float((data.get("format") or {}).get("duration") or 0), int(st.get("width") or 0), int(st.get("height") or 0)
    except Exception:
        return 0.0, 0, 0


def _other_meta_job(todo: list) -> None:
    """Sonde les vidéos sans durée connue (3 à la fois) ; relâche le verrou à la fin."""
    from concurrent.futures import ThreadPoolExecutor
    try:
        conn = _other_meta_db()
        try:
            with ThreadPoolExecutor(max_workers=3) as pool:
                done = 0
                for item, (dur, w, h) in zip(todo, pool.map(_other_probe_one, todo)):
                    conn.execute("INSERT OR REPLACE INTO meta(path,size,mtime,duration,width,height,probed_at) VALUES(?,?,?,?,?,?,?)",
                                 (item["file_path"], item["size"], item["modified"], dur, w, h, time.time()))
                    done += 1
                    if done % 40 == 0:
                        conn.commit()
            conn.commit()
        finally:
            conn.close()
    except Exception as exc:
        print(f"[autre] sonde des durees : {exc}", flush=True)
    finally:
        _other_meta_running.release()


def _other_quality(height: int) -> str:
    return "4K" if height >= 2000 else "2K" if height >= 1400 else "1080p" if height >= 1000 else \
           "720p" if height >= 700 else "SD" if height > 0 else ""


def _refresh_other_catalog():
    items = _other_scan()
    with _other_cache_lock:
        _other_cache.update(ts=time.time(), items=items)
    return items


@app.route("/api/other/list")
def api_other_list():
    """Vidéos de la bibliothèque privée + l'état de lecture DE CE COMPTE (accès contrôlé par _library_access_guard).
    Champs par vidéo : titre lisible, durée, définition, position de reprise, « vu »…"""
    from app.core.library_sources import paths as _sp
    from app.core.userdb import FINISHED_RATIO as _FIN
    now = time.time()
    with _other_cache_lock:
        fresh = _other_cache["items"] and now - _other_cache["ts"] < _OTHER_TTL
        items = _other_cache["items"] if fresh else None
    if items is None:
        items = _refresh_other_catalog()
    meta = _other_meta_load()
    todo = [it for it in items if not (meta.get(it["file_path"]) and meta[it["file_path"]][0] == it["size"]
                                      and abs(meta[it["file_path"]][1] - it["modified"]) < 1)]
    probing = False
    if todo and _other_meta_running.acquire(blocking=False):
        probing = True
        threading.Thread(target=_other_meta_job, args=(todo,), daemon=True, name="cv-other-meta").start()
    elif todo:
        probing = True
    if not probing:
        _other_warm_maybe(items)
    user = _get_user() or {}
    progress, watched = {}, {}
    if user.get("id"):
        udb = get_user_db()
        progress = {r["file_path"]: r for r in udb.progress_rows(user["id"])}
        watched = udb.watched_times(user["id"])
    out = []
    for it in items:
        d = dict(it)
        m = meta.get(it["file_path"])
        dur, w, h = (m[2] or 0, m[3] or 0, m[4] or 0) if m else (0, 0, 0)
        pr = progress.get(it["file_path"]) or {}
        pos, pdur, last = int(pr.get("position") or 0), int(pr.get("duration") or 0), int(pr.get("updated_at") or 0)
        wat = int(watched.get(it["file_path"]) or 0)
        ref = dur or pdur
        finished = bool(pdur > 0 and pos >= pdur * _FIN)
        resumable = pos >= 10 and not finished and (wat == 0 or last > wat)
        d.update(duration=round(dur, 1), width=w, height=h, quality=_other_quality(h),
                 position=pos if resumable else 0, last_played=last,
                 pct=round(100 * pos / ref) if (resumable and ref > 0) else 0,
                 watched_at=wat, seen=bool(wat))
        out.append(d)
    return jsonify({"items": out, "total": len(out), "roots": list(_sp("other", [])), "probing": probing})


@app.route("/api/other/watched", methods=["POST"])
def api_other_watched():
    """Marque des vidéos de la bibliothèque privée « vues » / « non vues » pour CE compte (aucun titre n'entre dans
    l'historique partagé : pas de métadonnées transmises)."""
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    body = request.get_json(silent=True) or {}
    paths = [x for x in (body.get("paths") or []) if isinstance(x, str)][:500]
    paths = [x for x in paths if _library_of_path(x) == "other"]
    n = get_user_db().set_watched_many(user["id"], paths, bool(body.get("watched")))
    return jsonify({"ok": True, "count": n})


@app.route("/api/other/resume-clear", methods=["POST"])
def api_other_resume_clear():
    """« Retirer de Reprendre » / « Recommencer » : remet la position à 0 (le « vu » reste)."""
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    path = str((request.get_json(silent=True) or {}).get("path") or "")
    if _library_of_path(path) != "other":
        return jsonify({"error": "forbidden"}), 403
    get_user_db().reset_progress(user["id"], path)
    return jsonify({"ok": True})


def _other_thumb_paths(fp):
    import hashlib as _hl
    cache_dir = BASE / "cache" / "other_thumbs"
    cache_dir.mkdir(parents=True, exist_ok=True)
    key = _hl.md5(("mid2|" + os.path.normcase(str(fp))).encode("utf-8")).hexdigest()   # « mid2 » : image du MILIEU
    return cache_dir, key, cache_dir / f"{key}.jpg", cache_dir / f"{key}.fail"


def _other_thumb_make(fp):
    """Fabrique (si besoin) l'aperçu d'une vidéo → (chemin du JPEG ou None, « délai dépassé »). Image du MILIEU de
    la vidéo ; si elle est noire / presque vide, d'autres moments (30 %, 70 %) puis le début : on garde la plus remplie."""
    cache_dir, key, cache_fp, fail_fp = _other_thumb_paths(fp)
    if cache_fp.exists():
        return cache_fp, False
    # Échec DÉFINITIF mémorisé 1 jour (fichier illisible) ; jamais pour un simple délai dépassé.
    try:
        if fail_fp.exists() and time.time() - fail_fp.stat().st_mtime < 86400:
            return None, False
    except OSError:
        pass
    timed_out = False
    with _other_thumb_sem:
        if not cache_fp.exists():
            cflags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
            tid = threading.get_ident()
            tmp_fp = cache_dir / f"{key}.{tid}.tmp.jpg"            # jamais de JPEG à moitié écrit
            best_fp = cache_dir / f"{key}.{tid}.best.jpg"
            try:
                dur = float(_probe_duration(fp) or 0)
            except Exception:
                dur = 0.0
            seeks = ([dur * 0.5, dur * 0.3, dur * 0.7] if dur > 20 else []) + [8, 2, 0]
            best_size = 0
            for seek in seeks[:5]:
                try:
                    subprocess.run([FFMPEG_PATH, "-y", "-loglevel", "quiet", "-ss", f"{max(0.0, seek):.2f}", "-i", str(fp),
                                    "-vframes", "1", "-q:v", "5", "-vf", "scale=480:-2", str(tmp_fp)],
                                   capture_output=True, timeout=25, creationflags=cflags)
                except subprocess.TimeoutExpired:
                    timed_out = True
                    break
                except Exception:
                    pass
                try:
                    size = tmp_fp.stat().st_size if tmp_fp.exists() else 0
                except OSError:
                    size = 0
                if size > best_size:
                    os.replace(tmp_fp, best_fp)
                    best_size = size
                if best_size >= 6000:                              # image assez riche : ni noire ni vide
                    break
            if best_fp.exists():
                os.replace(best_fp, cache_fp)
            for leftover in (tmp_fp, best_fp):
                try:
                    leftover.unlink(missing_ok=True)
                except OSError:
                    pass
    if cache_fp.exists():
        return cache_fp, False
    if not timed_out:
        try:
            fail_fp.write_bytes(b"")
        except OSError:
            pass
    return None, timed_out


# Préparation des aperçus EN TÂCHE DE FOND (un à la fois, doucement) : la page s'affiche ensuite instantanément.
_other_warm = {"running": False, "last": 0.0}
_other_warm_lock = threading.Lock()


def _other_warm_job(items: list) -> None:
    try:
        for it in items:
            try:
                _other_thumb_make(Path(it["file_path"]))
            except Exception:
                pass
            time.sleep(0.25)
    finally:
        with _other_warm_lock:
            _other_warm["running"] = False
            _other_warm["last"] = time.time()


def _other_warm_maybe(items: list) -> None:
    with _other_warm_lock:
        if _other_warm["running"] or time.time() - _other_warm["last"] < 300:
            return
        todo = [it for it in items if not _other_thumb_paths(Path(it["file_path"]))[2].exists()]
        if not todo:
            _other_warm["last"] = time.time()
            return
        _other_warm["running"] = True
    threading.Thread(target=_other_warm_job, args=(todo,), daemon=True, name="cv-other-thumbs").start()


@app.route("/api/other/thumb")
def api_other_thumb():
    """Vignette d'une vidéo de la bibliothèque privée (ffmpeg, mise en cache disque)."""
    path = request.args.get("path", "")
    if not path:
        return abort(400)
    fp = Path(path)
    if _library_of_path(path) != "other":
        return abort(403)
    if not media_storage.exists(fp):
        return abort(404)
    cache_fp, _timed_out = _other_thumb_make(fp)
    if cache_fp is None:
        return abort(404)
    return send_file(str(cache_fp), mimetype="image/jpeg", max_age=86400)


@app.route("/api/admin/library-health")
def api_admin_library_health():
    """Tableau de bord SANTÉ de la bibliothèque (admin) — rapport COMPLET (29/09) :
    pour chaque film / série non reconnu, disparu, déplacé ou en double : fichier,
    dossier complet, partage (ou ancien partage disparu), taille, dates connues ;
    doublons avec la copie SERVIE et la MEILLEURE ; séries en plusieurs dossiers.
    Construit par app/core/library_health.py : lecture seule, getsize seulement sur
    des fichiers confirmés présents, disk_usage seulement sur les partages joignables.
    Les champs historiques (counts, duplicates, unmatched, missing_files, disks,
    storage…) gardent leur forme : l'APK les lit tels quels."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    import shutil as _sh
    from app.core.library_health import build_report
    from app.core.matcher import parse_name as _parse_name
    try:
        from app.core.scanner import NETWORK_SHARES
    except Exception:
        NETWORK_SHARES = []
    try:
        from app.core.series_scanner import SERIES_SHARES
    except Exception:
        SERIES_SHARES = []
    _ensure_valid_paths()
    try:
        _reach = _reachable_shares()
    except Exception:
        _reach = []
    rep = build_report(
        get_cache()._conn(), valid_paths=_valid_paths, reach=_reach,
        film_shares=list(NETWORK_SHARES), series_shares=list(SERIES_SHARES),
        disk_usage=_sh.disk_usage,
        theme_exists=lambda t, is_series: (SOUNDTRACK_DIR / f"{_soundtrack_key(t or '', is_series)}.m4a").exists(),
        quality_label=_quality_label, quality_score=_quality_score, parse_name=_parse_name,
        copy_rank=_copy_rank)
    return jsonify(rep)


# ── « Relancer l'association » (page Santé) : SIMULATION d'abord, puis application ──
# Matcher v2 (app/core/matcher.py) sur les films / séries NON RECONNUS et sur les
# associations DOUTEUSES (app/core/rematch.py). La simulation n'écrit RIEN ; seuls
# les choix cochés par l'admin sont appliqués (même effet que « Corriger »).
_rematch = {"running": False, "phase": "—", "done": 0, "total": 0, "dry": True,
            "results": None, "summary": None, "applied": None, "error": "",
            "started_at": 0, "finished_at": 0}
_rematch_lock = threading.Lock()


def _run_rematch_dry(include_missing: bool, suspects: bool):
    from app.core import rematch as _rm
    from app.core.matcher import load_rejects
    try:
        cache, tmdb = get_cache(), get_tmdb()
        _rematch["phase"] = "inventaire"
        try:
            reach = _reachable_shares()
        except Exception:
            reach = []
        items = _rm.collect(cache._conn(), valid_paths=_valid_paths, include_missing=include_missing,
                            suspects=suspects, reach=reach)
        _rematch["total"] = len(items)

        def prog(i, n, label):
            _rematch["done"] = i
            _rematch["phase"] = f"recherche TMDB {i}/{n}" + (f" · {label}" if label else "")
        res = _rm.propose(tmdb, items, progress=prog,
                          rejects_for=lambda k, key: load_rejects(cache._conn(), k, key))
        _rematch["results"] = res
        _rematch["summary"] = _rm.summarize(res)
        _rematch["phase"] = "terminé"
        print(f"[rematch] simulation : {ascii(_rematch['summary'])}", flush=True)
    except Exception as exc:
        _rematch["error"] = str(exc)
        _rematch["phase"] = "erreur"
        print(f"[rematch] simulation : {exc}", flush=True)
    finally:
        _rematch["running"] = False
        _rematch["finished_at"] = int(time.time())


def _run_rematch_apply(items: list, rejects: list, username: str = ""):
    from app.core import rematch as _rm
    from app.core.matcher import add_rejects
    rep = {"applied": 0, "failed": [], "rejected": 0, "movies": 0, "series": 0}
    try:
        cache, tmdb = get_cache(), get_tmdb()
        _rematch["total"] = len(items)
        for i, it in enumerate(items):
            _rematch["done"] = i
            _rematch["phase"] = f"application {i + 1}/{len(items)}"
            try:
                if it["kind"] == "series":
                    r = _rm.apply_series(cache, tmdb, it["key"], it["tmdb_id"])
                else:
                    r = _rm.apply_movie(cache, tmdb, it["key"], it["tmdb_id"])
            except Exception as exc:
                r = {"ok": False, "error": str(exc)}
            if r.get("ok"):
                rep["applied"] += 1
                rep["series" if it["kind"] == "series" else "movies"] += 1
            else:
                rep["failed"].append({"key": it["key"], "error": r.get("error") or "?"})
        try:
            rep["rejected"] = add_rejects(cache._conn(), [(x["kind"], x["key"], x["tmdb_id"]) for x in rejects])
        except Exception as exc:
            print(f"[rematch] refus : {exc}", flush=True)
        _rematch["done"] = len(items)
        _rematch["applied"] = rep
        _rematch["phase"] = "terminé"
        print(f"[rematch] {rep['applied']} association(s) appliquee(s) par {ascii(username)}, "
              f"{len(rep['failed'])} echec(s), {rep['rejected']} refus memorise(s)", flush=True)
        # Un titre demandé vient peut-être d'être reconnu : « Ajoutée » tout de suite.
        try:
            _requests_autocomplete(force=True)
        except Exception:
            pass
    except Exception as exc:
        _rematch["error"] = str(exc)
        _rematch["phase"] = "erreur"
    finally:
        _rematch["running"] = False
        _rematch["finished_at"] = int(time.time())


@app.route("/api/admin/rematch", methods=["POST"])
def api_admin_rematch():
    """Corps {dry:true, include_missing:false, suspects:true} → SIMULATION (défaut) ;
    {dry:false, items:[{kind:"movie"|"series", key, tmdb_id}], reject:[…]} → applique
    les choix validés et mémorise les refus (le scan ne les réappliquera jamais).
    Suivi : GET /api/admin/rematch-status."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    body = request.get_json(silent=True) or {}
    dry = bool(body.get("dry", True))

    def _clean(lst):
        out = []
        for x in (lst or [])[:500]:
            try:
                kind = "series" if str(x.get("kind")) == "series" else "movie"
                key = str(x.get("key") or "")
                tid = int(x.get("tmdb_id") or 0)
            except (TypeError, ValueError, AttributeError):
                continue
            if key and tid > 0:
                out.append({"kind": kind, "key": key, "tmdb_id": tid})
        return out
    items, rejects = _clean(body.get("items")), _clean(body.get("reject"))
    if not dry and not items and not rejects:
        return jsonify({"ok": False, "error": "rien à appliquer"}), 400
    with _rematch_lock:
        if _rematch["running"] or _admin_scan["running"] or _deep_rescan["running"]:
            return jsonify({"ok": False, "error": "une analyse est déjà en cours"}), 409
        _rematch.update(running=True, phase="démarrage", done=0, total=0, dry=dry, error="",
                        started_at=int(time.time()), finished_at=0, applied=None)
        if dry:
            _rematch.update(results=None, summary=None)
    if dry:
        threading.Thread(target=_run_rematch_dry, daemon=True, name="cv-rematch",
                         args=(bool(body.get("include_missing")), body.get("suspects", True) is not False)).start()
    else:
        threading.Thread(target=_run_rematch_apply, daemon=True, name="cv-rematch",
                         args=(items, rejects, user.get("username") or "")).start()
    return jsonify({"ok": True, "dry": dry, "items": len(items), "reject": len(rejects)})


@app.route("/api/admin/rematch-status")
def api_admin_rematch_status():
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    return jsonify(_rematch)


@app.route("/api/now-watching")
def api_now_watching():
    """Qui regarde quoi en ce moment (présence live, opt-out, sans soi-même)."""
    me  = _get_user()
    udb = get_user_db()
    now = time.time()
    out = []
    for uid, w in list(_now_watching.items()):
        if now - w["ts"] > 150:                 # inactif depuis > 2,5 min
            continue
        if me and uid == me.get("id"):          # pas soi-même
            continue
        if not udb.get_share_watching(uid):     # a désactivé le partage
            continue
        out.append({
            "username":    w["username"],
            "label":       w["label"],
            "position":    w["position"],
            "duration":    w["duration"],
            "poster":      w["poster"],
            "minutes_ago": int((now - w["ts"]) / 60),
        })
    out.sort(key=lambda x: x["minutes_ago"])
    return jsonify({"watching": out})


@app.route("/api/me/share-watching", methods=["GET", "POST"])
def api_share_watching():
    """Préférence « partager mon activité » (Qui regarde quoi)."""
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    udb = get_user_db()
    if request.method == "POST":
        d = request.get_json(force=True) or {}
        udb.set_share_watching(user["id"], bool(d.get("enabled")))
    return jsonify({"enabled": udb.get_share_watching(user["id"])})


# ══════════════════════════════════════════════════════════════════════════════
#  HUB D'APPAREILS — « Envoyer sur la TV », télécommande, handoff (Groupe A)
#  Registre in-memory des instances CinéVault en ligne (TV, tablette, téléphone).
#  Chaque appareil ouvre un canal SSE (/api/devices/listen) au démarrage ; un autre
#  appareil y dépose des commandes (play/pause/seek/message…) via /command.
#  Zéro dépendance nouvelle : réutilise l'auth par token + le pattern SSE + la
#  présence « qui regarde quoi » déjà en place. LAN de confiance = tout compte
#  connecté peut voir/piloter les appareils du foyer (télécommande parentale, cast…).
# ══════════════════════════════════════════════════════════════════════════════
_devices: dict = {}                 # device_id -> {device,name,kind,user_id,username,state,now,q,last_seen}
_devices_lock = threading.Lock()
_DEVICE_TTL = 25                    # s sans signe de vie → hors ligne

def _device_kind(raw):
    k = raw.lower().strip() if isinstance(raw, str) else ""
    if k in ("tv", "androidtv", "android_tv", "leanback"):   return "tv"
    if k in ("tablet", "tablette"):                          return "tablet"
    if k in ("web", "browser", "navigateur"):                return "web"
    if k == "pc":                                           return "pc"
    return "phone"

def _device_touch(device_id, user, name=None, kind=None):
    """Crée/rafraîchit un appareil. Retourne son dict (créé sous lock)."""
    from app.core.console_management import account_avatar_fields
    now = time.time()
    with _devices_lock:
        d = _devices.get(device_id)
        if d is not None and d["user_id"] != user["id"]:
            return None
        name = name.strip()[:80] if isinstance(name, str) else None
        if d is None:
            d = {"device": device_id, "name": name or "Appareil", "kind": _device_kind(kind),
                 "user_id": user["id"] if user else None,
                 "username": (user.get("display_name") or user.get("username")) if user else "?",
                 "state": "idle", "now": None, "q": queue.Queue(), "last_seen": now}
            _devices[device_id] = d
        else:
            if name: d["name"] = name
            if kind: d["kind"] = _device_kind(kind)
            if user:
                d["user_id"] = user["id"]
                d["username"] = user.get("display_name") or user.get("username") or "?"
            d["last_seen"] = now
        if user:
            d.pop('avatar_url', None)
            d.pop('avatar_color', None)
            d.update(account_avatar_fields(user))
        return d

def _device_online(d):
    return (time.time() - d.get("last_seen", 0)) <= _DEVICE_TTL

def _devices_gc():
    """Purge les appareils muets depuis > 1 h (anti-fuite mémoire)."""
    cutoff = time.time() - 3600
    with _devices_lock:
        for k in [k for k, v in _devices.items() if v.get("last_seen", 0) < cutoff]:
            _devices.pop(k, None)

def _device_public(d, me_id=None):
    now = d.get('now')
    if isinstance(now, dict):
        now = {key: value for key, value in now.items()
               if key not in {'track_id', 'session_id', 'server_file'}}
    return {"device": d["device"], "name": d["name"], "kind": d["kind"],
            "online": _device_online(d), "state": d.get("state", "idle"),
            "now": now, "username": d.get("username", "?"),
            "is_self": bool(me_id and d.get("user_id") == me_id),
            "handoff": bool(me_id and d.get("user_id") == me_id and d.get("handoff"))}


@app.route("/api/devices/listen")
def api_devices_listen():
    """Canal SSE : l'appareil s'enregistre et reçoit ses commandes en temps réel."""
    user = _get_user()
    if not user:
        return jsonify(error="auth"), 401
    device_id = (request.args.get("device") or "").strip()
    if not re.fullmatch(r"[A-Za-z0-9._:-]{1,120}", device_id):
        return abort(400)
    d = _device_touch(device_id, user, name=request.args.get("name"), kind=request.args.get("kind"))
    if d is None:
        return jsonify(error="device"), 403
    # File FRAÎCHE par connexion : une reconnexion supplante l'ancien canal (l'ancien
    # générateur, orphelin, se contentera de timeouts jusqu'à sa fermeture).
    q = queue.Queue()
    with _devices_lock:
        d["q"] = q
        d["handoff"] = request.args.get("handoff") == "1"

    def generate():
        try:
            yield f"event: hello\ndata: {json.dumps({'device': device_id})}\n\n"
            last_ping = time.time()
            while d.get("q") is q:
                try:
                    cmd = q.get(timeout=5)
                    if d.get("q") is not q:
                        return
                    yield f"event: cmd\ndata: {json.dumps(cmd)}\n\n"
                except queue.Empty:
                    pass
                now = time.time()
                d["last_seen"] = now
                if now - last_ping >= 15:
                    last_ping = now
                    yield ": ping\n\n"
        finally:
            with _devices_lock:
                if d.get("q") is q:
                    d["handoff"] = False

    return Response(stream_with_context(generate()), mimetype="text/event-stream",
                    headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


@app.route("/api/devices/heartbeat", methods=["POST"])
def api_devices_heartbeat():
    """L'appareil signale son état (ce qu'il joue, position) — alimente aussi « qui regarde quoi »."""
    user = _get_user()
    if not user:
        return jsonify(error="auth"), 401
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        return jsonify(error="device"), 400
    if user and data.get('state') in ('playing', 'buffering'):
        from app.core.restart_gate import gate
        if not gate.playback():
            return jsonify(error='Redémarrage du serveur'), 503, {'Retry-After': '5'}
    device_id = data.get("device")
    if not isinstance(device_id, str) or not re.fullmatch(r"[A-Za-z0-9._:-]{1,120}", device_id):
        return jsonify({"error": "device"}), 400
    d = _device_touch(device_id, user, name=data.get("name"), kind=data.get("kind"))
    if d is None:
        return jsonify(error="device"), 403
    with _devices_lock:
        d["state"] = data.get("state", d.get("state", "idle"))
        d["now"] = data.get("now") or None
    now = d.get("now") or {}
    if user and now and now.get("kind") in ("movie", "episode"):
        _track_watching(user, now.get("title", ""), now.get("code", ""),
                        now.get("position", 0), now.get("duration", 0), now.get("poster", ""))
    _devices_gc()
    return jsonify({"ok": True})


@app.route("/api/devices")
def api_devices_list():
    """Appareils du foyer en ligne — pour le sélecteur « Envoyer sur… » et la télécommande."""
    me = _get_user()
    me_id = me["id"] if me else None
    with _devices_lock:
        items = list(_devices.values())
    out = [_device_public(d, me_id) for d in items
           if d["kind"] not in ("pc", "web") or d.get("user_id") == me_id]
    out.sort(key=lambda x: (not x["online"], x["kind"] != "tv", x["name"].lower()))
    return jsonify({"devices": out})


@app.route("/api/devices/<device_id>/command", methods=["POST"])
def api_devices_command(device_id):
    """Dépose une commande pour un appareil cible (livrée par son canal SSE)."""
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    with _devices_lock:
        d = _devices.get(device_id)
        q = d["q"] if d else None
    if not d:
        return jsonify({"error": "device_not_found"}), 404
    if not _device_online(d):
        return jsonify({"error": "device_offline"}), 409
    cmd = request.get_json(silent=True)
    action = cmd.get("action") if isinstance(cmd, dict) else None
    if not isinstance(action, str) or not action.strip() or action.startswith("handoff_"):
        return jsonify({"error": "action"}), 400
    cmd["from"] = user.get("display_name") or user.get("username") or "?"
    cmd["ts"] = time.time()
    q.put(cmd)
    print(f"[devices] -> {d['name']} ({d['kind']}) : {cmd.get('action')}", flush=True)
    return jsonify({"ok": True})


@app.route("/api/devices/unregister", methods=["POST"])
def api_devices_unregister():
    """L'appareil quitte proprement (fermeture app). Compte obligatoire, et on ne
    retire que SES appareils (ou un appareil anonyme) ; l'admin peut tout retirer —
    avant, n'importe qui pouvait débrancher la TV du salon d'« Envoyer sur… »."""
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    data = request.get_json(force=True, silent=True) or {}
    device_id = str(data.get("device") or "").strip()
    if not device_id:
        return jsonify({"error": "device"}), 400
    with _devices_lock:
        d = _devices.get(device_id)
        if d is None:
            return jsonify({"ok": True, "removed": False})
        owner = d.get("user_id")
        if owner and owner != user.get("id") and not _is_admin(user):
            return jsonify({"error": "forbidden"}), 403
        _devices.pop(device_id, None)
    return jsonify({"ok": True, "removed": True})


# ══════════════════════════════════════════════════════════════════════════════
#  LA SALLE DES MACHINES — mission control admin (Groupe A)
#  Agrège GPU (nvidia-smi), CPU/RAM (psutil), appareils du foyer (_devices), flux
#  de transcodage actifs (_active_streams) et partages NAS. Pensé pour du POLLING
#  toutes les ~2-3 s → GPU caché 2 s, partages cachés 10 s (probe SMB coûteuse).
# ══════════════════════════════════════════════════════════════════════════════
_MR_GPU = {"ts": 0.0, "data": None}
_MR_SHARES = {"ts": 0.0, "data": None}

def _gpu_stats():
    if _MR_GPU["data"] is not None and time.time() - _MR_GPU["ts"] < 2:
        return _MR_GPU["data"]
    def _q(fields):
        r = subprocess.run(["nvidia-smi", f"--query-gpu={fields}", "--format=csv,noheader,nounits"],
                           capture_output=True, text=True, timeout=3)
        rows = [l for l in (r.stdout or "").strip().splitlines() if l.strip()]
        return [p.strip() for p in rows[0].split(",")] if rows else None
    def _num(x):
        try:
            return round(float(x), 1)
        except Exception:
            return 0.0
    out = {"present": False}
    try:
        # Champs UNIVERSELLEMENT supportés d'abord (une carte présente ne doit jamais
        # renvoyer present:false à cause d'un champ non supporté).
        p = _q("name,utilization.gpu,memory.used,memory.total,temperature.gpu")
        if p:
            out = {"present": True, "name": p[0], "util": _num(p[1]),
                   "mem_used": _num(p[2]), "mem_total": _num(p[3]), "temp": _num(p[4]),
                   "enc": 0.0, "dec": 0.0}
            try:
                pe = _q("utilization.encoder,utilization.decoder")
                if pe:
                    out["enc"] = _num(pe[0])
                    out["dec"] = _num(pe[1])
            except Exception:
                pass
    except Exception:
        pass
    _MR_GPU["ts"] = time.time()
    _MR_GPU["data"] = out
    return out

def _mr_shares():
    if _MR_SHARES["data"] is not None and time.time() - _MR_SHARES["ts"] < 10:
        return _MR_SHARES["data"]
    import shutil
    try:
        from app.core.scanner import NETWORK_SHARES
    except Exception:
        NETWORK_SHARES = []
    try:
        from app.core.series_scanner import SERIES_SHARES
    except Exception:
        SERIES_SHARES = []
    reach = set(str(s).rstrip("\\").lower() for s in _reachable_shares())
    out = []
    for share in list(NETWORK_SHARES) + list(SERIES_SHARES):
        name = str(share).rstrip("\\").split("\\")[-1]
        online = str(share).rstrip("\\").lower() in reach
        d = {"name": name, "online": online, "total": 0, "used": 0, "free": 0, "pct": 0}
        if online:   # disk_usage SEULEMENT si joignable (sinon blocage SMB ~20 s)
            try:
                u = shutil.disk_usage(str(share))
                d.update(total=u.total, used=u.used, free=u.free,
                         pct=round(u.used * 100 / u.total) if u.total else 0)
            except Exception:
                pass
        out.append(d)
    _MR_SHARES["ts"] = time.time()
    _MR_SHARES["data"] = out
    return out

@app.route("/api/admin/machine-room")
def api_admin_machine_room():
    """Mission control (admin) : GPU, CPU/RAM, appareils du foyer, transcodages, partages."""
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    import platform
    now = time.time()
    sysinfo = {"os": platform.system() + " " + platform.release(), "hostname": platform.node(),
               "cpu_cores": os.cpu_count() or 0, "cpu_pct": 0,
               "ram_used": 0, "ram_total": 0, "ram_pct": 0}
    try:
        import psutil
        sysinfo["cpu_pct"] = round(psutil.cpu_percent(interval=0.12))
        vm = psutil.virtual_memory()
        sysinfo.update(ram_used=vm.used, ram_total=vm.total, ram_pct=round(vm.percent))
    except Exception:
        pass
    # Appareils du foyer (tous comptes, l'admin voit tout)
    with _devices_lock:
        items = list(_devices.values())
    devs = []
    for d in items:
        pub = _device_public(d, user["id"])
        pub["mins_ago"] = int((now - d.get("last_seen", now)) / 60)
        devs.append(pub)
    devs.sort(key=lambda x: (not x["online"], x["kind"] != "tv", x["name"].lower()))
    # Flux de transcodage ffmpeg en cours (le direct-play n'en crée pas)
    with _active_streams_lock:
        snap = list(_active_streams.items())
    streams = []
    for key, proc in snap:
        ip, _, fp = key.partition("|")
        ip = ip.split("~", 1)[0]          # « ip~sid » (voir _stream_owner_key)
        try:
            alive = proc.poll() is None
        except Exception:
            alive = False
        if alive:
            streams.append({"ip": ip, "file": os.path.basename(fp) or fp})
    return jsonify({"ts": now, "gpu": _gpu_stats(), "system": sysinfo,
                    "devices": devs, "streams": streams, "shares": _mr_shares()})


# ══════════════════════════════════════════════════════════════════════════════
@app.route("/api/new-content")
def api_new_content():
    """Contenu ajouté depuis `since` (ISO) — pour la notif « nouveau contenu »."""
    import datetime as _dt
    since = request.args.get("since", "")
    now_iso = _dt.datetime.now().isoformat()
    movies, episodes = [], []
    if since:
        try:
            conn = get_cache()._conn()
            for r in conn.execute(
                    "SELECT title, poster_path, MIN(added_at) AS first_seen FROM movies "
                    "WHERE COALESCE(missing,0)=0 AND title!='' "
                    "GROUP BY CASE WHEN tmdb_id>0 THEN tmdb_id ELSE file_path END "
                    "HAVING first_seen>? ORDER BY first_seen DESC LIMIT 40",
                    (_dt.datetime.fromisoformat(since.replace("Z", "+00:00")).timestamp(),)).fetchall():
                movies.append({"title": r["title"], "poster_path": r["poster_path"] or ""})
            for r in conn.execute(
                    "SELECT e.season_number AS s, e.episode_number AS e, sh.name AS show, sh.poster_path AS poster "
                    "FROM episodes e LEFT JOIN tv_shows sh ON e.show_key=sh.show_key "
                    "WHERE e.cached_at > ? ORDER BY e.cached_at DESC LIMIT 40", (since,)).fetchall():
                episodes.append({"show": r["show"] or "", "season": r["s"] or 0,
                                 "episode": r["e"] or 0, "poster_path": r["poster"] or ""})
        except Exception:
            pass
    return jsonify({"now": now_iso, "movies": movies, "episodes": episodes,
                    "total": len(movies) + len(episodes)})


# ══════════════════════════════════════════════════════════════════════════════
# REPRISE · « TERMINÉ » · ÉPISODE SUIVANT (contrats C4 + C5)
# ══════════════════════════════════════════════════════════════════════════════
# Une SEULE règle « terminé » pour tout le serveur (C4) : position ≥ 92 % de la durée
# OU position ≥ début du générique de fin quand segments.db le connaît. Terminé ⇒ vu
# pour CE compte, hors de « Reprendre », « Lire » repart de 0 (resume_at=0). Les
# réponses exposent `finished` : les clients ne recalculent plus avec leurs seuils.
try:
    from app.core.userdb import FINISHED_RATIO          # constante UNIQUE (C4)
except Exception:                                       # pragma: no cover
    FINISHED_RATIO = 0.92

_credits_cache: dict = {}        # file_path → (instant, début du générique ou 0.0)
_CREDITS_TTL = 600.0


def _credits_start(fp: str) -> float:
    """Début du générique de FIN publié (gate de confiance de segments.db appliqué),
    0.0 si inconnu. Cache mémoire 10 min : appelé pour chaque ligne de « Reprendre »."""
    if not fp:
        return 0.0
    now = time.time()
    hit = _credits_cache.get(fp)
    if hit and now - hit[0] < _CREDITS_TTL:
        return hit[1]
    cs = 0.0
    try:
        seg = (get_segments_db().segments(fp) or {}).get("credits")
        if seg and seg.get("start"):
            cs = float(seg["start"])
    except Exception:
        cs = 0.0
    if len(_credits_cache) > 20000:
        _credits_cache.clear()
    _credits_cache[fp] = (now, cs)
    return cs


def _is_finished(fp: str, pos, dur) -> bool:
    """Règle UNIQUE « terminé » (C4)."""
    try:
        pos, dur = float(pos or 0), float(dur or 0)
    except (TypeError, ValueError):
        return False
    if dur <= 0 or pos <= 0:
        return False
    if pos >= dur * FINISHED_RATIO:
        return True
    if pos >= dur * 0.5:
        cs = _credits_start(fp)
        # Un « générique » qui commencerait avant la moitié du titre (ou après sa fin)
        # est un faux positif de détection : on ne s'y fie pas.
        if dur * 0.5 <= cs < dur and pos >= cs - 2:
            return True
    return False


def _epoch(v) -> int:
    """Horodatage → epoch s (users.db stocke des entiers, watch_progress de l'ISO)."""
    if v is None or v == "":
        return 0
    if isinstance(v, (int, float)):
        return int(v)
    s = str(v).strip()
    try:
        return int(float(s))
    except ValueError:
        pass
    try:
        from datetime import datetime as _dtm
        return int(_dtm.fromisoformat(s).timestamp())
    except Exception:
        return 0


def _progress_auth():
    """(user, réponse_401 | None) pour les routes de progression (R14).
    Jeton PRÉSENTÉ (en-tête X-Auth-Token ou ?tk=) mais invalide / expiré → 401
    {error:'auth_expired'} : plus JAMAIS de repli silencieux sur la progression
    GLOBALE (on y lisait la reprise d'un autre membre, et on y perdait la sienne).
    Sans aucun jeton (accès anonyme historique) → (None, None)."""
    user = _get_user()
    if user:
        return user, None
    try:
        explicit = ((request.headers.get("X-Auth-Token") or "").strip()
                    or (request.args.get("tk") or "").strip())
    except RuntimeError:
        explicit = ""
    if explicit:
        return None, (jsonify({"ok": False, "error": "auth_expired",
                               "reason": "Session expirée : reconnecte-toi."}), 401)
    return None, None


def _progress_payload(fp: str, pos, dur, updated_at=0) -> dict:
    """Réponse GET de progression. `position` reste la position BRUTE (barres de
    progression) ; `resume_at` = où « Lire » doit démarrer (0 si terminé)."""
    try:
        pos = int(float(pos or 0))
        dur = int(float(dur or 0))
    except (TypeError, ValueError):
        pos, dur = 0, 0
    fin = _is_finished(fp, pos, dur)
    return {"position": pos, "duration": dur, "finished": fin,
            "resume_at": 0 if fin else pos, "updated_at": _epoch(updated_at)}


def _progress_get(fp: str, user) -> dict:
    if user:
        p = get_user_db().get_progress(user["id"], fp) or {}
        return _progress_payload(fp, p.get("position"), p.get("duration"), p.get("updated_at"))
    r = get_cache()._conn().execute(
        "SELECT position_secs, duration_secs, updated_at FROM watch_progress WHERE file_path=?",
        (fp,)).fetchone()
    if not r:
        return _progress_payload(fp, 0, 0, 0)
    return _progress_payload(fp, r[0], r[1], r[2])


def _progress_post(fp: str, user):
    """POST commun films / épisodes (le type est déduit de la BASE, pas de la route :
    un ancien web envoyait parfois un épisode sur /api/movies/progress).
    Corps : {position, duration, [client_ts], [session_id], [playing]} — cf. userdb.save_progress."""
    cache = get_cache()
    conn  = cache._conn()
    # force=True comme l'ancienne route : un client qui oublie le Content-Type JSON
    # (fetch keepalive, vieux APK, appli bureau) ne doit pas enregistrer position 0.
    data  = request.get_json(force=True, silent=True) or {}
    if not isinstance(data, dict):
        data = {}
    try:
        pos = max(0, int(float(data.get("position") or 0)))
    except (TypeError, ValueError):
        pos = 0
    try:
        dur = max(0, int(float(data.get("duration") or 0)))
    except (TypeError, ValueError):
        dur = 0
    m = conn.execute("SELECT title,year,tmdb_id,poster_path FROM movies WHERE file_path=?",
                     (fp,)).fetchone()
    e = None
    if not m:
        e = conn.execute("""
            SELECT e.title, e.season_number, e.episode_number, s.name, s.poster_path, s.tmdb_id
            FROM episodes e LEFT JOIN tv_shows s ON e.show_key=s.show_key
            WHERE e.file_path=?""", (fp,)).fetchone()

    if not user:
        # Accès anonyme (sans jeton) : ancienne table GLOBALE, jamais de durée 0
        # par-dessus une vraie durée.
        if dur <= 0:
            old = cache.get_watch_progress(fp) or {}
            dur = int(old.get("duration") or 0)
        fin = _is_finished(fp, pos, dur)
        cache.save_watch_progress(fp, pos, dur)
        if fin:
            try:
                tbl = "movies" if m else "episodes"
                conn.execute(f"UPDATE {tbl} SET watch_status='watched' WHERE file_path=? "
                             "AND (watch_status IS NULL OR watch_status!='watched')", (fp,))
                conn.commit()
            except Exception:
                pass
        return jsonify({"ok": True, "applied": True, "finished": fin,
                        "updated_at": int(time.time())})

    udb = get_user_db()
    eff_dur = dur
    if eff_dur <= 0:                                  # durée pas encore connue du client
        eff_dur = int((udb.get_progress(user["id"], fp) or {}).get("duration") or 0)
    fin = _is_finished(fp, pos, eff_dur)
    pv = data.get("playing")
    playing = None if pv is None else (pv if isinstance(pv, bool)
                                       else str(pv).strip().lower() in ("1", "true", "yes"))
    sid = str(data.get("session_id") or "").strip()[:64] or None
    # Plus d'écriture dans la table GLOBALE pour un compte (R14) : elle mélangeait
    # toute la famille et ne sert qu'à l'accès sans compte.
    if m:
        meta = dict(title=m["title"] or "", year=m["year"] or 0, tmdb_id=m["tmdb_id"] or 0,
                    poster_path=m["poster_path"] or "", media_type="movie")
        label, code, poster = m["title"] or "", "", m["poster_path"] or ""
    elif e:
        meta = dict(title=e["title"] or "", tmdb_id=e["tmdb_id"] or 0,
                    poster_path=e["poster_path"] or "", media_type="episode",
                    series_title=e["name"] or "", season=e["season_number"] or 0,
                    episode=e["episode_number"] or 0)
        label, poster = e["name"] or "", e["poster_path"] or ""
        code = (f"S{int(e['season_number']):02d}E{int(e['episode_number'] or 0):02d}"
                if e["season_number"] else "")
    else:
        meta = dict(media_type="movie")               # YouTube / fichier hors bibliothèque
        label, code, poster = Path(fp).stem, "", ""
    res = udb.save_progress(user["id"], fp, pos, dur, finished=fin,
                            client_ts=data.get("client_ts"), session_id=sid,
                            playing=playing, **meta) or {}
    applied = bool(res.get("applied", True))
    if applied and (res.get("duration") or 0) > 0:
        # Présence « qui regarde quoi » : pas sur un envoi sans durée (lecteur fermé).
        owner = _library_of_path(fp)
        if owner is None or owner in _libacc.IDS and owner not in _libacc.PRIVATE:
            _track_watching(user, label, code, pos, res.get("duration") or 0, poster)
            if sid and (m or e):
                from app.core.console_playing_file import remember_video
                remember_video(user['id'], sid, fp, 'movie' if m else 'episode',
                               label, code, e['title'] if e else '')
    out = {"ok": True, "applied": applied, "finished": bool(res.get("finished", fin)),
           # Horodatage serveur de la ligne GARDÉE (epoch s) : l'APK s'en sert pour sa
           # synchro hors-ligne (client_ts), le web pour arbitrer ses onglets (R13).
           "updated_at": _epoch(res.get("updated_at"))}
    try:
        # « Vu » du compte après cette écriture (cache-07 : le client rafraîchit sa
        # pastille à la fermeture du lecteur sans recharger toute la liste).
        out["watched"] = bool(udb.is_watched(user["id"], fp))
    except Exception:
        pass
    if not applied:
        # Écriture refusée (périmée / fantôme) : on renvoie ce que le serveur garde,
        # en 200 pour que la file hors-ligne de l'APK n'insiste pas indéfiniment.
        out.update(stale=True, reason=res.get("reason", ""),
                   **_progress_payload(fp, res.get("position"), res.get("duration"),
                                       res.get("updated_at")))
    return jsonify(out)


@app.route("/api/movies/progress", methods=["GET", "POST"])
def api_movie_progress():
    """Progression d'un fichier pour le compte courant.
    GET  → {position, duration, finished, resume_at, updated_at}
    POST {position, duration, client_ts?, session_id?, playing?}
         → {ok, applied, finished[, stale, reason, position…]}"""
    fp = request.args.get("path", "")
    if not fp:
        return abort(400)
    user, err = _progress_auth()
    if err:
        return err
    fp = _canonical_media_path(fp)
    if request.method == "POST":
        return _progress_post(fp, user)
    return jsonify(_progress_get(fp, user))


@app.route("/api/movies/progress/reset", methods=["POST"])
def api_movie_progress_reset():
    """« Recommencer depuis le début » : remet la progression à 0 SANS toucher
    l'historique (le film reste marqué vu) → plus de mauvaise reprise.

    Compat anciens clients (web static/, APK installés) : leur « Retirer de
    Reprendre » appelle CETTE route. Sur un ÉPISODE, remettre à 0 ne suffisait pas (la
    carte « Épisode suivant » était recalculée aussitôt) → on masque aussi la série
    pour ce compte (comme /api/in-progress/hide), SAUF si l'épisode vient d'être coché
    « vu » (« Marquer comme vu » = vu puis reset : là, la série doit AVANCER)."""
    data = request.get_json(silent=True) or {}
    fp = data.get("path") or request.args.get("path", "")
    if not fp:
        return abort(400)
    user, err = _progress_auth()
    if err:
        return err
    if not user:
        get_cache().save_watch_progress(fp, 0, 0)   # anonyme → repart de 0
        return jsonify({"ok": True})
    udb = get_user_db()
    hidden = ""
    try:
        # « Vient d'être coché vu » = le « vu » couvre la progression (set_watched /
        # set_watched_many le datent ≥ la progression). Un « vu » PLUS ANCIEN que la
        # progression = revisionnage en cours qu'on retire → masquer quand même.
        prev_ts = int((udb.get_progress(user["id"], fp) or {}).get("updated_at") or 0)
        udb.reset_progress(user["id"], fp)
        r = get_cache()._conn().execute(
            "SELECT show_key FROM episodes WHERE file_path=?", (fp,)).fetchone()
        w_ts = udb.watched_at(user["id"], fp)
        if r and r[0] and (w_ts is None or w_ts < prev_ts):
            hidden = "show:" + r[0]
            udb.hide_resume(user["id"], hidden)
    except Exception as exc:
        print(f"[progress] reset : {exc}", flush=True)
    return jsonify({"ok": True, "hidden": hidden})


@app.route("/api/in-progress/hide", methods=["POST"])
def api_in_progress_hide():
    """« Retirer de Reprendre » pour CE compte (R09 / vu-02).
    Corps {file_path, show_key?}. Épisode → toute la série est masquée (show_key
    retrouvé par le serveur si absent) ; film / YouTube → ce fichier. La progression
    n'est PAS effacée : rouvrir le titre reprend au même endroit, et la carte revient
    d'elle-même dès qu'une lecture (ou un « vu ») est plus récente que le masquage."""
    user, err = _progress_auth()
    if err:
        return err
    with _resume_cache_lock:
        _resume_cache.clear()          # la carte retirée ne doit pas rester 6 s dans le cache
    data = request.get_json(silent=True) or {}
    fp = str(data.get("file_path") or data.get("path") or "").strip()
    sk = str(data.get("show_key") or "").strip()
    if not fp and not sk:
        return jsonify({"ok": False, "error": "file_path ou show_key requis"}), 400
    if fp and not sk:
        try:
            r = get_cache()._conn().execute(
                "SELECT show_key FROM episodes WHERE file_path=?", (fp,)).fetchone()
            if r and r[0]:
                sk = r[0]
        except Exception:
            pass
    if not user:
        # Sans compte : pas de masquage persistant possible → ancien comportement.
        if fp:
            get_cache().save_watch_progress(fp, 0, 0)
        return jsonify({"ok": True, "persisted": False})
    key = ("show:" + sk) if sk else ("file:" + fp.lower())
    get_user_db().hide_resume(user["id"], key)
    return jsonify({"ok": True, "persisted": True, "key": key})


# ── Existence / lisibilité bornées (R10) ──────────────────────────────────────
_exists_pool = None
_exists_pool_lock = threading.Lock()
_neg_exists: dict = {}           # chemin (minuscules) → instant du dernier « absent »
_readable_inflight: dict = {}    # chemin → Future de _is_readable encore en cours
_readable_inflight_lock = threading.Lock()
_NEG_EXISTS_TTL = 600.0


def _io_pool():
    """Petit pool dédié aux stat()/lectures SMB : un partage mort ne bloque jamais le
    thread waitress au-delà du délai choisi (le thread du pool, lui, finira seul)."""
    global _exists_pool
    if _exists_pool is None:
        with _exists_pool_lock:
            if _exists_pool is None:
                from concurrent.futures import ThreadPoolExecutor
                _exists_pool = ThreadPoolExecutor(max_workers=16, thread_name_prefix="cv-io")
    return _exists_pool


def _exists_bounded(paths, timeout: float = 1.0) -> set:
    """Chemins (minuscules) qui existent, pour des fichiers ABSENTS de _valid_paths
    (recalculé toutes les 30 min seulement → un titre ajouté par le pilote auto y
    manquait). stat en parallèle et borné dans le temps ; un « présent » est ajouté à
    _valid_paths, un « absent » mémorisé 10 min (un fantôme n'est pas re-testé à
    chaque requête). Délai dépassé = inconnu = absent pour cette requête."""
    found, todo = set(), []
    now = time.time()
    for p in dict.fromkeys(p for p in (paths or []) if p):
        low = p.lower()
        if low in _valid_paths:
            found.add(low)
            continue
        t = _neg_exists.get(low)
        if t and now - t < _NEG_EXISTS_TTL:
            continue
        todo.append(p)
    if not todo:
        return found
    from concurrent.futures import wait as _fwait
    futs = {_io_pool().submit(os.path.exists, p): p for p in todo}
    done, _ = _fwait(list(futs), timeout=timeout)
    if len(_neg_exists) > 20000:
        _neg_exists.clear()
    for f in done:
        low = futs[f].lower()
        try:
            ok = bool(f.result())
        except Exception:
            ok = False
        if ok:
            found.add(low)
            _neg_exists.pop(low, None)
            if _valid_paths:            # jamais sur le set VIDE (= « pas encore calculé »)
                with _valid_lock:
                    _valid_paths.add(low)
        else:
            _neg_exists[low] = now
    return found


def _unreadable_among(paths, timeout: float = 2.5) -> set:
    """Chemins (minuscules) dont les DONNÉES sont illisibles (disque mourant : le
    listing répond mais read() échoue — cf. _is_readable, même verdict que
    /api/stream et /api/stream/check). En parallèle, borné : sans réponse à temps =
    inconnu = on garde la carte."""
    paths = [p for p in dict.fromkeys(p for p in (paths or []) if p)]
    if not paths:
        return set()
    from concurrent.futures import wait as _fwait
    # log=False : ce n'est pas une lecture — pas de faux « [stream] 502 » dans le journal
    # à chaque affichage de l'accueil. Une sonde ENCORE EN COURS (partage SMB figé) est
    # réutilisée : sinon chaque rafraîchissement de l'accueil empilait ~45 open() de
    # plus dans la file du pool, derrière des threads bloqués.
    pool = _io_pool()                       # (prend _exists_pool_lock : hors du verrou)
    futs = {}
    with _readable_inflight_lock:
        for k in [k for k, f in _readable_inflight.items() if f.done()]:
            _readable_inflight.pop(k, None)
        for p in paths:
            f = _readable_inflight.get(p)
            if f is None:
                f = pool.submit(_is_readable, Path(p), False)
                _readable_inflight[p] = f
            futs[f] = p
    done, _ = _fwait(list(futs), timeout=timeout)
    bad = set()
    for f in done:
        try:
            if f.result() is False:
                bad.add(futs[f].lower())
        except Exception:
            pass
    return bad


def _resolve_live_path(conn, fp: str, tmdb_id=None, ep_key=None, dead: bool = False,
                       budget=None) -> str:
    """Vrai fichier jouable pour une carte « Reprendre » : `fp` s'il est vivant (dans
    _valid_paths, ou stat borné s'il vient d'être ajouté — R10), sinon une autre copie
    VIVANTE (missing=0) du même film / épisode (fichier renommé, partage renuméroté) ;
    '' si aucune. `dead` = la fiche de fp est marquée missing (disque mort / illisible).
    `budget` = [n] stat autorisés pour toute la requête (jamais 25 stat SMB d'affilée)."""
    if not fp:
        return ""
    low = fp.lower()
    if not dead:
        if not _valid_paths or low in _valid_paths:
            return fp                        # set pas prêt OU fichier connu vivant
        if budget is not None and budget[0] > 0:
            budget[0] -= 1
            if low in _exists_bounded([fp]):
                return fp
    try:
        if ep_key:
            sk, sn, en = ep_key
            cand = conn.execute(
                "SELECT file_path FROM episodes WHERE show_key=? AND season_number=? "
                "AND episode_number=? AND COALESCE(missing,0)=0 ORDER BY file_path",
                (sk, sn, en)).fetchall()
        elif tmdb_id:
            cand = conn.execute(
                "SELECT file_path FROM movies WHERE tmdb_id=? AND COALESCE(missing,0)=0 "
                "ORDER BY COALESCE(video_height,0) DESC, file_path", (tmdb_id,)).fetchall()
        else:
            cand = []
    except Exception:
        cand = []
    for rr in cand:
        p = rr[0] or ""
        if p and p.lower() != low and (not _valid_paths or p.lower() in _valid_paths):
            return p
    return ""


def _resume_activity(user) -> dict:
    """Toute l'activité de visionnage du compte (ou de l'accès anonyme) :
    {"progress": {chemin_min: {file_path, position, duration, updated_at, finished}},
     "watched":  {chemin_min: horodatage du « vu » (0 = inconnu / import en masse)},
     "watched_paths": [chemins « vus » en casse d'origine, compte seulement]}.
    Base UNIQUE de « Reprendre », de l'épisode suivant et de la fiche série."""
    prog: dict = {}
    watched: dict = {}
    wpaths: list = []                 # chemins « vus » en casse d'origine (requêtes SQL)
    if user:
        udb = get_user_db()
        rows = udb.progress_rows(user["id"])
        try:
            wt = udb.watched_times(user["id"])
        except Exception:
            wt = {p: 0 for p in udb.watched_paths(user["id"])}
        # Import EN MASSE (migration « vu » global → par compte : 144 lignes à la même
        # seconde, toutes séries confondues) : ce n'est pas une activité datée. Ces
        # « vus » servent à sauter les épisodes, pas à ramener des dizaines de vieilles
        # séries en tête de « Reprendre ». (Un marquage de saison, lui, est horodaté
        # épisode par épisode et reste une vraie activité.)
        _per_sec: dict = {}
        for ts in (wt or {}).values():
            _per_sec[int(ts or 0)] = _per_sec.get(int(ts or 0), 0) + 1
        _bulk = {ts for ts, n in _per_sec.items() if n >= 40}
        for p, ts in (wt or {}).items():
            if p:
                low = p.lower()
                ts = 0 if int(ts or 0) in _bulk else int(ts or 0)
                watched[low] = max(watched.get(low, 0), ts)
                wpaths.append(p)
    else:
        conn = get_cache()._conn()
        rows = [{"file_path": r[0], "position": r[1], "duration": r[2], "updated_at": r[3]}
                for r in conn.execute(
                    "SELECT file_path, position_secs, duration_secs, updated_at FROM watch_progress")]
        # Anonyme : crochet « vu » GLOBAL, sans date (ne sert qu'à sauter les vus).
        for tbl in ("episodes", "movies"):
            try:
                for r in conn.execute(f"SELECT file_path FROM {tbl} WHERE watch_status='watched'"):
                    if r[0]:
                        watched.setdefault(r[0].lower(), 0)
            except Exception:
                pass
    for r in rows:
        fp = r.get("file_path") or ""
        if not fp:
            continue
        pos, dur = int(r.get("position") or 0), int(r.get("duration") or 0)
        ts = _epoch(r.get("updated_at"))
        low = fp.lower()
        cur = prog.get(low)
        if cur and cur["updated_at"] >= ts:
            continue
        prog[low] = {"file_path": fp, "position": pos, "duration": dur, "updated_at": ts,
                     "finished": _is_finished(fp, pos, dur)}
    return {"progress": prog, "watched": watched, "watched_paths": wpaths}


def _is_partial(prow: dict, watched_ts) -> bool:
    """Entamé et pas terminé, et pas coché « vu » APRÈS cette progression."""
    return bool(prow) and not prow["finished"] and prow["position"] > 8 \
        and prow["duration"] > 60 and not (watched_ts is not None and watched_ts >= prow["updated_at"])


def _series_next_up(eps: list, act: dict, allow_gap: bool = False, first_if_none: bool = False,
                    is_live=None, resolve=None):
    """Épisode à proposer pour UNE série (contrat C5) → (next_up | None, dernière activité).

    eps : épisodes de la série (TOUTES versions / clés jumelles), dicts avec file_path,
          season_number, episode_number, title, still_path, missing, video_height.
    Règle : ancre = activité la plus RÉCENTE (date ; à date égale, le plus loin en S/E —
    une saison cochée d'un coup), saison 0 exclue sauf un hors-série EN COURS qui est
    la toute dernière activité.
      - ancre en cours → on reprend CET épisode à sa position ;
      - ancre terminée / vue → premier épisode NON VU situé APRÈS elle (les vus sont
        sautés ; s'il est entamé, on le reprend à SA position).
    allow_gap     : rien après l'ancre → premier épisode non vu de la série (fiche).
    first_if_none : aucune activité → premier épisode de la 1re saison non spéciale.
    is_live(ep)   : l'épisode existe encore (défaut : missing=0).
    resolve(ep)   : chemin jouable ('' si aucun) — défaut : file_path."""
    prog, watched = act["progress"], act["watched"]
    is_live = is_live or (lambda ep: not ep.get("missing"))
    resolve = resolve or (lambda ep: ep.get("file_path") or "")
    events, seen, by_se = [], set(), {}
    for ep in eps:
        fp = ep.get("file_path") or ""
        if not fp:
            continue
        low = fp.lower()
        se = (int(ep.get("season_number") or 0), int(ep.get("episode_number") or 0))
        by_se.setdefault(se, []).append(ep)
        w = watched.get(low)
        p = prog.get(low)
        if w is not None:
            seen.add(se)
            if w > 0:
                events.append((w, se, "fin", ep))
        if p:
            if p["finished"]:
                seen.add(se)
                events.append((p["updated_at"], se, "fin", ep))
            elif _is_partial(p, w):
                events.append((p["updated_at"], se, "part", ep))
    last_act = max((ev[0] for ev in events), default=0)
    min_s = 1 if any(se[0] >= 1 for se in by_se) else 0     # série 100 % hors-séries
    order = sorted(se for se, lst in by_se.items() if se[0] >= min_s and any(is_live(x) for x in lst))

    def _pick(se):
        """Meilleure copie de l'épisode (S,E) : celle entamée, puis vivante, puis la
        meilleure définition, puis l'ordre alphabétique (déterministe)."""
        cands = [x for x in by_se.get(se, []) if is_live(x)]

        def _k(x):
            lw = (x.get("file_path") or "").lower()
            pr = prog.get(lw)
            part = pr["updated_at"] if (pr and _is_partial(pr, watched.get(lw))) else 0
            return (-part, 0 if lw in _valid_paths else 1,
                    -int(x.get("video_height") or 0), lw)
        for x in sorted(cands, key=_k):
            rp = resolve(x)
            if rp:
                return x, rp
        return None, ""

    def _out(se, ep, rp, resuming_ok=True, is_next=False):
        pr = prog.get((ep.get("file_path") or "").lower())
        partial = resuming_ok and pr and _is_partial(pr, watched.get((ep.get("file_path") or "").lower()))
        pos = int(pr["position"]) if partial else 0
        return {"file_path": rp, "season": se[0], "episode": se[1],
                "title": ep.get("title") or "", "still_path": ep.get("still_path") or "",
                "position": pos, "duration": int(pr["duration"]) if pr else 0,
                "in_progress": pos > 8, "next_episode": bool(is_next and pos <= 8),
                "finished": False, "updated_at": last_act}

    if not events:
        if first_if_none and order:
            ep, rp = _pick(order[0])
            if ep:
                return _out(order[0], ep, rp, resuming_ok=False), 0
        return None, 0
    top = max(events, key=lambda ev: (ev[0], ev[1]))
    if top[1][0] == 0 and top[2] == "part" and min_s == 1:
        anchor = top                                   # hors-série en cours de visionnage
    else:
        regular = [ev for ev in events if ev[1][0] >= min_s]
        if not regular:
            # Seuls des hors-séries ont été vus : la série elle-même n'est pas entamée.
            # Fiche (allow_gap / first_if_none) → premier épisode régulier non vu, et
            # surtout pas null (= « tout est vu → Revoir »).
            if allow_gap or first_if_none:
                for se in order:
                    if se not in seen:
                        ep, rp = _pick(se)
                        if ep:
                            return _out(se, ep, rp, resuming_ok=False), last_act
            return None, last_act
        anchor = max(regular, key=lambda ev: (ev[0], ev[1]))
    if anchor[2] == "part":
        ep = anchor[3]
        rp = resolve(ep)
        if rp:
            return _out(anchor[1], ep, rp), last_act
        # copie entamée disparue : on retombe sur une autre copie du même épisode
        ep2, rp2 = _pick(anchor[1])
        return (_out(anchor[1], ep2, rp2), last_act) if ep2 else (None, last_act)
    after = [se for se in order if se > anchor[1] and se not in seen]
    if not after and allow_gap:
        after = [se for se in order if se not in seen]
    if not after:
        return None, last_act                          # série terminée (tout est vu)
    ep, rp = _pick(after[0])
    if not ep:
        return None, last_act
    return _out(after[0], ep, rp, is_next=True), last_act


@app.route("/api/essentials")
def api_essentials():
    """« Incontournables » : films TMDB > 7.5 + > 10 000 votes, présents en biblio, PAS
    encore vus (« ce qui manque à ta culture ciné »). Triés par note décroissante ; la
    liste se vide naturellement au fil des visionnages.
    « Vu » = celui du COMPTE (users.db, toutes copies du film) ; l'ancien statut
    global ne sert plus qu'en accès anonyme. Films disparus exclus (injouables)."""
    conn = get_cache()._conn()
    user = _get_user()
    seen, out = set(), []
    if user:
        marks = _user_movie_marks(user["id"])
        where_seen = ""                          # filtré en Python, par compte
    else:
        marks = None
        where_seen = "AND (watch_status IS NULL OR watch_status != 'watched') "
    # Pas de LIMIT SQL court : le filtrage par compte se fait APRÈS la requête, un
    # LIMIT 120 pouvait vider la liste d'un grand spectateur (quelques centaines max).
    for r in conn.execute(
        "SELECT file_path,title,year,tmdb_id,poster_path,backdrop_path,vote_average,runtime,genres "
        "FROM movies WHERE vote_average > 7.5 AND vote_count > 10000 AND poster_path != '' "
        "AND tmdb_id != 0 AND COALESCE(missing,0)=0 " + where_seen +
        "ORDER BY vote_average DESC, vote_count DESC"):
        d = dict(r)
        tid = d.get("tmdb_id") or 0
        if tid in seen:
            continue
        if marks is not None and (d["file_path"] in marks["w_paths"] or tid in marks["w_tids"]):
            seen.add(tid)                        # vu (sur cette copie ou une autre)
            continue
        seen.add(tid)
        try: d["genres"] = json.loads(d.get("genres") or "[]")
        except Exception: d["genres"] = []
        out.append(d)
        if len(out) >= 30:
            break
    return jsonify({"movies": out})


@app.route("/api/movies/progress-batch", methods=["POST"])
def api_movie_progress_batch():
    """Progression de MANY fichiers (films OU épisodes) en un appel — sans plafond
    (avant : 500 chemins, un SELECT par chemin → 2/3 des cartes sans barre).
    Forme historique gardée : seuls les chemins AVEC progression, {position,
    duration} + pct/finished/watched en plus. Voir aussi /api/progress/batch."""
    paths = (request.get_json(force=True, silent=True) or {}).get("paths", [])
    if not paths or not isinstance(paths, list):
        return abort(400)
    user, err = _progress_auth()          # jeton expiré → 401 (R14), jamais le global
    if err:
        return err
    return jsonify({fp: e for fp, e in _progress_entries(paths, user).items()
                    if e["duration"] > 10})


# ── In-progress (continue watching) ─────────────────────────────────────────
_RESUME_MAX_CARDS  = 30           # une rangée « Reprendre » de 50 cartes n'aide personne
_RESUME_MAX_SHOWS  = 25           # cartes séries candidates (avant le tri des illisibles)


def _episode_show_map(conn, paths) -> dict:
    """{chemin_min: show_key} pour une liste de chemins (lots de 400, sans LIMIT).
    Un fichier présent dans `movies` reste un FILM, même s'il figure aussi dans
    `episodes` (pseudo-séries « ::2017 » = dossiers-années de films rangés à tort
    comme épisodes) : sinon « Reprendre » proposait le « film suivant du dossier »."""
    out: dict = {}
    paths = [p for p in dict.fromkeys(p for p in (paths or []) if p)]
    for i in range(0, len(paths), 400):
        chunk = paths[i:i + 400]
        q = ",".join("?" * len(chunk))
        films = {r[0] for r in conn.execute(f"SELECT file_path FROM movies WHERE file_path IN ({q})", chunk)}
        for r in conn.execute(f"SELECT file_path, show_key FROM episodes WHERE file_path IN ({q})", chunk):
            if r[0] and r[1] and r[0] not in films:
                out[r[0].lower()] = r[1]
    return out


def _cached_json(ttl: float):
    """Cache de réponse JSON de très courte durée, PAR COMPTE et par paramètres de requête.
    Pour les pages d'accueil recalculées de zéro à chaque affichage alors que rien n'a changé
    (les clients les rappellent 2-3 fois de suite). Seules les réponses 200 sont gardées."""
    import functools

    def deco(fn):
        store: dict = {}
        guard = threading.Lock()

        @functools.wraps(fn)
        def wrapper(*args, **kwargs):
            try:
                u = _get_user()
            except Exception:
                u = None
            key = ((u or {}).get("id") or 0, request.query_string, _movie_presence_version)
            now = time.time()
            with guard:
                hit = store.get(key)
            if hit and now - hit[0] < ttl:
                return Response(hit[1], mimetype="application/json")
            resp = fn(*args, **kwargs)
            if getattr(resp, "status_code", 200) == 200 and getattr(resp, "mimetype", "") == "application/json":
                with guard:
                    if len(store) > 200:
                        store.clear()
                    store[key] = (now, resp.get_data())
            return resp
        return wrapper
    return deco


_RESUME_TTL = 6.0                    # s : « Reprendre » n'a pas besoin d'être plus frais que ça
_resume_cache: dict = {}             # id de compte -> (instant, corps JSON)
_resume_cache_lock = threading.Lock()


@app.route("/api/in-progress")
def api_in_progress():
    """Façade en cache court de `_api_in_progress_build`. Chaque appel refaisait des stat sur les
    disques films/séries (0,5 à 1 s, surtout si un disque est lent) ; les clients l'appellent à
    chaque affichage de l'accueil, parfois plusieurs fois par seconde. Le cache est vidé dès qu'un
    titre est retiré de « Reprendre »."""
    user, err = _progress_auth()
    if err:
        return err
    key = (user or {}).get("id") or 0
    now = time.time()
    with _resume_cache_lock:
        hit = _resume_cache.get(key)
    if hit and now - hit[0] < _RESUME_TTL:
        return Response(hit[1], mimetype="application/json")
    resp = _api_in_progress_build(user)
    if getattr(resp, "status_code", 200) == 200:
        with _resume_cache_lock:
            _resume_cache[key] = (now, resp.get_data())
    return resp


def _api_in_progress_build(user):
    """« Reprendre » (contrats C4 + C5), du plus récent au plus ancien :
    - films / vidéos YouTube ENTAMÉS et non terminés ;
    - UNE carte par série : l'épisode en cours, ou l'« Épisode suivant »
      (`next_episode: true`) = premier épisode NON VU après l'activité la plus RÉCENTE
      (par date, pas par ordre d'arrivée des lignes), vus sautés, saison 0 exclue
      (cf. _series_next_up). Un vieil épisode abandonné ne bloque plus la série.
    Exclus : titres terminés (92 % / générique) ou cochés « vu » après la progression,
    cartes retirées par ce compte (/api/in-progress/hide, jusqu'à la lecture suivante),
    fichiers disparus (missing) ou ILLISIBLES (disque mourant). Un titre ajouté il y a
    moins de 30 min y figure (stat borné, R10). Forme historique conservée ; en plus :
    `finished` (toujours false ici), `updated_at` (epoch s), `next_episode` et, pour
    les séries, `next_up` {file_path, season, episode, title, position}."""
    cache = get_cache()
    conn  = cache._conn()
    _ensure_valid_paths()
    act = _resume_activity(user)
    prog, watched = act["progress"], act["watched"]
    hidden = get_user_db().resume_hidden(user["id"]) if user else {}
    stale_hidden: list = []
    budget = [3]                     # stat SMB autorisés pour TOUTE la requête (R10)

    def _is_hidden(key: str, ts: int) -> bool:
        h = hidden.get(key)
        if h is None:
            return False
        if h >= ts:
            return True
        stale_hidden.append(key)     # relu depuis le masquage → la carte revient
        return False

    ep_of = _episode_show_map(conn, [p["file_path"] for p in prog.values()]
                              + (act["watched_paths"] if user else []))
    cards: list = []

    # ── 1) Films + vidéos YouTube entamés ────────────────────────────────────────
    partial = sorted((p for low, p in prog.items()
                      if low not in ep_of and _is_partial(p, watched.get(low))),
                     key=lambda p: p["updated_at"], reverse=True)
    seen_movies: set = set()
    for p in partial[:60]:
        fp, pos, dur, ts = p["file_path"], p["position"], p["duration"], p["updated_at"]
        pct = round(pos * 100 / dur) if dur else 0
        try:
            m = conn.execute(
                "SELECT title, year, tmdb_id, poster_path, backdrop_path, COALESCE(missing,0) "
                "FROM movies WHERE file_path=?", (fp,)).fetchone()
            if m:
                rp = _resolve_live_path(conn, fp, tmdb_id=m[2], dead=bool(m[5]), budget=budget)
                if not rp:
                    continue                 # film disparu → pas dans « Reprendre »
                if _is_hidden("file:" + fp.lower(), ts) or \
                        (rp.lower() != fp.lower() and _is_hidden("file:" + rp.lower(), ts)):
                    continue
                dk = ("t", m[2]) if m[2] else ("f", rp.lower())
                if dk in seen_movies:        # 2 copies du même film entamées : la + récente
                    continue
                seen_movies.add(dk)
                cards.append({
                    "type": "movie", "file_path": rp, "position": pos, "duration": dur,
                    "pct": pct, "title": m[0] or "", "year": m[1] or "", "tmdb_id": m[2] or 0,
                    "poster_path": m[3] or "", "backdrop_path": m[4] or "",
                    "finished": False, "updated_at": ts,
                })
                continue
            # Vidéo YouTube téléchargée
            if str(fp).lower().startswith(str(YT_DOWNLOADS).lower()) and Path(fp).exists():
                if _is_hidden("file:" + fp.lower(), ts):
                    continue
                cards.append({
                    "type": "youtube", "file_path": fp, "position": pos, "duration": dur,
                    "pct": pct, "title": Path(fp).stem, "poster_path": "", "backdrop_path": "",
                    "tmdb_id": 0, "finished": False, "updated_at": ts,
                })
        except Exception as exc:
            print(f"[in-progress] film {fp!r} : {exc}", flush=True)

    # ── 2) Séries : une carte par série (reprise OU épisode suivant) ─────────────
    show_ts: dict = {}
    for low, sk in ep_of.items():
        p, w = prog.get(low), watched.get(low)
        ts = p["updated_at"] if (p and (p["finished"] or _is_partial(p, w))) else 0
        if w:
            ts = max(ts, w)
        if ts:
            group = tuple(_series_group_keys(sk))
            show_ts[group] = max(show_ts.get(group, 0), ts)
    n_series = 0
    for group, ts in sorted(show_ts.items(), key=lambda kv: kv[1], reverse=True)[:60]:
        if n_series >= _RESUME_MAX_SHOWS:
            break
        try:
            sk = group[0]
            if any(_is_hidden("show:" + key, ts) for key in group):
                continue
            eps = [dict(r) for r in conn.execute(
                "SELECT file_path, season_number, episode_number, title, still_path, "
                "COALESCE(missing,0) AS missing, COALESCE(video_height,0) AS video_height "
                f"FROM episodes WHERE show_key IN ({','.join('?' for _ in group)})", group)]

            def _res(ep, _sk=sk):
                return _resolve_live_path(conn, ep.get("file_path") or "",
                                          ep_key=(_sk, ep.get("season_number"), ep.get("episode_number")),
                                          dead=bool(ep.get("missing")), budget=budget)
            nu, last_act = _series_next_up(eps, act, resolve=_res)
            if not nu:
                continue
            s = conn.execute("SELECT name, poster_path, backdrop_path, tmdb_id FROM tv_shows "
                             "WHERE show_key=?", (sk,)).fetchone()
            pos, dur = nu["position"], nu["duration"]
            cards.append({
                "type": "episode", "file_path": nu["file_path"],
                "position": pos, "duration": dur if pos else 0,
                "pct": round(pos * 100 / dur) if (pos and dur) else 0,
                "next_episode": bool(nu["next_episode"]),
                "show_key": sk,
                "season_number": nu["season"], "episode_number": nu["episode"],
                "episode_title": nu["title"], "still_path": nu["still_path"],
                "title": (s["name"] if s else "") or sk,
                "poster_path": (s["poster_path"] if s else "") or "",
                "backdrop_path": (s["backdrop_path"] if s else "") or nu["still_path"] or "",
                "tmdb_id": (s["tmdb_id"] if s else 0) or 0,
                "finished": False, "updated_at": last_act or ts,
                "next_up": {"file_path": nu["file_path"], "season": nu["season"],
                            "episode": nu["episode"], "title": nu["title"], "position": pos},
            })
            n_series += 1
        except Exception as exc:
            print(f"[in-progress] serie {sk!r} : {exc}", flush=True)

    # ── 3) Tri par activité, fichiers illisibles écartés, plafond ────────────────
    cards.sort(key=lambda c: c.get("updated_at") or 0, reverse=True)
    cards = cards[:_RESUME_MAX_CARDS + 15]      # marge pour les illisibles écartés
    bad = _unreadable_among([c["file_path"] for c in cards if c.get("type") != "youtube"])
    if bad:
        cards = [c for c in cards if (c.get("file_path") or "").lower() not in bad]
    if user and stale_hidden:
        try:
            get_user_db().unhide_resume(user["id"], stale_hidden)
        except Exception:
            pass
    return jsonify(cards[:_RESUME_MAX_CARDS])


# ── Series ───────────────────────────────────────────────────────────────────
def _get_series_list() -> list:
    """Liste des séries RÉELLEMENT servies (après filtre déchet + séries mortes +
    dédoublonnage tmdb_id/décennie) — factorisé pour que /api/library-stats compte
    EXACTEMENT ce qui est servi ailleurs (sinon les deux affichent des nombres
    différents, ce qui perd l'utilisateur)."""
    cache = get_cache()
    shows = cache.get_all_tv_shows()
    # Statut « déjà vu » par série : toutes les épisodes (avec fichier) marquées vues.
    # + Séries encore VIVANTES : au moins un épisode dont le fichier existe (missing=0).
    # Une série dont TOUS les fichiers ont disparu (disque mort) ne s'affiche plus.
    watched_shows: set = set()
    live_shows: set = set()
    # Date d'ajout d'une série = celle de son épisode présent le plus RÉCENT (une
    # nouvelle saison la refait passer « NOUVEAU »).
    added_by_show: dict = {}
    try:
        for row in cache._conn().execute(
            "SELECT show_key, COUNT(*) AS total, "
            "SUM(CASE WHEN watch_status='watched' THEN 1 ELSE 0 END) AS seen, "
            "SUM(CASE WHEN COALESCE(missing,0)=0 AND file_path IS NOT NULL AND file_path!='' THEN 1 ELSE 0 END) AS live, "
            "MAX(CASE WHEN COALESCE(missing,0)=0 THEN added_at END) AS added "
            "FROM episodes GROUP BY show_key"
        ).fetchall():
            if row["total"] and row["seen"] == row["total"]:
                watched_shows.add(row["show_key"])
            if row["live"] and row["live"] > 0:
                live_shows.add(row["show_key"])
            if row["added"]:
                added_by_show[row["show_key"]] = int(row["added"])
    except Exception:
        live_shows = None   # en cas d'erreur SQL, on n'exclut rien (sécurité)
    result = []
    for s in shows:
        if _is_junk_entry(s.get("name") or s.get("show_name", ""), s.get("show_key", "")):
            continue
        # Série dont tous les fichiers ont disparu → on ne l'affiche plus.
        if live_shows is not None and s.get("show_key", "") not in live_shows:
            continue
        result.append({
            "show_key":          s.get("show_key", ""),
            "name":              s.get("name") or s.get("show_name", ""),
            "poster_path":       s.get("poster_path", ""),
            "backdrop_path":     s.get("backdrop_path", ""),
            "vote_average":      round(float(s.get("vote_average") or 0), 1),
            "tmdb_id":           s.get("tmdb_id", 0),
            "genres":            _parse_json(s.get("genres", "[]")),
            "first_air_date":    s.get("first_air_date", ""),
            "overview":          s.get("overview", ""),
            "number_of_seasons": s.get("number_of_seasons", 0),
            "watched":           s.get("show_key", "") in watched_shows,
            # Utilisé par le web (« Nouvelles séries », tri par cached_at) — champ
            # oublié ici alors qu'il existe déjà en base et sur /api/movies : sans
            # lui, le tri « nouveauté » était un no-op (undefined des deux côtés).
            "cached_at":         s.get("cached_at", ""),
            # s unix, épisode présent le plus récent ; null = inconnu (repli cached_at).
            "added_at":          added_by_show.get(s.get("show_key", "")),
        })

    # ── Fix shows whose TMDB enrichment matched the wrong show ─────────────────
    # If show_key contains a year (e.g. "::Knight Rider (2008)") that differs
    # significantly from first_air_date (e.g. "1982"), the TMDB match was wrong.
    # Override display fields with folder-derived data.
    import re as _re_meta
    def _fix_meta_conflict(s: dict) -> None:
        sk = s.get("show_key", "")
        m = _re_meta.search(r'\((\d{4})\)', sk)
        if not m:
            return
        sk_year = int(m.group(1))
        fad_str = (s.get("first_air_date") or "")[:4]
        try:
            fad_year = int(fad_str)
        except (ValueError, TypeError):
            return
        if abs(sk_year - fad_year) > 5:
            # TMDB matched the wrong show — use NAS folder metadata
            folder_name = s.get("show_name") or ""
            if folder_name:
                s["name"] = folder_name
            s["first_air_date"] = f"{sk_year}-01-01"
            s["poster_path"]    = ""
            s["backdrop_path"]  = ""
            s["overview"]       = ""
            s["vote_average"]   = 0.0

    for s in result:
        _fix_meta_conflict(s)

    # ── Deduplicate by (tmdb_id, decade): merge shows that share the same TMDB
    #    entry AND are from the same era.  Different-decade shows with the same
    #    tmdb_id are NOT merged (e.g. K2000 1982 ≠ Knight Rider 2008).
    def _show_decade(s: dict) -> int:
        import re as _re2
        # first_air_date (TMDB) EN PRIORITÉ : deux dossiers du MÊME show (même tmdb_id)
        # ont forcément la même first_air_date → même décennie → ils FUSIONNENT, même si
        # un dossier s'appelle « Mercredi » et l'autre « Wednesday (2022) ». Sans ça, un
        # dossier daté et un dossier non daté donnaient 2 décennies → 2 cartes (le bug).
        fad = (s.get("first_air_date") or "")[:4]
        try:    return int(fad) // 10
        except: pass
        # Repli : année du nom de dossier « (YYYY) » (utile quand TMDB n'a pas matché).
        m2 = _re2.search(r'\((\d{4})\)', s.get("show_key", ""))
        if m2:
            try: return int(m2.group(1)) // 10
            except: pass
        return 0

    seen_tmdb: dict = {}   # (tmdb_id, decade) → index in deduped
    deduped  : list = []
    for s in result:
        tid = s.get("tmdb_id")
        if not tid:
            deduped.append(s)
            continue
        dec = _show_decade(s)
        key = (tid, dec)
        if key not in seen_tmdb:
            seen_tmdb[key] = len(deduped)
            s["_all_keys"] = [s["show_key"]]
            deduped.append(s)
        else:
            # Same tmdb_id AND same decade → truly the same show (e.g. Mercredi/Wednesday)
            existing = deduped[seen_tmdb[key]]
            existing["_all_keys"].append(s["show_key"])
            _ad = [x for x in (s.get("added_at"), existing.get("added_at")) if x]
            if _ad:                                   # dossiers fusionnés : le plus récent
                s["added_at"] = existing["added_at"] = max(_ad)
            if s.get("poster_path") and not existing.get("poster_path"):
                s["_all_keys"] = existing["_all_keys"]
                deduped[seen_tmdb[key]] = s

    # Index des dossiers fusionnés (show_key → toutes les clés du groupe) AVANT de
    # retirer le champ interne : la fiche et le calcul du « vu » réutilisent
    # EXACTEMENT cette fusion (avant : la fiche avait sa propre règle).
    global _series_group_idx
    _idx: dict = {}
    for s in deduped:
        keys = tuple(s.get("_all_keys") or (s.get("show_key", ""),))
        for k in keys:
            _idx[k] = keys
    # Include previous folder keys in the live card so bookmarks, favourites
    # and resume still refer to the complete series after a folder transfer.
    previous = {}
    for old_key, new_key in cache._conn().execute(
        "SELECT DISTINCT old.show_key,new.show_key FROM media_moves m "
        "JOIN episodes old ON old.file_path=m.old_path JOIN episodes new ON new.file_path=m.new_path "
        "WHERE m.kind='episodes' AND old.show_key!=new.show_key AND COALESCE(new.missing,0)=0"
    ):
        if old_key not in _idx and new_key in _idx:
            previous.setdefault(old_key, set()).add(_idx[new_key])
    by_group = {}
    for old_key, groups in previous.items():
        if len(groups) == 1:
            by_group.setdefault(next(iter(groups)), []).append(old_key)
    for group, old_keys in by_group.items():
        keys = (*group, *sorted(old_keys))
        for key in keys:
            _idx[key] = keys
    _series_group_idx = _idx

    # Strip internal field before serializing
    for s in deduped:
        s.pop("_all_keys", None)

    return deduped


@app.route("/api/series")
def api_series():
    _ensure_added_at_backfill()
    series = _get_series_list()
    user = _get_user()
    # Série « vue » = chaque case (S,E) JOUABLE a au moins un fichier vu, sur
    # l'ensemble des dossiers fusionnés — même règle que la fiche (avant : toutes
    # les lignes du seul dossier représentant, doublons et fantômes compris, donc
    # « toute la série vue » ne s'affichait jamais pour ~50 séries).
    if user:
        watched = get_user_db().watched_paths(user["id"])
        slot_states = _series_slot_states(lambda fp, _ws: fp in watched)
        sfav = get_user_db().favorite_keys(user["id"], "show")
    else:
        slot_states = _series_slot_states(lambda _fp, ws: ws == "watched")
        sfav = {}
    for s in series:
        sk = s.get("show_key", "")
        keys = _series_group_idx.get(sk) or (sk,)
        seen, tot = _series_progress_of(keys, slot_states)
        s["watched"] = tot > 0 and seen == tot
        s["watched_count"] = seen                # barre « x/y vus »
        s["episode_count"] = tot
        s["favorite"] = any(k in sfav for k in keys)
    return jsonify(series)


@app.route("/api/series/detail")
def api_series_detail():
    sk = request.args.get("key", "")
    if not sk:
        return abort(400)
    cache = get_cache()
    show = cache.get_tv_show(sk)
    if not show:
        return abort(404)
    d = dict(show)
    d["genres"] = _parse_json(d.get("genres", "[]"))

    # Fix display metadata when TMDB enrichment matched the wrong show
    import re as _re_det
    def _fix_detail_meta(d: dict) -> None:
        sk2 = d.get("show_key", "")
        m = _re_det.search(r'\((\d{4})\)', sk2)
        if not m:
            return
        sk_year = int(m.group(1))
        fad_str = (d.get("first_air_date") or "")[:4]
        try:
            fad_year = int(fad_str)
        except (ValueError, TypeError):
            return
        if abs(sk_year - fad_year) > 5:
            folder_name = d.get("show_name") or ""
            if folder_name:
                d["name"] = folder_name
            d["first_air_date"] = f"{sk_year}-01-01"
            d["poster_path"]    = ""
            d["backdrop_path"]  = ""
            d["overview"]       = ""
            d["vote_average"]   = 0.0
            d["tmdb_id"]        = 0   # block wrong auto-enrich
    _fix_detail_meta(d)

    # ── Find all show_keys that share the same tmdb_id AND same decade ──────
    # (avoids merging K2000 1982 with Knight Rider 2008 which share tmdb_id
    #  only because of a bad enrichment match)
    import re as _re
    tmdb_id = d.get("tmdb_id") or 0
    all_keys = [sk]
    if tmdb_id:
        def _year_from_key(k: str) -> int:
            m = _re.search(r'\((\d{4})\)', k or '')
            return int(m.group(1)) if m else 0
        sk_year   = _year_from_key(sk)
        sk_decade = sk_year // 10 if sk_year else 0
        try:
            twin_rows = cache._conn().execute(
                "SELECT show_key FROM tv_shows WHERE tmdb_id=? AND show_key!=?",
                (tmdb_id, sk),
            ).fetchall()
            for r in twin_rows:
                twin_year   = _year_from_key(r[0])
                twin_decade = twin_year // 10 if twin_year else 0
                # Only aggregate if same decade OR one of the keys has no year info
                if sk_decade == 0 or twin_decade == 0 or sk_decade == twin_decade:
                    all_keys.append(r[0])
        except Exception:
            pass
    # Fusion de la LISTE en priorité (tmdb_id + décennie de diffusion) : la fiche
    # montre alors exactement les dossiers que la carte représente, et « x/y vus »
    # y est calculé comme dans /api/series. Règle ci-dessus = repli (série absente
    # de la liste, index pas encore construit).
    _grp = _series_group_idx.get(sk) if _series_group_idx else None
    if _grp:
        all_keys = list(_grp)

    # ── Gather episodes from all keys ────────────────────────────────────────
    eps_all: list[dict] = []
    seen_fp: set = set()
    for key in all_keys:
        for ep in (cache.get_episodes_for_show(key) or []):
            fp = ep.get("file_path", "")
            if fp not in seen_fp:
                seen_fp.add(fp)
                eps_all.append(ep)
    # Sort by season + episode
    eps_all.sort(key=lambda e: (e.get("season_number", 0), e.get("episode_number", 0)))
    # Toutes les copies (fantômes compris) : l'historique « vu / entamé » d'un fichier
    # renommé compte encore pour l'épisode suivant (C5).
    eps_raw = list(eps_all)
    # Activité du compte (progression + « vu »), base de la copie principale et de next_up.
    try:
        _act = _resume_activity(_get_user())
    except Exception as exc:
        print(f"[series/detail] activite : {exc}", flush=True)
        _act = {"progress": {}, "watched": {}, "watched_paths": []}

    # Exclut les épisodes FANTÔMES (fichier inexistant) AVANT le dédoublonnage : beaucoup
    # d'épisodes ont 2 entrées (une réelle + une fantôme/doublon cassé). Si on filtrait
    # APRÈS le dédoublonnage, on pouvait garder l'entrée fantôme et perdre la réelle
    # → « lecture impossible » (ex SPY x FAMILY 3x07). En filtrant d'abord, on garde
    # toujours l'entrée RÉELLE. (Les vrais manquants restent vus par /api/series/missing.)
    _ensure_valid_paths()
    if _valid_paths:
        # Épisodes ajoutés depuis le dernier calcul de _valid_paths (≤ 30 min, pilote
        # auto) : absents du set mais bien là → stat borné, limité aux fiches RÉCENTES
        # et non disparues (un vieux fantôme n'est jamais re-testé ici). R10.
        try:
            from datetime import datetime as _dtm, timedelta as _tdl
            _fresh = (_dtm.now() - _tdl(hours=3)).isoformat()
            _unk = [ep.get("file_path") for ep in eps_all
                    if ep.get("file_path") and not ep.get("missing")
                    and ep["file_path"].lower() not in _valid_paths
                    and str(ep.get("cached_at") or "") >= _fresh]
            if _unk:
                _exists_bounded(_unk[:24], timeout=1.0)
        except Exception:
            pass
        eps_all = [ep for ep in eps_all if not ep.get("missing") and
                   (ep.get("file_path") or "").lower() in _valid_paths]
    else:
        # Démarrage à froid (index des fichiers pas encore prêt) : au moins écarter
        # les fichiers marqués disparus — même filtre que /api/series.
        eps_all = [ep for ep in eps_all if (ep.get("file_path") or "") and not ep.get("missing")]

    # Dédoublonnage par (saison, épisode) avec une copie PRINCIPALE DÉTERMINISTE (EP-05) :
    # 1) celle où CE compte a une activité (entamée / vue, la plus récente) — sinon
    #    l'épisode en cours n'était pas dans la liste et suivant/précédent/« Reprendre »
    #    repartaient de l'index 0 ; 2) la meilleure définition ; 3) l'ordre alphabétique
    # (plus jamais l'ordre d'insertion, qui change à chaque rescan). Les autres copies
    # sont listées dans `versions`.
    def _prim_key(ep):
        low = (ep.get("file_path") or "").lower()
        pr = _act["progress"].get(low)
        ts = max(pr["updated_at"] if pr else 0, _act["watched"].get(low) or 0)
        return (-ts, -int(ep.get("video_height") or 0), low)
    _groups: dict = {}
    for ep in eps_all:
        _groups.setdefault((ep.get("season_number", 0), ep.get("episode_number", 0)), []).append(ep)
    eps_uniq: list = []
    slot_paths: dict = {}      # (S,E) → tous les fichiers de la case (doublons compris)
    for se, lst in _groups.items():   # ordre d'insertion = ordre (S,E) trié plus haut
        lst = sorted(lst, key=_prim_key)
        slot_paths[se] = [x.get("file_path") or "" for x in lst]
        if len(lst) > 1:
            lst[0]["versions"] = [x.get("file_path") for x in lst[1:] if x.get("file_path")]
        eps_uniq.append(lst[0])
    eps_all = eps_uniq

    d["episodes"] = eps_all
    # « Vu » PAR COMPTE sur chaque épisode : vu si L'UN des fichiers de sa case (S,E)
    # l'est (sinon un épisode vu via son doublon apparaissait « non vu »). Plus la
    # progression de chaque épisode, en UNE requête (web et APK n'ont plus à faire
    # un appel par épisode) : position, duration, progress_pct, finished.
    _u = _get_user()
    _all_fps = [p for ps in slot_paths.values() for p in ps if p]
    _prog = _progress_entries(_all_fps, _u) if _all_fps else {}
    _nb_seen = 0
    for ep in eps_all:
        se = (ep.get("season_number", 0), ep.get("episode_number", 0))
        paths = slot_paths.get(se) or [ep.get("file_path") or ""]
        if _u:
            is_w = any((_prog.get(p) or {}).get("watched") for p in paths)
            ep["watch_status"] = "watched" if is_w else ""
        else:
            is_w = (ep.get("watch_status") == "watched"
                    or any((_prog.get(p) or {}).get("watched") for p in paths))
        _nb_seen += 1 if is_w else 0
        # Progression : celle du fichier affiché, sinon celle d'un doublon entamé.
        pe = _prog.get(ep.get("file_path") or "") or {}
        if not pe.get("duration"):
            pe = next((_prog[p] for p in paths if (_prog.get(p) or {}).get("duration")), pe)
        pos, dur = int(pe.get("position") or 0), int(pe.get("duration") or 0)
        ep["position"] = pos
        ep["duration"] = dur
        ep["progress_pct"] = min(100, round(pos * 100 / dur)) if dur > 0 else 0
        ep["finished"] = bool(pe.get("finished"))       # règle C4 (_is_finished)
        ep["watched"] = bool(is_w)
    d["watched_count"] = _nb_seen
    d["episode_count"] = len(eps_all)
    d["watched"] = bool(eps_all) and _nb_seen == len(eps_all)
    # Épisode à lancer (contrat C5) : reprise en cours, sinon premier NON VU après
    # l'activité la plus récente (vus sautés, saison 0 exclue), sinon premier non vu,
    # sinon — aucune activité — premier épisode de la 1re saison non spéciale.
    # null = tout est vu (le client propose « Revoir » depuis le début).
    # {file_path, season, episode, title, still_path, position, duration,
    #  in_progress, next_episode, finished:false, updated_at}
    try:
        _prim = {(e.get("season_number", 0), e.get("episode_number", 0)): e.get("file_path") or ""
                 for e in eps_all}

        def _se(ep):
            return (ep.get("season_number", 0), ep.get("episode_number", 0))
        d["next_up"], _ = _series_next_up(
            eps_raw, _act, allow_gap=True, first_if_none=True,
            is_live=lambda ep: bool(_prim.get(_se(ep))),
            resolve=lambda ep: _prim.get(_se(ep), ""))
    except Exception as exc:
        print(f"[series/detail] next_up : {exc}", flush=True)
        d["next_up"] = None
    if _u:
        _sfav = get_user_db().favorite_keys(_u["id"], "show")
        d["favorite"] = any(k in _sfav for k in all_keys)
    else:
        d["favorite"] = False
    seasons = sorted({e.get("season_number", 1) for e in eps_all})
    d["seasons"] = seasons
    d["number_of_seasons"] = len(seasons)

    # Auto-enrich episodes manquants (TMDB puis TVMaze en fallback)
    missing = [ep for ep in d["episodes"] if not ep.get("title")]
    if missing:
        tmdb_id = d.get("tmdb_id", 0)
        if tmdb_id:
            try:
                tmdb = get_tmdb()
                for season_num in seasons:
                    tmdb_eps = tmdb.get_tv_season(tmdb_id, season_num)
                    for te in tmdb_eps:
                        local = next(
                            (e for e in d["episodes"]
                             if e["season_number"] == season_num
                             and e["episode_number"] == te["episode_number"]),
                            None,
                        )
                        if local:
                            cache.update_episode_tmdb(
                                local["file_path"],
                                te["title"], te["overview"], te["still_path"],
                                te["air_date"], te["runtime"], te["vote_average"],
                            )
                            local.update({
                                "title":        te["title"],
                                "overview":     te["overview"],
                                "still_path":   te["still_path"],
                                "air_date":     te["air_date"],
                                "runtime":      te["runtime"],
                                "vote_average": te["vote_average"],
                            })
            except Exception as _enrich_err:
                print(f"[series/detail] TMDB enrich error: {_enrich_err}")

        # TVMaze fallback pour les épisodes encore sans titre
        still_missing = [ep for ep in d["episodes"] if not ep.get("title")]
        if still_missing:
            try:
                from app.api.tvmaze import enrich_show_episodes
                show_name = d.get("name") or d.get("show_name", "")
                enrich_show_episodes(cache, show_name, still_missing)
            except Exception as _tvmaze_err:
                print(f"[series/detail] TVMaze fallback error: {_tvmaze_err}")

    # Créateur(s) de la série (« Créé par X », cliquable) — caché dans creators_json.
    try:
        d["creators"] = _series_creators(d.get("tmdb_id") or 0, cache._conn(), fetch=True)
    except Exception:
        d["creators"] = []

    # Date d'ajout (épisode présent le plus récent, s unix ; null = inconnue) et logo
    # TMDB du titre (fr > en, "" sinon) — chemin utilisable avec /api/image.
    _ads = [a for a in (_added_at_of(ep) for ep in eps_all) if a]
    d["added_at"] = max(_ads) if _ads else None
    d["logo_path"] = ""
    if d.get("tmdb_id"):
        try:
            d["logo_path"] = get_tmdb().logo_path("tv", d["tmdb_id"]) or ""
        except Exception:
            d["logo_path"] = ""

    return jsonify(d)


@app.route("/api/series/cast")
def api_series_cast():
    """Casting principal d'une série (bulles d'acteurs, comme les films). Caché."""
    try:
        tmdb_id = int(request.args.get("tmdb_id", 0))
    except (TypeError, ValueError):
        tmdb_id = 0
    if not tmdb_id:
        return jsonify({"cast": []})
    ckey = f"tvcast:{tmdb_id}"
    cached = get_cache().get_api_cache(ckey, max_age=_TMDB_DERIVED_TTL)   # avant : à vie
    if cached is not None:
        try:
            return jsonify(json.loads(cached))
        except Exception:
            pass
    cast = get_tmdb().get_tv_cast(tmdb_id)
    res = {"cast": cast}
    if cast:
        get_cache().set_api_cache(ckey, json.dumps(res))
    return jsonify(res)


@app.route("/api/series/similar")
def api_series_similar():
    """Séries similaires/recommandées (TMDB) matchées à la bibliothèque. Caché."""
    try:
        tmdb_id = int(request.args.get("tmdb_id", 0))
    except (TypeError, ValueError):
        tmdb_id = 0
    if not tmdb_id:
        return jsonify({"similar": []})
    ckey = f"tvsim:{tmdb_id}"
    cache = get_cache()
    sims = None
    cached = cache.get_api_cache(ckey, max_age=_TMDB_DERIVED_TTL)          # avant : à vie
    if cached is not None:
        try:
            sims = json.loads(cached).get("similar")
        except Exception:
            sims = None
    if sims is None:
        tmdb = get_tmdb()
        data = tmdb._get(f"tv/{tmdb_id}/recommendations") or tmdb._get(f"tv/{tmdb_id}/similar") or {}
        sims = []
        for s in (data.get("results") or []):
            if s.get("vote_count", 0) < 20:      # écarte les entrées obscures
                continue
            sims.append({
                "tmdb_id":      s.get("id"),
                "name":         s.get("name", ""),
                "poster_path":  s.get("poster_path") or "",
                "year":         (s.get("first_air_date") or "")[:4],
                "vote_average": s.get("vote_average", 0),
            })
            if len(sims) >= 20:
                break
        if sims:
            cache.set_api_cache(ckey, json.dumps({"similar": sims}))
    # match bibliothèque recalculé à chaque appel (la biblio évolue)
    lib = {}
    try:
        for r in cache._conn().execute("SELECT tmdb_id, show_key FROM tv_shows WHERE tmdb_id>0").fetchall():
            lib.setdefault(r[0], r[1])
    except Exception:
        pass
    for s in sims or []:
        s["in_library"] = s.get("tmdb_id") in lib
        s["show_key"]   = lib.get(s.get("tmdb_id"), "")
    return jsonify({"similar": sims or []})


# ── Rotten Tomatoes (RapidAPI) : Tomatometer / Popcornmeter + avis critiques ──
RAPIDAPI_KEY = _api_key("RAPIDAPI_KEY", "CV_RAPIDAPI_KEY")
_RT_HOST = "rotten-tomatoes-api.p.rapidapi.com"


@app.route("/api/rt")
def api_rt():
    """Notes Rotten Tomatoes (critiques % + public %) + citations de presse.
    Match par titre+année ; caché 7 jours (les scores bougent peu)."""
    title = (request.args.get("title") or "").strip()
    year  = int(request.args.get("year") or 0)
    mt    = "tv" if request.args.get("type") == "tv" else "movie"
    if not title:
        return jsonify({"found": False})
    cache = get_cache()
    ckey  = f"rt:{mt}:{title.lower()}:{year}"
    cached = cache.get_api_cache(ckey, max_age=7 * 86400)
    if cached is not None:
        try:
            return jsonify(json.loads(cached))
        except Exception:
            pass
    out = {"found": False}
    if not RAPIDAPI_KEY:
        return jsonify(out)                # aucune clé RapidAPI sur cette installation
    try:
        import requests as _r, html as _html
        H = {"x-rapidapi-key": RAPIDAPI_KEY, "x-rapidapi-host": _RT_HOST}
        s = _r.get(f"https://{_RT_HOST}/api/v1/search",
                   params={"query": title, "limit": 10}, headers=H, timeout=10).json()
        pool = (s.get("movies") if mt == "movie" else s.get("tvShows")) or []

        def _n(t):
            return re.sub(r"[\W_]+", "", (t or "").lower())
        best = None
        for it in pool:                                  # titre exact + année proche
            if _n(it.get("title")) != _n(title):
                continue
            ry = int(it.get("releaseYear") or 0)
            if year and ry and abs(ry - year) > 1:
                continue
            best = it
            break
        if not best:                                     # repli : 1er résultat noté
            best = next((it for it in pool if it.get("score") is not None), None)
        if best and best.get("slug"):
            seg  = "movies" if mt == "movie" else "tv"
            det  = _r.get(f"https://{_RT_HOST}/api/v1/{seg}/{best['slug']}", headers=H, timeout=10)
            det  = det.json() if det.ok else {}
            tm   = det.get("tomatometer") or {}
            pc   = det.get("popcornmeter") or {}
            out  = {"found": True,
                    "url":               det.get("url") or best.get("url") or "",
                    "critics":           tm.get("score"),
                    "critics_label":     tm.get("reviewsLabel") or "",
                    "critics_certified": bool(tm.get("certified")),
                    "audience":          pc.get("score"),
                    "audience_label":    pc.get("reviewsLabel") or "",
                    "reviews":           []}
            try:                                        # citations de presse
                rv = _r.get(f"https://{_RT_HOST}/api/v1/{seg}/{best['slug']}/reviews",
                            headers=H, timeout=10).json()
                for r0 in (rv.get("reviews") or []):
                    q = _html.unescape((r0.get("quote") or "").strip())
                    if not q:
                        continue
                    out["reviews"].append({
                        "quote":       q[:280],
                        "sentiment":   r0.get("sentiment") or "",
                        "critic":      (r0.get("critic") or {}).get("displayName") or "",
                        "publication": (r0.get("publication") or {}).get("name") or "",
                    })
                    if len(out["reviews"]) >= 6:
                        break
            except Exception:
                pass
    except Exception as e:
        print(f"[rt] {e}")
    if out.get("found"):
        cache.set_api_cache(ckey, json.dumps(out))
    return jsonify(out)


@app.get("/api/public/cinema")
def public_cinema():
    from app.api.public_cinema import snapshot
    data = snapshot(get_tmdb(), "en" if request.args.get("lang") == "en" else "fr")
    response = jsonify(data)
    response.headers["Cache-Control"] = "no-store" if data["stale"] else "public, max-age=300"
    return response


@app.route("/api/trending")
def api_trending():
    """Films & séries en TENDANCE (TMDB trending day/week, langue fr) matchés à la
    bibliothèque locale. Rafraîchi toutes les 6 h."""
    win  = "day" if request.args.get("window") == "day" else "week"
    cache = get_cache()
    ckey  = f"trendpage:{win}"
    cached = cache.get_api_cache(ckey, max_age=6 * 3600)
    base = None
    if cached is not None:
        try:
            base = json.loads(cached)
        except Exception:
            base = None
    if base is None:
        import requests as _r
        base = {"movies": [], "shows": []}
        try:
            for mt, dest in (("movie", "movies"), ("tv", "shows")):
                resp = _r.get(f"https://api.themoviedb.org/3/trending/{mt}/{win}",
                              params={"api_key": TMDB_API_KEY, "language": "fr-FR"}, timeout=10)
                for i, it in enumerate((resp.json().get("results") or [])[:20], 1):
                    rd = it.get("release_date") or it.get("first_air_date") or ""
                    base[dest].append({
                        "rank":          i,
                        "tmdb_id":       it.get("id"),
                        "title":         it.get("title") or it.get("name") or "",
                        "overview":      it.get("overview") or "",
                        "poster_path":   it.get("poster_path") or "",
                        "backdrop_path": it.get("backdrop_path") or "",
                        "vote_average":  round(it.get("vote_average") or 0, 1),
                        "year":          rd[:4],
                    })
            if base["movies"] or base["shows"]:
                cache.set_api_cache(ckey, json.dumps(base))
        except Exception as e:
            print(f"[trending] {e}")
    # match bibliothèque recalculé à chaque appel
    mov_lib = {}
    tv_lib  = {}
    try:
        conn = cache._conn()
        from app.core.media_relocation import playable_movie_paths
        mov_lib = playable_movie_paths(conn)
        for r in conn.execute("SELECT tmdb_id, show_key FROM tv_shows WHERE tmdb_id>0").fetchall():
            tv_lib.setdefault(r[0], r[1])
    except Exception:
        pass
    for m in base.get("movies", []):
        m["in_library"] = m.get("tmdb_id") in mov_lib
        m["file_path"]  = mov_lib.get(m.get("tmdb_id"), "")
    for s in base.get("shows", []):
        s["in_library"] = s.get("tmdb_id") in tv_lib
        s["show_key"]   = tv_lib.get(s.get("tmdb_id"), "")
    return jsonify({"window": win, "movies": base.get("movies", []), "shows": base.get("shows", [])})


@app.route("/api/episode/cast")
def api_episode_cast():
    """Invités (guest stars) d'un épisode précis."""
    try:
        tmdb_id = int(request.args.get("tmdb_id", 0))
        season  = int(request.args.get("season", 0))
        episode = int(request.args.get("episode", 0))
    except (TypeError, ValueError):
        return jsonify({"cast": []})
    if not tmdb_id:
        return jsonify({"cast": []})
    ckey = f"epcast:{tmdb_id}:{season}:{episode}"
    cached = get_cache().get_api_cache(ckey, max_age=_TMDB_DERIVED_TTL)   # avant : à vie
    if cached is not None:
        try:
            return jsonify(json.loads(cached))
        except Exception:
            pass
    cast = get_tmdb().get_episode_cast(tmdb_id, season, episode)
    res = {"cast": cast}
    if cast:
        get_cache().set_api_cache(ckey, json.dumps(res))
    return jsonify(res)


_series_missing_cache: dict = {}  # tmdb_id -> (timestamp, {"seasons":[{season, episodes}]})

@app.route("/api/series/missing")
def api_series_missing():
    """Saisons/épisodes manquants (TMDB vs NAS) + statut de demande ('déjà demandé')."""
    user = _get_user()
    sk = request.args.get("key", "")
    if not sk:
        return abort(400)
    cache = get_cache()
    show = cache.get_tv_show(sk)
    if not show:
        return abort(404)
    tmdb_id = (dict(show).get("tmdb_id")) or 0
    if not tmdb_id:
        return jsonify({"tmdb_id": 0, "seasons": [], "missing_seasons": []})

    # Épisodes présents sur le NAS (agrège les clés du même tmdb_id, comme le détail).
    all_keys = [sk]
    try:
        for r in cache._conn().execute(
                "SELECT show_key FROM tv_shows WHERE tmdb_id=? AND show_key!=?", (tmdb_id, sk)).fetchall():
            all_keys.append(r[0])
    except Exception:
        pass
    present = set()
    for key in all_keys:
        for ep in (cache.get_episodes_for_show(key) or []):
            present.add((ep.get("season_number", 0), ep.get("episode_number", 0)))

    # Liste TMDB complète (cache 1 h pour ne pas marteler l'API). Le « 1 h » est
    # désormais RÉEL : la fiche série TMDB est relue si elle a plus d'1 h (avant, on
    # relisait chaque heure la même réponse figée à vie → nouvelle saison invisible).
    # Les saisons suivent la durée automatique (12 h si épisodes récents/à venir).
    entry = _series_missing_cache.get(tmdb_id)
    if entry and time.time() - entry[0] < 3600:
        tmdb_data = entry[1]
    else:
        tmdb = get_tmdb()
        details = tmdb.get_tv_details(tmdb_id, max_age=3600) or {}
        tmdb_data = {"seasons": []}
        for s in details.get("seasons", []):
            sn = s.get("season_number") or 0
            if sn <= 0:           # ignore les "spéciaux" (saison 0)
                continue
            tmdb_data["seasons"].append({"season": sn, "episodes": tmdb.get_tv_season(tmdb_id, sn)})
        if details:               # jamais d'échec TMDB gardé 1 h (liste vide = « rien ne manque »)
            _series_missing_cache[tmdb_id] = (time.time(), tmdb_data)

    reqs_by_se: dict = {}
    if user:
        for r in get_user_db().household_request_rows(tv_id=tmdb_id, actor_id=user['id']):
            # Un épisode absent peut être redemandé après une ancienne demande ajoutée.
            if r['status'] != 'added':
                reqs_by_se.setdefault((r['season'], r['episode']), r)

    today = time.strftime("%Y-%m-%d")
    out_seasons, missing_seasons = [], []
    for s in tmdb_data["seasons"]:
        sn, eps = s["season"], s["episodes"]
        present_n = sum(1 for (psn, _pen) in present if psn == sn)
        if present_n == 0 and eps:
            missing_seasons.append(sn)
        missing = []
        for te in eps:
            en = te.get("episode_number", 0)
            if (sn, en) in present:
                continue
            air = te.get("air_date") or ""
            req = reqs_by_se.get((sn, en)) or reqs_by_se.get((sn, 0)) or reqs_by_se.get((0, 0))
            req_info = None
            if req:
                req_info = {
                    "status": req.get("status"),
                    "mine": bool(req['mine']),
                }
            missing.append({
                "season": sn, "episode": en,
                "title": te.get("title") or "",
                "overview": te.get("overview") or "",
                "still": te.get("still_path") or "",
                "air_date": air,
                "released": bool(air and air <= today),
                "requested": req_info,
            })
        out_seasons.append({"season": sn, "total": len(eps), "present": present_n, "missing": missing})
    return jsonify({"tmdb_id": tmdb_id, "seasons": out_seasons, "missing_seasons": missing_seasons})


@app.route("/api/series/progress", methods=["GET", "POST"])
def api_series_progress():
    """Progression d'un ÉPISODE — même contrat que /api/movies/progress.
    Épisode TERMINÉ (92 % ou début du générique connu, C4) → « vu » pour ce compte :
    le badge de la fiche s'affiche ET « Reprendre » avance à l'épisode suivant (C5)."""
    fp = request.args.get("path", "")
    if not fp:
        return abort(400)
    user, err = _progress_auth()
    if err:
        return err
    fp = _canonical_media_path(fp)
    if request.method == "POST":
        return _progress_post(fp, user)
    return jsonify(_progress_get(fp, user))


# ── Scan (Server-Sent Events) ─────────────────────────────────────────────────
@app.route("/api/scan/movies")
def api_scan_movies():
    # Réservé à l'admin (WC-05) : un scan au mauvais moment (partages renumérotés)
    # crée des milliers de doublons. EventSource n'envoie pas d'en-tête → le jeton
    # arrive par le cookie cv_token ou ?tk= (voir _get_user).
    if not _is_admin(_get_user()):
        return jsonify({"error": "forbidden"}), 403
    force = request.args.get("force", "0") == "1"

    def generate():
        from app.core.scanner import Scanner
        cache  = get_cache()
        tmdb   = get_tmdb()
        scanner = Scanner(cache, tmdb)

        yield f"data: {json.dumps({'type':'status','msg':server_i18n.t('🔍 Démarrage du scan films…')})}\n\n"
        if force:
            yield f"data: {json.dumps({'type':'status','msg':server_i18n.t('⚡ Mode FORCE — re-match TMDB pour tous les films…')})}\n\n"
        try:
            known = cache._conn().execute("SELECT file_path, tmdb_id, filename FROM movies").fetchall()
            paths = {os.path.normcase(r[0]) for r in known}
            ids = {r[1] for r in known if r[1]}
            from app.core.cache import _specific_name
            names = {}
            for path, tid, filename in known:
                name = _specific_name(filename or path, 3)
                if name:
                    names.setdefault(name.casefold(), set()).add(tid or 0)
            results = scanner.scan_all(force=force)
            _movie_presence.check_all()
            for m in results:
                fp = m.get("file_path") or ""
                filename = _specific_name(m.get("filename") or fp, 3)
                tid = m.get("tmdb_id") or 0
                prior_ids = names.get(filename.casefold(), set())
                known_name = bool(prior_ids) and (not tid or 0 in prior_ids or tid in prior_ids)
                first_seen = os.path.normcase(fp) not in paths and tid not in ids and not known_name
                movie = dict(m, first_seen=first_seen)
                yield f"data: {json.dumps({'type':'movie','data':{k: v for k, v in movie.items() if isinstance(v, (str, int, float, bool, type(None)))}})}\n\n"
            yield f"data: {json.dumps({'type':'done','count':len(results)})}\n\n"
            _invalidate_valid_paths()
        except Exception as e:
            yield f"data: {json.dumps({'type':'error','msg':str(e)})}\n\n"

    return Response(stream_with_context(generate()),
                    mimetype="text/event-stream",
                    headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


@app.route("/api/scan/series")
def api_scan_series():
    if not _is_admin(_get_user()):                 # WC-05 : admin seulement
        return jsonify({"error": "forbidden"}), 403
    force = request.args.get("force", "0") == "1"

    def generate():
        from app.core.series_scanner import SeriesScanner, index_series_group
        cache   = get_cache()
        tmdb    = get_tmdb()
        scanner = SeriesScanner()

        if force:
            yield f"data: {json.dumps({'type':'status','msg':server_i18n.t('🗑️ Mode FORCE — nettoyage des anciens épisodes…')})}\n\n"

        yield f"data: {json.dumps({'type':'status','msg':server_i18n.t('🔍 Scan des partages séries…')})}\n\n"
        try:
            episodes = scanner.scan_all()
            yield f"data: {json.dumps({'type':'status','msg':server_i18n.t('📂 {n} épisode(s) trouvé(s)…', n=len(episodes))})}\n\n"

            shows = cache.group_scanned_episodes(episodes)

            # ── Force mode: supprimer les épisodes orphelins (anciens noms de fichiers) ──
            # ⚠️ Jamais « DELETE … NOT IN (liste) » : liste vide (partage débranché,
            # partage refusé) = TOUTE la table effacée. Suppression bornée aux racines
            # joignables et non refusées, avec le garde-fou « disque détaché ».
            sreach = _reach_without(_reachable_shares(), scanner.skipped_shares)
            if force:
                n_del = _prune_orphan_episodes(
                    cache, {ep["file_path"] for ep in episodes}, sreach)
                yield f"data: {json.dumps({'type':'status','msg':server_i18n.t('🧹 {n} épisode(s) absent(s) — rescan TMDB…', n=n_del)})}\n\n"

            for i, (show_key, eps) in enumerate(shows.items()):
                show_name = eps[0]["show_name"]
                yield f"data: {json.dumps({'type':'status','msg':f'🎭 {show_name} ({i+1}/{len(shows)})'})}\n\n"
                data = index_series_group(cache, tmdb, show_key, eps, force)

                safe = {
                    "show_key":     data.get("show_key", ""),
                    "name":         data.get("name") or data.get("show_name", ""),
                    "poster_path":  data.get("poster_path", ""),
                    "backdrop_path":data.get("backdrop_path", ""),
                    "vote_average": round(float(data.get("vote_average") or 0), 1),
                    "tmdb_id":      data.get("tmdb_id", 0),
                    "first_air_date": data.get("first_air_date", ""),
                    "number_of_seasons": data.get("number_of_seasons", 0),
                }
                yield f"data: {json.dumps({'type':'show','data':safe})}\n\n"

            paths = {ep["file_path"] for ep in episodes}
            cache.sync_missing("episodes", paths, sreach)
            reconcile_moves(cache, "episodes", paths, sreach)
            _invalidate_valid_paths()
            yield f"data: {json.dumps({'type':'done','count':len(shows)})}\n\n"
            # Lance l'enrichissement TVMaze en arrière-plan pour les épisodes sans titre
            threading.Thread(target=_bg_enrich_all, daemon=True).start()
        except Exception as e:
            import traceback
            yield f"data: {json.dumps({'type':'error','msg':str(e),'tb':traceback.format_exc()})}\n\n"

    return Response(stream_with_context(generate()),
                    mimetype="text/event-stream",
                    headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


# ── TMDB image proxy ─────────────────────────────────────────────────────────
# Contrat C1 : /api/image ne sert QUE (1) des chemins d'image TMDB, (2) des fichiers
# du dossier d'uploads de l'app (fonds/avatars perso), (3) des URL https vers une liste
# FERMÉE d'hôtes d'images. Tout le reste → 403. (Avant : `/static/uploads/../../cache/
# users.db` servait la base des comptes, et les URL http étaient un proxy ouvert vers
# le réseau local — SSRF — dont n'importe quelle réponse était mise en cache à vie.)
_TMDB_IMG_RE = re.compile(r"^/[A-Za-z0-9_\-]+\.(?:jpg|jpeg|png|webp|svg)$", re.IGNORECASE)
_TMDB_SIZES = frozenset({"w45", "w92", "w154", "w185", "w300", "w342", "w500", "w632",
                         "w780", "w1280", "h632", "original"})
_UPLOAD_IMG_EXTS = {".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png",
                    ".webp": "image/webp", ".gif": "image/gif"}
# Hôtes d'images réellement rencontrés (TMDB, TVMaze pour les vignettes d'épisodes,
# YouTube, Deezer, Last.fm, TheAudioDB, iTunes, Cover Art Archive). Égalité stricte,
# ou sous-domaine pour les entrées qui commencent par un point.
_IMG_PROXY_HOSTS = frozenset({"image.tmdb.org", "static.tvmaze.com", "i.ytimg.com",
                              "img.youtube.com", "cdn-images.dzcdn.net",
                              "e-cdns-images.dzcdn.net", "lastfm.freetls.fastly.net",
                              "www.theaudiodb.com", "r2.theaudiodb.com",
                              "coverartarchive.org"})
_IMG_PROXY_SUFFIXES = (".dzcdn.net", ".ytimg.com", ".mzstatic.com")
_IMG_MAX_BYTES = 8 * 1024 * 1024


def _image_mime(data, allow_svg: bool = False):
    """Type MIME d'après les OCTETS (jamais d'après l'en-tête distant) ; None = pas une image."""
    if not data:
        return None
    if data[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if data[:4] == b"GIF8":
        return "image/gif"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if allow_svg:
        head = bytes(data[:1024]).lstrip().lower()
        if head.startswith(b"<svg") or (head.startswith(b"<?xml") and b"<svg" in head):
            return "image/svg+xml"
    return None


def _img_host_allowed(host: str) -> bool:
    host = (host or "").lower().rstrip(".")
    return bool(host) and (host in _IMG_PROXY_HOSTS or host.endswith(_IMG_PROXY_SUFFIXES))


def _image_response(data: bytes, mime: str, immutable: bool = False):
    """immutable=True pour un chemin TMDB : TMDB ne réécrit JAMAIS le contenu d'un
    chemin (une nouvelle affiche = un nouveau nom de fichier) → le navigateur / l'APK
    le gardent un an sans même revalider. URL externes : 1 jour (contenu variable)."""
    r = Response(data, mimetype=mime)
    r.headers["Cache-Control"] = ("public, max-age=31536000, immutable" if immutable
                                  else "public, max-age=86400")
    r.headers["X-Content-Type-Options"] = "nosniff"
    if mime == "image/svg+xml":
        # Un SVG ouvert directement ne doit jamais exécuter de script.
        r.headers["Content-Security-Policy"] = "default-src 'none'; style-src 'unsafe-inline'; sandbox"
    return r


def _fetch_remote_image(url: str):
    """Télécharge une image distante (hôte déjà vérifié) : https forcé, PAS de
    redirection (elle contournerait la liste d'hôtes), 8 Mo max, Content-Type image/*
    et octets magiques vérifiés. Renvoie les octets, ou None (rien n'est mis en cache)."""
    import requests as _req
    u = urllib.parse.urlsplit(url)
    fetch = urllib.parse.urlunsplit(("https", u.hostname, u.path or "/", u.query, ""))
    try:
        resp = _req.get(fetch, timeout=15, stream=True, allow_redirects=False,
                        headers={"User-Agent": "CineVault/1.0"})
    except Exception:
        return None
    try:
        if resp.status_code != 200:
            return None
        if not (resp.headers.get("Content-Type") or "").lower().startswith("image/"):
            return None
        try:
            if int(resp.headers.get("Content-Length") or 0) > _IMG_MAX_BYTES:
                return None
        except ValueError:
            pass
        buf = bytearray()
        for chunk in resp.iter_content(65536):
            buf += chunk
            if len(buf) > _IMG_MAX_BYTES:
                return None
    except Exception:
        return None
    finally:
        try:
            resp.close()
        except Exception:
            pass
    data = bytes(buf)
    return data if _image_mime(data) else None


@app.route("/api/image")
def api_image():
    """Proxy TMDB images (ou URL directes TVMaze) — jamais besoin de clé côté client."""
    path = request.args.get("path", "")
    size = request.args.get("size", "w342")
    if not path:
        return abort(400)
    try:
        # Fond/avatar PERSO téléversé : confiné au dossier static/uploads (safe_join
        # refuse « .. », puis realpath vérifie qu'aucun lien n'en sort).
        if path.startswith("/static/uploads/"):
            from werkzeug.security import safe_join as _safe_join
            up_root = STATIC / "uploads"
            rel = path[len("/static/uploads/"):]
            joined = _safe_join(str(up_root), rel) if rel and "\\" not in rel else None
            if not joined:
                return abort(403)
            try:
                lp = os.path.normcase(os.path.realpath(joined))
                root_n = os.path.normcase(os.path.realpath(str(up_root)))
            except (OSError, ValueError):
                return abort(404)
            ext = os.path.splitext(lp)[1].lower()
            if not lp.startswith(root_n + os.sep) or ext not in _UPLOAD_IMG_EXTS:
                return abort(403)
            if not os.path.isfile(lp):
                return abort(404)
            resp = send_file(lp, mimetype=_UPLOAD_IMG_EXTS[ext], conditional=True, max_age=86400)
            resp.headers["X-Content-Type-Options"] = "nosniff"
            return resp
        # URL directe (TVMaze, etc.) — seulement vers les hôtes d'images autorisés.
        if path.startswith(("http://", "https://")):
            u = urllib.parse.urlsplit(path)
            if (u.username or u.password or u.port not in (None, 80, 443)
                    or not _img_host_allowed(u.hostname or "")):
                return abort(403)
            cache = get_cache()
            cached = cache.get_image(path)
            # Une entrée de cache qui n'est pas une vraie image (ancien empoisonnement)
            # n'est jamais resservie : on la retélécharge proprement.
            if cached and _image_mime(cached):
                data = cached
            else:
                data = _fetch_remote_image(path)
                if not data:
                    return abort(404)
                cache.save_image(path, data)
            return _image_response(data, _image_mime(data))
        # Chemin TMDB (« /abc123.jpg ») — rien d'autre.
        if not _TMDB_IMG_RE.match(path):
            return abort(403)
        if size not in _TMDB_SIZES:
            size = "w342"
        data = get_tmdb().download_image(path, size)
        mime = _image_mime(data, allow_svg=path.lower().endswith(".svg"))
        if not mime:
            return abort(404)
        return _image_response(data, mime, immutable=True)
    except Exception as _img_err:
        # Un abort(400/404) lève une HTTPException : ce n'est PAS une erreur
        # serveur → on la laisse passer telle quelle (sinon 404 devient 500 +
        # traceback spam pour chaque poster manquant, surtout avec le mur de bulles).
        from werkzeug.exceptions import HTTPException
        if isinstance(_img_err, HTTPException):
            raise _img_err
        import traceback; traceback.print_exc()
        return abort(500)


# ── Actor filmography (library only) ────────────────────────────────────────
@app.route("/api/actor")
def api_actor():
    """Filmographie complète d'un acteur (TMDB) avec marquage des films présents
    dans la bibliothèque (in_library + file_path) ; les autres sont demandables."""
    actor_name = request.args.get("name", "").strip()
    if not actor_name:
        return abort(400)
    cache = get_cache()
    conn  = cache._conn()
    # Cast stocké en JSON string par Python (espace après ":") → LIKE suffisant
    pattern = f'%"name": "{actor_name}"%'
    # 1) Films de la bibliothèque où l'acteur joue → indexés par tmdb_id (file_path connu)
    lib_by_tmdb: dict[int, dict] = {}
    try:
        for r in conn.execute(
            """SELECT file_path, title, poster_path, backdrop_path, year, vote_average, tmdb_id
               FROM movies WHERE cast_json LIKE ? AND poster_path != ''""",
            (pattern,)
        ):
            d = dict(r)
            tid = int(d.get("tmdb_id") or 0)
            if tid:
                lib_by_tmdb[tid] = d
    except Exception:
        pass
    # 1b) Séries de la bibliothèque indexées par tmdb_id
    lib_tv: dict[int, dict] = {}
    try:
        for r in conn.execute(
            """SELECT show_key, name, poster_path, backdrop_path, vote_average, tmdb_id, first_air_date
               FROM tv_shows WHERE tmdb_id IS NOT NULL AND tmdb_id != 0"""
        ):
            d = dict(r)
            tid = int(d.get("tmdb_id") or 0)
            if tid:
                lib_tv[tid] = d
    except Exception:
        pass
    # 2) Filmographie + séries via TMDB
    movies, shows, seen, seen_tv = [], [], set(), set()
    try:
        tmdb = get_tmdb()
        hit = tmdb.search_person(actor_name)
        if hit:
            person = tmdb.get_person_details(hit["id"])
            raw = person.get("movie_credits", {}).get("cast", [])
            raw.sort(key=lambda x: x.get("popularity", 0), reverse=True)
            for m in raw:
                tid = int(m.get("id") or 0)
                if not tid or tid in seen:
                    continue
                inlib = tid in lib_by_tmdb
                if not (m.get("poster_path") or inlib):
                    continue
                seen.add(tid)
                lib = lib_by_tmdb.get(tid, {})
                rd  = m.get("release_date", "")
                movies.append({
                    "tmdb_id":      tid,
                    "title":        m.get("title") or lib.get("title") or "",
                    "poster_path":  lib.get("poster_path") or m.get("poster_path") or "",
                    "backdrop_path":lib.get("backdrop_path") or "",
                    "year":         (int(rd[:4]) if rd and len(rd) >= 4 else lib.get("year")) or 0,
                    "vote_average": lib.get("vote_average") if inlib else round(m.get("vote_average", 0.0), 1),
                    "character":    m.get("character", ""),
                    "overview":     m.get("overview", ""),
                    "in_library":   inlib,
                    "file_path":    lib.get("file_path", ""),
                })
            # Séries de l'acteur (tv_credits) croisées avec la bibliothèque
            raw_tv = person.get("tv_credits", {}).get("cast", [])
            raw_tv.sort(key=lambda x: x.get("popularity", 0), reverse=True)
            for s in raw_tv:
                tid = int(s.get("id") or 0)
                if not tid or tid in seen_tv:
                    continue
                inlib = tid in lib_tv
                if not (s.get("poster_path") or inlib):
                    continue
                seen_tv.add(tid)
                lib = lib_tv.get(tid, {})
                shows.append({
                    "tmdb_id":        tid,
                    "name":           s.get("name") or lib.get("name") or "",
                    "poster_path":    lib.get("poster_path") or s.get("poster_path") or "",
                    "first_air_date": s.get("first_air_date") or lib.get("first_air_date", ""),
                    "vote_average":   lib.get("vote_average") if inlib else round(s.get("vote_average", 0.0), 1),
                    "in_library":     inlib,
                    "show_key":       lib.get("show_key", ""),
                })
    except Exception:
        pass
    # 3) Repli si TMDB indisponible : au moins les films de la bibliothèque
    if not movies and lib_by_tmdb:
        for d in lib_by_tmdb.values():
            d["in_library"] = True
            movies.append(d)
    # En bibliothèque d'abord, puis par note décroissante
    movies.sort(key=lambda x: (not x.get("in_library"), -(x.get("vote_average") or 0)))
    shows.sort(key=lambda x: (not x.get("in_library"), -(x.get("vote_average") or 0)))
    return jsonify({"actor_name": actor_name, "movies": movies, "shows": shows})


@app.route("/api/actor-detail")
def api_actor_detail():
    """TMDB person biography, credits for the actor page."""
    name      = request.args.get("name", "").strip()
    person_id = request.args.get("id", "")
    if not name and not person_id:
        return abort(400)
    tmdb = get_tmdb()
    person = None
    if person_id:
        try:
            person = tmdb.get_person_details(int(person_id))
        except Exception:
            pass
    if not person and name:
        try:
            hit = tmdb.search_person(name)
            if hit:
                person = tmdb.get_person_details(hit["id"])
        except Exception:
            pass
    if not person:
        return jsonify({})

    # Movie credits – sort by popularity, keep top 30
    raw_movies = person.get("movie_credits", {}).get("cast", [])
    raw_movies.sort(key=lambda x: x.get("popularity", 0), reverse=True)
    movie_credits = []
    for m in raw_movies[:30]:
        rd = m.get("release_date", "")
        movie_credits.append({
            "id":           m["id"],
            "title":        m.get("title", ""),
            "character":    m.get("character", ""),
            "poster_path":  m.get("poster_path") or "",
            "release_date": rd,
            "year":         int(rd[:4]) if rd and len(rd) >= 4 else None,
            "vote_average": round(m.get("vote_average", 0.0), 1),
            "vote_count":   m.get("vote_count", 0),
        })

    name_latin = next((n for n in [person.get("name") or ""] + list(person.get("also_known_as") or [])
                       if re.fullmatch(r"[A-Za-zÀ-ɏ0-9 .,'’\-]+", n or "")), "")

    return jsonify({
        "id":                   person.get("id"),
        "name":                 person.get("name"),
        "latin_name":           name_latin,
        "biography":            person.get("biography") or "",
        "birthday":             person.get("birthday") or "",
        "place_of_birth":       person.get("place_of_birth") or "",
        "profile_path":         person.get("profile_path") or "",
        "known_for_department": person.get("known_for_department") or "",
        "movie_credits":        movie_credits,
    })


# ── Actor photo proxy ────────────────────────────────────────────────────────
@app.route("/api/actor-photo")
def api_actor_photo():
    path = request.args.get("path", "")
    if not path:
        return abort(400)
    if not _TMDB_IMG_RE.match(path):          # contrat C1 : chemins d'image TMDB seulement
        return abort(403)
    try:
        data = get_tmdb().download_image(path, "w185")
        mime = _image_mime(data)
        if not mime:
            return abort(404)
        return _image_response(data, mime)
    except Exception as _err:
        from werkzeug.exceptions import HTTPException
        if isinstance(_err, HTTPException):
            raise _err
        return abort(500)


# ── Video streaming ───────────────────────────────────────────────────────────
REMUX_EXTS  = {".mkv", ".avi", ".wmv", ".flv", ".m2ts", ".ts", ".mpg", ".mpeg", ".mov"}
DIRECT_EXTS = {".mp4", ".m4v", ".webm", ".ogg"}

# FIABILITÉ : on ne sert/copie un flux que s'il est lisible PARTOUT (navigateur +
# ExoPlayer). « Sûr » = vidéo h264 8-bit 4:2:0 + audio AAC-LC/MP3 stéréo (voir
# _video_is_safe / _audio_is_safe). Tout le reste est transcodé en h264+AAC-LC.

# ── Sonde ffprobe UNIQUE, mise en cache proprement (PLAY-10 / cache-03) ────────
# Avant : 6 caches mémoire (codecs, audio, vidéo, durée, pistes, chapitres), autant
# d'appels ffprobe, une clé = chemin seul, et SURTOUT un échec (délai dépassé au réveil
# du NAS, sortie vide sur un disque qui flanche) gardé À VIE : durée 0 → /api/hls en
# 500 jusqu'au redémarrage, 4K vue en 0×0 → ré-encodée en H.264 4K (image cassée),
# menu audio vide… Désormais :
#  - UN seul ffprobe (-show_streams -show_format -show_chapters) par fichier ;
#  - clé = (chemin, taille, mtime_ns) : un fichier remplacé au même chemin est re-sondé ;
#  - SEULES les réussites sont gardées (LRU borné) ; un échec n'est retenu que 30 s
#    (cache négatif, pour ne pas marteler un disque mort) ;
#  - N requêtes simultanées sur le même fichier = UN seul ffprobe (les autres attendent).
_PROBE_MAX = 5000
_PROBE_FAIL_TTL = 30.0
_PROBE_NODUR_TTL = 120.0         # sondé sans durée (flux .ts…) : re-sondé 2 min plus tard
_probe_lru: "_collections.OrderedDict" = _collections.OrderedDict()   # clé → (expiration|0, données)
_probe_fail: dict = {}           # clé → instant de l'échec
_probe_issues: dict = {}         # diagnostic associé, jamais un résultat vidéo valide
_probe_inflight: dict = {}       # clé → threading.Event (sonde en cours)
_probe_lock = threading.Lock()
_sig_cache: dict = {}            # chemin → (instant, (taille, mtime_ns) | None)
_SIG_TTL = 5.0
_HDR_TRC = {"smpte2084": "hdr10", "arib-std-b67": "hlg"}


def _log_ascii(msg: str) -> None:
    """Journal sûr pour la console cp1252 (noms de fichiers coréens, sortie ffmpeg…)."""
    try:
        print(msg.encode("ascii", "replace").decode("ascii"), flush=True)
    except Exception:
        pass


def _num(v, cast=float, default=0):
    try:
        return cast(v)
    except (TypeError, ValueError):
        return default


def _file_sig(fp):
    """(taille, mtime_ns) du fichier, ou None s'il est absent / injoignable.
    Mémorisé 5 s : une même lecture interroge la sonde plusieurs fois (un stat SMB chacun)."""
    key = str(fp)
    now = time.time()
    hit = _sig_cache.get(key)
    if hit and now - hit[0] < _SIG_TTL:
        return hit[1]
    try:
        st = media_storage.stat(key)
        sig = (int(st.st_size), int(st.st_mtime_ns))
    except media_storage.Unavailable:
        raise
    except (OSError, ValueError):
        sig = None
    if len(_sig_cache) > 4096:
        _sig_cache.clear()
    _sig_cache[key] = (now, sig)
    return sig


def _probe_empty() -> dict:
    return {"ok": False,
            "video": {"codec": "", "tag": "", "width": 0, "height": 0, "pix_fmt": "",
                      "color_transfer": "", "color_primaries": "", "hdr": "", "dv_profile": 0, "frame_rate": 0.0},
            "audio": [], "subs": [], "duration": 0.0, "start_time": 0.0,
            "chapters": [], "format": ""}


def _probe_parse(data: dict) -> dict:
    """JSON ffprobe → description compacte. Pistes audio dans l'ORDRE de `0:a:N`."""
    out = _probe_empty()
    streams = data.get("streams") or []
    for s in streams:
        ct = s.get("codec_type", "")
        disp = s.get("disposition") or {}
        tags = {str(key).lower(): value for key, value in (s.get("tags") or {}).items()}
        if ct == "video":
            # Jaquette intégrée (mjpeg/png « attached_pic ») ≠ vraie vidéo : même règle que
            # le `-map 0:V:0` des commandes ffmpeg (V majuscule = hors jaquettes).
            if out["video"]["codec"] or disp.get("attached_pic"):
                continue
            trc = (s.get("color_transfer") or "").lower()
            dv = 0
            dolby_vision = False
            for sd in s.get("side_data_list") or []:
                side_type = (sd.get("side_data_type") or "").lower()
                if "dovi" in side_type or "dolby vision" in side_type:
                    dolby_vision = True
                    dv = _num(sd.get("dv_profile"), int, 0)
            numerator, _, denominator = str(s.get("avg_frame_rate") or "").partition("/")
            try:
                frame_rate = float(numerator) / float(denominator)
            except (ValueError, ZeroDivisionError):
                frame_rate = 0.0
            out["video"] = {
                "codec": (s.get("codec_name") or "").lower(),
                "tag": (s.get("codec_tag_string") or "").lower(),
                "width": _num(s.get("width"), int, 0),
                "height": _num(s.get("height"), int, 0),
                "pix_fmt": (s.get("pix_fmt") or "").lower(),
                "color_transfer": trc,
                "color_primaries": (s.get("color_primaries") or "").lower(),
                "hdr": _HDR_TRC.get(trc, ""),
                "dv_profile": dv,
                "frame_rate": round(frame_rate, 6) if 1 <= frame_rate <= 240 else 0.0,
                "dolby_vision": dolby_vision or (s.get("codec_tag_string") or "").lower() in {"dvhe", "dvh1", "dav1"},
            }
        elif ct == "audio":
            out["audio"].append({
                "index": s.get("index"),
                "codec": (s.get("codec_name") or "").lower(),
                "profile": (s.get("profile") or "").lower(),
                "channels": _num(s.get("channels"), int, 0),
                "channel_layout": (s.get("channel_layout") or "").lower(),
                "sample_rate": _num(s.get("sample_rate"), int, 0),
                "lang": (tags.get("language") or "und"),
                "title": (tags.get("title") or ""),
                "default": bool(disp.get("default")),
            })
        elif ct == "subtitle":
            out["subs"].append({"index": s.get("index"),
                                "codec": (s.get("codec_name") or "").lower(),
                                "lang": tags.get("language") or "und",
                                "title": tags.get("title") or "",
                                "forced": bool(disp.get("forced"))})
    fmt = data.get("format") or {}
    dur = _num(fmt.get("duration"), float, 0.0)
    if dur <= 0:
        dur = max([_num(s.get("duration"), float, 0.0) for s in streams] or [0.0])
    out["duration"] = max(0.0, dur)
    out["start_time"] = _num(fmt.get("start_time"), float, 0.0)
    out["format"] = (fmt.get("format_name") or "").lower()
    chapters = []
    for i, ch in enumerate(data.get("chapters") or []):
        st = _num(ch.get("start_time"), float, 0.0)
        en = _num(ch.get("end_time"), float, 0.0)
        if en <= st:
            continue
        title = ((ch.get("tags") or {}).get("title") or "").strip() or f"Chapitre {i + 1}"
        chapters.append({"start": round(st, 2), "end": round(en, 2), "title": title})
    out["chapters"] = chapters
    out["ok"] = bool(out["video"]["codec"] or out["audio"])
    return out


def _probe_all(fp, *, low_priority=False) -> dict:
    """Description complète du fichier (vidéo, pistes audio, sous-titres, durée,
    chapitres). Les échecs temporaires attendent 30 s ; un en-tête invalide attend
    10 min. Toute modification du fichier invalide immédiatement ce diagnostic."""
    path = str(fp)
    sig = _file_sig(path)
    if sig is None:
        return _probe_empty()          # absent / partage injoignable : jamais mis en cache
    key = (path,) + sig
    now = time.time()
    with _probe_lock:
        hit = _probe_lru.get(key)
        if hit is not None and (not hit[0] or now < hit[0]):
            _probe_lru.move_to_end(key)
            return hit[1]
        t_fail = _probe_fail.get(key)
        issue=_probe_issues.get(key,{})
        if t_fail and now - t_fail < issue.get("retry_seconds",_PROBE_FAIL_TTL):
            return {**_probe_empty(),"error":issue}
        ev = _probe_inflight.get(key)
        owner = ev is None
        if owner:
            ev = threading.Event()
            _probe_inflight[key] = ev
    if not owner:                      # quelqu'un sonde déjà ce fichier : on l'attend
        ev.wait(20)
        with _probe_lock:
            hit = _probe_lru.get(key)
        return hit[1] if hit is not None else {**_probe_empty(),"error":_probe_issues.get(key,{})}
    res, why = None, ""
    try:
        r = subprocess.run(
            ["ffprobe", "-v", "error", "-print_format", "json",
             "-show_streams", "-show_format", "-show_chapters", path],
            # ffprobe sort de l'UTF-8 ; sans `encoding`, Windows décode en cp1252 et le
            # thread de lecture meurt sur la 1re métadonnée non latine (pistes coréennes…).
            capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=15,
            creationflags=getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0) if low_priority else 0)
        if r.returncode == 0 and (r.stdout or "").strip():
            res = _probe_parse(json.loads(r.stdout))
            if not res["ok"]:
                why, res = "aucun flux audio/vidéo", None
        else:
            why = f"rc={r.returncode} {(r.stderr or '').strip()[-200:]}"
    except subprocess.TimeoutExpired:
        why = "délai dépassé (15 s)"
    except Exception as exc:
        why = f"{type(exc).__name__}: {exc}"
    with _probe_lock:
        _probe_inflight.pop(key, None)
        if res is not None:
            exp = 0 if res["duration"] > 0 else time.time() + _PROBE_NODUR_TTL
            _probe_lru[key] = (exp, res)
            _probe_lru.move_to_end(key)
            while len(_probe_lru) > _PROBE_MAX:
                _probe_lru.popitem(last=False)
            _probe_fail.pop(key, None)
            _probe_issues.pop(key,None)
        else:
            from media_probe_errors import describe
            _probe_issues[key]=describe(why)
            _probe_fail[key] = time.time()
            if len(_probe_fail) > 4096:
                clock_now=time.time()
                for k in [k for k,t in _probe_fail.items() if clock_now-t>=_probe_issues.get(k,{}).get("retry_seconds",_PROBE_FAIL_TTL)]:
                    _probe_fail.pop(k, None)
                    _probe_issues.pop(k,None)
                while len(_probe_fail)>4096:
                    oldest=next(iter(_probe_fail));_probe_fail.pop(oldest,None);_probe_issues.pop(oldest,None)
    ev.set()
    if res is None:
        issue=_probe_issues.get(key,{})
        _log_ascii(f"[probe] {issue.get('code','probe_unavailable')} : {issue.get('message',why)} — nouvelle analyse dans {issue.get('retry_seconds',30)} s : {path}")
        return {**_probe_empty(),"error":issue}
    return res


def _probe_codecs(fp: Path) -> tuple[str, str]:
    """(codec vidéo, codec de la 1re piste audio) — ('', '') si la sonde échoue."""
    p = _probe_all(fp)
    return p["video"]["codec"], (p["audio"][0]["codec"] if p["audio"] else "")


# ── Langue audio par défaut, PAR COMPTE (Paramètres → Lecture) ─────────────────────────────────────────────
# Français pour tout le monde tant qu'on n'a rien choisi. Appliquée quand le client ne demande pas de piste
# précise (`audio=`) : films, épisodes, Cast, anciens clients. Une piste choisie à la main (ou mémorisée pour
# une série) garde toujours la priorité.
_AUDIO_LANGS = {
    "fr": ("fr", "fre", "fra", "fr-fr", "fr-ca"), "en": ("en", "eng", "en-us", "en-gb"),
    "es": ("es", "spa"), "de": ("de", "ger", "deu"), "it": ("it", "ita"), "pt": ("pt", "por"),
    "ja": ("ja", "jpn"), "ko": ("ko", "kor"),
}
_AUDIO_TITLE_HINTS = {"fr": ("vf", "vff", "vfi", "vfq", "franc", "french"), "en": ("english", "anglais", "vo ")}
_audio_pref_cache: dict = {}


def _audio_pref_lang() -> str:
    """Langue audio par défaut du compte de la requête ('fr' si inconnu ou hors requête)."""
    try:
        user = _get_user()
    except RuntimeError:                      # thread de préchargement : pas de requête
        return "fr"
    uid = (user or {}).get("id")
    if not uid:
        return "fr"
    now = time.time()
    hit = _audio_pref_cache.get(uid)
    if hit and now - hit[0] < 5.0:
        return hit[1]
    try:
        lang = get_user_db().get_preferences(uid).get("playback_audio_language", "fr")
    except Exception:
        lang = "fr"
    _audio_pref_cache[uid] = (now, lang)
    return lang


def _audio_track_for_lang(tracks: list, lang: str):
    """Index de la meilleure piste dans la langue demandée (hors commentaire / audio-description), ou None."""
    if lang in ("", "orig") or not tracks:
        return None
    codes = set(_AUDIO_LANGS.get(lang, (lang,)))
    hints = _AUDIO_TITLE_HINTS.get(lang, ())
    best, best_score = None, -1.0
    for i, a in enumerate(tracks):
        code = str(a.get("lang") or "").lower().strip()
        title = str(a.get("title") or "").lower()
        match = code in codes or (code in ("", "und", "unknown") and any(h in title for h in hints))
        if not match:
            continue
        score = 10.0
        if any(w in title for w in ("comment", "descri", "audio desc")):
            score -= 8                                       # commentaire du réalisateur, audio-description
        if a.get("default"):
            score += 2
        score += min(int(a.get("channels") or 2), 8) * 0.1   # à égalité : la plus riche
        if score > best_score:
            best, best_score = i, score
    return best


def _pick_audio_idx(fp: Path, requested=None):
    """Piste audio EFFECTIVE (index N de `0:a:N`) — règle UNIQUE pour le flux fMP4, le
    HLS, la décision copie/AAC et /api/audio-tracks (PLAY-08) : la piste demandée si
    elle existe, sinon la piste dans la LANGUE PAR DÉFAUT du compte (français tant qu'il n'a rien
    choisi), sinon la première (0:a:0).
    None = fichier sans aucune piste audio (sonde réussie)."""
    p = _probe_all(fp)
    if not p["ok"]:
        return requested if requested is not None else 0   # inconnu : `?` protège le -map
    n = len(p["audio"])
    if n == 0:
        return None
    if requested is not None and 0 <= requested < n:
        return requested
    idx = _audio_track_for_lang(p["audio"], _audio_pref_lang())
    return idx if idx is not None else 0


def _probe_audio_info(fp: Path, idx: int = 0) -> dict:
    """{codec, profile, channels, ok} de la piste audio `idx` (0 = piste par défaut)."""
    p = _probe_all(fp)
    if not p["ok"]:
        return {"codec": "", "profile": "", "channels": 0, "ok": False}
    a = p["audio"]
    if not a:
        return {"codec": "", "profile": "", "channels": 0, "ok": True}
    t = a[idx] if isinstance(idx, int) and 0 <= idx < len(a) else a[0]
    return {"codec": t["codec"], "profile": t["profile"], "channels": t["channels"], "ok": True}


def _audio_info_safe(a: dict) -> bool:
    """Piste lisible PARTOUT telle quelle : AAC-LC stéréo, MP3 stéréo, ou pas d'audio.
    Sonde ÉCHOUÉE ≠ « pas d'audio » : dans le doute, on ré-encode (jamais de DTS copié)."""
    if not a.get("ok", True):
        return False
    if not a.get("codec"):
        return True
    return (((a.get("codec") == "aac" and a.get("profile") == "lc") or a.get("codec") == "mp3")
            and a.get("channels", 0) <= 2)


def _video_is_safe(fp: Path) -> bool:
    """Vidéo lisible PARTOUT telle quelle : h264 8-bit 4:2:0 (sonde réussie)."""
    p = _probe_all(fp)
    v = p["video"]
    return p["ok"] and v["codec"] in ("h264", "avc1") and v["pix_fmt"] in ("yuv420p", "yuvj420p")


def _audio_is_safe(fp: Path) -> bool:
    return _audio_info_safe(_probe_audio_info(fp, 0))


def _can_direct_stream(fp: Path) -> bool:
    """Le fichier peut être servi BRUT (byte-range) sans risque : vidéo ET audio sûrs."""
    return _video_is_safe(fp) and _audio_is_safe(fp)


def _direct_ok(fp: Path, audio_idx, quality: str, *, hevc_client=False, av1_client=False) -> bool:
    """Décision « lecture directe » UNIQUE, partagée par /api/stream et /api/stream/check
    (contrat C2) : .mp4/.webm garanti lisible, piste par défaut, qualité native."""
    suffix = fp.suffix.lower()
    if not (suffix in DIRECT_EXTS and audio_idx is None and quality in {"native", "original"}):
        return False
    # Fichier BRUT multipiste : c'est le lecteur qui choisit sa piste (celle marquée « par
    # défaut »). Si ce n'est pas la 1re, il entendrait autre chose que la règle commune
    # 0:a:0 (PLAY-08) → on passe par ffmpeg, qui mappe explicitement.
    p = _probe_all(fp)
    a = p["audio"]
    if len(a) > 1 and (_pick_audio_idx(fp, None) != 0 or (not a[0]["default"] and any(x["default"] for x in a[1:]))):
        return False
    if _can_direct_stream(fp):
        return True
    if suffix not in {".mp4", ".m4v"} or not p["ok"] or not _audio_is_safe(fp):
        return False
    # Un MP4 déjà compatible n'a pas besoin de ffmpeg. hvc1 fournit les paramètres HEVC
    # attendus par Safari et les décodeurs matériels ; hev1 doit encore être remuxé.
    v = p["video"]
    if v["pix_fmt"] not in {"yuv420p", "yuv420p10le"} or v.get("dv_profile"):
        return False
    return ((hevc_client and v["codec"] == "hevc" and v.get("tag") == "hvc1")
            or (av1_client and v["codec"] == "av1" and v.get("tag") == "av01"))


# ── Quality tracks (ffprobe resolution) ─────────────────────────────────────
_QUALITY_MAP = {
    "1080p": (1920, 1080),
    "720p":  (1280, 720),
    "480p":  (854,  480),
}

def _db_video_meta(fp: Path) -> tuple[int, str]:
    """(video_height, video_codec) déjà mesurés en base — repli quand ffprobe échoue."""
    try:
        conn = get_cache()._conn()
        for tbl in ("movies", "episodes"):
            try:
                row = conn.execute(f"SELECT video_height, video_codec FROM {tbl} "
                                   f"WHERE file_path=? LIMIT 1", (str(fp),)).fetchone()
            except Exception:
                continue
            if row and (row[0] or 0) > 0:
                return int(row[0]), (row[1] or "").lower()
    except Exception:
        pass
    return 0, ""


def _probe_video_info(fp: Path) -> dict:
    """{width, height, codec, pix_fmt, hdr, dv_profile, color_transfer, ok} de la vidéo.
    Sonde échouée → repli sur la hauteur/le codec mesurés en base (`estimated`), sinon
    0 = INCONNU (les appelants plafonnent alors par prudence, jamais « donc 1080p »)."""
    p = _probe_all(fp)
    v = p["video"]
    info = {"width": v["width"], "height": v["height"], "codec": v["codec"],
            "pix_fmt": v["pix_fmt"], "hdr": v["hdr"], "dv_profile": v["dv_profile"],
            "color_transfer": v["color_transfer"], "ok": p["ok"]}
    if not p["ok"]:
        h, c = _db_video_meta(fp)
        if h:
            info.update({"height": h, "codec": c, "estimated": True})
    return info


# ──────────────────────────────────────────────────────────────────────────────
#  CANAL TV — flux continu thématique (file d'attente auto-générée, l'app enchaîne)
# ──────────────────────────────────────────────────────────────────────────────
_DECADES = [(1960, "Années 60"), (1970, "Années 70"), (1980, "Années 80"),
            (1990, "Années 90"), (2000, "Années 2000"), (2010, "Années 2010"),
            (2020, "Années 2020")]
_GENRE_EMOJI = {
    "Action": "💥", "Aventure": "🗺️", "Comédie": "😂", "Drame": "🎭", "Horreur": "👻",
    "Thriller": "🔪", "Science-Fiction": "🚀", "Fantastique": "🐉", "Animation": "🧸",
    "Familial": "👨‍👩‍👧", "Romance": "❤️", "Crime": "🔫", "Mystère": "🕵️", "Guerre": "⚔️",
    "Western": "🤠", "Documentaire": "🎥", "Musique": "🎵", "Histoire": "📜",
}

def _chan_movies(conn, kind, value, genres_list, limit):
    """Films JOUABLES (file_path) d'un canal, mélangés + dédoublonnés par tmdb_id."""
    where = ["file_path IS NOT NULL", "file_path != ''", "poster_path != ''", "tmdb_id != 0"]
    params = []
    # ⚠️ les genres sont stockés en JSON ASCII-échappé (Comédie) → json.dumps()
    #    pour matcher les genres accentués (Comédie, Mystère, Téléfilm).
    if kind == "genre" and value:
        where.append("genres LIKE ?"); params.append('%' + json.dumps(value) + '%')
    elif kind == "decade" and value and value.isdigit():
        d = int(value); where.append("year >= ? AND year < ?"); params += [d, d + 10]
    elif kind == "director" and value:
        where.append("director LIKE ?"); params.append(f'%{value}%')
    elif kind == "mix" and genres_list:
        where.append("(" + " OR ".join("genres LIKE ?" for _ in genres_list) + ")")
        params += ['%' + json.dumps(g) + '%' for g in genres_list]
    # kind == "all" → aucun filtre
    sql = ("SELECT file_path, title, year, poster_path, backdrop_path, runtime, tmdb_id, "
           "overview, genres, vote_average FROM movies WHERE " + " AND ".join(where) +
           " ORDER BY RANDOM() LIMIT ?")
    params.append(limit * 3)   # marge pour la dédup
    _ensure_valid_paths()
    out, seen = [], set()
    for r in conn.execute(sql, params):
        d = dict(r)
        tid = d.get("tmdb_id") or 0
        if tid in seen:
            continue
        # Mêmes exclusions que la grille « live » : fantômes et films illisibles (EP-11).
        fpl = (d.get("file_path") or "").lower()
        if (_valid_paths and fpl not in _valid_paths) or not _chan_playable(fpl):
            continue
        seen.add(tid)
        try: d["genres"] = json.loads(d.get("genres") or "[]")
        except Exception: d["genres"] = []
        out.append(d)
        if len(out) >= limit:
            break
    return out

# ── Fichiers RÉELLEMENT présents (exclut les fantômes des chaînes, sans supprimer) ──
_valid_paths: set = set()
_valid_ts = 0.0
_valid_lock = threading.Lock()

def _refresh_valid_paths():
    """Set des file_path qui EXISTENT vraiment (films + épisodes) — anti-fantômes.
    Vérifs en PARALLÈLE (pool de threads) → ~quelques s au lieu de ~90 s sur le NAS."""
    global _valid_paths, _valid_ts
    try:
        conn = get_cache()._conn()
        rows = conn.execute("SELECT file_path FROM movies WHERE file_path IS NOT NULL AND file_path!=''").fetchall()
        movie_paths = [r[0] for r in rows if r[0]]
        rows += conn.execute("SELECT file_path FROM episodes WHERE file_path IS NOT NULL AND file_path!=''").fetchall()
    except Exception:
        return
    # Chaînes TV : partages dont les DONNÉES sont illisibles (EP-11). En arrière-plan,
    # indépendamment de _valid_paths (dont le sens « le fichier existe » ne change pas).
    threading.Thread(target=_scan_unreadable_roots, args=(movie_paths,), daemon=True).start()
    paths = list({(r[0] or "") for r in rows if r[0]})
    valid = set()
    def _chk(p):
        try:
            return p.lower() if os.path.exists(p) else None
        except Exception:
            return None
    from concurrent.futures import ThreadPoolExecutor
    try:
        with ThreadPoolExecutor(max_workers=48) as ex:
            for res in ex.map(_chk, paths):
                if res:
                    valid.add(res)
    except Exception:
        for p in paths:
            r = _chk(p)
            if r:
                valid.add(r)
    with _valid_lock:
        _valid_paths = valid
        _valid_ts = time.time()

def _ensure_valid_paths():
    """Lance le 1er calcul (et un rafraîchissement toutes les 30 min) en arrière-plan."""
    global _valid_ts
    now = time.time()
    if (not _valid_paths and now - _valid_ts > 8) or (now - _valid_ts > 1800):
        _valid_ts = now   # anti-spam
        threading.Thread(target=_refresh_valid_paths, daemon=True).start()


def _invalidate_valid_paths():
    """À appeler après tout ce qui change des chemins en base (scan, pilote auto,
    réanalyse, migration de partages) : recalcule _valid_paths EN FOND tout de suite.
    L'ancien set reste servi pendant le calcul (jamais de fenêtre « tout invalide »)."""
    global _valid_ts, _series_group_idx
    _series_group_idx = {}
    with _resume_cache_lock:
        _resume_cache.clear()
    with _valid_lock:
        _valid_ts = time.time()          # l'anti-spam de _ensure_valid_paths suit
    _valid_pending[0] = True

    def _run():
        # Un seul recalcul à la fois ; une demande arrivée PENDANT un calcul en relance
        # un seul autre à la fin (les rafales du pilote auto ne s'empilent pas).
        while _valid_pending[0]:
            if not _valid_refresh_lock.acquire(blocking=False):
                return                   # le fil en cours verra _valid_pending
            try:
                while _valid_pending[0]:
                    _valid_pending[0] = False
                    _refresh_valid_paths()
            finally:
                _valid_refresh_lock.release()
    threading.Thread(target=_run, daemon=True).start()


_valid_refresh_lock = threading.Lock()
_valid_pending = [False]

# ── Films ILLISIBLES exclus des chaînes (EP-11) ───────────────────────────────
# Un partage malade (films1) LISTE encore ses fichiers — exists() répond oui — mais
# toute lecture de données échoue (EINVAL) : /api/stream renvoie 502 et la chaîne
# s'arrêtait sur « Lecture impossible ». On repère donc :
#  - les RACINES mortes (\\hôte\partage) : un échantillon de fichiers, tous illisibles ;
#  - les fichiers illisibles isolés (échantillon mitigé, ou échec constaté à la lecture).
# Seules les chaînes s'en servent ; _valid_paths garde son sens (« le fichier existe »).
_unreadable_roots: set = set()      # racines en minuscules (ex. \\mon-serveur\films1)
_chan_bad_paths: dict = {}          # chemin en minuscules → instant de l'échec constaté
_CHAN_BAD_TTL = 1800.0
_ROOT_SAMPLE = 6


def _share_root(p: str) -> str:
    """\\\\hôte\\partage (UNC) ou X:\\dossier (lecteur), en minuscules."""
    s = (p or "").replace("/", "\\")
    if s.startswith("\\\\"):
        parts = s.split("\\")
        return ("\\\\" + parts[2] + "\\" + parts[3]).lower() if len(parts) > 3 else s.lower()
    parts = s.split("\\")
    return "\\".join(parts[:2]).lower()


def _read1(p: str) -> bool:
    try:
        with open(p, "rb") as fh:
            fh.read(1)
        return True
    except OSError:
        return False


def _scan_unreadable_roots(movie_paths: list) -> None:
    """Échantillonne chaque partage de films (≤ 6 lectures d'1 octet). Tout échoue →
    racine morte ; échecs partiels → on teste chaque fichier de ce partage."""
    global _unreadable_roots
    by_root: dict = {}
    for p in movie_paths:
        by_root.setdefault(_share_root(p), []).append(p)
    dead, now = set(), time.time()
    from concurrent.futures import ThreadPoolExecutor
    try:
        with ThreadPoolExecutor(max_workers=16) as ex:
            for root, lst in by_root.items():
                lst = sorted(p for p in lst if os.path.exists(p))
                if not lst:
                    continue
                step = max(1, len(lst) // _ROOT_SAMPLE)
                sample = lst[::step][:_ROOT_SAMPLE]
                oks = list(ex.map(_read1, sample))
                if not any(oks):
                    dead.add(root)
                elif not all(oks):
                    for p, ok in zip(lst, ex.map(_read1, lst)):
                        if not ok:
                            _chan_bad_paths[p.lower()] = now
    except Exception as exc:
        _log_ascii(f"[canal] controle des partages : {exc}")
        return
    if dead != _unreadable_roots:
        _log_ascii(f"[canal] partages ILLISIBLES exclus des chaines : {sorted(dead) or 'aucun'}")
        _unreadable_roots = dead
        _sched_cache.clear()           # grilles recalculées sans (ou de nouveau avec) eux


def _chan_playable(fp: str) -> bool:
    """Film diffusable sur une chaîne : partage lisible et pas d'échec récent constaté."""
    low = (fp or "").lower()
    if not low:
        return False
    if _unreadable_roots and _share_root(low) in _unreadable_roots:
        return False
    t = _chan_bad_paths.get(low)
    return not (t and time.time() - t < _CHAN_BAD_TTL)


def _chan_skip_unreadable(items: list, offset: int = 0, check: int = 3):
    """Dernier filet avant d'envoyer une file au lecteur : vérifie la lecture RÉELLE des
    `check` premiers films distincts (cache 60 s de _is_readable) et retire ceux qui
    échouent — toutes leurs répétitions comprises. Si le film EN COURS saute, le suivant
    démarre à 0. Renvoie (file, offset)."""
    bad, good = set(), set()
    out = []
    for it in items:
        fp = it.get("file_path") or ""
        low = fp.lower()
        if low in bad:
            continue
        if low not in good and len(good) + len(bad) < check:
            if _chan_playable(fp) and _is_readable(Path(fp), log=False):
                good.add(low)
            else:
                bad.add(low)
                continue
        out.append(it)
    if items and (items[0].get("file_path") or "").lower() in bad:
        offset = 0
    return out, offset


# ── Grille STABLE d'un canal (déterministe) → vraie chaîne « live » ────────────
_sched_cache: dict = {}     # key -> (films, ts)
_SCHED_TTL = 600

def _chan_where(kind, value, genres_list):
    where = ["file_path IS NOT NULL", "file_path != ''", "poster_path != ''", "tmdb_id != 0"]
    params = []
    # genres stockés ASCII-échappés → json.dumps() (sinon Comédie/Mystère/Téléfilm = 0).
    if kind == "genre" and value:
        where.append("genres LIKE ?"); params.append('%' + json.dumps(value) + '%')
    elif kind == "decade" and value and value.isdigit():
        d = int(value); where.append("year >= ? AND year < ?"); params += [d, d + 10]
    elif kind == "director" and value:
        where.append("director LIKE ?"); params.append(f'%{value}%')
    elif kind == "mix" and genres_list:
        where.append("(" + " OR ".join("genres LIKE ?" for _ in genres_list) + ")")
        params += ['%' + json.dumps(g) + '%' for g in genres_list]
    return " AND ".join(where), params

def _chan_schedule(conn, kind, value, genres_list):
    """Grille d'un canal en ordre DÉTERMINISTE (stable + seed-shuffle), cachée 10 min.
    Indispensable pour une vraie chaîne : sinon l'ordre change à chaque appel."""
    import random as _rnd
    key = (kind, value, tuple(genres_list))
    c = _sched_cache.get(key)
    if c and (time.time() - c[1]) < _SCHED_TTL:
        return c[0]
    if kind == "saga":                       # ordre de la saga, PAS de shuffle
        out = _saga_library(conn, value)
        _sched_cache[key] = (out, time.time())
        return out
    wsql, params = _chan_where(kind, value, genres_list)
    sql = ("SELECT file_path, title, year, poster_path, backdrop_path, runtime, tmdb_id, "
           "overview, genres, vote_average FROM movies WHERE " + wsql + " ORDER BY tmdb_id")
    _ensure_valid_paths()
    out, seen = [], set()
    for r in conn.execute(sql, params):
        d = dict(r); tid = d.get("tmdb_id") or 0
        if tid in seen:
            continue
        # exclut les FANTÔMES (fichier inexistant) si le set est prêt
        if _valid_paths and (d.get("file_path") or "").lower() not in _valid_paths:
            continue
        # … et les films ILLISIBLES (partage malade, échec constaté) — EP-11
        if not _chan_playable(d.get("file_path") or ""):
            continue
        seen.add(tid)
        try: d["genres"] = json.loads(d.get("genres") or "[]")
        except Exception: d["genres"] = []
        out.append(d)
    _rnd.Random(abs(hash(key)) % (2 ** 31)).shuffle(out)   # ordre stable par canal
    _sched_cache[key] = (out, time.time())
    return out

def _chan_position(films):
    """(index du film EN COURS, offset en secondes) calculé sur l'horloge."""
    durs = [int((f.get("runtime") or 90) * 60) for f in films]
    total = sum(durs) or 1
    pos = int(time.time()) % total
    idx = 0
    while idx < len(durs) - 1 and pos >= durs[idx]:
        pos -= durs[idx]; idx += 1
    return idx, pos

# ── Univers / sagas (contrat C7) → chaînes SAGA (dans l'ordre, en boucle) ─────
# Plus de listes codées en dur (_MARVEL s'arrêtait en 2024, sans aucune série) : la
# source unique est app/core/universes.py = univers CURÉS (app/data/universes.json,
# produit par scripts/build_universes.py) + une saga AUTOMATIQUE par collection TMDB
# des films de la bibliothèque. Les chaînes TV n'en gardent que les FILMS.
from app.core import universes as _universes

_universes.configure(
    get_cache=lambda: get_cache(),
    get_tmdb=lambda: get_tmdb(),
    get_user_db=lambda: get_user_db(),
    valid_paths=lambda: _valid_paths,
    is_finished=lambda fp, pos, dur: _is_finished(fp, pos, dur),
)

# Anciens noms de chaînes saga (avant C7) → univers actuel : un client qui a gardé
# « saga:Marvel (Saga de l'Infini) » retombe sur ses pattes.
_SAGA_ALIASES = {
    "Marvel (Saga de l'Infini)": "Marvel Cinematic Universe",
    "Harry Potter": "Wizarding World (Harry Potter)", "James Bond": "James Bond 007",
    "Jurassic Park": "Jurassic Park / World", "X-Men": "X-Men (Fox)",
    "Le Seigneur des Anneaux": "La Terre du Milieu", "Rocky": "Rocky & Creed",
    "Shrek": "Shrek & Le Chat Potté", "Moi, moche et méchant": "Moi, moche et méchant & Les Minions",
}
# Garde le nom historique : _clear_memory_caches() le remet à None pour tout invalider.
_saga_idx_cache = None           # (ts, idx, ttl) — mémo 60 s de saga_movie_lists()
_SAGA_IDX_TTL = 60.0


def _saga_index():
    """saga_name -> liste ORDONNÉE de tmdb_id de FILMS (sortie), depuis le module
    univers. Jamais bloquant sur TMDB (le module sert l'ancienne version pendant qu'il
    se reconstruit en fond)."""
    global _saga_idx_cache
    c = _saga_idx_cache
    if c is not None and time.time() - c[0] <= c[2]:
        return c[1]
    if c is None:
        _universes.invalidate()          # vidage des caches mémoire → reconstruction
    try:
        idx = _universes.saga_movie_lists()
    except Exception as exc:
        _log_ascii(f"[univers] index des sagas indisponible : {exc}")
        idx = c[1] if c else {}
    # Collections encore en construction (démarrage) : mémo court, pour que les
    # chaînes des sagas automatiques apparaissent dès qu'elles sont prêtes.
    ttl = 5.0 if _universes._building.is_set() else _SAGA_IDX_TTL
    _saga_idx_cache = (time.time(), idx, ttl)
    return idx


def _saga_ids(saga_name: str) -> list:
    """tmdb_id d'une saga par son nom (alias historiques et casse tolérés)."""
    idx = _saga_index()
    if saga_name in idx:
        return idx[saga_name]
    name = _SAGA_ALIASES.get(saga_name, saga_name)
    if name in idx:
        return idx[name]
    low = name.lower()
    for k, v in idx.items():
        if k.lower() == low or k.lower().startswith(low):
            return v
    return []


def _saga_library(conn, saga_name):
    """Films de la saga PRÉSENTS en biblio (non-fantômes, lisibles), dans l'ordre de
    la saga. Si un film a plusieurs copies, la première copie jouable est retenue."""
    ids = _saga_ids(saga_name)
    if not ids:
        return []
    ph = ",".join("?" * len(ids))
    rows: dict = {}
    for r in conn.execute(
        "SELECT file_path, title, year, poster_path, backdrop_path, runtime, tmdb_id, "
        "overview, genres, vote_average FROM movies "
        f"WHERE tmdb_id IN ({ph}) AND file_path!='' AND poster_path!='' "
        "AND COALESCE(missing,0)=0 ORDER BY file_path", ids):
        rows.setdefault(r["tmdb_id"], []).append(dict(r))
    out = []
    for tid in ids:
        for d in rows.get(tid) or []:
            fp = d.get("file_path") or ""
            if _valid_paths and fp.lower() not in _valid_paths:
                continue
            if not _chan_playable(fp):                      # EP-11 : films illisibles
                continue
            try: d["genres"] = json.loads(d.get("genres") or "[]")
            except Exception: d["genres"] = []
            out.append(d)
            break
    return out


def _uid_or_none():
    u = _get_user()
    return (u or {}).get("id")


@app.route("/api/universes")
@_cached_json(30)
def api_universes():
    """C7 — univers/sagas (curés + collections TMDB), ceux qu'on possède le plus d'abord.
    counts.watched est celui du COMPTE ; counts.total exclut les entrées à venir."""
    try:
        return jsonify(_universes.list_universes(_uid_or_none()))
    except Exception as exc:
        _log_ascii(f"[univers] liste : {exc}")
        return jsonify({"error": "Univers indisponibles"}), 500


@app.route("/api/universes/for")
def api_universes_for():
    """C7 — « Fait partie de … » : univers contenant ce film/cette série."""
    try:
        tid = int(request.args.get("tmdb_id") or 0)
    except ValueError:
        tid = 0
    if tid <= 0:
        return jsonify({"error": "tmdb_id manquant"}), 400
    mt = "tv" if (request.args.get("type") or "movie") == "tv" else "movie"
    return jsonify(_universes.universes_for(tid, mt))


@app.route("/api/universes/<uid>")
def api_universe_detail(uid):
    """C7 — entrées d'un univers dans l'ordre demandé (release|chronological), avec
    l'état PAR COMPTE (en biblio, vu, progression, terminé, demandé)."""
    order = (request.args.get("order") or "release").strip().lower()
    if order in ("chrono", "chronologique"):
        order = "chronological"
    try:
        d = _universes.get_universe(uid[:120], _uid_or_none(), order)
    except Exception as exc:
        _log_ascii(f"[univers] detail {uid[:40]!r} : {exc}")
        return jsonify({"error": "Univers indisponible"}), 500
    if d is None:
        return jsonify({"error": "Univers inconnu"}), 404
    return jsonify(d)

@app.route("/api/channels")
def api_channels():
    """Canaux TV dispo : SAGAS (≥6 films), genres (≥8), décennies (≥8), mélange total."""
    conn = get_cache()._conn()
    gcount, gback = {}, {}
    dcount = {d: 0 for d, _ in _DECADES}; dback = {}
    total = 0
    for r in conn.execute("SELECT genres, backdrop_path, year FROM movies "
                          "WHERE file_path!='' AND file_path IS NOT NULL AND poster_path!='' AND tmdb_id!=0"):
        total += 1
        bd = r["backdrop_path"] or ""
        try: gs = json.loads(r["genres"] or "[]")
        except Exception: gs = []
        for g in gs:
            gcount[g] = gcount.get(g, 0) + 1
            if bd and g not in gback: gback[g] = bd
        y = r["year"] or 0
        for d, _ in _DECADES:
            if d <= y < d + 10:
                dcount[d] += 1
                if bd and d not in dback: dback[d] = bd
                break
    channels = [{"id": "all", "label": "Mélange total", "kind": "all", "value": "",
                 "emoji": "📺", "count": total, "backdrop_path": next(iter(gback.values()), "")}]
    for g, c in sorted(gcount.items(), key=lambda x: -x[1]):
        if c >= 8:
            channels.append({"id": f"genre:{g}", "label": g, "kind": "genre", "value": g,
                             "emoji": _GENRE_EMOJI.get(g, "🎬"), "count": c, "backdrop_path": gback.get(g, "")})
    for d, lab in _DECADES:
        if dcount[d] >= 8:
            channels.append({"id": f"decade:{d}", "label": lab, "kind": "decade", "value": str(d),
                             "emoji": "🕰️", "count": dcount[d], "backdrop_path": dback.get(d, "")})
    # Chaînes SAGA (Marvel, Star Wars, Fast & Furious… dans l'ORDRE, ≥6 films en biblio).
    saga_channels = []
    for saga_name in _saga_index():
        sf = _chan_schedule(conn, "saga", saga_name, [])
        if len(sf) >= 6:
            saga_channels.append({"id": f"saga:{saga_name}", "label": saga_name, "kind": "saga",
                                  "value": saga_name, "emoji": "🎬", "count": len(sf), "saga": True})
    channels[1:1] = saga_channels          # juste après « Mélange total »
    # « En cours » + « à suivre » par canal (comme un vrai guide TV).
    for ch in channels:
        try:
            films = _chan_schedule(conn, ch["kind"], ch["value"], [])
            if not films:
                continue
            idx, pos = _chan_position(films)
            f = films[idx]
            nxt = films[(idx + 1) % len(films)]
            ch["now_playing"] = {
                "title": f["title"], "year": f.get("year", 0),
                "poster_path": f.get("poster_path", ""), "backdrop_path": f.get("backdrop_path", ""),
                "offset": pos, "runtime": f.get("runtime", 0),
                "genres": f.get("genres", []),
            }
            ch["next_title"] = nxt["title"]
        except Exception:
            pass
    return jsonify({"channels": channels})

@app.route("/api/channel/queue")
def api_channel_queue():
    """File d'attente d'un canal : liste de films jouables, dans un ordre mélangé."""
    kind = request.args.get("kind", "all")
    value = (request.args.get("value") or "").strip()
    genres_list = [g.strip() for g in (request.args.get("genres") or "").split(",") if g.strip()]
    try: limit = max(5, min(60, int(request.args.get("limit", 40))))
    except ValueError: limit = 40
    items = _chan_movies(get_cache()._conn(), kind, value, genres_list, limit)
    items, _ = _chan_skip_unreadable(items)
    return jsonify({"queue": items, "count": len(items)})


@app.route("/api/channel/now")
def api_channel_now():
    """CANAL TV « comme une vraie chaîne » : le programme tourne en CONTINU sur l'horloge.
    Ordre DÉTERMINISTE par canal + position calculée depuis l'heure → tu rejoins le film
    EN COURS à sa position actuelle (même si tu pars, ça a avancé quand tu reviens)."""
    kind = request.args.get("kind", "all")
    value = (request.args.get("value") or "").strip()
    genres_list = [g.strip() for g in (request.args.get("genres") or "").split(",") if g.strip()]
    films = _chan_schedule(get_cache()._conn(), kind, value, genres_list)
    if not films:
        return jsonify({"queue": [], "offset": 0, "count": 0})
    idx, pos = _chan_position(films)
    if kind == "saga":
        ordered = films[idx:] + films * 4          # boucle la saga depuis le début (à l'infini)
    else:
        rot = films[idx:] + films[:idx]            # commence par le film EN COURS
        ordered = rot * (80 // max(1, len(rot)) + 1)   # boucle pour ne pas s'arrêter
    # Dernier filet (EP-11) : un film illisible en tête de file est retiré (le suivant
    # démarre alors à 0) au lieu d'arrêter la chaîne sur « Lecture impossible ».
    ordered, pos = _chan_skip_unreadable(ordered[:120], pos)
    return jsonify({"queue": ordered[:80], "offset": pos, "count": len(films)})


# ══════════════════════════════════════════════════════════════════════════════
#  GUIDE TV RÉTRO (EPG) — une vraie grille de programmes (Groupe C)
#  Grille horaire déterministe pour ~7 chaînes thématiques, calée sur l'horloge :
#  chaque chaîne réutilise _chan_schedule (ordre stable) + _chan_position (ce qui
#  passe MAINTENANT), et on déroule la timeline en avant/arrière. Tu « zappes » et
#  tu arrives EN COURS de programme, comme une vraie télé. Playback = /api/channel/now.
# ══════════════════════════════════════════════════════════════════════════════
def _guide_channels(conn):
    """TOUTES les chaînes (comme le Canal TV) : mélange + sagas + genres + décennies."""
    from collections import Counter
    gcount, gback = Counter(), {}
    dcount = {d: 0 for d, _ in _DECADES}
    dback = {}
    for r in conn.execute("SELECT genres, backdrop_path, year FROM movies WHERE file_path!='' "
                          "AND file_path IS NOT NULL AND poster_path!='' AND tmdb_id!=0"):
        try:
            gs = json.loads(r["genres"] or "[]")
        except Exception:
            gs = []
        bd = r["backdrop_path"] or ""
        for g in gs:
            gcount[g] += 1
            if bd and g not in gback:
                gback[g] = bd
        y = r["year"] or 0
        for d, _lab in _DECADES:
            if d <= y < d + 10:
                dcount[d] += 1
                if bd and d not in dback:
                    dback[d] = bd
                break
    chans = [{"id": "all", "label": "Mélange total", "kind": "all", "value": "",
              "emoji": "📺", "backdrop_path": next(iter(gback.values()), "")}]
    # Chaînes SAGA (dans l'ordre, ≥6 films)
    try:
        for saga in _saga_index():
            sf = _chan_schedule(conn, "saga", saga, [])
            if len(sf) >= 6:
                chans.append({"id": f"saga:{saga}", "label": saga, "kind": "saga", "value": saga,
                              "emoji": "🍿", "backdrop_path": sf[0].get("backdrop_path", "")})
    except Exception:
        pass
    # Tous les GENRES (≥8), les plus fournis d'abord
    for g, c in sorted(gcount.items(), key=lambda x: -x[1]):
        if c >= 8:
            chans.append({"id": f"genre:{g}", "label": g, "kind": "genre", "value": g,
                          "emoji": _GENRE_EMOJI.get(g, "🎬"), "backdrop_path": gback.get(g, "")})
    # Toutes les DÉCENNIES (≥8)
    for d, lab in _DECADES:
        if dcount[d] >= 8:
            chans.append({"id": f"decade:{d}", "label": lab, "kind": "decade", "value": str(d),
                          "emoji": "🕰️", "backdrop_path": dback.get(d, "")})
    return chans

def _guide_programs(films, back, fwd):
    """Programmes d'une chaîne sur [now-back, now+fwd] avec heures absolues (epoch)."""
    if not films:
        return []
    durs = [int((f.get("runtime") or 90) * 60) for f in films]
    n = len(films)
    idx, pos = _chan_position(films)
    now = int(time.time())
    cur_start = now - pos
    progs = []
    # courant + suivants
    i, start = idx, cur_start
    while start < now + fwd and len(progs) < 60:
        progs.append((start, start + durs[i], films[i]))
        start += durs[i]; i = (i + 1) % n
    # précédents (insérés devant)
    i, end = (idx - 1) % n, cur_start
    while end > now - back and len(progs) < 90:
        progs.insert(0, (end - durs[i], end, films[i]))
        end -= durs[i]; i = (i - 1) % n
    out = []
    for s, e, f in progs:
        out.append({"title": f.get("title", ""), "poster_path": f.get("poster_path", ""),
                    "backdrop_path": f.get("backdrop_path", ""), "start": s, "end": e,
                    "runtime": f.get("runtime", 0), "file_path": f.get("file_path", ""),
                    "tmdb_id": f.get("tmdb_id", 0), "year": f.get("year", 0),
                    "overview": (f.get("overview") or "")[:300],
                    "vote_average": round(float(f.get("vote_average") or 0), 1),
                    "is_now": s <= now < e, "offset": (now - s) if s <= now < e else 0})
    return out

@app.route("/api/tv-guide")
def api_tv_guide():
    """Grille EPG : chaînes thématiques × programmes horaires (calés sur l'horloge)."""
    try:
        back = max(0, min(7200, int(request.args.get("back", 1800))))
    except ValueError:
        back = 1800
    try:
        fwd = max(3600, min(21600, int(request.args.get("fwd", 10800))))
    except ValueError:
        fwd = 10800
    conn = get_cache()._conn()
    out = []
    for ch in _guide_channels(conn):
        try:
            films = _chan_schedule(conn, ch["kind"], ch["value"], [])
            if not films:
                continue
            ch = dict(ch)
            ch["programs"] = _guide_programs(films, back, fwd)
            if ch["programs"]:
                out.append(ch)
        except Exception:
            pass
    return jsonify({"now": int(time.time()), "channels": out})


# ──────────────────────────────────────────────────────────────────────────────
#  RÉALISATEURS SIMILAIRES — cosine sur vecteur genres+thèmes (par réalisateur)
# ──────────────────────────────────────────────────────────────────────────────
def _director_index(conn):
    """director(str) -> (Counter genres*2 + mots-clés*1, [films en biblio])."""
    from collections import Counter
    vecs, films = {}, {}
    for r in conn.execute(
        "SELECT director, genres, keywords_json, title, year, poster_path, backdrop_path, "
        "file_path, tmdb_id, vote_average, runtime, overview FROM movies "
        "WHERE director!='' AND director IS NOT NULL AND tmdb_id!=0 AND file_path!=''"):
        try: gs = json.loads(r["genres"] or "[]")
        except Exception: gs = []
        try: kw = json.loads(r["keywords_json"] or "[]")
        except Exception: kw = []
        for dname in [x.strip() for x in (r["director"] or "").split(",") if x.strip()]:
            v = vecs.setdefault(dname, Counter())
            for g in gs: v["g:" + str(g)] += 2
            for k in kw: v["k:" + str(k).lower()] += 1
            films.setdefault(dname, []).append(dict(r))
    return vecs, films

def _cosine(a, b):
    import math
    common = set(a) & set(b)
    if not common: return 0.0
    dot = sum(a[k] * b[k] for k in common)
    na = math.sqrt(sum(v * v for v in a.values())); nb = math.sqrt(sum(v * v for v in b.values()))
    return dot / (na * nb) if na and nb else 0.0

def _dir_film_pack(f):
    try: gs = json.loads(f.get("genres") or "[]")
    except Exception: gs = []
    return {"tmdb_id": f.get("tmdb_id") or 0, "title": f.get("title") or "", "year": f.get("year") or 0,
            "poster_path": f.get("poster_path") or "", "backdrop_path": f.get("backdrop_path") or "",
            "file_path": f.get("file_path") or "", "vote_average": f.get("vote_average") or 0.0,
            "runtime": f.get("runtime") or 0, "overview": f.get("overview") or "", "genres": gs}

@app.route("/api/director")
def api_director():
    """Films d'un réalisateur en biblio + bio/photo TMDB + 3 réalisateurs au style
    similaire (cosine sur vecteur genres+thèmes), découverte transversale."""
    name = (request.args.get("name") or "").strip()
    if not name:
        return abort(400)
    conn = get_cache()._conn()
    vecs, films = _director_index(conn)
    my = films.get(name, [])
    sims = []
    if name in vecs:
        target = vecs[name]
        for other, ov in vecs.items():
            if other == name or len(films.get(other, [])) < 2:
                continue
            s = _cosine(target, ov)
            if s > 0:
                sims.append((s, other))
        sims.sort(reverse=True)
    similar = []
    for s, other in sims[:3]:
        of = sorted(films.get(other, []), key=lambda x: (x.get("vote_average") or 0), reverse=True)
        shared = [g[2:] for g in sorted(set(vecs[name]) & set(vecs[other])) if g.startswith("g:")][:3]
        similar.append({"name": other, "score": round(s, 3), "film_count": len(of),
                        "shared": shared, "films": [_dir_film_pack(f) for f in of[:8]]})
    bio, photo = "", ""
    try:
        tmdb = get_tmdb()
        hit = tmdb.search_person(name)
        if hit:
            p = tmdb.get_person_details(hit["id"])
            bio = p.get("biography", "") or ""
            photo = p.get("profile_path", "") or ""
    except Exception:
        pass
    my.sort(key=lambda x: (x.get("year") or 0), reverse=True)
    return jsonify({"name": name, "biography": bio, "profile_path": photo, "film_count": len(my),
                    "films": [_dir_film_pack(f) for f in my], "similar": similar})


# ── Créateurs de séries (équivalent « réalisé par » des films) ───────────────
def _ensure_creators_col(conn):
    try:
        cols = [r[1] for r in conn.execute("PRAGMA table_info(tv_shows)")]
        if "creators_json" not in cols:
            conn.execute("ALTER TABLE tv_shows ADD COLUMN creators_json TEXT")
            conn.commit()
    except Exception:
        pass

def _series_creators(tmdb_id, conn, fetch=True):
    """Créateur(s)/showrunner(s) d'une série (TMDB created_by), CACHÉ dans creators_json
    (peuplé au fil de la navigation + par un prefetch d'arrière-plan)."""
    if not tmdb_id:
        return []
    _ensure_creators_col(conn)
    row = conn.execute("SELECT creators_json FROM tv_shows WHERE tmdb_id=? AND creators_json IS NOT NULL LIMIT 1",
                       (tmdb_id,)).fetchone()
    if row and row[0] is not None:
        try:
            return json.loads(row[0])
        except Exception:
            pass
    if not fetch:
        return []
    creators = []
    try:
        det = get_tmdb().get_tv_details(tmdb_id) or {}
        for c in (det.get("created_by") or [])[:4]:
            nm = (c.get("name") or "").strip()
            if nm:
                creators.append({"name": nm, "profile_path": c.get("profile_path") or ""})
    except Exception:
        pass
    try:   # mémorise (même '[]' → on ne refetch pas une série sans créateur listé)
        conn.execute("UPDATE tv_shows SET creators_json=? WHERE tmdb_id=?", (json.dumps(creators), tmdb_id))
        conn.commit()
    except Exception:
        pass
    return creators

def _series_creator_index(conn):
    """creator(str) -> (Counter genres*2, [séries en biblio]) — vecteur de style pour le cosine."""
    from collections import Counter
    _ensure_creators_col(conn)
    vecs, shows = {}, {}
    try:
        rows = conn.execute(
            "SELECT name, show_key, tmdb_id, poster_path, backdrop_path, genres, vote_average, "
            "overview, first_air_date, creators_json FROM tv_shows "
            "WHERE tmdb_id!=0 AND creators_json IS NOT NULL AND creators_json!='[]'")
    except Exception:
        return vecs, shows
    for r in rows:
        try: cr = json.loads(r["creators_json"] or "[]")
        except Exception: cr = []
        try: gs = json.loads(r["genres"] or "[]")
        except Exception: gs = []
        for c in cr:
            nm = ((c.get("name") if isinstance(c, dict) else str(c)) or "").strip()
            if not nm:
                continue
            v = vecs.setdefault(nm, Counter())
            for g in gs:
                v["g:" + str(g)] += 2
            shows.setdefault(nm, []).append(dict(r))
    return vecs, shows

def _creator_show_pack(s):
    try: gs = json.loads(s.get("genres") or "[]")
    except Exception: gs = []
    return {"show_key": s.get("show_key") or "", "tmdb_id": s.get("tmdb_id") or 0,
            "name": s.get("name") or "", "year": (s.get("first_air_date") or "")[:4],
            "poster_path": s.get("poster_path") or "", "backdrop_path": s.get("backdrop_path") or "",
            "vote_average": s.get("vote_average") or 0.0, "overview": s.get("overview") or "", "genres": gs}

def _dedup_shows(lst):
    seen, out = set(), []
    for s in sorted(lst, key=lambda x: (x.get("vote_average") or 0), reverse=True):
        t = s.get("tmdb_id") or 0
        if t and t in seen:
            continue
        if t:
            seen.add(t)
        out.append(s)
    return out

@app.route("/api/series-creator")
def api_series_creator():
    """Séries d'un créateur en biblio + bio/photo TMDB + 3 créateurs au style similaire
    (cosine sur genres). Équivalent séries de /api/director."""
    name = (request.args.get("name") or "").strip()
    if not name:
        return abort(400)
    conn = get_cache()._conn()
    vecs, shows = _series_creator_index(conn)
    mine = _dedup_shows(shows.get(name, []))
    sims = []
    if name in vecs:
        target = vecs[name]
        for other, ov in vecs.items():
            if other == name or len(shows.get(other, [])) < 1:
                continue
            s = _cosine(target, ov)
            if s > 0:
                sims.append((s, other))
        sims.sort(reverse=True)
    similar = []
    for s, other in sims[:3]:
        olist = _dedup_shows(shows.get(other, []))
        shared = [g[2:] for g in sorted(set(vecs[name]) & set(vecs[other])) if g.startswith("g:")][:3]
        similar.append({"name": other, "score": round(s, 3), "series_count": len(olist),
                        "shared": shared, "series": [_creator_show_pack(x) for x in olist[:8]]})
    bio, photo = "", ""
    try:
        tmdb = get_tmdb()
        hit = tmdb.search_person(name)
        if hit:
            p = tmdb.get_person_details(hit["id"])
            bio = p.get("biography", "") or ""
            photo = p.get("profile_path", "") or ""
    except Exception:
        pass
    mine.sort(key=lambda x: (x.get("first_air_date") or ""), reverse=True)
    return jsonify({"name": name, "biography": bio, "profile_path": photo, "series_count": len(mine),
                    "series": [_creator_show_pack(x) for x in mine], "similar": similar})

def _ensure_media_meta_cols(conn) -> None:
    """Colonnes de métadonnées vidéo (idempotent) : hauteur et codec réels."""
    for table in ("movies", "episodes"):
        for col, decl in (("video_height", "INTEGER DEFAULT 0"), ("video_codec", "TEXT DEFAULT ''")):
            try:
                conn.execute(f"ALTER TABLE {table} ADD COLUMN {col} {decl}")
            except Exception:
                pass       # déjà présente
    try:
        conn.commit()
    except Exception:
        pass


def _prefetch_media_quality():
    """Mesure la VRAIE définition des fichiers (ffprobe) et la range en base, pour que
    les badges 4K / 1080p / 720p disent la vérité au lieu de faire confiance au nom de
    fichier. Tourne en fond, doucement (le NAS et le GPU servent aussi à lire des films)
    et une seule fois par fichier : au prochain démarrage il ne reste que les nouveautés."""
    try:
        conn = get_cache()._conn()
        _ensure_media_meta_cols(conn)
        done = 0
        for table in ("movies", "episodes"):
            try:
                rows = conn.execute(
                    f"SELECT file_path FROM {table} "
                    f"WHERE COALESCE(video_height,0)=0 AND COALESCE(missing,0)=0 "
                    f"AND file_path IS NOT NULL AND file_path!=''"
                ).fetchall()
            except Exception:
                continue
            for r in rows:
                while _background_should_yield():
                    time.sleep(1)
                fp = r[0]
                try:
                    if not Path(fp).exists():
                        continue
                    info = _probe_video_info(Path(fp))
                    h = int(info.get("height") or 0)
                    if h <= 0:
                        continue
                    conn.execute(f"UPDATE {table} SET video_height=?, video_codec=? WHERE file_path=?",
                                 (h, (info.get("codec") or "")[:16], fp))
                    conn.commit()
                    done += 1
                    if done % 100 == 0:
                        print(f"[qualité] {done} fichiers mesurés…", flush=True)
                except Exception:
                    continue
                time.sleep(0.12)     # on laisse respirer le NAS
        if done:
            print(f"[qualité] {done} fichiers mesurés — badges de définition à jour.", flush=True)
    except Exception as exc:
        print(f"[qualité] mesure: {exc}", flush=True)


def _prefetch_creators():
    """Peuple creators_json pour toutes les séries (arrière-plan, throttle léger) afin que
    « Créé par » + créateurs similaires fonctionnent sans attendre la navigation."""
    try:
        conn = get_cache()._conn()
        _ensure_creators_col(conn)
        ids = [r[0] for r in conn.execute(
            "SELECT DISTINCT tmdb_id FROM tv_shows WHERE tmdb_id!=0 AND creators_json IS NULL").fetchall()]
        for tid in ids:
            _series_creators(tid, conn, fetch=True)
            time.sleep(0.04)
        if ids:
            print(f"[creators] {len(ids)} séries enrichies")
    except Exception as exc:
        print(f"[creators] prefetch: {exc}")


@app.route("/api/quality-tracks")
def api_quality_tracks():
    """Return available quality tiers for a video file based on its resolution."""
    path = request.args.get("path", "")
    if not path:
        return jsonify([])
    fp = Path(path)
    if not media_storage.exists(fp):
        return jsonify([])

    info   = _probe_video_info(fp)
    width  = info["width"]
    height = info["height"]

    if width >= 3840 or height >= 2160:
        native_label = "4K Original"
    elif width >= 1920 or height >= 1080:
        native_label = "1080p Original"
    elif width >= 1280 or height >= 720:
        native_label = "720p Original"
    else:
        native_label = f"Original ({height}p)" if height else "Original"

    probe = _probe_all(fp)
    duration = float(probe.get("duration") or 0)
    source_gb_hour = None
    if duration > 0:
        try:
            source_gb_hour = round(media_storage.stat(fp).st_size / duration * 3600 / 1e9, 2)
        except (OSError, media_storage.Unavailable):
            pass
    tracks = [{
        "id": "native", "label": native_label, "width": width, "height": height,
        "native": True, "source_gb_hour": source_gb_hour,
    }]

    if width >= 3840 or height >= 2160:
        tracks += [
            {"id": "1080p", "label": "1080p", "width": 1920, "height": 1080},
            {"id": "720p",  "label": "720p",  "width": 1280, "height": 720},
            {"id": "480p",  "label": "480p",  "width": 854,  "height": 480},
        ]
    elif width >= 1920 or height >= 1080:
        tracks += [
            {"id": "720p",  "label": "720p",  "width": 1280, "height": 720},
            {"id": "480p",  "label": "480p",  "width": 854,  "height": 480},
        ]
    elif width >= 1280 or height >= 720:
        tracks.append({"id": "480p", "label": "480p", "width": 854, "height": 480})

    for track in tracks:
        if not track.get("native"):
            # Budget haut approximatif, y compris audio et conteneur, en Go décimaux.
            track["budget_gb_hour"] = round((_video_bitrate(track["height"], "h264") + 1) * 0.45, 1)
    return jsonify(tracks)


_readable_cache: dict = {}        # chemin → (instant, lisible ?)
_READABLE_TTL = 60.0


def _is_readable(fp: Path, log: bool = True) -> bool:
    """Les DONNÉES du fichier sont-elles réellement lisibles ?

    `exists()` et `getsize()` ne suffisent pas : sur un disque défaillant, les
    métadonnées répondent encore (listing, taille, petits fichiers résidents dans
    la MFT) alors que la moindre lecture de données casse avec EINVAL
    « Invalid argument ». Vécu : le partage \\\\…\\Films entier listait
    parfaitement mais aucun film ne se lisait — ffmpeg sortait un flux vide et le
    lecteur accusait le « format ».
    Résultat mis en cache 60 s : on ne veut pas un aller-retour SMB par requête.
    `log=False` : vérification silencieuse (chaînes TV, sonde /api/stream/check).
    """
    key = str(fp)
    now = time.time()
    hit = _readable_cache.get(key)
    if hit and now - hit[0] < _READABLE_TTL:
        return hit[1]
    ok = True
    try:
        media_storage.readable(fp)
    except media_storage.Unavailable:
        raise
    except OSError as exc:
        ok = False
        if log:
            _log_ascii(f"[stream] 502 - FICHIER ILLISIBLE ({exc.__class__.__name__}: {exc}) : {fp}")
    if len(_readable_cache) > 8192:
        _readable_cache.clear()
    _readable_cache[key] = (now, ok)
    # Les chaînes TV évitent ensuite ce film (EP-11) ; lisible de nouveau → réhabilité.
    try:
        if ok:
            _chan_bad_paths.pop(key.lower(), None)
        else:
            _chan_bad_paths[key.lower()] = now
    except Exception:
        pass
    return ok


_UNREADABLE_MSG = ("Le serveur n'arrive pas à LIRE ce fichier. Il est bien listé sur le "
                   "partage, mais ses données sont inaccessibles (disque défaillant, "
                   "plein, ou déconnecté).")
_MISSING_MSG = ("Fichier introuvable : le partage réseau n'est pas monté, ou le fichier "
                "a été déplacé ou renommé.")


def _parse_audio_arg():
    raw = request.args.get("audio", None)
    return int(raw) if raw is not None and raw.isdigit() else None


def _effective_quality(fp: Path, quality: str) -> str:
    """PLAY-15 — JAMAIS d'agrandissement : un palier (1080p/720p/480p) qui n'est pas
    plus petit que la source équivaut à « native ». Sinon « 1080p » sur un fichier 720p
    passait par scale=1920:1080 (force_original_aspect_ratio=decrease AGRANDIT quand la
    source est plus petite) : ré-encodage inutile, image plus floue, lecture directe
    perdue. Définition inconnue → on garde le palier demandé (prudence)."""
    dims = _QUALITY_MAP.get(quality)
    if not dims:
        return quality
    try:
        vi = _probe_video_info(fp)
    except Exception:
        return quality
    w, h = int(vi.get("width") or 0), int(vi.get("height") or 0)
    if h <= 0:
        return quality
    if h <= dims[1] and (w <= 0 or w <= dims[0]):
        return "native"
    return quality


@app.route("/api/stream")
def api_stream():
    """
    Lecture d'une vidéo (GET, ou HEAD pour connaître la décision sans rien lancer).
    - .mp4/.webm garanti lisible → servi BRUT (byte-range) ;
    - sinon → ffmpeg en fMP4 (copie ou ré-encodage).
    En-têtes (contrat C3) : X-Stream-Mode (direct|remux|transcode) et X-Stream-Start
    (instant RÉEL du média où commence le flux renvoyé).
    """
    encoded = request.args.get("path", "")
    if not encoded:
        return abort(400)
    fp = Path(encoded)
    if not media_storage.exists(fp):
        _log_ascii(f"[stream] 404 - FICHIER INACCESSIBLE (partage reseau non monte ?) : {encoded}")
        return abort(404)
    if request.method != "HEAD":
        _ensure_thumb_grid(fp)            # vignettes du survol de la barre, prêtes pendant la lecture
    if not _is_readable(fp):
        # 502 = le fichier est bien là, mais le SERVEUR n'arrive pas à lire ses
        # données. Surtout ne pas laisser passer : ffmpeg produirait un flux vide
        # et /api/stream renverrait 200 avec un corps VIDE → le navigateur dirait
        # « format non lisible », ce qui accuse à tort le format du fichier.
        return Response(_UNREADABLE_MSG, status=502, mimetype="text/plain; charset=utf-8")

    audio_idx = _parse_audio_arg()
    # Palier ≥ source = qualité native (PLAY-15 : jamais d'agrandissement).
    quality   = _effective_quality(fp, request.args.get("quality", "native"))

    # On ne sert BRUT (rapide, byte-range) que si le .mp4/.webm est GARANTI lisible
    # (vidéo h264 8-bit 4:2:0 ET audio AAC-LC/MP3 stéréo). Sinon → ffmpeg (transcode).
    if request.args.get("compat") != "1" and _direct_ok(fp, audio_idx, quality,
                                                        hevc_client=_client_hevc_ok(), av1_client=_client_av1_ok()):
        return _stream_direct(fp)
    return _stream_ffmpeg(fp, audio_idx=audio_idx, quality=quality)


# ── /api/stream/check : sonde LÉGÈRE, sans ffmpeg (contrat C2 — PLAY-03) ─────────
# Les diagnostics d'erreur des lecteurs faisaient un GET /api/stream avec « Range:
# bytes=0-1 » : pour un mkv, ça lançait un transcodage COMPLET (l'APK accumulait le
# film entier en RAM). Cette route répond en JSON à partir des caches (lecture d'1
# octet, ffprobe mémorisé) et ne lance JAMAIS ffmpeg. Résultat gardé 60 s.
# Paramètres optionnels = ceux de /api/stream (audio, quality, compat, exact, hevc,
# av1, t) : `mode`/`start` décrivent alors EXACTEMENT ce que /api/stream renverrait.
_check_cache: dict = {}
_CHECK_TTL = 60.0
_ffmpeg_ok_cache = None


def _ffmpeg_available() -> bool:
    global _ffmpeg_ok_cache
    if _ffmpeg_ok_cache is None:
        import shutil as _shutil
        _ffmpeg_ok_cache = bool(_shutil.which("ffmpeg"))
    return _ffmpeg_ok_cache


@app.route("/api/stream/check")
def api_stream_check():
    raw = (request.args.get("path") or "").strip()
    if not raw:
        return jsonify({"ok": False, "status": "missing", "direct": False, "http": 400,
                        "reason": "Aucun fichier demandé."}), 400
    # (La garde d'entrée C1 a déjà filtré ; défense en profondeur, même verdict.)
    if _allowed_media_path(raw, "video") is None:
        return jsonify({"ok": False, "status": "forbidden", "direct": False, "http": 403,
                        "reason": "Chemin non autorisé."}), 403
    audio_idx = _parse_audio_arg()
    quality = request.args.get("quality", "native")
    o = _stream_request_opts(audio_idx, quality)
    preferred_audio = _audio_pref_lang() if audio_idx is None else ""
    ck = (_movie_presence_version, raw, audio_idx, preferred_audio, quality,
          o["compat"], o["exact"], o.get("copy_only", False), o["hevc_client"],
          o["av1_client"], o["lan"], round(o["t"], 1))
    now = time.time()
    hit = _check_cache.get(ck)
    if hit and now - hit[0] < _CHECK_TTL:
        previous = hit[1]
        return jsonify(previous), 422 if previous["status"] in {"copy_unavailable", "quality_unavailable"} else 200
    fp = Path(raw)
    ext = fp.suffix.lower().lstrip(".")
    res = {"ok": False, "status": "ok", "direct": False, "mode": "", "start": 0.0,
           "container": ext, "vcodec": "", "acodec": "", "audio": None, "duration": 0.0,
           "width": 0, "height": 0, "hdr": False, "reason": "", "http": 200, "lan": o["lan"]}
    if not media_storage.exists(fp):
        res.update(status="missing", http=404, storage_failure=True, reason=_MISSING_MSG)
    elif not _is_readable(fp, log=False):
        res.update(status="unreadable", http=502, storage_failure=True, reason=_UNREADABLE_MSG)
    else:
        p = _probe_all(fp)
        if not p["ok"] and p.get("error",{}).get("code")=="invalid_container":
            res.update(status="invalid_media",http=422,reason=p["error"]["message"])
            _check_cache[ck]=(now,res)
            return jsonify(res)
        v = p["video"]
        a_idx = _pick_audio_idx(fp, audio_idx)
        a = p["audio"][a_idx] if (a_idx is not None and a_idx < len(p["audio"])) else {}
        source_hdr = "dolby_vision" if v.get("dv_profile") or v.get("dolby_vision") else (v["hdr"] or ("sdr" if v["codec"] else None))
        res.update(vcodec=v["codec"], acodec=a.get("codec", ""), audio=a_idx,
                   duration=round(p["duration"], 3), width=v["width"], height=v["height"],
                   hdr=bool(v["hdr"]), source_hdr=source_hdr, frame_rate=v["frame_rate"])
        # Même normalisation que /api/stream (PLAY-15) : la sonde décrit le VRAI flux.
        quality = _effective_quality(fp, quality)
        o["quality"] = quality
        if not o["compat"] and _direct_ok(fp, audio_idx, quality,
                                           hevc_client=o["hevc_client"], av1_client=o["av1_client"]):
            res.update(ok=True, direct=True, mode="direct", start=0.0,
                       output_height=v["height"], output_hdr=source_hdr, quality_preserved=True,
                       reason="Lecture directe (fichier lu tel quel).")
        elif not _ffmpeg_available():
            res.update(status="unreadable", http=503,
                       reason="ffmpeg est introuvable sur le serveur : ce fichier doit être converti pour être lu.")
        else:
            plan = _stream_plan(fp, o, need_start=o["t"] > 0)
            reason = "Remux sans ré-encodage."
            if plan["mode"] == "transcode":
                reason = "Conversion à la volée (" + plan["vid_enc"] + ")."
            elif plan["aud"] == "aac":
                reason = "Vidéo d’origine, piste audio convertie en AAC."
            output_hdr = source_hdr if plan["vid_enc"] == "copy" else None
            if plan["tonemap"] or source_hdr == "sdr":
                output_hdr = "sdr"
            res.update(ok=True, mode=plan["mode"], start=round(plan["start"], 3),
                       output_height=plan["out_h"], quality_preserved=plan["quality_preserved"],
                       output_hdr=output_hdr,
                       reason=reason)
            if o.get("copy_only") and plan["vid_enc"] != "copy":
                res.update(ok=False, status="copy_unavailable", http=422,
                           reason="La vidéo ne peut pas être servie sans ré-encodage.")
            elif quality == "original" and not plan["quality_preserved"]:
                res.update(ok=False, status="quality_unavailable", http=422,
                           reason="La résolution originale ne peut pas être conservée dans ce mode.")
        if not p["ok"]:
            res["reason"] += " Analyse ffprobe indisponible pour l'instant : lecture tentée quand même."
    if len(_check_cache) > 2048:
        _check_cache.clear()
    _check_cache[ck] = (now, res)
    return jsonify(res), 422 if res["http"] == 422 and res["status"] in {"copy_unavailable", "quality_unavailable"} else 200


# ── HLS façon Plex : playlist VOD + segments transcodés À LA DEMANDE (seek/pause NATIFS) ──────
# Un segment = un transcode ffmpeg INDÉPENDANT (stateless) → pas de session longue à gérer, un
# seek relance juste le(s) bon(s) segment(s). Le lecteur (ExoPlayer) seeke/met en pause NATIVEMENT.
_HLS_SEG = 6.0                                    # durée d'un segment (secondes)
_HLS_SEM = threading.Semaphore(4)                 # sessions ffmpeg NVENC simultanées max (RTX)
_HLS_DIR = _configured_hls_dir(BASE)
# Version des segments en cache (cache-08) : à INCRÉMENTER à chaque changement de
# _hls_seg_cmd / _nvenc_args / plafonds. La version entre dans chaque clé : un ancien
# profil n'est jamais resservi, puis son fichier expire par le nettoyage normal.
_HLS_VER = 6


def _probe_duration(fp: Path) -> float:
    """Durée en secondes (0 = inconnue) — sonde unique, jamais d'échec gardé à vie."""
    return _probe_all(fp)["duration"]


def _hls_seg_cmd(fp: Path, i: int, audio_idx, quality: str,
                 hevc_ok: bool = False, lan: bool = False, force_sw: bool = False,
                 split_audio: bool = False, allow_tonemap: bool = True):
    """Commande ffmpeg pour UN segment mpegts indépendant.
    `split_audio` : l'audio n'est PAS encodé ici mais lu sur l'entrée standard (ADTS
    fabriqué par _hls_audio_plan, calé sur une grille continue — PLAY-18) ; sinon
    (repli, fichier sans audio ou sonde en échec) l'audio est encodé dans la commande.

    MÊME logique que le flux fMP4 (`_stream_ffmpeg`) : même plafond 4K, même codec de
    sortie, même barème de débit. Avant, les deux chemins divergeaient — le flux
    plafonnait à 24 Mb/s et le HLS n'avait AUCUN plafond — donc le même film n'avait ni
    le même rendu ni le même comportement réseau selon le chemin emprunté.

    `hevc_ok` / `lan` sont passés en paramètres (et pas relus dans `request`) parce que le
    préchargement des segments suivants tourne dans un thread, hors contexte de requête.
    `force_sw` : repli libx264 ≤1080p (NVENC saturé ou en échec)."""
    start = i * _HLS_SEG
    vinfo = _probe_video_info(fp)
    pix = vinfo.get("pix_fmt", "")
    hdr = vinfo.get("hdr") or ""
    scale_dims = _QUALITY_MAP.get(quality)
    sw, sh = vinfo.get("width", 0) or 0, vinfo.get("height", 0) or 0
    # PLAY-15 : jamais d'agrandissement — palier ≥ source = définition native.
    if scale_dims and 0 < sh <= scale_dims[1] and (sw <= 0 or sw <= scale_dims[0]):
        scale_dims = None
    hevc_ok = hevc_ok and not force_sw and bool(_hw_hevc_encoder())
    # Source 10 bits et encodeur incapable du HEVC Main 10 (ex. Radeon RX 500 : chaque
    # segment échouait en « aucun paquet ») → pas de HEVC : H.264 1080p, qui marche.
    if hevc_ok and "10" in pix and not _hw_hevc10_ok():
        hevc_ok = False
    allow_4k = hevc_ok and (quality == "original" or lan)
    if quality != "original" and scale_dims is None and (sw > 1920 or sh > 1080) and not allow_4k:
        scale_dims = _QUALITY_MAP["1080p"]
    # On RÉ-ENCODE TOUJOURS (jamais -c:v copy) : le stream-copy ne peut couper qu'aux
    # keyframes → segments de durée VARIABLE (13 s au lieu de 6) et bornes désalignées =
    # seek HLS cassé. Le ré-encodage NVENC démarre chaque segment par une IDR à i*6 s
    # EXACTEMENT → bornes nettes, seek/lecture continus.
    # Hauteur INCONNUE (sonde échouée, rien en base) = 0 : surtout pas « donc 1080p »,
    # c'est ce qui laissait une 4K partir en H.264 4K (cache-03) → plafond prudent.
    out_h = scale_dims[1] if scale_dims else sh
    venc = ""
    if hevc_ok and out_h > 1080:
        venc = _hw_hevc_encoder()          # >1080p → HEVC obligatoire (H.264 4K = image cassée)
    venc = venc or ("" if force_sw else _hw_video_encoder()) or "libx264"
    # Même règle d'or que le flux fMP4 : pas de HEVC en sortie → pas plus de 1080p
    # (H.264 4K = image cassée sur presque tout ; libx264 4K = saccades).
    cap_unknown = False
    if not venc.startswith("hevc"):
        if out_h > 1080:
            scale_dims = _QUALITY_MAP["1080p"]
            out_h = 1080
        elif out_h <= 0:
            cap_unknown, out_h = True, 1080
    # HDR → SDR (PLAY-16) : sortie H.264 8 bits d'une source HDR = couleurs délavées
    # sans tone-mapping. Chaîne GPU+CPU validée au démarrage (_tonemap_ok).
    tonemap = allow_tonemap and bool(hdr) and venc == "h264_nvenc" and _tonemap_ok()
    a_idx = _pick_audio_idx(fp, audio_idx)
    split = split_audio and a_idx is not None and _probe_all(fp)["ok"]
    # (-nostdin interdit quand l'audio arrive justement par l'entrée standard.)
    cmd = ["ffmpeg", "-hide_banner"] + ([] if split else ["-nostdin"]) + [
        "-nostats", "-loglevel", "error"]
    vf = _video_filter(scale_dims, cap_unknown, tonemap, sw, sh, fast=venc.endswith("_amf"))
    zero_copy = _amf_zero_copy(venc, vf, pix)
    if venc.endswith("_nvenc"):
        cmd += ["-hwaccel", "cuda"]
        if tonemap:
            cmd += ["-hwaccel_output_format", "cuda", "-filter_threads", str(_TONEMAP_THREADS)]
    elif zero_copy:
        # Décodage GPU AMD, trames laissées sur le GPU jusqu'à l'encodeur (aucun filtre).
        cmd += ["-hwaccel", "d3d11va", "-hwaccel_output_format", "d3d11"]
    # Sinon : décodage sur le CPU. Un segment de 6 s est un ffmpeg qui démarre pour très peu de travail :
    # le décodage GPU avec rapatriement des trames y est plus lent (mesures dans _amf_gpu_decode).
    if split:
        # Vidéo : [i*6, i*6+6) exactement (-t en option d'ENTRÉE : il ne rogne pas l'audio).
        # Audio : ADTS sur pipe:0, qui démarre `delta` (< 21 ms) après la borne du segment.
        _f0, _f1, delta = _hls_audio_grid(i)
        cmd += ["-ss", str(start), "-t", str(_HLS_SEG), "-i", str(fp),
                "-itsoffset", f"{delta:.6f}", "-f", "aac", "-i", "pipe:0",
                "-map", "0:V:0", "-map", "1:a:0"]
    else:
        cmd += ["-ss", str(start), "-i", str(fp), "-t", str(_HLS_SEG)]
        cmd += ["-map", "0:V:0"]
        if a_idx is not None:
            # Même piste par défaut que le flux fMP4 et l'analyse : 0:a:0 (PLAY-08).
            cmd += ["-map", f"0:a:{a_idx}?"]
    cmd += ["-sn", "-dn", "-map_chapters", "-1", "-c:v", venc]
    if vf:
        cmd += ["-vf", vf]
    if venc.startswith("hevc") and "10" in pix:
        # 10 bits conservés : repasser en 8 bits fabrique du banding (ciels, scènes sombres).
        # (zéro copie : pas de -pix_fmt, il forcerait un rapatriement des trames en RAM.)
        cmd += (["-profile:v", "main10"] if zero_copy else ["-pix_fmt", "p010le", "-profile:v", "main10"])
    elif not zero_copy:
        cmd += ["-pix_fmt", "yuv420p"]
    cmd += _color_args(vinfo, tonemap, venc.startswith("hevc") and "10" in pix)
    if venc.endswith("_nvenc"):
        cmd += _nvenc_args(venc, out_h)
    elif venc.endswith("_amf"):
        cmd += _amf_args(venc, out_h, src_mbps=_src_mbps(fp))
    else:
        cmd += ["-threads", "2", "-filter_threads", "2", "-preset", "veryfast",
                "-crf", "20", "-g", "48", "-keyint_min", "48"]
    if split:
        cmd += ["-c:a", "copy"]
    elif a_idx is not None:
        # Audio TOUJOURS AAC-LC stéréo → compat mpegts/ExoPlayer universelle.
        cmd += ["-c:a", "aac", "-ac", "2", "-b:a", "192k"]
    # -output_ts_offset = PTS ABSOLUS (segment i démarre à i*6 s) → segments contigus =
    # lecture/seek continus côté ExoPlayer. (⚠️ -copyts casse la sortie mpegts en pipe → 0 octet.)
    # Le premier DTS vidéo peut être négatif (images B). Décaler uniquement le
    # premier segment déplacerait aussi son audio par rapport au second.
    cmd += ["-avoid_negative_ts", "disabled", "-output_ts_offset", str(start),
            "-muxdelay", "0", "-f", "mpegts", "pipe:1"]
    return cmd


_hls_ver_checked = False


def _hls_prepare_cache():
    """Valide le dossier dédié, sans repli silencieux sur le disque du projet."""
    target = _ensure_hls_dir(BASE)
    if target != _HLS_DIR:
        raise RuntimeError("Emplacement du cache modifié : redémarrer le serveur.")
    return target


def _hls_housekeeping_once():
    """Entretien en fond : marque la version et purge uniquement les fichiers inactifs.

    La version fait déjà partie des clés. Aucun effacement massif au démarrage,
    notamment pendant la migration depuis l'ancien cache ou une lecture active.
    """
    global _hls_ver_checked
    if _hls_ver_checked:
        return
    _hls_ver_checked = True

    def _run():
        try:
            _hls_prepare_cache()
            marker = _HLS_DIR / ".ver"
            try:
                cur = marker.read_text(encoding="ascii").strip()
            except Exception:
                cur = ""
            if cur != str(_HLS_VER):
                temporary = marker.with_name(f".ver-{time.time_ns()}.tmp")
                with temporary.open("x", encoding="ascii") as stream:
                    stream.write(str(_HLS_VER))
                temporary.replace(marker)
            _hls_gc()
        except Exception as exc:
            _log_ascii(f"[hls] entretien du cache : {exc}")
    threading.Thread(target=_run, daemon=True).start()


@app.route("/api/hls")
def api_hls():
    """Playlist HLS VOD (media-playlist COMPLÈTE, durée connue) → seek/pause natifs côté lecteur."""
    return _hls_playlist(request.args.get("path", ""))


def _hls_playlist(encoded: str):
    """Corps de /api/hls, partagé avec /api/music/video/hls/<id> (clips que le navigateur
    ne lit pas tels quels). `audio` / `quality` / `hevc` / `tk` lus dans la requête."""
    import math
    fp = Path(encoded)
    if not encoded or not media_storage.exists(fp):
        return abort(404)
    if not _is_readable(fp):
        # Même verdict et même message que /api/stream (avant : 500 muet).
        return Response(_UNREADABLE_MSG, status=502, mimetype="text/plain; charset=utf-8")
    dur = _probe_duration(fp)
    if dur <= 0:
        # Fichier lisible mais durée pas encore connue (ffprobe en délai au réveil du
        # NAS) : RIEN n'est gardé en cache, le lecteur réessaie (ou passe sur /api/stream).
        return Response("Analyse du fichier en cours, réessayez dans quelques secondes.",
                        status=503, mimetype="text/plain; charset=utf-8",
                        headers={"Retry-After": "5"})
    try:
        _hls_prepare_cache()
    except Exception as exc:
        _log_ascii(f"[hls] cache vidéo indisponible : {exc}")
        return Response("Cache vidéo indisponible. Vérifiez le disque configuré.",
                        status=503, mimetype="text/plain; charset=utf-8",
                        headers={"Retry-After": "30"})
    _hls_housekeeping_once()
    audio = request.args.get("audio", "")
    if not audio.isdigit():            # aucune piste demandée : celle de la langue par défaut du compte, inscrite dans les segments
        _eff = _pick_audio_idx(fp, None)
        audio = "" if _eff is None else str(_eff)
    # PLAY-15 : palier ≥ source = « native », inscrit tel quel dans l'URL des segments
    # (même clé de cache HLS que la qualité d'origine : pas de doublon de segments).
    quality = _effective_quality(fp, request.args.get("quality", "native"))
    n = int(math.ceil(dur / _HLS_SEG))
    # On INSCRIT les capacités du client dans l'URL des segments. Sans ça, chaque segment
    # devait re-deviner (via User-Agent) si le lecteur sait lire du HEVC — donc si on a le
    # droit de servir de la vraie 4K. C'est le lecteur qui demande la playlist : c'est ici
    # qu'on connaît la réponse, et elle vaut pour toute la lecture.
    _hevc = _client_hevc_ok()
    # `v` : version des segments (cache-08) — les segments sont servis « max-age=86400 » :
    # sans elle, un lecteur ou un proxy garderait 24 h un segment d'un ancien profil.
    _qd = {"path": encoded, "audio": audio, "quality": quality, "hevc": "1" if _hevc else "0",
           "v": str(_HLS_VER)}
    # À DISTANCE, chaque segment doit s'authentifier (contrat C1) : on recopie dans ses
    # URL le jeton qui a servi à obtenir la playlist (ExoPlayer/hls.js/Cast ne posent
    # pas d'en-tête). Sur le LAN, rien à ajouter (permissif).
    _tk = _request_token() if _is_remote_request() else ""
    if _tk:
        _qd["tk"] = _tk
    from app.core.playback_reports import session_key
    session = session_key(request.args.get('cv_session'))
    if session:
        _qd['cv_session'] = session
    q = urllib.parse.urlencode(_qd)
    try:
        _vi = _probe_video_info(fp)
        print(f"[hls] {_client_ip()} "
              f"{'LAN' if _client_is_lan() else 'distant'} "
              f"hevc={'oui' if _hevc else 'NON'} q={quality} | "
              f"source {_vi.get('width')}x{_vi.get('height')} {_vi.get('codec')} | "
              f"UA={(request.headers.get('User-Agent') or '?')[:70]} | {fp.name[:50]}",
              flush=True)
    except Exception:
        pass
    lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-PLAYLIST-TYPE:VOD",
             f"#EXT-X-TARGETDURATION:{int(_HLS_SEG) + 1}", "#EXT-X-MEDIA-SEQUENCE:0"]
    for i in range(n):
        seg_dur = min(_HLS_SEG, dur - i * _HLS_SEG)
        lines.append(f"#EXTINF:{seg_dur:.3f},")
        lines.append(f"/api/hls/seg?{q}&i={i}")
    lines.append("#EXT-X-ENDLIST")
    try:
        # DÉMARRAGE : pendant que le lecteur analyse la playlist puis réclame le 1er segment, on
        # fabrique déjà les deux premiers (même clé de cache que les segments réclamés ensuite).
        # Un film repris au milieu ne profite pas de ces deux-là, mais ils restent en cache.
        _w_lan = _client_is_lan()
        _w_caps = ("h" if _hevc else "-") + ("l" if _w_lan else "-")
        _w_sig = _file_sig(fp)
        _w_aidx = int(audio) if audio.isdigit() else None

        _w_key = (str(fp), _w_sig, audio, quality, _w_caps)
        # Deux premiers segments, SAUF si une lecture précédente a laissé sa position
        # (reprise) : la fenêtre repartira de là, et se réoriente au 1er segment réclamé.
        _hls_set_target(_w_key, -1, 2, keep=True, viewer=_hls_viewer())
        _schedule_hls_prefetch(_w_key, lambda: _hls_prefetch_runner(
            _w_key, fp, _w_sig, audio, _w_aidx, quality, _hevc, _w_lan, _w_caps, n))
        _ensure_thumb_grid(fp)            # vignettes du survol de la barre, prêtes pendant la lecture
    except Exception:
        pass                              # le préchargement est un bonus : jamais d'erreur de playlist
    return Response("\n".join(lines) + "\n",
                    mimetype="application/vnd.apple.mpegurl",
                    headers={"Cache-Control": "no-cache"})

# PRÉCHARGEMENT : sans lui, chaque segment n'est transcodé QU'AU MOMENT où le lecteur le
# réclame — il attend donc la fin du transcodage à chaque fois. Sur un film 4K, ce délai
# frise la durée du segment : c'est ça, les mises en tampon à répétition. On fabrique donc
# les segments suivants d'avance, pendant que le précédent se joue.
_HLS_PREFETCH = 6                        # 36 s d'avance (avant : 3 = 18 s) ; l'encodeur AMD fait 2-4× le temps réel
_HLS_PRE_SEM  = threading.Semaphore(2)   # sessions NVENC réservées au préchargement
_hls_building: set = set()               # segments en cours de fabrication (anti-doublon)
_hls_build_lock = threading.Lock()
_hls_prefetch_slots = threading.BoundedSemaphore(2)
_hls_prefetch_keys = set()
_HLS_CACHE_MAX = 8 * 1024**3             # Budget souple ; les six heures recentes restent protegees.
_hls_gc_tick = 0
_hls_gc_lock = threading.Lock()


def _schedule_hls_prefetch(key, work):
    """Deux tâches maximum, sans file de threads en attente sur les disques/GPU."""
    with _hls_build_lock:
        if key in _hls_prefetch_keys or not _hls_prefetch_slots.acquire(blocking=False):
            return
        _hls_prefetch_keys.add(key)
    def run():
        try:
            work()
        except OSError:
            # Un préchargement optionnel indisponible ne doit pas produire une
            # exception de thread ; la requête de lecture garde son propre retry.
            pass
        finally:
            with _hls_build_lock:
                _hls_prefetch_keys.discard(key)
            _hls_prefetch_slots.release()
    try:
        threading.Thread(target=run, daemon=True, name="cv-hls-prefetch").start()
    except Exception:
        with _hls_build_lock:
            _hls_prefetch_keys.discard(key)
        _hls_prefetch_slots.release()
        raise


# Préchargement QUI SUIT la lecture (mesuré sur le serveur i7-7700 + RX 550) :
#  • un segment fabriqué seul : ~2,6 s ; fabriqué EN MÊME TEMPS que deux préchargements :
#    ~6,5 s, plus que ses 6 s de film → mise en tampon. Le préchargement cède donc la
#    place tant qu'un segment RÉCLAMÉ par un lecteur se fabrique ;
#  • après un saut, l'ancien préchargement continuait la fenêtre de l'ANCIENNE position
#    (la clé ne contient pas la position) et bloquait celui de la nouvelle. La fenêtre
#    suit maintenant le dernier segment réclamé.
# Fenêtre PAR SPECTATEUR : deux personnes sur le même fichier (même clé de flux) ne se
# volent plus la fenêtre — avant, celui qui réclamait en dernier réorientait tout le
# préchargement (et annulait celui de l'autre) ; à la reprise d'une pause, le premier
# n'avait plus rien d'avance et chaque segment se fabriquait à la demande.
_hls_prefetch_target: dict = {}          # clé de flux → {spectateur: (dernier segment réclamé, profondeur, instant)}
_HLS_VIEWER_TTL = 15 * 60                # une fenêtre sans demande depuis 15 min est oubliée
# Un fabricant séquentiel (le plus proche d'abord) : ~2,3× le temps réel sur ce serveur,
# assez pour rester devant la lecture, sans ralentir le segment réclamé après un saut.
try:
    _HLS_PREFETCH_WORKERS = max(1, int(os.environ.get("CV_HLS_PREFETCH_WORKERS", "1")))
except ValueError:
    _HLS_PREFETCH_WORKERS = 1
_hls_demand = 0                          # segments réclamés en cours de fabrication (tous flux)
_hls_demand_lock = threading.Lock()


class _HlsDemand:
    """Compte un segment réclamé en fabrication (le préchargement attend qu'il soit prêt)."""
    def __enter__(self):
        global _hls_demand
        with _hls_demand_lock:
            _hls_demand += 1
    def __exit__(self, *exc):
        global _hls_demand
        with _hls_demand_lock:
            _hls_demand -= 1
        return False


def _hls_viewer() -> str:
    """Spectateur d'un flux HLS : la session de lecture si le lecteur l'envoie (APK :
    cv_session dans l'adresse de la playlist, recopiée sur chaque segment), sinon son IP."""
    sess = (request.args.get("cv_session") or request.args.get("trace") or "").strip()
    return f"{_client_ip()}~{sess[:64]}" if sess else _client_ip()


def _hls_set_target(key, index: int, depth: int, keep: bool = False, viewer: str = "") -> None:
    now = time.monotonic()
    windows = _hls_prefetch_target.get(key)
    if windows is None:
        if len(_hls_prefetch_target) > 512:
            _hls_prefetch_target.clear()
        windows = _hls_prefetch_target[key] = {}
    if keep and viewer in windows:
        return
    for other, (_i, _d, seen) in list(windows.items()):
        if now - seen > _HLS_VIEWER_TTL:
            windows.pop(other, None)
    windows[viewer] = (index, depth, now)


def _hls_windows(key) -> list:
    """Fenêtres actives d'un flux, la plus récemment réclamée d'abord."""
    windows = _hls_prefetch_target.get(key) or {}
    return [(i, d) for i, d, _seen in sorted(list(windows.values()), key=lambda w: -w[2])]


def _hls_prefetch_runner(key, fp: Path, sig, audio_raw: str, audio_idx, quality: str,
                         hevc_ok: bool, lan: bool, caps: str, end_index: int) -> None:
    """Deux fabricants qui prennent toujours le segment manquant le plus proche du DERNIER
    segment réclamé (relu à chaque tour : un saut réoriente le travail tout de suite)."""
    lock = threading.Lock()
    claimed, failed, touched = set(), set(), set()

    def candidates():
        # Le segment manquant le plus proche de CHAQUE spectateur, à tour de rôle : la
        # fenêtre de l'un ne passe jamais entièrement devant celle de l'autre.
        ranges = [range(max(0, cur + 1), min(cur + 1 + depth, end_index)) for cur, depth in _hls_windows(key)]
        for step in range(max((len(r) for r in ranges), default=0)):
            for r in ranges:
                if step < len(r):
                    yield r[step]

    def next_job():
        with lock:
            for j in candidates():
                if j in claimed or j in failed:
                    continue
                nxt = _hls_seg_file(fp, sig, audio_raw, quality, caps, j)
                if _hls_cached(nxt):
                    if j not in touched:
                        touched.add(j)
                        _hls_touch(nxt)
                    continue
                with _hls_build_lock:
                    if nxt in _hls_building:
                        continue
                claimed.add(j)
                return j, nxt
            return None

    def stale(j):
        # Abandonné seulement si PLUS AUCUN spectateur n'en a besoin (saut de tout le monde).
        return not any(cur < j <= cur + depth for cur, depth in _hls_windows(key))

    def worker():
        while True:
            # La lecture passe avant : on n'ouvre pas un nouveau ffmpeg pendant qu'un
            # segment réclamé se fabrique (borné : un lecteur bloqué ne gèle rien).
            deadline = time.time() + 8.0
            while _hls_demand > 0 and time.time() < deadline:
                time.sleep(0.05)
            job = next_job()
            if job is None:
                return
            j, nxt = job
            try:
                data = _hls_build_seg(fp, j, audio_idx, quality, hevc_ok, lan, nxt, _HLS_PRE_SEM,
                                      prefetch=True, cancel=lambda: stale(j))
            finally:
                with lock:
                    claimed.discard(j)
            if stale(j):
                continue                 # arrêté après un saut : on repart de la nouvelle position
            if data == b"":
                with lock:
                    failed.add(j)        # place GPU refusée ou échec : la lecture le refera
                time.sleep(0.3)

    helpers = [threading.Thread(target=worker, daemon=True, name="cv-hls-prefetch2")
               for _ in range(_HLS_PREFETCH_WORKERS - 1)]
    for helper in helpers:
        helper.start()
    worker()
    for helper in helpers:
        helper.join(timeout=300)


def _hls_seg_file(fp: Path, sig, audio_raw: str, quality: str, caps: str, i: int) -> Path:
    """Chemin de cache d'un segment. `caps` (capacités du client) fait partie de la clé :
    sinon un appareil HEVC et un appareil H.264 se partageraient les mêmes segments — et
    l'un des deux n'y comprendrait rien. `sig` = (taille, mtime_ns) de la SOURCE et
    _HLS_VER (cache-08) : un fichier remplacé au même chemin, ou un changement de
    réglages d'encodage, ne ressert jamais d'anciens segments."""
    import hashlib
    size, mtime = sig if sig else (0, 0)
    key = hashlib.md5(f"{_HLS_VER}|{fp}|{size}|{mtime}|{audio_raw}|{quality}|{caps}|{i}"
                      .encode("utf-8")).hexdigest()
    return _HLS_DIR / f"{key}.ts"


def _ts_valid(data_or_size) -> bool:
    """Un segment MPEG-TS complet = multiple de 188 octets (paquets TS), ≥ 2 paquets.
    (Pas de seuil « 1 Ko » : le dernier segment d'un film peut être minuscule.)"""
    n = data_or_size if isinstance(data_or_size, int) else len(data_or_size or b"")
    return n >= 188 * 2 and n % 188 == 0


def _hls_cached(seg_file: Path) -> bool:
    """Segment présent ET intègre ; un segment tronqué (ancien cache) est supprimé."""
    try:
        size = seg_file.stat().st_size
    except OSError:
        return False
    if _ts_valid(size):
        return True
    try:
        seg_file.unlink()
    except OSError:
        pass
    return False


def _hls_touch(seg_file: Path) -> None:
    """Accès depuis le cache = date rafraîchie → la purge devient un vrai LRU (et non plus
    « le plus ancien fabriqué part, même s'il vient d'être relu »)."""
    try:
        os.utime(seg_file, None)
    except OSError:
        pass


# ── Audio HLS CONTINU entre segments (PLAY-18) ────────────────────────────────────
# Chaque segment était un ffmpeg indépendant qui ré-encodait SON audio : l'encodeur AAC
# repart à froid (amorce de 1024 échantillons ≈ 21 ms), et 6 s ne tombent pas sur une
# trame AAC (281,25 trames à 48 kHz) → dernière trame complétée de silence. Mesuré : un
# décodeur qui enchaîne les segments reçoit ~1 800 échantillons EN TROP par segment
# (≈ 37 ms : micro-coupure + dérive à chaque raccord).
# Correctif, sans session ffmpeg longue : une GRILLE de trames AAC fixe pour tout le film
# (trame f = échantillons [f*1024, (f+1)*1024) à 48 kHz). Le segment i porte exactement
# les trames [F(i), F(i+1)) — les segments se touchent sans trou ni chevauchement.
# L'audio est encodé avec 4 trames d'avance (pré-roulement), puis l'amorce et le
# pré-roulement sont retirés trame par trame (ADTS) : la 1re trame gardée est encodée
# avec un vrai passé, le décodeur enchaîne sans raccord audible.
_HLS_AR = 48000
_HLS_AFR = 1024
_HLS_PREROLL = 4


def _hls_audio_grid(i: int):
    """(1re trame, trame suivant la dernière, décalage de la 1re trame / borne vidéo)."""
    import math
    per = _HLS_SEG * _HLS_AR / _HLS_AFR
    f0 = int(math.ceil(i * per - 1e-9))
    f1 = int(math.ceil((i + 1) * per - 1e-9))
    return f0, f1, f0 * _HLS_AFR / _HLS_AR - i * _HLS_SEG


def _hls_audio_plan(fp: Path, i: int, a_idx: int):
    """Commande d'encodage AAC (ADTS) du segment i + nb de trames à sauter / garder."""
    f0, f1, _ = _hls_audio_grid(i)
    k = min(_HLS_PREROLL, f0)
    dur = (k + (f1 - f0) + 2) * _HLS_AFR / _HLS_AR
    # Un seek Matroska peut atterrir sur le bloc vidéo après les premiers paquets
    # audio, même avec -ss 0. Décoder un peu avant la coupe, puis couper sur
    # l'horloge audio. first_pts conserve aussi le silence initial d'une piste décalée.
    start_sample = (f0 - k) * _HLS_AFR
    seek_sample = max(0, start_sample - _HLS_AR)
    seek = ["-ss", f"{seek_sample / _HLS_AR:.6f}"] if seek_sample else []
    af = (f"aresample={_HLS_AR}:first_pts=0,"
          f"atrim=start_sample={start_sample - seek_sample},asetpts=PTS-STARTPTS")
    cmd = ["ffmpeg", "-hide_banner", "-nostdin", "-nostats", "-loglevel", "error",
           *seek, "-i", str(fp), "-map", f"0:a:{a_idx}",
           "-vn", "-sn", "-dn", "-af", af, "-t", f"{dur:.6f}",
           "-ac", "2", "-ar", str(_HLS_AR), "-c:a", "aac", "-b:a", "192k", "-f", "adts", "pipe:1"]
    # 1re trame émise = amorce de l'encodeur (1024 échantillons) → 1 + k trames à jeter.
    return cmd, 1 + k, f1 - f0


def _adts_frames(data: bytes) -> list:
    """Découpe un flux ADTS en trames (en-tête : synchro 0xFFF, longueur sur 13 bits)."""
    out, i, n = [], 0, len(data)
    while i + 7 <= n:
        if data[i] != 0xFF or (data[i + 1] & 0xF0) != 0xF0:
            i += 1
            continue
        ln = ((data[i + 3] & 0x03) << 11) | (data[i + 4] << 3) | (data[i + 5] >> 5)
        if ln < 7 or i + ln > n:
            break
        out.append(data[i:i + ln])
        i += ln
    return out


def _hls_run_split(vcmd: list, fp: Path, i: int, a_idx: int, cancel=None):
    """Segment « audio continu » : l'encodage audio (petit, rapide) tourne EN PARALLÈLE
    du démarrage de l'encodage vidéo, puis ses trames retenues sont poussées sur l'entrée
    standard du ffmpeg vidéo. → (octets valides ou b'', code retour, erreur)."""
    acmd, skip, keep = _hls_audio_plan(fp, i, a_idx)
    volume = media_storage._volume(fp)

    def _audio_frames():
        result = segment_process.run(acmd, timeout=30, volume=volume, max_output=4 * 1024 * 1024,
                                     cancel=cancel)
        frames = _adts_frames(result.stdout)[skip:skip + keep] if result.returncode == 0 else []
        if not frames:
            raise ValueError(result.stderr.decode('utf-8', 'replace')[-200:] or 'Aucune trame audio.')
        return b''.join(frames)

    try:
        result = segment_process.run(vcmd, input_factory=_audio_frames, timeout=45, volume=volume,
                                     cancel=cancel)
    except segment_process.Cancelled:
        raise
    except segment_process.InputFailure as error:
        return b'', None, str(error)
    return result.stdout, result.returncode, result.stderr.decode('utf-8', 'replace').strip()


def _hls_make_seg(fp: Path, i: int, audio_idx, quality: str, hevc_ok: bool, lan: bool,
                  force_sw: bool = False, allow_tonemap: bool = True, cancel=None):
    """Fabrique le segment i : audio continu (PLAY-18) si possible, sinon l'ancienne
    commande unique (audio encodé dans le segment). → (octets valides ou b'', rc)."""
    cmd = _hls_seg_cmd(fp, i, audio_idx, quality, hevc_ok, lan, force_sw,
                       split_audio=True, allow_tonemap=allow_tonemap)
    if "pipe:0" in cmd:
        data, rc, err = _hls_run_split(cmd, fp, i, _pick_audio_idx(fp, audio_idx), cancel=cancel)
        if rc == 0 and _ts_valid(data):
            return data, rc
        tail = err.splitlines()[-3:] if isinstance(err, str) else []
        _log_ascii(f"[hls] segment {i} audio continu en echec (rc={rc}) -> commande simple : "
                   f"{fp.name[:60]} | " + " / ".join(t.strip()[:200] for t in tail))
        cmd = _hls_seg_cmd(fp, i, audio_idx, quality, hevc_ok, lan, force_sw,
                           allow_tonemap=allow_tonemap)
    data, rc, _ = _hls_run_seg(cmd, fp, i, cancel=cancel)
    return data, rc


def _hls_run_seg(cmd: list, fp: Path, i: int, cancel=None):
    """Lance ffmpeg pour un segment → (octets VALIDES ou b'', code retour, fin de stderr)."""
    try:
        r = segment_process.run(cmd, timeout=45, volume=media_storage._volume(fp), cancel=cancel)
        data, rc, err = r.stdout or b"", r.returncode, (r.stderr or b"")
    except (segment_process.Unavailable, segment_process.Cancelled):
        raise
    except Exception as exc:
        data, rc, err = b"", None, str(exc).encode("utf-8", "replace")
    if rc == 0 and _ts_valid(data):
        return data, rc, ""
    tail = err.decode("utf-8", "replace").strip().splitlines()[-4:]
    _log_ascii(f"[hls] ECHEC segment {i} (rc={rc}, {len(data)} o) : {fp.name[:60]} | "
               + " / ".join(t.strip()[:200] for t in tail))
    return b"", rc, " / ".join(tail)


def _hls_build_seg(fp: Path, i: int, audio_idx, quality: str, hevc_ok: bool,
                   lan: bool, seg_file: Path, sem, prefetch: bool = False, cancel=None) -> bytes | None:
    """Écrit un segment valide en cache atomiquement. None signifie qu'un autre lecteur le fabrique.
    N'écrit JAMAIS un segment incomplet (ffmpeg en erreur, lecture SMB coupée) : il
    aurait été resservi indéfiniment au même endroit du film (cache-08)."""
    from contextlib import nullcontext
    with _hls_build_lock:
        if seg_file in _hls_building:
            return None
        if prefetch and not sem.acquire(blocking=False):
            return b""  # Un préchargement en attente ne réserve jamais le futur segment demandé.
        _hls_building.add(seg_file)
    try:
        cmd = _hls_seg_cmd(fp, i, audio_idx, quality, hevc_ok, lan)
        with (nullcontext() if prefetch else sem):
            if _hls_cached(seg_file):
                return seg_file.read_bytes()
            uses_nvenc = any(str(c).endswith(_HW_SUFFIXES) for c in cmd)
            hevc_out = "hevc_nvenc" in cmd or "hevc_amf" in cmd
            slot = False
            force_sw = False
            if uses_nvenc:
                # Budget NVENC GLOBAL (fMP4 + HLS + préchargement, PLAY-11). Le
                # préchargement ne prend jamais la dernière place : la lecture passe avant.
                reserve = min(2, max(0, _nvenc_budget.max - 1))
                slot = (_nvenc_budget.try_acquire(reserve=reserve) if prefetch
                        else _nvenc_budget.acquire(timeout=2.0))
                if not slot:
                    if prefetch or hevc_out:
                        return b""        # HEVC : pas de repli H.264 au milieu d'une session
                    force_sw = True
            tone_slot = False
            needs_tone = not force_sw and any(_TONEMAP_CORE in str(part) for part in cmd)
            if needs_tone:
                tone_slot = (_tonemap_budget.try_acquire(reserve=1) if prefetch
                             else _tonemap_budget.acquire(timeout=8.0))
                if not tone_slot:
                    if slot:
                        _nvenc_budget.release()
                    return b""  # Ne pas alterner HDR terne/SDR d'un segment à l'autre.
            sw_slot = False
            try:
                if force_sw or "libx264" in cmd:
                    sw_slot = (_software_budget.try_acquire(reserve=1) if prefetch
                               else _software_budget.acquire(timeout=.5))
                    if not sw_slot:
                        return b""
                try:
                    data, rc = _hls_make_seg(fp, i, audio_idx, quality, hevc_ok, lan, force_sw,
                                             allow_tonemap=not needs_tone or tone_slot, cancel=cancel)
                except segment_process.Cancelled:
                    return b""
            finally:
                if slot:
                    _nvenc_budget.release()
                if tone_slot:
                    _tonemap_budget.release()
                if sw_slot:
                    _software_budget.release()
            if not data and uses_nvenc and slot and not hevc_out and not prefetch:
                # NVENC refusé/en échec : UNE seconde chance en libx264 ≤1080p.
                if _software_budget.acquire(timeout=.5):
                    try:
                        data, rc = _hls_make_seg(fp, i, audio_idx, quality, hevc_ok, lan, True)
                    finally:
                        _software_budget.release()
        if data:
            try:
                tmp = seg_file.with_suffix(".part")
                tmp.write_bytes(data)
                tmp.replace(seg_file)     # atomique
            except Exception:
                pass
        return data
    finally:
        with _hls_build_lock:
            _hls_building.discard(seg_file)
        if prefetch:
            sem.release()


def _hls_wait_seg(seg_file: Path, timeout: float = 120.0) -> bytes:
    """Attend un segment déjà en cours de fabrication (par le préchargement) au lieu de
    relancer un transcodage en double — ou de rendre une erreur."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        if _hls_cached(seg_file):
            try:
                return seg_file.read_bytes()
            except Exception:
                return b""
        with _hls_build_lock:
            if seg_file not in _hls_building:
                break          # plus personne dessus : inutile d'attendre davantage
        time.sleep(0.2)
    return b""


def _hls_gc_report(dry: bool = False):
    """Meme garde-fous que la maintenance autonome, sans toucher une lecture active.

    Les segments recents/en construction/ouverts sont conserves meme au-dessus du
    budget. Un segment absent est regenere normalement par api_hls_seg.
    """
    if not _hls_gc_lock.acquire(blocking=False):
        return {"ok": False, "busy": True, "freed_mb": 0.0}
    try:
        from tools.cinevault_hls_cleanup import cleanup as _safe_hls_cleanup
        with _hls_build_lock:
            building = set(_hls_building)
        result = _safe_hls_cleanup(BASE, apply=not dry, max_bytes=_HLS_CACHE_MAX,
                                   excluded_paths=building)
        # Les noms des milliers de segments ne sont pas utiles au polling admin.
        return {key: value for key, value in result.items() if key not in ("candidates", "kept")}
    except Exception as exc:
        return {"ok": False, "error": str(exc), "freed_mb": 0.0}
    finally:
        _hls_gc_lock.release()


def _hls_gc():
    result = _hls_gc_report()
    if result.get("deleted"):
        print(f"[hls] cache inactif : -{result['freed_mb']:.1f} Mo ; "
              f"reste {result['remaining_bytes'] / 1024**3:.1f} Gio")
    elif not result.get("ok") and not result.get("busy"):
        print(f"[hls] entretien refuse : {result.get('error')}")


@app.route("/api/hls/seg")
def api_hls_seg():
    """Un segment mpegts, transcodé à la demande puis mis en cache disque."""
    import math
    global _hls_gc_tick
    encoded = request.args.get("path", "")
    fp = Path(encoded)
    if not encoded or not media_storage.exists(fp):
        return abort(404)
    try:
        i = int(request.args.get("i", "0"))
    except ValueError:
        i = 0
    audio_raw = request.args.get("audio", "")
    audio_idx = int(audio_raw) if audio_raw.isdigit() else None
    if audio_idx is None:
        _eff = _pick_audio_idx(fp, None)
        if _eff is not None:
            audio_idx, audio_raw = _eff, str(_eff)
    # (Playlists servies avant PLAY-15 : même normalisation → même clé de cache.)
    quality = _effective_quality(fp, request.args.get("quality", "native"))
    hevc_ok = _client_hevc_ok()
    lan     = _client_is_lan()
    caps    = ("h" if hevc_ok else "-") + ("l" if lan else "-")

    try:
        _hls_prepare_cache()
    except Exception as exc:
        _log_ascii(f"[hls] cache vidéo indisponible : {exc}")
        return Response("Cache vidéo indisponible. Vérifiez le disque configuré.",
                        status=503, mimetype="text/plain; charset=utf-8",
                        headers={"Retry-After": "30"})
    # Identité de la SOURCE (taille, mtime) : un seul stat (mémorisé 5 s), réutilisé par
    # le préchargement — pas un aller-retour SMB par segment préchargé.
    sig = _file_sig(fp)
    seg_file = _hls_seg_file(fp, sig, audio_raw, quality, caps, i)
    end_index = int(math.ceil(_probe_duration(fp) / _HLS_SEG))

    pkey = (str(fp), sig, audio_raw, quality, caps)
    # La fenêtre de préchargement suit CE segment (un préchargement déjà lancé se
    # réoriente au tour suivant, même après un saut dans la timeline).
    _hls_set_target(pkey, i, _HLS_PREFETCH, viewer=_hls_viewer())

    def _serve(resp):
        _schedule_hls_prefetch(pkey, lambda: _hls_prefetch_runner(
            pkey, fp, sig, audio_raw, audio_idx, quality, hevc_ok, lan, caps, end_index))
        return resp

    if _hls_cached(seg_file):
        _hls_touch(seg_file)
        _hls_gc_tick += 1
        return _serve(send_file(str(seg_file), mimetype="video/mp2t", conditional=True))

    if not _is_readable(fp):
        return Response(_UNREADABLE_MSG, status=502, mimetype="text/plain; charset=utf-8")
    # _HLS_SEM (4 sessions) est réservé au segment RÉCLAMÉ : le préchargement a son
    # propre quota (_HLS_PRE_SEM) pour ne jamais faire attendre la lecture en cours.
    with _HlsDemand():
        data = _hls_build_seg(fp, i, audio_idx, quality, hevc_ok, lan, seg_file, _HLS_SEM)
        if data is None:
            data = _hls_wait_seg(seg_file)
            if not data:
                with _hls_build_lock:
                    in_progress = seg_file in _hls_building
                if not in_progress:
                    # Un préchargement sans place GPU a pu renoncer. La lecture a son propre quota.
                    data = _hls_build_seg(fp, i, audio_idx, quality, hevc_ok, lan, seg_file, _HLS_SEM)
    if not data:
        return Response("Segment impossible à fabriquer (voir le journal serveur).",
                        status=502, mimetype="text/plain; charset=utf-8")

    _hls_gc_tick += 1
    if _hls_gc_tick % 50 == 0:
        threading.Thread(target=_hls_gc, daemon=True).start()

    return _serve(Response(data, mimetype="video/mp2t",
                           headers={"Cache-Control": "public, max-age=86400"}))


@app.route("/api/music/video/hls/<tid>")
def api_music_video_hls(tid):
    """Clip vidéo que le navigateur ne lit pas tel quel (mkv, HEVC, AC3, AV1…) : même
    playlist HLS VOD que les films — segments H.264/AAC fabriqués à la demande par
    /api/hls/seg (cache, préchargement). Le chemin vient de la base des clips, jamais du
    client, et repasse quand même par la liste blanche (C1) comme toute lecture.
    Accès distant : jeton exigé (préfixe dans _MEDIA_AUTH_PREFIXES)."""
    mu = _sys.modules.get("music")
    if mu is None or not hasattr(mu, "_conn"):
        return abort(404)
    row = None
    try:
        c = mu._conn()
        try:
            row = c.execute("SELECT path FROM videos WHERE id=?", (str(tid),)).fetchone()
        finally:
            c.close()
    except Exception:
        row = None
    if not row or not row["path"]:
        return abort(404)
    raw = str(row["path"])
    if _allowed_media_path(raw, "video") is None:
        return jsonify({"ok": False, "error": "forbidden", "reason": "Chemin non autorisé."}), 403
    return _hls_playlist(raw)


@app.route("/api/download")
def api_download():
    """
    Téléchargement HORS-LIGNE : sert le fichier ORIGINAL brut (pas de remux ffmpeg).
    send_file gère Range + Content-Length + type MIME → progression fiable et fichier
    complet côté app (contrairement au flux fMP4 temps réel sans Content-Length).
    """
    encoded = request.args.get("path", "")
    if not encoded:
        return abort(400)
    fp = Path(encoded)
    if not media_storage.exists(fp):
        print(f"[download] 404 — FICHIER INACCESSIBLE (partage non monté ?) : {encoded}")
        return abort(404)
    if request.args.get('format') == 'mp4':
        if not _get_user():
            return jsonify(error='Connexion requise'), 401
        from offline_video import response
        return response(fp, cache_dir=_HLS_DIR.parent / 'offline-video', ffmpeg=FFMPEG_PATH)
    return media_stream.send_file(str(fp), as_attachment=False, conditional=True, download_name=fp.name)


_STREAM_EXPOSE = ("X-Stream-Mode, X-Stream-Start, Content-Length, Content-Range, "
                  "Accept-Ranges")


def _stream_mode_headers(mode: str, start: float) -> dict:
    """En-têtes du contrat C3, lisibles par le JS (Access-Control-Expose-Headers)."""
    return {"X-Stream-Mode": mode, "X-Stream-Start": f"{max(0.0, start):.3f}",
            "Access-Control-Expose-Headers": _STREAM_EXPOSE}


def _stream_direct(fp: Path):
    """Fichier servi BRUT avec byte-range (le lecteur seeke nativement : départ 0)."""
    ext = fp.suffix.lower()
    mime = ("video/mp4" if ext in {".mp4", ".m4v"}
            else "video/ogg" if ext == ".ogg" else "video/webm")
    response = media_stream.send_file(fp, mimetype=mime, conditional=True)
    response.headers.update(_stream_mode_headers("direct", 0.0))
    return response


# ── Registre des flux ffmpeg actifs ───────────────────────────────────────────
# Chaque seek/avance abandonne le flux courant et en relance un. Sans ménage, les
# process ffmpeg (surtout les ré-encodages libx264 des fichiers HEVC/10-bit)
# s'empilent à chaque saut → CPU/RAM saturés → le serveur devient injoignable.
# On indexe le process ffmpeg en cours par (client, fichier) : à chaque nouvelle
# requête de flux pour la même clé, on TUE immédiatement le précédent.
_active_streams: dict[str, subprocess.Popen] = {}
_active_streams_lock = threading.Lock()
_stream_claims = {}

def _kill_proc(proc: "subprocess.Popen | None"):
    if proc is None:
        return
    try:
        if proc.poll() is None:
            proc.kill()
    except Exception:
        pass
    try:
        proc.wait(timeout=3)
    except Exception:
        pass
    # Les tubes ne doivent pas rester ouverts après chaque titre/seek. Un kill
    # Windows encore en attente garde ses tubes jusqu'à la vraie sortie.
    if proc.poll() is not None:
        for pipe in (proc.stdin, proc.stdout, proc.stderr):
            if pipe is not None:
                try:
                    pipe.close()
                except (OSError, ValueError):
                    pass

def _register_stream(key: str, proc: subprocess.Popen, claim=None):
    """Enregistre le process et tue le flux précédent de la même clé (= seek)."""
    with _active_streams_lock:
        stale = claim is not None and _stream_claims.get(key) is not claim
        old = None if stale else _active_streams.get(key)
        if not stale:
            _active_streams[key] = proc
    if stale:
        _kill_proc(proc)
        return False
    if old is not None and old is not proc:
        _kill_proc(old)
    return True

def _unregister_stream(key: str, proc: subprocess.Popen):
    with _active_streams_lock:
        if _active_streams.get(key) is proc:
            _active_streams.pop(key, None)


def _kill_stream_key(key: str):
    """Coupe TOUT DE SUITE le flux précédent de ce lecteur (seek) — AVANT de réclamer une
    session NVENC pour le nouveau, sinon l'ancien la garderait pendant qu'on attend."""
    with _active_streams_lock:
        claim = object()
        _stream_claims[key] = claim
        old = _active_streams.pop(key, None)
    if old is not None:
        _kill_proc(old)
    return claim


class _SessionBudget:
    """Compteur de sessions borné. Contrairement à un Semaphore, on peut exiger qu'une
    RÉSERVE reste libre (le préchargement ne prend jamais la dernière place) et attendre
    avec un délai."""

    def __init__(self, n: int):
        self.max = max(1, int(n))
        self.used = 0
        self._cv = threading.Condition()

    def try_acquire(self, reserve: int = 0) -> bool:
        with self._cv:
            if self.used + 1 + max(0, reserve) <= self.max:
                self.used += 1
                return True
            return False

    def acquire(self, timeout: float, reserve: int = 0) -> bool:
        end = time.monotonic() + max(0.0, timeout)
        with self._cv:
            while self.used + 1 + max(0, reserve) > self.max:
                left = end - time.monotonic()
                if left <= 0:
                    return False
                self._cv.wait(left)
            self.used += 1
            return True

    def release(self) -> None:
        with self._cv:
            if self.used > 0:
                self.used -= 1
            # Les demandeurs n'ont pas tous la même réserve : réveiller un seul
            # flux long peut laisser un segment admissible endormi jusqu'au délai.
            self._cv.notify_all()

    def snapshot(self) -> dict:
        with self._cv:
            return {"active": self.used, "limit": self.max}


def _env_int(name: str, default: int) -> int:
    try:
        return int(os.environ.get(name, str(default)))
    except ValueError:
        return default


# Budget matériel partagé NVENC/AMF sur le flux fMP4, les segments HLS et le préchargement.
# Le nom historique CV_NVENC_MAX reste valable sur les deux familles d’encodeurs.
_nvenc_budget = _SessionBudget(_env_int("CV_NVENC_MAX", 6))
_software_budget = _SessionBudget(_env_int("CV_SOFTWARE_MAX", 2))
# Tone-mapping HDR→SDR (PLAY-16) : ~1,8× le temps réel pour UN flux 4K→1080p sur ce CPU
# (Ryzen 7 5800X, mesuré) → au-delà de 2 flux simultanés, plus de temps réel : les
# suivants partent sans tone-mapping (couleurs ternes mais fluides).
_tonemap_budget = _SessionBudget(_env_int("CV_TONEMAP_MAX", 2))
_TONEMAP_THREADS = max(2, min(16, os.cpu_count() or 4))


def _transcode_session_counters() -> dict:
    return {"hardware": _nvenc_budget.snapshot(), "software": _software_budget.snapshot(),
            "hdr": _tonemap_budget.snapshot()}


# ── Encodage MATÉRIEL (GPU) ───────────────────────────────────────────────────
# Le transcodage 4K (HEVC/10-bit → H.264) en LOGICIEL (libx264) ne tient pas le temps
# réel = lecture qui « buggue » (saccades/mise en tampon). Sur GPU NVIDIA (NVENC), le
# 4K se transcode BIEN plus vite que le temps réel. On détecte NVENC une seule fois.
_hw_enc_cache  = None      # h264_nvenc dispo ?
_hw_hevc_cache = None      # hevc_nvenc dispo ?
_nvenc_adv_cache: dict = {}   # encodeur → les réglages qualité avancés passent-ils ?
_encoder_probe_lock = threading.RLock()


def _serialize_encoder_probe(function):
    """Publie un résultat complet : aucune requête ne voit le cache provisoire vide."""
    import functools
    @functools.wraps(function)
    def checked(*args, **kwargs):
        with _encoder_probe_lock:
            return function(*args, **kwargs)
    return checked

def _nvenc_probe(args: list) -> bool:
    """Encode 0,3 s de mire avec `args` : le SEUL test fiable (un encodeur peut être
    listé par ffmpeg et échouer à l'exécution — pilote, options non supportées…)."""
    try:
        r = subprocess.run(
            ["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
             "-i", "testsrc=size=320x240:rate=5", "-t", "0.3"] + args + ["-f", "null", "-"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
        return r.returncode == 0
    except Exception:
        return False


@_serialize_encoder_probe
def _hw_video_encoder() -> str:
    """Renvoie l’encodeur H.264 testé, NVENC puis AMF, ou '' (repli libx264)."""
    global _hw_enc_cache
    if _hw_enc_cache is not None:
        return _hw_enc_cache
    _hw_enc_cache = ""
    if os.environ.get("CV_NO_HWENC") == "1":
        return _hw_enc_cache
    if _nvenc_probe(["-c:v", "h264_nvenc"]):
        _hw_enc_cache = "h264_nvenc"
        print("[stream] Encodeur GPU NVENC (H.264) actif pour le transcodage en temps réel.")
    elif _nvenc_probe(["-pix_fmt", "yuv420p", "-c:v", "h264_amf"]):
        _hw_enc_cache = "h264_amf"
        print("[stream] Encodeur GPU AMD AMF (H.264) actif pour le transcodage en temps réel.")
    else:
        print("[stream] NVENC/AMF indisponibles. Repli logiciel avec libx264.")
    return _hw_enc_cache


@_serialize_encoder_probe
def _hw_hevc_encoder() -> str:
    """Renvoie 'hevc_nvenc' si le GPU sait encoder en H.265, sinon ''.

    C'EST LA CLÉ DE LA 4K. À débit égal, HEVC vaut environ le double de H.264 : une
    4K en HEVC à 30 Mb/s est propre, la MÊME 4K en H.264 à 30 Mb/s est pleine de
    macro-blocs (et n'est de toute façon pas décodée par la plupart des appareils,
    qui plafonnent H.264 à 1080p). Tant qu'on n'encodait qu'en H.264, la seule
    issue « qui marche » était de rabaisser la 4K en 1080p — d'où l'image floue."""
    global _hw_hevc_cache
    if _hw_hevc_cache is not None:
        return _hw_hevc_cache
    _hw_hevc_cache = ""
    if os.environ.get("CV_NO_HWENC") == "1":
        return _hw_hevc_cache
    if _nvenc_probe(["-c:v", "hevc_nvenc"]):
        _hw_hevc_cache = "hevc_nvenc"
        print("[stream] Encodeur GPU NVENC (HEVC) actif pour la 4K.")
    elif _nvenc_probe(["-pix_fmt", "yuv420p", "-c:v", "hevc_amf"]):
        _hw_hevc_cache = "hevc_amf"
        print("[stream] Encodeur GPU AMD AMF (HEVC) actif pour la 4K.")
    else:
        print("[stream] HEVC matériel indisponible. Le transcodage H.264 est limité à 1080p.")
    return _hw_hevc_cache


_hw_hevc10_cache = None


def _hw_hevc10_ok() -> bool:
    """L'encodeur HEVC matériel sait-il sortir du Main 10 ? Testé pour de vrai (comme
    les autres) : une Radeon RX 500 (Polaris) l'annonce mais refuse à l'exécution — le
    serveur fabriquait alors des segments vides en boucle sur les sources 10 bits."""
    global _hw_hevc10_cache
    if _hw_hevc10_cache is not None:
        return _hw_hevc10_cache
    enc = _hw_hevc_encoder()             # hors verrou de sonde (non réentrant)
    with _encoder_probe_lock:
        if _hw_hevc10_cache is None:
            ok = bool(enc) and _nvenc_probe(["-pix_fmt", "p010le", "-c:v", enc, "-profile:v", "main10"])
            _hw_hevc10_cache = ok
            if enc and not ok:
                print(f"[stream] {enc} : HEVC 10 bits refusé par le GPU — sources 10 bits > 1080p "
                      "servies en H.264 1080p (ou copiées telles quelles quand c'est possible).")
    return _hw_hevc10_cache


_hw_av1_cache = None

@_serialize_encoder_probe
def _hw_av1_encoder() -> str:
    """Renvoie 'av1_nvenc' si le GPU sait encoder en AV1, sinon ''.

    Pourquoi l'AV1 : la plupart des NAVIGATEURS ne décodent PAS le H.265 (Chrome et Edge
    n'y arrivent que si l'extension HEVC de Windows est installée, Firefox jamais). Sans
    autre solution, le serveur devait leur servir du 1080p H.264 — c'est exactement le
    « la 4K est pixelisée » vu depuis un navigateur. L'AV1, lui, est décodé nativement
    par Chrome, Edge et Firefox, et les GPU RTX 40 l'encodent en matériel.
    (Réservé au flux progressif : l'AV1 n'a rien à faire dans un segment MPEG-TS.)"""
    global _hw_av1_cache
    if _hw_av1_cache is not None:
        return _hw_av1_cache
    _hw_av1_cache = ""
    if os.environ.get("CV_NO_HWENC") == "1":
        return _hw_av1_cache
    if _nvenc_probe(["-c:v", "av1_nvenc"]):
        _hw_av1_cache = "av1_nvenc"
        print("[stream] Encodeur GPU NVENC (AV1) actif pour la 4K dans le navigateur.")
    else:
        print("[stream] av1_nvenc indisponible (GPU ou ffmpeg trop ancien).")
    return _hw_av1_cache


def _client_av1_ok() -> bool:
    """Le client sait-il décoder de l'AV1 ? Le site l'annonce (`av1=1`). Dans le doute,
    non : l'AV1 reste plus rare que le HEVC sur les lecteurs natifs et les TV."""
    v = request.args.get("av1")
    return v == "1"


# Réglages NVENC « qualité » (AQ, lookahead, multipass). Turing+ les gère ; sur un GPU
# plus ancien ou un ffmpeg trop vieux ils font ÉCHOUER l'encodage (= flux vide, lecture
# morte). On les teste donc une fois pour de vrai avant de s'en servir.
# `-bf` en fait partie : tous les encodeurs NVENC ne gèrent pas les B-frames (l'AV1
# notamment, selon la génération de GPU et la version de ffmpeg). Comme le jeu complet
# est testé pour de vrai au démarrage, un encodeur qui n'en veut pas retombe simplement
# sur ses réglages par défaut au lieu de produire un flux vide.
_NVENC_ADV = ["-bf", "3", "-rc-lookahead", "32", "-spatial-aq", "1", "-aq-strength", "8",
              "-temporal-aq", "1", "-multipass", "qres"]

@_serialize_encoder_probe
def _nvenc_adv_ok(enc: str) -> bool:
    if enc not in _nvenc_adv_cache:
        _nvenc_adv_cache[enc] = _nvenc_probe(["-c:v", enc] + _NVENC_ADV)
        if not _nvenc_adv_cache[enc]:
            print(f"[stream] {enc} : réglages qualité avancés non supportés → réglages simples.")
    return _nvenc_adv_cache[enc]


# Plafond de débit vidéo (Mb/s) par hauteur de sortie ET par codec.
# L'ancien barème donnait 24 Mb/s à la 4K H.264 avec bufsize = maxrate (1 s de marge) :
# beaucoup trop serré → dès qu'il y avait du mouvement, NVENC écrasait la qualité =
# macro-blocs. H.264 réclame ~2× le débit de HEVC pour la même image, d'où deux barèmes.
_VBITRATE = {
    "hevc": ((2000, 32), (1400, 18), (1000, 11), (0, 5)),
    "h264": ((2000, 55), (1400, 32), (1000, 18), (0, 8)),
}

def _video_bitrate(out_h: int, enc: str) -> int:
    # AV1 ≈ HEVC en efficacité (un peu mieux même) → même barème.
    table = _VBITRATE["hevc" if enc.startswith(("hevc", "av1")) else "h264"]
    for min_h, mbps in table:
        if out_h >= min_h:
            return mbps
    return 8


def _nvenc_args(enc: str, out_h: int, compat: bool = False) -> list:
    """Réglages NVENC partagés par le flux fMP4 ET les segments HLS (les deux
    divergeaient : le flux plafonnait à 24 Mb/s, le HLS n'avait AUCUN plafond →
    même film, deux rendus et deux comportements réseau différents).

    - cq        : qualité constante (le débit s'adapte à la scène) ;
    - maxrate   : plafond issu du barème ci-dessus ;
    - bufsize   : 2× maxrate — laisse passer les pics de mouvement au lieu de les
                  écraser (c'est là que naissaient les macro-blocs) ;
    - g/forced-idr : GOP court + IDR forcées → fragments réguliers, seek net ;
    - AQ/lookahead : à débit égal, bien moins d'artefacts dans le sombre et le mouvement."""
    mr = _video_bitrate(out_h, enc)
    cq = "23" if compat else ("22" if enc.startswith(("hevc", "av1")) else "19")
    args = ["-preset", "p5", "-rc", "vbr", "-cq", cq, "-b:v", "0",
            "-maxrate", f"{mr}M", "-bufsize", f"{mr * 2}M",
            "-g", "48", "-forced-idr", "1"]
    if compat:
        # baseline = ni B-frames ni CABAC → décodé même par les appareils les plus limités.
        args += ["-bf", "0", "-profile:v", "baseline"]
    elif _nvenc_adv_ok(enc):
        args += _NVENC_ADV
    return args


_HW_SUFFIXES = ("_nvenc", "_amf")      # encodeurs GPU : mêmes budgets de sessions et repli


def _src_mbps(fp) -> float:
    """Débit MOYEN de la source en Mb/s (taille / durée), 0 si inconnu. Sert à ne pas gonfler un flux."""
    try:
        size = (_file_sig(fp) or (0, 0))[0]
        dur = _probe_duration(fp)
        return (size * 8 / dur / 1e6) if size and dur and dur > 30 else 0.0
    except Exception:
        return 0.0


def _amf_args(enc: str, out_h: int, compat: bool = False, src_mbps: float = 0.0) -> list:
    """Réglages AMD AMF (RX 6000 : H.264 + HEVC 8/10 bits, pas d'AV1), équivalents de
    `_nvenc_args` : débit variable plafonné par le même barème, tampon = 2× le plafond
    (les pics de mouvement passent au lieu d'être écrasés), GOP court + IDR forcées
    (segments HLS indépendants, seek net). « speed » à partir de 1440p : la 4K doit
    rester plus rapide que le temps réel ; en dessous « balanced » donne une meilleure image."""
    mr = _video_bitrate(out_h, enc)
    avg = max(2, int(mr * 0.65))
    if src_mbps > 0:
        # Ré-encoder à 20 Mb/s une 4K qui n'en fait que 7 ne gagne rien en qualité et TRIPLE le débit réseau
        # (mesuré sur Baywatch 4K : segments de 6 à 12 Mo pour 6 s, soit jusqu'à 16 Mb/s vers le téléphone).
        # On plafonne donc à ~1,4× la source en HEVC (1,9× en H.264, moins efficace), crêtes à 1,5× ça.
        cap = max(3.0, src_mbps * (1.4 if enc.startswith("hevc") else 1.9))
        avg = min(avg, max(2, int(cap)))
        mr = min(mr, max(avg + 2, int(cap * 1.5)))
    args = ["-usage", "transcoding", "-quality", "speed" if out_h >= 1400 else "balanced",
            "-rc", "vbr_peak", "-b:v", f"{avg}M", "-maxrate", f"{mr}M", "-bufsize", f"{mr * 2}M",
            "-g", "48", "-forced_idr", "1"]
    if compat:
        args += ["-bf", "0", "-profile:v", "constrained_baseline"]
    return args


def _client_is_lan() -> bool:
    """Client sur le réseau LOCAL ? Sur le LAN le débit est illimité : on peut servir
    la vraie 4K. À distance il faut rester dans l'upload de la maison, sinon = mises
    en tampon.
    Le tunnel et les relais se connectent depuis une adresse locale : la seule nature
    du pair ne suffit pas, d'où _is_remote_request (en-têtes + pair)."""
    return not _is_remote_request()


_SID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")


def _stream_owner_key() -> str:
    """Propriétaire d'un flux ffmpeg (clé anti-empilement) : « ip » ou « ip~sid ».
    `sid` = identifiant aléatoire généré UNE fois par instance de lecteur (web/APK)
    et renvoyé à chaque seek/reprise/changement de piste ; filtré avant usage.
    Sans `sid` (anciens APK/Cast), chaque connexion reste indépendante : deux
    membres derrière la même IP ne doivent jamais s'interrompre mutuellement."""
    import secrets
    ip = _client_ip()
    sid = (request.args.get("sid") or "").strip()
    return f"{ip}~{sid}" if _SID_RE.fullmatch(sid) else f"{ip}~legacy-{secrets.token_hex(12)}"


def _client_hevc_ok() -> bool:
    """Le client sait-il décoder du HEVC (H.265) ? Décide de tout pour la 4K.
    - `&hevc=1` / `&hevc=0` : le client tranche lui-même (app CineVault à jour) ;
    - sinon on reconnaît ExoPlayer/Android, dont le décodage HEVC matériel est
      universel depuis Android 5 — ça évite d'attendre une mise à jour de l'app.
    Dans le doute : NON (on sert du H.264, lisible partout)."""
    v = request.args.get("hevc")
    if v in ("0", "1"):
        return v == "1"                      # le client a tranché : on le croit
    ua = (request.headers.get("User-Agent") or "").lower()
    if any(k in ua for k in ("exoplayer", "androidxmedia3", "media3", "cinevault",
                             "android", "avplayer", "vlc", "mpv", "dalvik", "okhttp")):
        return True                          # lecteurs natifs : HEVC matériel partout
    if "mozilla" in ua:
        # Navigateur qui ne s'est pas annoncé (page en cache avant la mise à jour) :
        # on reste prudent, H.264. Le site envoie désormais hevc=0/1 explicitement.
        return False
    # Lecteur natif inconnu : le décodage HEVC est la norme depuis ~2015. Répondre
    # « non » par défaut condamnait la 4K sans raison — c'est l'inverse qu'il faut.
    return True


# ── HDR → SDR (PLAY-16) ───────────────────────────────────────────────────────
# Une source HDR10/HLG ré-encodée en H.264 8 bits SANS conversion = image délavée et
# grise (la courbe PQ affichée comme du BT.709). Chaîne retenue après MESURE sur ce
# serveur (4K HEVC 10 bits HDR → 1080p H.264 NVENC) : redimensionnement sur le GPU
# (scale_cuda), puis linéarisation + gamut BT.709 (zscale), tone-mapping « hable »,
# retour BT.709 — 43 i/s soit ~1,8× le temps réel avec les filtres multi-threadés.
# Redimensionner AVANT le tone-mapping est indispensable : sur l'image 4K, la même
# chaîne passe SOUS le temps réel (0,9×). Ce build ffmpeg n'a ni libplacebo ni
# tonemap_cuda. La 4K HEVC/AV1 10 bits garde, elle, son HDR (pas de conversion).
_TONEMAP_CORE = ("zscale=t=linear:npl=100:p=bt709,format=gbrpf32le,"
                 "tonemap=tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv,format=yuv420p")
_tonemap_cache = None


def _tonemap_filter(w: int, h: int) -> str:
    return (f"scale_cuda=w={w}:h={h}:force_original_aspect_ratio=decrease:force_divisible_by=2"
            f":format=p010le,hwdownload,format=p010le," + _TONEMAP_CORE)


@_serialize_encoder_probe
def _tonemap_ok() -> bool:
    """Chaîne de tone-mapping DISPONIBLE et FONCTIONNELLE ? Testée une seule fois pour de
    vrai (mire HDR synthétique à travers toute la chaîne, comme _nvenc_probe) : un filtre
    listé peut échouer à l'exécution, et un flux vide est pire qu'une image terne."""
    global _tonemap_cache
    if _tonemap_cache is not None:
        return _tonemap_cache
    _tonemap_cache = False
    if os.environ.get("CV_NO_TONEMAP") == "1" or _hw_video_encoder() != "h264_nvenc":
        return False
    try:
        r = subprocess.run(
            ["ffmpeg", "-hide_banner", "-loglevel", "error", "-init_hw_device", "cuda=cv",
             "-filter_hw_device", "cv", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=5",
             "-t", "0.4", "-vf",
             "format=p010le,setparams=color_primaries=bt2020:color_trc=smpte2084:"
             "colorspace=bt2020nc,hwupload," + _tonemap_filter(320, 180),
             "-c:v", "h264_nvenc", "-f", "null", "-"],
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=8)
        _tonemap_cache = r.returncode == 0
        if not _tonemap_cache:
            _log_ascii("[stream] tone-mapping HDR indisponible : "
                       + (r.stderr or b"").decode("utf-8", "replace").strip()[-300:])
    except Exception as exc:
        _log_ascii(f"[stream] tone-mapping HDR indisponible : {exc}")
    if _tonemap_cache:
        print("[stream] Tone-mapping HDR -> SDR actif (scale_cuda + zscale/tonemap).", flush=True)
    return _tonemap_cache


def _probe_console_transcoding() -> dict:
    """Réutilise les vérifications du lecteur et publie la disponibilité des encodeurs."""
    import shutil

    executable = shutil.which("ffmpeg")
    hardware_enabled = os.environ.get("CV_NO_HWENC") != "1"
    hardware = []
    software = False
    hdr = "unavailable"
    if executable:
        software = _nvenc_probe(["-pix_fmt", "yuv420p", "-c:v", "libx264"])
        if hardware_enabled:
            hardware = [encoder for check in (_hw_video_encoder, _hw_hevc_encoder, _hw_av1_encoder)
                        if (encoder := check())]
        if "h264_nvenc" in hardware:
            if os.environ.get("CV_NO_TONEMAP") == "1":
                hdr = "disabled"
            elif _tonemap_ok():
                hdr = "available"
    return {"ffmpeg_path": executable, "hardware_enabled": hardware_enabled,
            "hardware_encoders": hardware, "software_verified": software, "hdr": hdr}


def _video_filter(scale_dims, cap_unknown: bool, tonemap: bool, src_w: int, src_h: int,
                  fast: bool = False) -> str:
    """Chaîne -vf commune au flux fMP4 et aux segments HLS ('' = aucun filtre).
    `fast` (encodeur AMD) : redimensionnement bilinéaire. Le bicubique par défaut ralentissait
    la 4K→1080p sur CPU au point de repasser sous le temps réel (mesuré : 8,9 s → 4,1 s
    pour 10 s de film, à qualité visuelle équivalente après l'encodage)."""
    flags = ":flags=bilinear" if fast else ""
    if tonemap:
        w, h = scale_dims if scale_dims else (src_w or 1920, src_h or 1080)
        return _tonemap_filter(w, h)
    if scale_dims:
        w, h = scale_dims
        # force_original_aspect_ratio=decrease peut donner des dimensions IMPAIRES
        # (cinémascope) → libx264+yuv420p les refuse : le 2e scale arrondit au pair.
        return (f"scale={w}:{h}:force_original_aspect_ratio=decrease{flags},"
                "scale=trunc(iw/2)*2:trunc(ih/2)*2")
    if cap_unknown:
        # Définition INCONNUE (sonde en échec, rien en base) : plafond 1080p qui ne
        # grossit jamais une source plus petite (min) — une 4K ne sort pas en H.264 4K.
        return ("scale='min(1920,iw)':'min(1080,ih)':force_original_aspect_ratio=decrease"
                f"{flags},scale=trunc(iw/2)*2:trunc(ih/2)*2")
    return ""


def _amf_gpu_decode(venc: str, codec: str, src_h: int) -> bool:
    """Décodage GPU (d3d11va) avec rapatriement des trames, pour les sources ≤ 1080p H.264/HEVC.
    Mesuré sur ce serveur, 20 s de film 1080p → 720p, encodage AMF :
      H.264 8 bits : décodage CPU 15,8 s de CPU → GPU 4,9 s (3× moins), toujours 4× le temps réel ;
      HEVC 10 bits : 16,2 s → 9,2 s, 2,4× le temps réel.
    Au-dessus de 1080p le rapatriement des trames coûte plus cher que le décodage CPU (4K HEVC
    10 bits : 10,4 s au lieu de 3,1 s pour 10 s de film) : on reste alors sur le CPU.
    AV1 / VC-1 / MPEG-2… : le GPU ne sait pas les décoder, ffmpeg retombait de toute façon sur le CPU.

    Réservé au flux continu (fMP4). Les segments HLS (6 s, un ffmpeg qui démarre pour très peu de travail)
    décodent sur le CPU : l'initialisation du décodeur GPU et le rapatriement des trames y coûtent plus
    qu'ils n'économisent. Mesuré sur un épisode HEVC 10 bits 1080p → H.264 AMF, un segment de 6 s : CPU 1,9 s
    contre GPU 3,0 s ; trois segments en parallèle (lecture + préchargement) : 4,6 s contre 7,0 s — soit le
    délai de démarrage et les saccades du début de lecture."""
    return (venc.endswith("_amf") and codec in ("h264", "avc1", "hevc", "h265", "hev1", "hvc1")
            and 0 < (src_h or 0) <= 1088)


def _amf_zero_copy(venc: str, vf: str, pix: str = "") -> bool:
    """Décodage GPU « zéro copie » AMD : seulement quand AUCUN filtre ne touche l'image.
    Mesuré (4K HEVC 10 bits, 10 s de film) : décoder en d3d11va puis rapatrier les trames en
    RAM = 10,4 s (plus lent que le CPU, 3,1 s) ; trames gardées sur le GPU jusqu'à hevc_amf
    = 3,6 s en tout. Dès qu'il faut redimensionner on décode donc sur le CPU.
    Une sortie H.264 est 8 bits : une source 10 bits y passe par le CPU (conversion)."""
    return venc.endswith("_amf") and not vf and (venc.startswith("hevc") or "10" not in (pix or ""))


def _color_args(vinfo: dict, tonemap: bool, ten_bit_out: bool) -> list:
    """Étiquetage couleur EXPLICITE de la sortie : BT.709 après tone-mapping ; en sortie
    HEVC/AV1 10 bits d'une source HDR, BT.2020 + PQ/HLG (sinon le HDR peut se perdre)."""
    if tonemap:
        return ["-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709"]
    trc = vinfo.get("color_transfer") or ""
    if vinfo.get("hdr") and ten_bit_out and trc:
        return ["-color_primaries", "bt2020", "-color_trc", trc, "-colorspace", "bt2020nc"]
    return []


# ── Départ RÉEL d'une COPIE (PLAY-06 / R12, contrat C3) ─────────────────────────
# En copie, ffmpeg ne peut démarrer qu'à une image-clé ≤ t : le flux commençait jusqu'à
# ~10 s AVANT la position demandée alors que les clients se croyaient à t (sous-titres,
# « Passer l'intro », position sauvegardée en avance d'autant). Lister les images-clés
# (ffprobe) ne suffit PAS : le démuxeur n'atterrit que sur celles de l'INDEX du
# conteneur (cues MKV parfois clairsemées — mesuré : 6 s d'écart sur un film). On
# rejoue donc EXACTEMENT le même seek que le flux (`-noaccurate_seek -ss t`, copie,
# horodatages d'origine) et on lit ses premiers paquets : là où il atterrit VRAIMENT.
_cs_cache: "_collections.OrderedDict" = _collections.OrderedDict()
_cs_lock = threading.Lock()
_TB_RE = re.compile(r"^#tb (\d+): (\d+)/(\d+)")


def _first_packet_ts(fp: Path, seek_arg: str, map_arg: str, frames_opt: str):
    """(dts, pts) en secondes du PREMIER paquet du flux `map_arg` qu'émettrait
    `ffmpeg -noaccurate_seek -ss <seek_arg> -c copy -copyts`, ou None."""
    cmd = ["ffmpeg", "-hide_banner", "-nostdin", "-nostats", "-v", "error",
           "-noaccurate_seek", "-ss", seek_arg, "-i", str(fp), "-map", map_arg,
           "-c", "copy", "-copyts", frames_opt, "1", "-f", "framecrc", "-"]
    try:
        r = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                           encoding="utf-8", errors="replace", timeout=15)
    except Exception:
        return None
    if r.returncode != 0:
        return None
    tb = None
    for line in (r.stdout or "").splitlines():
        m = _TB_RE.match(line)
        if m:
            if int(m.group(1)) == 0:
                tb = int(m.group(2)) / max(1, int(m.group(3)))
            continue
        if not line or line.startswith("#") or tb is None:
            continue
        parts = [x.strip() for x in line.split(",")]
        if len(parts) < 3 or _num(parts[0], int, -1) != 0:
            continue
        dts, pts = _num(parts[1], int, None), _num(parts[2], int, None)
        if dts is None or pts is None:
            continue
        return (dts * tb, pts * tb)
    return None


def _copy_start(fp: Path, seek_arg: str, a_idx, audio_reencoded: bool):
    """Instant du média (relatif au début du fichier, comme `-ss`) qui correspond au 0
    du flux copié lancé avec `-noaccurate_seek -ss <seek_arg>`, ou None si la mesure
    échoue. `-avoid_negative_ts make_zero` cale ce 0 sur le PREMIER horodatage émis : le
    dts de l'image-clé (B-frames : dts < pts de 1 à 3 images), ou le 1er paquet audio
    s'il vient avant (moins l'amorce de 1024 échantillons de l'encodeur AAC quand
    l'audio est ré-encodé). ~0,1-0,5 s sur le NAS, mis en cache."""
    p = _probe_all(fp)
    st = p["start_time"] if p["ok"] else 0.0
    key = (str(fp), _file_sig(fp), seek_arg, a_idx, bool(audio_reencoded))
    with _cs_lock:
        hit = _cs_cache.get(key)
        if hit is not None:
            _cs_cache.move_to_end(key)
            return hit
    # Vidéo et audio mesurés SÉPARÉMENT (même -ss, donc même point de reprise du
    # démuxeur). Avec ffmpeg ≥ 7, la sortie se termine dès qu'UN flux atteint sa limite
    # -frames : dans un mkv où l'audio précède l'image-clé, les 3 paquets audio
    # arrivaient d'abord et l'image-clé n'était jamais lue → mesure en échec → plus de
    # copie possible à aucune position > 0 (422 à chaque saut côté lecteur web).
    first: dict = {}                       # 0 = vidéo, 1 = audio → (dts, pts) en secondes
    v = _first_packet_ts(fp, seek_arg, "0:V:0", "-frames:v")
    if v is None:
        return None
    first[0] = v
    if a_idx is not None:
        a = _first_packet_ts(fp, seek_arg, f"0:a:{a_idx}?", "-frames:a")
        if a is not None:
            first[1] = a
    base = min(first[0])
    if 1 in first:
        a_ts = min(first[1])
        if audio_reencoded:
            sr = 0
            try:
                sr = int(p["audio"][a_idx].get("sample_rate") or 0)
            except (IndexError, TypeError, AttributeError):
                sr = 0
            a_ts -= 1024.0 / (sr or 48000)
        base = min(base, a_ts)
    start = max(0.0, round(base - st, 3))
    with _cs_lock:
        _cs_cache[key] = start
        while len(_cs_cache) > 2000:
            _cs_cache.popitem(last=False)
    return start


def _stream_request_opts(audio_idx, quality: str) -> dict:
    """Paramètres de lecture lus dans la requête — partagés par GET/HEAD /api/stream et
    /api/stream/check, pour que la sonde décrive EXACTEMENT le flux qui sera servi."""
    t = _num(request.args.get("t", "0"), float, 0.0)
    if t != t or t < 0 or t > 1e6:           # NaN, négatif, absurde
        t = 0.0
    return {"t": t, "compat": request.args.get("compat") == "1",
            "copy_only": request.args.get("copy") == "1",
            # SEEK EXACT : le client (reprise après pause) veut repartir PILE à la
            # position → ré-encodage avec -accurate_seek (la copie part d'une image-clé).
            "exact": request.args.get("exact") == "1",
            "quality": quality, "audio_req": audio_idx,
            "hevc_client": _client_hevc_ok(), "av1_client": _client_av1_ok(),
            "lan": _client_is_lan()}


def _stream_plan(fp: Path, o: dict, *, force_sw: bool = False, force_encode: bool = False,
                 force_audio: bool = False, allow_tonemap: bool = True,
                 need_start: bool = True) -> dict:
    """Décide TOUT le flux fMP4 (copie/ré-encodage, codec, taille, piste audio, départ
    réel) et construit la commande ffmpeg — sans rien lancer.
    force_sw : libx264 ≤1080p (NVENC saturé ou en échec) ; force_encode : pas de copie ;
    force_audio : AAC même si la piste est copiable ; need_start=False : ne pas chercher
    l'image-clé (sonde sans position)."""
    kw = {"force_sw": force_sw, "force_encode": force_encode, "force_audio": force_audio,
          "allow_tonemap": allow_tonemap, "need_start": need_start}
    compat, exact, quality = o["compat"], o["exact"], o["quality"]
    vinfo = _probe_video_info(fp)
    probe_ok = bool(vinfo.get("ok"))
    v_cod, pix_fmt = vinfo.get("codec", ""), vinfo.get("pix_fmt", "")
    src_w, src_h = vinfo.get("width", 0) or 0, vinfo.get("height", 0) or 0
    hdr = vinfo.get("hdr") or ""
    scale_dims = _QUALITY_MAP.get(quality)       # None quand quality == 'native'
    # PLAY-15 (défense en profondeur) : jamais d'agrandissement d'une source plus petite.
    if scale_dims and 0 < src_h <= scale_dims[1] and (src_w <= 0 or src_w <= scale_dims[0]):
        scale_dims = None

    # ── 4K : ce que le client sait lire, et ce que le réseau peut porter ──────────
    # HEVC (H.265) est la condition de la vraie 4K : en H.264 la 4K n'est décodée ni par
    # les téléphones ni par la plupart des TV (H.264 plafonne à 1080p). Si le client sait
    # lire du HEVC, on n'a plus à rabaisser. Repli 4K des navigateurs sans HEVC : l'AV1.
    # Copier du HEVC ne réclame AUCUNE session d'encodage. La capacité de
    # décodage du lecteur reste indépendante de la disponibilité du GPU serveur.
    hevc_src = v_cod in ("hevc", "h265", "hev1", "hvc1")
    hevc_passthrough = hevc_src and o["hevc_client"]
    av1_passthrough = (v_cod in ("av1", "av01") and o["av1_client"]
                       and pix_fmt in ("yuv420p", "yuv420p10le"))
    native_video_copy = (probe_ok and (hevc_passthrough or av1_passthrough)
                         and scale_dims is None and not (compat or exact or force_encode))
    hevc_ok = o["hevc_client"] and not compat and not force_sw
    av1_ok = (not hevc_ok) and o["av1_client"] and not compat and not force_sw
    # Sur le LAN, le débit est illimité → « Automatique » peut servir la vraie 4K. À
    # distance, 1080p, sauf « Originale » explicitement choisie.
    allow_4k = (hevc_ok or av1_ok) and (quality == "original" or o["lan"])
    if (quality != "original" and not native_video_copy and scale_dims is None
            and (src_w > 1920 or src_h > 1080) and not allow_4k):
        scale_dims = _QUALITY_MAP["1080p"]

    # ── DIRECT PLAY (façon Plex) : source HEVC + client capable + aucun redimension-
    # nement → on REMUXE sans ré-encoder (vraie 4K, 10 bits, HDR compris). Sinon on ne
    # COPIE que du h264 8 bits 4:2:0 ≤1080p (lisible PARTOUT) ; une 4K H.264 est
    # hors-spec pour la quasi-totalité des décodeurs → ré-encodée. Sonde en échec →
    # jamais de copie (on ne copie pas ce qu'on n'a pas vérifié).
    src_is_4k = src_w > 1920 or src_h > 1080
    video_safe = probe_ok and (((v_cod in ("h264", "avc1"))
                                and pix_fmt in ("yuv420p", "yuvj420p") and not src_is_4k)
                               or native_video_copy)
    need_encode = (not video_safe) or (scale_dims is not None) or compat or exact or force_encode

    # Codec de SORTIE : au-dessus de 1080p il FAUT du HEVC (ou de l'AV1 pour un
    # navigateur) ; en dessous, H.264. GPU d'abord (NVENC), repli libx264.
    out_h = scale_dims[1] if scale_dims else src_h
    hw_enc = ""
    if need_encode and not force_sw:
        if hevc_ok and out_h > 1080 and ("10" not in pix_fmt or _hw_hevc10_ok()):
            hw_enc = _hw_hevc_encoder()
        elif av1_ok and out_h > 1080:
            hw_enc = _hw_av1_encoder()
        if not hw_enc:
            hw_enc = _hw_video_encoder()
    vid_enc = (hw_enc or "libx264") if need_encode else "copy"
    # RÈGLE D'OR : sortie non HEVC/AV1 → jamais plus de 1080p (H.264 4K = image en
    # morceaux ; libx264 4K = saccades). Définition INCONNUE → plafond prudent, pas
    # « donc 1080p » (c'est ce qui laissait une 4K partir en H.264 4K — PLAY-10).
    cap_unknown = False
    if need_encode and not vid_enc.startswith(("hevc", "av1")):
        if out_h > 1080:
            scale_dims, out_h = _QUALITY_MAP["1080p"], 1080
        elif out_h <= 0:
            cap_unknown, out_h = True, 1080
    ten_bit_out = vid_enc.startswith(("hevc", "av1")) and "10" in pix_fmt
    tonemap = (allow_tonemap and need_encode and bool(hdr) and vid_enc == "h264_nvenc"
               and _tonemap_ok())

    # ── Piste audio : règle UNIQUE (PLAY-08) — la demandée, sinon 0:a:0 — et la décision
    # copie/AAC porte sur CETTE piste. AAC-LC/MP3 stéréo copiés ; tout le reste (HE-AAC,
    # 5.1/7.1, AC3/DTS/E-AC3/TrueHD/FLAC/Opus…) → AAC-LC stéréo. Compat : toujours AAC.
    a_idx = _pick_audio_idx(fp, o["audio_req"])
    a_info = _probe_audio_info(fp, a_idx if a_idx is not None else 0)
    audio_copy = (a_idx is not None and not compat and not force_audio
                  and _audio_info_safe(a_info))

    # ── Départ RÉEL (contrat C3) ──────────────────────────────────────────────────
    # - Ré-encodage : -accurate_seek → vidéo ET audio démarrent EXACTEMENT à t.
    # - Copie : la vidéo ne peut démarrer qu'à une image-clé. -noaccurate_seek garde
    #   l'audio aligné sur cette image-clé (sinon : image à la bonne place, son décalé),
    #   et _copy_start rejoue le même seek pour annoncer l'instant RÉEL du départ.
    t = o["t"]
    seek = f"{t:.3f}" if t > 0 else None
    start = t
    if vid_enc == "copy":
        start = 0.0
        if seek is not None:
            k = (_copy_start(fp, seek, a_idx, not audio_copy) if need_start
                 else t)
            if k is None:
                # Départ réel impossible à mesurer : on ne ment pas au client →
                # ré-encodage précis (départ = t exactement).
                return _stream_plan(fp, o, **{**kw, "force_encode": True})
            start = k

    cmd = ["ffmpeg", "-hide_banner", "-nostdin", "-nostats", "-loglevel", "error"]
    # DÉCODAGE GPU aussi (NVDEC) quand on encode en NVENC → le 4K HEVC est décodé ET
    # ré-encodé sur le GPU = fluide. (Sans -hwaccel_output_format cuda, les trames
    # redescendent en RAM pour le filtre scale ; avec le tone-mapping elles restent sur
    # le GPU jusqu'au scale_cuda, puis hwdownload.)
    vf = (_video_filter(scale_dims, cap_unknown, tonemap, src_w, src_h, fast=vid_enc.endswith("_amf"))
          if vid_enc != "copy" else "")
    zero_copy = vid_enc != "copy" and _amf_zero_copy(vid_enc, vf, pix_fmt)
    if vid_enc.endswith("_nvenc"):
        cmd += ["-hwaccel", "cuda"]
        if tonemap:
            cmd += ["-hwaccel_output_format", "cuda", "-filter_threads", str(_TONEMAP_THREADS)]
    elif zero_copy:
        # Décodage GPU AMD, trames laissées sur le GPU jusqu'à l'encodeur (aucun filtre).
        cmd += ["-hwaccel", "d3d11va", "-hwaccel_output_format", "d3d11"]
    elif vid_enc != "copy" and _amf_gpu_decode(vid_enc, v_cod, src_h):
        cmd += ["-hwaccel", "d3d11va"]       # décodage GPU ≤ 1080p ; trames rapatriées pour le filtre
    cmd += ["-accurate_seek"] if vid_enc != "copy" else ["-noaccurate_seek"]
    if seek is not None:
        cmd += ["-ss", seek]               # MÊME chaîne que celle mesurée par _copy_start
    # -map EXPLICITE : 1re vraie vidéo (V = hors jaquette) + la piste audio choisie.
    cmd += ["-i", str(fp), "-map", "0:V:0?"]
    if a_idx is not None:
        cmd += ["-map", f"0:a:{a_idx}?"]
    # Ni sous-titres, ni données, ni chapitres (le muxeur MP4 en ferait une piste texte
    # parasite ; le lecteur a /api/chapters).
    cmd += ["-sn", "-dn", "-map_chapters", "-1", "-c:v", vid_enc]
    # HEVC dans un MP4 : le tag DOIT être 'hvc1' (et pas 'hev1', défaut de ffmpeg), sinon
    # Safari/QuickTime/certaines TV refusent le flux — image noire alors que tout va bien.
    if vid_enc == "copy" and hevc_src:
        cmd += ["-tag:v", "hvc1"]
    if vid_enc != "copy":
        if vf:
            cmd += ["-vf", vf]
        # Zéro copie AMD : jamais de -pix_fmt (il ferait rapatrier les trames GPU en RAM).
        if vid_enc.startswith("av1"):
            # AV1 : 10 bits conservés si la source l'est (AV1 Main 10 = standard navigateur).
            cmd += ["-pix_fmt", "p010le" if "10" in pix_fmt else "yuv420p"]
        elif vid_enc.startswith("hevc") and "10" in pix_fmt:
            # 10 bits gardés : repasser en 8 bits fabrique du BANDING (ciels, scènes sombres).
            cmd += ([] if zero_copy else ["-pix_fmt", "p010le"]) + ["-profile:v", "main10", "-tag:v", "hvc1"]
        elif vid_enc.startswith("hevc"):
            cmd += ([] if zero_copy else ["-pix_fmt", "yuv420p"]) + ["-tag:v", "hvc1"]
        elif not zero_copy:
            # H.264 : 8 bits obligatoire — compatible avec tous les décodeurs matériels.
            cmd += ["-pix_fmt", "yuv420p"]
        cmd += _color_args(vinfo, tonemap, ten_bit_out)
        if vid_enc.endswith("_nvenc"):
            cmd += _nvenc_args(vid_enc, out_h, compat)
        elif vid_enc.endswith("_amf"):
            cmd += _amf_args(vid_enc, out_h, compat, src_mbps=_src_mbps(fp))
        else:
            cmd += ["-threads", "2", "-filter_threads", "2", "-preset", "veryfast", "-crf", "20" if compat else "18",
                    "-g", "48", "-keyint_min", "48"]
            if compat:
                # BASELINE = ni B-frames ni CABAC → décodé même par les appareils les plus
                # limités (vieux Chromecast, TV bas de gamme).
                cmd += ["-profile:v", "baseline"]
    if a_idx is not None:
        cmd += (["-c:a", "copy"] if audio_copy else ["-c:a", "aac", "-ac", "2", "-b:a", "192k"])
    cmd += [
        # make_zero : le 1er horodatage du flux = 0 (= `start` annoncé).
        "-avoid_negative_ts", "make_zero",
        # default_base_moof : fragments fMP4 auto-portants — recommandé pour le streaming
        # navigateur. (faststart inutile/incompatible avec une sortie pipe fragmentée.)
        "-movflags", "frag_keyframe+empty_moov+default_base_moof",
        # ~1 s par fragment (au lieu d'attendre une image-clé à ~10 s) → livraison lissée.
        "-frag_duration", "1000000",
        "-f", "mp4", "pipe:1",
    ]
    return {"cmd": cmd, "mode": "remux" if vid_enc == "copy" else "transcode",
            "start": float(start), "vid_enc": vid_enc, "a_idx": a_idx,
            "aud": None if a_idx is None else ("copy" if audio_copy else "aac"),
            "quality_preserved": not scale_dims and not cap_unknown,
            "tonemap": tonemap, "hdr": hdr, "out_h": out_h if need_encode else src_h,
            "src": (src_w, src_h, v_cod, pix_fmt), "hevc_ok": hevc_ok, "av1_ok": av1_ok,
            "kw": kw, "sig": (vid_enc, audio_copy, tonemap)}


def _spawn_ffmpeg(cmd: list):
    """Lance ffmpeg ; stderr est VIDÉ en continu par un thread vers un anneau de 20
    lignes (un PIPE non lu finit par bloquer ffmpeg) → on sait POURQUOI il a échoué."""
    proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, bufsize=0)
    tail = _collections.deque(maxlen=20)

    def _drain():
        try:
            for raw in iter(proc.stderr.readline, b""):
                s = raw.decode("utf-8", "replace").strip()
                if s:
                    tail.append(s[:300])
        except Exception:
            pass
    th = threading.Thread(target=_drain, daemon=True)
    th.start()
    return proc, tail, th


def _first_chunk(proc, timeout: float):
    """Premiers octets de ffmpeg : bytes (vides = ffmpeg sorti sans rien produire) ou
    None si rien n'est venu dans le délai. Lu dans un thread : jamais de blocage infini."""
    q: "queue.Queue" = queue.Queue(maxsize=1)

    def _rd():
        try:
            data = proc.stdout.read(65536)
        except Exception:
            data = b""
        q.put(data or b"")
    threading.Thread(target=_rd, daemon=True).start()
    try:
        return q.get(timeout=timeout)
    except queue.Empty:
        return None


# Délai d'attente des PREMIERS octets : une reprise loin dans une 4K (-accurate_seek)
# peut prendre plusieurs secondes ; au-delà, ffmpeg est bloqué (partage qui ne répond
# plus…) et on répond une vraie erreur plutôt qu'un 200 qui ne vient jamais.
_FIRST_BYTES_TIMEOUT = 20.0


def _stream_ffmpeg(fp: Path, audio_idx: int | None = None, quality: str = "native"):
    # Réserver AVANT la préparation : un ancien seek lent ne peut pas revenir
    # après le nouveau et tuer son processus. Les sondes restent sans effet.
    rng = (request.headers.get("Range") or "").replace(" ", "").lower()
    if request.method == "HEAD" or rng in ("bytes=0-1", "bytes=0-0"):
        return _stream_ffmpeg_response(fp, audio_idx, quality)
    # RECONNEXION EN COURS DE FLUX (« Range: bytes=N- », N > 0) : ExoPlayer la fait tout seul
    # quand sa connexion saute (longue pause, Wi-Fi qui s'endort) — avec la MÊME adresse, donc
    # le `t=` du lancement. Ce flux ffmpeg ne sait pas reprendre à un octet : le relancer
    # servait le film depuis `t` (des minutes en arrière) à la place de la suite, et la TV
    # « ne reprenait pas où on en était » tant qu'un ±10 s ne recréait pas le flux. Un refus
    # net fait échouer ce chargement : l'app recrée alors le flux à SA position réelle.
    m_rng = re.fullmatch(r"bytes=(\d+)-\d*", rng)
    if m_rng and int(m_rng.group(1)) > 0:
        _log_ascii(f"[stream] reprise a l'octet {m_rng.group(1)} refusee (flux non reprenable, "
                   f"le lecteur doit le recreer a sa position) : {_client_ip()} | {fp.name[:60]}")
        return Response("Ce flux ne peut pas reprendre au milieu : relance la lecture à ta position.",
                        status=416, mimetype="text/plain; charset=utf-8",
                        headers={"Accept-Ranges": "none", "Cache-Control": "no-store"})
    key = f"{_stream_owner_key()}|{fp}"
    claim = _kill_stream_key(key)
    try:
        return _stream_ffmpeg_response(fp, audio_idx, quality, (key, claim))
    finally:
        with _active_streams_lock:
            if _stream_claims.get(key) is claim:
                _stream_claims.pop(key, None)


def _stream_ffmpeg_response(fp: Path, audio_idx: int | None = None, quality: str = "native",
                            owner=None):
    """
    Flux fMP4 via ffmpeg (copie ou ré-encodage, voir _stream_plan).
    PLAY-11 : les premiers octets sont lus AVANT d'envoyer la réponse — si ffmpeg échoue
    (NVENC saturé/refusé, option non supportée…), on ne renvoie plus « 200 + corps vide »
    (le lecteur accusait le « format ») : on journalise la cause, on retente UNE fois en
    libx264 ≤1080p + AAC, puis 502 avec un message lisible.
    """
    o = _stream_request_opts(audio_idx, quality)
    plan = _stream_plan(fp, o)
    if o.get("copy_only") and plan["vid_enc"] != "copy":
        return Response("La vidéo ne peut pas être servie sans ré-encodage.", status=422)
    if quality == "original" and not plan["quality_preserved"]:
        return Response("La résolution originale ne peut pas être conservée dans ce mode.", status=422)
    base_headers = {"Content-Type": "video/mp4", "Accept-Ranges": "none",
                    # ⚠️ NE PAS mettre "Transfer-Encoding: chunked" à la main : en-tête
                    # « hop-by-hop » interdit à une app WSGI (PEP 3333) → waitress 500.
                    "Cache-Control": "no-cache"}
    # HEAD, ou sonde « Range: bytes=0-1 » des anciens diagnostics (APK déjà installés :
    # ils accumulaient le film ENTIER en RAM, PLAY-03) : on répond la décision SANS
    # lancer ffmpeg. Aucun lecteur ne demande 2 octets d'un flux sans Range.
    rng = (request.headers.get("Range") or "").replace(" ", "").lower()
    if request.method == "HEAD" or rng in ("bytes=0-1", "bytes=0-0"):
        h = dict(base_headers)
        h.update(_stream_mode_headers(plan["mode"], plan["start"]))
        return Response(b"", status=200, headers=h)
    if not _ffmpeg_available():
        g._cv_stream_result = 'ffmpeg_absent'
        return Response("ffmpeg est introuvable sur le serveur : conversion impossible.",
                        status=503, mimetype="text/plain; charset=utf-8")

    # Clé par (client, fichier) : un seek = nouvelle requête même clé → on tue le flux
    # ffmpeg précédent (anti-empilement). Client = IP RÉELLE (+ `sid` du lecteur).
    stream_key, claim = owner

    tried: set = set()
    proc = tail = None
    slots: list = []
    first = None
    for attempt in (1, 2):
        slots = []
        if plan["tonemap"]:
            if _tonemap_budget.try_acquire():
                slots.append(_tonemap_budget)
            else:
                plan = _stream_plan(fp, o, **{**plan["kw"], "allow_tonemap": False})
        if plan["vid_enc"].endswith(_HW_SUFFIXES):
            # Deux places restent disponibles pour les segments courts d'autres
            # lecteurs, même si plusieurs flux progressifs restent ouverts longtemps.
            reserve = min(2, max(0, _nvenc_budget.max - 1))
            if _nvenc_budget.acquire(timeout=2.0, reserve=reserve):
                slots.append(_nvenc_budget)
            else:
                for b in slots:
                    b.release()
                slots = []
                plan = _stream_plan(fp, o, **{**plan["kw"], "force_sw": True,
                                              "allow_tonemap": False})
                if quality == "original" and not plan["quality_preserved"]:
                    return Response("L’encodeur pour la résolution originale est occupé.", status=503,
                                    headers={"Retry-After": "2"})
                _log_ascii(f"[stream] Encodeur materiel sature ({_nvenc_budget.max} sessions) -> libx264 <=1080p")
        tried.add(plan["sig"])
        if plan["vid_enc"] == "libx264":
            if not _software_budget.acquire(timeout=.5):
                for b in slots:
                    b.release()
                g._cv_stream_result = 'conversion_occupee'
                return Response("Les conversions sont momentanément occupées. Réessayez dans deux secondes.",
                                status=503, mimetype="text/plain; charset=utf-8",
                                headers={"Retry-After": "2"})
            slots.append(_software_budget)
        # TRAÇABILITÉ : une ligne par lecture (« pourquoi pas en 4K ? », « quel départ ? »).
        sw_, sh_, vc_, pf_ = plan["src"]
        _log_ascii(f"[stream] {_client_ip()} {'LAN' if o['lan'] else 'distant'} "
                   f"hevc={'oui' if plan['hevc_ok'] else 'NON'} "
                   f"av1={'oui' if plan['av1_ok'] else 'non'} q={quality} | "
                   f"source {sw_}x{sh_} {vc_} {pf_}{' ' + plan['hdr'] if plan['hdr'] else ''} -> "
                   f"{plan['mode']} {plan['vid_enc']} {plan['out_h'] or '?'}p"
                   f"{' tonemap' if plan['tonemap'] else ''} audio={plan['a_idx']}:{plan['aud']} "
                   f"t={o['t']:.2f} depart={plan['start']:.3f}"
                   f"{' (essai 2)' if attempt == 2 else ''} | {fp.name[:60]}")
        try:
            proc, tail, drain = _spawn_ffmpeg(plan["cmd"])
        except OSError as exc:
            for b in slots:
                b.release()
            _log_ascii(f"[stream] ffmpeg impossible a lancer : {exc}")
            g._cv_stream_result = 'ffmpeg_demarrage'
            return Response("ffmpeg est introuvable sur le serveur : conversion impossible.",
                            status=503, mimetype="text/plain; charset=utf-8")
        if not _register_stream(stream_key, proc, claim):
            for b in slots:
                b.release()
            return Response("Cette lecture a été remplacée par une demande plus récente.", status=409)
        first = _first_chunk(proc, _FIRST_BYTES_TIMEOUT)
        if first:
            break
        # ── Échec : ffmpeg n'a RIEN produit ──────────────────────────────────────
        timed_out = first is None
        g._cv_stream_result = 'ffmpeg_delai' if timed_out else 'ffmpeg_arret'
        _unregister_stream(stream_key, proc)
        _kill_proc(proc)
        for b in slots:
            b.release()
        slots = []
        drain.join(timeout=1.0)
        with _active_streams_lock:
            superseded = _stream_claims.get(stream_key) is not claim
        if superseded:
            return Response("Cette lecture a été remplacée par une demande plus récente.", status=409)
        _log_ascii(f"[stream] ECHEC ffmpeg (essai {attempt}, {plan['vid_enc']}, "
                   f"rc={proc.returncode}{', aucun octet en 20 s' if timed_out else ''}) : "
                   f"{fp.name[:60]} | " + " / ".join(list(tail)[-4:]))
        if timed_out:
            return Response("La conversion n'a pas démarré à temps (partage réseau trop lent "
                            "ou bloqué). Réessayez dans un instant.",
                            status=502, mimetype="text/plain; charset=utf-8")
        if not _read1(str(fp)):
            _readable_cache.pop(str(fp), None)
            _is_readable(fp)                 # journalise + mémorise le verdict (60 s)
            return Response(_UNREADABLE_MSG, status=502, mimetype="text/plain; charset=utf-8")
        if o.get("copy_only"):
            return Response("La copie vidéo a échoué. La lecture en mode compatible doit être choisie séparément.", status=422)
        nxt = _stream_plan(fp, o, force_sw=True, force_encode=True, force_audio=True,
                           allow_tonemap=False)
        if quality == "original" and not nxt["quality_preserved"]:
            return Response("La conversion à la résolution originale a échoué.", status=502)
        if attempt == 2 or nxt["sig"] in tried:
            return Response("Le serveur n'a pas réussi à convertir ce fichier pour la lecture "
                            "(erreur ffmpeg, détail dans le journal serveur).",
                            status=502, mimetype="text/plain; charset=utf-8")
        plan = nxt

    state = {"done": False}
    held = list(slots)

    def _cleanup():
        """Idempotent : fin normale, client parti, seek (flux remplacé) ou réponse jamais
        itérée (waitress appelle close()) — la session NVENC est TOUJOURS rendue."""
        if state["done"]:
            return
        state["done"] = True
        _unregister_stream(stream_key, proc)
        _kill_proc(proc)
        for b in held:
            b.release()

    def generate():
        ended = False
        reader = None
        try:
            yield first
            reader = media_stream.BoundedPipe(proc.stdout, disconnected=disconnected)
            while True:
                chunk = reader.next()
                if not chunk:
                    ended = True
                    break
                yield chunk
        except media_stream.ReadUnavailable as exc:
            _log_ascii(f"[stream] flux interrompu sans données : {exc} | {fp.name[:60]}")
        except (GeneratorExit, BrokenPipeError, ConnectionResetError, OSError):
            # Le client a coupé (seek, fermeture onglet…) : on sort proprement, surtout
            # PAS de remontée d'exception qui pourrait tuer le worker.
            pass
        finally:
            if ended:
                try:
                    rc = proc.wait(timeout=2)
                except Exception:
                    rc = None
                # Fin anormale EN COURS de flux (et pas un seek qui l'a remplacé) : trace.
                with _active_streams_lock:
                    current = _active_streams.get(stream_key) is proc
                if rc not in (0, None) and current:
                    _log_ascii(f"[stream] ffmpeg arrete en cours de flux (rc={rc}, "
                               f"{plan['vid_enc']}) : {fp.name[:60]} | "
                               + " / ".join(list(tail)[-4:]))
            _cleanup()
            if reader is not None:
                reader.close()

    h = dict(base_headers)
    disconnected = request.environ.get("waitress.client_disconnected")
    h.update(_stream_mode_headers(plan["mode"], plan["start"]))
    resp = Response(generate(), status=200, headers=h)
    resp.call_on_close(_cleanup)
    return resp


# ── Audio tracks (ffprobe) ────────────────────────────────────────────────────
_AUDIO_LANG_MAP = {
    "fra": "Français", "fre": "Français", "fr": "Français",
    "eng": "English",  "en":  "English",
    "spa": "Español",  "deu": "Deutsch",  "ita": "Italiano",
    "jpn": "日本語",    "por": "Português","rus": "Русский",
    "und": "Audio",
}

# Version/type badges that can appear in stream title tags
_AUDIO_TYPE_PATTERNS = [
    ("vff",  "VFF"), ("vf",   "VF"),  ("voa",  "VOA"),
    ("vost", "VOST"),("vostfr","VOSTFR"),("vo",  "VO"),
    ("version française française", "VFF"),
    ("version française", "VF"),
    ("version originale sous-titrée", "VOSTFR"),
    ("version originale", "VO"),
    ("dubbed", "Doublé"),
]

def _make_audio_label(lang: str, title: str, channels: int) -> str:
    lang_name = _AUDIO_LANG_MAP.get(lang.lower(), lang.upper() if lang and lang != "und" else "Audio")
    ch_label  = {6: "5.1", 8: "7.1", 2: "Stéréo", 1: "Mono"}.get(channels, f"{channels}ch")
    # Detect type badge from title
    type_badge = None
    title_l = title.lower().strip() if title else ""
    for pattern, badge in _AUDIO_TYPE_PATTERNS:
        if pattern in title_l:
            type_badge = badge
            break
    # If the title IS basically just the type badge (e.g. title="VF"), show badge first
    if type_badge and len(title_l) <= 10:
        parts = [type_badge, lang_name, ch_label]
    elif title and not type_badge:
        parts = [lang_name, title, ch_label]
    elif type_badge:
        parts = [type_badge, lang_name, ch_label]
    else:
        parts = [lang_name, ch_label]
    return " · ".join(parts)


@app.route("/api/audio-tracks")
def api_audio_tracks():
    """Pistes audio du fichier (sonde unique mise en cache — PLAY-10 : un échec n'est plus
    gardé à vie, le menu audio ne reste plus vide jusqu'au redémarrage).
    `default: true` = la piste jouée quand le client n'en choisit pas (0:a:0, PLAY-08) :
    le menu peut cocher CE QU'ON ENTEND. `codec`/`channels` en plus (champs ajoutés,
    les anciens clients les ignorent)."""
    path = request.args.get("path", "")
    if not path:
        return jsonify([])
    fp = Path(path)
    if not media_storage.exists(fp):
        return jsonify([])
    p = _probe_all(fp)
    eff = _pick_audio_idx(fp, None) if p["ok"] else None
    tracks = []
    for i, a in enumerate(p["audio"]):
        ch = a.get("channels") or 2
        tracks.append({"index": i, "lang": a.get("lang") or "und",
                       "label": _make_audio_label(a.get("lang") or "und", a.get("title") or "", ch),
                       "codec": a.get("codec", ""), "channels": ch, "default": i == eff})
    return jsonify(tracks)


# ── Skip segments (intro / credits via chapter markers) ──────────────────────
# (le cache mémoire d'origine a été remplacé par cache/segments.db : il repartait
#  de zéro à chaque redémarrage du serveur — cf. app/core/segments_db.py)

def _detect_skip_segments(fp: Path) -> dict:
    """Read semantic chapters, including precise post-credit markers.

    Probe failures stay retryable. Generic chapter names are never timestamps
    for an intro, and end credits take precedence over the word « générique ».
    """
    from app.core.segment_chapters import detect_chapters
    probe = subprocess.run(
        ["ffprobe", "-loglevel", "quiet", "-print_format", "json",
         "-show_chapters", "-show_format", str(fp)],
        capture_output=True, timeout=15,
        creationflags=(subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0),
    )
    if probe.returncode != 0:
        raise RuntimeError(f"ffprobe rc={probe.returncode}")
    data = json.loads(probe.stdout or b"{}")
    duration = float(data.get("format", {}).get("duration") or 0)
    return detect_chapters(data.get("chapters", []), duration)


_recap_jobs: set = set()   # fichiers dont l'heuristique récap tourne (anti-doublon)

def _detect_recap_heuristic(fp: Path):
    """DÉTECTION ÉLARGIE du récap (épisodes SANS marqueur de chapitre).
    Heuristique : un « Précédemment dans… » se termine quasi toujours par un FONDU
    AU NOIR dans les ~75 premières secondes (transition vers le titre/l'épisode).
    On lance ffmpeg blackdetect sur le début du fichier → premier noir net dans la
    fenêtre [10 s, 75 s] = fin probable du récap. Best-effort (peut rater / se tromper)."""
    proc = subprocess.run(
        [FFMPEG_PATH, "-hide_banner", "-nostats", "-t", "85", "-i", str(fp),
         "-vf", "blackdetect=d=0.20:pic_th=0.97:pix_th=0.10", "-an", "-sn", "-f", "null", "-"],
        capture_output=True, timeout=120, text=True,
        creationflags=(subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0),
    )
    # On LAISSE REMONTER les échecs (timeout, ffmpeg absent, partage tombé en cours) :
    # les confondre avec « pas de récap » condamnerait le fichier à ne plus jamais
    # être analysé (cf. `done()` qui considère 'none' comme définitif).
    if proc.returncode != 0:
        raise RuntimeError(f"ffmpeg rc={proc.returncode}")
    for m in re.finditer(r"black_start:([\d.]+)\s+black_end:([\d.]+)", proc.stderr or ""):
        bs, be = float(m.group(1)), float(m.group(2))
        if 10.0 <= bs <= 75.0:        # transition dans la fenêtre « fin de récap »
            return {"start": 0.0, "end": round(be, 2)}
    return None                       # ici seulement = analysé pour de vrai, rien trouvé


def _maybe_detect_recap_bg(fp: Path, key: str):
    """Lance l'heuristique récap EN FOND (ne bloque pas la réponse). Le récap
    apparaîtra à la lecture suivante de l'épisode (le temps de l'analyse)."""
    if key in _recap_jobs:
        return
    _recap_jobs.add(key)
    def _work():
        try:
            size = media_storage.stat(fp).st_size if media_storage.exists(fp) else 0
        except OSError:
            size = 0
        sdb = get_segments_db()
        try:
            r = _detect_recap_heuristic(fp)
            if r:
                # Le fondu au noir est la couche la plus FAIBLE (un noir à 30 s peut
                # être une simple transition de scène, pas une fin de récap). On la
                # publie tout juste au seuil pour ne pas régresser le bouton actuel,
                # et `source='black'` a le rang le plus bas : dès qu'une couche
                # sérieuse (sous-titres, empreinte audio) parle, elle l'écrase.
                sdb.put(key, "recap", r["start"], r["end"],
                        source="black", confidence=0.75, file_size=size)
            # Verdict ferme seulement si la taille est fiable (0 = stat() a échoué).
            sdb.mark(key, "recap_black",
                     ("ok" if r else "none") if size else "unreachable", file_size=size)
        except Exception as e:
            sdb.mark(key, "recap_black", "error", detail=str(e)[:200], file_size=size)
        finally:
            _recap_jobs.discard(key)
    threading.Thread(target=_work, daemon=True).start()

def _seg_or_none(d):
    """Ne garde que start/end pour le client (compat: l'APK installé lit ces 2 champs)."""
    if not d:
        return None
    return {"start": d["start"], "end": d["end"]}


@app.route("/api/skip-segments")
def api_skip_segments():
    """Return recap / intro / credits time ranges for the skip buttons.

    Les segments sont PERSISTÉS (cache/segments.db) : plus rien n'est perdu au
    redémarrage du serveur. Le GATE de publication s'applique : un segment sous
    le seuil de confiance n'est pas renvoyé (pas de bouton > faux bouton)."""
    from app.core.segment_chapters import VERSION, KINDS
    empty = dict.fromkeys(KINDS)
    path = request.args.get("path", "")
    if not path:
        return jsonify(empty)
    fp = Path(path)
    if not media_storage.exists(fp):
        return jsonify(empty)
    key = str(fp)
    try:
        size = media_storage.stat(fp).st_size
    except OSError:
        size = 0

    sdb = get_segments_db()
    # 1) Déjà analysé (chapitres) → on répond depuis la base, sans re-probe.
    if not sdb.done(key, VERSION, size):
        try:
            seg = _detect_skip_segments(fp)
        except Exception as e:
            # Échec (ffprobe absent, timeout, partage tombé) : on N'ENREGISTRE PAS
            # « rien trouvé », sinon le fichier ne serait jamais ré-analysé.
            seg = {}
            sdb.mark(key, VERSION, "error", detail=str(e)[:200], file_size=size)
        else:
            for kind in KINDS:
                s = seg.get(kind)
                if not s:
                    # Only invalidate obsolete chapter results for this file.
                    # Manual and audio fingerprints retain their own provenance.
                    sdb.drop_source(key, kind, "chapters")
                if s:
                    sdb.put(key, kind, s["start"], s["end"],
                            source="chapters", confidence=0.96, file_size=size)
            # Un verdict FERME exige une taille de fichier fiable (size=0 = stat()
            # a échoué → on retentera).
            sdb.mark(key, VERSION,
                     ("ok" if any(seg.get(k) for k in KINDS) else "none")
                     if size else "unreachable",
                     file_size=size)

    pub = sdb.segments(key, file_size=size)
    out = {k: _seg_or_none(pub.get(k)) for k in KINDS}

    out["segment_meta"] = {k: {"source": v["source"], "confidence": v["confidence"]}
                           for k, v in pub.items() if v}

    # Détection élargie : uniquement pour les ÉPISODES de série (le client passe
    # series=1) et si aucun récap connu → analyse blackdetect en fond, une seule
    # fois par fichier (le résultat est désormais gardé en base).
    if out["recap"] is None and request.args.get("series") == "1" \
            and not sdb.done(key, "recap_black", size):
        _maybe_detect_recap_bg(fp, key)
    return jsonify(out)


# ── Scènes post-génériques (liste curée par tmdb_id → nb de scènes) ──────────
_POST_CREDIT_SCENES = {
    1726: 1, 10138: 1, 10195: 1, 1771: 1, 24428: 2, 68721: 1, 76338: 2,
    100402: 2, 118340: 1, 99861: 1, 102899: 2, 271110: 2, 284052: 2,
    283995: 5, 315635: 2, 284053: 2, 284054: 2, 299536: 1, 363088: 2,
    299537: 2, 429617: 2, 566525: 2, 524434: 2, 634649: 2, 453395: 2,
    616037: 2, 505642: 1, 447365: 2, 609681: 1, 293660: 1, 383498: 2,
    533535: 1,                                   # Deadpool & Wolverine
    297802: 1, 287947: 2, 791373: 1, 436969: 2,  # DC
    285: 1, 166426: 1, 384018: 3, 385128: 1,     # Pirates, Fast & Furious
}

def _post_credits_from_keywords(tid: int):
    """Scène cachée d'après les MOTS-CLÉS TMDB déjà stockés (movies.keywords_json).
    Zéro appel réseau : les keywords sont récupérés au scan.

    `aftercreditsstinger`  = scène APRÈS le générique
    `duringcreditsstinger` = scène PENDANT le générique (mi-générique)

    Vérifié sur cette bibliothèque : les 37 films de la liste curée qu'on possède
    sont TOUS taggés → les keywords sont un sur-ensemble strict de la liste
    manuelle, et couvrent 200 films de plus. Un film NON taggé reste « inconnu »
    (TMDB est communautaire), jamais « pas de scène »."""
    if tid <= 0:
        return None
    try:
        row = get_cache()._conn().execute(
            "SELECT keywords_json FROM movies WHERE tmdb_id=? AND keywords_json NOT IN ('','[]','null')"
            " LIMIT 1", (tid,)).fetchone()
    except Exception:
        return None
    if not row:
        return None
    try:
        kws = json.loads(row["keywords_json"] or "[]")
    except Exception:
        return None
    kws = {str(k).lower() for k in kws}
    after  = "aftercreditsstinger"  in kws
    during = "duringcreditsstinger" in kws
    if not (after or during):
        return None
    return {"after": after, "during": during}


@app.route("/api/post-credits")
def api_post_credits():
    """Le film a-t-il une/des scène(s) cachée(s) après le générique ?

    Source 1 : liste curée à la main (fait autorité, avec le NOMBRE de scènes).
    Source 2 : mots-clés TMDB déjà en base → marche pour TOUT nouveau film ajouté,
               sans maintenance et sans appel réseau."""
    try:
        tid = int(request.args.get("tmdb_id") or 0)
    except Exception:
        tid = 0
    n  = _POST_CREDIT_SCENES.get(tid, 0)
    kw = _post_credits_from_keywords(tid)
    if not n and not kw:
        return jsonify({"tmdb_id": tid, "has_scene": False, "count": 0, "source": "unknown"})

    # Les deux sources sont COMPLÉMENTAIRES, aucune ne prime en bloc :
    #  - la liste curée connaît le NOMBRE de scènes (ex : 5 pour Les Gardiens 2) ;
    #  - les mots-clés savent OÙ elle est (pendant le générique vs après).
    # Ex : Avengers L'Ère d'Ultron est `during` SEUL — la liste curée disait « 1 »
    # sans préciser, et faisait donc attendre une scène de fin qui n'existe pas.
    after  = kw["after"]  if kw else True
    during = kw["during"] if kw else False
    if not (after or during):
        after = True
    return jsonify({
        "tmdb_id":  tid,
        "has_scene": True,
        "count":    max(n, 1),
        "kind":     "after" if after else "during",
        "after":    after,
        "during":   during,
        "source":   "curated+tmdb" if (n and kw) else ("curated" if n else "tmdb_keywords"),
    })


@app.route("/api/chapters")
def api_chapters():
    """Chapitres (MKV) pour la barre cliquable du lecteur — lus dans la sonde unique
    (_probe_all : un échec ffprobe n'est plus mémorisé à vie)."""
    path = request.args.get("path", "")
    if not path:
        return jsonify({"chapters": []})
    fp = Path(path)
    if not media_storage.exists(fp):
        return jsonify({"chapters": []})
    _ensure_thumb_grid(fp)                # le lecteur appelle ceci à chaque ouverture d'un film
    return jsonify({"chapters": list(_probe_all(fp)["chapters"])})


@app.route("/api/frame")
def api_frame():
    """Vignette d'une frame à l'instant t (chapitres + aperçu de seek). Cachée sur disque."""
    path = request.args.get("path", "")
    if not path:
        return abort(404)
    fp = Path(path)
    if not media_storage.exists(fp):
        return abort(404)
    try:
        t = max(0.0, float(request.args.get("t", "0")))
    except Exception:
        t = 0.0
    try:
        w = max(80, min(int(request.args.get("w", "240")), 480))
    except Exception:
        w = 240
    import hashlib as _hl
    cache_dir = BASE / "cache" / "frames"
    cache_dir.mkdir(parents=True, exist_ok=True)
    # Pas de fp.resolve() : c'est un accès disque/réseau à CHAQUE vignette, et le chemin a déjà
    # été validé par _media_access_guard.
    cache_fp = _frame_path(fp, t, w)
    if not cache_fp.exists():
        _ensure_thumb_grid(fp)            # 1er survol de ce film : prépare TOUTES les vignettes
        if not _make_frame(fp, t, w, cache_fp):
            return abort(404)
    else:
        # Vignette resservie : on rafraîchit sa date → le ménage (> 30 j / 500 Mo)
        # purge les vignettes OUBLIÉES, pas celles qu'on regarde. Au plus une fois par jour
        # et par vignette : avant, chaque survol réécrivait les métadonnées du fichier.
        try:
            if time.time() - cache_fp.stat().st_mtime > 86400:
                os.utime(cache_fp, None)
        except OSError:
            pass
    return send_file(str(cache_fp), mimetype="image/jpeg", max_age=86400, conditional=True)


def _frame_path(fp: Path, t: float, w: int) -> Path:
    """Chemin de cache d'une vignette (même clé pour /api/frame et la grille préparée)."""
    import hashlib as _hl
    d = BASE / "cache" / "frames"
    return d / (_hl.md5(f"{fp}|{int(t)}|{w}".encode()).hexdigest() + ".jpg")


# ── Grille de vignettes PRÉPARÉE (survol de la barre = instantané) ─────────────────────────
# Une extraction à la demande coûte 0,2 à 0,7 s (processus ffmpeg, ouverture du fichier, disque) :
# impossible d'être « instantané » en survolant. On prépare donc, en tâche de fond et à très basse
# priorité, UNE vignette toutes les 5 s pour tout le film dès qu'on l'ouvre : le survol ne fait
# plus que relire un petit JPEG (4-30 ms). Coût mesuré : 1 à 2 minutes de lecture du fichier par
# film (en 3 tronçons parallèles : ~3× moins), 4 à 7 Mo de cache, une seule fois par film.
_GRID_STEP = 5
_GRID_W = 240
_GRID_CHUNKS = 3
_grid_queue: "queue.Queue" = queue.Queue(maxsize=8)
_grid_seen: set = set()                  # films déjà mis en file / préparés dans cette session
_grid_lock = threading.Lock()
_grid_thread = None


def _grid_marker(fp: Path, sig) -> Path:
    import hashlib as _hl
    return BASE / "cache" / "frames" / "_grids" / (_hl.md5(f"{fp}|{sig}".encode()).hexdigest() + ".done")


def _ensure_thumb_grid(fp: Path) -> None:
    """Met le film en file de préparation (sans bloquer, sans doublon). Silencieux si impossible."""
    global _grid_thread
    try:
        sig = _file_sig(fp)
        marker = _grid_marker(fp, sig)
        key = (str(fp), sig)
        with _grid_lock:
            if key in _grid_seen:
                return
            if marker.exists():
                _grid_seen.add(key)
                return
            try:
                _grid_queue.put_nowait((fp, sig, marker))
            except queue.Full:
                return
            _grid_seen.add(key)
            if _grid_thread is None or not _grid_thread.is_alive():
                _grid_thread = threading.Thread(target=_grid_worker, daemon=True, name="cv-thumb-grid")
                _grid_thread.start()
    except Exception:
        pass


def _grid_worker() -> None:
    while True:
        try:
            fp, sig, marker = _grid_queue.get(timeout=120)
        except queue.Empty:
            return                       # plus rien à faire : le thread s'éteint, il sera relancé
        try:
            _grid_build(fp, marker)
        except Exception as exc:
            _log_ascii(f"[vignettes] {fp.name[:50]} : {exc}")


def _grid_build(fp: Path, marker: Path) -> None:
    import shutil as _sh
    dur = _probe_duration(fp)
    if not dur or dur < 60 or not media_storage.exists(fp):
        return
    root = BASE / "cache" / "frames"
    tmp = root / ("_tmp_" + marker.stem)
    _sh.rmtree(tmp, ignore_errors=True)
    tmp.mkdir(parents=True, exist_ok=True)
    chunk = int(-(-dur // _GRID_CHUNKS) // _GRID_STEP + 1) * _GRID_STEP      # multiple de 5 s
    jobs = [(c, c * chunk) for c in range(_GRID_CHUNKS) if c * chunk < dur]
    cflags = (subprocess.CREATE_NO_WINDOW | getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)) \
        if os.name == "nt" else 0
    t0 = time.time()
    ok = []

    def _run(c: int, start: int) -> None:
        cmd = [FFMPEG_PATH, "-y", "-loglevel", "quiet", "-skip_frame", "nokey", "-ss", str(start),
               "-t", str(chunk), "-i", str(fp), "-an", "-sn", "-dn",
               "-vf", f"fps=1/{_GRID_STEP},scale={_GRID_W}:-2:flags=fast_bilinear",
               "-q:v", "5", str(tmp / f"c{c}_%05d.jpg")]
        proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, creationflags=cflags)
        try:                              # disque en arrière-plan : le film en cours de lecture passe d'abord
            import psutil
            p = psutil.Process(proc.pid)
            p.ionice(psutil.IOPRIO_VERYLOW)
        except Exception:
            pass
        try:
            proc.wait(timeout=1800)
            if proc.returncode == 0:
                ok.append(c)
        except Exception:
            proc.kill()

    threads = [threading.Thread(target=_run, args=j, daemon=True) for j in jobs]
    for th in threads:
        th.start()
    for th in threads:
        th.join()
    if len(ok) != len(jobs):
        _sh.rmtree(tmp, ignore_errors=True)
        return                            # tronçon en échec : pas de marqueur, nouvel essai plus tard
    moved = 0
    for c, start in jobs:
        for f in sorted(tmp.glob(f"c{c}_*.jpg")):
            idx = int(f.stem.split("_")[1]) - 1
            t = start + idx * _GRID_STEP
            if t >= dur:
                continue
            dest = _frame_path(fp, t, _GRID_W)
            if not dest.exists():         # une vignette précise déjà demandée a priorité
                os.replace(f, dest)
                moved += 1
    _sh.rmtree(tmp, ignore_errors=True)
    marker.parent.mkdir(parents=True, exist_ok=True)
    marker.write_text(str(moved), encoding="utf-8")
    _log_ascii(f"[vignettes] {fp.name[:50]} : {moved} vignettes prêtes en {time.time() - t0:.0f} s")


# Vignettes de la barre de lecture : en survolant, le lecteur en demande une par tranche de 5 s,
# souvent 5 à 10 d'affilée. Sans garde-fou chacune lançait son propre ffmpeg (sans limite, avec
# décodage depuis l'image-clé jusqu'à t) et ces processus concurrençaient le film en cours.
_FRAME_SEM = threading.BoundedSemaphore(3)       # 3 extractions simultanées au plus
_frame_inflight: dict = {}                       # clé de cache -> Event (anti-doublon)
_frame_lock = threading.Lock()


def _make_frame(fp: Path, t: float, w: int, out: Path) -> bool:
    """Fabrique la vignette `out`. Renvoie True si le fichier existe ensuite."""
    with _frame_lock:
        ev = _frame_inflight.get(out)
        mine = ev is None
        if mine:
            ev = _frame_inflight[out] = threading.Event()
    if not mine:                         # même vignette déjà en cours : on attend la même
        ev.wait(15)
        return out.exists()
    try:
        if not _FRAME_SEM.acquire(timeout=8):
            return False                 # file saturée : le lecteur gardera la vignette précédente
        try:
            tmp = out.with_name(out.stem + f".{os.getpid()}.{threading.get_ident()}.tmp.jpg")
            cflags = (subprocess.CREATE_NO_WINDOW | getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)) \
                if os.name == "nt" else 0
            # -skip_frame nokey + -noaccurate_seek : on prend l'image-clé la plus proche AVANT t, sans
            # décoder les images intermédiaires (mesuré : 4K HEVC 1259 → 318 ms, 1080p HEVC 452 → 119 ms).
            # L'écart avec l'instant exact est de quelques secondes au plus : invisible dans un aperçu.
            subprocess.run(
                [FFMPEG_PATH, "-y", "-loglevel", "quiet", "-skip_frame", "nokey", "-noaccurate_seek",
                 "-ss", f"{t:.3f}", "-i", str(fp), "-an", "-sn", "-dn", "-frames:v", "1", "-q:v", "5",
                 "-vf", f"scale={w}:-2:flags=fast_bilinear", str(tmp)],
                capture_output=True, timeout=12, creationflags=cflags)
            if not (tmp.exists() and tmp.stat().st_size > 0):
                # Source sans image-clé exploitable à cet endroit : repli sur l'extraction précise.
                subprocess.run(
                    [FFMPEG_PATH, "-y", "-loglevel", "quiet", "-ss", f"{t:.3f}", "-i", str(fp), "-an", "-sn",
                     "-dn", "-frames:v", "1", "-q:v", "5", "-vf", f"scale={w}:-2:flags=fast_bilinear", str(tmp)],
                    capture_output=True, timeout=15, creationflags=cflags)
            if tmp.exists() and tmp.stat().st_size > 0:
                os.replace(tmp, out)     # atomique : jamais de JPEG à moitié écrit servi
            else:
                try: tmp.unlink()
                except OSError: pass
        except Exception:
            pass                         # disque lent / fichier illisible : 404 (la carte garde son backdrop)
        finally:
            _FRAME_SEM.release()
    finally:
        with _frame_lock:
            _frame_inflight.pop(out, None)
        ev.set()
    return out.exists()


# ── Duration (ffprobe) ────────────────────────────────────────────────────────
@app.route("/api/duration")
def api_duration():
    """Durée réelle en secondes (0 = inconnue) — même sonde et même cache que le
    lecteur et le HLS (avant : un 2e ffprobe, une 2e clé, un échec gardé à vie)."""
    path = request.args.get("path", "")
    if not path:
        return jsonify({"duration": 0})
    fp = Path(path)
    if not media_storage.exists(fp):
        return jsonify({"duration": 0})
    return jsonify({"duration": _probe_duration(fp)})


# ── Subtitles list ────────────────────────────────────────────────────────────
_SUB_EXTS = {".srt", ".vtt", ".ass", ".ssa", ".sub", ".smi"}

# Every ISO 639-1 (2-char) and ISO 639-2 (3-char) code we know
_LANG_LABELS: dict[str, str] = {
    "fra": "Français",    "fre": "Français",    "fr":  "Français",
    "vf":  "Français",    "vff": "Français VF", "vfi": "Français VFI",
    "eng": "English",     "en":  "English",
    "vo":  "VO",          "vost":"VOST",
    "deu": "Deutsch",     "ger": "Deutsch",      "de":  "Deutsch",
    "spa": "Español",     "es":  "Español",
    "ita": "Italiano",    "it":  "Italiano",
    "por": "Português",   "pt":  "Português",
    "jpn": "日本語",       "ja":  "日本語",
    "kor": "한국어",       "ko":  "한국어",
    "zho": "中文",        "chi": "中文",         "zh":  "中文",
    "cmn": "中文 (Mandarin)",
    "ara": "العربية",     "ar":  "العربية",
    "rus": "Русский",     "ru":  "Русский",
    "nld": "Nederlands",  "dut": "Nederlands",   "nl":  "Nederlands",
    "pol": "Polski",      "pl":  "Polski",
    "tur": "Türkçe",      "tr":  "Türkçe",
    "swe": "Svenska",     "sv":  "Svenska",
    "nor": "Norsk",       "nob": "Norsk",        "nb":  "Norsk",
    "dan": "Dansk",       "da":  "Dansk",
    "fin": "Suomi",       "fi":  "Suomi",
    "heb": "עברית",       "he":  "עברית",
    "hin": "हिन्दी",      "hi":  "हिन्दी",
    "tha": "ภาษาไทย",     "th":  "ภาษาไทย",
    "vie": "Tiếng Việt",  "vi":  "Tiếng Việt",
    "ind": "Bahasa Indonesia", "id": "Bahasa Indonesia",
    "ukr": "Українська",  "uk":  "Українська",
    "ces": "Čeština",     "cze": "Čeština",      "cs":  "Čeština",
    "hun": "Magyar",      "hu":  "Magyar",
    "ron": "Română",      "rum": "Română",       "ro":  "Română",
    "hrv": "Hrvatski",    "hr":  "Hrvatski",
    "cat": "Català",      "ca":  "Català",
    "slk": "Slovenčina",  "slo": "Slovenčina",   "sk":  "Slovenčina",
    "bul": "Български",   "bg":  "Български",
    "srp": "Srpski",      "sr":  "Srpski",
    "ell": "Ελληνικά",    "gre": "Ελληνικά",     "el":  "Ελληνικά",
    "lat": "Latin",
    "msa": "Bahasa Melayu", "may": "Bahasa Melayu", "ms": "Bahasa Melayu",
    "ces": "Čeština",
}

# Codecs ffmpeg CANNOT convert to WebVTT (image-based)
_IMAGE_SUB_CODECS = {
    "hdmv_pgs_subtitle", "pgssub",
    "dvd_subtitle", "dvdsub",
    "xsub", "dvb_subtitle",
}

def _sub_lang_label(code: str) -> str:
    """Return display label for an ISO language code or subtitle filename stem."""
    k = code.lower().strip()
    if k in _LANG_LABELS:
        return _LANG_LABELS[k]
    if k[:3] in _LANG_LABELS:          # try 3-char prefix
        return _LANG_LABELS[k[:3]]
    if k[:2] in _LANG_LABELS:          # try 2-char prefix
        return _LANG_LABELS[k[:2]]
    # Filename stem fallback: strip common separators and try fragments
    for sep in (".", "_", "-", " "):
        for part in k.split(sep):
            if part in _LANG_LABELS:
                return _LANG_LABELS[part]
    return code                          # unknown → return raw code


@app.route("/api/subtitles")
def api_subtitles():
    """List ALL subtitle files alongside the video + ALL embedded text subtitle streams."""
    path = request.args.get("path", "")
    if not path:
        return jsonify([])
    fp = Path(path)
    if not media_storage.exists(fp):
        return jsonify([])
    parent = fp.parent
    stem   = fp.stem.lower()
    subs   = []
    seen_urls: set[str] = set()

    # ── Pre-generated Whisper SDH subtitles from D:\Sous-titres\ ─────────────
    def _whisper_vtt_path(video: Path) -> "Path | None":
        """Maps UNC NAS path → G:/Sous-titres/share/.../file.fr.sdh.vtt"""
        drive = video.drive  # e.g. \\192.168.1.50\Films
        if not drive:
            return None
        share_name = drive.rstrip('\\').rsplit('\\', 1)[-1]  # e.g. Films, Series1
        rel = video.relative_to(video.anchor)  # e.g. 2015\Movie.mkv
        return Path(r"D:\Sous-titres") / share_name / rel.parent / (rel.stem + ".fr.sdh.vtt")

    try:
        w_vtt = _whisper_vtt_path(fp)
        if w_vtt and media_storage.exists(w_vtt):
            enc = urllib.parse.quote(str(w_vtt), safe="")
            url = f"/api/subtitle?path={enc}"
            seen_urls.add(url)
            subs.append({
                "path":   str(w_vtt),
                "name":   w_vtt.name,
                "label":  "Français (Whisper SDH)",
                "url":    url,
                "forced": False,
                "whisper": True,
            })
    except Exception:
        pass

    # ── External subtitle files ───────────────────────────────
    # Scan the video's directory + common subtitle subdirectories
    _SUB_DIRS = {}
    try:
        for raw in media_storage.subtitle_files(fp):
            subtitle = Path(raw)
            _SUB_DIRS.setdefault(subtitle.parent, []).append(subtitle)
        for sub_dir, files in _SUB_DIRS.items():
          for f in sorted(files):
            if f.suffix.lower() not in _SUB_EXTS:
                continue
            fl = f.stem.lower()
            # For the video directory: match by stem similarity
            # For subtitle subdirectories: include all files (they're there intentionally)
            if sub_dir == parent:
                if stem[:20] not in fl and stem.replace(" ", ".").replace(" ", "_")[:20] not in fl:
                    first_word = stem.split()[0] if " " in stem else stem.split(".")[0]
                    if len(first_word) < 4 or first_word not in fl:
                        continue
            enc = urllib.parse.quote(str(f), safe="")
            url = f"/api/subtitle?path={enc}"
            if url in seen_urls:
                continue
            seen_urls.add(url)
            # Build a rich label from the filename stem
            base_label = _sub_lang_label(f.stem)
            fl_l = fl.lower()
            quals = []
            if "forced" in fl_l or "force" in fl_l:
                quals.append("Forcé")
            if "sdh" in fl_l or "hi." in fl_l or ".hi" in fl_l or "hearing" in fl_l:
                quals.append("SDH")
            if "cc" in fl_l.split(".") or "cc" in fl_l.split("_"):
                quals.append("CC")
            rich_label = base_label
            if quals:
                rich_label = base_label + " (" + ", ".join(quals) + ")"
            subs.append({
                "path":   str(f),
                "name":   f.name,
                "label":  rich_label,
                "url":    url,
                "forced": "Forcé" in quals,
            })
    except Exception:
        pass

    # ── Embedded subtitle streams (MKV / MP4 / etc.) ──────────
    try:
        probe = subprocess.run(
            ["ffprobe", "-loglevel", "quiet", "-select_streams", "s",
             "-show_entries",
             "stream=index,codec_name,disposition:stream_tags=language,title",
             "-of", "json", str(fp)],
            capture_output=True, timeout=15
        )
        data = json.loads(probe.stdout or b"{}")
        for s in data.get("streams", []):
            codec = s.get("codec_name", "").lower()
            if codec in _IMAGE_SUB_CODECS:
                continue              # skip image-based subs (PGS, DVDSUB…)
            idx   = s.get("index")
            tags  = s.get("tags", {})
            disp  = s.get("disposition", {})
            lang  = tags.get("language", "").strip()
            title = tags.get("title",    "").strip()
            forced = bool(disp.get("forced", 0))
            hi     = bool(disp.get("hearing_impaired", 0))
            # Build base label from language code
            if lang and lang.lower() not in ("und", ""):
                base = _sub_lang_label(lang)
            else:
                base = f"Piste {idx}"
            # Detect forced/SDH from title string too
            title_l = title.lower()
            if not forced and ("forced" in title_l or "forc" in title_l):
                forced = True
            if not hi and ("sdh" in title_l or "hearing" in title_l or "malentendant" in title_l):
                hi = True
            # Build qualifier suffix
            quals = []
            if forced: quals.append("Forcé")
            if hi:     quals.append("SDH")
            # If title has extra info beyond lang/forced/sdh, include it
            title_clean = title
            for kw in ("forced", "forcé", "sdh", "hearing impaired",
                       "malentendant", lang, lang.upper()):
                title_clean = title_clean.replace(kw, "").replace(kw.upper(), "").strip(" -.,[]()")
            title_clean = title_clean.strip()
            parts = [base]
            if title_clean and title_clean.lower() not in (base.lower(), ""):
                parts.append(title_clean)
            if quals:
                parts.append("(" + ", ".join(quals) + ")")
            label = " ".join(parts)
            venc = urllib.parse.quote(str(fp), safe="")
            url  = f"/api/subtitle?vpath={venc}&stream={idx}"
            if url in seen_urls:
                continue
            seen_urls.add(url)
            subs.append({
                "path":     None,
                "name":     label,
                "label":    label,
                "url":      url,
                "embedded": True,
                "forced":   forced,
            })
    except Exception:
        pass

    # Sous-titres GÉNÉRÉS PAR IA (contrat A1) : toujours proposés EN DERNIER — transcription
    # Whisper du son du fichier, à la demande (utile surtout quand il n'y a aucune piste).
    try:
        if _whisper.available():
            enc = urllib.parse.quote(str(fp), safe="")
            subs.append({"path": None, "name": "Générés par IA", "label": "Générés par IA",
                         "url": f"/api/subtitle/ai?path={enc}", "embedded": False,
                         "forced": False, "ai": True})
    except Exception:
        pass

    # À DISTANCE, les <track>/ExoPlayer chargent ces URL sans en-tête : on y recopie le
    # jeton de la requête (contrat C1). Sur le LAN, URL inchangées.
    _tk = _request_token() if _is_remote_request() else ""
    if _tk:
        _tkq = "&tk=" + urllib.parse.quote(_tk, safe="")
        for s in subs:
            if s.get("url"):
                s["url"] += _tkq
    return jsonify(subs)


# ── Subtitle serve (convert to WebVTT) ───────────────────────────────────────
def _srt_to_vtt(text: str) -> str:
    """Convert SRT text to WebVTT (pure Python, handles BOM)."""
    import re as _re
    text = text.lstrip("\ufeff").lstrip("\xff\xfe")   # strip BOM
    # Replace SRT comma millis separator with VTT period
    text = _re.sub(r"(\d{1,2}:\d{2}:\d{2}),(\d{3})", r"\1.\2", text)
    return "WEBVTT\n\n" + text.strip() + "\n"


# ── Sous-titres INTÉGRÉS : extraction UNE fois, en cache disque (PLAY-07) ─────────
# Avant : chaque demande relançait `ffmpeg -i film.mkv -map 0:N -f webvtt` — ffmpeg
# doit démuxer TOUT le fichier (paquets entrelacés) à travers le partage SMB, délai
# 30 s → 500 sur les gros films, rien en cache, et l'APK lançait ça pour TOUTES les
# pistes en parallèle à chaque épisode (N lectures intégrales pendant la mise en
# tampon). Désormais :
#  - UNE seule passe ffmpeg extrait TOUTES les pistes texte du fichier ;
#  - résultat dans cache/subs/<md5(chemin|taille|mtime)>_<index>.vtt (fichier remplacé
#    = nouvelle clé), écrit en .part puis renommé (atomique) ;
#  - N requêtes simultanées = UNE extraction (les autres attendent la même) ; 2
#    extractions max en parallèle sur le serveur ; plafond 15 min au lieu de 30 s ;
#  - la requête attend jusqu'à 20 s (anciens clients servis comme avant), puis répond
#    202 + Retry-After: 3 (corps = WebVTT vide) — les nouveaux clients réessaient.
_SUBS_DIR = BASE / "cache" / "subs"
_SUB_EXTRACT_SEM = threading.BoundedSemaphore(2)
_SUB_EXTRACT_MAX_S = 15 * 60
_SUB_WAIT_S = 20.0
_SUB_JOB_KEEP_S = 600.0
_SUBS_MAX_FILES = 20000          # pistes WebVTT (~50 Ko) : ~1 Go au pire, prêtes d'avance
_sub_jobs: dict = {}              # base → {"ev", "failed", "done", "ts"}
_sub_jobs_lock = threading.Lock()


def _sub_base(vp: Path, sig) -> str:
    import hashlib
    return hashlib.md5(f"{vp}|{sig[0]}|{sig[1]}".encode("utf-8")).hexdigest()


def _sub_file(base: str, idx: int) -> Path:
    return _SUBS_DIR / f"{base}_{idx}.vtt"


def _vtt_response(f: Path, etag: str):
    """Piste en cache → réponse revalidable (ETag) : 304 si le client l'a déjà."""
    try:
        data = f.read_bytes()
        os.utime(f, None)                  # la purge garde les pistes récemment servies
    except OSError:
        return abort(404)
    resp = Response(data, mimetype="text/vtt; charset=utf-8")
    resp.set_etag(etag)
    # no-cache = revalider à chaque fois (304 quasi gratuit) : l'URL ne change pas si le
    # film est remplacé au même chemin, l'ETag, si.
    resp.headers["Cache-Control"] = "no-cache"
    resp.headers["Access-Control-Allow-Origin"] = "*"
    return resp.make_conditional(request)


def _sub_run_extract(vp: Path, base: str, idxs: list) -> bool:
    """Une passe ffmpeg → une sortie WebVTT par piste (index ABSOLUS 0:N, ceux publiés
    par /api/subtitles). True si ffmpeg a réussi."""
    tmps = {i: _SUBS_DIR / f"{base}_{i}.part" for i in idxs}
    cmd = ["ffmpeg", "-hide_banner", "-nostdin", "-nostats", "-loglevel", "error", "-y",
           "-i", str(vp)]
    for i in idxs:
        # -flush_packets 1 : chaque réplique est écrite AUSSITÔT dans le .part → le lecteur
        # affiche le début du film pendant que la fin du fichier est encore lue (réseau).
        cmd += ["-map", f"0:{i}", "-c:s", "webvtt", "-flush_packets", "1", "-f", "webvtt", str(tmps[i])]
    try:
        r = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.PIPE, timeout=_SUB_EXTRACT_MAX_S)
        rc, err = r.returncode, (r.stderr or b"")
    except subprocess.TimeoutExpired:
        rc, err = None, b"delai depasse"
    except Exception as exc:
        rc, err = None, str(exc).encode("utf-8", "replace")
    ok = rc == 0
    for i, tmp in tmps.items():
        try:
            if ok and tmp.exists():
                os.replace(tmp, _sub_file(base, i))
            elif tmp.exists():
                tmp.unlink()
        except OSError:
            pass
    if not ok:
        _log_ascii(f"[sous-titres] ECHEC extraction pistes {idxs} (rc={rc}) : {vp.name[:60]} | "
                   + err.decode("utf-8", "replace").strip()[-300:])
    return ok


def _subs_gc():
    try:
        files = sorted(_SUBS_DIR.glob("*.vtt"), key=lambda f: f.stat().st_mtime)
        extra = len(files) - _SUBS_MAX_FILES
        if extra > 0:
            for f in files[:extra + _SUBS_MAX_FILES // 10]:
                try:
                    f.unlink()
                except OSError:
                    pass
    except Exception:
        pass


def _sub_extract_job(vp: Path, base: str, idxs: list, job: dict):
    try:
        _SUBS_DIR.mkdir(parents=True, exist_ok=True)
        with _SUB_EXTRACT_SEM:
            todo = [i for i in idxs if not _sub_file(base, i).exists()]
            if todo and not _sub_run_extract(vp, base, todo) and len(todo) > 1:
                # Une piste exotique fait échouer toute la passe : on isole piste par piste.
                for i in todo:
                    if not _sub_file(base, i).exists():
                        _sub_run_extract(vp, base, [i])
            job["failed"].update(i for i in idxs if not _sub_file(base, i).exists())
    except Exception as exc:
        _log_ascii(f"[sous-titres] extraction : {exc}")
        job["failed"].update(idxs)
    finally:
        job["ts"] = time.time()
        job["done"] = True
        job["ev"].set()
        _subs_gc()


def _sub_job(vp: Path, base: str, idxs: list, idx: int) -> dict:
    """Extraction en cours (ou récente) pour ce fichier, sinon en lance une."""
    now = time.time()
    with _sub_jobs_lock:
        for k, j in list(_sub_jobs.items()):
            if j["done"] and now - j["ts"] > _SUB_JOB_KEEP_S:
                _sub_jobs.pop(k, None)
        j = _sub_jobs.get(base)
        # Terminée mais piste absente et pas en échec (purgée entre-temps) → on relance.
        if j and (not j["done"] or idx in j["failed"]):
            return j
        j = {"ev": threading.Event(), "failed": set(), "done": False, "ts": now}
        _sub_jobs[base] = j
    threading.Thread(target=_sub_extract_job, args=(vp, base, list(idxs), j),
                     daemon=True).start()
    return j


def _serve_embedded_sub(vp: Path, idx: int):
    sig = _file_sig(vp)
    if sig is None:
        return abort(404)
    base = _sub_base(vp, sig)
    f = _sub_file(base, idx)
    etag = f"{base}_{idx}"
    if f.exists():
        return _vtt_response(f, etag)
    if not _is_readable(vp):
        return Response(_UNREADABLE_MSG, status=502, mimetype="text/plain; charset=utf-8")
    p = _probe_all(vp)
    subs = {s["index"]: s["codec"] for s in p["subs"]} if p["ok"] else {}
    if subs and idx not in subs:
        return abort(404)
    if subs.get(idx) in _IMAGE_SUB_CODECS:
        # Piste image (PGS, VobSub…) : pas convertible en texte — WebVTT vide, comme avant.
        resp = Response("WEBVTT\n\n", mimetype="text/vtt; charset=utf-8")
        resp.headers["Access-Control-Allow-Origin"] = "*"
        return resp
    idxs = sorted(i for i, c in subs.items() if c not in _IMAGE_SUB_CODECS)
    if idx not in idxs:
        idxs.append(idx)
    job = _sub_job(vp, base, idxs, idx)
    if not (job["done"] and idx in job["failed"]):
        job["ev"].wait(_SUB_WAIT_S)
    if f.exists():
        return _vtt_response(f, etag)
    # 502 seulement si CETTE piste a réellement échoué. Une extraction terminée qui ne la
    # visait pas (sonde en échec au 1er appel → job lancé pour une autre piste seule, ou
    # piste purgée entre-temps) n'est pas un échec : 202, et le prochain appel la relance.
    if job["done"] and idx in job["failed"]:
        return Response("Cette piste de sous-titres n'a pas pu être extraite du fichier.",
                        status=502, mimetype="text/plain; charset=utf-8",
                        headers={"Access-Control-Allow-Origin": "*"})
    # Toujours en cours (gros fichier lu à travers le réseau) : on rend la main — avec les
    # répliques DÉJÀ extraites (le .part grandit au fil de la lecture du fichier) : le
    # client les affiche tout de suite et redemande la suite (X-Subtitle-Upto = fin de la
    # dernière réplique reçue, en secondes).
    body, upto = "WEBVTT\n\n", 0.0
    part = _SUBS_DIR / f"{base}_{idx}.part"
    try:
        if part.exists() and part.stat().st_size > 16:
            txt = part.read_bytes().decode("utf-8", "replace")
            cut = txt.rfind("\n\n")                 # dernière réplique COMPLÈTE seulement
            if cut > 0 and "-->" in txt[:cut]:
                body = txt[:cut] + "\n\n"
                m = _VTT_LAST_END.findall(body[-600:])
                if m:
                    h, mi, s = m[-1]
                    upto = int(h or 0) * 3600 + int(mi) * 60 + float(s)
    except OSError:
        pass
    resp = Response(body, status=202, mimetype="text/vtt; charset=utf-8")
    resp.headers["Retry-After"] = "3"
    resp.headers["X-Subtitle-Status"] = "partial" if upto else "pending"
    resp.headers["X-Subtitle-Upto"] = f"{upto:.1f}"
    resp.headers["Cache-Control"] = "no-store"
    resp.headers["Access-Control-Allow-Origin"] = "*"
    resp.headers["Access-Control-Expose-Headers"] = "Retry-After, X-Subtitle-Status, X-Subtitle-Upto"
    return resp


_VTT_LAST_END = re.compile(r"-->\s*(?:(\d+):)?(\d{1,2}):(\d{1,2}(?:\.\d+)?)")


# ── Sous-titres PRÊTS D'AVANCE ────────────────────────────────────────────────
# Extraire une piste intégrée oblige ffmpeg à lire TOUT le fichier à travers le réseau :
# plusieurs minutes pour un gros MKV, d'où des sous-titres « qui ne marchent pas » la
# première fois. En fond, quand personne ne regarde : on extrait d'avance les pistes
# texte des titres EN COURS (et des 2 épisodes suivants), puis des ajouts récents.
# Une extraction à la fois, pause dès qu'une lecture transcodée démarre.
# CV_NO_SUBS_PREFETCH=1 pour couper.
def _subs_prefetch_candidates(limit: int = 120) -> list:
    out, seen = [], set()

    def add(fp):
        if fp and fp not in seen:
            seen.add(fp); out.append(fp)
    try:
        u = get_user_db()._conn()
        rows = u.execute("""SELECT file_path, MAX(updated_at) AS t FROM user_progress
                            WHERE position > 60 GROUP BY file_path ORDER BY t DESC LIMIT 40""").fetchall()
        prog = [r["file_path"] for r in rows]
    except Exception:
        prog = []
    conn = get_cache()._conn()
    for fp in prog:
        add(fp)
        try:
            e = conn.execute("SELECT show_key, season_number, episode_number FROM episodes WHERE file_path=?",
                             (fp,)).fetchone()
            if e:
                for n in conn.execute("""SELECT file_path FROM episodes WHERE show_key=? AND COALESCE(missing,0)=0
                        AND (season_number > ? OR (season_number = ? AND episode_number > ?))
                        ORDER BY season_number, episode_number LIMIT 2""",
                        (e["show_key"], e["season_number"], e["season_number"], e["episode_number"])).fetchall():
                    add(n["file_path"])
        except Exception:
            pass
    since = time.time() - 21 * 86400
    try:
        for r in conn.execute("""SELECT file_path, added_at FROM movies WHERE COALESCE(missing,0)=0 AND added_at>=?
                                 UNION ALL
                                 SELECT file_path, added_at FROM episodes WHERE COALESCE(missing,0)=0 AND added_at>=?
                                 ORDER BY added_at DESC LIMIT 80""", (since, since)).fetchall():
            add(r["file_path"])
    except Exception:
        pass
    return out[:limit]


def _subs_prefetch_one(fp: str) -> int:
    """Extrait d'avance les pistes texte manquantes d'un fichier. Renvoie le nombre de
    pistes désormais prêtes (0 si rien à faire / illisible)."""
    vp = Path(fp)
    sig = _file_sig(vp)
    if sig is None or vp.suffix.lower() not in (".mkv", ".mp4", ".m4v", ".mov", ".webm", ".avi", ".ts", ".m2ts"):
        return 0
    base = _sub_base(vp, sig)
    p = _probe_all(vp)
    if not p.get("ok"):
        return 0
    idxs = sorted(s["index"] for s in p["subs"] if s.get("codec") not in _IMAGE_SUB_CODECS)
    todo = [i for i in idxs if not _sub_file(base, i).exists()]
    if not todo or not _is_readable(vp, log=False):
        return 0
    job = _sub_job(vp, base, idxs, todo[0])
    job["ev"].wait(_SUB_EXTRACT_MAX_S)
    return sum(1 for i in idxs if _sub_file(base, i).exists())


def start_subs_prefetch():
    if os.environ.get("CV_NO_SUBS_PREFETCH") == "1" or os.environ.get("CV_NO_AUTOPILOT") == "1":
        return

    def _loop():
        time.sleep(240)                                   # laisse démarrer le reste
        while True:
            done = ready = 0
            try:
                for fp in _subs_prefetch_candidates():
                    while _background_should_yield():     # lecture directe et transcodée prioritaires
                        time.sleep(30)
                    n = _subs_prefetch_one(fp)
                    if n:
                        done += 1; ready += n
                        time.sleep(15)                    # souffle pour le NAS entre deux fichiers
                if done:
                    _log_ascii(f"[sous-titres] prets d'avance : {ready} piste(s) dans {done} fichier(s)")
            except Exception as exc:
                _log_ascii(f"[sous-titres] prefetch : {exc}")
            time.sleep(30 * 60)
    threading.Thread(target=_loop, name="subs-prefetch", daemon=True).start()


try:
    import whisper_engine as _whisper
    import aisubs as _aisubs
except Exception as _wse:
    _whisper = None
    _aisubs = None
    print(f"[ia-sous-titres] indisponibles : {_wse}", flush=True)


@app.route("/api/subtitle/ai")
def api_subtitle_ai():
    """Sous-titres GÉNÉRÉS PAR IA d'un film / épisode (contrat A1) : 200 = piste complète ;
    202 = génération en cours, corps = répliques déjà prêtes (X-Subtitle-Upto = secondes de
    film traitées, croissant). Commence à `t` (là où l'on regarde)."""
    if _whisper is None or _aisubs is None or not _whisper.available():
        return Response("Sous-titres IA indisponibles sur ce serveur.", status=503,
                        mimetype="text/plain; charset=utf-8")
    fp = Path(request.args.get("path", ""))
    if not str(fp) or not media_storage.exists(fp):
        return abort(404)
    sig = _file_sig(fp)
    if sig is None:
        return abort(404)
    key = _aisubs.key_for(str(fp), sig)
    final = Path(_aisubs.final_path(key))
    if final.exists():
        return _vtt_response(final, f"ai_{key}")
    if not _is_readable(fp, log=False):
        return Response(_UNREADABLE_MSG, status=502, mimetype="text/plain; charset=utf-8")
    try:
        t = max(0.0, float(request.args.get("t", "0") or 0))
    except ValueError:
        t = 0.0
    # Piste audio jouée par défaut (celle qu'on entend) et SA langue déclarée : Whisper la
    # transcrit dans cette langue (sinon détection passage par passage).
    aidx, lang = None, ""
    try:
        p = _probe_all(fp)
        if p.get("ok") and p.get("audio"):
            aidx = _pick_audio_idx(fp, None)
            a = p["audio"][aidx if isinstance(aidx, int) and 0 <= aidx < len(p["audio"]) else 0]
            lang = _whisper.lang2(a.get("lang") or "")
    except Exception:
        pass
    job = _aisubs.request(str(fp), sig, _probe_duration(fp), t, lang=lang, audio_index=aidx)
    if not job["cues"] and not job["done"]:
        job["ev"].clear()
        job["ev"].wait(20)                       # 1re tranche (~5 min de film) : quelques secondes
    if final.exists():
        return _vtt_response(final, f"ai_{key}")
    if job.get("error") and not job["running"]:
        return Response(f"La génération des sous-titres a échoué : {job['error']}", status=502,
                        mimetype="text/plain; charset=utf-8")
    upto = _aisubs.processed_seconds(job)
    resp = Response(_aisubs.vtt_text(job["cues"]), status=202, mimetype="text/vtt; charset=utf-8")
    resp.headers["Retry-After"] = "5"
    resp.headers["X-Subtitle-Status"] = "partial" if job["cues"] else "pending"
    resp.headers["X-Subtitle-Upto"] = f"{upto:.1f}"
    resp.headers["Cache-Control"] = "no-store"
    resp.headers["Access-Control-Allow-Origin"] = "*"
    resp.headers["Access-Control-Expose-Headers"] = "Retry-After, X-Subtitle-Status, X-Subtitle-Upto"
    return resp


@app.route("/api/subtitle")
def api_subtitle():
    """Serve a subtitle file as WebVTT (converts SRT/ASS on the fly, or extracts embedded stream)."""
    # Embedded subtitle stream extraction
    vpath      = request.args.get("vpath", "")
    stream_idx = request.args.get("stream", "")
    if vpath and stream_idx:
        vp = Path(vpath)
        if not vp.exists():
            return abort(404)
        try:
            stream_idx = int(stream_idx)
        except ValueError:
            return abort(400)
        return _serve_embedded_sub(vp, stream_idx)

    # External subtitle file
    path = request.args.get("path", "")
    if not path:
        return abort(400)
    fp = Path(path)
    if not media_storage.exists(fp):
        return abort(404)
    ext = fp.suffix.lower()
    try:
        if ext == ".vtt":
            content = fp.read_text(encoding="utf-8-sig", errors="replace")
        elif ext == ".srt":
            # Try common encodings: UTF-8, Windows-1252, Latin-1
            raw = None
            for enc in ("utf-8-sig", "cp1252", "latin-1"):
                try:
                    raw = fp.read_text(encoding=enc)
                    break
                except (UnicodeDecodeError, LookupError):
                    continue
            if raw is None:
                raw = fp.read_bytes().decode("latin-1", errors="replace")
            content = _srt_to_vtt(raw)
        elif ext in {".ass", ".ssa", ".smi", ".sub"}:
            # ffmpeg handles complex formats
            res = subprocess.run(
                ["ffmpeg", "-loglevel", "quiet", "-i", str(fp),
                 "-f", "webvtt", "pipe:1"],
                capture_output=True, timeout=20
            )
            content = res.stdout.decode("utf-8", errors="replace")
            if not content.startswith("WEBVTT"):
                content = "WEBVTT\n\n"
        else:
            return abort(415)
    except Exception as exc:
        return abort(500)
    resp = Response(content, mimetype="text/vtt; charset=utf-8")
    resp.headers["Cache-Control"]              = "no-cache"
    resp.headers["Access-Control-Allow-Origin"] = "*"
    return resp


# ── Whisper SDH status ────────────────────────────────────────────────────────
@app.route("/api/storage")
def api_storage():
    """Espace disque par partage NAS + nombre d'éléments indexés par partage.
    ADMIN seulement (noms des partages, taille des disques) : 403 pour la famille."""
    _u = _get_user()
    if not _u or not _is_admin(_u):
        return jsonify({"ok": False, "error": "forbidden",
                        "reason": "Réservé à l'administrateur."}), 403
    import shutil
    try:
        from app.core.scanner import NETWORK_SHARES
    except Exception:
        NETWORK_SHARES = []
    try:
        from app.core.series_scanner import SERIES_SHARES
    except Exception:
        SERIES_SHARES = []

    conn = get_cache()._conn()
    disks = []
    for share in list(NETWORK_SHARES) + list(SERIES_SHARES):
        name = share.rstrip("\\").split("\\")[-1]
        is_series = share in SERIES_SHARES
        tbl = "episodes" if is_series else "movies"
        d = {"name": name, "kind": "series" if is_series else "movies",
             "online": False, "total": 0, "used": 0, "free": 0, "pct": 0, "count": 0}
        try:
            u = shutil.disk_usage(share)
            d.update(online=True, total=u.total, used=u.used, free=u.free,
                     pct=round(u.used * 100 / u.total) if u.total else 0)
        except Exception:
            pass
        try:
            d["count"] = conn.execute(
                f"SELECT count(*) FROM {tbl} WHERE file_path LIKE ?",
                (share.rstrip("\\") + "\\%",)).fetchone()[0]
        except Exception:
            pass
        disks.append(d)

    tot = sum(x["total"] for x in disks)
    used = sum(x["used"] for x in disks)
    return jsonify({
        "server": "MON-SERVEUR", "name": "utilisateur",
        "disks": disks,
        "total": tot, "used": used, "free": tot - used,
        "pct": round(used * 100 / tot) if tot else 0,
        "online_count": sum(1 for x in disks if x["online"]),
        "disk_count": len(disks),
    })


# Version annoncée par /api/ping (CV_VERSION pour la surcharger au déploiement).
SERVER_VERSION = os.environ.get("CV_VERSION") or "2026.09.27"
_SERVER_STARTED = int(time.time())


@app.route("/api/ping")
def api_ping():
    """Sonde de joignabilité ULTRA légère (APK : bascule réseau local / public au
    démarrage, bannière hors-ligne) : aucune base, aucun disque, aucun compte."""
    resp = jsonify({"ok": True, "name": "CineVault", "version": SERVER_VERSION,
                    "started_at": _SERVER_STARTED})
    resp.headers["Cache-Control"] = "no-store"
    return resp


_app_version_memo: list = []


def _app_version() -> dict:
    """Version de l'appli lue dans flutter_app/pubspec.yaml (« version: 2.41.0+101 »)
    → {"version": "2.41.0", "build": "101"} ; repli : version du serveur."""
    if _app_version_memo:
        return _app_version_memo[0]
    ver, build = "", ""
    try:
        pub = Path(__file__).resolve().parent / "flutter_app" / "pubspec.yaml"
        for line in pub.read_text(encoding="utf-8", errors="replace").splitlines():
            m = re.match(r"^version:\s*([0-9A-Za-z.\-]+)(?:\+(\w+))?\s*$", line.strip())
            if m:
                ver, build = m.group(1), m.group(2) or ""
                break
    except Exception:
        pass
    res = {"version": ver or SERVER_VERSION, "build": build}
    _app_version_memo.append(res)
    return res


@app.route("/api/system")
def api_system():
    """Infos système serveur : OS, CPU, RAM, uptime, outils. ADMIN seulement."""
    _u = _get_user()
    if not _u or not _is_admin(_u):
        return jsonify({"ok": False, "error": "forbidden",
                        "reason": "Réservé à l'administrateur."}), 403
    import platform, sys as _sys, time as _t
    _av = _app_version()
    info = {
        "os": platform.system() + " " + platform.release(),
        "hostname": platform.node(),
        "python": _sys.version.split()[0],
        "cpu_cores": os.cpu_count() or 0,
        "app_version": _av["version"],        # flutter_app/pubspec.yaml
        "app_build": _av["build"],
        "server_version": SERVER_VERSION,
        "ffmpeg": bool(_FFMPEG_OK),
        "ytdlp": bool(_YT_DLP_OK),
        "cpu_pct": 0, "ram_used": 0, "ram_total": 0, "ram_pct": 0, "uptime": 0,
    }
    try:
        import psutil
        info["cpu_pct"] = round(psutil.cpu_percent(interval=0.15))
        vm = psutil.virtual_memory()
        info.update(ram_used=vm.used, ram_total=vm.total, ram_pct=round(vm.percent))
        info["uptime"] = int(_t.time() - psutil.Process().create_time())
    except Exception:
        pass
    return jsonify(info)


@app.route("/api/library-stats")
def api_library_stats():
    """Statistiques détaillées de la bibliothèque."""
    conn = get_cache()._conn()

    def one(q, d=0):
        try:
            return conn.execute(q).fetchone()[0] or d
        except Exception:
            return d

    # Compte EXACTEMENT ce qui est réellement servi par /api/movies et /api/series
    # (mêmes filtres déchet/disque-mort/dédoublonnage) — sinon les stats affichent un
    # nombre différent de ce que l'utilisateur voit en parcourant la bibliothèque.
    n_movies = len(_get_movies_list())
    n_shows  = len(_get_series_list())
    n_eps    = one("SELECT count(*) FROM episodes WHERE COALESCE(missing,0)=0")
    rt_movies = one("SELECT COALESCE(SUM(runtime),0) FROM movies WHERE runtime>0")
    rt_eps    = one("SELECT COALESCE(SUM(runtime),0) FROM episodes WHERE runtime>0 AND COALESCE(missing,0)=0")
    try:
        avg_rating = round(conn.execute(
            "SELECT AVG(vote_average) FROM movies WHERE vote_average>0").fetchone()[0] or 0, 1)
    except Exception:
        avg_rating = 0

    from collections import Counter
    gc = Counter()
    try:
        for (g,) in conn.execute("SELECT genres FROM movies WHERE genres IS NOT NULL AND genres!=''"):
            for item in _parse_json(g):
                name = item.get("name") if isinstance(item, dict) else item
                if name:
                    gc[name] += 1
    except Exception:
        pass
    top = gc.most_common(6)
    mx = top[0][1] if top else 1
    top_genres = [{"name": k, "count": v, "pct": round(v * 100 / mx)} for k, v in top]

    return jsonify({
        "movies": n_movies, "shows": n_shows, "episodes": n_eps,
        "runtime_min": rt_movies + rt_eps,
        "runtime_movies_min": rt_movies, "runtime_eps_min": rt_eps,
        "avg_rating": avg_rating, "genre_count": len(gc), "top_genres": top_genres,
    })


@app.route("/api/whisper-status")
def api_whisper_status():
    """Returns count of generated Whisper .vtt files and last lines of the log."""
    g_root = Path(r"D:\Sous-titres")
    count = 0
    last_lines = []
    if g_root.exists():
        count = sum(1 for _ in g_root.rglob("*.fr.sdh.vtt"))
        log_file = g_root / "generation.log"
        if log_file.exists():
            try:
                lines = log_file.read_text(encoding="utf-8", errors="replace").splitlines()
                last_lines = [l for l in lines if l.strip()][-30:]
            except Exception:
                pass
    return jsonify({"count": count, "log": "\n".join(last_lines), "available": g_root.exists()})


# ── TMDB search / enrich ─────────────────────────────────────────────────────
@app.route("/api/tmdb/enrich-movie", methods=["POST"])
def api_enrich_movie():
    # Réécrit la fiche d'un film en base (mutation de la bibliothèque) → admin (WC-05).
    if not _is_admin(_get_user()):
        return jsonify({"error": "forbidden"}), 403
    data = request.get_json(force=True) or {}
    fp   = data.get("file_path", "")
    if not fp:
        return abort(400)
    cache = get_cache()
    tmdb  = get_tmdb()
    m = cache.get_movie(fp)
    if not m:
        return abort(404)
    title = m.get("title_guess") or m.get("title", "")
    year  = m.get("year", 0)
    try:
        result = tmdb.fetch_full_movie(title, year)
        if result:
            result["file_path"] = fp
            cache.save_movie(result)
            return jsonify({"ok": True, "data": result})
    except Exception as e:
        return jsonify({"ok": False, "error": str(e)})
    return jsonify({"ok": False, "error": "Not found"})


# ── Favorites / watch status ─────────────────────────────────────────────────
# ══ « Vu » et « Ma liste » PAR COMPTE : règles COMMUNES à toutes les routes ═════
# • Un film peut exister en plusieurs copies (doublons de disques, renommage,
#   migration de partage) et les listes n'en servent qu'UNE (dédoublonnage par
#   tmdb_id). Le « vu » et le favori se lisent donc PAR tmdb_id, copies disparues
#   comprises : sinon un film regardé sur une autre copie apparaît « non vu ».
# • Série : un épisode (S,E) est vu si L'UN de ses fichiers l'est (doublon, dossier
#   jumeau) ; la série est vue quand TOUTES ses cases (S,E) jouables le sont. Même
#   calcul pour /api/series (liste), /api/series/detail (fiche) et les stats.
# • Écritures : un jeton PRÉSENTÉ mais refusé (expiré) → 401, au lieu d'écrire
#   en silence dans l'ancien statut GLOBAL partagé par toute la famille.

# Film découpé en plusieurs fichiers (« Film CD1 », « Film.disc2 ») : une partie vue
# ne rend pas le film vu → ces chemins n'étendent pas le « vu » par tmdb_id.
_MULTIPART_RE = re.compile(r"(?i)(?:^|[\s._\-\[(])(?:cd|dis[ck])[\s._\-]?\d{1,2}(?=$|[\s._\-\])])")


def _is_multipart(fp: str) -> bool:
    stem = os.path.splitext(os.path.basename((fp or "").replace("\\", "/")))[0]
    return bool(_MULTIPART_RE.search(stem))


def _auth_state():
    """(user, jeton_refusé). jeton_refusé=True quand la requête PRÉSENTE un jeton
    (en-tête, ?tk=) que le serveur refuse (expiré, révoqué) — à distinguer de
    « aucun jeton » (accès anonyme historique, gardé pour le LAN et les vieux APK)."""
    user = _get_user()
    if user:
        return user, False
    try:
        return None, bool(_token_candidates())
    except Exception:
        return None, False


def _auth_refused():
    return jsonify({"ok": False, "error": "auth",
                    "message": "Session expirée : reconnecte-toi."}), 401


def _movie_tmdb_map() -> dict:
    """{file_path: tmdb_id} de TOUS les films, copies DISPARUES comprises (un « vu »
    posé sur l'ancien chemin d'un film migré doit encore compter)."""
    try:
        return {r[0]: int(r[1] or 0) for r in get_cache()._conn().execute(
            "SELECT file_path, tmdb_id FROM movies "
            "WHERE file_path IS NOT NULL AND file_path!=''").fetchall()}
    except Exception:
        return {}


def _movie_copies(fp: str, tmap: dict | None = None) -> list:
    """fp + toutes les autres copies du MÊME film (même tmdb_id, disparues comprises)."""
    tmap = tmap if tmap is not None else _movie_tmdb_map()
    tid = tmap.get(fp) or 0
    if not tid:
        return [fp]
    return [fp] + [p for p, t in tmap.items() if t == tid and p != fp]


def _user_movie_marks(uid: int) -> dict:
    """« Vu » et favoris d'un compte, résolus par chemin ET par tmdb_id."""
    udb  = get_user_db()
    tmap = _movie_tmdb_map()
    w    = udb.watched_paths(uid)
    fav  = udb.favorite_keys(uid, "movie")          # {file_path: added_at}
    f_tid_added: dict = {}
    for p, ts in fav.items():
        t = tmap.get(p) or 0
        if t:
            f_tid_added[t] = max(ts, f_tid_added.get(t, 0))
    return {
        "w_paths": w,
        "w_tids":  {tmap[p] for p in w if tmap.get(p) and not _is_multipart(p)},
        "f_paths": fav,
        "f_tids":  f_tid_added,
    }


def _annotate_movie(m: dict, marks: dict) -> dict:
    """Pose watch_status / favorite PROPRES AU COMPTE sur un film sérialisé."""
    fp  = m.get("file_path") or ""
    tid = int(m.get("tmdb_id") or 0)
    m["watch_status"] = "watched" if (fp in marks["w_paths"]
                                      or (tid and tid in marks["w_tids"])) else ""
    m["favorite"] = bool(fp in marks["f_paths"] or (tid and tid in marks["f_tids"]))
    return m


def _movie_fav_added(m: dict, marks: dict) -> int:
    fp  = m.get("file_path") or ""
    tid = int(m.get("tmdb_id") or 0)
    return max(marks["f_paths"].get(fp, 0), marks["f_tids"].get(tid, 0) if tid else 0)


# Groupes de dossiers d'une même série (fusion tmdb_id + décennie de la LISTE) :
# show_key → tuple de toutes les clés fusionnées. Rempli par _get_series_list, pour
# que la fiche et le « vu » utilisent EXACTEMENT la fusion de la liste.
_series_group_idx: dict = {}


def _series_group_keys(sk: str) -> list:
    if not _series_group_idx:
        try:
            _get_series_list()
        except Exception:
            pass
    return list(_series_group_idx.get(sk) or (sk,))


def _playable_episode_rows(keys=None) -> list:
    """Épisodes JOUABLES (show_key, S, E, file_path, watch_status) : fichier réellement
    présent quand l'index des fichiers est prêt, sinon non marqué disparu. C'est le
    même filtre que la fiche série : les fantômes ne comptent jamais dans le total."""
    conn = get_cache()._conn()
    sql = ("SELECT show_key, season_number, episode_number, file_path, watch_status, "
           "COALESCE(missing,0) AS missing FROM episodes "
           "WHERE file_path IS NOT NULL AND file_path!=''")
    args: tuple = ()
    if keys:
        keys = list(keys)
        sql += f" AND show_key IN ({','.join('?' * len(keys))})"
        args = tuple(keys)
    rows = conn.execute(sql + " ORDER BY season_number, episode_number", args).fetchall()
    vp = _valid_paths
    out = []
    for r in rows:
        fp = r["file_path"] or ""
        if r["missing"] or (vp and fp.lower() not in vp):
            continue
        out.append(r)
    return out


def _series_slot_states(is_watched) -> dict:
    """{show_key: {(S,E): vu?}} pour TOUTES les séries, en UNE requête.
    is_watched(file_path, watch_status_global) → bool."""
    out: dict = {}
    for r in _playable_episode_rows():
        se = (r["season_number"] or 0, r["episode_number"] or 0)
        slots = out.setdefault(r["show_key"], {})
        slots[se] = slots.get(se, False) or bool(is_watched(r["file_path"], r["watch_status"]))
    return out


def _series_progress_of(keys, slot_states: dict) -> tuple:
    """(cases vues, cases jouables) d'une série fusionnée (union de ses dossiers)."""
    merged: dict = {}
    for k in keys:
        for se, w in (slot_states.get(k) or {}).items():
            merged[se] = merged.get(se, False) or w
    return sum(1 for w in merged.values() if w), len(merged)


def _history_meta(paths) -> dict:
    """Métadonnées d'historique (comme api_movie_progress / api_series_progress)
    pour écrire la ligne watch_history d'un marquage manuel."""
    conn = get_cache()._conn()
    meta: dict = {}
    paths = [p for p in paths if p]
    for i in range(0, len(paths), 400):
        chunk = paths[i:i + 400]
        q = ",".join("?" * len(chunk))
        for r in conn.execute(
                f"SELECT file_path, title, year, tmdb_id, poster_path, runtime FROM movies "
                f"WHERE file_path IN ({q})", chunk).fetchall():
            meta[r["file_path"]] = {
                "media_type": "movie", "title": r["title"] or "", "year": r["year"] or 0,
                "tmdb_id": r["tmdb_id"] or 0, "poster_path": r["poster_path"] or "",
                "duration_total": int(r["runtime"] or 0) * 60}
        for r in conn.execute(
                f"SELECT e.file_path, e.title, e.season_number, e.episode_number, e.runtime, "
                f"s.name, s.poster_path, s.tmdb_id FROM episodes e "
                f"LEFT JOIN tv_shows s ON e.show_key=s.show_key "
                f"WHERE e.file_path IN ({q})", chunk).fetchall():
            meta.setdefault(r["file_path"], {
                "media_type": "episode", "title": r["title"] or "",
                "tmdb_id": r["tmdb_id"] or 0, "poster_path": r["poster_path"] or "",
                "series_title": r["name"] or "", "season": r["season_number"] or 0,
                "episode": r["episode_number"] or 0,
                "duration_total": int(r["runtime"] or 0) * 60})
    return meta


def _expand_watch_targets(paths: list, watched: bool) -> list:
    """Chemins RÉELLEMENT écrits pour un (dé)marquage, dans l'ordre reçu :
    • épisode → toutes les copies de sa case (S,E) dans la série fusionnée (doublon,
      dossier jumeau, fantôme) : « Reprendre », la liste et la fiche restent d'accord ;
    • film → au DÉ-marquage, toutes ses copies (sinon le « vu » lu par tmdb_id ne
      pourrait plus jamais être retiré) ; au marquage, la copie reçue suffit.
    ⚠️ Un fichier présent dans `movies` reste un FILM même s'il figure aussi dans
    `episodes` (pseudo-séries « ::2015 » = dossiers-années de films, ~800 fichiers) :
    sinon « Ant-Man (2015) » coché « vu » cochait aussi les 3 autres films rangés dans
    la même fausse case 1x02 (Divergente 2, Hunger Games 2, Hôtel Transylvanie 2)."""
    conn = get_cache()._conn()
    tmap = _movie_tmdb_map()           # chemins de TOUS les films (disparus compris)
    ep_of: dict = {}
    for i in range(0, len(paths), 400):
        chunk = paths[i:i + 400]
        q = ",".join("?" * len(chunk))
        for r in conn.execute(
                f"SELECT file_path, show_key, season_number, episode_number FROM episodes "
                f"WHERE file_path IN ({q})", chunk).fetchall():
            if r["file_path"] in tmap:
                continue                   # film (pseudo-série « ::AAAA ») : pas une case
            ep_of[r["file_path"]] = (r["show_key"], r["season_number"] or 0, r["episode_number"] or 0)
    # Cases (S,E) de chaque série fusionnée concernée, en une requête par groupe.
    slot_paths: dict = {}          # (groupe, S, E) → [chemins]
    group_of: dict = {}            # show_key → groupe (tuple de clés)
    for sk, _s, _e in ep_of.values():
        if sk in group_of:
            continue
        grp = tuple(_series_group_keys(sk))
        for k in grp:
            group_of[k] = grp
        group_of.setdefault(sk, grp)
        q = ",".join("?" * len(grp))
        for r in conn.execute(
                f"SELECT file_path, season_number, episode_number FROM episodes "
                f"WHERE show_key IN ({q}) AND file_path IS NOT NULL AND file_path!=''", grp).fetchall():
            if r["file_path"] in tmap:
                continue                   # jamais un film par ricochet
            slot_paths.setdefault((grp, r["season_number"] or 0, r["episode_number"] or 0),
                                  []).append(r["file_path"])
    out: list = []
    for p in paths:
        out.append(p)
        if p in ep_of:
            sk, s, e = ep_of[p]
            out.extend(slot_paths.get((group_of.get(sk, (sk,)), s, e), []))
        elif not watched:
            out.extend(_movie_copies(p, tmap))
    return list(dict.fromkeys(x for x in out if x))


def _apply_watched(uid: int, paths: list, watched: bool) -> int:
    """(Dé)marque « vu » pour un compte, en UNE transaction. Seuls les chemins
    DEMANDÉS reçoivent une ligne d'historique (pas les copies ajoutées)."""
    paths = [p for p in dict.fromkeys(paths or []) if isinstance(p, str) and p]
    if not paths:
        return 0
    targets = _expand_watch_targets(paths, watched)
    meta = _history_meta(paths) if watched else None
    get_user_db().set_watched_many(uid, targets, watched, meta=meta)
    return len(paths)


@app.route("/api/movies/favorite", methods=["POST"])
def api_toggle_favorite():
    """« Ma liste » d'un film — PAR COMPTE (contrat C6). Même requête/réponse
    qu'avant ; sans aucun jeton, ancien favori global (compat LAN / vieux APK)."""
    data = request.get_json(force=True) or {}
    fp   = data.get("file_path", "")
    val  = bool(data.get("favorite", False))
    if not fp:
        return abort(400)
    user, refused = _auth_state()
    if refused:
        return _auth_refused()
    if user:
        tmap = _movie_tmdb_map()
        get_user_db().set_favorite(user["id"], "movie", fp, val,
                                   also_remove=_movie_copies(fp, tmap)[1:])
    else:
        get_cache().set_user_data(fp, favorite=val)
    return jsonify({"ok": True, "favorite": val})


@app.route("/api/series/favorite", methods=["POST"])
def api_toggle_series_favorite():
    """« Ma liste » d'une série (contrat C6) : {show_key, favorite: bool}. Compte
    obligatoire (il n'y a jamais eu de favori série global)."""
    data = request.get_json(force=True) or {}
    sk   = str(data.get("show_key") or data.get("key") or "").strip()
    val  = bool(data.get("favorite", False))
    if not sk:
        return abort(400)
    user, _refused = _auth_state()
    if not user:
        return _auth_refused()
    grp = _series_group_keys(sk)
    get_user_db().set_favorite(user["id"], "show", sk, val,
                               also_remove=[k for k in grp if k != sk])
    return jsonify({"ok": True, "favorite": val})


@app.route("/api/favorites")
def api_favorites():
    """« Ma liste » complète du compte : films ET séries, du plus récent ajout au plus
    ancien. {movies:[film léger + added_at], shows:[série + added_at], count}."""
    user, refused = _auth_state()
    if refused:
        # Jeton expiré : ne pas servir l'ancienne liste GLOBALE comme si c'était la sienne.
        return _auth_refused()
    movies_all = _get_movies_list()
    if not user:
        movies = [m for m in movies_all if m.get("favorite")]
        return jsonify({"movies": movies, "shows": [], "count": len(movies)})
    marks = _user_movie_marks(user["id"])
    movies = []
    for m in movies_all:
        _annotate_movie(m, marks)
        if m["favorite"]:
            m["added_at"] = _movie_fav_added(m, marks)
            movies.append(m)
    movies.sort(key=lambda m: m.get("added_at", 0), reverse=True)
    sfav = get_user_db().favorite_keys(user["id"], "show")
    shows = []
    if sfav:
        watched = marks["w_paths"]
        slot_states = _series_slot_states(lambda fp, _ws: fp in watched)
        for s in _get_series_list():
            grp = _series_group_idx.get(s.get("show_key", "")) or (s.get("show_key", ""),)
            added = max((sfav.get(k, 0) for k in grp if k in sfav), default=None)
            if added is not None:
                seen, tot = _series_progress_of(grp, slot_states)
                s["watched"] = tot > 0 and seen == tot       # « vu » du COMPTE
                s["watched_count"] = seen
                s["episode_count"] = tot
                s["favorite"] = True
                s["added_at"] = added
                shows.append(s)
        shows.sort(key=lambda s: s.get("added_at", 0), reverse=True)
    return jsonify({"movies": movies, "shows": shows, "count": len(movies) + len(shows)})


@app.route("/api/movies/watch-status", methods=["POST"])
def api_set_watch_status():
    data   = request.get_json(force=True) or {}
    fp     = data.get("file_path", "")
    status = data.get("status", "")
    if not fp:
        return abort(400)
    user, refused = _auth_state()
    if refused:
        # Jeton expiré : on ne pollue PLUS le statut global de toute la famille.
        return _auth_refused()
    if user:
        # « VU » PAR COMPTE (users.db) + ligne d'historique 'manual' (« Mon activité »,
        # profil, recos) ; dé-marquage = toutes les copies / la case (S,E) entière.
        _apply_watched(user["id"], [fp], status == "watched")
    else:
        # Anonyme (sans jeton) : ancien comportement global (compat).
        cache = get_cache()
        cache.set_user_data(fp, watch_status=status)
        cache.set_episode_status(fp, watch_status=status)
    return jsonify({"ok": True})


_WATCH_BATCH_MAX = 2000


def _parse_season_arg(v):
    """(saison | None, invalide?) — absent / '' / null = toute la série."""
    if v is None or v == "":
        return None, False
    try:
        return int(v), False
    except (TypeError, ValueError):
        return None, True


def _series_watch_paths(sk: str, season, watched: bool) -> list:
    """Chemins à (dé)marquer pour une série entière ou UNE saison, dossiers jumeaux
    compris (même logique pour /api/watched/batch et /api/series/watch-status).
    Marquer : un chemin jouable par case (S,E), dans l'ordre S/E — les autres copies
    suivent l'expansion de _apply_watched. Dé-marquer : TOUT ce qui appartient à la
    série/saison, fantômes compris (un « vu » oublié sur une copie morte ressortirait)."""
    grp = _series_group_keys(sk)
    paths: list = []
    seen_se: set = set()
    for r in _playable_episode_rows(grp):           # déjà trié par (S, E)
        se = (r["season_number"] or 0, r["episode_number"] or 0)
        if season is not None and se[0] != season:
            continue
        if se not in seen_se:                       # 1 chemin par case ; les
            seen_se.add(se)                         # copies suivent l'expansion
            paths.append(r["file_path"])
    if not watched and grp:
        q = ",".join("?" * len(grp))
        sql = f"SELECT file_path FROM episodes WHERE show_key IN ({q}) AND file_path!=''"
        args = list(grp)
        if season is not None:
            sql += " AND season_number=?"
            args.append(season)
        paths += [r[0] for r in get_cache()._conn().execute(sql, args).fetchall() if r[0]]
    return paths


@app.route("/api/series/watch-status", methods=["POST"])
def api_series_watch_status():
    """Marquer / démarquer « vu » une SÉRIE ENTIÈRE ou UNE SAISON, pour CE compte,
    en UNE requête (web static_next : bouton saison / série).
    Corps : {"show_key": "...", "status": "watched"|"unwatched", "season"?: int}
            (« watched »: bool accepté aussi, comme /api/watched/batch).
    Réponse : {"ok": true, "watched": bool, "count": n, "season": s|null}.
    Compte obligatoire (401) : jamais d'écriture en masse dans le statut global."""
    user, _refused = _auth_state()
    if not user:
        return _auth_refused()
    data = request.get_json(force=True, silent=True) or {}
    if not isinstance(data, dict):
        return jsonify({"ok": False, "error": "corps JSON (objet) requis"}), 400
    sk = str(data.get("show_key") or "").strip()
    if not sk:
        return jsonify({"ok": False, "error": "show_key requis"}), 400
    st = str(data.get("status") or "").strip().lower()
    if st in ("watched", "unwatched"):
        watched = st == "watched"
    elif "watched" in data:
        _wv = data.get("watched")
        watched = (_wv.strip().lower() not in ("", "0", "false", "no", "non")
                   if isinstance(_wv, str) else bool(_wv))
    else:
        return jsonify({"ok": False, "error": "status 'watched' ou 'unwatched' requis"}), 400
    season, bad = _parse_season_arg(data.get("season"))
    if bad:
        return jsonify({"ok": False, "error": "season invalide"}), 400
    paths = _series_watch_paths(sk, season, watched)
    if not paths:
        return jsonify({"ok": False, "error": "série ou saison introuvable",
                        "watched": watched, "count": 0, "season": season}), 404
    n = _apply_watched(user["id"], paths, watched)
    return jsonify({"ok": True, "watched": watched, "count": n, "season": season})


@app.route("/api/watched/batch", methods=["POST"])
def api_watched_batch():
    """Marquer / démarquer « vu » EN LOT, en UNE requête et UNE transaction.
    Corps : {"file_paths": [...], "watched": bool}
         ou {"show_key": "...", "season": 2 (facultatif), "watched": bool}
           → toute la série (ou la saison) côté serveur, dossiers jumeaux compris.
    Réponse : {"ok": true, "watched": bool, "count": n}. Compte obligatoire (401) :
    pas de repli silencieux sur le statut global pour une écriture en masse."""
    user, _refused = _auth_state()
    if not user:
        return _auth_refused()
    data = request.get_json(force=True, silent=True) or {}
    if not isinstance(data, dict):
        return jsonify({"ok": False, "error": "corps JSON (objet) requis"}), 400
    _wv = data.get("watched", True)
    # "false" / "0" envoyés en texte = dé-marquer (bool("false") vaudrait True).
    watched = (_wv.strip().lower() not in ("", "0", "false", "no", "non")
               if isinstance(_wv, str) else bool(_wv))
    paths: list = []
    sk = str(data.get("show_key") or "").strip()
    if sk:
        season, bad = _parse_season_arg(data.get("season"))
        if bad:
            return jsonify({"ok": False, "error": "season invalide"}), 400
        paths = _series_watch_paths(sk, season, watched)
    else:
        raw = data.get("file_paths", data.get("paths"))
        if not isinstance(raw, list):
            return jsonify({"ok": False, "error": "file_paths (liste) ou show_key requis"}), 400
        paths = [p for p in raw if isinstance(p, str) and p.strip()]
        # Plafond sur les listes ENVOYÉES par le client seulement : une série entière
        # résolue côté serveur (One Piece, ~1 100 épisodes + doublons au dé-marquage)
        # ne doit jamais tomber en 413.
        if len(paths) > _WATCH_BATCH_MAX:
            return jsonify({"ok": False, "error": f"trop de chemins (max {_WATCH_BATCH_MAX})"}), 413
    n = _apply_watched(user["id"], paths, watched)
    return jsonify({"ok": True, "watched": watched, "count": n})


def _progress_entries(paths: list, user) -> dict:
    """{file_path: {position, duration, pct, finished, watched}} pour une liste de
    chemins (films ou épisodes), en quelques requêtes quel que soit leur nombre."""
    wanted = [p for p in dict.fromkeys(paths or []) if isinstance(p, str) and p]
    out: dict = {}
    if user:
        prog = get_user_db().get_progress_batch(user["id"], wanted)
        marks = _user_movie_marks(user["id"])
        tmap  = _movie_tmdb_map()
        wset  = marks["w_paths"]
        def _is_w(fp):
            t = tmap.get(fp) or 0
            return fp in wset or bool(t and t in marks["w_tids"])
    else:
        prog = {}
        conn = get_cache()._conn()
        gw: set = set()
        for i in range(0, len(wanted), 400):
            chunk = wanted[i:i + 400]
            q = ",".join("?" * len(chunk))
            for r in conn.execute(
                    f"SELECT file_path, position_secs, duration_secs, updated_at FROM watch_progress "
                    f"WHERE duration_secs>10 AND file_path IN ({q})", chunk).fetchall():
                prog[r[0]] = {"position": r[1], "duration": r[2], "updated_at": r[3]}
            for tbl in ("movies", "episodes"):
                gw.update(r[0] for r in conn.execute(
                    f"SELECT file_path FROM {tbl} WHERE watch_status='watched' "
                    f"AND file_path IN ({q})", chunk).fetchall())
        def _is_w(fp):
            return fp in gw
    for fp in wanted:
        p = prog.get(fp)
        w = _is_w(fp)
        if not p and not w:
            continue
        pos = int((p or {}).get("position") or 0)
        dur = int((p or {}).get("duration") or 0)
        fin = _is_finished(fp, pos, dur)                  # règle UNIQUE C4
        out[fp] = {
            "position":   pos, "duration": dur,
            "pct":        min(100, round(pos * 100 / dur)) if dur > 0 else 0,
            "finished":   fin,
            "resume_at":  0 if fin else pos,              # où « Lire » doit démarrer
            "updated_at": _epoch((p or {}).get("updated_at")),
            "watched":    w,
        }
    return out


@app.route("/api/progress/batch", methods=["POST"])
def api_progress_batch():
    """Progressions + « vu » de MANY fichiers (épisodes d'une série, cartes d'une
    grille) en UNE requête, sans plafond. Corps {"paths": [...]} ; réponse
    {file_path: {position, duration, pct, finished, watched}} (chemins sans
    progression ni « vu » absents)."""
    paths = (request.get_json(force=True, silent=True) or {}).get("paths", [])
    if not isinstance(paths, list):
        return abort(400)
    user, err = _progress_auth()          # jeton expiré → 401 (R14), jamais le global
    if err:
        return err
    return jsonify(_progress_entries(paths, user))


# ── Helpers ───────────────────────────────────────────────────────────────────
def _parse_json(val):
    if isinstance(val, (list, dict)):
        return val
    if not val:
        return []
    try:
        return json.loads(val)
    except Exception:
        return []


def _clip_overview(txt: str, limit: int = 300) -> str:
    """Raccourcit un synopsis SANS le couper au milieu d'une phrase : texte entier
    s'il tient ; sinon dernière fin de phrase avant `limit` (si elle garde au moins
    60 % du texte), sinon dernière fin de mot + « … ». Les rangées et le hero
    reçoivent le texte COMPLET : l'ellipse visuelle relève du CSS (line-clamp)."""
    txt = (txt or "").strip()
    if len(txt) <= limit:
        return txt
    head = txt[:limit]
    cut = max(head.rfind(". "), head.rfind("! "), head.rfind("? "), head.rfind("… "))
    if cut >= int(limit * 0.6):
        return head[:cut + 1].rstrip()
    sp = head.rfind(" ")
    return (head[:sp] if sp > 0 else head).rstrip(" ,;:—–-") + "…"


def _movie_lightweight(m: dict) -> dict:
    return {
        "file_path":     m.get("file_path", ""),
        "title":         m.get("title") or m.get("title_guess", ""),
        "year":          m.get("year", 0),
        "tmdb_id":       m.get("tmdb_id", 0),
        "poster_path":   m.get("poster_path", ""),
        "backdrop_path": m.get("backdrop_path", ""),
        "vote_average":  round(float(m.get("vote_average") or 0), 1),
        "genres":        m.get("genres") if isinstance(m.get("genres"), list) else _parse_json(m.get("genres", "[]")),
        "vote_count":    int(m.get("vote_count") or 0),
        "favorite":      bool(m.get("user_favorite", 0) or m.get("favorite", 0)),
        "source_name":   m.get("source_name", ""),
        # Synopsis COMPLET (HOME-19) : couper à 200 caractères tranchait la phrase
        # du hero en plein milieu ; les clients limitent l'affichage en CSS.
        "overview":      (m.get("overview") or "").strip(),
        "runtime":       m.get("runtime", 0),
        "cached_at":     m.get("cached_at", ""),
        "added_at":      _added_at_of(m),        # s unix (null = inconnu → repli cached_at)
    }


_LIB_TMDB_TTL = 30.0            # s — la rangée « Saga » d'une fiche suit un scan en ≤ 30 s
_lib_tmdb_memo = [0.0, None]    # [ts, index]


def _library_by_tmdb() -> dict:
    """Index tmdb_id -> film léger de la biblio (dédupliqué, avec poster).
    Mémoïsé 30 s : recalculé à CHAQUE fiche (collection_movies n'est plus figé en
    cache), il ne doit pas relire/parser toute la table movies à chaque ouverture.
    ⚠️ Index PARTAGÉ entre requêtes : copier une entrée (dict(e)) avant de la modifier."""
    memo = _lib_tmdb_memo
    if memo[1] is not None and time.time() - memo[0] <= _LIB_TMDB_TTL:
        return memo[1]
    out: dict = {}
    for m in (get_cache().get_all_movies() or []):
        tid = m.get("tmdb_id")
        if tid and tid not in out and m.get("poster_path"):
            out[tid] = _movie_lightweight(m)
    memo[0], memo[1] = time.time(), out
    return out


def _collection_movies(collection_id, exclude=None) -> list:
    """Films d'une saga TMDB, triés par date ; marque ceux présents en biblio."""
    if not collection_id:
        return []
    try:
        data = get_tmdb().get_collection(int(collection_id)) or {}
    except Exception:
        return []
    lib = _library_by_tmdb()
    parts = sorted(data.get("parts", []), key=lambda p: (p.get("release_date") or "9999-99-99"))
    out: list = []
    for p in parts:
        pid = p.get("id")
        if not pid or pid == exclude:
            continue
        in_lib = lib.get(pid)
        rd = p.get("release_date") or ""
        out.append({
            "tmdb_id":      pid,
            "title":        p.get("title", ""),
            "year":         int(rd[:4]) if len(rd) >= 4 and rd[:4].isdigit() else 0,
            "poster_path":  (in_lib or {}).get("poster_path") or p.get("poster_path") or "",
            "vote_average": round(float(p.get("vote_average") or 0), 1),
            "in_library":   bool(in_lib),
            "file_path":    (in_lib or {}).get("file_path", ""),
        })
    return out


# ── Logo-titre TMDB du billboard (cache seul dans les requêtes, recherche en fond) ──
_logo_pending: set = set()
_logo_lock = threading.Lock()
_logo_thread = [None]


def _logo_worker():
    while True:
        with _logo_lock:
            if not _logo_pending:
                _logo_thread[0] = None
                return
            kind, tid = _logo_pending.pop()
        try:
            get_tmdb().logo_path(kind, tid)          # réseau + mise en cache
        except Exception as exc:
            print(f"[logo] {kind}/{tid} : {exc}", flush=True)


def _queue_logo(kind: str, tid: int) -> None:
    with _logo_lock:
        if len(_logo_pending) > 200:                # garde-fou : jamais de file sans fin
            return
        _logo_pending.add((kind, int(tid)))
        if _logo_thread[0] is None:
            t = threading.Thread(target=_logo_worker, daemon=True, name="cv-logo")
            _logo_thread[0] = t
            t.start()


def _home_logo(tid, kind: str = "movie") -> str:
    """logo_path d'un titre SANS réseau : "" si inconnu (la recherche part en fond)."""
    try:
        tid = int(tid or 0)
    except (TypeError, ValueError):
        return ""
    if tid <= 0:
        return ""
    try:
        p = get_tmdb().logo_path(kind, tid, network=False)
    except Exception:
        return ""
    if p is None:
        _queue_logo(kind, tid)
        return ""
    # Réponse PÉRIMÉE (logo 30 j, « aucun logo » 7 j) : servie telle quelle, mais
    # redemandée en fond — sinon un titre sans logo le resterait à vie sur l'accueil.
    try:
        _t = get_tmdb()
        row = _t.cache.get_api_cache_row(_t.logo_cache_key(kind, tid))
        if row and time.time() - float(row[1] or 0) > (_t.LOGO_TTL if p else _t.LOGO_TTL_NONE):
            _queue_logo(kind, tid)
    except Exception:
        pass
    return p


@app.route("/api/logos")
def api_logos():
    """Logos-titres TMDB (fr > en) d'une LISTE de titres, sans réseau : ceux déjà en
    cache reviennent tout de suite, les autres partent en recherche de fond
    (_queue_logo) et arriveront à la demande suivante. Sert aux vignettes paysage des
    rangées du site (style Netflix : le titre dessiné sur l'image).
    ?movie=603,1726&tv=1399 → {"movie": {"603": "/x.png", "1726": ""}, "tv": {...}}
    (80 identifiants au plus par type ; "" = pas de logo connu pour l'instant)."""
    out = {"movie": {}, "tv": {}}
    for kind in ("movie", "tv"):
        raw = (request.args.get(kind) or "")[:4000]
        for part in raw.split(","):
            if len(out[kind]) >= 80:
                break
            part = part.strip()
            if not part.isdigit() or part in out[kind]:
                continue
            out[kind][part] = _home_logo(int(part), kind) or ""
    resp = jsonify(out)
    resp.headers["Cache-Control"] = "private, max-age=300"
    return resp


# ── Date d'ajout (added_at) : rattrapage EN FOND depuis la date du fichier ────────
# Les fiches antérieures à la colonne n'ont pas de date (NULL). Un fil de fond, lancé
# paresseusement à la 1re requête bibliothèque (et au démarrage), lit la date de
# modification de chaque fichier (os.stat, 4 à la fois au plus, par paquets de 64,
# délai borné par paquet ; partage injoignable = sauté jusqu'au passage suivant) et
# l'écrit sans jamais écraser une date déjà connue. Jamais pendant une lecture vidéo,
# jamais dans une requête HTTP. Relancé toutes les 30 min pour les restes.
_ADDED_BF_WORKERS = 4
_ADDED_BF_CHUNK = 64
_ADDED_BF_TIMEOUT = 15.0        # s max par paquet (un partage qui pend ne bloque rien)
_ADDED_BF_PERIOD = 1800
_added_bf = {"started": False, "last": None}
_added_bf_lock = threading.Lock()


def _share_root(path: str) -> str:
    p = (path or "").replace("/", "\\")
    if p.startswith("\\\\"):
        parts = [x for x in p[2:].split("\\") if x]
        return "\\\\" + "\\".join(parts[:2]) if len(parts) >= 2 else p
    drive = os.path.splitdrive(p)[0]
    return (drive + "\\") if drive else ""


def _added_at_backfill_once(cache=None, workers: int = _ADDED_BF_WORKERS,
                            max_rows: int | None = None, wait_streams: bool = True) -> dict:
    """Un passage de rattrapage. Renvoie un compte-rendu (utilisé par les tests)."""
    from concurrent.futures import ThreadPoolExecutor, wait as _fwait
    cache = cache or get_cache()
    now = int(time.time())
    rep = {"movies": 0, "episodes": 0, "failed": 0, "skipped_roots": [], "took_s": 0.0}
    t0 = time.time()
    dead: set = set()
    alive: set = set()
    ex = ThreadPoolExecutor(max_workers=max(1, int(workers)), thread_name_prefix="cv-added-stat")

    def _mtime(fp):
        # Date d'ARRIVÉE sur le NAS, pas la date du fichier d'origine : une copie
        # garde la date de modification de la source (parfois des années avant) mais
        # sa date de CRÉATION est celle de la copie ; un téléchargement finit à sa
        # date de modification. On prend la plus récente des deux (jamais dans le futur).
        st = os.stat(fp)
        born = getattr(st, "st_birthtime", None) or (st.st_ctime if os.name == "nt" else 0)
        return max(st.st_mtime, born or 0)

    try:
        for table in ("movies", "episodes"):
            pending = cache.added_at_pending(table, limit=max_rows or 10 ** 7)
            for i in range(0, len(pending), _ADDED_BF_CHUNK):
                if wait_streams:
                    while _background_should_yield():  # jamais pendant une lecture
                        time.sleep(5)
                chunk = pending[i:i + _ADDED_BF_CHUNK]
                # Racines (partages) jamais testées : sonde bornée, une seule fois.
                for root in {_share_root(fp) for fp in chunk} - alive - dead:
                    f = ex.submit(os.path.isdir, root) if root else None
                    try:
                        ok = bool(f.result(timeout=5)) if f else False
                    except Exception:
                        ok = False
                    (alive if ok else dead).add(root)
                todo = [fp for fp in chunk if _share_root(fp) in alive]
                futs = {ex.submit(_mtime, fp): fp for fp in todo}
                done, not_done = _fwait(futs, timeout=_ADDED_BF_TIMEOUT)
                pairs = []
                for f in done:
                    try:
                        mt = int(f.result())
                    except Exception:
                        rep["failed"] += 1
                        continue
                    if mt > 0:
                        pairs.append((futs[f], min(mt, now)))
                for f in not_done:                       # partage devenu muet
                    f.cancel()
                    root = _share_root(futs[f])
                    alive.discard(root)
                    dead.add(root)
                if pairs:
                    rep[table] += cache.set_added_at(table, pairs)
                time.sleep(0.1)                           # laisse respirer le NAS
    finally:
        ex.shutdown(wait=False, cancel_futures=True)
    rep["skipped_roots"] = sorted(r for r in dead if r)
    # Fichiers déjà connus sous un autre chemin (dossier renommé, film déplacé) :
    # ils retrouvent leur date de PREMIÈRE vue (ne recule jamais qu'une date).
    try:
        fix = cache.repair_added_at()
        rep["renamed_fixed"] = fix.get("episodes", 0) + fix.get("movies", 0)
    except Exception as exc:
        rep["renamed_fixed"] = 0
        print(f"[added_at] dates des fichiers renommés : {exc}", flush=True)
    rep["took_s"] = round(time.time() - t0, 2)
    return rep


def _added_at_backfill_loop(initial_delay: float = 20.0):
    time.sleep(initial_delay)
    while True:
        try:
            rep = _added_at_backfill_once()
            _added_bf["last"] = dict(rep, at=int(time.time()))
            if rep["movies"] or rep["episodes"] or rep["skipped_roots"] or rep.get("renamed_fixed"):
                print(f"[added_at] {rep['movies']} film(s), {rep['episodes']} episode(s) dates "
                      f"en {rep['took_s']} s ; echecs={rep['failed']} ; partages sautes="
                      f"{len(rep['skipped_roots'])} ; renommes recales={rep.get('renamed_fixed', 0)}", flush=True)
        except Exception as exc:
            print(f"[added_at] rattrapage : {exc}", flush=True)
        time.sleep(_ADDED_BF_PERIOD)


def _ensure_added_at_backfill(boot: bool = False) -> None:
    """Lance (une seule fois, en fond, sans attendre) le rattrapage des dates d'ajout.
    Coupé par CV_NO_ADDED_BACKFILL=1 ; le lancement PARESSEUX (depuis une requête)
    l'est aussi par CV_NO_AUTOPILOT=1 (tests / outils qui importent server.py)."""
    if _added_bf["started"]:
        return
    if os.environ.get("CV_NO_ADDED_BACKFILL") == "1":
        return
    if not boot and os.environ.get("CV_NO_AUTOPILOT") == "1":
        return
    with _added_bf_lock:
        if _added_bf["started"]:
            return
        _added_bf["started"] = True
    threading.Thread(target=_added_at_backfill_loop, daemon=True, name="cv-added-at").start()


# ── Titres similaires (fiche film / série) ────────────────────────────────────────
def _similar_library_index(mt: str) -> dict:
    """tmdb_id → titre PRÉSENT de la bibliothèque (forme de /api/movies/similar)."""
    out: dict = {}
    if mt == "movie":
        for tid, m in _library_by_tmdb().items():
            out[tid] = {
                "tmdb_id": tid, "media_type": "movie", "title": m.get("title") or "",
                "year": int(m.get("year") or 0), "poster_path": m.get("poster_path") or "",
                "backdrop_path": m.get("backdrop_path") or "",
                "vote_average": m.get("vote_average") or 0,
                "vote_count": int(m.get("vote_count") or 0),
                "genres": list(m.get("genres") or []),
                "in_library": True, "file_path": m.get("file_path") or "",
            }
        return out
    grp = _series_group_idx or {}
    for r in get_cache()._conn().execute(
            "SELECT t.tmdb_id, t.show_key, t.name, t.show_name, t.first_air_date, "
            "t.poster_path, t.backdrop_path, t.vote_average, t.genres FROM tv_shows t "
            "WHERE t.tmdb_id>0 AND EXISTS (SELECT 1 FROM episodes e WHERE "
            "e.show_key=t.show_key AND COALESCE(e.missing,0)=0) ORDER BY t.show_key").fetchall():
        tid = r["tmdb_id"]
        prev = out.get(tid)
        # Clé représentative : celle de la carte /api/series (1re du groupe fusionné).
        if prev and not (r["show_key"] in grp and grp[r["show_key"]][0] == r["show_key"]):
            continue
        fad = (r["first_air_date"] or "")[:4]
        out[tid] = {
            "tmdb_id": tid, "media_type": "tv", "title": r["name"] or r["show_name"] or "",
            "year": int(fad) if fad.isdigit() else 0,
            "poster_path": r["poster_path"] or (prev or {}).get("poster_path", ""),
            "backdrop_path": r["backdrop_path"] or (prev or {}).get("backdrop_path", ""),
            "vote_average": round(float(r["vote_average"] or 0), 1), "vote_count": 0,
            "genres": _parse_json(r["genres"] or "[]"),
            "in_library": True, "show_key": r["show_key"],
        }
    return out


@app.route("/api/movies/similar")
def api_movies_similar():
    """Titres similaires : ceux de la BIBLIOTHÈQUE d'abord (recommandés par TMDB,
    puis voisins de genres pris dans la biblio), ensuite les recommandations TMDB
    absentes (demandables).
    ?tmdb_id=<id>&type=movie|tv → {"results": [{tmdb_id, media_type, title, year,
    poster_path, backdrop_path, in_library, file_path? (film présent),
    show_key? (série présente), vote_average, source: "tmdb"|"library"}]}"""
    try:
        tid = int(request.args.get("tmdb_id") or 0)
    except (TypeError, ValueError):
        tid = 0
    mt = "tv" if (request.args.get("type") or "").lower() in ("tv", "series", "serie") else "movie"
    if tid <= 0:
        return jsonify({"results": []})
    try:
        limit = max(1, min(int(request.args.get("limit") or 24), 40))
    except (TypeError, ValueError):
        limit = 24
    try:
        recs = get_tmdb().recommendations(mt, tid, limit=30)
    except Exception as exc:
        print(f"[similar] TMDB {mt}/{tid} : {exc}", flush=True)
        recs = []
    try:
        lib = _similar_library_index(mt)
    except Exception as exc:
        print(f"[similar] index biblio : {exc}", flush=True)
        lib = {}

    def _pub(x: dict, source: str) -> dict:
        o = {k: x.get(k) for k in ("tmdb_id", "media_type", "title", "year", "poster_path",
                                  "backdrop_path", "vote_average")}
        o["in_library"] = bool(x.get("in_library"))
        if o["in_library"] and mt == "movie":
            o["file_path"] = x.get("file_path") or ""
        if o["in_library"] and mt == "tv":
            o["show_key"] = x.get("show_key") or ""
        o["source"] = source
        return o

    in_lib, out_lib, seen = [], [], {tid}
    for r in recs:
        rid = r.get("tmdb_id")
        if not rid or rid in seen:
            continue
        seen.add(rid)
        hit = lib.get(rid)
        if hit:
            x = dict(hit)
            x["poster_path"] = hit.get("poster_path") or r.get("poster_path") or ""
            x["backdrop_path"] = hit.get("backdrop_path") or r.get("backdrop_path") or ""
            in_lib.append(_pub(x, "tmdb"))
        else:
            out_lib.append(_pub(dict(r, in_library=False), "tmdb"))

    # Peu de recommandations présentes → voisins de GENRES pris dans la biblio
    # (note pondérée), pour que la rangée « Dans ta bibliothèque » soit jouable.
    if len(in_lib) < 8 and lib:
        src = lib.get(tid)
        genres = set(src.get("genres") or []) if src else set()
        if not genres:
            try:
                det = (get_tmdb().get_details(tid) if mt == "movie"
                       else get_tmdb().get_tv_details(tid)) or {}
                genres = {g.get("name") for g in det.get("genres") or [] if g.get("name")}
            except Exception:
                genres = set()
        if genres:
            def _score(x):
                gs = set(x.get("genres") or [])
                inter = len(genres & gs)
                union = len(genres | gs) or 1
                v = int(x.get("vote_count") or 0)
                wr = (v / (v + 200.0)) * float(x.get("vote_average") or 0) if v else float(x.get("vote_average") or 0) * 0.5
                return (inter / union) * 10 + wr
            cands = [x for t2, x in lib.items() if t2 not in seen and x.get("poster_path")
                     and len(genres & set(x.get("genres") or [])) >= min(2, len(genres))]
            cands.sort(key=_score, reverse=True)
            for x in cands[:max(0, 8 - len(in_lib))]:
                seen.add(x["tmdb_id"])
                in_lib.append(_pub(x, "library"))
    return jsonify({"results": (in_lib + out_lib)[:limit]})


# ── Home page ─────────────────────────────────────────────────────────────────
@app.route("/api/home")
@_cached_json(10)
def api_home():
    """Aggregated home-page data: featured, new movies/shows, top-rated, genres."""
    _ensure_added_at_backfill()
    cache = get_cache()
    movies = cache.get_all_movies() or []
    shows  = cache.get_all_tv_shows() or []

    # Deduplicate movies by tmdb_id (same film scanned from multiple paths)
    _seen_ids: set = set()
    _deduped: list = []
    _first_add: dict = {}                     # tmdb_id → added_at de la 1re copie
    for _m in movies:
        _tid = _m.get("tmdb_id")
        _key = _tid if _tid else _m.get("file_path", "")
        _a = _added_at_of(_m)
        if _tid and _a:
            _first_add[_tid] = min(_a, _first_add.get(_tid) or _a)
        if _key not in _seen_ids:
            _seen_ids.add(_key)
            _deduped.append(_m)
    movies = _deduped
    for _m in movies:
        if _m.get("tmdb_id") in _first_add:
            _m["added_at"] = _first_add[_m["tmdb_id"]]

    # Date d'ajout d'une série = son épisode présent le plus récent.
    _show_added: dict = {}
    try:
        for _r in cache._conn().execute(
                "SELECT show_key, MAX(added_at) FROM episodes WHERE COALESCE(missing,0)=0 "
                "AND added_at>0 GROUP BY show_key").fetchall():
            _show_added[_r[0]] = int(_r[1])
    except Exception:
        pass
    for _s in shows:
        _s["added_at"] = _show_added.get(_s.get("show_key", ""))

    # Nouveautés : tri par DATE D'AJOUT réelle (added_at ; repli cached_at, qui est
    # réécrit à chaque rescan et faisait remonter de vieux titres).
    movies_new = sorted(movies, key=_added_ts, reverse=True)
    shows_new  = sorted(shows,  key=_added_ts, reverse=True)

    # Only keep items that have a poster (confirmed TMDB match)
    movies_new = [m for m in movies_new if m.get("poster_path")]
    shows_new  = [s for s in shows_new  if s.get("poster_path")]

    # Featured: movies that have a backdrop + tmdb_id (good quality metadata)
    featured = [m for m in movies_new if m.get("backdrop_path") and m.get("tmdb_id")][:10]
    if not featured:
        featured = movies_new[:8]

    # ── Classement PONDÉRÉ (HOME-06) ──────────────────────────────────────────
    # La note brute mettait en tête un « 10/10 sur 1 vote ». Score bayésien (IMDb) :
    #   WR = v/(v+m)·R + m/(v+m)·C   (m = 200 votes, C = moyenne de la biblio)
    # et exclusion sous 50 votes. Les rangées de genre ajoutent un bonus de
    # RÉCENCE (sortie récente, ajout récent) et TOURNENT chaque jour, par compte,
    # au lieu d'afficher toujours les mêmes 15 titres en A-B (tri alphabétique).
    import random as _rnd_home
    import datetime as _dtm_home
    user  = _get_user()
    uid   = user["id"] if user else 0
    marks = _user_movie_marks(uid) if user else None
    _BAYES_M, _MIN_VOTES, _ROW = 200, 50, 15
    rated = [m for m in movies if float(m.get("vote_average") or 0) > 0
             and int(m.get("vote_count") or 0) > 0]
    _C = (sum(float(m["vote_average"]) for m in rated) / len(rated)) if rated else 6.5

    def _wr(m: dict) -> float:
        v = int(m.get("vote_count") or 0)
        r = float(m.get("vote_average") or 0)
        return (v / (v + _BAYES_M)) * r + (_BAYES_M / (v + _BAYES_M)) * _C

    _today   = _dtm_home.date.today()
    _now_ts  = time.time()

    def _recency(m: dict) -> float:
        b = 0.0
        y = int(m.get("year") or 0)
        if y:
            b += max(0.0, 1.0 - (_today.year - y) / 12.0) * 0.45     # sortie récente
        _at = _added_ts(m)                                            # added_at, repli cached_at
        if _at > 0:
            age = (_now_ts - _at) / 86400
            if 0 <= age < 45:
                b += 0.25 * (1 - age / 45)                            # arrivée récente
        return b

    def _mkey(m: dict):
        return m.get("tmdb_id") or m.get("file_path", "")

    def _seen(m: dict) -> bool:
        if not marks:
            return False
        tid = m.get("tmdb_id") or 0
        return m.get("file_path", "") in marks["w_paths"] or bool(tid and tid in marks["w_tids"])

    top_rated = sorted(
        [m for m in movies if m.get("poster_path") and int(m.get("vote_count") or 0) >= _MIN_VOTES],
        key=_wr, reverse=True)[:20]

    # Top 10 : les plus regardés par la famille sur 30 jours (vrais visionnages),
    # complété par le score pondéré — jamais un 10/10 à 1 vote.
    top10: list = []
    top10_source = "rating"
    try:
        _rows = get_user_db()._conn().execute(
            "SELECT tmdb_id, COUNT(DISTINCT user_id) AS u, COUNT(*) AS n, MAX(watched_at) AS last "
            "FROM watch_history WHERE media_type='movie' AND completed=1 "
            "AND COALESCE(source,'play')='play' AND tmdb_id>0 AND watched_at>=? "
            "GROUP BY tmdb_id ORDER BY u DESC, n DESC, last DESC LIMIT 40",
            (int(_now_ts) - 30 * 86400,)).fetchall()
        _by_tid = {m.get("tmdb_id"): m for m in movies if m.get("tmdb_id") and m.get("poster_path")}
        for r in _rows:
            m = _by_tid.get(r["tmdb_id"])
            if m is not None:
                top10.append(m)
            if len(top10) >= 10:
                break
        if top10:
            top10_source = "views"
    except Exception:
        top10 = []
    _in_top = {_mkey(m) for m in top10}
    for m in top_rated:
        if len(top10) >= 10:
            break
        if _mkey(m) not in _in_top:
            top10.append(m)
            _in_top.add(_mkey(m))

    # Rangées de genre : 6 genres les plus fournis ; dans chacun, les ~45 meilleurs
    # (score pondéré + récence, non vus d'abord) → tirage QUOTIDIEN de 15 par compte,
    # re-trié par score ; aucun titre répété d'une rangée à l'autre ni du Top 10.
    genre_map: dict[str, list] = {}
    for m in movies:
        for g in (_parse_json(m.get("genres", "[]"))):
            gname = g.get("name") if isinstance(g, dict) else str(g)
            if gname:
                genre_map.setdefault(gname, []).append(m)
    _used = set(_in_top)
    top_genres: list = []
    for gname, items in sorted(genre_map.items(), key=lambda x: len(x[1]), reverse=True)[:6]:
        def _gscore(m):
            return _wr(m) + _recency(m)
        cands = sorted([m for m in items if m.get("poster_path")], key=_gscore, reverse=True)
        solid = [m for m in cands if int(m.get("vote_count") or 0) >= _MIN_VOTES and _mkey(m) not in _used]
        pool  = [m for m in solid if not _seen(m)]
        if len(pool) < _ROW:
            pool += [m for m in solid if _seen(m)]
        pool = pool[:45]
        rng  = _rnd_home.Random(f"{_today.isoformat()}:{uid}:{gname}")
        pick = sorted(rng.sample(pool, min(_ROW, len(pool))), key=_gscore, reverse=True)
        if len(pick) < _ROW:                     # genre peu fourni : on complète
            _pk = {_mkey(m) for m in pick}
            pick += [m for m in cands if _mkey(m) not in _used and _mkey(m) not in _pk][:_ROW - len(pick)]
        _used.update(_mkey(m) for m in pick)
        top_genres.append((gname, pick))

    # Recently added episodes (one entry per show)
    try:
        conn = cache._conn()
        ep_rows = conn.execute("""
            SELECT e.show_key, e.file_path, e.season_number, e.episode_number,
                   e.title, e.still_path, e.cached_at,
                   s.name, s.poster_path, s.backdrop_path, s.tmdb_id, e.added_at
            FROM episodes e
            LEFT JOIN tv_shows s ON e.show_key = s.show_key
            WHERE COALESCE(e.missing,0)=0
            ORDER BY COALESCE(e.added_at, CAST(strftime('%s', e.cached_at) AS INTEGER)) DESC
            LIMIT 80
        """).fetchall()
        seen_shows: set = set()
        new_episodes = []
        for row in ep_rows:
            sk = row[0]
            if sk not in seen_shows:
                seen_shows.add(sk)
                new_episodes.append({
                    "show_key":       sk,
                    "file_path":      row[1],
                    "season_number":  row[2],
                    "episode_number": row[3],
                    "episode_title":  row[4] or "",
                    "still_path":     row[5] or "",
                    "cached_at":      row[6] or "",
                    "show_name":      row[7] or sk,
                    "poster_path":    row[8] or "",
                    "backdrop_path":  row[9] or "",
                    "tmdb_id":        row[10] or 0,
                    "added_at":       int(row[11]) if row[11] else None,
                })
        new_episodes = new_episodes[:15]
    except Exception:
        new_episodes = []

    # Favoris séries du compte (résolus sur les dossiers jumeaux).
    _sfav = get_user_db().favorite_keys(uid, "show") if user else {}

    # Shows lightweight
    def _show_lw(s: dict) -> dict:
        sk = s.get("show_key", "")
        return {
            "show_key":          sk,
            "name":              s.get("name") or s.get("show_name", ""),
            "poster_path":       s.get("poster_path", ""),
            "backdrop_path":     s.get("backdrop_path", ""),
            "vote_average":      round(float(s.get("vote_average") or 0), 1),
            "first_air_date":    s.get("first_air_date", ""),
            "number_of_seasons": s.get("number_of_seasons", 0),
            "overview":          (s.get("overview") or "").strip(),   # complet (HOME-19)
            "tmdb_id":           s.get("tmdb_id", 0),
            "cached_at":         s.get("cached_at", ""),
            "added_at":          s.get("added_at"),     # s unix ; null = inconnu
            "favorite":          bool(_sfav) and any(k in _sfav for k in _series_group_keys(sk)),
        }

    def _lw(m: dict) -> dict:
        d = _movie_lightweight(m)
        if marks:
            _annotate_movie(d, marks)            # « vu » / « Ma liste » de CE compte
        return d

    # Top 10 séries : épisodes vus par la famille sur 30 jours, sinon score pondéré
    # (vote_count lu dans le cache TMDB local, sans réseau).
    top10_shows: list = []
    try:
        _vc = _show_vote_counts()
        _by_stid: dict = {}
        for s in shows:
            if s.get("tmdb_id") and s.get("poster_path") and s["tmdb_id"] not in _by_stid:
                _by_stid[s["tmdb_id"]] = s
        _rows = get_user_db()._conn().execute(
            "SELECT tmdb_id, COUNT(DISTINCT user_id) AS u, COUNT(DISTINCT file_path) AS n, "
            "MAX(watched_at) AS last FROM watch_history WHERE media_type='episode' "
            "AND completed=1 AND COALESCE(source,'play')='play' AND tmdb_id>0 AND watched_at>=? "
            "GROUP BY tmdb_id ORDER BY u DESC, n DESC, last DESC LIMIT 30",
            (int(_now_ts) - 30 * 86400,)).fetchall()
        for r in _rows:
            s = _by_stid.get(r["tmdb_id"])
            if s is not None and s not in top10_shows:
                top10_shows.append(s)
            if len(top10_shows) >= 10:
                break
        _sr = [s for s in _by_stid.values() if _vc.get(s["tmdb_id"], 0) >= _MIN_VOTES]
        if _sr:
            _sC = sum(float(s.get("vote_average") or 0) for s in _sr) / len(_sr)
            def _swr(s):
                v = _vc.get(s["tmdb_id"], 0)
                return (v / (v + _BAYES_M)) * float(s.get("vote_average") or 0) + (_BAYES_M / (v + _BAYES_M)) * _sC
            _ids = {s["tmdb_id"] for s in top10_shows}
            for s in sorted(_sr, key=_swr, reverse=True):
                if len(top10_shows) >= 10:
                    break
                if s["tmdb_id"] not in _ids:
                    top10_shows.append(s)
                    _ids.add(s["tmdb_id"])
    except Exception:
        top10_shows = []

    def _hero(m: dict) -> dict:
        d = _lw(m)
        # Pastille d'âge du hero (web) : caches locaux seulement, jamais de réseau.
        d["certification"] = _cached_certification(d.get("tmdb_id")) if d.get("tmdb_id") else ""
        # Logo-titre du billboard : cache SEUL (jamais de réseau dans /api/home) ; les
        # logos inconnus sont cherchés en fond et apparaissent au chargement suivant.
        d["logo_path"] = _home_logo(d.get("tmdb_id"))
        return d

    return jsonify({
        "featured":     [_hero(m) for m in featured],
        "new_movies":   [_lw(m) for m in movies_new[:20]],
        "new_shows":    [_show_lw(s) for s in shows_new[:20]],
        "top_rated":    [_lw(m) for m in top_rated],
        "new_episodes": new_episodes,
        # Forme historique (objet ; l'ordre des clés n'est PAS garanti en JSON)…
        "by_genre":     {g: [_lw(m) for m in items] for g, items in top_genres},
        # …et forme ORDONNÉE (du genre le plus fourni au moins fourni).
        "genres":       [{"name": g, "items": [_lw(m) for m in items]} for g, items in top_genres],
        "top10":        [dict(_lw(m), rank=i + 1) for i, m in enumerate(top10)],
        "top10_source": top10_source,          # "views" (30 j) ou "rating" (score pondéré)
        "top10_shows":  [dict(_show_lw(s), rank=i + 1) for i, s in enumerate(top10_shows)],
    })


_show_votes_cache: dict = {"ts": 0.0, "data": {}}


def _show_vote_counts() -> dict:
    """{tmdb_id: vote_count} des séries, lu dans le cache TMDB LOCAL (api_cache,
    clé = celle de TMDBClient._get pour tv/{id}) — tv_shows n'a pas de vote_count.
    Aucune requête réseau ; mémorisé 1 h."""
    import hashlib as _hl
    if time.time() - _show_votes_cache["ts"] < 3600 and _show_votes_cache["data"]:
        return _show_votes_cache["data"]
    out: dict = {}
    try:
        conn = get_cache()._conn()
        ids = [r[0] for r in conn.execute("SELECT DISTINCT tmdb_id FROM tv_shows WHERE tmdb_id>0").fetchall()]
        keymap = {}
        try:
            # Formule OFFICIELLE du client TMDB (une seule source de vérité pour la clé).
            from app.api.tmdb import TMDBClient as _TC
            _ckey = _TC.cache_key
        except Exception:
            def _ckey(ep):
                p = json.dumps({"language": "fr-FR"}, sort_keys=True, ensure_ascii=False)
                return "tmdb:" + _hl.md5(f"{ep}?{p}".encode("utf-8")).hexdigest()
        for t in ids:
            keymap[_ckey(f"tv/{t}")] = t
        keys = list(keymap)
        for i in range(0, len(keys), 400):
            chunk = keys[i:i + 400]
            for k, data in conn.execute(
                    f"SELECT key, data FROM api_cache WHERE key IN ({','.join('?' * len(chunk))})",
                    chunk).fetchall():
                try:
                    out[keymap[k]] = int((json.loads(data) or {}).get("vote_count") or 0)
                except Exception:
                    pass
    except Exception:
        pass
    _show_votes_cache.update(ts=time.time(), data=out)
    return out


@app.route("/api/watch-activity")
def api_watch_activity():
    """« Mon activité » : combien de fois (et quand) l'utilisateur a vu ce titre."""
    user = _get_user()
    if not user:
        return jsonify({"count": 0, "watches": []})
    try:
        tmdb_id = int(request.args.get("tmdb_id") or 0)
    except (TypeError, ValueError):
        tmdb_id = 0
    mt = request.args.get("type", "movie")
    if not tmdb_id:
        return jsonify({"count": 0, "watches": []})
    udb  = get_user_db()
    rows = [dict(r) for r in udb.title_activity(user["id"], tmdb_id, mt)]
    # Union avec les crochets « Vu » SANS historique (marqués avant l'écriture de
    # l'historique manuel, ou repris de l'ancien « vu » global) : sinon la fiche
    # cochée « Vu » affichait « Pas encore vu ».
    wt = udb.watched_times(user["id"])
    in_hist = {r.get("file_path") for r in rows}
    conn = get_cache()._conn()
    try:
        if mt == "tv":
            cand = conn.execute(
                "SELECT e.file_path, e.season_number, e.episode_number, e.title FROM episodes e "
                "JOIN tv_shows s ON e.show_key=s.show_key WHERE s.tmdb_id=?", (tmdb_id,)).fetchall()
            for c in cand:
                if c["file_path"] in wt and c["file_path"] not in in_hist:
                    in_hist.add(c["file_path"])
                    rows.append({"watched_at": wt[c["file_path"]], "season": c["season_number"] or 0,
                                 "episode": c["episode_number"] or 0, "title": c["title"] or "",
                                 "file_path": c["file_path"], "source": "manual"})
        else:
            cand = conn.execute("SELECT file_path, title FROM movies WHERE tmdb_id=?",
                                (tmdb_id,)).fetchall()
            if not rows:
                hit = [c for c in cand if c["file_path"] in wt]
                if hit:
                    c = max(hit, key=lambda c: wt[c["file_path"]])
                    rows.append({"watched_at": wt[c["file_path"]], "season": 0, "episode": 0,
                                 "title": c["title"] or "", "file_path": c["file_path"],
                                 "source": "manual"})
        watched_now = any(c["file_path"] in wt for c in cand)
    except Exception:
        watched_now = bool(rows)
    rows.sort(key=lambda r: r.get("watched_at") or 0, reverse=True)
    plays = sum(1 for r in rows if r.get("source", "play") == "play")
    return jsonify({
        # Film : nombre de visionnages (un marquage manuel compte pour 1) ;
        # série : nombre d'ÉPISODES DISTINCTS vus (avant : lignes d'historique, donc
        # un épisode repris deux fois comptait double).
        "count": len({r.get("file_path") for r in rows}) if mt == "tv" else len(rows),
        "plays": plays,                          # vrais visionnages (lecture ≥ 90 %)
        "watched": watched_now,                  # crochet « Vu » actuel du compte
        "manual_only": bool(rows) and plays == 0,  # → « Marqué comme vu le … »
        "watches": [
            {"watched_at": r["watched_at"], "season": r["season"], "episode": r["episode"],
             "title": r["title"], "manual": r.get("source") == "manual"}
            for r in rows
        ],
    })


# TMDB stocke production_countries en NOMS (pas en codes ISO) → table de correspondance
# pour la carte mondiale (codes alignés sur les CENTROIDS du globe).
_NAME2CODE = {
    "United States of America": "US", "United States": "US", "USA": "US",
    "France": "FR", "United Kingdom": "GB", "UK": "GB", "Japan": "JP",
    "South Korea": "KR", "Korea": "KR", "India": "IN", "Germany": "DE",
    "Italy": "IT", "Spain": "ES", "China": "CN", "Canada": "CA",
    "Australia": "AU", "Brazil": "BR", "Mexico": "MX", "Russia": "RU",
    "Russian Federation": "RU", "Sweden": "SE", "Denmark": "DK", "Belgium": "BE",
    "Netherlands": "NL", "Argentina": "AR", "Hong Kong": "HK", "Iran": "IR",
    "Norway": "NO", "Poland": "PL", "Turkey": "TR", "Türkiye": "TR",
    "Thailand": "TH", "Ireland": "IE", "New Zealand": "NZ", "Portugal": "PT",
    "Greece": "GR", "Switzerland": "CH", "Austria": "AT", "Finland": "FI",
    "Czech Republic": "CZ", "Czechia": "CZ", "Hungary": "HU", "Romania": "RO",
    "South Africa": "ZA", "Egypt": "EG", "Morocco": "MA", "Nigeria": "NG",
    "Colombia": "CO", "Chile": "CL", "Peru": "PE", "Cuba": "CU",
    "Philippines": "PH", "Indonesia": "ID", "Malaysia": "MY", "Vietnam": "VN",
    "Taiwan": "TW", "Singapore": "SG", "Israel": "IL", "Lebanon": "LB",
    "Ukraine": "UA", "Bulgaria": "BG", "Croatia": "HR", "Serbia": "RS",
    "Iceland": "IS", "Luxembourg": "LU", "Estonia": "EE", "Lithuania": "LT",
    "Slovakia": "SK", "Slovenia": "SI", "Georgia": "GE", "Armenia": "AM",
    "Algeria": "DZ", "Tunisia": "TN", "Senegal": "SN", "Kenya": "KE",
    "Pakistan": "PK", "Bangladesh": "BD", "Sri Lanka": "LK", "Nepal": "NP",
    "Uruguay": "UY", "Venezuela": "VE", "Bolivia": "BO", "Ecuador": "EC",
}

def _country_code_name(entry):
    """Résout (code ISO, nom affichable) depuis une entrée production_countries
    qui peut être un dict TMDB {iso_3166_1,name} OU un simple nom (str)."""
    if isinstance(entry, dict):
        code = (entry.get("iso_3166_1") or "").upper()
        name = entry.get("name") or code
        if not code and name:
            code = _NAME2CODE.get(name.strip(), "")
        return code, name
    if isinstance(entry, str):
        name = entry.strip()
        return _NAME2CODE.get(name, ""), name
    return "", ""


@app.route("/api/me/countries")
def api_me_countries():
    """Carte mondiale : pays d'origine des films terminés par l'utilisateur."""
    user = _get_user()
    if not user:
        return jsonify({"countries": [], "total": 0, "films": 0})
    rows = get_user_db()._conn().execute("""
        SELECT DISTINCT tmdb_id FROM watch_history
        WHERE user_id=? AND media_type='movie' AND completed=1 AND tmdb_id!=0
    """, (user["id"],)).fetchall()
    tmdb_ids = [r[0] for r in rows]
    if not tmdb_ids:
        return jsonify({"countries": [], "total": 0, "films": 0})
    counts: dict = {}
    names: dict = {}
    films_by_code: dict = {}
    films = 0
    cconn = get_cache()._conn()
    qmarks = ",".join("?" * len(tmdb_ids))
    mrows = cconn.execute(
        f"SELECT tmdb_id, title, year, poster_path, production_countries "
        f"FROM movies WHERE tmdb_id IN ({qmarks})",
        tmdb_ids,
    ).fetchall()
    seen: set = set()
    for row in mrows:
        tid = row["tmdb_id"]
        if tid in seen:
            continue
        seen.add(tid)
        films += 1
        film = {
            "tmdb_id": tid,
            "title": row["title"] or "",
            "year": row["year"] or 0,
            "poster_path": row["poster_path"] or "",
        }
        for c in _parse_json(row["production_countries"] or "[]"):
            code, cname = _country_code_name(c)
            if code:
                counts[code] = counts.get(code, 0) + 1
                if cname:
                    names[code] = cname
                films_by_code.setdefault(code, []).append(film)
    # Tri chronologique des films de chaque pays (plus ancien → plus récent).
    for code in films_by_code:
        films_by_code[code].sort(key=lambda f: f["year"] or 0)
    out = sorted(
        [{"code": k, "name": names.get(k, k), "count": v, "films": films_by_code.get(k, [])}
         for k, v in counts.items()],
        key=lambda x: -x["count"],
    )
    return jsonify({"countries": out, "total": len(out), "films": films})


def _spotify_app_token():
    """Jeton applicatif Spotify (Client Credentials), mis en cache jusqu'à expiration."""
    import time as _t, base64, requests as _r
    if _spotify_token["token"] and _t.time() < _spotify_token["exp"] - 30:
        return _spotify_token["token"]
    if not (SPOTIFY_CLIENT_ID and SPOTIFY_CLIENT_SECRET):
        return None                        # aucune clé Spotify sur cette installation
    try:
        auth = base64.b64encode(f"{SPOTIFY_CLIENT_ID}:{SPOTIFY_CLIENT_SECRET}".encode()).decode()
        resp = _r.post("https://accounts.spotify.com/api/token",
                       data={"grant_type": "client_credentials"},
                       headers={"Authorization": f"Basic {auth}"}, timeout=8)
        d = resp.json()
        _spotify_token["token"] = d.get("access_token")
        _spotify_token["exp"] = _t.time() + (d.get("expires_in") or 3600)
        return _spotify_token["token"]
    except Exception:
        return None


@app.route("/api/spotify/soundtrack")
def api_spotify_soundtrack():
    """Bande originale officielle : extrait, pochette et lien (Spotify si le même album
    y est, sinon Deezer / Apple Music). Rien de sûr → {"album": null}."""
    q = (request.args.get("q") or "").strip()
    if not q:
        return jsonify({"album": None})
    is_series = request.args.get("series") == "1"
    tmdb_id = request.args.get("tmdb", 0, type=int) or _theme_tmdb_id(q, is_series)
    ckey = f"ost3:{int(is_series)}:{tmdb_id or q.lower()}"
    # 30 j pour un album trouvé, 1 j pour « rien trouvé » (il peut sortir plus tard).
    _row = get_cache().get_api_cache_row(ckey)
    if _row is not None:
        try:
            _obj = json.loads(_row[0])
            _ttl = 30 * 86400 if (_obj or {}).get("album") else 86400
            if time.time() - _row[1] <= _ttl:
                return jsonify(_obj)
        except Exception:
            pass
    info = _theme_info(q, is_series, tmdb_id)
    found = theme_music.official_album(info, _theme_get_json)
    if not found:
        return jsonify({"album": None})          # pas de cache : peut-être une panne
    url = found.get("link") or ""
    tok = _spotify_app_token()
    if tok:
        import requests as _r
        try:
            r = _r.get("https://api.spotify.com/v1/search",
                       params={"q": f"{found['album']} {found['artist']}", "type": "album",
                               "limit": 10, "market": "FR"},
                       headers={"Authorization": f"Bearer {tok}"}, timeout=8)
            variants = theme_music.title_variants(info["titles"])
            for a in r.json().get("albums", {}).get("items", []):
                if theme_music.album_match(a.get("name"), variants, is_series) is not None:
                    url = (a.get("external_urls") or {}).get("spotify") or url
                    break
        except Exception:
            pass
    result = {"album": {"name": found["album"], "url": url, "image": found.get("image") or "",
                        "preview": found["url"]}}
    # L'extrait Deezer est signé et expire : on ne le garde qu'une heure.
    if found["source"] != "deezer":
        get_cache().set_api_cache(ckey, json.dumps(result))
    else:
        kept = {"album": dict(result["album"], preview="")}
        get_cache().set_api_cache(ckey, json.dumps(kept))
    return jsonify(result)


@app.route("/api/shazam/recognize", methods=["POST"])
def api_shazam_recognize():
    """Reconnaissance audio (Shazam via RapidAPI) : reçoit un extrait audio brut,
    renvoie le titre identifié. ⚠️ Clé RapidAPI gardée côté serveur."""
    audio = request.get_data() or b""
    if len(audio) < 1000:
        return jsonify({"error": "audio trop court"}), 400
    if not SHAZAM_RAPIDAPI_KEY:
        return jsonify({"error": "reconnaissance audio non configurée"}), 503
    import http.client as _hc, json as _j
    try:
        conn = _hc.HTTPSConnection(SHAZAM_RAPIDAPI_HOST, timeout=20)
        conn.request("POST", "/recognize/file", body=audio, headers={
            "x-rapidapi-key": SHAZAM_RAPIDAPI_KEY,
            "x-rapidapi-host": SHAZAM_RAPIDAPI_HOST,
            "Content-Type": "application/octet-stream",
        })
        res = conn.getresponse()
        data = res.read()
        try:
            return jsonify(_j.loads(data.decode("utf-8")))
        except Exception:
            return jsonify({"raw": data.decode("utf-8", "ignore")})
    except Exception as e:
        return jsonify({"error": str(e)}), 502


@app.route("/api/tmdb/details-batch", methods=["POST"])
def api_tmdb_details_batch():
    """Détails TMDB (affiche, synopsis, date) pour une liste de titres — utilisé par
    l'ordre de visionnage (films + séries), avec statut « en biblio »."""
    data = request.get_json(force=True) or {}
    items = (data.get("items") or [])[:60]
    mov_ids, tv_ids = _library_tmdb_ids()
    out: list = []
    for it in items:
        try:
            tid = int(it.get("id") or 0)
        except (TypeError, ValueError):
            tid = 0
        if not tid:
            continue
        typ = "tv" if it.get("type") == "tv" else "movie"
        try:
            d = get_tmdb()._get(f"{typ}/{tid}", {"language": "fr-FR"}) or {}
        except Exception:
            d = {}
        date = d.get("release_date") or d.get("first_air_date") or ""
        out.append({
            "tmdb_id":      tid,
            "type":         typ,
            "title":        d.get("title") or d.get("name") or "",
            "year":         int(date[:4]) if date[:4].isdigit() else 0,
            "poster_path":  d.get("poster_path") or "",
            "overview":     (d.get("overview") or "")[:220],
            "vote_average": round(d.get("vote_average") or 0, 1),
            "in_library":   bool(tid in mov_ids if typ == "movie" else tid in tv_ids),
        })
    return jsonify({"items": out})


@app.route("/api/most-watched")
def api_most_watched():
    """Films les plus REGARDÉS (agrégé watch_history, tous comptes) → rangée accueil.
    Renvoie les file_path ordonnés par nombre de visionnages ; l'app les associe à
    sa bibliothèque déjà chargée."""
    try:
        rows = get_user_db()._conn().execute(
            "SELECT file_path, COUNT(*) AS c FROM watch_history "
            "WHERE file_path != '' GROUP BY file_path ORDER BY c DESC LIMIT 60"
        ).fetchall()
    except Exception:
        rows = []
    lib = {}
    for m in (get_cache().get_all_movies() or []):
        if m.get("poster_path"):
            lib[m.get("file_path")] = m
    out: list = []
    seen: set = set()
    for r in rows:
        m = lib.get(r["file_path"])
        if not m:
            continue
        tid = m.get("tmdb_id")
        key = tid or m.get("file_path")
        if key in seen:
            continue
        seen.add(key)
        out.append({"file_path": m.get("file_path"), "tmdb_id": tid, "count": r["c"]})
        if len(out) >= 24:
            break
    return jsonify({"movies": out})


@app.route("/api/recommendations")
@_cached_json(30)
def api_recommendations():
    """Lignes « Parce que tu as regardé X » : similaires TMDB présents en biblio."""
    user = _get_user()
    if not user:
        return jsonify({"rows": []})
    try:
        seeds = get_user_db().recent_watched_movies(user["id"], limit=10)
    except Exception:
        seeds = []
    lib = _library_by_tmdb()
    watched_ids = {s.get("tmdb_id") for s in seeds}
    # « Vu » et « Ma liste » PROPRES AU COMPTE : l'index partagé porte l'ancien
    # favori GLOBAL (cœur affiché à toute la famille) et aucun « vu » par compte.
    try:
        marks = _user_movie_marks(user["id"])
        watched_ids |= set(marks["w_tids"])      # ne pas recommander un film déjà vu
    except Exception:
        marks = None
    rows: list = []
    used: set = set()  # ne pas répéter un même film d'une ligne à l'autre
    for s in seeds:
        sid = s.get("tmdb_id")
        if not sid:
            continue
        try:
            sims = get_tmdb().get_similar_movies(sid)
        except Exception:
            sims = []
        picks: list = []
        for sm in sims:
            mid = sm.get("tmdb_id")
            if not mid or mid in watched_ids or mid in used:
                continue
            inlib = lib.get(mid)
            if not inlib:
                continue  # uniquement ce qui est jouable dans la biblio
            used.add(mid)
            item = dict(inlib)                   # index PARTAGÉ : copier avant d'annoter
            if marks:
                _annotate_movie(item, marks)
            picks.append(item)
            if len(picks) >= 12:
                break
        if len(picks) >= 4:
            rows.append({"seed_title": s.get("title", ""), "seed_tmdb_id": sid, "movies": picks})
        if len(rows) >= 4:
            break
    return jsonify({"rows": rows})


# ── TMDB trailer key ──────────────────────────────────────────────────────────

def _yt_search_vf(title: str, _r, max_results: int = 5) -> list:
    """Return up to max_results YouTube video IDs for trailers."""
    import urllib.parse as _up
    seen: set = set()
    results: list = []
    for query in [
        f"{title} bande annonce VF officielle",
        f"{title} official trailer",
    ]:
        if len(results) >= max_results:
            break
        url = f"https://www.youtube.com/results?search_query={_up.quote(query)}"
        try:
            headers = {
                "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
                "Accept-Language": "fr-FR,fr;q=0.9",
            }
            r = _r.get(url, headers=headers, timeout=8)
            ids = re.findall(r'"videoId":"([a-zA-Z0-9_-]{11})"', r.text)
            for vid in ids:
                if vid not in seen:
                    seen.add(vid)
                    results.append(vid)
                    if len(results) >= max_results:
                        break
        except Exception:
            pass
    return results


@app.route("/api/trailer")
def api_trailer():
    """Return YouTube video key for a movie/TV trailer (cached in memory)."""
    tmdb_id    = request.args.get("tmdb_id", "")
    media_type = request.args.get("type", "movie")  # movie | tv
    title      = request.args.get("title", "").strip()
    if not tmdb_id or not str(tmdb_id).isdigit():
        return jsonify({"key": None})
    if media_type not in ("movie", "tv"):
        media_type = "movie"          # jamais de segment d'URL arbitraire vers TMDB

    # Cache mémoire À DURÉE DE VIE (cache-09) : 7 j pour une bande-annonce officielle
    # TMDB, 1 j si TMDB a répondu « aucune vidéo », 10 min après un échec réseau/429
    # (avant : l'absence était figée jusqu'au redémarrage). candidates resservis aussi.
    cache_key = f"{media_type}_{tmdb_id}"
    hit = _mem_get(_trailer_cache, cache_key)
    if hit:
        return jsonify({"key": hit[2], "candidates": list(hit[3] or [])[:6]})

    import requests as _r
    yt_key = None
    has_fr = False
    tmdb_ok = False
    candidates: list = []
    try:
        url  = f"https://api.themoviedb.org/3/{media_type}/{tmdb_id}/videos"
        resp = _r.get(url, params={
            "api_key": TMDB_API_KEY,
            "language": "fr-FR",
            "include_video_language": "fr,en,null",
        }, timeout=8)
        if not resp.ok:
            raise RuntimeError(f"TMDB {resp.status_code}")   # → repli YouTube ci-dessous
        tmdb_ok = True
        if resp.ok:
            videos = resp.json().get("results", [])
            yt = [v for v in videos if v.get("site") == "YouTube"]
            def _pick(lang, typ, name_kw=None):
                for v in yt:
                    if v.get("iso_639_1") == lang and v.get("type") == typ:
                        if name_kw is None or name_kw.lower() in v.get("name", "").lower():
                            return v
                return None
            fr_vid = (_pick("fr", "Trailer", "VF")
                      or _pick("fr", "Trailer")
                      or _pick("fr", "Teaser", "VF")
                      or _pick("fr", "Teaser"))
            en_vid = (_pick("en", "Trailer") or _pick("en", "Teaser") or (yt[0] if yt else None))
            # Vidéos officielles TMDB EN PREMIER (liées au bon tmdb_id → bon film)
            if fr_vid:
                candidates.append(fr_vid["key"])
                has_fr = True
            if en_vid and en_vid["key"] not in candidates:
                candidates.append(en_vid["key"])
            for v in yt:
                if v["key"] not in candidates:
                    candidates.append(v["key"])
            # Recherche YouTube en DERNIER recours seulement (peut renvoyer un mauvais film)
            if title and not candidates:
                extra = _detail_extra(tmdb_id)
                yr = (extra.get("release_date", "")[:4] if extra else "")
                ot = (extra.get("original_title", "") if extra else "")
                q = (title + " " + yr).strip()
                found = _yt_search_vf(q, _r, max_results=4)
                if not found and ot and ot.lower() != title.lower():
                    found = _yt_search_vf((ot + " " + yr).strip(), _r, max_results=4)
                for k in found:
                    if k not in candidates:
                        candidates.append(k)
    except Exception:
        # TMDB failed — fall back to YouTube search only
        if title:
            try:
                candidates = _yt_search_vf(title, _r, max_results=5)
            except Exception:
                candidates = []

    yt_key = candidates[0] if candidates else None
    if not tmdb_ok:
        ttl = _MEM_TTL_FAIL                # TMDB en panne : on retentera l'officielle vite
    elif candidates:
        ttl = 7 * 86400
    else:
        ttl = 86400                        # TMDB a répondu : vraiment aucune vidéo (pour l'instant)
    _mem_put(_trailer_cache, cache_key, ttl, yt_key, list(candidates[:6]))
    return jsonify({"key": yt_key, "candidates": candidates[:6]})


# ── yt-dlp + ffmpeg proxy (1080p) ─────────────────────────────────────────
try:
    import yt_dlp as _yt_dlp
    _YT_DLP_OK = True
except ImportError:
    _yt_dlp = None
    _YT_DLP_OK = False

FFMPEG_PATH = os.environ.get("CV_FFMPEG") or r"C:\ffmpeg\bin\ffmpeg.exe"
_FFMPEG_OK  = os.path.isfile(FFMPEG_PATH)

_yt_dash_cache: dict = {}   # key → {"video_url", "audio_url", "height", "exp"}  OR {"failed", "exp"}
_yt_dash_lock = threading.Lock()

# ── Musique des fiches (choix : app/core/theme_music.py) ─────────────────────
SOUNDTRACK_DIR = BASE / "cache" / "soundtracks"
_theme_jobs: set = set()           # clés en cours de téléchargement (anti-doublon)
_theme_jobs_lock = threading.Lock()
_THEME_NONE_TTL = 7 * 86400        # « aucune musique sûre » : on réessaie dans une semaine


def _theme_tmdb_id(title: str, is_series: bool) -> int:
    """Identifiant TMDB d'un titre de la bibliothèque (0 si inconnu ou ambigu)."""
    try:
        cc = get_cache()._conn()
        if is_series:
            rows = cc.execute("SELECT DISTINCT tmdb_id FROM tv_shows WHERE (name=? OR show_name=? "
                              "OR source_name=?) AND tmdb_id>0", (title, title, title)).fetchall()
        else:
            rows = cc.execute("SELECT DISTINCT tmdb_id FROM movies WHERE title=? AND tmdb_id>0 "
                              "ORDER BY vote_count DESC", (title,)).fetchall()
        return int(rows[0][0]) if rows else 0
    except Exception:
        return 0


def _soundtrack_key(title: str, is_series: bool, tmdb_id: int = 0) -> str:
    """Nom du fichier en cache. « v2 » : les anciens extraits (mal choisis) sont ignorés."""
    import hashlib as _h
    tid = tmdb_id or _theme_tmdb_id(title, is_series)
    seed = f"v2:tmdb:{tid}" if tid else f"v2:title:{(title or '').lower().strip()}"
    return ("s" if is_series else "m") + _h.md5(seed.encode("utf-8")).hexdigest()[:16]


def _theme_info(title: str, is_series: bool, tmdb_id: int = 0) -> dict:
    """Ce qu'on sait de l'œuvre : titres (anglais, original, affiché), année, compositeurs."""
    tmdb_id = tmdb_id or _theme_tmdb_id(title, is_series)
    titles, year, composers, end_year, people = [], 0, [], 0, []
    credits = "aggregate_credits" if is_series else "credits"
    if tmdb_id:
        try:
            params = {"language": "en-US", "append_to_response": credits}
            d = get_tmdb()._get(f"/{'tv' if is_series else 'movie'}/{tmdb_id}", params) or {}
            titles = [d.get("name") or d.get("title"), d.get("original_name") or d.get("original_title")]
            y = str(d.get("first_air_date") or d.get("release_date") or "")[:4]
            year = int(y) if y.isdigit() else 0
            last = str(d.get("last_air_date") or "")[:4]
            end_year = int(last) if last.isdigit() else 0
            for c in ((d.get(credits) or {}).get("crew") or []):
                if any("composer" in str(j.get("job", "")).lower() for j in c.get("jobs") or [c]):
                    composers.append(c.get("name"))
                    people.append(c.get("id"))
        except Exception:
            pass
    if tmdb_id and not is_series:
        try:
            row = get_cache()._conn().execute(
                "SELECT composer, year FROM movies WHERE tmdb_id=? LIMIT 1", (tmdb_id,)).fetchone()
            if row:
                composers += [c.strip() for c in re.split(r"[,;/]", row[0] or "") if c.strip()]
                year = year or (int(str(row[1])[:4]) if str(row[1])[:4].isdigit() else 0)
        except Exception:
            pass
    if is_series:
        composers += theme_music.EXTRA_COMPOSERS.get(tmdb_id, ())
    # Noms de scène (« Blanck Mass », « Rob ») : les albums sont souvent signés ainsi.
    aliases: list = []
    for person in [p for p in dict.fromkeys(people) if p][:4]:
        try:
            p = get_tmdb()._get(f"/person/{person}", {"language": "en-US"}) or {}
            aliases += p.get("also_known_as") or []
        except Exception:
            pass
    # Noms et titres latins seulement : « 山岡 晃 » ne sert à comparer avec rien.
    composers = [c for c in dict.fromkeys(composers) if c and re.search("[a-z]", theme_music.norm(c))]
    titles = [t for t in titles + [title] if t and theme_music.norm(t)]
    return {"tmdb_id": tmdb_id, "is_series": is_series, "titles": list(dict.fromkeys(titles)),
            "year": year, "end_year": end_year, "composers": composers[:8],
            "aliases": [a for a in aliases if re.search("[a-z]", theme_music.norm(a))][:12]}


_itunes_lock = threading.Lock()
_itunes_next = 0.0                 # iTunes bloque au-delà d'une vingtaine d'appels / minute
_deezer_lock = threading.Lock()
_deezer_next = 0.0                 # Deezer répond vide quand on insiste


def _theme_get_json(url: str, params=None):
    """None = n'existe pas ; exception = panne (on ne conclut pas « pas de musique »)."""
    global _itunes_next, _deezer_next
    import requests as _r
    if url.startswith(theme_music.DEEZER):
        with _deezer_lock:
            time.sleep(max(0.0, _deezer_next - time.monotonic()))
            _deezer_next = time.monotonic() + 0.4
    if url.startswith(theme_music.ITUNES):
        with _itunes_lock:
            time.sleep(max(0.0, _itunes_next - time.monotonic()))
            _itunes_next = time.monotonic() + 3.5
    r = _r.get(url, params=params, timeout=10, headers={"User-Agent": "CineVault"})
    if r.status_code == 404:
        return None
    r.raise_for_status()
    return r.json()


def _theme_yt_search(query: str) -> list:
    _nw = (subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
    with media_work.YoutubeDL({"quiet": True, "no_warnings": True, "socket_timeout": 25,
                               "extract_flat": "in_playlist", "creationflags": _nw}) as ydl:
        info = ydl.extract_info(f"ytsearch10:{query}", download=False)
    return [e for e in (info.get("entries") or []) if e]


def _theme_fetch(choice: dict, key: str) -> bool:
    """Récupère la piste choisie → cache/soundtracks/<key>.m4a (90 s au plus)."""
    if not _FFMPEG_OK or (choice["kind"] == "youtube" and not _YT_DLP_OK):
        return False
    SOUNDTRACK_DIR.mkdir(parents=True, exist_ok=True)
    dest = SOUNDTRACK_DIR / f"{key}.m4a"
    uniq = f"{key}.{os.getpid()}"      # temp propre à CE process → zéro collision
    produced = SOUNDTRACK_DIR / f"{uniq}.tmp.m4a"
    _nw = (subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
    try:
        src = SOUNDTRACK_DIR / f"{uniq}.tmp.src"
        if choice["kind"] == "youtube":
            # Fichier audio entier puis coupe LOCALE : demander une plage à ffmpeg
            # directement chez YouTube se fait souvent refuser (403).
            opts = {
                "format": "bestaudio[ext=m4a]/bestaudio/best",
                "outtmpl": str(src) + ".%(ext)s",
                "quiet": True, "no_warnings": True, "socket_timeout": 30, "noplaylist": True,
                "retries": 5, "fragment_retries": 5, "extractor_retries": 3,
                "max_filesize": 40 * 1024 * 1024,
                "ffmpeg_location": os.path.dirname(FFMPEG_PATH),
                "creationflags": _nw,
            }
            for attempt in (1, 2, 3):   # YouTube répond parfois 403, puis accepte
                try:
                    with media_work.YoutubeDL(opts) as ydl:
                        ydl.download([choice["url"]])
                    break
                except Exception as exc:
                    if attempt == 3 or "403" not in str(exc):
                        raise
                    time.sleep(1.5 * attempt)
            src = next((f for f in SOUNDTRACK_DIR.glob(f"{uniq}.tmp.src.*")
                        if not f.name.endswith(".part")), None)
            if src is None:
                return False
        else:                          # extrait officiel (Deezer / iTunes)
            import requests as _r
            r = _r.get(choice["url"], timeout=30)
            r.raise_for_status()
            src.write_bytes(r.content)
        subprocess.run([FFMPEG_PATH, "-y", "-loglevel", "error", "-i", str(src), "-vn",
                        "-t", "90", "-c:a", "aac", "-b:a", "128k", str(produced)],
                       check=True, timeout=120, creationflags=_nw)
        if produced.exists():
            os.replace(produced, dest)
    except Exception as exc:
        # Refus passager (blocage, réseau) ou vidéo vraiment perdue ?
        msg = str(exc).lower()
        choice["transient"] = any(w in msg for w in (
            "403", "429", "not a bot", "timed out", "timeout", "connection", "temporarily",
            "urlopen error", "getaddrinfo", "http error 5", "occupée"))
        print(f"[theme] {choice.get('label')!r} : {exc}")
    finally:
        for f in SOUNDTRACK_DIR.glob(f"{uniq}.tmp.*"):   # nettoie les restes de CE process
            try:
                f.unlink()
            except Exception:
                pass
    return dest.exists()


def _download_theme(title: str, is_series: bool, key: str, tmdb_id: int = 0):
    """Musique de la fiche : choisit, télécharge, garde en cache. Chemin ou None."""
    dest = SOUNDTRACK_DIR / f"{key}.m4a"
    if dest.exists():
        return dest
    none_key = f"theme:none:{key}"
    row = get_cache().get_api_cache_row(none_key)
    if row is not None and time.time() - row[1] <= _THEME_NONE_TTL:
        return None
    info = _theme_info(title, is_series, tmdb_id)
    errors: list = []
    shaky = False                      # au moins un refus passager
    search = _theme_yt_search if _YT_DLP_OK else None
    for choice in theme_music.candidates(info, _theme_get_json, search, errors):
        # ThemerrDB injoignable : on ne garde pas à vie un second choix à sa place.
        if any(e.startswith("themerrdb: ") for e in errors):
            break
        if _theme_fetch(choice, key):
            try:                       # trace du choix, pour comprendre une musique étonnante
                (SOUNDTRACK_DIR / f"{key}.json").write_text(json.dumps(
                    {"title": title, "tmdb_id": info["tmdb_id"], "source": choice["source"],
                     "label": choice["label"]}, ensure_ascii=False), encoding="utf-8")
            except Exception:
                pass
            return dest
        shaky = shaky or bool(choice.get("transient"))
        errors.append(f"téléchargement raté ({choice['source']})")
        if choice["source"] == "themerrdb" and choice.get("transient"):
            # On réessaiera ; après un jour entier de refus, on passe au choix suivant.
            mark = f"theme:403:{key}"
            row = get_cache().get_api_cache_row(mark)
            if row is None:
                get_cache().set_api_cache(mark, "1")
            if row is None or time.time() - row[1] < 86400:
                break
    if errors:
        print(f"[theme] {title!r} : {' | '.join(errors)[:300]}")
    # Vidéos perdues pour de bon et rien d'autre : inutile d'y revenir à chaque ouverture.
    if not shaky and all(e.startswith("téléchargement raté") for e in errors):
        get_cache().set_api_cache(none_key, "1")
    return None


@app.route("/api/soundtrack/theme")
def api_soundtrack_theme():
    """URL de la musique de la fiche (téléchargée à la demande, puis en cache)."""
    q = (request.args.get("q") or "").strip()
    is_series = request.args.get("series") == "1"
    if not q:
        return jsonify({"preview": ""})
    tmdb_id = request.args.get("tmdb", 0, type=int) or _theme_tmdb_id(q, is_series)
    key = _soundtrack_key(q, is_series, tmdb_id)
    dest = SOUNDTRACK_DIR / f"{key}.m4a"
    if not dest.exists():
        # un seul téléchargement simultané par clé
        with _theme_jobs_lock:
            busy = key in _theme_jobs
            if not busy:
                _theme_jobs.add(key)
        if busy:
            return jsonify({"preview": "", "pending": True})
        try:
            _download_theme(q, is_series, key, tmdb_id)
        finally:
            with _theme_jobs_lock:
                _theme_jobs.discard(key)
    if dest.exists():
        return jsonify({"preview": f"/api/soundtrack/audio?key={key}", "source": "theme"})
    return jsonify({"preview": ""})


@app.route("/api/soundtrack/audio")
def api_soundtrack_audio():
    """Sert l'extrait audio mis en cache (m4a)."""
    key = request.args.get("key", "")
    # Clé = « m|s » + 16 hex (_soundtrack_key) : rien d'autre (« C:x » sortait du dossier).
    if not re.fullmatch(r"[ms][0-9a-f]{16}", key or ""):
        return abort(400)
    dest = SOUNDTRACK_DIR / f"{key}.m4a"
    if not dest.exists():
        return abort(404)
    return send_file(str(dest), mimetype="audio/mp4", conditional=True)


def _get_yt_dash_urls(video_key: str) -> dict | None:
    """Extract best H.264 video + AAC audio DASH URLs via yt-dlp (cached 2h).
    Falls back to best combined stream if no DASH available.
    Returns None if unavailable (negative-cached 30 min)."""
    if not _YT_DLP_OK:
        return None
    # Check cache
    with _yt_dash_lock:
        cached = _yt_dash_cache.get(video_key)
        if cached:
            if cached.get("failed"):
                if cached["exp"] > time.time():
                    return None  # Negative cache still valid
            elif cached["exp"] > time.time():
                return cached
    # Une seule extraction à la fois PAR bande-annonce : l'APK « préchauffe » la clé
    # (/api/yt-stream) puis lit /api/trailer-proxy — sans verrou, deux yt-dlp tournaient
    # en parallèle pour la même vidéo (et doublaient l'attente).
    with _yt_dash_lock:
        klock = _yt_dash_key_locks.setdefault(video_key, threading.Lock())
    with klock:
        with _yt_dash_lock:
            cached = _yt_dash_cache.get(video_key)
            if cached and cached["exp"] > time.time():
                return None if cached.get("failed") else cached
        return _extract_yt_dash(video_key)


_yt_dash_key_locks: dict = {}


def _extract_yt_dash(video_key: str) -> dict | None:
    try:
        import ytdl as _ytdl_mod                     # Node + scripts EJS + yt-dlp à jour
        _base = _ytdl_mod.base_opts()
    except Exception:
        _base = {}
    ydl_opts = {
        **_base,
        # Prefer H.264 (avc) for copy-mux compatibility, up to 1080p
        "format": (
            # 1) Flux PROGRESSIF (audio+vidéo dans un seul flux) → pas de muxing,
            #    donc le son ne peut pas se désynchroniser ni se couper. (~720p max)
            "best[ext=mp4][acodec!=none][vcodec!=none][height<=1080]"
            "/best[acodec!=none][vcodec!=none][height<=1080]"
            # 2) Sinon DASH muxé (vidéo+audio séparés) avec reconnexion, pour la HD.
            "/bestvideo[vcodec^=avc][height<=1080]+bestaudio[ext=m4a]"
            "/bestvideo[height<=1080]+bestaudio"
            "/best"
        ),
        "quiet": True,
        "no_warnings": True,
        "socket_timeout": 20,
        "extractor_retries": 1,
    }
    try:
        # Import À CHAQUE FOIS : après une mise à jour automatique (ytdl.py), c'est la
        # nouvelle version de yt-dlp qui sert, sans redémarrer le serveur.
        import yt_dlp as _ydl_fresh
        with media_work.YoutubeDL(ydl_opts, playback=True) as ydl:
            info = ydl.extract_info(
                f"https://www.youtube.com/watch?v={video_key}", download=False
            )
            if not info:
                raise ValueError("no info")
            requested = info.get("requested_formats") or []
            if len(requested) >= 2:
                # DASH: separate video + audio streams
                v = requested[0]
                a = requested[1]
                entry = {
                    "video_url": v["url"],
                    "audio_url": a["url"],
                    "height": v.get("height") or 0,
                    "exp": time.time() + 7200,
                }
            elif info.get("url"):
                # Combined (progressive) stream — no audio_url needed
                entry = {
                    "video_url": info["url"],
                    "audio_url": None,
                    "height": info.get("height") or 0,
                    "exp": time.time() + 7200,
                }
            else:
                raise ValueError("no usable url")
            with _yt_dash_lock:
                _yt_dash_cache[video_key] = entry
            return entry
    except Exception as exc:
        _log_ascii(f"[yt-dlp] {video_key}: {exc}")
        # Échec retenu 5 min (et plus 30) : souvent passager (YouTube, yt-dlp mis à jour)
        with _yt_dash_lock:
            _yt_dash_cache[video_key] = {"failed": True, "exp": time.time() + 300}
        return None


@app.route("/api/trailer-proxy/<key>")
def api_trailer_proxy(key: str):
    """Stream a YouTube trailer at up to 1080p via yt-dlp + ffmpeg (fragmented MP4)."""
    if not re.match(r"^[a-zA-Z0-9_\-]{11}$", key):
        abort(400)
    if not (_YT_DLP_OK and _FFMPEG_OK):
        abort(503)
    urls = _get_yt_dash_urls(key)
    if not urls:
        abort(503)

    video_url = urls["video_url"]
    audio_url = urls.get("audio_url")

    # Reconnect options for HTTP(S) inputs: googlevideo throttles/drops the
    # audio or video socket mid-stream. Without these, a dropped audio
    # connection makes the sound cut out while the video keeps playing.
    # They must be placed *before* each -i (they're protocol/input options).
    _reconnect = [
        "-rw_timeout", "8000000",
        "-reconnect", "1",
        "-reconnect_streamed", "1",
        "-reconnect_delay_max", "5",
    ]
    if audio_url:
        cmd = [
            FFMPEG_PATH, "-y", "-hide_banner", "-loglevel", "error",
            *_reconnect, "-i", video_url,
            *_reconnect, "-i", audio_url,
            "-c:v", "copy",
            "-c:a", "aac", "-b:a", "192k",
            "-f", "mp4",
            "-movflags", "frag_keyframe+empty_moov+default_base_moof",
            "pipe:1",
        ]
    else:
        # Combined stream — just remux to fragmented MP4
        cmd = [
            FFMPEG_PATH, "-y", "-hide_banner", "-loglevel", "error",
            *_reconnect, "-i", video_url,
            "-c", "copy",
            "-f", "mp4",
            "-movflags", "frag_keyframe+empty_moov+default_base_moof",
            "pipe:1",
        ]

    cflags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    disconnected = request.environ.get("waitress.client_disconnected")

    def generate():
        proc = subprocess.Popen(
            cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            creationflags=cflags,
        )
        reader = media_stream.BoundedPipe(proc.stdout, disconnected=disconnected)
        try:
            while True:
                chunk = reader.next()
                if not chunk:
                    break
                yield chunk
        finally:
            _kill_proc(proc)
            reader.close()

    resp = Response(
        stream_with_context(generate()),
        mimetype="video/mp4",
    )
    resp.headers["Cache-Control"] = "no-store"
    resp.headers["X-Accel-Buffering"] = "no"
    return resp


@app.route("/api/yt-stream/<key>")
def api_yt_stream(key: str):
    """Lightweight check: return 200 if the proxy is available for this key."""
    if not re.match(r"^[a-zA-Z0-9_\-]{11}$", key):
        return jsonify({"ok": False}), 400
    if not (_YT_DLP_OK and _FFMPEG_OK):
        return jsonify({"ok": False, "error": "unavailable"}), 503
    urls = _get_yt_dash_urls(key)
    if urls:
        return jsonify({"ok": True, "height": urls.get("height", 0)})
    return jsonify({"ok": False, "error": "unavailable"}), 503



# ══════════════════════════════════════════════════════════════════════════════
# AUTH  ──────────────────────────────────────────────────────────────────────
# ══════════════════════════════════════════════════════════════════════════════

from app.core.household_join import register_join_routes

register_join_routes(app, get_user_db, _client_ip, _libs_cache_clear)


def _record_auth_connection(status, method, user=None, *, name=''):
    try:
        _connection_history.record(
            status=status, method=method, account=user.get('username', '') if user else '',
            ip=_client_ip(), user_agent=request.headers.get('User-Agent', ''),
            client=request.headers.get('X-CineVault-Client', ''), name=name,
        )
    except Exception:
        # L'historique local ne change jamais le résultat d'une authentification.
        pass


def _signup_refusal(udb):
    """Réglage « Qui peut créer un compte » appliqué à la requête en cours."""
    from app.core import signup_policy

    return signup_policy.refusal(udb, remote=_is_remote_request(),
                                 origin=request.headers.get('Origin'), host=request.host)


@app.route("/api/auth/signup")
def api_auth_signup():
    """Dit à l'écran de connexion s'il peut offrir « Créer un compte » ici."""
    refused = _signup_refusal(get_user_db())
    if refused:
        return jsonify({"ok": True, "allowed": False, "code": refused[0], "reason": refused[1]})
    return jsonify({"ok": True, "allowed": True})


@app.route("/api/auth/register", methods=["POST"])
def api_auth_register():
    from app.core.userdb import OwnerSetupRequired

    d    = request.get_json(force=True) or {}
    udb  = get_user_db()
    refused = _signup_refusal(udb)
    if refused:
        return jsonify({"ok": False, "code": refused[0], "error": refused[1]}), 403
    try:
        user  = udb.create_user(
            d.get("username", "").strip(),
            d.get("display_name", "").strip(),
            d.get("password", ""),
            d.get("avatar_color", "#64c8ff"),
            require_initialized=True,
        )
        token = udb.login(d["username"], d["password"])
        if token:
            _record_auth_connection('success', 'registration', user)
        resp = jsonify({"ok": True, "token": token, "user": user})
        # Cookie HttpOnly en plus du jeton JSON (contrat C1) : sans effet pour les
        # anciens clients, et le web lit ses médias à distance sans &tk=.
        return _set_token_cookie(resp, token) if token else resp
    except OwnerSetupRequired as e:
        return jsonify({"ok": False, "error": str(e), "code": "owner_setup_required"}), 409
    except ValueError as e:
        return jsonify({"ok": False, "error": str(e)}), 400


@app.route("/api/auth/login", methods=["POST"])
def api_auth_login():
    d     = request.get_json(force=True) or {}
    if not isinstance(d, dict):
        d = {}
    username, password = d.get('username', ''), d.get('password', '')
    token = get_user_db().login(username, password) if isinstance(username, str) and isinstance(password, str) else None
    if not token:
        _record_auth_connection('failure', 'password')
        return jsonify({"ok": False, "error": "Identifiant ou mot de passe incorrect."}), 401
    user = get_user_db().validate_token(token)
    if user:
        _record_auth_connection('success', 'password', user)
    return _set_token_cookie(jsonify({"ok": True, "token": token, "user": _user_payload(user),
                                      "libraries": sorted(_libraries_for(user))}), token)


@app.route("/api/auth/logout", methods=["POST"])
def api_auth_logout():
    # Révoque le jeton qui authentifie la requête (en-tête, ?tk= ou cookie).
    token = _request_token()
    if token:
        get_user_db().logout(token)
    g._cv_user, g._cv_token = None, ""       # pas de cookie re-posé par _auth_cookie_sync
    resp = jsonify({"ok": True})
    resp.delete_cookie(_TOKEN_COOKIE, path="/")
    return resp


@app.route("/api/auth/me")
def api_auth_me():
    user = _get_user()
    if not user:
        return jsonify({"ok": False}), 401
    return jsonify({"ok": True, "user": _user_payload(user), "is_admin": _is_admin(user),
                    "libraries": sorted(_libraries_for(user)), 'offline_server_id': get_user_db().offline_server_id()})


def _tv_session(user):
    token = get_user_db()._create_token(user['id'])
    if not token:
        return None
    return {'token': token, 'user': _user_payload(user),
            'libraries': sorted(_libraries_for(user))}


def _pairing_origin():
    return f'{"https" if _request_is_https() else request.scheme}://{request.host}'


from app.core.tv_pairing import register as _register_tv_pairing
_register_tv_pairing(
    app, _get_user, _tv_session, _client_ip, _pairing_origin,
    observe_sign_in=lambda user, name: _record_auth_connection('success', 'tv_pair', user, name=name),
)


# ── Recherche TMDB (pour demander un film) ─────────────────────────────────────
@app.route("/api/tmdb/search")
def api_tmdb_search():
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    q = (request.args.get("q") or "").strip()
    if len(q) < 2:
        return jsonify({"results": [], "persons": []})
    import requests as _r
    mov_ids, tv_ids = _library_tmdb_ids()

    def _norm(it, mt):
        title = it.get("title") or it.get("name") or ""
        if not title:
            return None
        date = it.get("release_date") or it.get("first_air_date") or ""
        year = int(date[:4]) if date[:4].isdigit() else 0
        tid  = it.get("id")
        in_lib = (tid in mov_ids) if mt == "movie" else (tid in tv_ids)
        return {
            "tmdb_id":      tid,
            "media_type":   mt,
            "title":        title,
            # Titre ORIGINAL : gardé avec la demande (bouton « Copier » : « The Strangers 2008 »)
            "original_title": it.get("original_title") or it.get("original_name") or "",
            "year":         year,
            "poster_path":  it.get("poster_path") or "",
            "backdrop_path": it.get("backdrop_path") or "",
            "overview":     it.get("overview") or "",
            "vote_average": round(it.get("vote_average") or 0, 1),
            "popularity":   it.get("popularity") or 0,
            "in_library":   bool(in_lib),
        }

    out, seen = [], set()
    def _add(it, mt):
        n = _norm(it, mt)
        if not n:
            return
        k = (mt, n["tmdb_id"])
        if k in seen:
            return
        seen.add(k)
        out.append(n)

    persons = []
    try:
        resp = _r.get("https://api.themoviedb.org/3/search/multi", params={
            "api_key": TMDB_API_KEY, "language": "fr-FR",
            "query": q, "include_adult": "false", "page": 1,
        }, timeout=8)
        if resp.ok:
            for it in resp.json().get("results", []):
                mt = it.get("media_type")
                if mt in ("movie", "tv"):
                    _add(it, mt)
                elif mt == "person":
                    persons.append(it)
        # Recherche par ACTEUR : ajoute la filmographie de la personne la plus pertinente
        if persons:
            persons.sort(key=lambda p: p.get("popularity") or 0, reverse=True)
            pid = persons[0].get("id")
            try:
                cr = _r.get(f"https://api.themoviedb.org/3/person/{pid}/movie_credits",
                            params={"api_key": TMDB_API_KEY, "language": "fr-FR"}, timeout=8)
                if cr.ok:
                    cast = cr.json().get("cast", [])
                    cast.sort(key=lambda c: c.get("popularity") or 0, reverse=True)
                    for c in cast[:40]:
                        _add(c, "movie")   # movie_credits = films uniquement
            except Exception as e:
                print(f"[tmdb/person] {e}")
        # tri : avec affiche d'abord, puis popularité
        out.sort(key=lambda x: (x["poster_path"] == "", -(x.get("popularity") or 0)))
    except Exception as e:
        print(f"[tmdb/search] {e}")
    # Personnes (acteurs, réalisateurs…) : rangée « Personnes » des résultats.
    # known_for = titres connus en TEXTE (« Titanic, Inception »), known_for_titles = liste.
    people = []
    try:
        for p in sorted(persons, key=lambda p: p.get("popularity") or 0, reverse=True):
            name = (p.get("name") or "").strip()
            if not name or not p.get("id"):
                continue
            titles = [t for t in ((k.get("title") or k.get("name") or "").strip()
                                  for k in (p.get("known_for") or [])) if t][:3]
            people.append({
                "id":                   p.get("id"),
                "name":                 name,
                "profile_path":         p.get("profile_path") or "",
                "known_for":            ", ".join(titles),
                "known_for_titles":     titles,
                "known_for_department": p.get("known_for_department") or "",
            })
            if len(people) >= 8:
                break
    except Exception as e:
        print(f"[tmdb/search] personnes : {e}")
    return jsonify({"results": out[:36], "persons": people})


@app.route("/api/tmdb/detail")
def api_tmdb_detail():
    """Fiche détaillée d'un film/série TMDB (pour la page Demander)."""
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    mt  = "tv" if request.args.get("type") == "tv" else "movie"
    tid = int(request.args.get("id") or 0)
    if not tid:
        return jsonify({"error": "id"}), 400
    import requests as _r
    from datetime import date as _date
    today = _date.today().isoformat()
    mov_ids, tv_ids = _library_tmdb_ids()
    try:
        resp = _r.get(f"https://api.themoviedb.org/3/{mt}/{tid}",
                      params={"api_key": TMDB_API_KEY, "language": "fr-FR",
                              "append_to_response": "credits,aggregate_credits,release_dates"}, timeout=8)
        if not resp.ok:
            return jsonify({"error": "tmdb"}), 502
        d = resp.json()
        out = {
            "tmdb_id":      tid,
            "media_type":   mt,
            "in_library":   tid in (tv_ids if mt == "tv" else mov_ids),
            "title":        d.get("title") or d.get("name") or "",
            "original_title": d.get("original_title") or d.get("original_name") or "",
            "tagline":      d.get("tagline") or "",
            "overview":     d.get("overview") or "",
            "poster_path":  d.get("poster_path") or "",
            "backdrop_path": d.get("backdrop_path") or "",
            "vote_average": round(d.get("vote_average") or 0, 1),
            "vote_count":   d.get("vote_count") or 0,
            "genres":       [g["name"] for g in d.get("genres", [])],
            "companies":    [c.get("name", "") for c in d.get("production_companies", [])[:3]],
            "countries":    [c.get("name", "") for c in d.get("production_countries", [])[:3]],
        }
        try:                                  # pays en français (TMDB : anglais)
            out["countries"] = get_tmdb().countries_fr(d.get("production_countries") or [])[:3]
        except Exception:
            pass
        # casting + réalisateur / créateurs (fiche « complète » côté client)
        creds = d.get("aggregate_credits") or d.get("credits") or {}
        cast_out = []
        for c in (creds.get("cast") or [])[:14]:
            roles = c.get("roles") or []
            character = roles[0].get("character") if roles else c.get("character", "")
            cast_out.append({"name": c.get("name", ""), "character": character or "",
                             "profile_path": c.get("profile_path") or ""})
        out["cast"] = cast_out
        if mt == "movie":
            out["director"] = next((c.get("name") for c in (creds.get("crew") or [])
                                    if c.get("job") == "Director"), "")
        else:
            out["director"] = ", ".join(c.get("name", "") for c in d.get("created_by", [])[:2])
        if mt == "movie":
            rd = d.get("release_date") or ""
            out["year"]         = int(rd[:4]) if rd[:4].isdigit() else 0
            out["runtime"]      = d.get("runtime") or 0
            out["release_date"] = rd
            out["released"]     = bool(rd and rd <= today)
        else:
            fad = d.get("first_air_date") or ""
            out["year"]               = int(fad[:4]) if fad[:4].isdigit() else 0
            out["number_of_seasons"]  = d.get("number_of_seasons") or 0
            out["number_of_episodes"] = d.get("number_of_episodes") or 0
            out["status"]             = d.get("status") or ""
            out["next_episode"]       = d.get("next_episode_to_air")   # {air_date, season_number, episode_number, name}
            out["last_episode"]       = d.get("last_episode_to_air")
            out["seasons"] = [{
                "season_number": s.get("season_number"),
                "name":          s.get("name") or "",
                "episode_count": s.get("episode_count") or 0,
                "air_date":      s.get("air_date") or "",
                "poster_path":   s.get("poster_path") or "",
                "released":      bool((s.get("air_date") or "") and (s.get("air_date") or "") <= today),
            } for s in d.get("seasons", []) if s.get("season_number") is not None]
        return jsonify(out)
    except Exception as e:
        print(f"[tmdb/detail] {e}")
        return jsonify({"error": "exc"}), 500


@app.route("/api/tmdb/season")
def api_tmdb_season():
    """Épisodes d'une saison TMDB, avec statut sorti/à venir."""
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    tid = int(request.args.get("id") or 0)
    sn  = int(request.args.get("season") or 0)
    if not tid:
        return jsonify({"episodes": []})
    import requests as _r
    from datetime import date as _date
    today = _date.today().isoformat()
    eps = []
    try:
        resp = _r.get(f"https://api.themoviedb.org/3/tv/{tid}/season/{sn}",
                      params={"api_key": TMDB_API_KEY, "language": "fr-FR"}, timeout=8)
        if resp.ok:
            for e in resp.json().get("episodes", []):
                ad = e.get("air_date") or ""
                eps.append({
                    "episode_number": e.get("episode_number"),
                    "name":           e.get("name") or "",
                    "overview":       e.get("overview") or "",
                    "still_path":     e.get("still_path") or "",
                    "air_date":       ad,
                    "vote_average":   round(e.get("vote_average") or 0, 1),
                    "released":       bool(ad and ad <= today),
                })
    except Exception as e:
        print(f"[tmdb/season] {e}")
    return jsonify({"season_number": sn, "episodes": eps})


# ── Demandes de films ──────────────────────────────────────────────────────────
# Contrat R1 (29/09) : chaque demande porte `in_library` (+ `file_path` / `show_key`),
# passe TOUTE SEULE à « added » dès que le titre demandé (même tmdb_id et type ;
# saison / épisode précis pour une demande partielle) est détecté dans la
# bibliothèque — scan, pilote automatique, démarrage, association corrigée — et
# l'admin garde la main : un statut imposé alors que le titre est déjà là n'est
# plus jamais modifié automatiquement (auto_status = 0).
_REQ_STATUSES = ("pending", "accepted", "added", "refused", "not_found")
_req_lib_memo = [0.0, None]
_req_auto_last = [0.0]
_req_metadata_lock = threading.Lock()
_req_metadata_next = 0.0


def _requests_library_index(max_age: float = 30.0) -> dict:
    """Ce que la bibliothèque contient MAINTENANT (fichiers présents seulement) :
    {"movie": {tmdb_id: file_path servi}, "tv": {tmdb_id: show_key},
     "eps": {(tmdb_id, saison): {épisodes}}}. Mémoïsé `max_age` s."""
    if _req_lib_memo[1] is not None and time.time() - _req_lib_memo[0] <= max_age:
        return _req_lib_memo[1]
    idx = {"movie": {}, "tv": {}, "eps": {}}
    try:
        for m in _get_movies_list():              # la copie SERVIE (celle du catalogue)
            tid = int(m.get("tmdb_id") or 0)
            if tid and tid not in idx["movie"]:
                idx["movie"][tid] = m.get("file_path") or ""
    except Exception as exc:
        print(f"[demandes] index films : {exc}", flush=True)
    try:
        conn = get_cache()._conn()
        grp = _series_group_idx or {}
        for r in conn.execute(
                "SELECT t.tmdb_id, e.show_key, e.season_number, e.episode_number FROM episodes e "
                "JOIN tv_shows t ON t.show_key=e.show_key WHERE t.tmdb_id>0 AND COALESCE(e.missing,0)=0 "
                "AND e.file_path IS NOT NULL AND e.file_path!='' ORDER BY e.show_key").fetchall():
            tid = int(r[0])
            sk = r[1]
            cur = idx["tv"].get(tid)
            # Clé représentative : la 1re du groupe de dossiers fusionnés (celle du catalogue).
            if cur is None or (sk in grp and grp[sk][0] == sk and cur != sk and not (cur in grp and grp[cur][0] == cur)):
                idx["tv"][tid] = sk
            idx["eps"].setdefault((tid, int(r[2] or 0)), set()).add(int(r[3] or 0))
    except Exception as exc:
        print(f"[demandes] index séries : {exc}", flush=True)
    _req_lib_memo[0], _req_lib_memo[1] = time.time(), idx
    return idx


def _request_in_library(r: dict, idx: dict) -> dict | None:
    """{file_path} ou {show_key} si le titre demandé est présent (saison / épisode
    précis pour une demande partielle), sinon None."""
    try:
        tid = int(r.get("tmdb_id") or 0)
    except (TypeError, ValueError):
        tid = 0
    if not tid:
        return None
    if (r.get("media_type") or "movie").strip().lower() == "tv":
        sk = idx["tv"].get(tid)
        if not sk:
            return None
        se, ep = int(r.get("season") or 0), int(r.get("episode") or 0)
        if se and ep and ep not in idx["eps"].get((tid, se), ()):
            return None
        if se and not ep and not idx["eps"].get((tid, se)):
            return None
        return {"show_key": sk}
    fp = idx["movie"].get(tid)
    return {"file_path": fp} if fp else None


def _latin(s: str) -> bool:
    import unicodedata as _ud
    return bool(s) and all((not ch.isalpha()) or "LATIN" in _ud.name(ch, "") for ch in s)


def _request_copy_text(r: dict) -> str:
    """Texte du bouton « Copier » : titre ORIGINAL (s'il s'écrit en alphabet latin,
    sinon le titre anglais, sinon celui de la demande) + année — « The Strangers
    2008 » ; saison / épisode pour une demande partielle — « Dark S02 »."""
    import re as _re
    fr = str(r.get("title") or "")
    fr = _re.sub(r"\s*\[cass[ée]\]\s*$", "", fr, flags=_re.I)
    se, ep = int(r.get("season") or 0), int(r.get("episode") or 0)
    if se or ep:
        fr = _re.split(r"\s[–—-]\s", fr)[0]
    ot, en = (r.get("original_title") or "").strip(), (r.get("title_en") or "").strip()
    name = ot if _latin(ot) else (en if _latin(en) else fr.strip())
    if se and ep:
        return f"{name} S{se:02d}E{ep:02d}"
    if se:
        return f"{name} S{se:02d}"
    y = int(r.get("year") or 0)
    return f"{name} {y}" if y else name


def _request_public(r: dict, idx: dict | None = None) -> dict:
    d = dict(r)
    hit = _request_in_library(d, idx or _requests_library_index())
    d["in_library"] = bool(hit)
    if hit:
        d.update(hit)
    d["copy_text"] = _request_copy_text(d)
    return d


def _request_scope(row: dict) -> dict:
    return {
        "tmdb_id": int(row["tmdb_id"]), "media_type": (row.get("media_type") or "movie").strip().lower() or "movie",
        "season": int(row.get("season") or 0), "episode": int(row.get("episode") or 0), "status": row["status"],
    }


def _household_request_statuses(db, idx) -> list[dict]:
    scopes = {}
    for row in db.household_request_rows():
        scope = _request_scope(row)
        key = scope["media_type"], scope["tmdb_id"], scope["season"], scope["episode"]
        if key not in scopes and (scope["status"] != "added" or _request_in_library(scope, idx)):
            scopes[key] = scope
    return list(scopes.values())


@app.get("/api/requests/status")
def api_requests_status():
    if not _get_user():
        return jsonify({"error": "auth"}), 401
    response = jsonify({"requests": _household_request_statuses(get_user_db(), _requests_library_index())})
    response.cache_control.private = True
    response.cache_control.no_store = True
    return response


def _requests_autocomplete(force: bool = False) -> int:
    """Passe à « added » les demandes OUVERTES dont le titre est arrivé (contrat R1).
    Bon marché (deux requêtes SQL) ; appelé après chaque scan / passe du pilote
    automatique, au démarrage, après une association corrigée, et (au plus une fois
    par minute) quand on consulte les demandes. Renvoie le nombre de demandes passées."""
    now = time.time()
    if not force and now - _req_auto_last[0] < 60:
        return 0
    _req_auto_last[0] = now
    udb = get_user_db()
    idx = _requests_library_index(max_age=0 if force else 30)
    to_add, rearm = [], []
    for r in udb.open_requests():
        present = _request_in_library(r, idx) is not None
        if present and r.get("auto_status"):
            to_add.append(r["id"])
        elif not present and not r.get("auto_status"):
            rearm.append(r["id"])      # le fichier est reparti : la prochaine arrivée comptera
    n = udb.auto_add_requests(to_add) if to_add else 0
    if rearm:
        udb.set_requests_auto(rearm, True)
    if n:
        print(f"[demandes] {n} demande(s) passee(s) automatiquement a 'ajoutee'", flush=True)
    return n


def _requests_fill_metadata_bg() -> None:
    """Une tâche de rattrapage bornée, partagée par le site et Régie."""
    global _req_metadata_next
    if os.environ.get('CV_NO_AUTOPILOT') == '1' or not _req_metadata_lock.acquire(blocking=False):
        return
    now = time.monotonic()
    if now < _req_metadata_next:
        _req_metadata_lock.release()
        return
    _req_metadata_next = now + 60

    def _run():
        udb = None
        try:
            from app.core.request_metadata import fill_request_metadata
            udb = get_user_db()
            rows = udb.requests_needing_metadata(limit=96)
            if rows:
                fill_request_metadata(udb, get_tmdb(), rows)
        except Exception as exc:
            print(f'[demandes] métadonnées : {type(exc).__name__}', flush=True)
        finally:
            _req_metadata_lock.release()
            if udb is not None:
                udb.close_thread_connection()

    try:
        threading.Thread(target=_run, daemon=True, name='cv-req-metadata').start()
    except RuntimeError:
        _req_metadata_lock.release()


@app.route("/api/requests", methods=["GET"])
def api_requests_list():
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    udb   = get_user_db()
    admin = _is_admin(user)
    # Au plus une fois par minute. Pas dans les outils / tests qui importent server.py
    # (CV_NO_AUTOPILOT=1) : une simple lecture ne doit pas y changer des statuts.
    if os.environ.get("CV_NO_AUTOPILOT") != "1":
        try:
            _requests_autocomplete()
        except Exception as exc:
            print(f"[demandes] passage auto : {exc}", flush=True)
    _requests_fill_metadata_bg()
    idx = _requests_library_index()
    reqs = [_request_public(r, idx) for r in udb.list_requests(None if admin else user["id"])]
    response = jsonify({"is_admin": admin, "requests": reqs, "household": _household_request_statuses(udb, idx)})
    response.cache_control.private = True
    response.cache_control.no_store = True
    return response


@app.route("/api/requests", methods=["POST"])
def api_requests_create():
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    d = request.get_json(force=True) or {}
    try:
        tmdb_id = int(d.get("tmdb_id") or 0)
        season  = int(d.get("season") or 0)
        episode = int(d.get("episode") or 0)
    except (TypeError, ValueError):
        return jsonify({"ok": False, "error": "paramètres invalides"}), 400
    media_type = "tv" if str(d.get("media_type") or "").strip().lower() == "tv" else "movie"
    broken     = bool(d.get("broken"))   # « redemander si cassé » → autorisé même si présent
    udb = get_user_db()
    idx = _requests_library_index()
    present = _request_in_library({"tmdb_id": tmdb_id, "media_type": media_type,
                                   "season": season, "episode": episode}, idx) is not None
    dup_statuses = udb.REQ_OPEN + (("added",) if present and not broken else ())
    def conflict(existing):
        details = _request_public(existing, idx) if existing["user_id"] == user["id"] else _request_scope(existing)
        return jsonify({"ok": False, "error": "Déjà demandé", "request": details}), 409

    # Refuse une demande GLOBALE (titre entier) déjà dans la bibliothèque, SAUF si
    # c'est un signalement « fichier cassé ».
    if tmdb_id and not season and not episode and not broken and present:
        duplicate = udb.find_household_request(tmdb_id, media_type, season, episode, dup_statuses)
        if duplicate:
            return conflict(duplicate)
        return jsonify({"ok": False, "error": "Ce titre est déjà dans la bibliothèque."}), 400
    try:
        req = udb.create_request(
            user_id        = user["id"],
            username       = user.get("display_name") or user.get("username") or "",
            title          = (d.get("title") or "").strip(),
            tmdb_id        = tmdb_id,
            media_type     = media_type,
            year           = int(d.get("year") or 0),
            poster_path    = d.get("poster_path") or "",
            overview       = d.get("overview") or "",
            season         = season,
            episode        = episode,
            original_title = d.get("original_title") or None,
            title_en       = d.get("title_en") or None,
            broken         = broken,
            # Déjà présent (signalement « cassé », saison déjà là…) : le passage auto
            # attendra que le fichier reparte puis revienne.
            auto_status    = 0 if present else 1,
            dup_statuses   = dup_statuses,
        )
    except DuplicateMovieRequest as e:
        return conflict(e.existing)
    except ValueError as e:
        return jsonify({"ok": False, "error": str(e)}), 400
    if tmdb_id:
        _requests_fill_metadata_bg()
    return jsonify({"ok": True, "request": _request_public(req, idx)})


@app.route("/api/requests/<int:req_id>", methods=["POST"])
def api_requests_update(req_id: int):
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    d = request.get_json(force=True) or {}
    udb = get_user_db()
    status = d.get("status")
    auto = None
    if status is not None:
        if status not in _REQ_STATUSES:
            return jsonify({"ok": False, "error": "statut inconnu"}), 400
        cur = udb.get_request(req_id)
        if not cur:
            return jsonify({"ok": False, "error": "introuvable"}), 404
        # Statut imposé À LA MAIN alors que le titre est déjà là : le passage automatique
        # ne le touchera plus (priorité à l'admin) ; sinon il reste autorisé.
        present = _request_in_library(cur, _requests_library_index()) is not None
        auto = 0 if (status in udb.REQ_OPEN and present) else 1
    req = udb.update_request(
        req_id,
        status      = status,
        watch_link  = d.get("watch_link"),
        admin_note  = d.get("admin_note"),
        auto_status = auto,
    )
    if not req:
        return jsonify({"ok": False, "error": "introuvable"}), 404
    return jsonify({"ok": True, "request": _request_public(req)})


@app.route("/api/requests/<int:req_id>", methods=["DELETE"])
def api_requests_delete(req_id: int):
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    udb = get_user_db()
    req = udb.get_request(req_id)
    if not req:
        return jsonify({"ok": True})
    # un utilisateur ne peut supprimer que ses propres demandes ; l'admin peut tout
    if req["user_id"] != user["id"] and not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    udb.delete_request(req_id)
    return jsonify({"ok": True})


# ── Suggestions d'amélioration de l'app (boîte à idées) ────────────────────────
@app.route("/api/suggestions", methods=["GET"])
def api_suggestions_list():
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    udb   = get_user_db()
    admin = _is_admin(user)
    sugs  = udb.list_suggestions(None if admin else user["id"])
    return jsonify({"is_admin": admin, "suggestions": sugs})


@app.route("/api/suggestions", methods=["POST"])
def api_suggestions_create():
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    d = request.get_json(force=True) or {}
    try:
        sug = get_user_db().create_suggestion(
            user_id  = user["id"],
            username = user.get("display_name") or user.get("username") or "",
            text     = (d.get("text") or "").strip(),
        )
        return jsonify({"ok": True, "suggestion": sug})
    except ValueError as e:
        return jsonify({"ok": False, "error": str(e)}), 400


@app.route("/api/suggestions/<int:sug_id>", methods=["POST"])
def api_suggestions_update(sug_id: int):
    user = _get_user()
    if not user or not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    d = request.get_json(force=True) or {}
    sug = get_user_db().update_suggestion(
        sug_id, status=d.get("status"), admin_note=d.get("admin_note"))
    if not sug:
        return jsonify({"ok": False, "error": "introuvable"}), 404
    return jsonify({"ok": True, "suggestion": sug})


@app.route("/api/suggestions/<int:sug_id>", methods=["DELETE"])
def api_suggestions_delete(sug_id: int):
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    udb = get_user_db()
    sug = udb.get_suggestion(sug_id)
    if not sug:
        return jsonify({"ok": True})
    if sug["user_id"] != user["id"] and not _is_admin(user):
        return jsonify({"error": "forbidden"}), 403
    udb.delete_suggestion(sug_id)
    return jsonify({"ok": True})


# ── Users ─────────────────────────────────────────────────────────────────────
@app.route("/api/users")
def api_users():
    # Membres du foyer (page Communauté, profil) : compte obligatoire — sans jeton,
    # n'importe qui (tunnel public) listait les identifiants de connexion.
    if not _get_user():
        return jsonify({"error": "auth", "reason": "Connexion requise."}), 401
    users = get_user_db().list_users()
    return jsonify(users)


@app.route("/api/users/<int:uid>/stats")
def api_user_stats(uid: int):
    if not _get_user():                     # même règle que /api/users
        return jsonify({"error": "auth", "reason": "Connexion requise."}), 401
    user  = get_user_db().get_user_by_id(uid)
    if not user:
        return jsonify({"error": "Utilisateur introuvable"}), 404
    # Mêmes chiffres que le profil complet (H1) : films / épisodes DISTINCTS, tops
    # dédoublonnés (plus de « 4 × Thunderbolts* » parmi les films préférés).
    stats = _h1_overlay_stats(uid, get_user_db().get_stats(uid))
    return jsonify({"user": user, "stats": stats})


@app.route("/api/me/stats")
@_cached_json(15)
def api_me_stats():
    user = _get_user()
    if not user:
        return jsonify({"error": "Non connecté"}), 401
    stats = _h1_overlay_stats(user["id"], get_user_db().get_stats(user["id"]))

    # Enrich: add vote_average from movies.db to top_movies/top_series
    cache = get_cache()
    for m in stats.get("top_movies", []):
        row = cache._conn().execute(
            "SELECT vote_average, backdrop_path FROM movies WHERE title=? LIMIT 1", (m.get("title",""),)
        ).fetchone()
        if row:
            m["vote_average"]  = row[0]
            m["backdrop_path"] = row[1]

    for s in stats.get("top_series", []):
        row = cache._conn().execute(
            "SELECT vote_average, backdrop_path FROM tv_shows WHERE name=? LIMIT 1", (s.get("series_title",""),)
        ).fetchone()
        if row:
            s["vote_average"]  = row[0]
            s["backdrop_path"] = row[1]

    # Recent: add backdrop_path
    for r in stats.get("recent", []):
        if r["media_type"] == "movie":
            row = cache._conn().execute(
                "SELECT backdrop_path FROM movies WHERE title=? LIMIT 1", (r.get("title",""),)
            ).fetchone()
        else:
            row = cache._conn().execute(
                "SELECT backdrop_path FROM tv_shows WHERE name=? LIMIT 1", (r.get("series_title",""),)
            ).fetchone()
        if row:
            r["backdrop_path"] = row[0]

    # Compute average TMDB rating of watched movies
    cache_conn = cache._conn()
    udb_rows   = get_user_db()._conn().execute(
        "SELECT DISTINCT title FROM watch_history WHERE user_id=? AND media_type='movie' AND completed=1",
        (user["id"],)
    ).fetchall()
    ratings = []
    for rr in udb_rows:
        rm = cache_conn.execute("SELECT vote_average FROM movies WHERE title=? LIMIT 1", (rr[0],)).fetchone()
        if rm and rm[0]:
            ratings.append(rm[0])
    stats["avg_rating"] = round(sum(ratings) / len(ratings) / 2, 1) if ratings else 0  # /2 = out of 5

    # Séries EN COURS = au moins un épisode vu (ou entamé) ET au moins un non vu,
    # sur les cases (S,E) jouables des dossiers fusionnés — même règle que la liste.
    # (Avant : un reste de code renvoyait series_count.)
    try:
        udb = get_user_db()
        watched = udb.watched_paths(user["id"])
        started = {fp for fp, p in udb.get_progress_batch(user["id"], None).items()
                   if (p.get("position") or 0) > 30
                   and not _is_finished(fp, p.get("position"), p.get("duration"))}
        slots: dict = {}
        started_keys: set = set()
        _films = _movie_tmdb_map()               # pseudo-séries « ::AAAA » = des FILMS
        for r in _playable_episode_rows():
            if r["file_path"] in _films:
                continue                        # un film vu n'est pas une « série en cours »
            se = (r["season_number"] or 0, r["episode_number"] or 0)
            st = slots.setdefault(r["show_key"], {})
            st[se] = st.get(se, False) or r["file_path"] in watched
            if r["file_path"] in started:
                started_keys.add(r["show_key"])
        _series_group_keys("")                  # construit l'index de fusion si besoin
        groups = set(_series_group_idx.values()) or {(k,) for k in slots}
        n_ip = 0
        for grp in groups:
            seen, tot = _series_progress_of(grp, slots)
            if tot and seen < tot and (seen > 0 or any(k in started_keys for k in grp)):
                n_ip += 1
        stats["series_in_progress"] = n_ip
    except Exception:
        stats["series_in_progress"] = 0

    return jsonify({"user": user, "stats": stats})


@app.route("/api/me/live-favorites", methods=["GET", "POST"])
def api_live_favorites():
    user = _get_user()
    if not user:
        return jsonify({"error": "Connexion requise"}), 401
    uid = user["id"]
    data = request.get_json(silent=True) if request.method == "POST" else request.args
    if request.method == "POST" and not isinstance(data, dict):
        return jsonify({"error": "Favori invalide"}), 400
    if not data or str(data.get("account")) != str(uid):
        return jsonify({"error": "Profil modifié"}), 409
    db = get_user_db()
    if request.method == "POST":
        if "import_channels" in data:
            channels = data["import_channels"]
            if (not isinstance(channels, list) or len(channels) > 5000 or
                    not all(isinstance(c, str) and c.strip() and len(c) <= 256 for c in channels)):
                return jsonify({"error": "Liste de chaînes invalide"}), 400
            db.import_favorites(uid, "live_channel", channels)
            response = jsonify({"channels": list(db.favorite_keys(uid, "live_channel"))})
        else:
            channel, wanted = data.get("channel"), data.get("favorite")
            if not isinstance(channel, str) or not channel.strip() or len(channel) > 256 or type(wanted) is not bool:
                return jsonify({"error": "Chaîne ou état invalide"}), 400
            db.set_favorite(uid, "live_channel", channel, wanted)
            response = jsonify({"favorite": wanted})
    else:
        response = jsonify({"channels": list(db.favorite_keys(uid, "live_channel"))})
    response.headers["Cache-Control"] = "private, no-store"
    return response


@app.route("/api/me/preferences", methods=["GET", "PATCH"])
def api_me_preferences():
    user = _get_user()
    if not user:
        return jsonify({"error": "auth"}), 401
    expected_user = request.headers.get("X-CV-User-ID")
    if expected_user is not None and expected_user != str(user["id"]):
        return jsonify({"error": "account_changed"}), 409
    udb = get_user_db()
    if request.method == "GET":
        values = udb.get_preferences(user["id"])
    else:
        try:
            values = request.get_json(silent=True)
            values = udb.set_preferences(user["id"], values)
            _audio_pref_cache.pop(user["id"], None)
        except ValueError as exc:
            return jsonify({"error": str(exc)}), 400
    response = jsonify({**values, "user_id": user["id"]})
    response.headers["Cache-Control"] = "no-store"
    return response


@app.route("/api/me/profile", methods=["PATCH"])
def api_me_profile_update():
    user = _get_user()
    if not user:
        return jsonify({"error": "Non connecté"}), 401
    d = request.get_json(force=True) or {}
    get_user_db().update_profile(
        user["id"],
        display_name     = d.get("display_name", ""),
        bio              = d.get("bio") if d.get("bio") is not None else "",
        favorite_quote   = d.get("favorite_quote") if d.get("favorite_quote") is not None else "",
        quote_author     = d.get("quote_author") if d.get("quote_author") is not None else "",
        avatar_color     = d.get("avatar_color", ""),
        profile_backdrop = d.get("profile_backdrop") if d.get("profile_backdrop") is not None else None,
    )
    updated = get_user_db().get_user_by_id(user["id"])
    return jsonify({"ok": True, "user": updated})


@app.route("/api/me/profile/backdrop-upload", methods=["POST"])
def api_me_backdrop_upload():
    user = _get_user()
    if not user:
        return jsonify({"error": "Non connecté"}), 401

    if "file" not in request.files:
        return jsonify({"error": "Aucun fichier"}), 400

    f = request.files["file"]
    if not f.filename:
        return jsonify({"error": "Nom de fichier vide"}), 400

    allowed_mime = {"image/jpeg", "image/png", "image/webp", "image/gif"}
    if f.mimetype not in allowed_mime:
        return jsonify({"error": "Format non supporté (jpeg/png/webp/gif uniquement)"}), 400

    ext_map = {".jpg": ".jpg", ".jpeg": ".jpg", ".png": ".png", ".webp": ".webp", ".gif": ".gif"}
    ext = Path(f.filename).suffix.lower()
    ext = ext_map.get(ext, ".jpg")

    uploads_dir = STATIC / "uploads" / "backdrops"
    uploads_dir.mkdir(parents=True, exist_ok=True)

    filename  = f"backdrop_{user['id']}_{int(time.time())}{ext}"
    save_path = uploads_dir / filename
    f.save(str(save_path))

    url_path = f"/static/uploads/backdrops/{filename}"
    get_user_db().update_profile(user["id"], profile_backdrop=url_path)

    return jsonify({"ok": True, "url": url_path})


@app.route("/api/me/profile/avatar-upload", methods=["POST"])
def api_me_avatar_upload():
    user = _get_user()
    if not user:
        return jsonify({"error": "Non connecté"}), 401

    if "file" not in request.files:
        return jsonify({"error": "Aucun fichier"}), 400

    f = request.files["file"]
    if not f.filename:
        return jsonify({"error": "Nom de fichier vide"}), 400

    allowed_mime = {"image/jpeg", "image/png", "image/webp", "image/gif"}
    if f.mimetype not in allowed_mime:
        return jsonify({"error": "Format non supporté (jpeg/png/webp/gif uniquement)"}), 400

    ext_map = {".jpg": ".jpg", ".jpeg": ".jpg", ".png": ".png", ".webp": ".webp", ".gif": ".gif"}
    ext = Path(f.filename).suffix.lower()
    ext = ext_map.get(ext, ".jpg")

    uploads_dir = STATIC / "uploads" / "avatars"
    uploads_dir.mkdir(parents=True, exist_ok=True)

    filename  = f"avatar_{user['id']}_{int(time.time())}{ext}"
    save_path = uploads_dir / filename
    f.save(str(save_path))

    url_path = f"/static/uploads/avatars/{filename}"
    get_user_db().update_profile(user["id"], avatar_url=url_path)

    return jsonify({"ok": True, "url": url_path})


@app.route("/api/me/genre-stats")
def api_me_genre_stats():
    user = _get_user()
    if not user:
        return jsonify({"error": "Non connecté"}), 401
    udb   = get_user_db()
    cache = get_cache()
    rows  = udb._conn().execute(
        "SELECT file_path, media_type FROM watch_history WHERE user_id=? AND completed=1",
        (user["id"],)
    ).fetchall()
    genre_count: dict = {}
    for fp, mtype in rows:
        if mtype == "movie":
            m = cache._conn().execute("SELECT genres FROM movies WHERE file_path=?", (fp,)).fetchone()
            genres_raw = m[0] if m else "[]"
        else:
            e = cache._conn().execute("""
                SELECT s.genres FROM episodes ep
                LEFT JOIN tv_shows s ON ep.show_key=s.show_key
                WHERE ep.file_path=?
            """, (fp,)).fetchone()
            genres_raw = e[0] if e else "[]"
        try:
            genres = json.loads(genres_raw or "[]")
            for g in genres:
                name = g.get("name", "") if isinstance(g, dict) else str(g)
                if name:
                    genre_count[name] = genre_count.get(name, 0) + 1
        except Exception:
            pass
    total  = sum(genre_count.values()) or 1
    result = sorted(genre_count.items(), key=lambda x: -x[1])[:12]
    return jsonify([{"name": n, "count": c, "pct": round(c * 100 / total)} for n, c in result])


@app.route("/api/me/recap/<period>")
def api_me_recap(period: str):
    user = _get_user()
    if not user:
        return jsonify({"error": "Non connecté"}), 401
    if period not in ("last4", "week", "month", "year"):
        return jsonify({"error": "Période invalide"}), 400
    try:
        rows = _h1_fixed_rows(user["id"])
    except Exception as exc:
        print(f"[recap] historique : {exc}", flush=True)
        rows = None
    recap = get_user_db().get_recap(user["id"], period, rows=rows)
    try:
        _h1_enrich_recap(user["id"], recap, rows)    # images, genres de la période
    except Exception as exc:
        print(f"[recap] enrichissement : {exc}", flush=True)
    return jsonify(recap)


# ══════════════════════════════════════════════════════════════════════════════
# HISTORIQUE ET PROFILS (contrat H1, design/CONTRATS_V3.md)
# ══════════════════════════════════════════════════════════════════════════════
# « Vu » = une ligne d'historique (lecture réelle 'play' ou « Marquer comme vu »
# 'manual') OU un crochet « Vu » sans ligne (ancien « vu » global repris, marquages
# antérieurs à l'historique manuel). Identités : film = tmdb_id (sinon titre),
# épisode = case (série FUSIONNÉE, saison, épisode) → un titre vu 4 fois = 1 titre,
# `times: 4`. Le type vient de la bibliothèque ACTUELLE (un épisode enregistré
# jadis comme « film » sans titre redevient un épisode).
_H1_HISTORY_MAX = 200


def _h1_genre_names(raw) -> list:
    out = []
    for g in _parse_json(raw):
        name = g.get("name", "") if isinstance(g, dict) else str(g or "")
        if name and name not in out:
            out.append(name)
    return out


def _h1_library(paths) -> tuple:
    """({chemin: film}, {chemin: épisode + sa série}) pour ces chemins, par lots.
    Un fichier présent dans `movies` reste un FILM (pseudo-séries « ::2015 »)."""
    conn = get_cache()._conn()
    paths = [p for p in dict.fromkeys(paths or []) if p]
    films, eps = {}, {}
    for i in range(0, len(paths), 400):
        chunk = paths[i:i + 400]
        q = ",".join("?" * len(chunk))
        for r in conn.execute(
                f"SELECT file_path, title, year, tmdb_id, poster_path, backdrop_path, runtime, "
                f"genres, vote_average, COALESCE(missing,0) AS missing FROM movies "
                f"WHERE file_path IN ({q})", chunk):
            films[r["file_path"]] = dict(r)
        for r in conn.execute(
                f"SELECT e.file_path, e.show_key, e.season_number, e.episode_number, e.title, "
                f"e.still_path, e.runtime, s.name, s.poster_path, s.backdrop_path, s.tmdb_id, "
                f"s.genres FROM episodes e LEFT JOIN tv_shows s ON e.show_key=s.show_key "
                f"WHERE e.file_path IN ({q})", chunk):
            if r["file_path"] not in films:
                eps[r["file_path"]] = dict(r)
    return films, eps


def _h1_movie_copies(tids) -> dict:
    """{tmdb_id: meilleure copie du film} : présente sur disque d'abord, puis non
    marquée disparue, puis avec affiche — pour ouvrir la fiche d'un film vu."""
    conn = get_cache()._conn()
    tids = [t for t in dict.fromkeys(tids or []) if t]
    best: dict = {}
    vp = _valid_paths

    def _rank(r):
        low = (r["file_path"] or "").lower()
        return (1 if (vp and low in vp) else 0, 0 if r["missing"] else 1,
                1 if r["poster_path"] else 0, 1 if r["backdrop_path"] else 0)
    for i in range(0, len(tids), 400):
        chunk = tids[i:i + 400]
        q = ",".join("?" * len(chunk))
        for r in conn.execute(
                f"SELECT file_path, title, year, tmdb_id, poster_path, backdrop_path, runtime, "
                f"genres, vote_average, COALESCE(missing,0) AS missing FROM movies "
                f"WHERE tmdb_id IN ({q}) AND file_path IS NOT NULL AND file_path!=''", chunk):
            d = dict(r)
            cur = best.get(d["tmdb_id"])
            if cur is None or _rank(d) > _rank(cur):
                best[d["tmdb_id"]] = d
    return best


def _h1_show_index() -> dict:
    """{identité série (tmdb_id ou nom normalisé): show_key} — pour une ligne
    d'historique dont le fichier a quitté la bibliothèque."""
    udb = get_user_db()
    out: dict = {}
    for r in get_cache()._conn().execute(
            "SELECT show_key, name, show_name, tmdb_id, poster_path FROM tv_shows"):
        for k in (udb.movie_key(r["tmdb_id"], r["name"]) if r["tmdb_id"] else None,
                  ("n", udb.norm_title(r["name"])) if r["name"] else None,
                  ("n", udb.norm_title(r["show_name"])) if r["show_name"] else None):
            if k and (k not in out or (r["poster_path"] and not out[k][1])):
                out[k] = (r["show_key"], r["poster_path"] or "")
    return {k: v[0] for k, v in out.items()}


# Petit cache par compte : la grille Communauté appelle les chiffres de chaque membre,
# l'historique se pagine page par page. Clé = signature de ce qui change le résultat
# (historique, crochets « Vu », temps regardé, dernière lecture, jour pour la série de
# jours) ; au plus 2 min pour qu'un rescan (affiches, fusion de séries) se voie.
_H1_CACHE: dict = {}
_H1_CACHE_LOCK = threading.Lock()
_H1_CACHE_TTL = 120


def _h1_signature(uid: int) -> tuple:
    conn = get_user_db()._conn()
    q = lambda sql: tuple(conn.execute(sql, (uid,)).fetchone() or ())
    return (q("SELECT COUNT(*), COALESCE(MAX(id),0), COALESCE(MAX(watched_at),0) FROM watch_history WHERE user_id=?"),
            q("SELECT COUNT(*), COALESCE(MAX(updated_at),0) FROM user_watched WHERE user_id=?"),
            q("SELECT COALESCE(SUM(secs),0) FROM user_watch_time WHERE user_id=?"),
            q("SELECT COALESCE(MAX(updated_at),0) FROM user_progress WHERE user_id=?"),
            time.strftime("%Y-%m-%d"))


def _h1_build(uid: int) -> dict:
    """Profil complet (voir _h1_compute), servi depuis le cache tant que rien n'a changé."""
    try:
        sig = _h1_signature(uid)
    except Exception:
        return _h1_compute(uid)
    now = time.time()
    with _H1_CACHE_LOCK:
        hit = _H1_CACHE.get(uid)
        if hit and hit[0] == sig and now - hit[1] < _H1_CACHE_TTL:
            return hit[2]
    res = _h1_compute(uid)
    with _H1_CACHE_LOCK:
        _H1_CACHE[uid] = (sig, now, res)
    return res


def _h1_compute(uid: int) -> dict:
    """Profil complet d'un compte, en une passe : films / épisodes / séries VUS
    dédoublonnés, historique enrichi (affiche, fond, vignette, `times`), chiffres.
    Coût : quelques requêtes par lots, quelle que soit la taille de l'historique.
    Le résultat est PARTAGÉ par le cache : les appelants ne le modifient pas."""
    udb = get_user_db()
    rows = udb.history_rows(uid)
    wmap = udb.watched_times(uid)                  # crochets « Vu » (date du marquage)
    real_by_path = udb.watch_time_by_path(uid)
    lib_m, lib_e = _h1_library([r["file_path"] for r in rows] + list(wmap))
    film_paths = _movie_tmdb_map()                # TOUS les chemins de films
    show_idx: dict | None = None

    def _group(sk: str) -> tuple:
        return tuple(_series_group_keys(sk)) if sk else ()

    films: dict = {}                              # identité → entrée film
    slots: dict = {}                              # (groupe, S, E) → entrée épisode
    series: dict = {}                             # groupe → entrée série
    items: list = []                              # historique, du plus récent au plus ancien

    def _film_entry(key, base: dict) -> dict:
        f = films.get(key)
        if f is None:
            f = films[key] = {"tmdb_id": base.get("tmdb_id") or 0, "title": base.get("title") or "",
                              "year": base.get("year") or 0, "poster_path": base.get("poster_path") or "",
                              "backdrop_path": base.get("backdrop_path") or "", "genres": base.get("genres") or [],
                              "vote_average": base.get("vote_average") or 0, "file_path": base.get("file_path") or "",
                              "times": 0, "last_watched_at": 0, "has_play": False, "paths": set(),
                              "runtime": 0, "in_library": bool(base.get("in_library"))}
        for k in ("poster_path", "backdrop_path", "title", "file_path"):
            if not f[k] and base.get(k):
                f[k] = base[k]
        if not f["genres"] and base.get("genres"):
            f["genres"] = base["genres"]
        f["in_library"] = f["in_library"] or bool(base.get("in_library"))
        return f

    def _slot_entry(fp: str, row: dict | None):
        """(entrée épisode, entrée série) du fichier `fp` (ligne d'historique `row`)."""
        nonlocal show_idx
        le = lib_e.get(fp)
        if le:
            grp = _group(le["show_key"]) or (le["show_key"],)
            s, e = le["season_number"] or 0, le["episode_number"] or 0
            if not s and not e and row:
                s, e = row.get("season") or 0, row.get("episode") or 0
            sbase = {"show_key": le["show_key"], "series_title": le["name"] or (row or {}).get("series_title") or "",
                     "tmdb_id": le["tmdb_id"] or 0, "poster_path": le["poster_path"] or "",
                     "backdrop_path": le["backdrop_path"] or "", "genres": _h1_genre_names(le["genres"])}
            ebase = {"title": le["title"] or (row or {}).get("title") or "", "still_path": le["still_path"] or "",
                     "runtime": int(le["runtime"] or 0) * 60}
        else:
            if show_idx is None:
                show_idx = _h1_show_index()
            row = row or {}
            sk = show_idx.get(udb.movie_key(row.get("tmdb_id"), row.get("series_title"))) or \
                show_idx.get(("n", udb.norm_title(row.get("series_title"))))
            grp = _group(sk) if sk else ("~" + udb.norm_title(row.get("series_title") or fp),)
            s, e = row.get("season") or 0, row.get("episode") or 0
            ppath = Path(fp.replace("\\", "/"))
            sbase = {"show_key": sk or "",
                     "series_title": row.get("series_title") or ppath.parent.name or ppath.stem,
                     "tmdb_id": row.get("tmdb_id") or 0, "poster_path": row.get("poster_path") or "",
                     "backdrop_path": "", "genres": []}
            ebase = {"title": row.get("title") or ppath.stem, "still_path": "", "runtime": 0}
        ser = series.get(grp)
        if ser is None:
            ser = series[grp] = dict(sbase, grp=grp, slots=set(), last=None, last_watched_at=0,
                                     has_play=False)
        else:
            for k in ("show_key", "series_title", "poster_path", "backdrop_path"):
                if not ser[k] and sbase.get(k):
                    ser[k] = sbase[k]
            if not ser["tmdb_id"] and sbase.get("tmdb_id"):
                ser["tmdb_id"] = sbase["tmdb_id"]
            if not ser["genres"] and sbase.get("genres"):
                ser["genres"] = sbase["genres"]
        key = (grp, int(s), int(e))
        sl = slots.get(key)
        if sl is None:
            sl = slots[key] = dict(ebase, season=int(s), episode=int(e), times=0, last_watched_at=0,
                                   has_play=False, paths=set())
        else:
            for k in ("title", "still_path"):
                if not sl[k] and ebase.get(k):
                    sl[k] = ebase[k]
            sl["runtime"] = max(sl["runtime"], ebase.get("runtime") or 0)
        ser["slots"].add(key[1:])
        return sl, ser

    def _touch(entry: dict, ts: int, fp: str, play: bool, counted: bool):
        if counted:
            entry["times"] += 1
        entry["paths"].add(fp)
        if ts > entry["last_watched_at"]:
            entry["last_watched_at"] = ts
        if play:
            entry["has_play"] = True

    # 1) Lignes d'historique (visionnages et marquages)
    pending_items = []
    for r in rows:
        fp, ts, play = r["file_path"] or "", int(r["watched_at"] or 0), r["source"] == "play"
        lm = lib_m.get(fp)
        if lm or (fp not in lib_e and r["media_type"] != "episode"):
            tid = (lm and lm["tmdb_id"]) or r["tmdb_id"] or 0
            title = r["title"] or (lm and lm["title"]) or Path(fp.replace("\\", "/")).stem
            f = _film_entry(udb.movie_key(tid, title), {
                "tmdb_id": tid, "title": title, "year": r["year"] or (lm and lm["year"]) or 0,
                "poster_path": (lm and lm["poster_path"]) or r["poster_path"] or "",
                "backdrop_path": (lm and lm["backdrop_path"]) or "",
                "genres": _h1_genre_names(lm["genres"]) if lm else [],
                "vote_average": (lm and lm["vote_average"]) or 0,
                "file_path": fp if lm and not lm["missing"] else "", "in_library": bool(lm)})
            _touch(f, ts, fp, play, True)
            f["runtime"] = max(f["runtime"], int(r["duration_total"] or 0),
                               int((lm and lm["runtime"]) or 0) * 60)
            pending_items.append((r, "movie", f, None))
        else:
            sl, ser = _slot_entry(fp, r)
            _touch(sl, ts, fp, play, True)
            sl["runtime"] = max(sl["runtime"], int(r["duration_total"] or 0))
            if play:
                ser["has_play"] = True
            pending_items.append((r, "episode", sl, ser))

    # 2) Crochets « Vu » sans ligne d'historique (même identité = déjà compté)
    known = {r["file_path"] for r in rows}
    for fp, ts in wmap.items():
        if fp in known:
            continue
        lm = lib_m.get(fp)
        if lm:
            title = lm["title"] or Path(fp.replace("\\", "/")).stem
            f = _film_entry(udb.movie_key(lm["tmdb_id"], title), {
                "tmdb_id": lm["tmdb_id"] or 0, "title": title, "year": lm["year"] or 0,
                "poster_path": lm["poster_path"] or "", "backdrop_path": lm["backdrop_path"] or "",
                "genres": _h1_genre_names(lm["genres"]), "vote_average": lm["vote_average"] or 0,
                "file_path": fp if not lm["missing"] else "", "in_library": True})
            _touch(f, int(ts or 0), fp, False, False)
            f["runtime"] = max(f["runtime"], int(lm["runtime"] or 0) * 60)
        elif fp in lib_e:
            sl, ser = _slot_entry(fp, None)
            _touch(sl, int(ts or 0), fp, False, False)

    # 3) Copies jouables des films (fiche) + fonds manquants
    need = [f["tmdb_id"] for f in films.values() if f["tmdb_id"] and (not f["file_path"] or not f["backdrop_path"])]
    if need:
        copies = _h1_movie_copies(need)
        for f in films.values():
            c = copies.get(f["tmdb_id"]) if f["tmdb_id"] else None
            if c:
                if not f["file_path"] and not c["missing"]:
                    f["file_path"] = c["file_path"]
                for k in ("poster_path", "backdrop_path"):
                    if not f[k] and c[k]:
                        f[k] = c[k]
                if not f["genres"]:
                    f["genres"] = _h1_genre_names(c["genres"])
                f["runtime"] = max(f["runtime"], int(c["runtime"] or 0) * 60)
                f["in_library"] = True

    # 4) Séries : cases JOUABLES (même règle que la liste et la fiche), fonds, durées
    key_grp: dict = {}
    for grp in series:
        for k in grp:
            if not k.startswith("~"):
                key_grp[k] = grp
    playable: dict = {}
    avg_rt: dict = {}
    keys = list(key_grp)
    conn = get_cache()._conn()
    for i in range(0, len(keys), 300):
        chunk = keys[i:i + 300]
        for r in _playable_episode_rows(chunk):
            if r["file_path"] in film_paths:
                continue                                     # film rangé en pseudo-série
            playable.setdefault(key_grp[r["show_key"]], set()).add(
                (r["season_number"] or 0, r["episode_number"] or 0))
        q = ",".join("?" * len(chunk))
        for r in conn.execute(
                f"SELECT show_key, AVG(runtime) FROM episodes WHERE runtime>0 AND show_key IN ({q}) "
                f"GROUP BY show_key", chunk):
            g = key_grp[r[0]]
            avg_rt[g] = max(avg_rt.get(g, 0), int((r[1] or 0) * 60))
        for r in conn.execute(
                f"SELECT show_key, name, poster_path, backdrop_path, tmdb_id, genres FROM tv_shows "
                f"WHERE show_key IN ({q})", chunk):
            ser = series[key_grp[r["show_key"]]]
            for k in ("poster_path", "backdrop_path"):
                if not ser[k] and r[k]:
                    ser[k] = r[k]
            if not ser["series_title"] and r["name"]:
                ser["series_title"] = r["name"]
            if not ser["tmdb_id"] and r["tmdb_id"]:
                ser["tmdb_id"] = r["tmdb_id"]
            if not ser["genres"]:
                ser["genres"] = _h1_genre_names(r["genres"])
    for (grp, s, e), sl in slots.items():
        ser = series[grp]
        if sl["last_watched_at"] >= ser["last_watched_at"]:
            ser["last_watched_at"] = sl["last_watched_at"]
            ser["last"] = {"season": s, "episode": e, "title": sl["title"],
                           "still_path": sl["still_path"], "watched_at": sl["last_watched_at"]}
        if not sl["runtime"]:
            sl["runtime"] = avg_rt.get(grp, 0)

    # 5) Historique au format du contrat (+ file_path, video)
    for r, kind, ent, ser in pending_items:
        dur = int(r["duration_total"] or 0) or int(ent.get("runtime") or 0)
        if kind == "movie":
            items.append({
                "id": r["id"], "kind": "movie", "title": ent["title"], "year": ent["year"],
                "tmdb_id": ent["tmdb_id"], "poster_path": ent["poster_path"],
                "backdrop_path": ent["backdrop_path"], "still_path": "", "show_key": "",
                "series_title": "", "season": 0, "episode": 0, "episode_title": "",
                "watched_at": int(r["watched_at"] or 0), "source": r["source"], "duration": dur,
                "times": ent["times"], "file_path": ent["file_path"] or r["file_path"],
                "video": not ent["in_library"] and not ent["tmdb_id"]})
        else:
            items.append({
                "id": r["id"], "kind": "episode", "title": ser["series_title"] or ent["title"],
                "year": 0, "tmdb_id": ser["tmdb_id"], "poster_path": ser["poster_path"],
                "backdrop_path": ser["backdrop_path"], "still_path": ent["still_path"],
                "show_key": ser["show_key"], "series_title": ser["series_title"],
                "season": ent["season"], "episode": ent["episode"], "episode_title": ent["title"],
                "watched_at": int(r["watched_at"] or 0), "source": r["source"], "duration": dur,
                "times": ent["times"], "file_path": r["file_path"]})

    # 6) Chiffres
    def _marked_secs(entry) -> int:
        if entry["has_play"]:
            return 0                                   # le temps réel est déjà compté
        real = sum(real_by_path.get(p, 0) for p in entry["paths"])
        return max(0, int(entry["runtime"] or 0) - real)
    film_list = [f for f in films.values() if f["in_library"] or f["tmdb_id"]]
    real_secs = udb.watch_time_secs(uid)
    marked = sum(_marked_secs(f) for f in film_list) + sum(_marked_secs(s) for s in slots.values())
    genre_n: dict = {}
    for g_list in [f["genres"] for f in film_list] + [s["genres"] for s in series.values()]:
        for g in g_list:
            genre_n[g] = genre_n.get(g, 0) + 1
    titles_n = len(film_list) + len(series) or 1
    top_genres = [{"name": n, "count": c, "pct": round(c * 100 / titles_n)}
                  for n, c in sorted(genre_n.items(), key=lambda kv: (-kv[1], kv[0]))[:8]]
    days = udb.activity_days(uid)
    top_series = []
    for ser in series.values():
        tot = len(playable.get(ser["grp"], ()))
        seen = len(ser["slots"] & playable[ser["grp"]]) if tot else len(ser["slots"])
        top_series.append({
            "show_key": ser["show_key"], "series_title": ser["series_title"], "tmdb_id": ser["tmdb_id"],
            "poster_path": ser["poster_path"], "backdrop_path": ser["backdrop_path"],
            "episodes_watched": seen, "episodes_total": tot, "last": ser["last"],
            "last_watched_at": ser["last_watched_at"], "completed": bool(tot and seen >= tot),
            "genres": ser["genres"][:3]})
    top_series.sort(key=lambda s: (-s["episodes_watched"], -s["last_watched_at"]))
    top_movies = [{"tmdb_id": f["tmdb_id"], "title": f["title"], "year": f["year"],
                   "poster_path": f["poster_path"], "backdrop_path": f["backdrop_path"],
                   "times": max(1, f["times"]), "last_watched_at": f["last_watched_at"],
                   "file_path": f["file_path"], "marked": not f["has_play"],
                   "vote_average": round(float(f["vote_average"] or 0), 1), "genres": f["genres"][:3]}
                  for f in film_list]
    top_movies.sort(key=lambda m: (-m["times"], -m["last_watched_at"]))
    first_at = min((i["watched_at"] for i in items), default=0)
    return {
        "items": items,
        "stats": {
            "movies_count": len(film_list),
            "episodes_count": len(slots),
            "series_count": len(series),
            "total_hours": round((real_secs + marked) / 3600, 1),
            "watched_hours_real": round(real_secs / 3600, 1),
            "marked_hours": round(marked / 3600, 1),
            "streak_days": udb.streak_days(uid),
            "last_activity_at": udb.last_activity_at(uid),
            "top_genres": top_genres,
            # En plus du contrat
            "plays_count": sum(1 for r in rows if r["source"] == "play"),
            "marked_count": sum(1 for x in list(film_list) + list(slots.values()) if not x["has_play"]),
            "series_completed": sum(1 for s in top_series if s["completed"]),
            "series_in_progress": sum(1 for s in top_series if s["episodes_total"] and not s["completed"]),
            "days_active": len(days),
            "longest_streak": udb.longest_run(days),
            "first_activity_at": first_at,
        },
        "top_movies": top_movies[:200],
        "top_series": top_series[:200],
    }


def _h1_profile_user(uid: int) -> dict | None:
    u = get_user_db().get_user_by_id(uid)
    if not u:
        return None
    return {"id": u["id"], "username": u.get("username") or "",
            "display_name": u.get("display_name") or u.get("username") or "",
            "avatar": u.get("avatar_url") or "", "avatar_url": u.get("avatar_url") or "",
            "avatar_color": u.get("avatar_color") or "", "created_at": int(u.get("created_at") or 0),
            "bio": u.get("bio") or "", "favorite_quote": u.get("favorite_quote") or "",
            "quote_author": u.get("quote_author") or "", "profile_backdrop": u.get("profile_backdrop") or ""}


def _h1_profile_response(uid: int):
    user = _h1_profile_user(uid)
    if not user:
        return jsonify({"error": "Utilisateur introuvable"}), 404
    b = _h1_build(uid)
    return jsonify({"user": user, "stats": b["stats"], "top_movies": b["top_movies"],
                    "top_series": b["top_series"], "recent": b["items"][:20]})


def _h1_history_response(uid: int):
    """Page d'historique : `limit` (60, max 200), `before` (horodatage exclu), `kind`
    (all | movie | episode). Un même horodatage n'est jamais coupé entre deux pages
    (`before` est strict) : la page déborde alors de quelques lignes."""
    if not get_user_db().get_user_by_id(uid):
        return jsonify({"error": "Utilisateur introuvable"}), 404
    try:
        limit = max(1, min(_H1_HISTORY_MAX, int(request.args.get("limit") or 60)))
    except (TypeError, ValueError):
        limit = 60
    try:
        before = int(float(request.args.get("before") or 0))
    except (TypeError, ValueError):
        before = 0
    kind = (request.args.get("kind") or "all").strip().lower()
    items = _h1_build(uid)["items"]
    if kind in ("movie", "episode"):
        items = [i for i in items if i["kind"] == kind]
    total = len(items)
    if before > 0:
        items = [i for i in items if i["watched_at"] < before]
    page = items[:limit]
    next_before = None
    if len(items) > limit:
        last_ts = page[-1]["watched_at"]
        j = limit
        while j < len(items) and items[j]["watched_at"] == last_ts:
            page.append(items[j])
            j += 1
        if j < len(items):
            next_before = last_ts
    return jsonify({"items": page, "next_before": next_before, "total": total})


@app.route("/api/me/history")
def api_me_history():
    user = _get_user()
    if not user:
        return jsonify({"error": "Non connecté"}), 401
    return _h1_history_response(user["id"])


@app.route("/api/users/<int:uid>/history")
def api_user_history(uid: int):
    if not _get_user():                     # même règle que /api/users
        return jsonify({"error": "auth", "reason": "Connexion requise."}), 401
    return _h1_history_response(uid)


@app.route("/api/me/profile-full")
def api_me_profile_full():
    user = _get_user()
    if not user:
        return jsonify({"error": "Non connecté"}), 401
    return _h1_profile_response(user["id"])


@app.route("/api/users/<int:uid>/profile-full")
def api_user_profile_full(uid: int):
    if not _get_user():
        return jsonify({"error": "auth", "reason": "Connexion requise."}), 401
    return _h1_profile_response(uid)


def _h1_overlay_stats(uid: int, stats: dict) -> dict:
    """Anciennes routes /api/me/stats et /api/users/<uid>/stats : MÊMES chiffres que
    le profil complet (films / épisodes / séries distincts, « Vu » sans historique
    compris, heures = regardées + marquées) et tops dédoublonnés — forme inchangée
    (top_movies : title, year, poster_path, watched_at, tmdb_id ; top_series :
    series_title, ep_count, poster, tmdb_id), + `times`, `watched_hours_real`,
    `marked_hours`. En cas d'erreur, les chiffres de userdb (déjà dédoublonnés)."""
    try:
        b = _h1_build(uid)
    except Exception as exc:
        print(f"[profil] stats : {exc}", flush=True)
        return stats
    st = b["stats"]
    stats.update({k: st[k] for k in ("movies_count", "episodes_count", "series_count", "total_hours",
                                     "watched_hours_real", "marked_hours", "streak_days")})
    stats["total_days"] = round(st["total_hours"] / 24, 1)
    recent_first = sorted(b["top_movies"], key=lambda m: -m["last_watched_at"])[:6]
    stats["top_movies"] = [{"title": m["title"], "year": m["year"], "poster_path": m["poster_path"],
                            "watched_at": m["last_watched_at"], "tmdb_id": m["tmdb_id"],
                            "times": m["times"], "backdrop_path": m["backdrop_path"],
                            "file_path": m["file_path"]} for m in recent_first]
    stats["top_series"] = [{"series_title": s["series_title"], "ep_count": s["episodes_watched"],
                            "poster": s["poster_path"], "tmdb_id": s["tmdb_id"],
                            "show_key": s["show_key"], "backdrop_path": s["backdrop_path"]}
                           for s in b["top_series"][:6]]
    return stats


def _h1_fixed_rows(uid: int) -> list:
    """Historique du compte dont le TYPE suit la bibliothèque actuelle : un épisode
    enregistré jadis comme « film » sans titre ni tmdb_id (fichier pas encore scanné
    au moment du visionnage) redevient un épisode de sa série (bilan)."""
    rows = get_user_db().history_rows(uid)
    odd = [r["file_path"] for r in rows if r["media_type"] != "episode" and not r["tmdb_id"]]
    if not odd:
        return rows
    lib_m, lib_e = _h1_library(odd)
    for r in rows:
        fp = r["file_path"]
        le = lib_e.get(fp) if (r["media_type"] != "episode" and not r["tmdb_id"]) else None
        if le and fp not in lib_m:
            r.update(media_type="episode", series_title=le["name"] or r["series_title"] or "",
                     tmdb_id=le["tmdb_id"] or 0, season=le["season_number"] or 0,
                     episode=le["episode_number"] or 0, title=le["title"] or r["title"] or "",
                     poster_path=le["poster_path"] or r["poster_path"] or "")
    return rows


def _h1_enrich_recap(uid: int, recap: dict, rows: list | None = None):
    """Bilan : fonds et copies des films, clés et fonds des séries, genres de la
    PÉRIODE (titres distincts réellement regardés), image d'ouverture."""
    udb = get_user_db()
    conn = get_cache()._conn()
    tops = recap.get("top_movies") or []
    copies = _h1_movie_copies([m.get("tmdb_id") for m in tops])
    for m in tops:
        c = copies.get(m.get("tmdb_id") or 0)
        if c:
            m["backdrop_path"] = c["backdrop_path"] or ""
            m["poster_path"] = m.get("poster_path") or c["poster_path"] or ""
            m["vote_average"] = round(float(c["vote_average"] or 0), 1)
            if not c["missing"]:
                m["file_path"] = c["file_path"]
        m.setdefault("backdrop_path", "")
    show_idx = _h1_show_index()

    def _show_of(tmdb_id, title) -> dict | None:
        sk = show_idx.get(udb.movie_key(tmdb_id, title)) or show_idx.get(("n", udb.norm_title(title)))
        if not sk:
            return None
        r = conn.execute("SELECT show_key, poster_path, backdrop_path, genres FROM tv_shows "
                         "WHERE show_key=?", (sk,)).fetchone()
        return dict(r) if r else None
    for s in recap.get("top_series") or []:
        sh = _show_of(s.get("tmdb_id"), s.get("title"))
        s["show_key"] = (sh and sh["show_key"]) or ""
        s["backdrop_path"] = (sh and sh["backdrop_path"]) or ""
        if not s.get("poster") and sh:
            s["poster"] = sh["poster_path"] or ""
    b = recap.get("binge")
    if b:
        sh = _show_of(b.get("tmdb_id"), b.get("title"))
        b["backdrop_path"] = (sh and sh["backdrop_path"]) or ""
        b["show_key"] = (sh and sh["show_key"]) or ""
    # Genres de la période : chaque titre distinct compte une fois
    since = int(recap.get("since") or 0)
    rows = [r for r in (rows if rows is not None else udb.history_rows(uid))
            if r["source"] == "play" and (r["watched_at"] or 0) >= since]
    lib_m, lib_e = _h1_library([r["file_path"] for r in rows])
    seen_titles: set = set()
    genre_n: dict = {}
    for r in rows:
        lm, le = lib_m.get(r["file_path"]), lib_e.get(r["file_path"])
        if lm:
            ident, raw = ("m",) + udb.movie_key(lm["tmdb_id"] or r["tmdb_id"], lm["title"] or r["title"]), lm["genres"]
        elif le:
            ident, raw = ("s", tuple(_series_group_keys(le["show_key"]))), le["genres"]
        else:
            continue
        if ident in seen_titles:
            continue
        seen_titles.add(ident)
        for g in _h1_genre_names(raw):
            genre_n[g] = genre_n.get(g, 0) + 1
    n = len(seen_titles) or 1
    recap["top_genres"] = [{"name": g, "count": c, "pct": round(c * 100 / n)}
                           for g, c in sorted(genre_n.items(), key=lambda kv: (-kv[1], kv[0]))[:6]]
    hero = next((s.get("backdrop_path") for s in recap.get("top_series") or [] if s.get("backdrop_path")), "") \
        or next((m.get("backdrop_path") for m in tops if m.get("backdrop_path")), "")
    recap["hero_backdrop"] = hero


# ── YouTube downloads ─────────────────────────────────────────────────────────
from app.core.library_sources import PACKAGED as _CV_PACKAGED
YT_DOWNLOADS = (BASE / "media" / "YouTube") if _CV_PACKAGED else Path(r"D:\CineVault\downloads")
_YT_VIDEO_EXTS = REMUX_EXTS | DIRECT_EXTS | {".mkv", ".mp4", ".avi", ".mov", ".m4v",
                                               ".ts", ".m2ts", ".webm", ".flv", ".wmv"}
_YT_PART_RE = re.compile(r"\.f\d{2,4}(?:-\d+)?\.\w+$|\.temp\.\w+$|\.part$", re.I)


@app.route("/api/youtube-downloads")
def api_youtube_downloads():
    """List video files in D:\\CineVault\\downloads (recursive, one level of subfolders)."""
    files = []
    # Scan root + one level of subdirectories (channel folders)
    # Morceaux d'un téléchargement EN COURS (« … [id].f315.webm », « .temp.mp4 ») : pas
    # encore des vidéos — yt-dlp les fusionne puis les efface.
    def _partial(f) -> bool:
        return bool(_YT_PART_RE.search(f.name))
    from app.core.library_sources import paths as _source_paths
    candidates = []
    for folder in _source_paths("youtube", [str(YT_DOWNLOADS)]):
        try:
            offset=0
            while True:
                page=media_storage.directory(folder,offset)
                candidates.extend(Path(item["path"]) for item in page["entries"])
                if page.get('next_offset') is None: break
                offset=page['next_offset']
        except OSError:
            continue
    for entry in candidates:
        if entry.is_file() and entry.suffix.lower() in _YT_VIDEO_EXTS and not _partial(entry):
            _yt_append(files, entry, channel="")
        elif entry.is_dir():
            for f in entry.iterdir():
                if f.is_file() and f.suffix.lower() in _YT_VIDEO_EXTS and not _partial(f):
                    _yt_append(files, f, channel=entry.name)

    files.sort(key=lambda x: x["modified"], reverse=True)
    return jsonify(files)


def _yt_append(lst: list, f: "Path", channel: str):
    from youtubewatch import metadata_file, video_identity, _published
    meta = metadata_file(f)
    stat = f.stat()
    thumb = None
    for ext in (".jpg", ".webp", ".png", ".jpeg"):
        candidate = f.with_suffix(ext)
        if candidate.exists():
            thumb = str(candidate)
            break
    lst.append({
        "file_path": str(f),
        "title":     meta.get("title") or f.stem,
        "filename":  f.name,
        "channel":   channel,
        "size":      stat.st_size,
        "modified":  stat.st_mtime,
        "thumb":     thumb,
        "yt_id":     video_identity(f, meta),
        "channel_id": meta.get("channel_id") or "",
        "channel_url": meta.get("channel_url") or "",
        "published_at": _published(meta),
        "duration": meta.get("duration") or 0,
    })


@app.route("/api/youtube-downloads/thumb")
def api_youtube_downloads_thumb():
    """Return a thumbnail for a YouTube download (generates via FFmpeg, cached on disk)."""
    path = request.args.get("path", "")
    if not path:
        return abort(400)
    fp = Path(path)
    # La vignette reste dans une source YouTube autorisée, y compris les ajouts.
    try:
        from app.core.library_sources import paths as _source_paths
        resolved=Path(media_storage.realpath(fp))
        roots=[Path(media_storage.realpath(p)) for p in _source_paths('youtube',[str(YT_DOWNLOADS)])]
        if not any(resolved.is_relative_to(root) for root in roots): return abort(403)
    except (ValueError,OSError):
        return abort(403)
    if not media_storage.exists(fp):
        return abort(404)

    # Cache key: hash of the absolute path
    import hashlib as _hl
    cache_dir = BASE / "cache" / "yt_thumbs"
    cache_dir.mkdir(parents=True, exist_ok=True)
    key      = _hl.md5(str(fp.resolve()).encode()).hexdigest()
    cache_fp = cache_dir / f"{key}.jpg"
    fail_fp  = cache_dir / f"{key}.fail"   # marqueur d'échec (anti-spam / anti-retry)

    if not cache_fp.exists():
        # Déjà essayé et échoué (fichier lent/corrompu) → on ne re-tente plus (sinon
        # ffmpeg se relance à CHAQUE requête de l'app → timeouts + erreurs en boucle).
        if fail_fp.exists():
            return abort(404)
        cflags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
        for seek in ("00:00:05", "00:00:01"):
            try:
                subprocess.run(
                    [FFMPEG_PATH, "-y", "-loglevel", "quiet",
                     "-ss", seek, "-i", str(fp),
                     "-vframes", "1", "-q:v", "4",
                     "-vf", "scale=480:-1",
                     str(cache_fp)],
                    capture_output=True, timeout=10, creationflags=cflags,
                )
            except Exception:
                pass   # TimeoutExpired / ffmpeg KO → on n'émet pas de 500
            if cache_fp.exists():
                break
        if not cache_fp.exists():
            try: fail_fp.write_text("1")
            except Exception: pass
            return abort(404)

    return send_file(str(cache_fp), mimetype="image/jpeg",
                     max_age=86400, conditional=True)


# ── Téléchargements YouTube « toujours à jour » (ytdl.py) ──────────────────────
# File unique (un téléchargement à la fois) partagée avec les clips de music.py ;
# yt-dlp mis à jour tout seul chaque jour ; qualité maximale ; rangement par chaîne
# dans YT_DOWNLOADS (la page YouTube les montre dès la fin du téléchargement).
try:
    import ytdl as _ytdl
    _ytdl.configure(video_root=YT_DOWNLOADS, ffmpeg_path=FFMPEG_PATH)
except Exception as _yte:
    _ytdl = None
    print(f"[ytdl] indisponible : {_yte}", flush=True)

try:
    import youtubewatch as _yt_watch
    if _ytdl is not None:
        _yt_watch.configure(BASE / "cache" / "youtube_watch.sqlite", YT_DOWNLOADS, _ytdl)
        _yt_watch.register_routes(app, _get_user, _is_admin)
except Exception as _ywe:
    _yt_watch = None
    print(f"[youtube-watch] indisponible : {_ywe}", flush=True)


def _ytdl_user():
    u = _get_user()
    return u, (u or {}).get("username", "")


@app.route("/api/youtube/search")
def api_youtube_search():
    """Recherche YouTube (sans téléchargement) pour la page YouTube : 12 résultats."""
    u, _name = _ytdl_user()
    if not u:
        return jsonify({"ok": False, "error": "Connexion requise"}), 401
    if _ytdl is None:
        return jsonify({"ok": False, "error": "Téléchargements YouTube indisponibles"}), 503
    q = (request.args.get("q") or "").strip()[:200]
    if len(q) < 2:
        return jsonify({"ok": True, "results": []})
    if _ytdl.is_youtube_url(q):
        vid = _ytdl.video_id(q)
        return jsonify({"ok": True, "results": [{"id": vid, "url": q, "title": q, "channel": "",
                                                 "duration": 0, "views": 0, "live": False,
                                                 "thumb": f"https://i.ytimg.com/vi/{vid}/hqdefault.jpg" if vid else ""}]})
    try:
        return jsonify({"ok": True, "results": _ytdl.search(q, 12)})
    except media_work.Busy as exc:
        return _media_work_busy(exc)
    except Exception as exc:
        print(f"[ytdl] recherche : {ascii(str(exc))[:200]}", flush=True)
        return jsonify({"ok": False, "error": "La recherche YouTube a échoué"}), 502


@app.route("/api/youtube/download", methods=["POST"])
def api_youtube_download():
    """Met une vidéo YouTube (lien, ou recherche → 1er résultat) dans la file :
    téléchargée en qualité max dans YT_DOWNLOADS/<chaîne>/."""
    u, name = _ytdl_user()
    if not u:
        return jsonify({"ok": False, "error": "Connexion requise"}), 401
    if _ytdl is None:
        return jsonify({"ok": False, "error": "Téléchargements YouTube indisponibles"}), 503
    b = request.get_json(silent=True) or {}
    url = (b.get("url") or "").strip()[:500]
    query = (b.get("query") or "").strip()[:200]
    if url and not _ytdl.is_youtube_url(url):
        return jsonify({"ok": False, "error": "Colle un lien YouTube (youtube.com ou youtu.be)"}), 400
    if not url and len(query) < 2:
        return jsonify({"ok": False, "error": "Lien ou recherche manquant"}), 400
    try:
        job = _ytdl.submit("video", user=name, notify_user_id=int(u["id"]), url=url, query=query,
                           title=(b.get("title") or "").strip()[:200] or (query or url),
                           channel=(b.get("channel") or "").strip()[:120])
    except Exception as exc:
        return jsonify({"ok": False, "error": str(exc)}), 429
    return jsonify({"ok": True, "job": job})


@app.route("/api/youtube/jobs")
def api_youtube_jobs():
    """File de téléchargement (vidéos + clips) : les siennes, toutes pour l'admin."""
    u, name = _ytdl_user()
    if not u:
        return jsonify({"ok": False, "error": "Connexion requise"}), 401
    if _ytdl is None:
        return jsonify({"ok": True, "jobs": []})
    admin = _is_admin(u)
    return jsonify({"ok": True, "jobs": _ytdl.jobs(user=name, admin=admin),
                    "parallel": _ytdl.PARALLEL,
                    "ytdlp": _ytdl.update_status() if admin else None})


@app.route("/api/youtube/channel-latest", methods=["POST"])
def api_youtube_channel_latest():
    """Les N DERNIÈRES vidéos d'une chaîne (lien, « @pseudo » ou simple nom) → file de
    téléchargement, qualité max (contrat Y1)."""
    u, name = _ytdl_user()
    if not u:
        return jsonify({"ok": False, "error": "Connexion requise"}), 401
    if _ytdl is None:
        return jsonify({"ok": False, "error": "Téléchargements YouTube indisponibles"}), 503
    b = request.get_json(silent=True) or {}
    q = (b.get("channel") or b.get("query") or "").strip()[:200]
    try:
        count = max(1, min(10, int(b.get("count") or 1)))
    except (TypeError, ValueError):
        count = 1
    if len(q) < 2:
        return jsonify({"ok": False, "error": "Nom ou lien de chaîne manquant"}), 400
    try:
        ch, vids = _ytdl.channel_latest(q, count)
    except Exception as exc:
        print(f"[ytdl] chaine {ascii(q)[:60]} : {ascii(str(exc))[:160]}", flush=True)
        return jsonify({"ok": False, "error": "La chaîne n'a pas pu être lue sur YouTube"}), 502
    if not ch:
        return jsonify({"ok": False, "error": f"Aucune chaîne YouTube trouvée pour « {q} »"}), 404
    if not vids:
        return jsonify({"ok": False, "error": "Aucune vidéo récente sur cette chaîne", "channel": ch}), 404
    jobs, errors = [], []
    for v in vids:
        try:
            jobs.append(_ytdl.submit("video", user=name, url=v["url"], title=v["title"],
                                     channel=v.get("channel") or ch.get("name") or ""))
        except Exception as exc:
            errors.append(str(exc))
    if b.get("follow") is True and _yt_watch is not None and _is_admin(u):
        try:
            _yt_watch._watcher.follow(ch.get("url") or q, ch.get("name") or q)
        except (ValueError, TypeError):
            pass
    return jsonify({"ok": bool(jobs), "channel": ch, "jobs": jobs, "errors": errors[:3]})


@app.route("/api/youtube/jobs/<int:job_id>/cancel", methods=["POST"])
def api_youtube_job_cancel(job_id: int):
    """Annule une tâche en file (ou arrête une tâche en cours) — son auteur ou l'admin."""
    u, name = _ytdl_user()
    if not u:
        return jsonify({"ok": False, "error": "Connexion requise"}), 401
    if _ytdl is None:
        return jsonify({"ok": False}), 503
    ok = _ytdl.cancel(job_id, user=name, admin=_is_admin(u))
    return jsonify({"ok": ok}), (200 if ok else 404)


@app.route("/api/admin/ytdlp", methods=["GET", "POST"])
def api_admin_ytdlp():
    """État de yt-dlp (version, dernière vérification) ; POST = mise à jour immédiate."""
    if not _is_admin(_get_user()):
        return jsonify({"ok": False, "error": "forbidden"}), 403
    if _ytdl is None:
        return jsonify({"ok": False, "error": "indisponible"}), 503
    if request.method == "POST":
        # pip peut prendre 10 à 60 s : en fond, l'admin relit l'état (updating → false)
        threading.Thread(target=lambda: _ytdl.update_now(force=False), daemon=True).start()
        return jsonify({"ok": True, **_ytdl.update_status(), "updating": True})
    return jsonify({"ok": True, **_ytdl.update_status()})


from youtube_session import register as _register_youtube_session
_register_youtube_session(app, _get_user, _is_admin,
    resume=lambda: _yt_watch._watcher.resume_authenticated() if _yt_watch is not None and _yt_watch._watcher else 0)

from library_updates import register as _register_library_updates
_library_updates = _register_library_updates(app, _get_user, BASE / "cache")

from notifications import register as _register_notifications
from notification_targets import resolve as _resolve_notification_target
get_user_db()  # Le schéma des comptes et des demandes précède les déclencheurs personnels.
_notifications = _register_notifications(
    app, _get_user, BASE / "cache" / "users.db", BASE / "cache" / "music.db",
    downloader=_ytdl,
    resolver=lambda user, notice: _resolve_notification_target(
        user, notice, library_index=lambda: _requests_library_index(max_age=0),
        music_db=BASE / "cache" / "music.db", video_root=YT_DOWNLOADS))

from app.core.playback_reports import Reports
_playback_reports = Reports(BASE / 'cache' / 'playback_reports.db')
_playback_reports.register(app, _get_user)

from app.core.viewing_calendar import ViewingCalendar

def _calendar_show_id(key):
    row = get_cache().get_tv_show(key)
    return int(dict(row).get('tmdb_id') or 0) if row else 0

_calendar = ViewingCalendar(BASE / 'cache' / 'users.db', _calendar_show_id,
                           lambda tid: get_tmdb().get_tv_details(tid, max_age=4*3600), _notifications, _lib_allowed)
_calendar.register(app, _get_user)

from app.core.remote_notices import RemoteNotices
_remote_notices = RemoteNotices(_notifications)
_remote_notices.register(app, _get_user)

from video_social import make_catalog_callbacks, register_video_social_routes
from invitations import register_invitation_route
_video_resolve, _video_catalog = make_catalog_callbacks(
    get_cache, _lib_allowed, _get_movies_list, _get_series_list, _library_of_path,
    _user_movie_marks, _annotate_movie, get_user_db, _series_slot_states,
    _series_progress_of, lambda sk: _series_group_idx.get(sk) or (sk,),
)
register_video_social_routes(app, _get_user, _video_resolve, _video_catalog, BASE / 'cache' / 'users.db')
from app.core.playback_handoff import register_playback_handoff


def _resolve_handoff_media(user, kind, raw):
    if _allowed_media_path(raw, "video") is None:
        return None
    return _video_resolve(user, kind, _canonical_media_path(raw))


register_playback_handoff(app, _get_user, _resolve_handoff_media, _devices, _devices_lock, _device_online)
register_invitation_route(app, _get_user,
    lambda user, key: _video_resolve(user, 'movie', key),
    lambda user: _video_catalog(user, 'movie'))

from offline_music_progress import register_offline_music_progress

def _offline_track_exists(track_id):
    from contextlib import closing
    try:
        library = BASE / 'cache' / 'music.db'
        with closing(sqlite3.connect(library.as_uri() + '?mode=ro', uri=True, timeout=1)) as db:
            return bool(db.execute('SELECT 1 FROM tracks WHERE id=?', (track_id,)).fetchone())
    except sqlite3.Error:
        return False

register_offline_music_progress(app, _get_user, BASE / 'cache' / 'users.db', _offline_track_exists)

from release_updates import register_release_updates
register_release_updates(app, BASE / 'dist' / 'releases')


if __name__ == "__main__":
    import sys as _sys
    # Ménage des sessions EXPIRÉES (jetons morts) : au démarrage seulement.
    try:
        _n_purged = get_user_db().purge_expired_sessions()
        if _n_purged:
            print(f"[auth] {_n_purged} session(s) expiree(s) purgee(s)", flush=True)
    except Exception as _pe:
        print(f"[auth] purge des sessions : {_pe}", flush=True)
    # Pré-calcule les fichiers présents (anti-fantômes) + l'index des sagas, en fond.
    threading.Thread(target=lambda: (_migrate_favorites_once(),   # instantané : AVANT le long
                                     _refresh_valid_paths(), _saga_index(), _prefetch_creators(),
                                     _migrate_watched_once()), daemon=True).start()
    # Mesure des définitions réelles : son PROPRE fil, pour que les badges 4K/1080p
    # apparaissent sans attendre la fin de l'enrichissement TMDB (qui peut être long).
    threading.Thread(target=_prefetch_media_quality, daemon=True).start()
    _movie_presence.start()
    prefetch_library()   # scan films + séries au démarrage + affiche le nombre (comme la musique)
    start_segments_worker()   # analyse audio des génériques en fond (intro/fin/post-générique)
    start_autopilot()         # surveille les partages : indexe/enrichit les nouveautés tout seul
    start_housekeeping()      # ménage disque (sauvegardes, vignettes, HLS, caches) toutes les 6 h
    _calendar.start(lambda uid: get_user_db().get_user_by_id(uid))
    _remote_notices.start()
    try:
        from music import start_lyrics_alignment
        # An existing live subtitle model gets priority over optional music
        # preparation. The child also checks free GPU memory before loading.
        def _music_alignment_busy():
            engine = _sys.modules.get('whisper_engine')
            from media_work import playback_active
            return playback_active() or _streams_active() or bool(engine and engine.status().get('loaded'))
        start_lyrics_alignment(busy=_music_alignment_busy)
    except Exception as _mae:
        _log_ascii(f"[music-lyrics] preparation differee : {_mae}")
    try:
        from music import start_music_vinyl_metadata
        start_music_vinyl_metadata()  # public metadata only, resumable; no media downloads
    except Exception as _mve:
        _log_ascii(f"[music-vinyl] preparation differee : {_mve}")
    start_subs_prefetch()     # sous-titres intégrés extraits d'avance (titres en cours, ajouts récents)
    _ensure_added_at_backfill(boot=True)   # dates d'ajout (badge NOUVEAU) depuis la date des fichiers
    # Radio : annuaire en mémoire tout de suite, flux ré-essayés toutes les 6 h, logos en fond.
    if _radio is not None:
        try:
            _radio.start()
        except Exception as _rse:
            print(f"[radio] demarrage : {_rse}", flush=True)
    # Téléchargements YouTube : file + yt-dlp tenu à jour (1re vérification ~3 min après
    # le démarrage), puis les demandes de clip encore en attente partent dans la file.
    if _ytdl is not None:
        _ytdl.start()
        if _yt_watch is not None:
            _yt_watch.start()
        try:
            import clipwatch
            clipwatch.start()  # nouveautés musicales des artistes des clips, état persistant
        except Exception as _cwe:
            print(f"[clip-watch] demarrage differe : {_cwe}", flush=True)
        try:
            from music import _enqueue_pending_requests as _mv_pending
            threading.Timer(150, _mv_pending).start()
        except Exception as _mpe:
            print(f"[ytdl] demandes de clip : {_mpe}", flush=True)
    _port =int(os.environ.get("PORT") or (_sys.argv[1] if len(_sys.argv) > 1 else 5174))
    if _publicip is not None:
        _publicip.start(_port)   # adresse publique relue toutes les 10 min (accès hors maison)

    # ── Serveur : WAITRESS (production) plutôt que le serveur de DÉV Werkzeug ──────
    # Le serveur de dév (app.run) tient mal l'accès À DISTANCE : lent, connexions qui
    # lâchent, streaming vidéo peu fiable sur un réseau distant (latence + concurrence).
    # Waitress = serveur WSGI de production, robuste sur Windows, avec un POOL de threads.
    # (Localement la différence est invisible ; à distance c'est le jour et la nuit.)
    # Échappatoire : CV_DEV_SERVER=1 pour repasser à l'ancien serveur si besoin.
    if os.environ.get("CV_DEV_SERVER") == "1":
        from app.core.server_console import start as _start_console
        _start_console(globals(), _port)
        print(f"[server] Werkzeug (dev) sur 0.0.0.0:{_port}", flush=True)
        from app.core.server_instance import run_development
        run_development(app, _server_listener)
    else:
        try:
            from waitress import create_server as _create_http_server
            from app.core.http_capacity import CapacityDispatcher
            from app.core.server_console import start as _start_console
            _threads = max(4, min(64, int(os.environ.get("CV_THREADS") or 16)))
            _capacity = CapacityDispatcher(interactive=_threads)
            print(f"[server] Waitress sur 0.0.0.0:{_port} — capacités séparées : interface {_threads}, lecture 12, préparation 4, segments 8, événements 32, travaux 4, métadonnées 4, images 6", flush=True)
            _http = _create_http_server(app, sockets=[_server_listener], _dispatcher=_capacity,
                   outbuf_high_watermark=1024 * 1024,  # borne par flux, sans tamponner 16 Mio
                   outbuf_overflow=2 * 1024 * 1024,    # pas de fichiers temporaires de streaming
                   channel_timeout=600,          # laisse le temps aux gros streams / pauses
                   connection_limit=200,          # nb max de connexions simultanées
                   channel_request_lookahead=1,   # détecte les clients SSE déconnectés
                   # Les en-têtes d'un relais doivent parvenir à _behind_proxy, qui s'en
                   # sert pour traiter ses visiteurs comme distants.
                   ident="CineVault", clear_untrusted_proxy_headers=False)
            def _prepare_server_stop():
                # Ne pas attendre les workers occupés par un disque indisponible.
                # Le contrôleur termine ensuite les processus par identité vérifiée.
                _http.close()
                for _channel in list(_http.active_channels.values()):
                    try: _channel.close()
                    except OSError: pass
            _start_console(globals(), _port, _capacity)
            _http.run()
        except ImportError:
            print(f"[server] waitress absent → Werkzeug (dev) sur 0.0.0.0:{_port} "
                  f"(pip install waitress pour un accès distant fiable)", flush=True)
            from app.core.server_instance import run_development
            run_development(app, _server_listener)
