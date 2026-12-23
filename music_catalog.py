"""Music credits, album appearances, and recoverable verified duplicate removal."""
from __future__ import annotations
from contextlib import closing
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import time
import unicodedata
from pathlib import Path

QUARANTINE = ".cinevault_duplicates"
_BANDS = ("AC/DC", "Au/Ra", "M/A/R/R/S", "Simon & Garfunkel", "Earth, Wind & Fire",
    "Florence + The Machine", "Mike + The Mechanics", "KC & The Sunshine Band",
    "Of Monsters and Men", "Belle and Sebastian", "Crosby, Stills & Nash",
    "Crosby, Stills, Nash & Young", "Years & Years", "Peter, Paul and Mary",
    "Tyler, The Creator", "Nick Cave & The Bad Seeds")

def artist_identity(value):
    """Identité d'écriture, cohérente avec les bacs web ; aucun nom approximatif."""
    name = "".join(ch for ch in unicodedata.normalize("NFKD", str(value or "")).lower()
                   if not unicodedata.combining(ch))
    if re.search("[a-z]{2}", name) and any(ch.isalpha() and ord(ch) > 0x24f for ch in name):
        latin = "".join(ch for ch in name if ord(ch) < 128 or unicodedata.category(ch)[0] in "PS" or ch.isspace())
        if len(re.sub("[^a-z0-9]", "", latin)) >= 3:
            name = latin
    return "".join(ch for ch in name if ch.isalnum()) or name.strip()


def equivalent_artist_keys(c, name, legacy_key):
    """Les fiches relisent tous les crédits du même artiste, sans changer leurs IDs."""
    rows = [(str(key), artist_identity(label)) for key, label in
            c.execute("SELECT DISTINCT artist_key,name FROM track_artists")]
    keys, names = {legacy_key}, {artist_identity(name)}
    changed = True
    while changed:
        changed = False
        for key, alias in rows:
            if key in keys or alias in names:
                if key not in keys or alias not in names:
                    keys.add(key); names.add(alias); changed = True
    return sorted(keys)


def artist_names(value):
    """Split explicit credits, preserving punctuation belonging to band names."""
    if isinstance(value, (list, tuple)):
        parts = [n for v in value for n in artist_names(v)]
    else:
        s = unicodedata.normalize("NFKC", str(value or "")).strip()
        s = re.sub(r"^\d+\s*[.)-]\s+", "", s)
        protected = {}
        for i, band in enumerate(sorted(_BANDS, key=len, reverse=True)):
            marker = f"\ue000{i}\ue001"
            s, n = re.subn(re.escape(band), marker, s, flags=re.I)
            if n: protected[marker] = band
        parts = re.split(r"\s*[,;/\x00]\s*|\s+(?:feat\.?|ft\.?|featuring|with|vs\.?|x|&|\+|/|et)\s+", s, flags=re.I)
        for marker, band in protected.items():
            parts = [part.replace(marker, band) for part in parts]
    out, seen = [], set()
    for name in parts:
        name = name.strip(" -·")
        key = unicodedata.normalize("NFKC", name).casefold()
        if name and not name.isdigit() and key not in ("unknown", "inconnu") and key not in seen:
            seen.add(key); out.append(name)
    return out

def track_credits(artist, title="", fallback=""):
    names = artist_names(artist)
    for m in re.finditer(r"(?:\(|\[|\s)\s*(?:feat\.?|ft\.?|featuring|with)\s+([^\]\)]+)", title or "", re.I):
        names.extend(artist_names(m.group(1)))
    return artist_names(names) or artist_names(fallback) or ["Inconnu"]

def canonical_album_artist(value, performer="", fallback=""):
    """An album belongs to its credited lead, not to each track's guest list."""
    value = unicodedata.normalize("NFKC", str(value or "")).strip()
    if value.casefold() in ("various artists", "various", "v.a.", "va", "artistes divers", "multi-artistes"):
        return "Various Artists"
    if not value or re.search(r"\bplaylist\b", value, re.I) or value.casefold() in ("spotify", "unknown", "inconnu"):
        value = performer or fallback
    return next(iter(artist_names(value)), "Inconnu")

def album_key(artist, album):
    # Keep edition/remaster/live wording: same title by unrelated artists stays separate.
    norm = lambda value: re.sub(r"\s+", " ", unicodedata.normalize("NFKC", str(value or ""))).strip().casefold()
    return hashlib.md5(f"{norm(artist)}\x00{norm(album)}".encode("utf-8", "replace")).hexdigest()[:16]

