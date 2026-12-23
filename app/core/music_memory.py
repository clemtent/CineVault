"""Mémoire d'écoute de la musique : signature d'un morceau, débuts, fins et passages rapides."""
import re
import sqlite3
import time
import unicodedata


def normal(value):
    value=unicodedata.normalize('NFKD',str(value or '')).casefold()
    return re.sub(r'[^\w]+','', ''.join(c for c in value if not unicodedata.combining(c)))


def song_key(track):
    if '_song_key' in track:return track['_song_key']
    # Les rééditions du même enregistrement ne font pas rejouer le même morceau.
    title=re.sub(r'\s*[(\[].*?(?:remaster|deluxe|version|edition).*?[)\]]','',str(track.get('title') or ''),flags=re.I)
    title=re.sub(r'\s*[-–]\s*(?:\d{4}\s*)?remaster.*$','',title,flags=re.I)
    return normal(title),normal(track.get('primary_artist') or track.get('artist'))


def ensure_schema(c):
    c.execute('CREATE TABLE IF NOT EXISTS cv_music_memory_meta(key TEXT PRIMARY KEY,value TEXT)')
    c.execute('''CREATE TABLE IF NOT EXISTS blocked_tracks(user_id INTEGER NOT NULL,item_id TEXT NOT NULL,
        title TEXT,artist TEXT,blocked_at REAL DEFAULT 0,PRIMARY KEY(user_id,item_id))''')
    c.execute('''CREATE TABLE IF NOT EXISTS cv_music_memory(user_id INTEGER NOT NULL,item_id TEXT NOT NULL,
        starts INTEGER NOT NULL DEFAULT 0,completes INTEGER NOT NULL DEFAULT 0,skips INTEGER NOT NULL DEFAULT 0,
        last_played REAL NOT NULL DEFAULT 0,generation INTEGER NOT NULL DEFAULT 0,
        completed_generation INTEGER NOT NULL DEFAULT -1,skipped_generation INTEGER NOT NULL DEFAULT -1,
        PRIMARY KEY(user_id,item_id))''')
    c.execute('''CREATE TABLE IF NOT EXISTS cv_music_events(user_id INTEGER NOT NULL,event_key TEXT NOT NULL,
        created REAL NOT NULL,PRIMARY KEY(user_id,event_key))''')
    try:c.execute('ALTER TABLE cv_music_memory ADD COLUMN hard_skips INTEGER NOT NULL DEFAULT 0')   # skips INSTANTANÉS
    except sqlite3.OperationalError:pass
    if not c.execute("SELECT 1 FROM cv_music_memory_meta WHERE key='imported_plays_v1'").fetchone():
        c.execute('''INSERT OR IGNORE INTO cv_music_memory(user_id,item_id,starts,last_played,generation)
            SELECT user_id,item_id,COUNT(*),MAX(played_at),COUNT(*) FROM plays WHERE user_id IS NOT NULL
            GROUP BY user_id,item_id''')
        c.execute("INSERT OR IGNORE INTO cv_music_memory_meta VALUES('imported_plays_v1','available_history')")


def remember(c,uid,item,action,session=None,now=None):
    """Dans la transaction de l'appelant ; événements répétés sans double comptage."""
    ensure_schema(c);now=time.time() if now is None else now
    if not c.execute('SELECT 1 FROM tracks WHERE id=?',(item,)).fetchone():return False
    session=str(session or '')
    if re.fullmatch(r'[A-Za-z0-9_-]{8,128}',session):
        inserted=c.execute('INSERT OR IGNORE INTO cv_music_events VALUES(?,?,?)',(uid,session+':'+action,now)).rowcount
        if not inserted:return False
    c.execute('INSERT OR IGNORE INTO cv_music_memory(user_id,item_id) VALUES(?,?)',(uid,item))
    if action=='start':
        c.execute('UPDATE cv_music_memory SET starts=starts+1,generation=generation+1,last_played=? WHERE user_id=? AND item_id=?',(now,uid,item))
    elif action in {'complete','skip','hard_skip'}:
        column,marker=('completes','completed_generation') if action=='complete' else ('skips','skipped_generation')
        extra=',hard_skips=hard_skips+1' if action=='hard_skip' else ''
        changed=c.execute(f'UPDATE cv_music_memory SET {column}={column}+1{extra},{marker}=generation WHERE user_id=? AND item_id=? AND {marker}<generation',(uid,item)).rowcount
        if not changed:return False
    else:raise ValueError('Événement musical inconnu')
    c.execute('DELETE FROM cv_music_events WHERE user_id=? AND created<?',(uid,now-90*86400))
    return True
