"""Keep indexed files and playback history connected across library moves."""
import ntpath
import os
import sqlite3
import stat
import threading
from collections import defaultdict
from contextlib import closing


_scan_lock = threading.Lock()


def _norm(path):
    return ntpath.normcase(ntpath.normpath(path))


def indexed_move(conn, path):
    current = str(path).replace("/", "\\")
    visited = set()
    while current.casefold() not in visited:
        row = conn.execute("SELECT new_path FROM media_moves WHERE old_path=?", (current,)).fetchone()
        if not row:
            return current if visited else None
        visited.add(current.casefold())
        current = row[0]
    return None


def _same_episode(old, new):
    if old["tid"] and new["tid"] and old["tid"] != new["tid"]:
        return False
    if old["show_key"] == new["show_key"]:
        return True
    relative = old["smb_path"] or ""
    if ntpath.dirname(relative) and _norm(relative) == _norm(new["smb_path"] or ""):
        return True
    # Two releases of homonymous shows can already share an incorrect metadata ID.
    return (old["tid"] and old["tid"] == new["tid"] and
            old["show_key"].split("::", 1)[-1].casefold() ==
            new["show_key"].split("::", 1)[-1].casefold())


def _activity_paths(conn, users_path):
    paths = {r[0] for r in conn.execute("SELECT file_path FROM watch_progress")}
    if users_path.is_file():
        with closing(sqlite3.connect(users_path.as_uri() + "?mode=ro", uri=True)) as users:
            tables = {r[0] for r in users.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            for table in ("user_progress", "user_watched", "watch_history", "user_watch_time"):
                if table in tables:
                    paths.update(r[0] for r in users.execute(f"SELECT DISTINCT file_path FROM {table}"))
            if "user_resume_hidden" in tables:
                paths.update(r[0][5:] for r in users.execute(
                    "SELECT key FROM user_resume_hidden WHERE key LIKE 'file:%'"))
            if "user_favorites" in tables:
                paths.update(r[0] for r in users.execute("SELECT key FROM user_favorites WHERE kind='movie'"))
    return {_norm(p) for p in paths if p}


def reconcile_moves(cache, table, present_paths, reachable_roots):
    """A completed scan is the source of truth. A copied file is not a move."""
    if table not in ("episodes", "movies"):
        raise ValueError(table)
    present = {_norm(p) for p in present_paths if p}
    roots = tuple(_norm(r).rstrip("\\/") + "\\" for r in reachable_roots if r)
    if not present or not roots:
        return 0
    with _scan_lock:
        return _reconcile(cache, table, present, roots)


def _reconcile(cache, table, present, roots):
    from app.core.reanalyze import _move_user_data
    conn = cache._conn()
    if table == "episodes":
        rows = conn.execute("SELECT e.file_path,e.smb_path,e.show_key,e.season_number,e.episode_number,"
                            "e.missing,e.added_at,e.watch_status,e.watch_position,s.tmdb_id AS tid FROM episodes e "
                            "LEFT JOIN tv_shows s ON s.show_key=e.show_key")
    else:
        rows = conn.execute("SELECT file_path,tmdb_id AS tid,added_at,missing FROM movies WHERE tmdb_id>0")
    available = defaultdict(list)
    absent = []
    for row in rows:
        path = row["file_path"]
        if not path:
            continue
        norm = _norm(path)
        identity = ((row["season_number"], row["episode_number"]) if table == "episodes" else (row["tid"],))
        key = (ntpath.basename(norm), *identity)
        if norm in present:
            available[key].append(row)
        elif norm.startswith(roots):
            absent.append((key, row))

    aliases = dict(conn.execute("SELECT old_path,new_path FROM media_moves WHERE kind=?", (table,)))
    obsolete = {p for p in aliases if _norm(p) in present}
    matches = {}
    for key, old in absent:
        candidates = available.get(key, ())
        if table == "episodes":
            candidates = [r for r in candidates if _same_episode(old, r)]
        src = old["file_path"]
        if len(candidates) != 1:
            if len(candidates) > 1 and src in aliases:
                obsolete.add(src)
            continue
        target = candidates[0]
        dst = target["file_path"]
        try:
            os.stat(src)
        except (FileNotFoundError, NotADirectoryError):
            pass
        except OSError:
            continue
        else:
            if src in aliases:
                obsolete.add(src)
            continue
        try:
            info = os.stat(dst)
        except OSError:
            continue
        if stat.S_ISREG(info.st_mode) and info.st_size > 0:
            matches[src] = (old, target)

    with conn:
        conn.executemany("DELETE FROM media_moves WHERE old_path=?", [(p,) for p in obsolete])
        for src, (old, target) in matches.items():
            dst = target["file_path"]
            if aliases.get(src) != dst:
                conn.execute("INSERT OR REPLACE INTO media_moves VALUES(?,?,?)", (src, dst, table))
            if not old["missing"]:
                conn.execute(f"UPDATE {table} SET missing=1,missing_since=COALESCE(missing_since,unixepoch()) "
                             "WHERE file_path=?", (src,))
            if target["missing"]:
                conn.execute(f"UPDATE {table} SET missing=0,missing_since=NULL WHERE file_path=?", (dst,))
            added = old["added_at"]
            if added and (not target["added_at"] or added < target["added_at"]):
                conn.execute(f"UPDATE {table} SET added_at=? WHERE file_path=? AND "
                             "(added_at IS NULL OR added_at=0 OR added_at>?)", (added, dst, added))
            if table == "episodes" and aliases.get(src) != dst:
                conn.execute("UPDATE episodes SET watch_status=CASE WHEN watch_status='À voir' THEN ? "
                             "ELSE watch_status END, watch_position=CASE WHEN COALESCE(watch_position,0)=0 "
                             "THEN ? ELSE watch_position END WHERE file_path=?",
                             (old["watch_status"], old["watch_position"], dst))
    if matches:
        users_path = cache.db_path.with_name("users.db")
        activity = _activity_paths(conn, users_path)
        for src, (_, target) in matches.items():
            if _norm(src) in activity:
                _move_user_data(conn, src, target["file_path"], False, users_path=users_path)
    return sum(aliases.get(p) != target["file_path"] for p, (_, target) in matches.items())


def relocated_movie(conn, path):
    """Only a known missing file with one unambiguous moved copy is eligible.

    A different edition, an unindexed path or a merely similar filename is never
    substituted. The caller must still authorize and stat the destination.
    """
    raw=str(path or '').strip().replace('/', '\\')
    row=conn.execute('SELECT tmdb_id,missing FROM movies WHERE file_path=?',(raw,)).fetchone()
    if row is None:
        row=conn.execute('SELECT tmdb_id,missing FROM movies WHERE file_path=? COLLATE NOCASE',(raw,)).fetchone()
    if not row or not row[0] or not row[1]:return None
    name=ntpath.basename(raw).casefold()
    rows=conn.execute('SELECT file_path FROM movies WHERE tmdb_id=? AND COALESCE(missing,0)=0',(row[0],)).fetchall()
    candidates={r[0] for r in rows if r[0] and r[0].casefold()!=raw.casefold()
                and ntpath.basename(r[0]).casefold()==name}
    return next(iter(candidates)) if len(candidates)==1 else None


def playable_movie_paths(conn):
    """Current paths for catalog cards; old missing rows are history, not players."""
    result={}
    for tid,path in conn.execute('SELECT tmdb_id,file_path FROM movies WHERE tmdb_id>0 '
                                "AND COALESCE(missing,0)=0 AND file_path!='' "
                                'ORDER BY COALESCE(video_height,0) DESC,file_path'):
        result.setdefault(tid,path)
    return result
