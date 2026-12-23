"""Small, resumable, public-source vinyl-appearance catalogue.

Only explicit descriptions of a strictly matched artist/album vinyl release are
painted. These are documented *candidate editions*, never identification of the
listener's physical pressing. Cover colours, cover photographs and downloads are
not inputs. Unknown data keeps the standard black record.
"""
from __future__ import annotations

import hashlib
from contextlib import closing, contextmanager
import json
import os
from pathlib import Path
import re
import sqlite3
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

BLACK = "#181a1d"
MISS_RETRY = 30 * 86400
INVENTORY_INTERVAL = 6 * 3600
PAGE_SIZE = 128
MAX_RESPONSE = 1_000_000
_ALLOWED_HOSTS = {"musicbrainz.org", "api.discogs.com", "coverartarchive.org"}
_MBID = re.compile(r"^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$")
_worker = None
_worker_lock = threading.Lock()


def folded(value):
    value = unicodedata.normalize("NFKD", str(value or "")).casefold()
    return "".join(char for char in value if not unicodedata.combining(char))


def identity(value):
    return "".join(char for char in folded(value) if char.isalnum())


def album_identity(artist, album):
    return hashlib.sha256((identity(artist) + "\x1f" + identity(album)).encode()).hexdigest()


def fallback(status="missing", reason="appearance_unknown"):
    return {"status": status, "colors": [BLACK], "finish": "solid", "source_url": "",
            "edition": "", "provider": "", "match": "none", "reason": reason}


# Named pigments are display approximations of source text, never cover samples.
_PIGMENTS = [
    (r"sea[ -]?foam(?: green)?", "#a6d5c5"), (r"jade(?: green)?", "#669581"),
    (r"baby blue|light blue|bleu clair", "#9fc9e8"),
    (r"light pink|baby pink|rose clair", "#edb6cc"),
    (r"lavender|lavande|lilac|lilas", "#b6a1cf"),
    (r"purple|violet|pourpre", "#8b68b1"), (r"pink|rose", "#da87af"),
    (r"magenta", "#bf548d"), (r"red|rouge", "#c64650"),
    (r"orange|amber|ambre", "#d99a52"), (r"yellow|jaune", "#e2ce70"),
    (r"green|vert|verte", "#6fa67b"), (r"turquoise|teal", "#6aafac"),
    (r"blue|bleu|bleue", "#7098ce"), (r"white|blanc|blanche", "#e4e3df"),
    (r"cream|creme|ivory|ivoire", "#ded5bc"), (r"gold|golden|dore", "#b99a51"),
    (r"silver|argent|argente", "#abb2ba"), (r"grey|gray|gris", "#8e949a"),
    (r"brown|brun|marron|mahogany", "#916d57"), (r"black|noir|noire", BLACK),
]
_PACKAGING = re.compile(r"\b(?:covers?|sleeves?|jackets?|labels?|pochettes?|etiquettes?|obis?|stickers?|posters?|booklets?|inserts?|box(?:es)?|boxsets?|embossed)\b")


