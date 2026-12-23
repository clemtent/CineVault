"""Personal and shared video lists, and temporary synchronized screening rooms."""
from __future__ import annotations

from contextlib import contextmanager
import json
import math
import secrets
import sqlite3
import threading
import time
from flask import jsonify, request

from invitations import invite_code, invite_links


_MAX_LISTS = 100
_MAX_ITEMS = 500
_PAGE_SIZE = 80
_CODE_ALPHABET = "ACDEFGHJKLMNPQRTUVWXY3467"
_ROOM_TIMEOUT = 4 * 60 * 60
_ROOM_ONLINE = 20
_MAX_PARTICIPANTS = 20
_PLAN_RETENTION = 14 * 24 * 60 * 60
_PLAN_REPLIES = frozenset({"yes", "maybe", "no"})
_MUTABLE_FILTERS = {
    "kind": ("all", "movie", "show"),
    "watched": ("", "seen", "unseen", "inprogress"),
    "sort": ("recent", "title", "year", "rating", "random"),
}


def _normalized_genres(value):
    if isinstance(value, str):
        try:
            value = json.loads(value)
        except ValueError:
            return []
    if not isinstance(value, list):
        return []
    return [str(genre.get("name", "") if isinstance(genre, dict) else genre).strip()
            for genre in value if isinstance(genre, (str, dict))]


def _number(value, default=0):
    try:
        result = float(value)
        return result if math.isfinite(result) else default
    except (TypeError, OverflowError, ValueError):
        return default


def _media_key(kind, row):
    tid = int(_number(row.get("tmdb_id")))
    if tid > 0 and kind == "movie":
        return f"tmdb:{tid}"
    return row.get("show_key" if kind == "show" else "file_path", "")


def _normalized_media(kind, row):
    date = row.get("first_air_date") or ""
    return {
        "kind": kind,
        "key": _media_key(kind, row),
        "file_path": row.get("file_path") or "",
        "show_key": row.get("show_key") or "",
        "tmdb_id": int(_number(row.get("tmdb_id"))),
        "title": row.get("name") or row.get("title") or row.get("show_name")
                 or row.get("title_guess") or row.get("filename") or "",
        "poster_path": row.get("poster_path") or "",
        "year": int(_number(row.get("year") or date[:4])),
        "rating": _number(row.get("vote_average")),
        "added_at": int(_number(row.get("added_at"))),
        "quality": row.get("quality") or "",
        "source": row.get("source_name") or "",
        "genres": _normalized_genres(row.get("genres")),
        "watched": bool(row.get("watched") or row.get("watch_status") == "watched"),
        "in_progress": bool(row.get("in_progress")),
    }


def make_catalog_callbacks(cache_factory, lib_allowed, movies, series, library_of_path,
                           movie_marks, annotate_movie, userdb, series_slots,
                           series_progress, group_keys):
    """Reuse CineVault's catalog choices and account permissions in both features."""
    def allows(user, lib, path=""):
        actual = library_of_path(path) if path else None
        return lib_allowed(lib, user) and (not actual or actual == lib or (
            actual in {"movies", "series"} and lib_allowed(actual, user)
        ))

    def catalog(user, scope, watched_filter=""):
        result = []
        if watched_filter == "inprogress":
            in_progress = {row["file_path"] for row in userdb().get_in_progress(user["id"])}
        else:
            in_progress = set()
        if scope in {"movie", "all"} and allows(user, "movies"):
            marks = movie_marks(user["id"]) if watched_filter in {"seen", "unseen"} else None
            for row in movies():
                if not allows(user, "movies", row["file_path"]):
                    continue
                if marks is not None:
                    row = annotate_movie(dict(row), marks)
                if row["file_path"] in in_progress:
                    row = dict(row, in_progress=True)
                result.append(_normalized_media("movie", row))
        if scope in {"show", "all"} and allows(user, "series"):
            shows = series()
            if watched_filter in {"seen", "unseen"}:
                watched = userdb().watched_paths(user["id"])
                slots = series_slots(lambda path, legacy: path in watched)
            for row in shows:
                if watched_filter in {"seen", "unseen"}:
                    seen, total = series_progress(group_keys(row["show_key"]), slots)
                    row = dict(row, watched=total > 0 and seen == total)
                result.append(_normalized_media("show", row))
        return result

    def resolve(user, kind, key):
        cache = cache_factory()
        if kind == "movie":
            if key.startswith("tmdb:"):
                return next((m for m in catalog(user, "movie") if m["key"] == key), None)
            row = cache.get_movie(key)
            if row and not row.get("missing") and allows(user, "movies", row["file_path"]):
                return _normalized_media(kind, row)
        elif kind == "show" and allows(user, "series"):
            row = cache.get_tv_show(key)
            if row:
                return _normalized_media(kind, row)
        elif kind == "episode":
            row = cache.get_episode(key)
            if row and not row.get("missing") and allows(user, "series", row["file_path"]):
                show = cache.get_tv_show(row["show_key"]) or {}
                media = _normalized_media(kind, dict(row, poster_path=show.get("poster_path"), tmdb_id=show.get("tmdb_id")))
                media.update(season=int(_number(row.get("season_number"))),
                             episode=int(_number(row.get("episode_number"))),
                             series_title=show.get("name") or show.get("show_name") or "")
                return media
        return None

    return resolve, catalog


