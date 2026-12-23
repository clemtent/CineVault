"""Availability of cached movies, independent of discovery and metadata downloads."""
import errno
import os
import re
import threading
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor


def _absent(exc):
    return (exc.errno in {errno.ENOENT, errno.ENOTDIR, errno.ENODEV, errno.ENXIO,
                          errno.ENETDOWN, errno.ENETUNREACH, errno.EHOSTUNREACH}
            or getattr(exc, "winerror", None) in {15, 21, 53, 64, 67, 1167, 1231})


def _readable(path):
    try:
        with open(path, "rb") as stream:
            stream.read(1)
        return True
    except OSError as exc:
        # A file may be exclusively held by a downloader. Retry on the next pass.
        if isinstance(exc, PermissionError) or exc.errno in {errno.EAGAIN, errno.EBUSY}:
            return None
        return False


class MoviePresence:
    def __init__(self, cache_fn, roots_fn, on_change, interval=8, on_report=None):
        self.cache_fn = cache_fn
        self.roots_fn = roots_fn
        self.on_change = on_change
        self.on_report = on_report
        self.interval = interval
        self.guard = threading.Lock()
        self.locks = {}
        self.workers = {}
        self.unreadable = {}
        self.sample_offset = {}

    def check(self, root):
        root = os.path.normcase(os.path.normpath(root))
        prefix = root.rstrip(os.sep) + os.sep
        with self.guard:
            lock = self.locks.setdefault(root, threading.Lock())
        with lock:
            conn = self.cache_fn()._conn()
            pattern = prefix.replace("!", "!!").replace("%", "!%").replace("_", "!_") + "%"
            rows = conn.execute("SELECT file_path, COALESCE(missing,0) FROM movies "
                                "WHERE file_path LIKE ? ESCAPE '!'", (pattern,)).fetchall()
            if not rows:
                if self.on_report:
                    self.on_report(root, "empty", ())
                return 0
            try:
                os.stat(root)
                mounted = True
            except OSError as exc:
                if not _absent(exc):
                    if self.on_report:
                        self.on_report(root, "unknown", ())
                    return 0
                mounted = False
            folders = {}
            for path, missing in rows:
                folders.setdefault(os.path.dirname(path), []).append((path, missing))
            gone, back, listed = [], [], []
            incomplete = False
            for folder, entries in folders.items():
                names = set()
                if mounted:
                    try:
                        with os.scandir(folder) as listing:
                            names = {os.path.normcase(e.name) for e in listing if e.is_file()}
                    except OSError as exc:
                        if not _absent(exc):
                            incomplete = True
                            continue
                for path, missing in entries:
                    present = os.path.normcase(os.path.basename(path)) in names
                    if present:
                        listed.append((path, missing))
                    elif not present and not missing:
                        gone.append(path)
            available = set()
            state = "unknown" if incomplete else "empty" if mounted else "offline"
            if listed:
                # Some offline volumes retain their directory entries. Sample
                # across folders, then verify each affected file before hiding it.
                offset = self.sample_offset.get(root, 0)
                step = max(1, len(listed) // 6)
                sample = [listed[(offset + i*step) % len(listed)][0] for i in range(min(6, len(listed)))]
                self.sample_offset[root] = (offset+1) % len(listed)
                probes = {p: _readable(p) for p in sample}
                suspect = False in probes.values()
                all_failed = all(ok is False for ok in probes.values())
                previous = self.unreadable.get(root, set())
                failed = set()
                verified_read = False
                for path, missing in listed:
                    if all_failed and missing and path in previous:
                        failed.add(path)
                        continue
                    if not (missing or suspect or path in probes):
                        available.add(path)
                        continue
                    ok = probes[path] if path in probes else _readable(path)
                    if ok is False:
                        failed.add(path)
                        if not missing:
                            gone.append(path)
                    elif ok:
                        verified_read = True
                        available.add(path)
                        if missing:
                            back.append(path)
                self.unreadable[root] = failed
                if verified_read:
                    state = "online"
                elif len(failed) == len(listed) and not incomplete:
                    state = "offline"
                else:
                    state = "unknown"
            else:
                self.unreadable.pop(root, None)
            if gone or back:
                now = int(time.time())
                with conn:
                    conn.executemany("UPDATE movies SET missing=1, missing_since=? "
                                     "WHERE file_path=? AND COALESCE(missing,0)=0",
                                     ((now, path) for path in gone))
                    conn.executemany("UPDATE movies SET missing=0, missing_since=NULL, "
                                     "added_at=COALESCE(NULLIF(added_at,0), "
                                     "CAST(strftime('%s',cached_at,'utc') AS INTEGER)) "
                                     "WHERE file_path=? AND missing=1", ((p,) for p in back))
                self.on_change(gone, back)
            if self.on_report:
                self.on_report(root, state, available)
            return len(gone)

    def check_all(self):
        roots = tuple(self.roots_fn())
        with ThreadPoolExecutor(max_workers=max(1, min(16, len(roots)))) as pool:
            return sum(pool.map(self.check, roots))

    def _watch(self):
        # A slow network drive never delays another drive or the HTTP server.
        def check(root):
            try:
                self.check(root)
            except Exception as exc:
                print(f"[movie presence] {root}: {exc}", flush=True)
        def watch_root(root):
            while root in self.roots_fn():
                check(root)
                time.sleep(self.interval)

        while True:
            for root in set(self.roots_fn()):
                if root not in self.workers or not self.workers[root].is_alive():
                    worker = threading.Thread(target=watch_root, args=(root,), daemon=True)
                    self.workers[root] = worker
                    worker.start()
            time.sleep(self.interval)

    def start(self):
        threading.Thread(target=self._watch, name="movie-presence", daemon=True).start()


def search_missing(conn, query, is_junk):
    def fold(value):
        value = unicodedata.normalize("NFKD", str(value or "").casefold())
        return " ".join(re.findall(r"[^\W_]+", "".join(c for c in value if not unicodedata.combining(c))))
    words = fold(query).split()
    if not words:
        return []
    rows = conn.execute("SELECT file_path, title, filename, year, tmdb_id, poster_path, backdrop_path, "
                        "added_at, missing, vote_average, runtime FROM movies "
                        "ORDER BY COALESCE(missing,0), missing_since DESC, file_path")
    ids, names, titles, hits = set(), {}, set(), []
    for row in rows:
        title = row["title"] or ""
        if is_junk(title, row["file_path"]):
            continue
        tmdb = row["tmdb_id"] or 0
        filename = (row["filename"] or os.path.basename(row["file_path"])).casefold()
        key = (fold(title), row["year"])
        if row["missing"]:
            matching_name = filename in names and (not tmdb or 0 in names[filename])
            if tmdb in ids or (not tmdb and key in titles) or matching_name:
                continue
            label = " ".join((key[0], str(row["year"] or ""), fold(filename)))
            if not all(w in label for w in words):
                continue
            hits.append(dict(row))
        if tmdb:
            ids.add(tmdb)
        names.setdefault(filename, set()).add(tmdb)
        titles.add(key)
    term = " ".join(words)
    hits.sort(key=lambda m: (fold(m["title"]) != term, not fold(m["title"]).startswith(term),
                             fold(m["title"]), m["year"] or 0))
    return hits[:60]