def parse_appearance(description, *, format_text=False):
    """Parse explicit vinyl material text; ignore packaging/label colours."""
    text = folded(description)[:2000]
    if not text.strip():
        return None
    # Format free text may also describe a jacket. A non-record colour is not
    # allowed to become a record pigment, even in an otherwise valid release.
    if _PACKAGING.search(text):
        clauses = re.split(r"[,;\n]|\bwith\b", text)
        explicit = [part for part in clauses if re.search(r"\b(?:vinyl|vinyle|record|disc|pressing|lp)\b", part)
                    and not _PACKAGING.search(part)]
        if not explicit:
            return None
        text = " ".join(explicit)
    picture = bool(re.search(r"\bpicture[ -]?disc\b|\bpictured\b", text))
    transparent = bool(re.search(r"\b(?:clear|transparent|translucent|translucide|crystal[ -]?clear)\b", text))
    finish = ("picture" if picture else "splatter" if re.search(r"\bsplatter(?:ed)?\b|\bsplashed\b", text)
              else "marble" if re.search(r"\bmarbl(?:e|ed|ing)\b|\bmottle(?:d)?\b|\bmarbre\b|\bsmoke(?:d)?\b", text)
              else "transparent" if transparent else "solid")
    colors, consumed = [], []
    for pattern, pigment in _PIGMENTS:
        for match in re.finditer(r"\b(?:" + pattern + r")\b", text):
            if any(match.start() < end and match.end() > start for start, end in consumed):
                continue
            consumed.append((match.start(), match.end()))
            colors.append((match.start(), pigment))
    colors = list(dict.fromkeys(pigment for _, pigment in sorted(colors)))[:3]
    if not colors:
        if transparent:
            colors = ["#d8e1e7"]
        elif picture:
            colors = [BLACK]
        else:
            return None
    # A random artist/title word is never sent here: callers restrict this to
    # the release disambiguation or the vinyl format's own free-text field.
    return {"colors": colors, "finish": finish, "transparent": transparent}


def _credit_names(release, discogs=False):
    entries = release.get("artists" if discogs else "artist-credit") or []
    names = []
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        name = entry.get("name") if discogs else (entry.get("artist") or {}).get("name") or entry.get("name")
        if name:
            names.append(re.sub(r"\s*\(\d+\)$", "", str(name)))
    return names


def _matches(release, artist, album, *, discogs=False):
    if identity(release.get("title")) != identity(album):
        return False
    names = _credit_names(release, discogs)
    wanted = identity(artist)
    # Require the complete album credit, not one guest among unrelated artists.
    return bool(wanted and names and wanted == identity(" ".join(names)))


def _vinyl(release):
    return any(isinstance(medium, dict) and "vinyl" in folded(medium.get("format"))
               for medium in release.get("media", []))


def _edition(release):
    return " · ".join(str(release.get(key) or "").strip() for key in ("disambiguation", "date", "country")
                      if str(release.get(key) or "").strip())[:240] or "Édition vinyle répertoriée"


def _found(appearance, release, provider, source_url, candidate_count=1):
    return {"status": "found", **appearance, "source_url": source_url,
            "edition": _edition(release), "provider": provider, "match": "album_candidate",
            "edition_candidates": candidate_count, "reason": "documented_vinyl_edition"}


class ProviderUnavailable(RuntimeError):
    def __init__(self, message, retry_after=300):
        super().__init__(message)
        self.retry_after = max(60, min(86400, float(retry_after)))


class _SameProviderRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        old,new=urllib.parse.urlparse(req.full_url),urllib.parse.urlparse(newurl)
        is_archive=lambda host:host=="archive.org" or (host or "").endswith(".archive.org")
        archive=(old.hostname=="coverartarchive.org" or is_archive(old.hostname)) and is_archive(new.hostname)
        if (new.scheme!="https" and not (archive and new.scheme=="http")) or (new.hostname!=old.hostname and not archive):
            raise ProviderUnavailable("provider_redirect_rejected", 3600)
        return super().redirect_request(req, fp, code, msg, headers, newurl.replace("http://","https://",1))


