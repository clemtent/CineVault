"""Résolution locale des médias d'une notification déjà autorisée par son propriétaire."""
from contextlib import closing
from pathlib import Path
import sqlite3


def resolve(user, notice, *, library_index, music_db, video_root):
    target = dict(notice["target"])
    target.update(title=notice["title"], available=False)
    kind = target.get("kind")
    if kind in {"movie", "tv"}:
        idx = library_index()
        tid = int(target.get("tmdb_id") or 0)
        if kind == "movie":
            fp = idx["movie"].get(tid)
            if fp and Path(fp).is_file():
                target.update(file_path=fp, available=True)
        else:
            sk = idx["tv"].get(tid)
            se, ep = int(target.get("season") or 0), int(target.get("episode") or 0)
            episodes = idx["eps"].get((tid, se), set())
            target.update(show_key=sk or "", available=bool(sk and (ep in episodes if ep else (bool(episodes) if se else True))))
        return target
    if kind == "youtube":
        fp = Path(target.get("result") or "__absent__")
        try:
            fp.resolve().relative_to(Path(video_root).resolve())
            if fp.is_file() and fp.suffix.lower() in {".mp4", ".mkv", ".webm", ".mov", ".m4v"}:
                target.update(file_path=str(fp), available=True)
        except (OSError, ValueError):
            pass
        return target
    if kind not in {"track", "clip"} or not Path(music_db).is_file():
        return target
    with closing(sqlite3.connect(Path(music_db).resolve().as_uri()+"?mode=ro", uri=True, timeout=2)) as c:
        c.row_factory = sqlite3.Row
        if kind == "track":
            row = c.execute("SELECT * FROM tracks WHERE id=?", (str(target.get("result") or ""),)).fetchone()
            if row and Path(row["path"]).is_file():
                track = {k:row[k] for k in ("id", "title", "artist", "album", "album_key", "duration", "has_cover")}
                target.update(track=track, available=True, title=track["title"], artist=track["artist"])
        else:
            result, yt_id = str(target.get("result") or ""), str(target.get("yt_id") or "")
            row = c.execute("SELECT * FROM videos WHERE id=? OR path=?", (result, result)).fetchone() if result else None
            rid = target.get("clip_request_id")
            if not row and rid:
                req = c.execute("SELECT query FROM mv_requests WHERE id=? AND user_id=?", (rid,int(user["id"]))).fetchone()
                if req and not yt_id:
                    import ytdl
                    yt_id = ytdl.video_id(req["query"]) or ""
            if not row and yt_id:
                row = c.execute("SELECT v.* FROM videos v JOIN clip_src s ON s.path=v.path WHERE s.yt_id=?", (yt_id,)).fetchone()
            if row and Path(row["path"]).is_file():
                target.update(clip_id=row["id"], title=row["title"], artist=row["artist"], available=True)
    return target
