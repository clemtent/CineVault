"""Chaînes YouTube : nouveautés persistantes et cinq dernières vidéos en qualité maximale.

Aucune activité à l'import. Le serveur configure les routes puis lance explicitement start().
Les téléchargements utilisent exclusivement la file ytdl existante, partagée avec les clips.
"""
from __future__ import annotations
from media_work import Busy
from download_errors import describe as download_error

from contextlib import closing
import datetime as dt
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sqlite3
import threading
import time
import unicodedata
from urllib.parse import urlparse
import urllib.request
import xml.etree.ElementTree as ET

_VIDEO = re.compile(r"[A-Za-z0-9_-]{11}\Z")
_CHANNEL = re.compile(r"UC[A-Za-z0-9_-]{22}\Z")
_PART = re.compile(r"(?:\.f\d+|\.temp|\.part|\.frag\d+)\.", re.I)
_EXTS = {".mp4", ".mkv", ".webm", ".avi", ".mov", ".m4v"}
_wake = threading.Event()
_thread = None
_watcher = None


def _norm(value):
    return "".join(c for c in unicodedata.normalize("NFKD", str(value)).casefold() if c.isalnum())


def _image(value):
    parsed = urlparse(str(value or ""))
    return str(value) if parsed.scheme == "https" and parsed.hostname in {
        "yt3.googleusercontent.com", "yt3.ggpht.com", "i.ytimg.com"} else ""


def metadata_file(path):
    """Métadonnées compactes du téléchargement, sans informations techniques privées."""
    path = Path(path)
    for sidecar in (path.with_suffix(".cv.json"), path.with_suffix(".info.json")):
        try:
            if sidecar.stat().st_size <= 2 * 1024 * 1024:
                value = json.loads(sidecar.read_text(encoding="utf-8"))
                if isinstance(value, dict):
                    return value
        except (OSError, ValueError):
            pass
    return {}


def video_files(root):
    """Même périmètre que la bibliothèque : racine et un niveau de dossiers, sans fragments."""
    root = Path(root)
    if not root.is_dir():
        return []
    out = []
    for entry in root.iterdir():
        if entry.is_symlink():
            continue
        if entry.is_file():
            candidates = [entry]
        elif entry.is_dir():
            try:
                candidates = list(entry.iterdir())
            except OSError:
                continue
        else:
            continue
        for path in candidates:
            if path.is_file() and not path.is_symlink() and path.suffix.lower() in _EXTS and not _PART.search(path.name):
                out.append(path)
    return out


def video_identity(path, metadata=None):
    meta = metadata if metadata is not None else metadata_file(path)
    vid = str(meta.get("id") or "")
    if not _VIDEO.fullmatch(vid):
        match = re.search(r"\[([A-Za-z0-9_-]{11})\]$", Path(path).stem)
        vid = match[1] if match else ""
    return vid


def _published(info):
    stamp = info.get("timestamp") or info.get("release_timestamp") or 0
    if stamp:
        try:
            value = float(stamp)
            if math.isfinite(value) and value > 0:
                return value
        except (TypeError, ValueError):
            pass
    try:
        return dt.datetime.strptime(info.get("upload_date", ""), "%Y%m%d").replace(tzinfo=dt.timezone.utc).timestamp()
    except (TypeError, ValueError):
        return 0


def save_metadata(path, info):
    """Petit fichier voisin du MP4 pour conserver la chaîne et la vraie date de publication."""
    data = {key: info.get(key) for key in ("id", "title", "channel", "channel_id", "channel_url",
            "upload_date", "timestamp", "release_timestamp", "duration") if info.get(key) is not None}
    target = Path(path).with_suffix(".cv.json")
    temporary = target.with_suffix(".json.tmp")
    temporary.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    temporary.replace(target)