class PublicClient:
    """One worker, a shared per-provider cadence, bounded JSON and backoff."""
    def __init__(self, *, interval=1.1, timeout=12):
        self.interval, self.timeout = max(1.05, interval), timeout
        self.last, self.blocked = {}, {}
        self.lock = threading.Lock()
        self.opener = urllib.request.build_opener(_SameProviderRedirect())

    def get_json(self, url):
        parsed = urllib.parse.urlparse(url)
        if parsed.scheme != "https" or parsed.hostname not in _ALLOWED_HOSTS:
            raise ValueError("Only fixed public metadata providers are allowed")
        host = parsed.hostname
        with self.lock:
            now = time.monotonic()
            if self.blocked.get(host, 0) > now:
                raise ProviderUnavailable("provider_cooldown", self.blocked[host] - now)
            time.sleep(max(0, self.interval - (now - self.last.get(host, -self.interval))))
            self.last[host] = time.monotonic()
            req = urllib.request.Request(url, headers={"User-Agent": "CineVaultVinylMetadata/1.0 (personal music library)",
                                                      "Accept": "application/json"})
            if host=="api.discogs.com" and os.environ.get("CV_DISCOGS_TOKEN"):
                req.add_header("Authorization","Discogs token="+os.environ["CV_DISCOGS_TOKEN"])
            try:
                with self.opener.open(req, timeout=self.timeout) as response:
                    raw = response.read(MAX_RESPONSE + 1)
                if len(raw) > MAX_RESPONSE:
                    raise ProviderUnavailable("metadata_too_large", 3600)
                result = json.loads(raw)
                if not isinstance(result, dict):
                    raise ValueError("Expected a metadata object")
                return result
            except urllib.error.HTTPError as error:
                if error.code == 404:
                    return {}
                delay = 3600 if error.code in (401, 403) else 300
                try:
                    delay = max(delay, min(86400, float(error.headers.get("Retry-After", delay))))
                except (TypeError, ValueError):
                    pass
                self.blocked[host] = time.monotonic() + delay
                raise ProviderUnavailable("provider_http_" + str(error.code), delay) from error
            except (OSError, ValueError) as error:
                self.blocked[host] = time.monotonic() + 300
                raise ProviderUnavailable("provider_unavailable", 300) from error

    def image_size(self,url):
        from music_physical_editions import image_size
        return image_size(url)


def resolve_album(artist, album, client):
    """At most three bounded GETs: MB search/detail, one linked Discogs release."""
    artist, album = str(artist or "").strip()[:250], str(album or "").strip()[:300]
    if not identity(artist) or not identity(album) or identity(artist) in {"inconnu", "unknown", "variousartists"}:
        return fallback(reason="incomplete_album_metadata")
    quote = lambda value: re.sub(r'([+\-!(){}\[\]^"~*?:\\/|&])', r'\\\1', value)
    query = f'artist:"{quote(artist)}" AND release:"{quote(album)}" AND format:(12vinyl OR 10vinyl OR 7vinyl OR vinyl)'
    search = client.get_json("https://musicbrainz.org/ws/2/release/?" + urllib.parse.urlencode({"query": query, "fmt": "json", "limit": 100}))
    candidates = [release for release in search.get("releases", [])[:100] if isinstance(release, dict)
                  and _MBID.fullmatch(str(release.get("id", ""))) and _vinyl(release)
                  and _matches(release, artist, album) and release.get("status", "Official") == "Official"]
    identities = {tuple((credit.get("artist") or {}).get("id") for credit in release.get("artist-credit", []) if isinstance(credit, dict))
                  for release in candidates}
    if len(identities) > 1:
        return fallback(reason="ambiguous_artist_credit")
    if not candidates:
        return fallback(reason="no_matching_vinyl_release")
    documented = []
    for release in candidates:
        appearance = parse_appearance(release.get("disambiguation", ""))
        if appearance:
            # Prefer a documented coloured physical edition; this is explicitly
            # disclosed as a candidate, never the user's particular pressing.
            score = int(appearance["colors"] != [BLACK]) * 2 + int(appearance["finish"] != "picture")
            documented.append((-score, release["id"], release, appearance))
    if documented:
        _, _, release, appearance = sorted(documented, key=lambda row: row[:2])[0]
        return _found(appearance, release, "musicbrainz", "https://musicbrainz.org/release/" + release["id"], len(candidates))
    chosen = sorted(candidates, key=lambda row: row["id"])[0]
    detail = client.get_json("https://musicbrainz.org/ws/2/release/" + chosen["id"] + "?" + urllib.parse.urlencode({"inc": "artist-credits+url-rels", "fmt": "json"}))
    if not _matches(detail, artist, album):
        return fallback(reason="release_identity_not_confirmed")
    appearance = parse_appearance(detail.get("disambiguation", ""))
    if appearance:
        return _found(appearance, detail, "musicbrainz", "https://musicbrainz.org/release/" + chosen["id"], len(candidates))
    ids = []
    for relation in detail.get("relations", [])[:100]:
        if isinstance(relation, dict):
            match = re.match(r"^https?://(?:www\.)?discogs\.com/(?:[a-z]{2}/)?release/(\d{1,12})(?:[-/?#]|$)", str((relation.get("url") or {}).get("resource", "")))
            if match:
                ids.append(match[1])
    if not ids:
        return fallback(reason="appearance_not_documented")
    release_id = sorted(set(ids), key=int)[0]
    discogs = client.get_json("https://api.discogs.com/releases/" + release_id)
    if not _matches(discogs, artist, album, discogs=True):
        return fallback(reason="linked_release_identity_mismatch")
    formats = [entry for entry in discogs.get("formats", []) if isinstance(entry, dict) and folded(entry.get("name")) == "vinyl"]
    for entry in formats[:8]:
        description = str(entry.get("text") or "") + " " + " ".join(str(v) for v in entry.get("descriptions", [])[:20])
        appearance = parse_appearance(description, format_text=True)
        if appearance:
            public = {"disambiguation": description.strip(), "date": discogs.get("year"), "country": discogs.get("country")}
            return _found(appearance, public, "discogs", "https://www.discogs.com/release/" + release_id, len(candidates))
    return fallback(reason="appearance_not_documented")