def resolve_album_keys(c, key):
    """Old album links remain usable after their guest-specific groups are consolidated."""
    pending, seen, resolved = [key], set(), set()
    while pending:
        current = pending.pop()
        if current in seen: continue
        seen.add(current)
        targets = [r[0] for r in c.execute("SELECT album_key FROM album_aliases WHERE old_key=?", (current,))]
        if targets: pending.extend(targets)
        else: resolved.add(current)
    return sorted(resolved) or [key]

def init_catalog(c):
    c.executescript("""
        CREATE TABLE IF NOT EXISTS track_artists(track_id TEXT, artist_key TEXT,
            name TEXT, position INTEGER, PRIMARY KEY(track_id,artist_key));
        CREATE INDEX IF NOT EXISTS ix_credit_artist ON track_artists(artist_key,track_id);
        CREATE TABLE IF NOT EXISTS track_albums(track_id TEXT, album_key TEXT,
            album TEXT, artist TEXT, year TEXT, track_no INTEGER, disc_no INTEGER,
            mtime REAL, PRIMARY KEY(track_id,album_key));
        CREATE INDEX IF NOT EXISTS ix_release_album ON track_albums(album_key,track_id);
        CREATE TABLE IF NOT EXISTS album_aliases(old_key TEXT, album_key TEXT,
            PRIMARY KEY(old_key,album_key));
        CREATE TABLE IF NOT EXISTS music_duplicates(old_id TEXT PRIMARY KEY,
            keep_id TEXT, original_path TEXT, saved_path TEXT, metadata TEXT, removed_at REAL);
        CREATE INDEX IF NOT EXISTS ix_duplicate_keep ON music_duplicates(keep_id);
        CREATE TABLE IF NOT EXISTS music_audio_hash(track_id TEXT PRIMARY KEY,
            size INTEGER,mtime_ns INTEGER,digest TEXT);
    """)

def sync_catalog(c, artist_key, folder_artist, ids=None):
    sql, params = "SELECT * FROM tracks", []
    if ids is not None:
        if not ids: return
        sql += " WHERE id IN (%s)" % ",".join("?" for _ in ids)
        params = list(ids)
    for r in c.execute(sql, params).fetchall():
        names = track_credits(r["artist"],r["title"],folder_artist(r["path"]))
        c.execute("UPDATE tracks SET primary_artist=?,merge_key=? WHERE id=?",
            (names[0],artist_key(names[0]),r["id"]))
        carried = []
        appearances = [dict(r)]
        for old in c.execute("SELECT metadata FROM music_duplicates WHERE keep_id=?", (r["id"],)):
            meta = json.loads(old[0])
            carried.extend(track_credits(meta.get("artist"),meta.get("title")))
            appearances.append(meta)
        c.execute("DELETE FROM track_albums WHERE track_id=?", (r["id"],))
        for i, meta in enumerate(appearances):
            owner = canonical_album_artist(meta.get("album_artist"), meta.get("artist"), folder_artist(meta.get("path") or r["path"]))
            key = album_key(owner, meta.get("album"))
            old_key = meta.get("album_key")
            if old_key and old_key != key:
                c.execute("INSERT OR IGNORE INTO album_aliases VALUES(?,?)", (old_key,key))
            if i == 0:
                c.execute("UPDATE tracks SET album_artist=?,album_key=? WHERE id=?", (owner,key,r["id"]))
            c.execute("INSERT OR IGNORE INTO track_albums VALUES(?,?,?,?,?,?,?,?)",
                (r["id"],key,meta.get("album") or "",owner,meta.get("year") or "",
                 meta.get("track_no") or 0,meta.get("disc_no") or 0,meta.get("mtime") or 0))
        names = artist_names(names + carried)
        c.execute("DELETE FROM track_artists WHERE track_id=?", (r["id"],))
        for pos,name in enumerate(names):
            c.execute("INSERT OR IGNORE INTO track_artists VALUES(?,?,?,?)",
                (r["id"],artist_key(name),name,pos))
    for table in ("track_artists","track_albums","music_audio_hash"):
        c.execute(f"DELETE FROM {table} WHERE track_id NOT IN (SELECT id FROM tracks)")
    c.commit()

