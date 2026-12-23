"""Boîte personnelle persistante. Aucune activité ni import du serveur à l'import."""
from contextlib import closing
import json
import re
from pathlib import Path
import sqlite3
import time
import uuid
from download_errors import clean, describe as download_error

_store = None
ACTIVE = {"queued", "running", "pending", "accepted"}


class NotificationStore:
    def __init__(self, users_db, music_db=None):
        self.db = Path(users_db)
        self.music_db = Path(music_db) if music_db else None
        self.live = None
        self.session = uuid.uuid4().hex
        self._clips_retry_at = 0.
        self.install()

    def connect(self):
        c = sqlite3.connect(self.db, timeout=5)
        c.row_factory = sqlite3.Row
        c.execute("PRAGMA foreign_keys=ON")
        return c

    def install(self):
        with closing(self.connect()) as c, c:
            c.executescript("""
                CREATE TABLE IF NOT EXISTS cv_notifications(
                    id INTEGER PRIMARY KEY AUTOINCREMENT,user_id INTEGER NOT NULL,
                    source TEXT NOT NULL,source_key TEXT NOT NULL,state TEXT NOT NULL,
                    title TEXT NOT NULL,body TEXT NOT NULL DEFAULT '',target TEXT NOT NULL DEFAULT '{}',
                    created_at REAL NOT NULL,updated_at REAL NOT NULL,read_at REAL,deleted_at REAL,
                    UNIQUE(user_id,source,source_key),FOREIGN KEY(user_id) REFERENCES users(id) ON DELETE CASCADE);
                CREATE INDEX IF NOT EXISTS ix_cv_notices_owner ON cv_notifications(user_id,deleted_at,id);
                CREATE INDEX IF NOT EXISTS ix_cv_notices_unread ON cv_notifications(user_id,deleted_at,read_at);
                CREATE TABLE IF NOT EXISTS cv_notification_state(user_id INTEGER PRIMARY KEY,
                    revision INTEGER NOT NULL DEFAULT 0,clip_cursor INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE IF NOT EXISTS cv_storage_outages(
                    volume TEXT PRIMARY KEY, cycle TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS cv_storage_watches(
                    volume TEXT NOT NULL, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                    subject TEXT NOT NULL, title TEXT NOT NULL, cycle TEXT,
                    PRIMARY KEY(volume,user_id,subject));
                CREATE TRIGGER IF NOT EXISTS cv_notice_insert AFTER INSERT ON cv_notifications BEGIN
                    INSERT INTO cv_notification_state(user_id,revision) VALUES(NEW.user_id,1)
                    ON CONFLICT(user_id) DO UPDATE SET revision=revision+1; END;
                CREATE TRIGGER IF NOT EXISTS cv_notice_update AFTER UPDATE ON cv_notifications BEGIN
                    INSERT INTO cv_notification_state(user_id,revision) VALUES(NEW.user_id,1)
                    ON CONFLICT(user_id) DO UPDATE SET revision=revision+1; END;
            """)
            exists = c.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='movie_requests'").fetchone()
            if exists:
                for action, condition in (("INSERT", "1"), ("UPDATE", "OLD.status IS NOT NEW.status")):
                    c.execute(f"""CREATE TRIGGER IF NOT EXISTS cv_notice_request_{action.lower()}
                        AFTER {action} ON movie_requests WHEN {condition} BEGIN
                        INSERT INTO cv_notifications(user_id,source,source_key,state,title,body,target,created_at,updated_at)
                        VALUES(NEW.user_id,'request',NEW.id||':'||hex(randomblob(12)),NEW.status,NEW.title,
                            COALESCE(NEW.admin_note,''),json_object('request_id',NEW.id,'kind',
                            CASE WHEN NEW.media_type='tv' THEN 'tv' ELSE 'movie' END,
                            'tmdb_id',NEW.tmdb_id,'season',NEW.season,'episode',NEW.episode,
                            'poster_path',NEW.poster_path,'year',NEW.year,'overview',NEW.overview),
                            strftime('%s','now'),strftime('%s','now')); END""")
        self.install_clips()
        # Une ancienne tâche non persistante ne reste pas « en cours » indéfiniment.
        with closing(self.connect()) as c, c:
            c.execute("UPDATE cv_notifications SET state='interrupted',updated_at=? "
                      "WHERE source IN ('download','clip_request') AND state IN ('queued','running')",
                      (time.time(),))

    def install_clips(self):
        # La musique est facultative au démarrage du moteur vidéo. Un ancien
        # processus en arrêt Windows peut encore retenir son verrou SQLite.
        if time.monotonic() < self._clips_retry_at:
            return False
        try:
            self._install_clips()
        except sqlite3.OperationalError as error:
            if not any(word in str(error).lower() for word in ('locked', 'busy')):
                raise
            self._clips_retry_at = time.monotonic() + 15.
            return False
        self._clips_retry_at = 0.
        return True

    def _install_clips(self):
        if not self.music_db or not self.music_db.is_file():
            return
        with closing(sqlite3.connect(self.music_db, timeout=.15)) as c, c:
            if not c.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='mv_requests'").fetchone():
                return
            c.execute("""CREATE TABLE IF NOT EXISTS cv_clip_notice_outbox(id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,request_id INTEGER NOT NULL,state TEXT,title TEXT,body TEXT,created_at REAL)""")
            c.execute("CREATE INDEX IF NOT EXISTS ix_cv_clip_notices_owner ON cv_clip_notice_outbox(user_id,id)")
            for action, condition in (("INSERT", "1"), ("UPDATE", "OLD.status IS NOT NEW.status")):
                c.execute(f"""CREATE TRIGGER IF NOT EXISTS cv_notice_clip_{action.lower()}
                    AFTER {action} ON mv_requests WHEN {condition} BEGIN
                    INSERT INTO cv_clip_notice_outbox(user_id,request_id,state,title,body,created_at)
                    VALUES(NEW.user_id,NEW.id,NEW.status,NEW.query,COALESCE(NEW.note,''),strftime('%s','now')); END""")

    @staticmethod
    def _save(c, uid, source, key, state, title, body, target, created=None):
        now = time.time()
        c.execute("""INSERT INTO cv_notifications(user_id,source,source_key,state,title,body,target,created_at,updated_at)
            VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(user_id,source,source_key) DO UPDATE SET
            state=excluded.state,title=excluded.title,body=excluded.body,target=excluded.target,updated_at=excluded.updated_at
            WHERE state IS NOT excluded.state OR title IS NOT excluded.title OR body IS NOT excluded.body OR target IS NOT excluded.target""",
            (uid,source,str(key),state,str(title or "Ton téléchargement")[:300],str(body or "")[:1000],
             json.dumps(target,ensure_ascii=True,sort_keys=True),created or now,now))

    def storage_watch(self, uid, volume, subject, title, enabled=None):
        with closing(self.connect()) as c, c:
            key = (volume, uid, subject)
            if enabled is True:
                c.execute("""INSERT OR IGNORE INTO cv_storage_watches(volume,user_id,subject,title,cycle)
                             VALUES(?,?,?,?,(SELECT cycle FROM cv_storage_outages WHERE volume=?))""",
                          (*key, title or "", volume))
            elif enabled is False:
                c.execute("DELETE FROM cv_storage_watches WHERE volume=? AND user_id=? AND subject=?", key)
            return bool(c.execute("SELECT 1 FROM cv_storage_watches WHERE volume=? AND user_id=? AND subject=?",
                                  key).fetchone())

    def storage_checked(self, volume, label, down, files):
        with closing(self.connect()) as c, c:
            outage = c.execute("SELECT cycle FROM cv_storage_outages WHERE volume=?", (volume,)).fetchone()
            if down:
                if not outage:
                    cycle = uuid.uuid4().hex
                    c.execute("INSERT INTO cv_storage_outages VALUES(?,?)", (volume, cycle))
                    c.execute("UPDATE cv_storage_watches SET cycle=? WHERE volume=?", (cycle, volume))
                return
            if outage:
                c.execute("DELETE FROM cv_storage_outages WHERE volume=?", (volume,))
            rows = c.execute("SELECT user_id,subject,title,cycle FROM cv_storage_watches WHERE volume=?",
                             (volume,)).fetchall()
            batch = uuid.uuid4().hex if rows else None
            groups = {}
            for uid, subject, title, cycle in rows:
                if not subject or subject in files:
                    groups.setdefault((uid, cycle or batch), []).append((subject, title))
            for (uid, key), matches in groups.items():
                title = label + " de nouveau disponible"
                body = "Des films de ce disque sont de nouveau lisibles."
                if key == batch and matches[0][0]:
                    title = matches[0][1] if len(matches) == 1 else "Films de nouveau disponibles"
                    body = (("Ce film est de nouveau lisible" if len(matches) == 1
                             else f"{len(matches)} films suivis sont de nouveau lisibles") + " · " + label)
                # More files may return in a later pass of the same outage.
                # A consumed or manually dismissed notice must not reappear.
                if not c.execute("SELECT 1 FROM cv_notifications WHERE user_id=? AND source='storage' "
                                 "AND source_key=?", (uid, key)).fetchone():
                    self._save(c, uid, "storage", key, "restored", title, body, {"kind": "storage"})
                c.executemany("DELETE FROM cv_storage_watches WHERE volume=? AND user_id=? AND subject=?",
                              ((volume, uid, subject) for subject, _ in matches))

    def sync_clips(self, uid):
        if not self.music_db or not self.music_db.is_file():
            return
        with closing(self.connect()) as c:
            row = c.execute("SELECT clip_cursor FROM cv_notification_state WHERE user_id=?", (uid,)).fetchone()
            cursor = row[0] if row else 0
        try:
            with closing(sqlite3.connect(self.music_db, timeout=.3)) as music:
                music.row_factory = sqlite3.Row
                rows = music.execute("SELECT * FROM cv_clip_notice_outbox WHERE user_id=? AND id>? ORDER BY id LIMIT 200", (uid,cursor)).fetchall()
        except sqlite3.OperationalError:
            self.install_clips()
            return
        with closing(self.connect()) as c, c:
            for row in rows:
                state = "queued" if row["state"] == "pending" else row["state"]
                key = str(row["request_id"]) + (":active" if state in {"queued","running"} else ":"+state)
                # La tâche apporte un lien média plus précis que la demande initiale.
                existing = c.execute("SELECT 1 FROM cv_notifications WHERE user_id=? AND source='clip_request' AND source_key=?", (uid,key)).fetchone()
                if state not in ACTIVE:
                    c.execute("UPDATE cv_notifications SET deleted_at=? WHERE user_id=? AND source='clip_request' AND source_key=? AND deleted_at IS NULL",
                              (time.time(),uid,str(row["request_id"])+":active"))
                if not existing:
                    self._save(c,uid,"clip_request",key,state,row["title"],row["body"],
                               {"kind":"clip","clip_request_id":row["request_id"]},row["created_at"])
                c.execute("INSERT INTO cv_notification_state(user_id,clip_cursor) VALUES(?,?) "
                          "ON CONFLICT(user_id) DO UPDATE SET clip_cursor=MAX(clip_cursor,excluded.clip_cursor)", (uid,row["id"]))

    def job_event(self, job):
        owners = set(job.get("_notice_owners") or [])
        with closing(self.connect()) as c, c:
            for name in set(job.get("_notice_names") or [job.get("user")]):
                if not name or str(name).startswith("auto-"):
                    continue
                user = c.execute("SELECT id FROM users WHERE username=?", (name,)).fetchone()
                if user: owners.add(user[0])
            if not owners:
                return
            token = job.setdefault("_notice_token", self.session+":"+uuid.uuid4().hex)
            job["_notice_owners"] = sorted(owners)
            state = job["status"]
            failure = download_error(job.get("error")) if state == "error" else None
            if failure:
                state = {"youtube_auth":"auth_required", "not_found":"not_found"}.get(failure["code"], state)
            kind = {"video":"youtube","clip":"clip","track":"track"}.get(job["kind"],job["kind"])
            rid = job.get("req_id") if kind == "clip" else None
            source = "clip_request" if rid else "download"
            base = str(rid) if rid else token
            key = base + (":active" if state in ACTIVE else ":"+state)
            target = {"kind":kind,"job_token":token,"result":job.get("result") or "", "yt_id":job.get("yt_id") or "",
                      "artist":job.get("artist") or "", "channel":job.get("channel") or "", "quality":job.get("quality") or ""}
            if rid:
                target["clip_request_id"] = rid
            for uid in owners:
                if not c.execute("SELECT 1 FROM users WHERE id=?", (uid,)).fetchone():
                    continue
                if state not in ACTIVE:
                    c.execute("UPDATE cv_notifications SET deleted_at=? WHERE user_id=? AND source=? AND source_key=? AND deleted_at IS NULL",
                              (time.time(),uid,source,base+":active"))
                self._save(c,uid,source,key,state,job.get("title"),failure["message"] if failure else clean(job.get("phase")),target)

    def item(self, uid, notification_id):
        with closing(self.connect()) as c:
            row = c.execute("SELECT * FROM cv_notifications WHERE id=? AND user_id=? AND deleted_at IS NULL", (notification_id,uid)).fetchone()
        return self.public(row) if row else None

    def calendar_episode(self, uid, event):
        key = f"{event['tmdb_id']}:{event['season']}:{event['episode']}"
        label = f"Saison {event['season']} · Épisode {event['episode']}"
        with closing(self.connect()) as db, db:
            self._save(db, uid, 'calendar', key, 'aired', event['title'], label,
                       {'kind': 'tv', 'tmdb_id': event['tmdb_id'], 'season': event['season'], 'episode': event['episode']})

    @staticmethod
    def public(row):
        d = dict(row)
        d["target"] = json.loads(d["target"])
        if d["target"].get("kind")=="youtube" and not d["target"].get("yt_id"):
            legacy_id=re.search(r"\[youtube\]\s+([A-Za-z0-9_-]{11}):",clean(d["body"]))
            if legacy_id:d["target"]["yt_id"]=legacy_id[1]
        if d["state"] in {"error", "auth_required"}:
            failure = download_error(d["body"])
            d["body"] = failure["message"]
            if failure["code"] == "youtube_auth":
                d["state"] = "auth_required"
        else:
            d["body"] = clean(d["body"])
        return {k:d[k] for k in ("id","source","state","title","body","target","created_at","updated_at","read_at")}

    def snapshot(self, uid, revision=None, before=0, limit=40):
        self.sync_clips(uid)
        with closing(self.connect()) as c:
            state = c.execute("SELECT revision FROM cv_notification_state WHERE user_id=?", (uid,)).fetchone()
            version = state[0] if state else 0
            unread = c.execute("SELECT COUNT(*) FROM cv_notifications WHERE user_id=? AND deleted_at IS NULL AND read_at IS NULL", (uid,)).fetchone()[0]
            active = bool(c.execute("SELECT 1 FROM cv_notifications WHERE user_id=? AND deleted_at IS NULL AND state IN ('queued','running') LIMIT 1", (uid,)).fetchone())
            total = c.execute("SELECT COUNT(*) FROM cv_notifications WHERE user_id=? AND deleted_at IS NULL", (uid,)).fetchone()[0]
            if revision == version and not active and not before:
                return {"revision":version,"unread":unread,"total":total,"unchanged":True,"active":False}
            rows = c.execute("SELECT * FROM cv_notifications WHERE user_id=? AND deleted_at IS NULL "
                             "AND (?=0 OR id<?) ORDER BY id DESC LIMIT ?", (uid,before,before,limit+1)).fetchall()
        items = [self.public(row) for row in rows[:limit]]
        for item in items:
            if self.live and item["state"] in {"queued","running"}:
                progress = self.live(uid,item["target"].get("job_token"))
                if progress:
                    item["progress"] = {k:progress.get(k) for k in ("pct","phase","title")}
        return {"revision":version,"unread":unread,"total":total,"items":items,"active":active,
                "next_before":items[-1]["id"] if len(rows)>limit else None}

    def read(self, uid, ids=None, through=None):
        with closing(self.connect()) as c, c:
            if through is not None:
                c.execute("UPDATE cv_notifications SET read_at=? WHERE user_id=? AND id<=? AND read_at IS NULL AND deleted_at IS NULL", (time.time(),uid,through))
            elif ids:
                c.execute("UPDATE cv_notifications SET read_at=? WHERE user_id=? AND id IN ("+",".join("?" for _ in ids)+") AND read_at IS NULL AND deleted_at IS NULL", (time.time(),uid,*ids))

    def delete(self, uid, notification_id=None, through=None):
        with closing(self.connect()) as c, c:
            result = c.execute("UPDATE cv_notifications SET deleted_at=? WHERE user_id=? AND deleted_at IS NULL AND " +
                ("id<=?" if through is not None else "id=?"), (time.time(),uid,through if through is not None else notification_id))
            return result.rowcount