class Store:
    def __init__(self, path):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self.connect() as connection:
            connection.execute("PRAGMA journal_mode=WAL")
            connection.executescript("""CREATE TABLE IF NOT EXISTS albums(
                key TEXT PRIMARY KEY,artist TEXT NOT NULL,album TEXT NOT NULL,status TEXT NOT NULL DEFAULT 'pending',
                result TEXT NOT NULL DEFAULT '{}',checked REAL NOT NULL DEFAULT 0,next_attempt REAL NOT NULL DEFAULT 0,
                attempts INTEGER NOT NULL DEFAULT 0,priority REAL NOT NULL DEFAULT 0);
                CREATE INDEX IF NOT EXISTS vinyl_due ON albums(status,next_attempt,priority);
                CREATE TABLE IF NOT EXISTS state(key TEXT PRIMARY KEY,value TEXT NOT NULL);""")

    @contextmanager
    def connect(self):
        connection = sqlite3.connect(self.path, timeout=2)
        connection.row_factory = sqlite3.Row
        try:
            with connection:
                yield connection
        finally:
            connection.close()

    def ensure(self, rows, *, priority=0):
        with self.connect() as connection:
            connection.executemany("INSERT INTO albums(key,artist,album,priority) VALUES(?,?,?,?) ON CONFLICT(key) DO UPDATE SET priority=excluded.priority WHERE albums.status!='found' AND excluded.priority>albums.priority",
                                   [(album_identity(row["artist"], row["album"]), str(row["artist"])[:250], str(row["album"])[:300], priority) for row in rows])

    def get(self, artist, album):
        with self.connect() as connection:
            row = connection.execute("SELECT status,result FROM albums WHERE key=?", (album_identity(artist, album),)).fetchone()
        if not row:
            return fallback("pending", "queued")
        if row["status"] == "pending":
            return fallback("pending", "queued")
        try:
            return json.loads(row["result"])
        except (ValueError, TypeError):
            return fallback("pending", "cache_recovery")

    def get_many(self, tracks):
        keys = list(dict.fromkeys(album_identity(track["artist"], track["album"]) for track in tracks))
        if not keys:
            return {}
        with self.connect() as connection:
            rows = connection.execute("SELECT key,status,result FROM albums WHERE key IN (" + ",".join("?" for _ in keys) + ")", keys).fetchall()
        results = {}
        for row in rows:
            try:
                results[row["key"]] = json.loads(row["result"]) if row["status"] != "pending" else fallback("pending", "queued")
            except (ValueError, TypeError):
                results[row["key"]] = fallback("pending", "cache_recovery")
        return results

    def next_due(self, now=None):
        with self.connect() as connection:
            row = connection.execute("SELECT * FROM albums WHERE status!='found' AND next_attempt<=? ORDER BY priority DESC,key LIMIT 1", (time.time() if now is None else now,)).fetchone()
        return dict(row) if row else None

    def save(self, row, result, *, retry_after=None, now=None):
        now = time.time() if now is None else now
        status = result["status"]
        next_attempt = 0 if status == "found" else now + (retry_after if retry_after is not None else MISS_RETRY)
        with self.connect() as connection:
            connection.execute("UPDATE albums SET status=?,result=?,checked=?,next_attempt=?,attempts=attempts+1,priority=0 WHERE key=? AND status!='found'",
                               (status, json.dumps(result, ensure_ascii=False, separators=(",", ":")), now, next_attempt, row["key"]))

    def state(self, key, default=""):
        with self.connect() as connection:
            row = connection.execute("SELECT value FROM state WHERE key=?", (key,)).fetchone()
        return row[0] if row else default

    def set_state(self, key, value):
        with self.connect() as connection:
            connection.execute("INSERT INTO state VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", (key, str(value)))


