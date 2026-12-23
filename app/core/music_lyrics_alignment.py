"""Bounded, resumable local LRC word alignment; estimates never replace originals.

Importing this module creates no directory, database, thread, process or model.
Only start() enables the configured worker. It owns one external cache folder;
media and source sidecars are read-only. Inference runs in a separate process.
"""
from __future__ import annotations

import contextlib
import copy
import gzip
import hashlib
import json
import math
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import threading
import time
import uuid

ENGINE_REVISION = "ct2-targeted-resume-v3"
LEGACY_ENGINE_REVISIONS = ("local-word-cascade-20261015-1",)
MAX_PASSES = 3
MAX_NO_PROGRESS = 2
MAX_TARGET_LINES = 8
QUALITY_RETRY_INTERVAL = 7 * 86400
BACKGROUND_INTERVAL = 20
MAX_INVENTORY_BYTES = 8 * 1024 * 1024
MAX_INVENTORY_TRACKS = 50000
MAX_PAYLOAD = 2 * 1024 * 1024
MAX_QUEUE_BYTES = 4 * 1024 * 1024
MAX_CACHE_BYTES = 256 * 1024 * 1024
MAX_ENTRIES = 20000
MAX_PRIORITY = 16
MAX_LINES = 2000
MAX_WORDS = 20000
MAX_DURATION = 900
TIMEOUT = 240
TOLERANCE = 1.0
MARKER = ".cinevault-lyrics-timing.json"
ENTRY = re.compile(r"^entry-[a-f0-9]{64}\.json\.gz$")
_REPARSE = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)
_service = None


def completion(payload):
    """Count actual timed lexical coverage, including optional backing voices."""
    lines = payload.get("lines") if isinstance(payload, dict) else None
    if not isinstance(lines, list): lines = []
    missing, eligible, aligned, word_count = [], 0, 0, 0
    for index, line in enumerate(lines):
        text = line.get("text", "") if isinstance(line, dict) else ""
        if not isinstance(text, str) or not any(char.isalnum() for char in text): continue
        eligible += 1
        words = line.get("words")
        cursor, valid = 0, isinstance(words, list) and bool(words)
        if valid:
            for word in words:
                if not isinstance(word, dict) or not isinstance(word.get("text"), str) or not LyricsAlignment._number(word.get("t")):
                    valid = False; break
                fragment = word["text"].strip()
                position = text.find(fragment, cursor)
                if not fragment or position < 0 or any(char.isalnum() for char in text[cursor:position]) or word["t"] < 0:
                    valid = False; break
                if "end" in word and (not LyricsAlignment._number(word["end"]) or word["end"] <= word["t"]):
                    valid = False; break
                cursor = position + len(fragment)
            if any(char.isalnum() for char in text[cursor:]): valid = False
        if valid:
            aligned += 1; word_count += len(words)
        else: missing.append(index)
    return {"complete": bool(lines) and not missing, "total_lines": eligible,
            "aligned_lines": aligned, "word_count": word_count, "missing_indices": missing}


def configure(root=None, **callbacks):
    global _service
    _service = LyricsAlignment(root, **callbacks)
    return _service


def start(root=None, **callbacks):
    service = _service or configure(root, **callbacks)
    service.start()
    return service


def get_cached(track, media, lyrics):
    return _service.get_cached(track, media, lyrics) if _service else None


def request(track, media, lyrics, priority=True):
    return _service.request(track, media, lyrics, priority=priority) if _service else LyricsAlignment._public('disabled', 'not_started')


def status():
    return _service.status() if _service else {'state': 'disabled', 'pending': 0, 'available': False}


def notify_library_changed():
    return _service.notify_library_changed() if _service else False