def _filter_rules(rules):
    if not isinstance(rules, dict):
        return None
    result = {}
    defaults = {"kind": "all", "watched": "", "sort": "recent"}
    for field, options in _MUTABLE_FILTERS.items():
        value = rules.get(field, defaults[field])
        if value not in options:
            return None
        result[field] = value
    for field in ("genre", "search", "source", "quality"):
        value = rules.get(field, "")
        if not isinstance(value, str) or len(value) > 100:
            return None
        result[field] = value.strip()
    for field, maximum in (("year_from", 2200), ("year_to", 2200), ("min_rating", 10)):
        value = _number(rules.get(field, 0), -1)
        if not 0 <= value <= maximum or (field.startswith("year") and value % 1):
            return None
        result[field] = value
    if result["year_to"] and result["year_from"] > result["year_to"]:
        return None
    return result


def _filtered_entries(entries, rules):
    search = rules["search"].casefold()
    genre = rules["genre"].casefold()
    selected = []
    for item in entries:
        if search and search not in item["title"].casefold():
            continue
        if genre and not any(genre == tag.casefold() for tag in item["genres"]):
            continue
        if rules["year_from"] and item["year"] < rules["year_from"]:
            continue
        if rules["year_to"] and (not item["year"] or item["year"] > rules["year_to"]):
            continue
        if item["rating"] < rules["min_rating"]:
            continue
        if rules.get("source") and rules["source"].casefold() != item["source"].casefold():
            continue
        if rules.get("quality") and rules["quality"].casefold() != item["quality"].casefold():
            continue
        if rules["watched"] in {"seen", "unseen"} and (rules["watched"] == "seen") != item["watched"]:
            continue
        if rules["watched"] == "inprogress" and not item["in_progress"]:
            continue
        selected.append(item)
    selected.sort(key=lambda item: item["title"].casefold())
    order = {"recent": "added_at", "year": "year", "rating": "rating"}.get(rules["sort"])
    if order:
        selected.sort(key=lambda item: item[order], reverse=True)
    elif rules["sort"] == "random":
        # An order that changes once per day keeps pagination consistent.
        from hashlib import sha256
        day = str(int(time.time() // 86400))
        selected.sort(key=lambda item: sha256(f"{day}:{item['kind']}:{item['key']}".encode()).digest())
    return selected


class VideoLists:
    def __init__(self, db_path):
        self.db_path = db_path
        self.schema_lock = threading.Lock()
        self.schema_ready = False

    @contextmanager
    def connect(self, *, write=False):
        db = sqlite3.connect(self.db_path, timeout=10)
        db.row_factory = sqlite3.Row
        try:
            db.execute("PRAGMA foreign_keys = ON")
            with self.schema_lock:
                if not self.schema_ready:
                    db.executescript("""
                    CREATE TABLE IF NOT EXISTS cv_video_lists (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        owner_id INTEGER NOT NULL,
                        name TEXT NOT NULL,
                        rules TEXT,
                        code TEXT UNIQUE,
                        updated INTEGER NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS cv_video_lists_owner ON cv_video_lists(owner_id);
                    CREATE TABLE IF NOT EXISTS cv_video_list_items (
                        list_id INTEGER NOT NULL REFERENCES cv_video_lists(id) ON DELETE CASCADE,
                        media_kind TEXT NOT NULL,
                        media_key TEXT NOT NULL,
                        PRIMARY KEY(list_id, media_kind, media_key)
                    );
                    CREATE TABLE IF NOT EXISTS cv_video_list_members (
                        list_id INTEGER NOT NULL REFERENCES cv_video_lists(id) ON DELETE CASCADE,
                        user_id INTEGER NOT NULL,
                        PRIMARY KEY(list_id, user_id)
                    );
                    CREATE TABLE IF NOT EXISTS cv_video_plans (
                        code TEXT PRIMARY KEY,
                        owner_id INTEGER NOT NULL,
                        starts_at INTEGER NOT NULL,
                        created INTEGER NOT NULL,
                        films TEXT NOT NULL,
                        winner TEXT,
                        ended INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE INDEX IF NOT EXISTS cv_video_plans_owner ON cv_video_plans(owner_id,starts_at);
                    CREATE TABLE IF NOT EXISTS cv_video_plan_responses (
                        code TEXT NOT NULL REFERENCES cv_video_plans(code) ON DELETE CASCADE,
                        user_id INTEGER NOT NULL,
                        rsvp TEXT,
                        vote TEXT,
                        PRIMARY KEY(code,user_id)
                    );
                    CREATE INDEX IF NOT EXISTS cv_video_plan_responses_user ON cv_video_plan_responses(user_id,code);
                    """)
                    self.schema_ready = True
            with db:
                if write:
                    db.execute("BEGIN IMMEDIATE")
                yield db
        finally:
            db.close()

    @staticmethod
    def visible(db, list_id, user_id):
        return db.execute("""SELECT l.* FROM cv_video_lists l WHERE l.id=? AND
            (l.owner_id=? OR (l.code IS NOT NULL AND EXISTS (SELECT 1 FROM cv_video_list_members m
                WHERE m.list_id=l.id AND m.user_id=?)))""", (list_id, user_id, user_id)).fetchone()

    @staticmethod
    def public(row, user_id):
        owner = row["owner_id"] == user_id
        code = row["code"] if owner else None
        return {"id": row["id"], "name": row["name"], "owner": owner,
                "shared": bool(row["code"]), "code": code, **invite_links('list', code),
                "rules": json.loads(row["rules"]) if row["rules"] else None,
                "updated": row["updated"]}


def _room_position(room, now):
    elapsed = (now - room["anchor"]) * room["rate"] if room["playing"] else 0
    return room["position"] + max(0, elapsed)


class VideoRooms:
    def __init__(self):
        self.lock = threading.Lock()
        self.rooms = {}
        self.memberships = {}

    def clean(self, now):
        for code, room in tuple(self.rooms.items()):
            if now - room["active"] > _ROOM_TIMEOUT:
                self.end(code)
            else:
                for uid, member in tuple(room["members"].items()):
                    if uid != room["host"] and now - member["seen"] > _ROOM_TIMEOUT:
                        self.leave(uid)

    def end(self, code):
        room = self.rooms.pop(code)
        for uid in room["members"]:
            self.memberships.pop(uid, None)

    def leave(self, uid):
        code = self.memberships.pop(uid, None)
        if not code:
            return
        room = self.rooms[code]
        if room["host"] == uid:
            self.end(code)
        else:
            room["members"].pop(uid, None)

    def touch(self, room, user, now):
        uid = user["id"]
        room["members"][uid] = {"seen": now, "name": user.get("display_name") or user.get("username") or "Spectateur"}
        room["active"] = now
        self.memberships[uid] = room["code"]

    @staticmethod
    def public(room, uid, media, now):
        return {
            "code": room["code"], "host": uid == room["host"], "version": room["version"],
            **invite_links('room', room['code']),
            "media": media, "position": round(_room_position(room, now), 3),
            "playing": room["playing"], "rate": room["rate"],
            "members": [{"name": member["name"], "host": mid == room["host"],
                         "you": mid == uid, "online": now - member["seen"] <= _ROOM_ONLINE}
                        for mid, member in room["members"].items()],
        }


def register_video_social_routes(app, current_user, resolve_media, catalog, db_path):
    from functools import wraps

    from flask import Blueprint, abort

    api = Blueprint("video_social", __name__, url_prefix="/api")
    lists, rooms = VideoLists(db_path), VideoRooms()

    def forbidden(message, status=400):
        abort(jsonify_for_error(message, status))

    def jsonify_for_error(message, status):
        response = jsonify(ok=False, error=message)
        response.status_code = status
        return response

    def signed(fn):
        @wraps(fn)
        def route(*args, **kwargs):
            user = current_user()
            if not user:
                return jsonify_for_error("Connecte-toi à ton compte CinéVault.", 401)
            response = fn(user, *args, **kwargs)
            response.headers["Cache-Control"] = "no-store"
            return response
        return route

    def payload():
        body = request.get_json(silent=True)
        if not isinstance(body, dict):
            forbidden("Données invalides.")
        return body

    def owned(db, list_id, user):
        row = lists.visible(db, list_id, user["id"])
        if not row or row["owner_id"] != user["id"]:
            forbidden("Liste introuvable.", 404)
        return row

    @api.get("/video-lists")
    @signed
    def list_all(user):
        uid = user["id"]
        with lists.connect() as db:
            rows = db.execute("""SELECT l.* FROM cv_video_lists l WHERE l.owner_id=? OR
                (l.code IS NOT NULL AND EXISTS (SELECT 1 FROM cv_video_list_members m
                    WHERE m.list_id=l.id AND m.user_id=?)) ORDER BY l.updated DESC, l.id DESC""", (uid, uid))
            return jsonify(lists=[lists.public(row, uid) for row in rows])

    @api.post("/video-lists")
    @api.patch("/video-lists/<int:list_id>")
    @signed
    def list_save(user, list_id=None):
        uid, body = user["id"], payload()
        name = body.get("name")
        if not isinstance(name, str) or not 1 <= len(name.strip()) <= 80:
            forbidden("Donne un nom de 1 à 80 caractères à la liste.")
        rules = _filter_rules(body["rules"]) if body.get("rules") is not None else None
        if body.get("rules") is not None and rules is None:
            forbidden("Les filtres de la liste sont invalides.")
        stamp = int(time.time())
        with lists.connect(write=True) as db:
            if list_id is None:
                if db.execute("SELECT COUNT(*) FROM cv_video_lists WHERE owner_id=?", (uid,)).fetchone()[0] >= _MAX_LISTS:
                    forbidden("Nombre maximal de listes atteint.", 409)
                list_id = db.execute("INSERT INTO cv_video_lists(owner_id,name,rules,updated) VALUES(?,?,?,?)",
                                     (uid, name.strip(), json.dumps(rules) if rules else None, stamp)).lastrowid
            else:
                old = owned(db, list_id, user)
                if "rules" not in body:
                    rules = json.loads(old["rules"]) if old["rules"] else None
                if bool(old["rules"]) != bool(rules):
                    forbidden("Le type de la liste ne peut pas être changé.")
                db.execute("UPDATE cv_video_lists SET name=?,rules=?,updated=? WHERE id=?",
                           (name.strip(), json.dumps(rules) if rules else None, stamp, list_id))
            return jsonify(ok=True, list=lists.public(owned(db, list_id, user), uid))

    @api.get("/video-lists/<int:list_id>")
    @signed
    def list_detail(user, list_id):
        with lists.connect() as db:
            row = lists.visible(db, list_id, user["id"])
            if row is None:
                forbidden("Liste introuvable.", 404)
            result = lists.public(row, user["id"])
            entries = db.execute("""SELECT media_kind,media_key FROM cv_video_list_items
                                     WHERE list_id=? ORDER BY rowid""", (list_id,)).fetchall()
        rules = result["rules"]
        if rules:
            available = catalog(user, rules["kind"], rules["watched"])
            items = _filtered_entries(available, rules)
        elif entries:
            kinds = {e["media_kind"] for e in entries}
            available = catalog(user, kinds.pop() if len(kinds) == 1 else "all", "")
            indexed = {(item["kind"], item["key"]): item for item in available}
            items = [indexed[(e["media_kind"], e["media_key"])] for e in entries
                     if (e["media_kind"], e["media_key"]) in indexed]
        else:
            items = []
        offset = max(0, request.args.get("offset", 0, type=int))
        return jsonify(ok=True, list=result, items=items[offset:offset + _PAGE_SIZE], total=len(items),
                       next_offset=offset + _PAGE_SIZE if len(items) > offset + _PAGE_SIZE else None)

    @api.delete("/video-lists/<int:list_id>")
    @signed
    def list_delete(user, list_id):
        uid = user["id"]
        with lists.connect(write=True) as db:
            row = lists.visible(db, list_id, uid)
            if not row:
                forbidden("Liste introuvable.", 404)
            if row["owner_id"] == uid:
                db.execute("DELETE FROM cv_video_lists WHERE id=?", (list_id,))
            else:
                db.execute("DELETE FROM cv_video_list_members WHERE list_id=? AND user_id=?", (list_id, uid))
        return jsonify(ok=True)

    @api.post("/video-lists/<int:list_id>/items")
    @signed
    def list_item(user, list_id):
        body = payload()
        kind, key, action = body.get("kind"), body.get("key"), body.get("action", "add")
        if kind not in ("movie", "show") or not isinstance(key, str) or not 1 <= len(key) <= 1024 or action not in ("add", "remove"):
            forbidden("Titre de liste invalide.")
        if action == "add":
            media = resolve_media(user, kind, key)
            if not media:
                forbidden("Titre indisponible dans ta bibliothèque.", 404)
            key = media["key"]
        with lists.connect(write=True) as db:
            row = owned(db, list_id, user)
            if row["rules"]:
                forbidden("Cette liste se remplit d’après ses filtres.", 409)
            if action == "add":
                if db.execute("SELECT 1 FROM cv_video_list_items WHERE list_id=? AND media_kind=? AND media_key=?",
                              (list_id, kind, key)).fetchone():
                    return jsonify(ok=True)
                if db.execute("SELECT COUNT(*) FROM cv_video_list_items WHERE list_id=?", (list_id,)).fetchone()[0] >= _MAX_ITEMS:
                    forbidden("Nombre maximal de titres atteint pour cette liste.", 409)
                db.execute("INSERT INTO cv_video_list_items VALUES(?,?,?)", (list_id, kind, key))
            else:
                db.execute("DELETE FROM cv_video_list_items WHERE list_id=? AND media_kind=? AND media_key=?", (list_id, kind, key))
            db.execute("UPDATE cv_video_lists SET updated=? WHERE id=?", (int(time.time()), list_id))
        return jsonify(ok=True)

    @api.post("/video-lists/<int:list_id>/share")
    @signed
    def list_share(user, list_id):
        enabled = payload().get("enabled")
        if not isinstance(enabled, bool):
            forbidden("Mode de partage invalide.")
        with lists.connect(write=True) as db:
            row = owned(db, list_id, user)
            code = (row["code"] or secrets.token_urlsafe(18)) if enabled else None
            db.execute("UPDATE cv_video_lists SET code=? WHERE id=?", (code, list_id))
            if not enabled:
                db.execute("DELETE FROM cv_video_list_members WHERE list_id=?", (list_id,))
            return jsonify(ok=True, list=lists.public(owned(db, list_id, user), user["id"]))

    @api.post("/video-lists/join")
    @signed
    def list_join(user):
        uid, code = user["id"], invite_code(payload().get('code'), 'list')
        if not code:
            forbidden("Code de liste invalide.")
        with lists.connect(write=True) as db:
            row = db.execute("SELECT * FROM cv_video_lists WHERE code=?", (code,)).fetchone()
            if not row:
                forbidden("Ce lien de partage est introuvable ou désactivé.", 404)
            if row["owner_id"] != uid:
                db.execute("INSERT OR IGNORE INTO cv_video_list_members VALUES(?,?)", (row["id"], uid))
        return jsonify(ok=True, list=lists.public(row, uid))

    def room_media(user, body):
        kind, key = body.get("kind"), body.get("key")
        if kind not in ("movie", "episode") or not isinstance(key, str) or not 1 <= len(key) <= 1024:
            forbidden("Choisis un film ou un épisode de la bibliothèque.")
        media = resolve_media(user, kind, key)
        if not media or not media.get("file_path"):
            forbidden("Ce titre est indisponible pour ton compte.", 404)
        return media

    def room_update(user, room, media, now):
        rooms.touch(room, user, now)
        return jsonify(ok=True, room=rooms.public(room, user["id"], media, now))

    def current_room(user, now):
        rooms.clean(now)
        return rooms.rooms.get(rooms.memberships.get(user["id"]))

    def allowed_room_media(user, room):
        media = resolve_media(user, room["kind"], room["path"])
        if not media:
            forbidden("Ce titre est indisponible pour ton compte.", 403)
        return media

    def anchor(body, old, now):
        position = _number(body.get("position"), -1)
        rate = _number(body.get("rate", old.get("rate", 1)), -1)
        playing = body.get("playing")
        if not 0 <= position <= 86400 or not 0.25 <= rate <= 3 or not isinstance(playing, bool):
            forbidden("Réglages de lecture invalides.")
        return dict(position=position, anchor=now, rate=rate, playing=playing)

    def new_room_code(db):
        while True:
            code = "".join(secrets.choice(_CODE_ALPHABET) for _ in range(8))
            if code not in rooms.rooms and not db.execute("SELECT 1 FROM cv_video_plans WHERE code=?", (code,)).fetchone():
                return code

    def plan_row(db, code):
        plan = db.execute("SELECT * FROM cv_video_plans WHERE code=? AND MAX(starts_at,created)>=?",
                          (code, int(time.time()) - _PLAN_RETENTION)).fetchone()
        if not plan:
            forbidden("Soirée introuvable.", 404)
        return plan

    def plan_public(db, plan, user, active=False):
        code = plan["code"]
        options = []
        tallies = {row["vote"]: row["count"] for row in db.execute(
            "SELECT vote,COUNT(*) AS count FROM cv_video_plan_responses WHERE code=? GROUP BY vote", (code,))}
        for key in json.loads(plan["films"]):
            film = resolve_media(user, "movie", key)
            if film and film.get("file_path"):
                options.append({"key": key, "title": film["title"], "year": film["year"], "votes": tallies.get(key, 0)})
        if not options:
            forbidden("Les films de cette soirée sont indisponibles pour ton compte.", 403)
        summary = {row["rsvp"]: row["count"] for row in db.execute(
            "SELECT rsvp,COUNT(*) AS count FROM cv_video_plan_responses WHERE code=? AND rsvp IS NOT NULL GROUP BY rsvp",
            (code,))}
        reply = db.execute("SELECT rsvp,vote FROM cv_video_plan_responses WHERE code=? AND user_id=?",
                           (code, user["id"])).fetchone()
        visible_keys = {film["key"] for film in options}
        return {"code": code, "host": plan["owner_id"] == user["id"], "starts_at": plan["starts_at"],
                "films": options, "counts": summary, "rsvp": reply["rsvp"] if reply else None,
                "vote": reply["vote"] if reply and reply["vote"] in visible_keys else None,
                "winner": plan["winner"] if plan["winner"] in visible_keys else None,
                "vote_closed": bool(plan["winner"]),
                "active": active and plan["winner"] in visible_keys, "ended": bool(plan["ended"]), **invite_links("room", code)}

    @api.get("/video-rooms/films")
    @signed
    def room_plan_films(user):
        query = request.args.get("q", "").strip().casefold()[:120]
        if not query:
            return jsonify(items=[])
        films = [film for film in catalog(user, "movie", "") if query in film["title"].casefold()]
        films.sort(key=lambda film: (not film["title"].casefold().startswith(query), film["title"].casefold()))
        return jsonify(items=[{key: film[key] for key in ("key", "title", "year")} for film in films[:12]])

    @api.route("/video-rooms/plans", methods=["GET", "POST"])
    @signed
    def room_plans(user):
        if request.method == "GET":
            with lists.connect() as db:
                rows = db.execute("""SELECT code,owner_id,starts_at,created FROM cv_video_plans p
                    WHERE ended=0 AND MAX(starts_at,created)>=? AND (owner_id=? OR EXISTS
                        (SELECT 1 FROM cv_video_plan_responses r WHERE r.code=p.code AND r.user_id=?))
                    ORDER BY MAX(starts_at,created) DESC LIMIT 25""",
                    (int(time.time()) - _PLAN_RETENTION, user["id"], user["id"])).fetchall()
            return jsonify(plans=[{"code": row["code"], "starts_at": row["starts_at"], "host": row["owner_id"] == user["id"]}
                                  for row in rows])
        body = payload()
        keys, starts = body.get("films"), body.get("starts_at", 0)
        now = int(time.time())
        if (not isinstance(keys, list) or not 1 <= len(keys) <= 3
                or any(not isinstance(key, str) or not 1 <= len(key) <= 1024 for key in keys)):
            forbidden("Choisis entre un et trois films.")
        if type(starts) is not int or starts and not now < starts < 253402300800:
            forbidden("Choisis une date et une heure à venir.")
        films = [room_media(user, {"kind": "movie", "key": key})["key"] for key in keys]
        if len(set(films)) != len(films):
            forbidden("Choisis des films différents.")
        with rooms.lock, lists.connect(write=True) as db:
            db.execute("DELETE FROM cv_video_plans WHERE MAX(starts_at,created)<?", (now - _PLAN_RETENTION,))
            code = new_room_code(db)
            db.execute("INSERT INTO cv_video_plans(code,owner_id,starts_at,created,films) VALUES(?,?,?,?,?)",
                       (code, user["id"], starts, now, json.dumps(films)))
            return jsonify(plan=plan_public(db, plan_row(db, code), user))

    @api.get("/video-rooms/plans/<code>")
    @signed
    def room_plan_view(user, code):
        with rooms.lock:
            rooms.clean(time.monotonic())
            active = code in rooms.rooms
        with lists.connect() as db:
            return jsonify(plan=plan_public(db, plan_row(db, code), user, active))

    @api.post("/video-rooms/plans/<code>/respond")
    @signed
    def room_plan_respond(user, code):
        body = payload()
        with rooms.lock, lists.connect(write=True) as db:
            row = plan_row(db, code)
            if row["ended"]:
                forbidden("Cette soirée est terminée.", 409)
            plan = plan_public(db, row, user)
            rsvp = body.get("rsvp", plan["rsvp"])
            vote = body.get("vote", plan["vote"])
            if rsvp is not None and (not isinstance(rsvp, str) or rsvp not in _PLAN_REPLIES):
                forbidden("Réponse invalide.")
            if "vote" in body and (row["winner"] or len(json.loads(row["films"])) < 2):
                forbidden("Le vote est terminé.", 409)
            if vote is not None and (not isinstance(vote, str) or vote not in {film["key"] for film in plan["films"]}):
                forbidden("Ce film est indisponible pour ton compte.", 403)
            if rsvp is None and vote is None:
                db.execute("DELETE FROM cv_video_plan_responses WHERE code=? AND user_id=?", (code, user["id"]))
            else:
                db.execute("""INSERT INTO cv_video_plan_responses(code,user_id,rsvp,vote) VALUES(?,?,?,?)
                    ON CONFLICT(code,user_id) DO UPDATE SET rsvp=excluded.rsvp,vote=excluded.vote""",
                           (code, user["id"], rsvp, vote))
            return jsonify(plan=plan_public(db, row, user, code in rooms.rooms))

    @api.post("/video-rooms/plans/<code>/start")
    @signed
    def room_plan_start(user, code):
        uid = user["id"]
        with rooms.lock, lists.connect(write=True) as db:
            now = time.monotonic()
            rooms.clean(now)
            row = plan_row(db, code)
            if row["owner_id"] != uid:
                forbidden("Seul l’hôte peut lancer la soirée.", 403)
            if row["ended"]:
                forbidden("Cette soirée est terminée.", 409)
            active = rooms.rooms.get(code)
            if active:
                return room_update(user, active, allowed_room_media(user, active), now)
            plan = plan_public(db, row, user)
            winner = row["winner"] or max(plan["films"], key=lambda film: film["votes"])["key"]
            media = room_media(user, {"kind": "movie", "key": winner})
            db.execute("UPDATE cv_video_plans SET winner=? WHERE code=?", (winner, code))
            rooms.leave(uid)
            room = dict(anchor({"position": 0, "playing": False}, {}, now), code=code, host=uid, version=1,
                        members={}, kind=media["kind"], path=media["file_path"])
            rooms.rooms[code] = room
            return room_update(user, room, media, now)

    @api.post("/video-rooms")
    @signed
    def room_create(user):
        body = payload()
        media = room_media(user, body)
        with rooms.lock, lists.connect() as db:
            now = time.monotonic()
            state = anchor(body, {}, now)
            rooms.clean(now)
            rooms.leave(user["id"])
            code = new_room_code(db)
            room = dict(state, code=code, host=user["id"], version=1, members={},
                        kind=media["kind"], path=media["file_path"])
            rooms.rooms[code] = room
            return room_update(user, room, media, now)

    @api.post("/video-rooms/join")
    @signed
    def room_join(user):
        code = invite_code(payload().get('code'), 'room')
        if not code:
            forbidden("Entre le code du salon à 8 caractères.")
        with rooms.lock:
            now = time.monotonic()
            rooms.clean(now)
            room = rooms.rooms.get(code)
            if not room:
                forbidden("Le salon est introuvable ou terminé.", 404)
            uid = user["id"]
            if uid not in room["members"] and len(room["members"]) >= _MAX_PARTICIPANTS:
                forbidden("Le salon est complet.", 409)
            media = allowed_room_media(user, room)
            if rooms.memberships.get(uid) != code:
                rooms.leave(uid)
            return room_update(user, room, media, now)

    @api.get("/video-rooms/current")
    @signed
    def room_get(user):
        with rooms.lock:
            now = time.monotonic()
            room = current_room(user, now)
            return room_update(user, room, allowed_room_media(user, room), now) if room else jsonify(ok=True, room=None)

    @api.post("/video-rooms/current/control")
    @signed
    def room_control(user):
        body = payload()
        with rooms.lock:
            now = time.monotonic()
            room = current_room(user, now)
            if not room:
                forbidden("Le salon est terminé.", 404)
            if room["host"] != user["id"]:
                forbidden("Seul l’hôte contrôle la lecture du salon.", 403)
            if type(body.get("version")) is not int or body["version"] != room["version"]:
                forbidden("La lecture a déjà changé. Essaie de nouveau.", 409)
            state = anchor(body, room, now)
            media = room_media(user, body) if "kind" in body or "key" in body else allowed_room_media(user, room)
            room.update(state, version=room["version"] + 1, kind=media["kind"], path=media["file_path"])
            return room_update(user, room, media, now)

    @api.delete("/video-rooms/current")
    @signed
    def room_leave(user):
        with rooms.lock, lists.connect(write=True) as db:
            room = rooms.rooms.get(rooms.memberships.get(user["id"]))
            if room and room["host"] == user["id"]:
                db.execute("UPDATE cv_video_plans SET ended=1 WHERE code=?", (room["code"],))
            rooms.leave(user["id"])
        return jsonify(ok=True)

    app.register_blueprint(api)
