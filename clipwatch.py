"""Nouveaux clips des artistes de la vidéothèque, via la file manuelle ytdl.

État dans music.db : premier passage = référence, jamais de rattrapage massif.
Import sans activité ; seul start(), appelé par le vrai serveur, lance le suivi.
"""
from __future__ import annotations
from media_work import Busy

import datetime as dt
from contextlib import closing
import os
import re
import shutil
import threading
import time
import urllib.request
import xml.etree.ElementTree as ET

_CHANNEL = re.compile(r"UC[A-Za-z0-9_-]{22}\Z")
_VIDEO = re.compile(r"[A-Za-z0-9_-]{11}\Z")
_singleton = None
_start_lock = threading.Lock()
_thread = None


def _artist_channel(channel, artist, music):
    key = music._clip_akey(artist)
    name = music._clip_akey(channel)
    return bool(len(key) >= 2 and name in {
        key, key + "vevo", key + "official", key + "officiel", key + "music",
        key + "officialchannel", key + "officialmusic", "official" + key})


class YoutubeSource:
    def __init__(self, music, downloader):
        self.music, self.downloader = music, downloader

    def trusted(self, channel, artist):
        return _artist_channel(channel, artist, self.music)

    def metadata(self, video_id):
        import yt_dlp
        with self.downloader.YoutubeDL(self.downloader.base_opts() | {
            "skip_download": True, "noplaylist": True, "socket_timeout": 20,
            "retries": 1, "extractor_retries": 1}) as ydl:
            return ydl.extract_info("https://www.youtube.com/watch?v=" + video_id, download=False) or {}

    def channel(self, artist):
        for item in self.downloader.search(artist + " official music video", 10):
            if not self.trusted(item.get("channel", ""), artist):
                continue
            info = self.metadata(item["id"])
            cid = info.get("channel_id", "")
            if _CHANNEL.fullmatch(cid) and self.trusted(info.get("channel", ""), artist):
                return cid
        return ""

    def latest(self, channel_id):
        if not _CHANNEL.fullmatch(channel_id):
            raise ValueError("Identifiant de chaîne invalide")
        req = urllib.request.Request("https://www.youtube.com/feeds/videos.xml?channel_id=" + channel_id,
                                     headers={"User-Agent": "CineVault/1.0"})
        with urllib.request.urlopen(req, timeout=20) as response:
            raw = response.read(1024 * 1024 + 1)
        if len(raw) > 1024 * 1024:
            raise ValueError("Flux de chaîne trop volumineux")
        ns = {"a": "http://www.w3.org/2005/Atom", "yt": "http://www.youtube.com/xml/schemas/2015"}
        root = ET.fromstring(raw)
        out = []
        for entry in root.findall("a:entry", ns)[:30]:
            vid = entry.findtext("yt:videoId", "", ns)
            stamp = entry.findtext("a:published", "", ns)
            if not _VIDEO.fullmatch(vid) or not stamp:
                continue
            published = dt.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
            out.append({"id": vid, "published": published, "title": entry.findtext("a:title", "", ns)})
        return out


def music_video(info, artist, channel_id, music):
    """Validation stricte AVANT la file : aucun audio, paroles, live ou faux clip."""
    import clipsuggest
    title = music._clip_norm(info.get("title") or "")
    return bool(info.get("channel_id") == channel_id
                and _artist_channel(info.get("channel") or "", artist, music)
                and clipsuggest._YT_OFFICIAL.search(title)
                and not clipsuggest._YT_BAD.search(title)
                and not str(info.get("channel") or "").lower().endswith("- topic")
                and (info.get("live_status") or "not_live") == "not_live"
                and not info.get("was_live")
                and info.get("availability") not in {"private", "premium_only", "subscriber_only", "needs_auth"}
                and 60 <= float(info.get("duration") or 0) <= 900
                and (not info.get("categories") or "Music" in info["categories"]))