def _track_rows(music_db, ids=None, cursor=""):
    path = Path(music_db).resolve()
    if not path.is_file():
        return []
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=2)) as connection:
        connection.row_factory = sqlite3.Row
        fields = "id,COALESCE(NULLIF(album_artist,''),NULLIF(primary_artist,''),artist,'') AS artist,COALESCE(album,'') AS album"
        if ids is not None:
            if not ids:
                return []
            rows = connection.execute("SELECT " + fields + " FROM tracks WHERE id IN (" + ",".join("?" for _ in ids) + ")", list(ids)).fetchall()
        else:
            rows = connection.execute("SELECT " + fields + " FROM tracks WHERE id>? ORDER BY id LIMIT ?", (cursor, PAGE_SIZE)).fetchall()
    return [dict(row) for row in rows]


def discover_page(store, music_db):
    """Durable cursor, bounded read-only inventory page, no network or media IO."""
    cursor = store.state("inventory_cursor")
    rows = _track_rows(music_db, cursor=cursor)
    store.ensure(rows)
    complete = len(rows) < PAGE_SIZE
    store.set_state("inventory_cursor", "" if complete else rows[-1]["id"])
    return {"done": complete, "scanned": len(rows)}


class Worker:
    def __init__(self, root, music_db, *, client=None, busy=None):
        self.root, self.music_db = Path(root), Path(music_db)
        self.physical = client is None
        if self.physical:
            from music_physical_editions import store
            self.store = store(self.root)
        else:
            self.store = Store(self.root / "cache" / "music_vinyl_metadata.sqlite3")
        self.client, self.busy = client or PublicClient(), busy
        self.wake, self.stop = threading.Event(), threading.Event()
        self.thread = None

    def process_one(self):
        if self.physical:
            from music_physical_editions import acquire_job,release_job
            handle=acquire_job(self.root)
            if handle is None:return {"status":"pending","cooldown":3}
            try:
                remaining=float(self.store.state("provider_after","0"))-time.time()
                if remaining>0:return {"status":"pending","cooldown":remaining}
                outcome=self._process_one()
                if outcome and outcome.get("cooldown",0)>=60:self.store.set_state("provider_after",time.time()+outcome["cooldown"])
                return outcome
            finally:release_job(handle)
        return self._process_one()

    def _process_one(self):
        row = self.store.next_due()
        if not row:
            return None
        try:
            self.store.set_state("current_album",row["artist"]+" — "+row["album"])
            self.store.set_state("worker_heartbeat",time.time())
            if self.physical:
                from music_physical_editions import isolated
                result = isolated(self.root,row["artist"],row["album"])
            else:
                result = resolve_album(row["artist"], row["album"], self.client)
            self.store.save(row, result)
            if result.get("provider_cooldown"):
                return {"status":result["status"],"cooldown":result["provider_cooldown"]}
        except ProviderUnavailable as error:
            # Les tentatives antérieures du même album incluent les réussites :
            # elles ne doivent pas transformer une pause fournisseur en jours d'arrêt.
            delay = error.retry_after
            result = fallback("pending", str(error)[:80])
            self.store.save(row, result, retry_after=max(delay,min(3600,60*2**min(row['attempts'],6))))
            return {"status": "pending", "cooldown": delay}
        except (TypeError, ValueError, KeyError, IndexError, AttributeError):
            # Malformed optional provider fields must not pin this album at the
            # front of the durable queue forever or affect playback requests.
            self.store.save(row, fallback("pending", "invalid_provider_metadata"), retry_after=3600)
            return {"status": "pending", "row_retry": 3600}
        except (TimeoutError,OSError,RuntimeError):
            self.store.save(row,fallback("pending","worker_retry"),retry_after=300)
            return {"status":"pending","row_retry":300}
        return {"status": result["status"]}

    def run(self):
        self.wake.wait(20)
        next_inventory, inventory_active, reported, counts = 0, False, 0, {"found": 0, "missing": 0}
        while not self.stop.is_set():
            try:
                if self.busy and self.busy():
                    self.stop.wait(3)
                    continue
                if self.wake.is_set():
                    self.wake.clear()
                    next_inventory = 0
                if time.time() >= next_inventory:
                    inventory_active = True
                if inventory_active:
                    if self.physical:
                        from music_physical_editions import discover_page as physical_page
                        page = physical_page(self.store,self.music_db)
                    else:
                        page = discover_page(self.store, self.music_db)
                    if page["done"]:
                        inventory_active = False
                        next_inventory = time.time() + INVENTORY_INTERVAL
                outcome = self.process_one()
                if outcome:
                    if outcome["status"] in counts:
                        counts[outcome["status"]] += 1
                    if time.monotonic() - reported >= 60:
                        if outcome.get("cooldown"):
                            print(f"[music-editions] source differee; reprise dans {int(outcome['cooldown'])} s", flush=True)
                        else:
                            print(f"[music-editions] editions: {counts['found']} trouvees, {counts['missing']} non repertoriees", flush=True)
                        reported = time.monotonic()
                    if outcome.get("cooldown"):
                        self.stop.wait(min(300, outcome["cooldown"]))
                self.wake.wait(.1 if inventory_active else 2)
            except Exception as error:
                if time.monotonic() - reported >= 60:
                    print("[music-vinyl] reprise differee: " + type(error).__name__, flush=True)
                    reported = time.monotonic()
                self.stop.wait(30)