class YoutubeSource:
    def __init__(self, downloader):
        self.downloader = downloader

    def latest(self, query):
        import yt_dlp
        channel = self.downloader.resolve_channel(query)
        if not channel:
            raise ValueError("Chaîne introuvable. Utilise son @pseudo ou son lien exact.")
        opts = self.downloader.base_opts() | {"extract_flat": "in_playlist", "skip_download": True,
            "playlistend": 20, "socket_timeout": 25, "retries": 1, "extractor_retries": 1}
        with self.downloader.YoutubeDL(opts) as ydl:
            info = ydl.extract_info(channel["url"].rstrip("/") + "/videos", download=False) or {}
        cid = info.get("channel_id") or info.get("id") or ""
        if not _CHANNEL.fullmatch(cid):
            raise ValueError("Identité de chaîne non vérifiée. Utilise son lien YouTube.")
        avatars = [t for t in info.get("thumbnails", []) if _image(t.get("url")) and
                   ("avatar" in str(t.get("id", "")) or
                    t.get("width") and t.get("height") and .8 <= t["width"] / t["height"] <= 1.2)]
        avatar = max(avatars, key=lambda t: t.get("width") or 0, default={}).get("url", "")
        meta = {"id": cid, "name": info.get("channel") or info.get("uploader") or info.get("title") or query,
                "url": "https://www.youtube.com/channel/" + cid,
                "handle": info.get("uploader_id") or "", "avatar": _image(avatar)}
        dates = {}
        try:
            request = urllib.request.Request("https://www.youtube.com/feeds/videos.xml?channel_id="+cid,
                                             headers={"User-Agent": "CineVault/1.0"})
            with urllib.request.urlopen(request, timeout=15) as response:
                raw = response.read(1024*1024+1)
            if len(raw) <= 1024*1024:
                ns = {"a": "http://www.w3.org/2005/Atom", "yt": "http://www.youtube.com/xml/schemas/2015"}
                for entry in ET.fromstring(raw).findall("a:entry", ns):
                    vid, stamp = entry.findtext("yt:videoId", "", ns), entry.findtext("a:published", "", ns)
                    if _VIDEO.fullmatch(vid) and stamp:
                        dates[vid] = dt.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
        except (OSError, ValueError, ET.ParseError):
            pass  # L'ordre de l'onglet Vidéos reste exploitable sans inventer une date.
        videos = []
        for item in info.get("entries") or []:
            if not item or not _VIDEO.fullmatch(str(item.get("id") or "")):
                continue
            if item.get("live_status") in {"is_live", "is_upcoming", "post_live"} or item.get("was_live") or "/shorts/" in str(item.get("url") or ""):
                continue
            duration = max(0, int(item.get("duration") or 0))
            if duration > self.downloader.MAX_VIDEO_S:
                continue
            videos.append({"id": item["id"], "title": str(item.get("title") or "Vidéo")[:300],
                           "duration": duration, "published": _published(item) or dates.get(item["id"], 0)})
            if len(videos) == 10:
                break
        return meta, videos