class ClipWatch:
    USER = "automatique-clips"

    def __init__(self, music, downloader, source=None, clock=time.time):
        self.music, self.downloader, self.clock = music, downloader, clock
        self.source = source or YoutubeSource(music, downloader)
        self.lock = threading.Lock()
        self.state = "démarrage"
        with closing(self.music._conn()) as c, c:
            c.executescript("""
                CREATE TABLE IF NOT EXISTS clip_watch_artists(
                    mk TEXT PRIMARY KEY, artist TEXT, since REAL NOT NULL, channel TEXT DEFAULT '',
                    next_check REAL DEFAULT 0, last_check REAL DEFAULT 0, error TEXT DEFAULT '');
                CREATE TABLE IF NOT EXISTS clip_watch_items(
                    yt_id TEXT PRIMARY KEY, mk TEXT, artist TEXT, title TEXT, published REAL,
                    state TEXT, attempts INTEGER DEFAULT 0, retry_at REAL DEFAULT 0,
                    queued_at REAL DEFAULT 0, job_id INTEGER, error TEXT DEFAULT '');
                CREATE TABLE IF NOT EXISTS clip_watch_settings(key TEXT PRIMARY KEY, value TEXT);
                CREATE INDEX IF NOT EXISTS ix_clip_watch_due ON clip_watch_artists(next_check);
                CREATE INDEX IF NOT EXISTS ix_clip_watch_pending ON clip_watch_items(state,retry_at);
            """)

    def enabled(self, c):
        row = c.execute("SELECT value FROM clip_watch_settings WHERE key='enabled'").fetchone()
        return os.environ.get("CV_CLIP_AUTOWATCH", "1") != "0" and (not row or row[0] != "0")

    def sync_artists(self, c):
        now = self.clock()
        artists = {}
        for row in c.execute("SELECT DISTINCT artist,primary_artist,merge_key FROM videos"):
            name = (row["primary_artist"] or self.music._primary(row["artist"] or "")).strip()
            mk = row["merge_key"] or self.music._merge_key(name)
            if len(mk) >= 2 and mk not in self.music._CLIP_NO_ARTIST and name:
                artists[mk] = name
        c.executemany("INSERT OR IGNORE INTO clip_watch_artists(mk,artist,since) VALUES(?,?,?)",
                      [(mk, name, now) for mk, name in artists.items()])
        c.executemany("UPDATE clip_watch_artists SET artist=? WHERE mk=?", [(name, mk) for mk, name in artists.items()])
        c.commit()
        return artists

    def reconcile(self, c):
        for row in c.execute("SELECT * FROM clip_watch_items WHERE state='queued'").fetchall():
            if self.music._clip_lookup(url="https://www.youtube.com/watch?v=" + row["yt_id"]):
                c.execute("UPDATE clip_watch_items SET state='have',error='' WHERE yt_id=?", (row["yt_id"],))
                continue
            job = self.downloader.job_for("clip", yt_id=row["yt_id"])
            if job and job["status"] in {"queued", "running"}:
                continue
            if job and job["status"] == "cancelled":
                c.execute("UPDATE clip_watch_items SET state='cancelled' WHERE yt_id=?", (row["yt_id"],))
                continue
            state = "error" if row["attempts"] >= 5 else "pending"
            error = (job or {}).get("error") or "Vérification après redémarrage"
            c.execute("UPDATE clip_watch_items SET state=?,retry_at=?,error=? WHERE yt_id=?",
                      (state, self.clock() + min(86400, 900 * 2 ** row["attempts"]), error[:300], row["yt_id"]))
        c.commit()

    def queue_pending(self, c, artists):
        today = self.clock() - 86400
        if c.execute("SELECT COUNT(*) FROM clip_watch_items WHERE queued_at>?", (today,)).fetchone()[0] >= 20:
            self.state = "plafond de 20 nouveaux clips atteint pour 24 h"
            return
        if c.execute("SELECT COUNT(*) FROM clip_watch_items WHERE state='queued'").fetchone()[0] >= 2:
            return
        root = self.music.VIDEO_ROOT
        if not os.path.isdir(root) or shutil.disk_usage(root).free < 10 * 1024 ** 3:
            self.state = "en attente d'espace sur le disque des clips"
            return
        for row in c.execute("SELECT * FROM clip_watch_items WHERE state='pending' AND retry_at<=? ORDER BY published", (self.clock(),)).fetchall():
            if row["mk"] not in artists:
                continue
            url = "https://www.youtube.com/watch?v=" + row["yt_id"]
            if self.music._clip_lookup(url=url, artist=row["artist"], title=row["title"]):
                c.execute("UPDATE clip_watch_items SET state='have' WHERE yt_id=?", (row["yt_id"],))
                continue
            job = self.downloader.submit("clip", user=self.USER, url=url, yt_id=row["yt_id"],
                                         artist=row["artist"], clip_title=row["title"], max_h=0,
                                         title=row["artist"] + " - " + row["title"])
            c.execute("UPDATE clip_watch_items SET state='queued',attempts=attempts+1,queued_at=?,job_id=? WHERE yt_id=?",
                      (self.clock(), job["id"], row["yt_id"]))
            c.commit()
            print(f"[clip-watch] nouveau clip en qualité maximale : {row['artist']} - {row['title']}", flush=True)
            break
        c.commit()

    def check_artist(self, c, row):
        now, cid = self.clock(), row["channel"]
        if not cid:
            cid = self.source.channel(row["artist"])
        if not cid:
            raise ValueError("Chaîne officielle non confirmée ; nouvel essai dans 24 h")
        for item in self.source.latest(cid):
            if item["published"] < row["since"] or item["published"] > now + 300:
                continue
            if c.execute("SELECT 1 FROM clip_watch_items WHERE yt_id=?", (item["id"],)).fetchone():
                continue
            info = self.source.metadata(item["id"])
            if info.get("live_status") == "is_upcoming":
                continue
            ok = music_video(info, row["artist"], cid, self.music)
            title = info.get("track") or info.get("title") or item["title"]
            if ok:
                import clipsuggest
                title = clipsuggest._display_title(title, row["artist"])
            c.execute("INSERT OR IGNORE INTO clip_watch_items(yt_id,mk,artist,title,published,state) VALUES(?,?,?,?,?,?)",
                      (item["id"], row["mk"], row["artist"], title, item["published"], "pending" if ok else "excluded"))
        c.execute("UPDATE clip_watch_artists SET channel=?,last_check=?,next_check=?,error='' WHERE mk=?",
                  (cid, now, now + 6 * 3600, row["mk"]))
        c.commit()

    def tick(self):
        if not self.lock.acquire(blocking=False):
            return
        c = None
        try:
            c = self.music._conn()
            if not self.enabled(c):
                self.state = "désactivé"
                return
            artists = self.sync_artists(c)
            self.reconcile(c)
            self.queue_pending(c, artists)
            if not artists:
                self.state = "aucun artiste dans les clips"
                return
            if self.downloader._busy():
                self.state = "priorité aux téléchargements en cours"
                return
            rows = c.execute("SELECT * FROM clip_watch_artists WHERE next_check<=? ORDER BY next_check,since", (self.clock(),)).fetchall()
            row = next((r for r in rows if r["mk"] in artists), None)
            if row:
                self.state = "vérification de " + row["artist"]
                try:
                    self.check_artist(c, row)
                except Busy:
                    c.rollback()
                    c.execute("UPDATE clip_watch_artists SET next_check=? WHERE mk=?", (self.clock()+15,row["mk"]))
                    c.commit()
                except Exception as exc:
                    c.rollback()
                    c.execute("UPDATE clip_watch_artists SET next_check=?,error=? WHERE mk=?", (self.clock() + 86400, str(exc)[:300], row["mk"]))
                    c.commit()
                    print(f"[clip-watch] {row['artist']} : {str(exc)[:180]}", flush=True)
            # Conserver les petits identifiants, même après suppression manuelle d'un
            # fichier : le suivi ne doit jamais retélécharger un ancien clip supprimé.
        finally:
            if c is not None:
                c.close()
            self.lock.release()

    def status(self):
        c = self.music._conn()
        try:
            return {"enabled": self.enabled(c), "state": self.state, "interval_hours": 6, "quality": "max",
                    "artists": c.execute("SELECT COUNT(*) FROM clip_watch_artists").fetchone()[0],
                    "counts": dict(c.execute("SELECT state,COUNT(*) FROM clip_watch_items GROUP BY state")),
                    "channel_errors": c.execute("SELECT COUNT(*) FROM clip_watch_artists WHERE error!=''").fetchone()[0]}
        finally:
            c.close()


