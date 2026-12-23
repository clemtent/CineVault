"""Small, on-demand public community TTML catalogue for local music.

No service credentials, media edits, database imports, guessed word timestamps,
or import-time workers. Metadata is CC0 in the upstream AMLL repository; the
recording/version still has to match. A line LRC can remain visible while this
optional lookup runs in the background.
"""
from __future__ import annotations

from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
import copy
import hashlib
import json
import math
import os
from pathlib import Path
import re
import stat
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

from app.core.lyrics_timing import LyricsFormatError, PARSER_REVISION, parse_ttml

REPOSITORY = "https://github.com/amll-dev/amll-ttml-db"
RAW_BASE = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main/"
INDEX_URL = RAW_BASE + "metadata/raw-lyrics-index.jsonl"
DEFAULT_CACHE = Path(__file__).resolve().parents[2] / "cache" / "music_lyrics_catalog"
INDEX_TTL = 24 * 3600
INDEX_STALE = 7 * 24 * 3600
POSITIVE_TTL = 7 * 24 * 3600
NEGATIVE_TTL = 24 * 3600
NETWORK_TTL = 15 * 60
MAX_INDEX_BYTES = 4 * 1024 * 1024
MAX_INDEX_CACHE = 2 * 1024 * 1024
MAX_TTML_BYTES = 2 * 1024 * 1024
MAX_CACHE_BYTES = 32 * 1024 * 1024
MAX_ENTRIES = 128
MAX_PENDING = 8
MAX_INDEX_RECORDS = 15000
_FILE = re.compile(r"^[0-9]{10,16}-[0-9]{1,20}-[A-Za-z0-9]{8}\.ttml$")
_ENTRY = re.compile(r"^track-[0-9a-f]{64}\.json$")
_LOGIN = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9-]{0,38}$")
_REPARSE = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)


class CatalogError(ValueError):
    pass


def _norm(value):
    # Punctuation/accents are harmless differences; version words are never removed.
    text = unicodedata.normalize("NFKD", str(value or "")[:1500]).casefold()
    text = "".join(c for c in text if not unicodedata.combining(c))
    return " ".join(re.sub(r"[^\w]+", " ", text, flags=re.UNICODE).replace("_", " ").split())


def _number(value):
    if isinstance(value, bool):
        return None
    try:
        n = float(value)
        return n if math.isfinite(n) and 0 < n <= 86400 else None
    except (TypeError, ValueError, OverflowError):
        return None


def _texts(value, limit=16):
    if not isinstance(value, list):
        return []
    out = []
    for text in value[:limit]:
        if not isinstance(text, str) or not 0 < len(text) <= 500:
            continue
        text = "".join(c for c in text if unicodedata.category(c)[0] != "C").strip()
        if text and text not in out:
            out.append(text)
    return out


def _metadata(item):
    if not isinstance(item, dict) or not _FILE.fullmatch(str(item.get("rawLyricFile", ""))):
        return None
    data, raw_data = {}, {}
    pairs = item.get("metadata")
    if not isinstance(pairs, list) or len(pairs) > 100:
        return None
    for pair in pairs:
        if isinstance(pair, list) and len(pair) == 2 and isinstance(pair[0], str):
            raw_data[pair[0]] = pair[1]
            data[pair[0]] = _texts(pair[1])
    titles, artists = data.get("musicName", []), data.get("artists", [])
    if not titles or not artists:
        return None
    duration = None
    # Explicit units only. A TTML's last sung syllable is NOT the audio duration.
    for key, factor in (("duration_ms", .001), ("durationMs", .001),
                        ("durationSeconds", 1), ("duration", 1)):
        values = raw_data.get(key, [])
        if values:
            try:
                if not isinstance(values, list) or isinstance(values[0], bool):
                    return None
                candidate = _number(float(values[0]) * factor)
            except (TypeError, ValueError, OverflowError):
                candidate = None
            if candidate is None or duration is not None and abs(candidate - duration) > .01:
                return None
            duration = candidate
    return {"file": item["rawLyricFile"], "titles": titles, "artists": artists,
            "albums": data.get("album", []), "isrcs": data.get("isrc", []),
            "duration": duration, "authors": data.get("ttmlAuthorGithubLogin", [])}