class LyricsAlignment:
    def __init__(self, root=None, runner=None, clock=None, busy=None, candidate_provider=None, logger=None):
        self.project = Path(root or Path(__file__).resolve().parents[2]).absolute()
        self.clock = clock or time.time
        self.busy = busy or (lambda: False)
        self.candidate_provider = candidate_provider
        self.runner = runner or self._subprocess
        self.logger = logger or self._terminal_log
        self._last_log = {}
        self._lock = threading.RLock()
        self._stop = threading.Event()
        self._thread = None
        self._discovery_thread = None
        self._inventory = {"version": 1, "tracks": {}, "scan": {}}
        self._discovery_cursor = ""
        self._discovery_next = 0
        self._discovery_scanned = 0
        self._discovery_complete = False
        self._discovery_total = 0
        self._discovery_started = self.clock()
        self._rescan_requested = False
        self._background_rescan_requested = False
        self._current = ""
        self._last_reason = "not_started"
        self._queue = self._empty_queue()
        self.owner = hashlib.sha256(str(self.project).casefold().encode()).hexdigest()
        self.options = self._configuration()
        self.enabled = bool(self.options and self.options["enabled"])
        self.cache = Path(self.options["cache_root"]) if self.options else None

    @staticmethod
    def _empty_queue():
        return {"version": 2, "jobs": [], "last_priority": 0, "cursor": "", "backfill_after": 0}

    @staticmethod
    def _no_links(path):
        path = Path(path)
        for item in (*reversed(path.parents), path):
            try:
                info = item.lstat()
            except FileNotFoundError:
                continue
            if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & _REPARSE:
                raise ValueError("unsafe_path")
            if item != path and not stat.S_ISDIR(info.st_mode):
                raise ValueError("unsafe_path")

    def _configuration(self):
        try:
            path = self.project / "app/data/music_lyrics_alignment.json"
            self._no_links(path)
            if path.stat().st_size > 4096:
                return None
            value = json.loads(path.read_text(encoding="utf-8-sig"))
            if set(value) != {"version", "enabled", "runtime_path", "model_path", "cache_root"} or type(value["version"]) is not int or value["version"] != 1 or type(value["enabled"]) is not bool:
                return None
            for key in ("cache_root", "runtime_path", "model_path"):
                if not isinstance(value[key], str) or not Path(value[key]).is_absolute():
                    return None
            target = Path(value["cache_root"])
            if target.name != "lyrics-timing" or target == Path(target.anchor):
                return None
            if target.is_relative_to(self.project) or self.project.is_relative_to(target):
                return None
            return value
        except (OSError, ValueError, TypeError, KeyError):
            return None

    def _safe_root(self, create=False):
        if not self.enabled or self.cache is None:
            return False
        try:
            self._no_links(self.cache)
            # An absent/unmounted volume must not silently recreate a different
            # cache on C: or another filesystem.
            if not Path(self.cache.anchor).is_dir():
                return False
            if create:
                self.cache.mkdir(parents=True, exist_ok=True)
            if not self.cache.is_dir():
                return False
            marker = self.cache / MARKER
            self._no_links(marker)
            if not marker.exists():
                if not create or any(self.cache.iterdir()):
                    return False
                data = {"version": 1, "role": "lyrics-timing", "owner": self.owner}
                try:
                    with marker.open("x", encoding="utf-8") as stream:
                        json.dump(data, stream); stream.flush(); os.fsync(stream.fileno())
                except FileExistsError:
                    pass
            if marker.stat().st_size > 4096:
                return False
            value = json.loads(marker.read_text(encoding="utf-8"))
            return value == {"version": 1, "role": "lyrics-timing", "owner": self.owner}
        except (OSError, ValueError, TypeError):
            return False

    @contextlib.contextmanager
    def _file_lock(self, name):
        stream, acquired = None, False
        try:
            if self._safe_root(create=True):
                path = self.cache / name
                self._no_links(path)
                stream = path.open("a+b")
                if stream.tell() == 0:
                    stream.write(b"0"); stream.flush()
                stream.seek(0)
                if os.name == "nt":
                    import msvcrt
                    msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
                else:
                    import fcntl
                    fcntl.flock(stream.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                acquired = True
        except (OSError, ValueError):
            pass
        try:
            yield acquired
        finally:
            if stream is not None:
                if acquired:
                    try:
                        stream.seek(0)
                        if os.name == "nt":
                            import msvcrt
                            msvcrt.locking(stream.fileno(), msvcrt.LK_UNLCK, 1)
                        else:
                            import fcntl
                            fcntl.flock(stream.fileno(), fcntl.LOCK_UN)
                    except OSError:
                        pass
                stream.close()

    def _atomic(self, name, data):
        if not self._safe_root(create=True):
            raise OSError("cache_unavailable")
        path = self.cache / name
        self._no_links(path)
        temporary = self.cache / (".write-" + uuid.uuid4().hex + ".part")
        try:
            self._no_links(temporary)
            with temporary.open("xb") as stream:
                stream.write(data); stream.flush(); os.fsync(stream.fileno())
            self._no_links(path)
            os.replace(temporary, path)
        finally:
            if temporary.exists():
                temporary.unlink()

    def _load_queue(self):
        value = self._empty_queue()
        try:
            path = self.cache / "queue.json"
            self._no_links(path)
            if path.stat().st_size > MAX_QUEUE_BYTES:
                raise ValueError("queue_size")
            raw = json.loads(path.read_text(encoding="utf-8"))
            if raw.get("version") in (1, 2) and isinstance(raw.get("jobs"), list):
                value.update({key: raw[key] for key in value if key in raw})
                value["jobs"] = [job for job in raw["jobs"][:MAX_PRIORITY + 1] if isinstance(job, dict) and re.fullmatch(r"[a-f0-9]{64}", str(job.get("key", "")))
                                 and isinstance(job.get("source"), dict) and isinstance(job.get("track"), dict) and isinstance(job.get("media"), str)
                                 and type(job.get("priority")) is bool and self._number(job.get("requested_at")) and self._number(job.get("next_run"))
                                 and type(job.get("attempts")) is int and 0 <= job["attempts"] <= 100
                                 and job.get("state") in ("queued", "deferred", "running")]
                normalized = []
                for job in value["jobs"]:
                    try:
                        fresh = self._job(job["track"], job["media"], job["source"])
                        if job["key"] != fresh["key"] and job["key"] not in fresh["legacy_keys"]:
                            continue
                        job["key"] = fresh["key"]
                        job["legacy_keys"] = fresh["legacy_keys"]
                        normalized.append(job)
                    except (OSError, ValueError, TypeError, KeyError):
                        continue
                value["jobs"] = normalized
                value["version"] = 2
                if not isinstance(value["cursor"], str): value["cursor"] = ""
                for key in ("last_priority", "backfill_after"):
                    if not self._number(value[key]): value[key] = 0
        except (OSError, ValueError, TypeError, AttributeError):
            pass
        self._queue = value
        return value

    def _save_queue(self):
        data = json.dumps(self._queue, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()
        if len(data) > MAX_QUEUE_BYTES:
            raise ValueError("queue_size")
        self._atomic("queue.json", data)

    @staticmethod
    def _number(value):
        return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)

    @staticmethod
    def _payload_digest(payload):
        packed = json.dumps(payload, ensure_ascii=False, sort_keys=True, allow_nan=False,
                            separators=(",", ":")).encode("utf-8")
        return hashlib.sha256(packed).hexdigest()

    def _job(self, track, media, lyrics):
        if not isinstance(track, dict) or not isinstance(lyrics, dict) or lyrics.get("sync_level") not in ("line", "word") or lyrics.get("source") not in ("sidecar_lrc", "lrc", "sidecar_ttml", "amll_community", "community_ttml"):
            raise ValueError("unsupported_source")
        if not self._number(track.get("duration")) or not 0 < track["duration"] <= MAX_DURATION or not str(track.get("id", "")):
            raise ValueError("invalid_track")
        lines = lyrics.get("lines")
        if not isinstance(lines, list) or not 0 < len(lines) <= MAX_LINES:
            raise ValueError("invalid_source")
        source = []
        for line in lines:
            if not isinstance(line, dict) or not self._number(line.get("t")) or not 0 <= line["t"] <= track["duration"] or not isinstance(line.get("text"), str) or len(line["text"]) > 8192:
                raise ValueError("invalid_source")
            if line.get("role", "lead") not in ("lead", "background"):
                raise ValueError("unsupported_source")
            item = {"t": line["t"], "text": line["text"]}
            if isinstance(line.get("id"), str): item["id"] = line["id"][:120]
            for field in ("role", "parent", "agent", "annotations"):
                if field in line: item[field] = copy.deepcopy(line[field])
            if "words" in line:
                if not isinstance(line["words"], list) or len(line["words"]) > MAX_WORDS: raise ValueError("source_words")
                for word in line["words"]:
                    if not isinstance(word, dict) or not isinstance(word.get("text"), str) or not self._number(word.get("t")) or not 0 <= word["t"] <= track["duration"] + .1:
                        raise ValueError("source_words")
                    if "end" in word and (not self._number(word["end"]) or not word["t"] < word["end"] <= track["duration"] + .1):
                        raise ValueError("source_words")
                item["words"] = copy.deepcopy(line["words"])
            if "end" in line:
                if not self._number(line["end"]) or not line["t"] < line["end"] <= track["duration"] + .1:
                    raise ValueError("invalid_source")
                item["end"] = line["end"]
            source.append(item)
        path = Path(media).absolute()
        self._no_links(path)
        info = path.stat()
        if not stat.S_ISREG(info.st_mode) or info.st_size == 0 or path.suffix.lower() not in (".mp3", ".m4a", ".aac", ".flac", ".wav", ".ogg", ".opus", ".wma", ".mp4"):
            raise ValueError("invalid_media")
        if track.get("path") and Path(track["path"]).absolute() != path:
            raise ValueError("invalid_media")
        clean_track = {key: track[key] for key in ("id", "title", "artist", "primary_artist", "duration", "lang") if key in track}
        signature_lines = [{key: value for key, value in line.items() if key != "annotations" and not (key == "role" and value == "lead")}
                           for line in source]
        signature = {"media": str(path), "size": info.st_size, "mtime_ns": info.st_mtime_ns,
                     "duration": track["duration"], "lines": signature_lines}
        packed = json.dumps(signature, ensure_ascii=False, sort_keys=True, allow_nan=False, separators=(",", ":")).encode()
        if len(packed) > MAX_PAYLOAD:
            raise ValueError("source_size")
        key = hashlib.sha256(packed).hexdigest()
        legacy = [hashlib.sha256(json.dumps({**signature, "engine": revision}, ensure_ascii=False, sort_keys=True,
                                           allow_nan=False, separators=(",", ":")).encode()).hexdigest()
                  for revision in LEGACY_ENGINE_REVISIONS]
        source_payload = {key: copy.deepcopy(lyrics[key]) for key in ("agents", "source_url", "license", "attribution") if key in lyrics}
        source_payload.update(lrc=lyrics.get("lrc", ""), plain="", synced=True, sync_level=lyrics["sync_level"], source=lyrics["source"], lines=source)
        return {"key": key, "legacy_keys": legacy, "track": clean_track, "media": str(path), "source": source_payload,
                "created_at": self.clock(), "attempts": 0, "next_run": 0, "state": "queued"}

    def _read_entry(self, key):
        if not self._safe_root():
            return None
        try:
            path = self.cache / ("entry-" + key + ".json.gz")
            self._no_links(path)
            if path.stat().st_size > MAX_PAYLOAD:
                return None
            with gzip.open(path, "rb") as stream:
                raw = stream.read(MAX_PAYLOAD + 1)
            if len(raw) > MAX_PAYLOAD:
                return None
            value = json.loads(raw)
            if value.get("key") != key or value.get("version") not in (1, 2):
                return None
            if value.get("state") not in ("ready", "partial", "needs_review", "rejected", "busy", "deferred", "failed"):
                return None
            if not isinstance(value.get("reason"), str) or not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]{0,60}", value["reason"]):
                return None
            if value.get("payload") is not None and value.get("payload_sha256") != self._payload_digest(value["payload"]):
                return None
            if not self._number(value.get("expires")):
                return None
            if value.get("payload") is None and value.get("state") not in ("ready", "partial", "needs_review") and value["expires"] <= self.clock():
                return None
            for key in ("passes", "no_progress"):
                if key in value and (type(value[key]) is not int or not 0 <= value[key] <= MAX_LINES * MAX_PASSES):
                    return None
            return value
        except (OSError, ValueError, TypeError, AttributeError, EOFError):
            return None

    def _entry_for_job(self, job):
        entry = self._read_entry(job["key"])
        if entry: return entry
        for key in job.get("legacy_keys", []):
            entry = self._read_entry(key)
            if entry: return entry
        return None

    @staticmethod
    def _line_progress(value):
        if not isinstance(value, dict): return {}
        clean = {}
        for index, stages in list(value.items())[:MAX_LINES]:
            if not isinstance(index, str) or not index.isdigit() or int(index) >= MAX_LINES or not isinstance(stages, list): continue
            clean[index] = sorted({stage for stage in stages if type(stage) is int and 1 <= stage <= MAX_PASSES})
        return clean

    def _plan(self, job, progress):
        ledger = self._line_progress(job.get("line_progress"))
        choices = [(next((stage for stage in range(1, MAX_PASSES + 1) if stage not in ledger.get(str(index), [])), 0), index)
                   for index in progress["missing_indices"]]
        choices = [(stage, index) for stage, index in choices if stage]
        if not choices: return 0, []
        stage = min(item[0] for item in choices)
        return stage, [index for number, index in choices if number == stage][:MAX_TARGET_LINES]

    def _log(self, job, event, progress, *, gained=0, count=0, stage=0, reason="", resume_at=0):
        try:
            stamp = self.clock(); key = (job["key"], event, reason)
            if event == "deferred" and stamp - self._last_log.get(key, 0) < 60: return
            if event == "deferred":
                self._last_log[key] = stamp
                if len(self._last_log) > 512:
                    for old in sorted(self._last_log, key=self._last_log.get)[:128]: self._last_log.pop(old, None)
            label = " — ".join(str(job["track"].get(field) or "").replace("\n", " ").replace("\r", " ")[:100]
                               for field in ("artist", "title")).strip(" —") or str(job["track"]["id"])
            summary = f"[music-lyrics] {label} | {event} | lignes {progress['aligned_lines']}/{progress['total_lines']} | restantes {len(progress['missing_indices'])}"
            if event == "start": summary += f" | lot {count}, strategie {stage} | lignes conservees intactes"
            elif event in ("partial", "deferred"): summary += f" | +{gained} lignes | {'sans progression' if not gained else 'progression sauvegardee'}"
            if reason: summary += " | " + reason
            if resume_at: summary += " | reprise automatique " + time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(resume_at))
            self.logger(summary)
        except Exception: pass

    @staticmethod
    def _terminal_log(message):
        try: print(message, flush=True)
        except UnicodeEncodeError: print(message.encode("ascii", "backslashreplace").decode("ascii"), flush=True)

    def get_cached(self, track, media, lyrics):
        if not self.enabled:
            return None
        try:
            job = self._job(track, media, lyrics)
            entry = self._entry_for_job(job)
            if entry and entry.get("payload") is not None:
                checked = self._cached_payload(job, entry)
                return copy.deepcopy(checked) if checked else None
        except (OSError, ValueError, TypeError):
            pass
        return None

    def _cached_payload(self, job, entry):
        """A ready cache is canonical; corruption must not become a partial hit."""
        payload = entry.get("payload")
        lines = payload.get("lines") if isinstance(payload, dict) else None
        source = job["source"]["lines"]
        if not isinstance(lines, list) or len(lines) != len(source):
            return None
        if any(not isinstance(line, dict) or line.get("text") != original["text"]
               for line, original in zip(lines, source)):
            return None
        checked = self._validate(job, {"ok": True, "lines": lines})
        if not checked or any(line.get("words") and not safe.get("words")
                              for line, safe in zip(lines, checked["lines"])):
            return None
        checked["engine_revision"] = payload.get("engine_revision", entry.get("engine", ENGINE_REVISION))
        return checked

    @staticmethod
    def _public(state, reason="", *, pending=False, available=False, retry_after=0, progress=None, passes=0):
        progress = progress or {"complete": False, "aligned_lines": 0, "total_lines": 0, "missing_indices": []}
        return {"state": state, "reason": reason, "pending": bool(pending), "available": bool(available),
                "retry_after": max(0, int(retry_after)), "source": "local_alignment", "alignment": "estimated",
                "completed": progress["complete"], "aligned_lines": progress["aligned_lines"],
                "total_lines": progress["total_lines"], "passes": passes, "method_revision": ENGINE_REVISION,
                "planned_pass": min(MAX_PASSES, passes + 1) if pending and not progress["complete"] else 0}

    def request(self, track, media, lyrics, priority=True):
        if not self.enabled:
            return self._public("disabled", "disabled")
        try:
            job = self._job(track, media, lyrics)
            entry = self._entry_for_job(job)
            payload = self._cached_payload(job, entry) if entry and entry.get("payload") is not None else None
            if entry and entry.get("payload") is not None and payload is None: entry = None
            progress = completion(payload or job["source"])
            same_method = bool(entry and entry.get("method_revision", entry.get("engine")) == ENGINE_REVISION)
            passes = entry.get("passes", 0) if same_method else 0
            review_due = bool(entry and entry["state"] == "needs_review" and entry.get("resume_at", 0) <= self.clock())
            if review_due: passes = 0
            if progress["complete"]:
                return self._public("ready", "aligned", available=bool(payload), progress=progress, passes=passes)
            if not self._safe_root(create=True):
                return self._public("deferred", "cache_unavailable", retry_after=60)
            with self._lock, self._file_lock(".queue.lock") as acquired:
                if not acquired:
                    return self._public("deferred", "cache_busy", pending=True, retry_after=5, progress=progress, passes=passes)
                queue = self._load_queue()
                now = self.clock()
                if priority:
                    queue["last_priority"] = now
                old = next((item for item in queue["jobs"] if item["key"] == job["key"]), None)
                if old:
                    if priority:
                        old["priority"] = True; old["requested_at"] = now
                    self._save_queue()
                    return self._public("partial" if payload else old.get("state", "queued"), pending=True,
                                        available=bool(payload), retry_after=max(2, old.get("next_run", 0) - now), progress=progress, passes=passes)
                negative_active = entry and entry["state"] in ("rejected", "failed", "busy", "deferred") and entry.get("expires", 0) > now
                if entry and same_method and (entry["state"] == "needs_review" and not review_due or negative_active):
                    return self._public("needs_review" if payload else entry["state"], entry.get("reason", ""),
                                        available=bool(payload), retry_after=(entry.get("resume_at", 0) if entry["state"] == "needs_review" else entry.get("expires", 0)) - now,
                                        progress=progress, passes=passes)
                if priority and sum(bool(item.get("priority")) for item in queue["jobs"]) >= MAX_PRIORITY:
                    self._save_queue()
                    return self._public("deferred", "queue_full", pending=True, retry_after=10, progress=progress, passes=passes)
                if not priority and any(not item.get("priority") for item in queue["jobs"]):
                    return self._public("deferred", "background_queued", pending=True, retry_after=20, progress=progress, passes=passes)
                job.update(priority=bool(priority), requested_at=now, method_revision=ENGINE_REVISION,
                           attempts=0, passes=passes, no_progress=entry.get("no_progress", 0) if same_method and not review_due else 0,
                           line_progress=self._line_progress(entry.get("line_progress")) if same_method and not review_due else {},
                           cycles=(entry.get("cycles", 0) if entry else 0) + int(review_due), resume_at=0)
                if payload:
                    self._write_entry(job, "partial", "resuming", payload)
                queue["jobs"].append(job)
                self._save_queue()
                return self._public("partial" if payload else "queued", pending=True, available=bool(payload), retry_after=2,
                                    progress=progress, passes=passes)
        except (OSError, ValueError, TypeError, KeyError):
            return self._public("deferred", "source_or_cache_unavailable", retry_after=60)

    def _validate(self, job, result):
        if not isinstance(result, dict) or not result.get("ok") or not isinstance(result.get("lines"), list) or len(result["lines"]) != len(job["source"]["lines"]):
            return None
        output, accepted, total_words = [], 0, 0
        source = job["source"]["lines"]
        duration = job["track"]["duration"]
        for index, original in enumerate(source):
            line = result["lines"][index]
            safe = copy.deepcopy(original)
            if completion({"lines": [original]})["complete"] and original.get("words"):
                output.append(safe); accepted += 1; total_words += len(original["words"]); continue
            if not isinstance(line, dict) or line.get("text") != original["text"]:
                output.append(safe); continue
            words = line.get("words")
            if not isinstance(words, list) or not words or len(words) > MAX_WORDS:
                output.append(safe); continue
            end = original.get("end")
            if end is None:
                end = next((row["t"] for row in source[index + 1:] if row["t"] > original["t"]), duration)
            lower, upper = max(0, original["t"] - TOLERANCE), min(duration + .1, end + TOLERANCE)
            cursor, previous, clean, valid = 0, -1, [], True
            for word in words:
                if not isinstance(word, dict) or not isinstance(word.get("text"), str) or not word["text"].strip() or not all(self._number(word.get(key)) for key in ("t", "end")):
                    valid = False; break
                start, stop = word["t"], word["end"]
                fragment = word["text"].strip()
                pos = original["text"].find(fragment, cursor)
                if pos < 0 or any(char.isalnum() for char in original["text"][cursor:pos]) or not lower <= start < stop <= upper or start < previous - .03:
                    valid = False; break
                cursor, previous = pos + len(fragment), stop
                clean.append({"t": start, "end": stop, "text": word["text"]})
            if any(char.isalnum() for char in original["text"][cursor:]):
                valid = False
            if valid and clean:
                known_cursor = 0
                for known in original.get("words", []):
                    matched = next((position for position in range(known_cursor, len(clean)) if clean[position]["text"].strip() == known["text"].strip()), None)
                    if matched is None:
                        valid = False; break
                    clean[matched] = {**clean[matched], **copy.deepcopy(known)}
                    known_cursor = matched + 1
                previous_end = -1
                for word in clean:
                    stop = word.get("end")
                    if not self._number(stop) or not lower <= word["t"] < stop <= upper or word["t"] < previous_end - .03:
                        valid = False; break
                    previous_end = stop
            if valid and clean:
                safe.update(t=min(original["t"], clean[0]["t"]), end=max(end, clean[-1]["end"]), words=clean)
                accepted += 1; total_words += len(clean)
            output.append(safe)
        if not accepted or total_words > MAX_WORDS:
            return None
        payload = {**copy.deepcopy(job["source"]), "lines": output, "synced": True, "sync_level": "word", "source": "local_alignment",
                   "alignment": "estimated", "confidence_calibrated": False, "engine_revision": ENGINE_REVISION,
                   "alignment_metrics": {"accepted_lines": accepted, "total_lines": len(source), "word_count": total_words,
                                         "coverage": round(accepted / len(source), 6)}}
        progress = completion(payload)
        payload.update(completed=progress["complete"], missing_indices=progress["missing_indices"])
        payload["alignment_metrics"].update(eligible_lines=progress["total_lines"],
                                            eligible_coverage=round(accepted / max(1, progress["total_lines"]), 6))
        if len(json.dumps(payload, ensure_ascii=False, allow_nan=False).encode()) > MAX_PAYLOAD:
            return None
        return payload

    def _merge_payload(self, job, seed, measured):
        if not seed: return measured
        if not measured: return copy.deepcopy(seed)
        lines = [copy.deepcopy(before if before.get("words") and completion({"lines": [before]})["complete"] else after)
                 for before, after in zip(seed["lines"], measured["lines"])]
        merged = self._validate(job, {"ok": True, "lines": lines})
        if not merged: return copy.deepcopy(seed)
        # Retain the measured clocks from previous passes byte-for-byte. A new
        # method may add missing lines, never replace a validated existing line.
        for index, before in enumerate(seed["lines"]):
            if before.get("words") and completion({"lines": [before]})["complete"]: merged["lines"][index] = copy.deepcopy(before)
        return merged

    def _write_entry(self, job, state, reason, payload=None):
        ttl = 7 * 86400 if state == "rejected" else 60 if state in ("busy", "deferred") else 300
        value = {"version": 2, "engine": ENGINE_REVISION, "method_revision": ENGINE_REVISION,
                 "passes": job.get("passes", 0), "no_progress": job.get("no_progress", 0),
                 "line_progress": self._line_progress(job.get("line_progress")),
                 "resume_at": job.get("resume_at", 0), "cycles": job.get("cycles", 0),
                 "completed": bool(payload and completion(payload)["complete"]),
                 "key": job["key"], "state": state, "reason": reason,
                 "created": self.clock(), "expires": self.clock() + ttl, "payload": payload,
                 "payload_sha256": self._payload_digest(payload) if payload is not None else None}
        raw = json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()
        if len(raw) > MAX_PAYLOAD:
            raise ValueError("payload_size")
        self._atomic("entry-" + job["key"] + ".json.gz", gzip.compress(raw, compresslevel=6, mtime=0))
        self._prune(job["key"])

    def _prune(self, protected=""):
        if not self._safe_root(): return
        items = []
        for path in self.cache.iterdir():
            if not ENTRY.fullmatch(path.name): continue
            try:
                self._no_links(path); info = path.stat()
                if stat.S_ISREG(info.st_mode): items.append((info.st_mtime_ns, path, info.st_size))
            except (OSError, ValueError): pass
        total, count = sum(item[2] for item in items), len(items)
        for _, path, size in sorted(items):
            if total <= MAX_CACHE_BYTES and count <= MAX_ENTRIES: break
            if path.name == "entry-" + protected + ".json.gz": continue
            self._no_links(path); path.unlink(); total -= size; count -= 1

    def _subprocess(self, job):
        runtime, model = Path(self.options["runtime_path"]), Path(self.options["model_path"])
        self._no_links(runtime); self._no_links(model)
        if not runtime.is_dir() or not model.is_dir():
            return {"ok": False, "state": "busy", "reason": "runtime_unavailable"}
        message = {"media": job["media"], "duration": job["track"]["duration"], "lyrics": job["source"],
                   "model_path": str(model), "runtime_path": str(runtime)}
        for key in ("seed_lines", "missing_indices", "planned_pass", "method_revision"):
            if key in job: message[key] = job[key]
        language = str(job["track"].get("lang") or "").lower()
        if re.fullmatch(r"[a-z]{2,3}", language): message["language"] = language
        packed = json.dumps(message, ensure_ascii=False, allow_nan=False).encode()
        if len(packed) > MAX_PAYLOAD: raise ValueError("source_size")
        script = self.project / "app/core/music_lyrics_infer.py"
        self._no_links(script)
        # The child blocks on stdin before loading either model. On Windows the
        # job handle kills it (and any decoder children) if the server crashes.
        process = subprocess.Popen([sys.executable, str(script)], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                   creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0) |
                                                 getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0))
        job_handle = None
        try:
            job_handle = self._kill_on_close(process)
            raw, _ = process.communicate(packed, timeout=TIMEOUT)
        except BaseException:
            process.kill(); process.wait(timeout=10)
            raise
        finally:
            if job_handle is not None:
                import ctypes
                from ctypes import wintypes
                ctypes.windll.kernel32.CloseHandle(wintypes.HANDLE(job_handle))
        if process.returncode or len(raw) > MAX_PAYLOAD:
            return {"ok": False, "state": "failed", "reason": "worker_failed"}
        return json.loads(raw.decode("utf-8"))

    @staticmethod
    def _kill_on_close(process):
        if os.name != 'nt': return None
        import ctypes
        from ctypes import wintypes
        class Basic(ctypes.Structure):
            _fields_ = [('process_time', ctypes.c_int64), ('job_time', ctypes.c_int64), ('flags', wintypes.DWORD),
                        ('minimum', ctypes.c_size_t), ('maximum', ctypes.c_size_t), ('active', wintypes.DWORD),
                        ('affinity', ctypes.c_size_t), ('priority', wintypes.DWORD), ('scheduling', wintypes.DWORD)]
        class Counters(ctypes.Structure):
            _fields_ = [(key, ctypes.c_uint64) for key in ('read_ops', 'write_ops', 'other_ops', 'read_bytes', 'write_bytes', 'other_bytes')]
        class Extended(ctypes.Structure):
            _fields_ = [('basic', Basic), ('io', Counters), ('process_memory', ctypes.c_size_t), ('job_memory', ctypes.c_size_t),
                        ('peak_process', ctypes.c_size_t), ('peak_job', ctypes.c_size_t)]
        kernel = ctypes.WinDLL('kernel32', use_last_error=True)
        kernel.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]; kernel.CreateJobObjectW.restype = wintypes.HANDLE
        kernel.SetInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
        kernel.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        handle = kernel.CreateJobObjectW(None, None)
        if not handle: raise OSError('job_unavailable')
        limits = Extended(); limits.basic.flags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not kernel.SetInformationJobObject(handle, 9, ctypes.byref(limits), ctypes.sizeof(limits)) or not kernel.AssignProcessToJobObject(handle, wintypes.HANDLE(int(process._handle))):
            kernel.CloseHandle(handle); raise OSError('job_unavailable')
        return handle

    def run_once(self):
        """One bounded job, also usable with injected fixtures without a thread."""
        if not self.enabled: return False
        with self._file_lock(".inference.lock") as inference:
            if not inference: return False
            with self._lock, self._file_lock(".queue.lock") as acquired:
                if not acquired: return False
                queue = self._load_queue()
                for item in queue["jobs"]:
                    if item.get("state") == "running": item["state"] = "queued"
                choices = [job for job in queue["jobs"] if job.get("next_run", 0) <= self.clock()]
                if not choices: return False
                job = sorted(choices, key=lambda item: (not item.get("priority"), -item.get("requested_at", 0)))[0]
                cached = self._entry_for_job(job)
                seed = self._cached_payload(job, cached) if cached and cached.get("payload") is not None else None
                progress = completion(seed or job["source"])
                if job.get("method_revision") != ENGINE_REVISION:
                    job.update(method_revision=ENGINE_REVISION, passes=0, no_progress=0, attempts=0, line_progress={})
                planned_pass, targets = self._plan(job, progress)
                if progress["complete"] or job.get("attempts", 0) >= 3 or not targets:
                    if progress["complete"]:
                        self._write_entry(job, "ready", "aligned", seed)
                        reason = "aligned"
                    elif job.get("attempts", 0) >= 3:
                        self._write_entry(job, "failed", "retry_limit", seed)
                        reason = "retry_limit"
                    else:
                        job["resume_at"] = self.clock() + QUALITY_RETRY_INTERVAL
                        self._write_entry(job, "needs_review", "no_further_progress", seed)
                        reason = "no_further_progress"
                    queue["jobs"] = [item for item in queue["jobs"] if item["key"] != job["key"]]
                    self._save_queue()
                    self._last_reason = reason
                    self._log(job, "complete" if progress["complete"] else "deferred", progress,
                              reason=reason, resume_at=job.get("resume_at", 0))
                    return False
                if self.busy():
                    job.update(state="deferred", next_run=self.clock() + 20)
                    self._last_reason = "gpu_busy"; self._save_queue(); return False
                job.update(state="running", attempts=job.get("attempts", 0) + 1)
                self._save_queue(); self._current = job["key"]
                self._log(job, "start", progress, count=len(targets), stage=planned_pass)
            state, reason, payload = "failed", "worker_failed", copy.deepcopy(seed)
            try:
                fresh = self._job(job["track"], job["media"], job["source"])
                if fresh["key"] != job["key"]:
                    state, reason = "stale", "media_or_source_changed"
                else:
                    runner_job = copy.deepcopy(job)
                    runner_job.update(seed_lines=copy.deepcopy((seed or job["source"])["lines"]),
                                      missing_indices=targets, planned_pass=planned_pass,
                                      method_revision=ENGINE_REVISION)
                    result = self.runner(runner_job)
                    if isinstance(result, dict) and result.get("state") in ("busy", "deferred"):
                        state, reason = "busy", "gpu_or_runtime_busy"
                    elif not isinstance(result, dict) or not result.get("ok"):
                        state, reason = "failed", "worker_failed"
                        code = result.get("reason", "") if isinstance(result, dict) else ""
                        if isinstance(code, str) and re.fullmatch(r"[A-Za-z][A-Za-z0-9_]{0,60}", code):
                            reason = code
                    else:
                        measured = self._validate(job, result)
                        if measured:
                            allowed = set(targets)
                            lines = [line if index in allowed else copy.deepcopy((seed or job["source"])["lines"][index])
                                     for index, line in enumerate(measured["lines"])]
                            measured = self._validate(job, {"ok": True, "lines": lines})
                        payload = self._merge_payload(job, seed, measured)
                        updated = completion(payload or job["source"])
                        gained = updated["aligned_lines"] > progress["aligned_lines"]
                        metrics = result.get("metrics") if isinstance(result.get("metrics"), dict) else {}
                        technical_failure = any(type(metrics.get(key)) is int and metrics[key] > 0
                                                for key in ("engine_failures", "decode_failures"))
                        visited = metrics.get("completed_indices")
                        if not isinstance(visited, list):
                            visited = [] if metrics.get("deadline_exceeded") or technical_failure else targets
                        visited = {index for index in visited if type(index) is int and index in targets}
                        ledger = self._line_progress(job.get("line_progress"))
                        for index in visited:
                            ledger[str(index)] = sorted(set(ledger.get(str(index), [])) | {planned_pass})
                        job["line_progress"] = ledger
                        if technical_failure and not updated["complete"]:
                            # A partial success can still contain a genuine
                            # runtime failure. Retain its words and retry the
                            # same unfinished strategy, not a new quality pass.
                            state, reason = "failed", "partial_worker_failure"
                        else:
                            job["passes"] = job.get("passes", 0) + int(bool(visited) or gained)
                            job["no_progress"] = 0 if gained else job.get("no_progress", 0) + 1
                            if visited or gained or updated["complete"]: job["attempts"] = 0
                        if technical_failure and not updated["complete"]:
                            pass
                        elif updated["complete"]:
                            state, reason = "ready", "aligned"
                        elif not self._plan(job, updated)[1]:
                            state, reason = "needs_review", "strategies_exhausted"
                            job["resume_at"] = self.clock() + QUALITY_RETRY_INTERVAL
                        elif not visited and not gained:
                            state, reason = "failed", "unvisited_lines_deferred"
                            job["attempts"] = max(1, job.get("attempts", 0))
                        else:
                            state, reason = "partial", "partial_alignment" if payload else "line_fallback"
                    if self._job(job["track"], job["media"], job["source"])["key"] != job["key"]:
                        state, reason, payload = "stale", "media_or_source_changed", None
            except subprocess.TimeoutExpired:
                state, reason = "failed", "timeout"
            except Exception:
                state, reason = "failed", "worker_failed"
            finally:
                self._current = ""
            try:
                if state != "stale": self._write_entry(job, state, reason, payload)
                with self._lock, self._file_lock(".queue.lock") as acquired:
                    if acquired:
                        queue = self._load_queue()
                        pending = next((item for item in queue["jobs"] if item["key"] == job["key"]), None)
                        if pending and pending.get("priority"):
                            job.update(priority=True, requested_at=max(job.get("requested_at", 0), pending.get("requested_at", 0)))
                        queue["jobs"] = [item for item in queue["jobs"] if item["key"] != job["key"]]
                        if state == "busy":
                            job["attempts"] = max(0, job["attempts"] - 1)
                        if state in ("busy", "partial") or state == "failed" and job["attempts"] < 3:
                            delay = BACKGROUND_INTERVAL if state == "partial" else 60 * max(1, min(job["attempts"], 3))
                            job.update(state="deferred", next_run=self.clock() + delay)
                            queue["jobs"].append(job)
                        if not job.get("priority"):
                            queue["backfill_after"] = self.clock() + BACKGROUND_INTERVAL
                        self._save_queue()
            except (OSError, ValueError):
                self._last_reason = "cache_unavailable"; return False
            self._last_reason = reason
            final_progress = completion(payload or job["source"])
            self._record_inventory(job["track"]["id"], state, job["key"], final_progress, job.get("resume_at", 0))
            self._log(job, "complete" if state == "ready" else "partial" if state == "partial" else "deferred", final_progress,
                      gained=max(0, final_progress["aligned_lines"] - progress["aligned_lines"]), reason=reason, resume_at=job.get("resume_at", 0))
            return state in ("ready", "partial") and bool(payload)

    def _backfill(self):
        if not self.candidate_provider: return
        with self._lock, self._file_lock(".queue.lock") as acquired:
            if not acquired: return
            queue = self._load_queue(); now = self.clock()
            if self._background_rescan_requested:
                queue["cursor"] = ""; queue["backfill_after"] = min(queue["backfill_after"], now)
                self._background_rescan_requested = False; self._save_queue()
            if now - queue["last_priority"] < BACKGROUND_INTERVAL or queue["backfill_after"] > now or any(not job.get("priority") for job in queue["jobs"]): return
            cursor = queue["cursor"]
            self._load_inventory()
            eligible = [(ident, record) for ident, record in self._inventory["tracks"].items()
                        if record.get("fingerprint") and (record.get("state") in ("pending", "partial") or
                           record.get("state") == "needs_review" and (record.get("method_revision") != ENGINE_REVISION or record.get("resume_at", 0) <= now))]
            target = min(eligible, key=lambda item: (item[1].get("state") != "pending", item[1].get("seen", 0), item[0]))[0] if eligible else None
        try:
            batch = self.candidate_provider({"track_id": target} if target else cursor)
            if not isinstance(batch, dict): return
            candidates = batch.get("candidates", [])
            if not isinstance(candidates, list): return
            if target:
                observed = batch.get("observed", [])
                records = {item["id"]: {"state": item["state"], "seen": self.clock(), "method_revision": ENGINE_REVISION}
                           for item in observed[:24] if isinstance(item, dict) and isinstance(item.get("id"), str)
                           and item.get("state") in ("completed", "partial", "needs_lyrics", "unsupported", "failed")}
                if not candidates and not records: records[target] = {"state": "unsupported", "seen": self.clock()}
                if records: self._inventory_commit(records)
            selected = None
            for item in candidates[:24]:
                if not isinstance(item, dict): continue
                candidate_cursor = str(item.get("track", {}).get("id", ""))
                if not candidate_cursor: continue
                selected = candidate_cursor
                result = self.request(item["track"], item["media"], item["lyrics"], priority=False)
                if target and not result.get("pending"):
                    progress = {"complete": result.get("completed", False), "aligned_lines": result.get("aligned_lines", 0),
                                "total_lines": result.get("total_lines", 0)}
                    self._record_inventory(candidate_cursor, result.get("state", "failed"),
                                           self._inventory["tracks"].get(candidate_cursor, {}).get("fingerprint", ""), progress)
                if result.get("pending"): break
            with self._lock, self._file_lock(".queue.lock") as acquired:
                if acquired:
                    queue = self._load_queue()
                    if not target: queue["cursor"] = selected or str(batch.get("cursor", ""))[:200]
                    queue["backfill_after"] = self.clock() + BACKGROUND_INTERVAL
                    if not target and not candidates and batch.get("done"):
                        queue["cursor"] = ""; queue["backfill_after"] = self.clock() + 6 * 3600
                    self._save_queue()
        except (OSError, ValueError, TypeError, KeyError):
            self._last_reason = "backfill_unavailable"

    def _load_inventory(self):
        value = {"version": 1, "tracks": {}, "scan": {}}
        try:
            if not self._safe_root(): return value
            path = self.cache / "inventory.json.gz"
            self._no_links(path)
            if path.stat().st_size > MAX_INVENTORY_BYTES: return value
            with gzip.open(path, "rb") as stream: raw = stream.read(MAX_INVENTORY_BYTES + 1)
            if len(raw) > MAX_INVENTORY_BYTES: return value
            saved = json.loads(raw)
            if saved.get("version") != 1 or not isinstance(saved.get("tracks"), dict): return value
            for ident, record in list(saved["tracks"].items())[:MAX_INVENTORY_TRACKS]:
                if not isinstance(ident, str) or not 0 < len(ident) <= 200 or not isinstance(record, dict): continue
                if record.get("state") not in ("completed", "partial", "needs_review", "needs_lyrics", "unsupported", "failed", "pending"):
                    continue
                if not self._number(record.get("seen")): continue
                value["tracks"][ident] = record
            if isinstance(saved.get("scan"), dict): value["scan"] = saved["scan"]
        except (OSError, ValueError, TypeError, AttributeError, EOFError): pass
        self._inventory = value
        return value

    def _save_inventory(self):
        records = self._inventory["tracks"]
        if len(records) > MAX_INVENTORY_TRACKS:
            for ident in sorted(records, key=lambda key: records[key].get("seen", 0))[:len(records) - MAX_INVENTORY_TRACKS]:
                records.pop(ident, None)
        raw = json.dumps(self._inventory, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()
        if len(raw) > MAX_INVENTORY_BYTES: raise ValueError("inventory_size")
        self._atomic("inventory.json.gz", gzip.compress(raw, compresslevel=6, mtime=0))

    def _inventory_commit(self, records, scan=None):
        try:
            with self._lock, self._file_lock(".inventory.lock") as acquired:
                if not acquired: return
                inventory = self._load_inventory()
                inventory["tracks"].update(records)
                if scan is not None: inventory["scan"] = scan
                self._save_inventory()
        except (OSError, ValueError, TypeError): pass

    def _record_inventory(self, ident, state, fingerprint, progress, resume_at=0):
        mapped = "completed" if progress["complete"] else state if state in ("needs_review", "failed") else "partial" if progress["aligned_lines"] else "pending"
        self._inventory_commit({str(ident): {"state": mapped, "fingerprint": fingerprint,
                               "seen": self.clock(), "aligned_lines": progress["aligned_lines"],
                               "total_lines": progress["total_lines"], "method_revision": ENGINE_REVISION, "resume_at": resume_at}})

    def _discover_once(self):
        """One read-only provider page; independent from slow GPU preparation."""
        if not self.enabled or not self.candidate_provider or self.clock() < self._discovery_next: return False
        with self._lock:
            if self._discovery_complete:
                self._discovery_cursor = ""; self._discovery_scanned = 0
                self._discovery_complete = False; self._rescan_requested = False
                self._discovery_started = self.clock()
        try:
            batch = self.candidate_provider(self._discovery_cursor)
            if not isinstance(batch, dict): raise ValueError("discovery_batch")
            candidates, observed = batch.get("candidates", []), batch.get("observed", [])
            if not isinstance(candidates, list) or not isinstance(observed, list): raise ValueError("discovery_batch")
            now, records = self.clock(), {}
            for item in observed[:24]:
                if not isinstance(item, dict): continue
                ident, state = item.get("id"), item.get("state")
                if not isinstance(ident, str) or not 0 < len(ident) <= 200 or state not in ("completed", "partial", "needs_lyrics", "unsupported", "failed"):
                    continue
                records[ident] = {"state": state, "seen": now}
                if item.get("source") in ("original", "community"): records[ident]["source"] = item["source"]
            for item in candidates[:24]:
                if not isinstance(item, dict): continue
                ident = str((item.get("track") or {}).get("id", ""))
                if not 0 < len(ident) <= 200: continue
                try:
                    job = self._job(item["track"], item["media"], item["lyrics"])
                    entry = self._entry_for_job(job)
                    payload = self._cached_payload(job, entry) if entry and entry.get("payload") else None
                    progress = completion(payload or job["source"])
                    state = "completed" if progress["complete"] else entry["state"] if entry and entry.get("state") in ("needs_review", "failed") else "partial" if progress["aligned_lines"] else "pending"
                    records[ident] = {"state": state, "seen": now, "fingerprint": job["key"],
                                      "aligned_lines": progress["aligned_lines"], "total_lines": progress["total_lines"],
                                      "method_revision": entry.get("method_revision", entry.get("engine")) if entry else ENGINE_REVISION,
                                      "resume_at": entry.get("resume_at", 0) if entry else 0}
                except (OSError, ValueError, TypeError, KeyError):
                    records[ident] = {"state": "unsupported", "seen": now}
            self._discovery_cursor = str(batch.get("cursor", ""))[:200]
            scanned = batch.get("scanned", len(records))
            self._discovery_scanned += min(24, max(0, scanned if type(scanned) is int else len(records)))
            if type(batch.get("total")) is int: self._discovery_total = max(0, batch["total"])
            self._discovery_complete = bool(batch.get("done"))
            self._discovery_next = now + (6 * 3600 if self._discovery_complete else 1)
            scan = {"cursor": self._discovery_cursor, "scanned": self._discovery_scanned,
                    "total": self._discovery_total, "cycle_complete": self._discovery_complete,
                    "started_at": self._discovery_started, "updated_at": now}
            self._inventory_commit(records, scan)
            with self._lock:
                if self._discovery_complete and self._rescan_requested:
                    self._discovery_next = now + 1
            return True
        except (OSError, ValueError, TypeError, KeyError):
            self._discovery_next = self.clock() + 30
            return False

    def notify_library_changed(self):
        if not self.enabled: return False
        with self._lock:
            self._rescan_requested = True
            self._background_rescan_requested = True
            if self._discovery_complete: self._discovery_next = self.clock()
        return True

    def _discovery_loop(self):
        while not self._stop.is_set():
            try: self._discover_once()
            except Exception: self._discovery_next = self.clock() + 30
            self._stop.wait(1)

    def _loop(self):
        while not self._stop.is_set():
            try:
                self.run_once(); self._backfill()
            except Exception:
                self._last_reason = "worker_failed"
            self._stop.wait(5)

    def start(self):
        if not self.enabled: return False
        with self._lock:
            if self._thread and self._thread.is_alive(): return True
            self._stop.clear()
            self._load_inventory()
            with self._file_lock(".queue.lock") as acquired:
                if acquired:
                    queue = self._load_queue()
                    queue["cursor"] = ""; queue["backfill_after"] = self.clock() + BACKGROUND_INTERVAL
                    self._save_queue()
            self._discovery_cursor = ""; self._discovery_scanned = 0
            self._discovery_complete = False; self._discovery_next = 0
            self._discovery_started = self.clock()
            self._thread = threading.Thread(target=self._loop, name="cv-lyrics-align", daemon=True)
            self._thread.start()
            if self.candidate_provider:
                self._discovery_thread = threading.Thread(target=self._discovery_loop, name="cv-lyrics-inventory", daemon=True)
                self._discovery_thread.start()
        return True

    def stop(self):
        self._stop.set()
        if self._thread and self._thread is not threading.current_thread(): self._thread.join(timeout=2)
        if self._discovery_thread and self._discovery_thread is not threading.current_thread(): self._discovery_thread.join(timeout=2)

    def status(self):
        with self._lock:
            counts = {key: 0 for key in ("completed", "partial", "needs_review", "needs_lyrics", "unsupported", "failed", "pending")}
            for record in self._inventory["tracks"].values():
                if record.get("state") in counts: counts[record["state"]] += 1
            return {"state": "running" if self._current else "idle" if self.enabled else "disabled", "pending": len(self._queue["jobs"]),
                    "reason": self._last_reason, "source": "local_alignment", "alignment": "estimated", "engine_revision": ENGINE_REVISION,
                    "discovery": {**counts, "total": self._discovery_total or len(self._inventory["tracks"]),
                                  "scanned": self._discovery_scanned, "cycle_complete": self._discovery_complete}}