def start(*, root, music_db, busy=None):
    global _worker
    with _worker_lock:
        if _worker is None:
            _worker = Worker(root, music_db, busy=busy)
            _worker.thread = threading.Thread(target=_worker.run, name="music-vinyl-metadata", daemon=True)
            _worker.thread.start()
        return _worker


def notify_library_changed():
    if _worker is not None:
        _worker.wake.set()


def register_routes(app, *, root, music_db, current_user, resolve_id=None):
    """Authenticated, cheap batch cache access; never does provider IO inline."""
    from flask import jsonify, request
    from music_physical_editions import store as physical_store, public, register_routes as register_physical_routes
    register_physical_routes(app,root,current_user)

    @app.get("/api/music/editions-status")
    def music_editions_status():
        if not current_user():return jsonify({"error":"auth"}),401
        store=physical_store(root)
        with store.connect() as c:
            counts={row['status']:row['n'] for row in c.execute('SELECT status,COUNT(*) n FROM albums GROUP BY status')}
            supports={'vinyl':0,'cd':0,'both':0,'scanned':0}
            from music_physical_editions import available_formats
            for row in c.execute("SELECT result FROM albums WHERE status='found'"):
                try:value=json.loads(row['result'])
                except ValueError:continue
                formats=available_formats(value)
                for kind in formats:supports[kind]+=1
                supports['both']+=len(formats)==2
                supports['scanned']+=any(e.get('artwork',{}).get('medium',{}).get('cache') for e in (value.get('editions') or {'one':value}).values())
        response=jsonify({"total":sum(counts.values()),"identified":counts.get('found',0),"pending":counts.get('pending',0),"unlisted":counts.get('missing',0),**supports,"current":store.state('current_album'),"heartbeat":store.state('worker_heartbeat'),"provider_after":store.state('provider_after','0')})
        response.headers['Cache-Control']='private, no-store'
        return response

    @app.get("/api/music/vinyl-appearance")
    def music_vinyl_appearance():
        if not current_user():
            return jsonify({"error": "auth"}), 401
        raw = request.args.get("ids", "")
        ids = [part.strip() for part in raw.split(",") if part.strip()]
        raw_keys=request.args.get("keys","")
        keys=[part.strip() for part in raw_keys.split(",") if part.strip()]
        if len(ids)+len(keys) > 64 or len(raw)+len(raw_keys) > 13000 or any(not re.fullmatch(r"[A-Za-z0-9_-]{1,200}", tid) for tid in ids+keys):
            return jsonify({"error": "invalid_ids", "limit": 64}), 400
        ids = list(dict.fromkeys(ids))
        keys=list(dict.fromkeys(keys))
        if not ids and not keys:
            return jsonify({"items": {},"albums":{}})
        items = {tid: fallback(reason="unknown_track") for tid in ids}
        album_items={key:fallback(reason="unknown_album") for key in keys}
        try:
            aliases = {tid: tid for tid in ids}
            if resolve_id and Path(music_db).is_file():
                with closing(sqlite3.connect(Path(music_db).resolve().as_uri() + "?mode=ro", uri=True, timeout=2)) as connection:
                    connection.row_factory = sqlite3.Row
                    aliases = {tid: resolve_id(connection, tid) for tid in ids}
            tracks = _track_rows(music_db, ids=list(dict.fromkeys(aliases.values())))
            if tracks:
                store = physical_store(root)
                store.ensure(tracks, priority=time.time())
                cached = store.get_many(tracks)
                by_id = {track["id"]: track for track in tracks}
                for tid, canonical in aliases.items():
                    if canonical in by_id:
                        track = by_id[canonical]
                        items[tid] = public(cached.get(album_identity(track["artist"], track["album"]), fallback("pending", "queued")))
            if keys and Path(music_db).is_file():
                with closing(sqlite3.connect(Path(music_db).resolve().as_uri()+"?mode=ro",uri=True,timeout=2)) as connection:
                    connection.row_factory=sqlite3.Row
                    albums=[dict(r) for r in connection.execute("SELECT album_key,artist,album FROM track_albums WHERE album_key IN ("+",".join("?" for _ in keys)+") GROUP BY album_key",keys)]
                store=physical_store(root);store.ensure(albums,priority=time.time());cached=store.get_many(albums)
                for album in albums:album_items[album["album_key"]]=public(cached.get(album_identity(album["artist"],album["album"]),fallback("pending","queued")))
        except (OSError, sqlite3.Error):
            items = {tid: fallback("pending", "catalogue_unavailable") for tid in ids}
            album_items={key:fallback("pending","catalogue_unavailable") for key in keys}
        response = jsonify({"items": items,"albums":album_items})
        response.headers["Cache-Control"] = "private, no-store"
        return response