class YoutubeWatch:
    def __init__(self, db, root, downloader, source=None, clock=time.time):
        self.db, self.root, self.downloader = Path(db), Path(root), downloader
        self.source, self.clock = source or YoutubeSource(downloader), clock
        self.lock = threading.RLock()
        self.checking = ""
        self.db.parent.mkdir(parents=True, exist_ok=True)
        with closing(self.connect()) as c, c:
            c.executescript("""
              CREATE TABLE IF NOT EXISTS channels(key TEXT PRIMARY KEY,name TEXT,query TEXT,folder TEXT DEFAULT '',
                enabled INTEGER DEFAULT 1,metadata TEXT DEFAULT '{}',last_check REAL DEFAULT 0,
                next_check REAL DEFAULT 0,error TEXT DEFAULT '',initialized INTEGER DEFAULT 0);
              CREATE TABLE IF NOT EXISTS videos(id TEXT PRIMARY KEY,channel_key TEXT,title TEXT,published REAL,
                duration INTEGER,state TEXT,attempts INTEGER DEFAULT 0,job_id INTEGER DEFAULT 0,
                retry_at REAL DEFAULT 0,error TEXT DEFAULT '',owner TEXT DEFAULT 'auto-youtube');
              CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT);
              CREATE INDEX IF NOT EXISTS due_channels ON channels(next_check);
            """)
            if "manual_owner" not in {r[1] for r in c.execute("PRAGMA table_info(channels)")}:
                c.execute("ALTER TABLE channels ADD COLUMN manual_owner TEXT DEFAULT ''")

    def connect(self):
        c = sqlite3.connect(self.db, timeout=15)
        c.row_factory = sqlite3.Row
        return c

    def enabled(self, c):
        row = c.execute("SELECT value FROM settings WHERE key='enabled'").fetchone()
        return row[0] == "1" if row else os.environ.get("CV_YOUTUBE_WATCH", "1") != "0"

    def follow(self, query, name="", folder=""):
        query = str(query or "").strip()[:500]
        if len(query) < 2 or "://" in query and not self.downloader.is_youtube_url(query):
            raise ValueError("Indique une chaîne YouTube, son @pseudo ou son lien.")
        key = hashlib.sha256(query.casefold().rstrip("/").encode()).hexdigest()[:24]
        with closing(self.connect()) as c, c:
            c.execute("INSERT OR IGNORE INTO channels(key,name,query,folder) VALUES(?,?,?,?)",
                      (key, name or query, query, folder))
        _wake.set()
        return key

    def discover(self):
        """Les dossiers ajoutés ultérieurement rejoignent aussi le suivi ; aucun appel réseau ici."""
        if not self.root.is_dir():
            return
        for folder in self.root.iterdir():
            if not folder.is_dir() or folder.is_symlink() or _norm(folder.name) in {"autres", "divers", "youtube", "cache"}:
                continue
            with closing(self.connect()) as c:
                if c.execute("SELECT 1 FROM channels WHERE folder=?", (folder.name,)).fetchone():
                    continue
            sample = next((p for p in folder.iterdir() if p.suffix.lower() in _EXTS and not _PART.search(p.name)), None)
            if not sample:
                continue
            meta = metadata_file(sample)
            query = meta.get("channel_url") or folder.name
            with closing(self.connect()) as c, c:
                match = next((r for r in c.execute("SELECT key,name,metadata FROM channels WHERE folder=''")
                              if _norm(r["name"]) == _norm(folder.name) or
                              meta.get("channel_id") and json.loads(r["metadata"]).get("id") == meta["channel_id"]), None)
                if match:
                    c.execute("UPDATE channels SET folder=? WHERE key=?", (folder.name, match["key"]))
                    continue
            try:
                self.follow(query, meta.get("channel") or folder.name, folder.name)
            except ValueError:
                continue

    def available(self):
        return {vid for p in video_files(self.root) if (vid := video_identity(p))}

    def check(self, key):
        with closing(self.connect()) as c:
            row = c.execute("SELECT * FROM channels WHERE key=?", (key,)).fetchone()
        if row is None:
            raise ValueError("Chaîne inconnue")
        self.checking = row["name"]
        try:
            meta, items = self.source.latest(row["query"])
            # Un nom de dossier ambigu ne suffit pas à autoriser une autre chaîne.
            if row["folder"] and not self.downloader.is_youtube_url(row["query"]) and not str(row["query"]).startswith("@") and _norm(row["folder"]) not in {_norm(meta["name"]), _norm(meta.get("handle", ""))}:
                raise ValueError("Confirme cette chaîne avec son @pseudo ou son lien exact.")
            have = self.available()
            with closing(self.connect()) as c, c:
                known = {r[0] for r in c.execute("SELECT id FROM videos WHERE channel_key=?", (key,))}
                reached_known = False
                planned = []
                for index, item in enumerate(items):
                    if item["id"] in known:
                        reached_known = True
                    new_release = bool(row["initialized"] and not reached_known)
                    manual = bool(row["manual_owner"] and index < 5)
                    state = "have" if item["id"] in have else "pending" if manual or (new_release or not row["initialized"] and index < 5) and row["enabled"] else "suggested"
                    planned.append((item, state))
                # Le rang d'insertion conserve aussi l'ordre du flux quand YouTube omet une date.
                for item, state in reversed(planned):
                    c.execute("INSERT OR IGNORE INTO videos(id,channel_key,title,published,duration,state,owner) VALUES(?,?,?,?,?,?,?)",
                              (item["id"], key, item["title"], item["published"], item["duration"], state, row["manual_owner"] or "auto-youtube"))
                    if row["manual_owner"] and state == "pending":
                        c.execute("UPDATE videos SET state='pending',owner=?,retry_at=0 WHERE id=? AND state NOT IN ('have','queued')", (row["manual_owner"], item["id"]))
                    if item["id"] in have:
                        c.execute("UPDATE videos SET state='have',error='' WHERE id=?", (item["id"],))
                c.execute("UPDATE channels SET name=?,metadata=?,last_check=?,next_check=?,initialized=1,error='',manual_owner='' WHERE key=?",
                          (meta["name"], json.dumps(meta), self.clock(), self.clock() + 1800, key))
        except Busy:
            with closing(self.connect()) as c, c:
                c.execute("UPDATE channels SET next_check=? WHERE key=?", (self.clock()+5, key))
            raise
        except Exception as exc:
            with closing(self.connect()) as c, c:
                c.execute("UPDATE channels SET next_check=?,error=? WHERE key=?", (self.clock()+1800, str(exc)[:250], key))
            raise
        finally:
            self.checking = ""

    def queue(self):
        have, jobs = self.available(), self.downloader.jobs(admin=True, limit=1000)
        by_id = {j["id"]: j for j in jobs}
        busy = sum(j["status"] in {"queued", "running"} for j in jobs)
        with closing(self.connect()) as c, c:
            for row in c.execute("SELECT * FROM videos WHERE state='queued'").fetchall():
                job = by_id.get(row["job_id"])
                if row["id"] in have or job and job.get("key", job.get("yt_id") or self.downloader.video_id(job.get("url", ""))) == row["id"] and job["status"] == "done":
                    state, error = "have", ""
                elif job and self.downloader.video_id(job.get("url", "")) == row["id"] and job["status"] in {"queued", "running"}:
                    continue
                elif job and self.downloader.video_id(job.get("url", "")) == row["id"] and job["status"] == "cancelled":
                    state, error = "cancelled", "Annulé"
                else:
                    state = "pending" if row["attempts"] < 3 else "error"
                    failure = download_error((job or {}).get("error") or "Téléchargement interrompu")
                    error = failure["message"]
                    if not failure["retryable"]:
                        state = "error"  # Une connexion doit être fournie avant toute nouvelle tentative.
                delay = 3600 if download_error(error)["code"] == "rate_limited" else 600
                c.execute("UPDATE videos SET state=?,error=?,retry_at=? WHERE id=?", (state, error, self.clock()+delay, row["id"]))
            for row in c.execute("SELECT v.*,c.name,c.enabled FROM videos v JOIN channels c ON c.key=v.channel_key WHERE v.state='pending' AND v.retry_at<=? ORDER BY v.published DESC,v.rowid DESC", (self.clock(),)).fetchall():
                if row["id"] in have:
                    c.execute("UPDATE videos SET state='have',error='' WHERE id=?", (row["id"],))
                    continue
                if busy >= 6 or row["owner"] == "auto-youtube" and (not self.enabled(c) or not row["enabled"]):
                    continue
                try:
                    job = self.downloader.submit("video", user=row["owner"], url="https://www.youtube.com/watch?v="+row["id"],
                        yt_id=row["id"], title=row["title"], channel=row["name"])
                except Exception:
                    break  # La file manuelle est pleine : les demandes restent persistantes.
                c.execute("UPDATE videos SET state='queued',attempts=attempts+1,job_id=?,error='' WHERE id=?", (job["id"], row["id"]))
                busy += 1

    def resume_authenticated(self):
        """Réarme seulement les vidéos de la veille bloquées sur la connexion YouTube."""
        count = 0
        with closing(self.connect()) as c, c:
            for row in c.execute("SELECT id,error FROM videos WHERE state IN ('error','pending')").fetchall():
                if download_error(row["error"])["code"] == "youtube_auth":
                    c.execute("UPDATE videos SET state='pending',attempts=0,retry_at=0,error='' WHERE id=?", (row["id"],))
                    count += 1
        _wake.set()
        return count

    def tick(self, allow_background=True):
        if not self.lock.acquire(blocking=False):
            return
        try:
            if allow_background:
                self.discover()
            self.queue()
            with closing(self.connect()) as c:
                row = c.execute("SELECT key FROM channels WHERE next_check<=? AND (? OR manual_owner!='') ORDER BY next_check,rowid LIMIT 1", (self.clock(), allow_background)).fetchone()
            if row:
                try:
                    self.check(row[0])
                except Exception as exc:
                    print("[youtube-watch] " + str(exc)[:180], flush=True)
                self.queue()
        finally:
            self.lock.release()

    def snapshot(self):
        have = self.available()
        busy = {self.downloader.video_id(job.get("url", "")) for job in self.downloader.jobs(admin=True, limit=1000)
                if job["status"] in {"queued", "running"}}
        with closing(self.connect()) as c:
            channels = []
            for row in c.execute("SELECT * FROM channels ORDER BY name COLLATE NOCASE"):
                meta = json.loads(row["metadata"])
                channels.append({"key": row["key"], "name": row["name"], "folder": row["folder"], "enabled": bool(row["enabled"]),
                    "avatar": _image(meta.get("avatar")), "channel_id": meta.get("id", ""), "url": meta.get("url", ""),
                    "last_check": row["last_check"], "error": row["error"], "ready": bool(row["initialized"])})
            videos = [dict(row) for row in c.execute("SELECT v.id,v.channel_key,v.title,v.published,v.duration,v.state,v.error,c.last_check AS discovered_at FROM videos v JOIN channels c ON c.key=v.channel_key ORDER BY v.published DESC,v.rowid DESC LIMIT 500")]
            for video in videos:
                if video["id"] in have:
                    video["state"] = "have"
                elif video["id"] in busy:
                    video["state"] = "queued"
                elif video["state"] == "have":
                    video["state"] = "archived"  # Supprimée du disque : ne pas la retélécharger sans demande.
            return {"ok": True, "channels": channels, "latest": videos, "enabled": self.enabled(c), "checking": self.checking,
                    "initial_count": 5, "interval_minutes": 30, "server_ready": bool(self.downloader._cfg.get("started")),
                    "pending": c.execute("SELECT COUNT(*) FROM videos WHERE state IN ('queued','pending')").fetchone()[0]}


