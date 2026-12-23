"""Session YouTube facultative, importée explicitement par un administrateur."""
from http.cookiejar import MozillaCookieJar, LoadError
import io
import os
from pathlib import Path
import threading
import time
import uuid
import warnings

_lock = threading.RLock()
_path = Path(__file__).resolve().parent / "cache" / "youtube-session.cookies.txt"
MAX_BYTES = 512 * 1024


def path():
    return Path(os.environ.get("CV_YTDLP_COOKIEFILE") or _path)


def options():
    p = path()
    return {"cookiefile":str(p)} if p.is_file() else {}


def status():
    p = path()
    return {"configured":p.is_file(), "updated_at":p.stat().st_mtime if p.is_file() else 0}


def save(text):
    if not isinstance(text, str) or len(text.encode("utf-8")) > MAX_BYTES:
        raise ValueError("Le fichier de session doit faire moins de 512 Ko.")
    jar = MozillaCookieJar()
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            jar._really_load(io.StringIO(text.lstrip("\ufeff")), "session", True, True)
    except (LoadError, ValueError, OSError, IndexError) as exc:
        raise ValueError("Choisis un export de cookies au format Netscape pour youtube.com.") from exc
    cookies = list(jar)
    if not cookies or any(c.domain.lstrip(".").lower() != "youtube.com" and not c.domain.lstrip(".").lower().endswith(".youtube.com") for c in cookies):
        raise ValueError("Exporte uniquement les cookies de youtube.com, puis importe ce fichier.")
    if not any(c.expires is None or c.expires > time.time() for c in cookies):
        raise ValueError("Cette session a expiré. Exporte une nouvelle session YouTube.")
    # Le texte et les valeurs de cookies ne sont jamais renvoyés ni journalisés.
    with _lock:
        target = path()
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = target.with_name(target.name + "." + uuid.uuid4().hex + ".tmp")
        try:
            with temporary.open("x", encoding="utf-8", newline="\n") as stream:
                stream.write(text.lstrip("\ufeff").replace("\r\n", "\n"))
            os.chmod(temporary, 0o600)
            os.replace(temporary, target)
        finally:
            temporary.unlink(missing_ok=True)


def register(app, get_user, is_admin, resume=None):
    from flask import jsonify, request

    @app.route("/api/admin/youtube-session", methods=["GET", "POST", "DELETE"])
    def youtube_auth_session():
        if not is_admin(get_user()):
            return jsonify({"ok":False, "error":"Accès administrateur requis"}), 403
        resumed = 0
        try:
            if request.method == "POST":
                if request.content_length and request.content_length > MAX_BYTES * 2:
                    return jsonify({"ok":False, "error":"Fichier de session trop volumineux"}), 413
                save((request.get_json(silent=True) or {}).get("cookies"))
                if resume:
                    resumed = resume()
            elif request.method == "DELETE":
                with _lock:
                    path().unlink(missing_ok=True)
            response = jsonify({"ok":True, **status(), "resumed":resumed})
            response.headers["Cache-Control"] = "private, no-store"
            return response
        except ValueError as exc:
            return jsonify({"ok":False, "error":str(exc)}), 400
        except OSError:
            return jsonify({"ok":False, "error":"Impossible d’enregistrer la session sur le serveur."}), 503