def instance():
    global _singleton
    with _start_lock:
        if _singleton is None:
            import music
            import ytdl
            _singleton = ClipWatch(music, ytdl)
    return _singleton


def start():
    global _thread
    if _thread is not None:
        return
    def run():
        time.sleep(180)
        import ytdl
        import media_work
        while True:
            try:
                if ytdl._cfg.get("started") and not media_work.playback_active():
                    instance().tick()
            except Exception as exc:
                print(f"[clip-watch] suivi différé : {str(exc)[:180]}", flush=True)
            time.sleep(15)
    _thread = threading.Thread(target=run, name="clip-watch", daemon=True)
    _thread.start()


def register_routes(app, admin_check):
    from flask import jsonify, request
    @app.route("/api/music/clip-watch", methods=["GET", "POST"])
    def settings():
        if not admin_check():
            return jsonify({"error": "forbidden"}), 403
        watcher = instance()
        if request.method == "POST":
            body = request.get_json(silent=True) or {}
            if not isinstance(body.get("enabled"), bool):
                return jsonify({"error": "enabled doit être un booléen"}), 400
            with closing(watcher.music._conn()) as c, c:
                c.execute("INSERT OR REPLACE INTO clip_watch_settings(key,value) VALUES('enabled',?)", ("1" if body["enabled"] else "0",))
        return jsonify(watcher.status())