def configure(db, root, downloader):
    global _watcher
    _watcher = YoutubeWatch(db, root, downloader)
    return _watcher


def start():
    global _thread
    if _thread is not None or _watcher is None or os.environ.get("CV_NO_AUTOPILOT") == "1":
        return
    def run():
        import media_work
        time.sleep(15)
        while True:
            try:
                if _watcher.downloader._cfg.get("started"):
                    _watcher.tick(allow_background=not media_work.playback_active())
            except Exception as exc:
                print("[youtube-watch] suivi différé : " + str(exc)[:180], flush=True)
            _wake.wait(15)
            _wake.clear()
    _thread = threading.Thread(target=run, name="youtube-watch", daemon=True)
    _thread.start()


def register_routes(app, get_user, is_admin):
    from flask import jsonify, request

    @app.route("/api/youtube/library")
    def youtube_library():
        user = get_user()
        if not user:
            return jsonify({"error": "Connexion requise"}), 401
        return jsonify(_watcher.snapshot() | {"can_manage": bool(is_admin(user))})

    @app.route("/api/youtube/follow", methods=["POST"])
    def youtube_follow():
        user = get_user()
        if not user or not is_admin(user):
            return jsonify({"error": "Administrateur requis"}), 403
        body = request.get_json(silent=True) or {}
        if not isinstance(body, dict):
            return jsonify({"error": "Objet JSON requis"}), 400
        try:
            query = body.get("channel")
            if body.get("key"):
                query = str(query or "").strip()[:500]
                if len(query) < 2 or "://" in query and not _watcher.downloader.is_youtube_url(query):
                    raise ValueError("Indique le lien ou le @pseudo de cette chaîne.")
                with closing(_watcher.connect()) as c, c:
                    key = str(body["key"])
                    if not c.execute("UPDATE channels SET query=?,next_check=0,error='' WHERE key=?", (query, key)).rowcount:
                        raise ValueError("Chaîne inconnue")
                _wake.set()
            else:
                key = _watcher.follow(query)
        except (ValueError, TypeError) as exc:
            return jsonify({"error": str(exc)}), 400
        return jsonify({"ok": True, "key": key}), 202

    @app.route("/api/youtube/watch", methods=["POST"])
    def youtube_watch():
        user = get_user()
        if not user or not is_admin(user):
            return jsonify({"error": "Administrateur requis"}), 403
        body = request.get_json(silent=True) or {}
        if not isinstance(body, dict):
            return jsonify({"error": "Objet JSON requis"}), 400
        if not isinstance(body.get("enabled"), bool):
            return jsonify({"error": "enabled doit être un booléen"}), 400
        with closing(_watcher.connect()) as c, c:
            if body.get("key"):
                if not c.execute("UPDATE channels SET enabled=? WHERE key=?", (int(body["enabled"]), str(body["key"]))).rowcount:
                    return jsonify({"error": "Chaîne inconnue"}), 404
            else:
                c.execute("INSERT OR REPLACE INTO settings(key,value) VALUES('enabled',?)", ("1" if body["enabled"] else "0",))
        _wake.set()
        return jsonify({"ok": True})

    @app.route("/api/youtube/refresh", methods=["POST"])
    def youtube_refresh():
        user = get_user()
        if not user or not is_admin(user):
            return jsonify({"error": "Administrateur requis"}), 403
        with closing(_watcher.connect()) as c, c:
            c.execute("UPDATE channels SET next_check=0 WHERE next_check>0")
        _wake.set()
        return jsonify({"ok": True}), 202

    @app.route("/api/youtube/channels/<key>/download", methods=["POST"])
    def youtube_channel_download(key):
        user = get_user()
        if not user:
            return jsonify({"error": "Connexion requise"}), 401
        have = _watcher.available()
        with closing(_watcher.connect()) as c, c:
            if not c.execute("SELECT 1 FROM channels WHERE key=?", (key,)).fetchone():
                return jsonify({"error": "Chaîne inconnue"}), 404
            rows = c.execute("SELECT * FROM videos WHERE channel_key=? ORDER BY published DESC,rowid DESC LIMIT 5", (key,)).fetchall()
            jobs = []
            for row in rows:
                if row["id"] in have:
                    continue
                try:
                    job = _watcher.downloader.submit("video", user=user.get("username", ""), url="https://www.youtube.com/watch?v="+row["id"], yt_id=row["id"], title=row["title"])
                except Exception as exc:
                    return jsonify({"ok": False, "error": str(exc), "jobs": jobs}), 429
                jobs.append(job)
                c.execute("UPDATE videos SET state='queued',job_id=?,owner=?,attempts=attempts+1,error='' WHERE id=?", (job["id"], user.get("username", ""), row["id"]))
            if not rows:
                c.execute("UPDATE channels SET next_check=0,manual_owner=? WHERE key=?", (user.get("username", ""), key))
        _wake.set()
        return jsonify({"ok": True, "jobs": jobs, "checking": not bool(rows)}), 202
