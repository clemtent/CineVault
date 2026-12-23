#!/usr/bin/env python3
"""
Filmly Remote Media Server
===========================
Sert tes films NAS via HTTP.
Conçu pour tourner h24 avec Tailscale (IP fixe, survit aux reboots).

Endpoints:
  GET /api/status                     → santé (sans auth)
  GET /api/movies?token=...           → liste des films (JSON)
  GET /api/stream?path=...&token=...  → streaming vidéo avec Range support
  GET /api/poster/<tmdb_id>?token=... → poster depuis le cache local ou TMDB

Lancer avec :  python remote_server.py
"""

import json
import mimetypes
import secrets
import socket
import sqlite3
from app.core import hidden_subprocess as subprocess
from pathlib import Path
from typing import Generator

from flask import Flask, Response, abort, jsonify, request

# ── Config ────────────────────────────────────────────────────────────────────
_ROOT    = Path(__file__).resolve().parent
_CONFIG  = _ROOT / "remote_config.json"
_DB      = _ROOT / "cache" / "movies.db"

PORT     = 8765
CHUNK    = 1 << 20   # 1 MB par chunk (bon équilibre pour le réseau)

_NAS_SHARES: list[str] = []
_NAS_USER = "utilisateur"
from app.core.api_keys import nas_password  # mot de passe : CV_NAS_PASS ou personal_keys.py, jamais dans le code


def _load_config() -> dict:
    """Charge la config ou en crée une avec un token aléatoire."""
    if _CONFIG.exists():
        return json.loads(_CONFIG.read_text(encoding="utf-8"))
    cfg = {"token": secrets.token_urlsafe(24)}
    _CONFIG.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    return cfg


_cfg   = _load_config()
_TOKEN = _cfg["token"]


def _get_tailscale_ip() -> str | None:
    """Retourne l'IP Tailscale (100.x.x.x) ou None si non installé."""
    try:
        r = subprocess.run(
            ["tailscale", "ip", "--4"],
            capture_output=True, text=True, timeout=5,
        )
        ip = r.stdout.strip()
        if ip and r.returncode == 0:
            return ip
    except Exception:
        pass
    # Fallback : cherche une IP 100.x dans les interfaces réseau
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            addr = info[4][0]
            if addr.startswith("100."):
                return addr
    except Exception:
        pass
    return None


def _get_local_ips() -> list[str]:
    """Retourne les IPs LAN de la machine (excl. 127.x et 169.x)."""
    ips = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            addr = info[4][0]
            if not addr.startswith(("127.", "169.")):
                ips.append(addr)
    except Exception:
        pass
    return list(dict.fromkeys(ips))  # dédoublonne en gardant l'ordre

app = Flask(__name__)


# ── CORS (pour l'app Flutter) ─────────────────────────────────────────────────
@app.after_request
def _cors(resp: Response) -> Response:
    resp.headers["Access-Control-Allow-Origin"]  = "*"
    resp.headers["Access-Control-Allow-Headers"] = "Range, X-Filmly-Token"
    resp.headers["Access-Control-Allow-Methods"] = "GET, OPTIONS"
    return resp


# ── Auth ──────────────────────────────────────────────────────────────────────
def _auth() -> None:
    """Vérifie le token (query param ou header). Lève 401 si invalide."""
    tok = (
        request.args.get("token", "")
        or request.headers.get("X-Filmly-Token", "")
    )
    # compare_digest évite le timing attack
    if not secrets.compare_digest(tok.encode(), _TOKEN.encode()):
        abort(401)


# ── NAS ───────────────────────────────────────────────────────────────────────
def _connect_nas() -> None:
    """S'assure que les partages NAS sont montés (net use)."""
    for share in _NAS_SHARES:
        if Path(share).exists():
            continue
        password = nas_password()
        if not password:
            print(f"[NAS] {share} non monté : aucun mot de passe réseau configuré (CV_NAS_PASS).")
            continue
        try:
            r = subprocess.run(
                ["net", "use", share, password, f"/user:{_NAS_USER}", "/persistent:no"],
                capture_output=True, timeout=20,
            )
            if r.returncode == 0:
                print(f"[NAS] Connecté : {share}")
            elif b"1219" in (r.stdout + r.stderr):
                # Session existante — accès direct en principe OK
                pass
            else:
                print(f"[NAS] Erreur net use ({r.returncode}) : {share}")
        except Exception as exc:
            # TimeoutExpired recopie toute la commande, mot de passe compris : on le masque.
            print(f"[NAS] Exception pour {share} : {str(exc).replace(password, '***')}")


# ── DB helper ─────────────────────────────────────────────────────────────────
def _db() -> sqlite3.Connection:
    conn = sqlite3.connect(str(_DB), check_same_thread=False)
    conn.row_factory = sqlite3.Row
    return conn


# ── Routes ────────────────────────────────────────────────────────────────────

@app.route("/api/status")
def status():
    """Point de santé public (pas d'auth)."""
    return jsonify({"ok": True, "version": "1.0", "port": PORT})