def _valid_record(value):
    if not isinstance(value, dict) or not _FILE.fullmatch(str(value.get("file", ""))):
        return None
    titles, artists = _texts(value.get("titles")), _texts(value.get("artists"))
    if not titles or not artists:
        return None
    duration = value.get("duration")
    if duration is not None and _number(duration) is None:
        return None
    return {"file": value["file"], "titles": titles, "artists": artists,
            "albums": _texts(value.get("albums")), "isrcs": _texts(value.get("isrcs")),
            "duration": float(duration) if duration is not None else None,
            "authors": _texts(value.get("authors"))}


def _track(value):
    if not isinstance(value, dict):
        return None
    title = _norm(value.get("title"))
    artists = {_norm(value.get("primary_artist")), _norm(value.get("artist"))} - {""}
    duration = _number(value.get("duration"))
    if not title or len(title) > 500 or not artists or duration is None:
        return None
    return {"title": title, "artists": sorted(artists), "album": _norm(value.get("album")),
            "duration": round(duration, 3), "isrc": re.sub(r"[^A-Z0-9]", "", str(value.get("isrc") or "").upper())[:32]}


def _key(track):
    return hashlib.sha256(json.dumps(track, sort_keys=True, ensure_ascii=False).encode("utf-8")).hexdigest()


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _fetch(url, limit):
    # All URLs are constructed from the fixed repository. Redirects never expand it.
    if url != INDEX_URL:
        prefix = RAW_BASE + "raw-lyrics/"
        if not url.startswith(prefix) or not _FILE.fullmatch(url[len(prefix):]):
            raise CatalogError("source_url")
    request = urllib.request.Request(url, headers={
        "User-Agent": "CineVault/1.0 (on-demand community TTML)", "Accept-Encoding": "identity"})
    opener = urllib.request.build_opener(_NoRedirect())
    deadline = time.monotonic() + 20
    with opener.open(request, timeout=12) as response:
        if response.status != 200 or response.headers.get("Content-Encoding", "identity").lower() not in ("identity", ""):
            raise CatalogError("source_response")
        try:
            if int(response.headers.get("Content-Length", 0)) > limit:
                raise CatalogError("source_too_large")
        except ValueError as error:
            raise CatalogError("source_length") from error
        chunks, total = [], 0
        while True:
            if time.monotonic() > deadline:
                raise CatalogError("source_timeout")
            # read1 yields available chunks rather than waiting for a full 64KiB
            # from a slowly trickling server. The socket also has a 12s timeout.
            part = getattr(response, "read1", response.read)(min(65536, limit + 1 - total))
            if not part:
                break
            total += len(part)
            if total > limit:
                raise CatalogError("source_too_large")
            chunks.append(part)
        raw = b"".join(chunks)
    if b"<html" in raw[:1024].lower() or b"<!doctype html" in raw[:1024].lower():
        raise CatalogError("source_html")
    return raw