def _audio_hash(c,row,ffmpeg):
    p=Path(row["path"]); st=p.stat()
    cached=c.execute("SELECT * FROM music_audio_hash WHERE track_id=?", (row["id"],)).fetchone()
    if cached and cached["size"]==st.st_size and cached["mtime_ns"]==st.st_mtime_ns:
        return cached["digest"]
    digest=""
    if Path(ffmpeg).is_file():
        try:
            r=subprocess.run([ffmpeg,"-v","error","-nostdin","-i",str(p),"-map","0:a:0",
                "-vn","-c:a","copy","-f","hash","-hash","sha256","-"],
                capture_output=True,timeout=45,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
            m=re.fullmatch(rb"SHA256=([a-fA-F0-9]{64})\s*",r.stdout)
            if r.returncode==0 and m: digest="audio:"+m[1].decode().lower()
        except (OSError,subprocess.TimeoutExpired): pass
    if not digest:
        h=hashlib.sha256()
        with p.open("rb") as f:
            for block in iter(lambda:f.read(1024*1024),b""): h.update(block)
        if st.st_size: digest="file:"+h.hexdigest()
    after=p.stat()
    if (after.st_size,after.st_mtime_ns)!=(st.st_size,st.st_mtime_ns): return ""
    c.execute("INSERT OR REPLACE INTO music_audio_hash VALUES(?,?,?,?)",
        (row["id"],st.st_size,st.st_mtime_ns,digest))
    return digest

def _quality(r):
    return (Path(r["path"]).suffix.lower() in (".flac",".wav"),
        r["has_cover"] or 0,r["has_lrc"] or 0,-(r["mtime"] or 0),r["id"])

def _merge_references(c,old,keep):
    c.execute("""INSERT OR IGNORE INTO playlist_items(playlist_id,item_id,position,added_at)
        SELECT playlist_id,?,position,added_at FROM playlist_items WHERE item_id=?""",(keep,old))
    c.execute("DELETE FROM playlist_items WHERE item_id=?",(old,))
    c.execute("UPDATE plays SET item_id=? WHERE item_id=?",(keep,old))
    c.execute("""INSERT OR IGNORE INTO music_liked(user_id,item_id,added_at)
        SELECT user_id,?,added_at FROM music_liked WHERE item_id=?""",(keep,old))
    c.execute("DELETE FROM music_liked WHERE item_id=?",(old,))
    c.execute("""INSERT INTO track_scores(user_id,item_id,score)
        SELECT user_id,?,score FROM track_scores WHERE item_id=?
        ON CONFLICT(user_id,item_id) DO UPDATE SET score=MAX(-6,MIN(12,track_scores.score+excluded.score))""",(keep,old))
    c.execute("DELETE FROM track_scores WHERE item_id=?",(old,))
    c.execute("""INSERT INTO dj_recent(user_id,item_id,ts) SELECT user_id,?,ts FROM dj_recent WHERE item_id=?
        ON CONFLICT(user_id,item_id) DO UPDATE SET ts=MAX(dj_recent.ts,excluded.ts)""",(keep,old))
    c.execute("DELETE FROM dj_recent WHERE item_id=?",(old,))
    c.execute("UPDATE playlists SET cover=? WHERE cover=?",(keep,old))
    c.execute("UPDATE clip_suggest SET track_id=? WHERE track_id=?",(keep,old))
    c.execute("UPDATE music_duplicates SET keep_id=? WHERE keep_id=?",(keep,old))
    c.execute("""INSERT OR IGNORE INTO track_albums SELECT ?,album_key,album,artist,year,track_no,disc_no,mtime
        FROM track_albums WHERE track_id=?""",(keep,old))
    c.execute("""INSERT OR IGNORE INTO track_artists SELECT ?,artist_key,name,position
        FROM track_artists WHERE track_id=?""",(keep,old))
    for table in ("track_artists","track_albums","music_audio_hash"):
        c.execute(f"DELETE FROM {table} WHERE track_id=?",(old,))
    c.execute("DELETE FROM tracks WHERE id=?",(old,))

def recover_pending(c,music_root):
    root=Path(music_root).resolve(); saved_root=root/QUARANTINE
    if not saved_root.is_dir(): return
    for journal in saved_root.glob("*/*/restore.json"):
        try:
            data=json.loads(journal.read_text(encoding="utf-8"))
            if data.get("state")!="prepared": continue
            original=Path(data["original"]).resolve(); saved=Path(data["saved"]).resolve()
            if not original.is_relative_to(root) or not saved.is_relative_to(saved_root): continue
            tid=data["metadata"]["id"]
            if c.execute("SELECT 1 FROM music_duplicates WHERE old_id=?",(tid,)).fetchone():
                data["state"]="complete"
            elif c.execute("SELECT 1 FROM tracks WHERE id=?",(tid,)).fetchone():
                for item in saved.parent.iterdir():
                    if item.name=="restore.json" or not item.is_file(): continue
                    target=original.parent/item.name
                    if not target.exists(): shutil.move(str(item),str(target))
                data["state"]="restored"
            else: continue
            journal.write_text(json.dumps(data,ensure_ascii=False,indent=2),encoding="utf-8")
        except (OSError,ValueError,KeyError) as exc:
            print(f"[music/cleanup] récupération en attente : {exc}",flush=True)

def clean_duplicates(c,music_root,ffmpeg,artist_key,progress=None):
    root=Path(music_root).resolve()
    report={"checked":0,"removed":0,"errors":0,"saved_bytes":0,"recovery":str(root/QUARANTINE)}
    if not root.is_dir(): return report
    candidates={}
    for r in c.execute("SELECT * FROM tracks ORDER BY id").fetchall():
        title=unicodedata.normalize("NFKC",r["title"] or "").casefold().strip()
        if not title: continue
        keys=tuple(sorted(artist_key(n) for n in track_credits(r["artist"],r["title"])))
        candidates.setdefault((title,keys),[]).append(r)
    candidates=[rows for rows in candidates.values() if len(rows)>1]
    total=sum(len(rows) for rows in candidates); snapshot=None
    for rows in candidates:
        same={}
        for r in rows:
            try:
                p=Path(r["path"]).resolve()
                if not p.is_relative_to(root) or not p.is_file() or QUARANTINE in p.relative_to(root).parts: continue
                digest=_audio_hash(c,r,ffmpeg)
                if digest: same.setdefault(digest,[]).append(r)
            except (OSError,ValueError): report["errors"]+=1
            finally:
                report["checked"]+=1
                if progress: progress(report["checked"],total)
        c.commit()
        for group in same.values():
            if len(group)<2: continue
            keep=max(group,key=_quality)
            for old in group:
                if old["id"]==keep["id"]: continue
                moved=[]
                try:
                    src=Path(old["path"]).resolve(); keeper=Path(keep["path"]).resolve()
                    if not keeper.is_file() or not src.is_file() or not src.is_relative_to(root): continue
                    if _audio_hash(c,old,ffmpeg)!=_audio_hash(c,keep,ffmpeg): continue
                    c.commit()
                    if snapshot is None:
                        snapshot=root/QUARANTINE/time.strftime("%Y%m%d_%H%M%S")
                        snapshot.mkdir(parents=True,exist_ok=True)
                        with closing(sqlite3.connect(snapshot/"music_before_cleanup.db")) as backup: c.backup(backup)
                    dest=snapshot/old["id"]; dest.mkdir(parents=True,exist_ok=True)
                    saved=dest/src.name; meta=dict(old); journal=dest/"restore.json"
                    data={"original":str(src),"saved":str(saved),"keep_id":keep["id"],"metadata":meta,"state":"prepared"}
                    journal.write_text(json.dumps(data,ensure_ascii=False,indent=2),encoding="utf-8")
                    size=src.stat().st_size
                    lyrics=src.with_suffix(".lrc"); target_lyrics=keeper.with_suffix(".lrc")
                    if lyrics.is_file() and not target_lyrics.exists():
                        shutil.copy2(lyrics,target_lyrics)
                        c.execute("UPDATE tracks SET has_lrc=1 WHERE id=?",(keep["id"],))
                    for source in [src]+[src.with_suffix(ext) for ext in (".lrc",".json",".txt")]:
                        if source.is_file():
                            target=dest/source.name
                            if target.exists(): raise FileExistsError(str(target))
                            shutil.move(str(source),str(target)); moved.append((target,source))
                    c.execute("INSERT OR REPLACE INTO music_duplicates VALUES(?,?,?,?,?,?)",
                        (old["id"],keep["id"],str(src),str(saved),json.dumps(meta,ensure_ascii=False),time.time()))
                    _merge_references(c,old["id"],keep["id"]); c.commit()
                    report["removed"]+=1; report["saved_bytes"]+=size
                    data["state"]="complete"
                    journal.write_text(json.dumps(data,ensure_ascii=False,indent=2),encoding="utf-8")
                except Exception as exc:
                    c.rollback()
                    if c.execute("SELECT 1 FROM tracks WHERE id=?",(old["id"],)).fetchone():
                        for saved,original in reversed(moved):
                            if saved.exists() and not original.exists(): shutil.move(str(saved),str(original))
                    report["errors"]+=1
                    print(f"[music/cleanup] copie conservée : {exc}",flush=True)
    c.commit()
    return report

def resolve_id(c,tid):
    row=c.execute("SELECT keep_id FROM music_duplicates WHERE old_id=?",(tid,)).fetchone()
    return row[0] if row else tid