def register(app, get_user, users_db, music_db=None, resolver=None, downloader=None):
    from flask import jsonify, request
    global _store
    store = _store = NotificationStore(users_db,music_db)
    if downloader:
        downloader.configure_notifications(store.job_event)
        def live(uid, token):
            with downloader._lock:
                return next((dict(job) for job in downloader._jobs if job.get("_notice_token")==token and uid in job.get("_notice_owners",[])), None)
        store.live = live

    @app.after_request
    def notification_private_response(response):
        if request.path.startswith("/api/notifications"):
            response.headers["Cache-Control"] = "private, no-store"
            response.headers.add("Vary", "Cookie, X-Auth-Token")
        return response

    def user_id():
        user = get_user()
        return int(user["id"]) if user else None

    @app.route("/api/notifications")
    def notification_list():
        uid = user_id()
        if uid is None: return jsonify({"error":"Connexion requise"}),401
        try:
            before = max(0,int(request.args.get("before",0)))
            revision = int(request.args["revision"]) if "revision" in request.args else None
        except ValueError:
            return jsonify({"error":"Paramètre invalide"}),400
        return jsonify(store.snapshot(uid,revision,before))

    @app.route("/api/notifications/read", methods=["POST"])
    def notification_read():
        uid = user_id()
        if uid is None: return jsonify({"error":"Connexion requise"}),401
        data = request.get_json(silent=True)
        if not isinstance(data,dict): return jsonify({"error":"Objet JSON requis"}),400
        ids, through = data.get("ids",[]),data.get("through_id")
        if not isinstance(ids,list) or len(ids)>200 or any(type(i) is not int or i<=0 for i in ids) or through is not None and (type(through) is not int or through<0):
            return jsonify({"error":"Identifiant invalide"}),400
        store.read(uid,ids,through)
        return jsonify({"ok":True})

    @app.route("/api/notifications", methods=["DELETE"])
    @app.route("/api/notifications/<int:nid>", methods=["DELETE"])
    def notification_delete(nid=None):
        uid = user_id()
        if uid is None: return jsonify({"error":"Connexion requise"}),401
        if nid is not None:
            if not store.delete(uid,notification_id=nid): return jsonify({"error":"Notification introuvable"}),404
        else:
            data = request.get_json(silent=True)
            if not isinstance(data,dict) or type(data.get("through_id")) is not int or data["through_id"]<0:
                return jsonify({"error":"Limite de suppression requise"}),400
            store.delete(uid,through=data["through_id"])
        return jsonify({"ok":True})

    @app.route("/api/notifications/<int:nid>/target")
    def notification_target(nid):
        user = get_user()
        if not user: return jsonify({"error":"Connexion requise"}),401
        item = store.item(int(user["id"]),nid)
        if not item: return jsonify({"error":"Notification introuvable"}),404
        try:
            target = resolver(user,item) if resolver else item["target"]
        except (OSError, sqlite3.Error):
            return jsonify({"error":"Le média est temporairement indisponible. Réessaie dans un instant."}),503
        return jsonify({"notification":item,"target":target})
    return store