@app.route("/api/movies")
def movies():
    """Retourne la liste complète des films avec leurs métadonnées."""
    _auth()
    conn = _db()
    rows = conn.execute(
        """
        SELECT file_path, title, year, tmdb_id, overview,
               vote_average, runtime, genres, poster_path,
               backdrop_path, director, watch_status,
               user_rating, user_favorite, source_name, filename
        FROM movies
        ORDER BY title
        """
    ).fetchall()
    return jsonify(
        [
            {
                "path":          r["file_path"],
                "title":         r["title"],
                "year":          r["year"],
                "tmdb_id":       r["tmdb_id"],
                "overview":      r["overview"],
                "vote_average":  r["vote_average"],
                "runtime":       r["runtime"],
                "genres":        json.loads(r["genres"] or "[]"),
                "poster_path":   r["poster_path"],
                "backdrop_path": r["backdrop_path"],
                "director":      r["director"],
                "watch_status":  r["watch_status"],
                "user_rating":   r["user_rating"],
                "user_favorite": bool(r["user_favorite"]),
                "source_name":   r["source_name"],
                "filename":      r["filename"],
            }
            for r in rows
        ]
    )


@app.route("/api/stream")
def stream():
    """
    Streaming vidéo avec support HTTP Range (indispensable pour la lecture
    et la navigation dans le film).
    """
    _auth()
    import urllib.parse

    raw_path  = request.args.get("path", "")
    file_path = urllib.parse.unquote(raw_path)

    # Sécurité : on n'autorise que les chemins vers les partages connus
    if not any(file_path.startswith(share) for share in _NAS_SHARES):
        abort(403)

    p = Path(file_path)
    if not p.exists() or not p.is_file():
        # Tente de reconnecter le NAS puis réessaie
        _connect_nas()
        if not p.exists():
            abort(404)

    size = p.stat().st_size
    mime = mimetypes.guess_type(str(p))[0] or "application/octet-stream"

    range_header = request.headers.get("Range", "")
    if range_header:
        # Exemple : "bytes=0-1048575"
        byte_range = range_header.replace("bytes=", "")
        b1, b2    = byte_range.split("-")
        start     = int(b1)
        end       = int(b2) if b2 else size - 1
        length    = end - start + 1

        def _gen_range() -> Generator:
            with open(file_path, "rb") as f:
                f.seek(start)
                remaining = length
                while remaining > 0:
                    data = f.read(min(CHUNK, remaining))
                    if not data:
                        break
                    remaining -= len(data)
                    yield data

        return Response(
            _gen_range(), 206,
            headers={
                "Content-Range":  f"bytes {start}-{end}/{size}",
                "Accept-Ranges":  "bytes",
                "Content-Length": str(length),
                "Content-Type":   mime,
            },
        )

    # Pas de Range → envoi complet
    def _gen_full() -> Generator:
        with open(file_path, "rb") as f:
            while chunk := f.read(CHUNK):
                yield chunk

    return Response(
        _gen_full(), 200,
        headers={
            "Content-Length": str(size),
            "Accept-Ranges":  "bytes",
            "Content-Type":   mime,
        },
    )


@app.route("/api/poster/<int:tmdb_id>")
def poster(tmdb_id: int):
    """
    Retourne le poster du film :
      1. Depuis le cache local SQLite (si déjà téléchargé par le PC)
      2. Sinon redirige vers TMDB
    """
    _auth()
    try:
        conn = _db()
        # Cherche dans le cache images local
        img = conn.execute(
            "SELECT data FROM images WHERE url LIKE ?",
            (f"%w500%{tmdb_id}%",),
        ).fetchone()
        if img and img["data"]:
            return Response(bytes(img["data"]), mimetype="image/jpeg")

        # Fallback : redirect vers TMDB
        row = conn.execute(
            "SELECT poster_path FROM movies WHERE tmdb_id=?", (tmdb_id,)
        ).fetchone()
        if row and row["poster_path"]:
            return Response(
                status=302,
                headers={"Location": f"https://image.tmdb.org/t/p/w500{row['poster_path']}"},
            )
    except Exception as exc:
        print(f"[poster] Erreur : {exc}")
    abort(404)


# ── Main ──────────────────────────────────────────────────────────────────────
if __name__ == "__main__":
    ts_ip     = _get_tailscale_ip()
    local_ips = _get_local_ips()

    print("=" * 60)
    print("  Filmly Remote Media Server")
    print(f"  Token : {_TOKEN}")
    print(f"  DB    : {_DB}")
    print("="* 60)

    if ts_ip:
        print(f"\n  ✓ Tailscale détecté")
        print(f"    URL distante (STABLE) : http://{ts_ip}:{PORT}")
        print(f"    → Copie cette URL dans Filmly > Paramètres > Accès distant")
    else:
        print("\n  ✗ Tailscale non détecté (installe-le pour une URL fixe)")
        print("    Télécharge : https://tailscale.com/download")

    if local_ips:
        print(f"\n  Accès LAN (réseau local uniquement) :")
        for ip in local_ips:
            print(f"    http://{ip}:{PORT}")

    print()
    if not _DB.exists():
        print("[WARN] Base de données introuvable. Lance d'abord CinéVault.")
        print(f"       Chemin attendu : {_DB}")
        print()

    _connect_nas()
    # Écoute sur toutes les interfaces : LAN + Tailscale + localhost
    app.run(host="0.0.0.0", port=PORT, threaded=True)