class LyricsCatalog:
    """Injectable instance for isolated tests; module functions use one lazy instance."""
    def __init__(self, cache_dir=DEFAULT_CACHE, fetcher=None, clock=None):
        self.root = Path(cache_dir).absolute()
        self._root_blocked = False
        # Windows may spell TEMP with an 8.3 alias. Canonicalise that harmless
        # spelling only after rejecting every existing reparse/junction ancestor.
        for ancestor in (self.root, *self.root.parents):
            try:
                info = ancestor.lstat()
                if ancestor.is_symlink() or getattr(info, "st_file_attributes", 0) & _REPARSE:
                    self._root_blocked = True; break
            except FileNotFoundError:
                continue
            except OSError:
                self._root_blocked = True; break
        if not self._root_blocked:
            self.root = self.root.resolve()
        self.fetcher = fetcher or _fetch
        self.clock = clock or time.time
        self._lock = threading.RLock()
        self._executor = None
        self._pending = {}
        self._memory = OrderedDict()
        self._index = None
        self._index_at = 0
        self._index_retry = 0

    def _safe_root(self, create=False):
        if self._root_blocked:
            return False
        if create:
            # Do not mkdir through a substituted/junction parent, even before the
            # cache folder itself exists. No external folder is an eviction target.
            for ancestor in (self.root, *self.root.parents):
                try:
                    info = ancestor.lstat()
                except FileNotFoundError:
                    continue
                except OSError:
                    return False
                if ancestor.is_symlink() or getattr(info, "st_file_attributes", 0) & _REPARSE or ancestor.resolve() != ancestor:
                    return False
                break
            self.root.mkdir(parents=True, exist_ok=True)
        try:
            info = self.root.lstat()
            if not stat.S_ISDIR(info.st_mode) or self.root.is_symlink() or getattr(info, "st_file_attributes", 0) & _REPARSE:
                return False
            return self.root.resolve() == self.root
        except OSError:
            return False

    def _read(self, name, limit):
        if not self._safe_root():
            return None
        path = self.root / name
        try:
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or path.is_symlink() or getattr(info, "st_file_attributes", 0) & _REPARSE or info.st_size > limit:
                return None
            with path.open("rb") as stream:
                raw = stream.read(limit + 1)
            return json.loads(raw) if len(raw) <= limit else None
        except (OSError, ValueError, UnicodeError):
            return None

    def _write(self, name, data, limit):
        if name != "index.json" and not _ENTRY.fullmatch(name):
            return
        raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        if len(raw) > limit or not self._safe_root(create=True):
            return
        destination = self.root / name
        temporary = self.root / ("." + name + "." + str(os.getpid()) + "." + str(threading.get_ident()) + ".tmp")
        try:
            with temporary.open("xb") as stream:
                stream.write(raw); stream.flush(); os.fsync(stream.fileno())
            os.replace(temporary, destination)
        finally:
            try:
                temporary.unlink(missing_ok=True)
            except OSError:
                pass

    def _prune(self):
        if not self._safe_root():
            return
        files = []
        for path in self.root.iterdir():
            if not _ENTRY.fullmatch(path.name):
                continue
            try:
                info = path.lstat()
                if stat.S_ISREG(info.st_mode) and not path.is_symlink() and not getattr(info, "st_file_attributes", 0) & _REPARSE:
                    files.append((info.st_mtime, info.st_size, path))
            except OSError:
                pass
        files.sort(reverse=True, key=lambda row: row[0])
        total = 0
        for index, (modified, size, path) in enumerate(files):
            total += size
            if index < MAX_ENTRIES and total <= MAX_CACHE_BYTES:
                continue
            try:
                if self._safe_root() and path.parent == self.root:
                    path.unlink()
            except OSError:
                pass

    def _load_index(self):
        now = self.clock()
        if self._index is None:
            cached = self._read("index.json", MAX_INDEX_CACHE)
            if isinstance(cached, dict) and cached.get("version") == 1 and isinstance(cached.get("records"), list) and len(cached["records"]) <= MAX_INDEX_RECORDS:
                records = [_valid_record(row) for row in cached["records"]]
                stamp = cached.get("fetched_at")
                if records and all(records) and isinstance(stamp, (float, int)) and 0 <= now - stamp <= INDEX_STALE:
                    self._index, self._index_at = records, stamp
        if self._index is not None and 0 <= now - self._index_at <= INDEX_TTL:
            return self._index
        if now < self._index_retry:
            return self._index if self._index is not None and now - self._index_at <= INDEX_STALE else None
        try:
            raw = self.fetcher(INDEX_URL, MAX_INDEX_BYTES)
            if not isinstance(raw, bytes) or len(raw) > MAX_INDEX_BYTES:
                raise CatalogError("index_size")
            records, seen = [], set()
            for line in raw.decode("utf-8-sig").splitlines():
                if not line.strip():
                    continue
                if len(line) > 65536:
                    raise CatalogError("index_line_size")
                record = _metadata(json.loads(line))
                if record and record["file"] not in seen:
                    seen.add(record["file"]); records.append(record)
                if len(records) > MAX_INDEX_RECORDS:
                    raise CatalogError("index_records")
            if not records:
                raise CatalogError("index_empty")
            self._index, self._index_at, self._index_retry = records, now, 0
            self._write("index.json", {"version": 1, "fetched_at": now, "records": records}, MAX_INDEX_CACHE)
            return records
        except (OSError, ValueError, UnicodeError, urllib.error.URLError):
            self._index_retry = now + NETWORK_TTL
            return self._index if self._index is not None and now - self._index_at <= INDEX_STALE else None

    def _match(self, track, records):
        candidates = [r for r in records if track["title"] in {_norm(t) for t in r["titles"]}
                      and set(track["artists"]) & {_norm(a) for a in r["artists"]}]
        if not candidates:
            return None, "not_found"
        if track["isrc"]:
            exact_isrc = [r for r in candidates if track["isrc"] in {re.sub(r"[^A-Z0-9]", "", s.upper()) for s in r["isrcs"]}]
            if exact_isrc:
                candidates = exact_isrc
            elif any(r["isrcs"] for r in candidates):
                return None, "isrc_mismatch"
        if track["album"]:
            albums = [r for r in candidates if track["album"] in {_norm(a) for a in r["albums"]}]
            if albums:
                candidates = albums
            elif any(r["albums"] for r in candidates):
                return None, "album_mismatch"
        known_duration = [r for r in candidates if r["duration"] is not None and abs(r["duration"] - track["duration"]) <= 2]
        if known_duration:
            candidates = known_duration
        else:
            candidates = [r for r in candidates if r["duration"] is None]
            if not candidates:
                return None, "duration_mismatch"
        # Historical submissions can contain several legitimate versions. Never
        # silently pick the first or the newest simply because the names agree.
        candidates = {r["file"]: r for r in candidates}
        if len(candidates) != 1:
            return None, "ambiguous"
        return next(iter(candidates.values())), "matched"

    def _payload(self, record, text, track):
        result = parse_ttml(text)
        if not result.get("synced") or not result.get("lines"):
            raise CatalogError("untimed_ttml")
        latest = max(max(float(line.get("end", line["t"])),
                         max((float(w.get("end", w["t"])) for w in line.get("words", [])), default=0))
                     for line in result["lines"])
        if latest > track["duration"] + 2:
            raise CatalogError("duration_mismatch")
        authors = [{"name": author, "url": "https://github.com/" + author}
                   for author in record.get("authors", []) if _LOGIN.fullmatch(author)]
        result.update(source="amll_community", source_url=RAW_BASE + "raw-lyrics/" + record["file"],
                      license="CC0-1.0", attribution={"provider": "AMLL TTML DB", "url": REPOSITORY, "authors": authors},
                      catalog_match={"artist_title": True, "album": bool(track["album"]),
                                     "duration": "metadata" if record.get("duration") is not None else "bounds_only"})
        return result

    def _remember(self, key, value):
        with self._lock:
            self._memory[key] = value; self._memory.move_to_end(key)
            while len(self._memory) > MAX_ENTRIES:
                self._memory.popitem(last=False)

    def _record(self, key, track):
        now = self.clock()
        with self._lock:
            value = self._memory.get(key)
            if value and (value.get("reason") == "invalid_ttml" or value.get("payload") is not None) and value.get("parser_revision") != PARSER_REVISION:
                self._memory.pop(key, None)
                value = None
            # Validated CC0 TTML remains usable offline until the bounded cache
            # evicts it. A network outage must never erase the last good sync.
            if value and (value["payload"] is not None or value["expires_at"] > now):
                self._memory.move_to_end(key); return value
        data = self._read("track-" + key + ".json", MAX_TTML_BYTES * 2)
        if not isinstance(data, dict) or data.get("key") != key:
            return None
        try:
            created, expires = float(data["created_at"]), float(data["expires_at"])
            if not math.isfinite(created) or not math.isfinite(expires) or not 0 <= created <= now or not created < expires <= created + POSITIVE_TTL:
                return None
            if data.get("reason") != "available" and expires <= now:
                return None
            # A parser upgrade may now understand a legitimate source previously
            # rejected. Retry that rejection once without removing cache files or
            # resetting not_found/version-mismatch backoffs for other tracks.
            if data.get("reason") == "invalid_ttml" and data.get("parser_revision") != PARSER_REVISION:
                return None
            record, text = _valid_record(data.get("record")), data.get("ttml")
            payload = self._payload(record, text, track) if record and isinstance(text, str) else None
            if data.get("reason") == "available" and payload is None:
                return None
            value = {"payload": payload, "reason": data.get("reason", "not_found"), "expires_at": expires,
                     "parser_revision": PARSER_REVISION if payload is not None else data.get("parser_revision", PARSER_REVISION)}
            self._remember(key, value); return value
        except (KeyError, TypeError, ValueError, LyricsFormatError):
            return None

    def get_cached(self, track):
        normalized = _track(track)
        if normalized is None:
            return None
        value = self._record(_key(normalized), normalized)
        return copy.deepcopy(value["payload"]) if value and value["payload"] is not None else None

    def _lookup(self, key, track):
        created = self.clock(); reason, payload, record, text = "network", None, None, None
        try:
            records = self._load_index()
            if records is not None:
                record, reason = self._match(track, records)
                if record:
                    raw = self.fetcher(RAW_BASE + "raw-lyrics/" + record["file"], MAX_TTML_BYTES)
                    if not isinstance(raw, bytes) or len(raw) > MAX_TTML_BYTES:
                        raise CatalogError("ttml_size")
                    text = raw.decode("utf-8-sig")
                    payload = self._payload(record, text, track); reason = "available"
        except CatalogError as error:
            reason = str(error)
        except LyricsFormatError:
            reason = "invalid_ttml"
        except (OSError, ValueError, UnicodeError, urllib.error.URLError):
            reason = "network"
        ttl = POSITIVE_TTL if payload is not None else NETWORK_TTL if reason == "network" else NEGATIVE_TTL
        value = {"payload": payload, "reason": reason, "expires_at": created + ttl, "parser_revision": PARSER_REVISION}
        self._remember(key, value)
        try:
            self._write("track-" + key + ".json", {"key": key, "created_at": created,
                        "expires_at": value["expires_at"], "reason": reason,
                        "parser_revision": PARSER_REVISION,
                        "record": record if payload is not None else None,
                        "ttml": text if payload is not None else None}, MAX_TTML_BYTES * 2)
            self._prune()
        except OSError:
            pass  # Read-only/offline disks do not turn a valid in-memory result into failure.

    def request(self, track):
        normalized = _track(track)
        if normalized is None:
            return False
        key = _key(normalized)
        with self._lock:
            if key in self._pending:
                return True
            if self._record(key, normalized) is not None or len(self._pending) >= MAX_PENDING:
                return False
            if self._executor is None:
                self._executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="cv-ttml")
            future = self._executor.submit(self._lookup, key, normalized)
            self._pending[key] = future
            def finished(_future):
                with self._lock:
                    self._pending.pop(key, None)
            future.add_done_callback(finished)
            return True

    def status(self, track=None):
        with self._lock:
            if track is None:
                return {"pending": len(self._pending), "cached": len(self._memory), "source": "amll_community"}
            normalized = _track(track)
            if normalized is None:
                return {"pending": False, "available": False, "reason": "invalid_track", "retry_after": 0, "source": "amll_community"}
            key = _key(normalized); value = self._record(key, normalized)
            return {"pending": key in self._pending, "available": bool(value and value["payload"] is not None),
                    "reason": value["reason"] if value else "queued" if key in self._pending else "not_requested",
                    "retry_after": max(0, math.ceil(value["expires_at"] - self.clock())) if value else 0,
                    "source": "amll_community"}


_catalog = LyricsCatalog()


def get_cached(track):
    return _catalog.get_cached(track)


def request(track):
    return _catalog.request(track)


def status(track=None):
    return _catalog.status(track)
