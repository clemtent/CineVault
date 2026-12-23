import os
import sqlite3
import json
import threading
from pathlib import Path
from datetime import datetime
from app.core import mixed_library

# Cache stored inside the app folder: <app_root>/cache/movies.db
_APP_DIR   = Path(__file__).resolve().parent.parent.parent
_CACHE_DIR = _APP_DIR / "cache"

WATCH_STATUSES = ["À voir", "En cours", "Vu"]


def _specific_name(filename: str, min_letters: int = 6) -> str:
    """Nom de fichier assez PARLANT pour reconnaître le même fichier ailleurs (date
    d'ajout héritée après un déplacement / un renommage de dossier), sinon "".
    « 01 - Pilot.mkv », « Episode 1.mp4 », « S01E02.mkv » existent dans plusieurs
    séries : ils ne doivent jamais faire hériter la date d'un AUTRE fichier."""
    import re as _re
    fn = os.path.basename(str(filename or "").replace("\\", "/"))
    stem = os.path.splitext(fn)[0].lower()
    letters = _re.sub(r"\b(?:s\d+e\d+|\d+x\d+|s\d+|e\d+|ep(?:isode)?|part(?:ie)?|saison|season|vol)\b", " ", stem)
    letters = _re.sub(r"[^a-zà-ÿ]+", "", letters)
    return fn if len(letters) >= min_letters else ""


class MovieCache:
    """
    Thread-safe SQLite cache for:
      - Full TMDB metadata (title, year, genres, cast, keywords, budget…)
      - All binary images (poster, backdrop, actor photos)
      - User data (personal rating, note, favorite, watch status)
    All images and metadata are stored locally — no API re-call is ever
    needed once a movie has been fetched.
    """

    def __init__(self):
        _CACHE_DIR.mkdir(parents=True, exist_ok=True)
        self.cache_dir = _CACHE_DIR
        self.db_path   = _CACHE_DIR / "movies.db"
        self._local    = threading.local()
        self._init_db()

    # ── Connection (one per thread) ──────────────────────────────────────────
    def _conn(self) -> sqlite3.Connection:
        if not getattr(self._local, "conn", None):
            conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA journal_mode=WAL")
            conn.execute("PRAGMA synchronous=NORMAL")
            self._local.conn = conn
        return self._local.conn

    # ── Schema ───────────────────────────────────────────────────────────────
    def _init_db(self):
        conn = self._conn()
        conn.executescript("""
            CREATE TABLE IF NOT EXISTS movies (
                file_path            TEXT PRIMARY KEY,
                title                TEXT DEFAULT '',
                year                 INTEGER DEFAULT 0,
                tmdb_id              INTEGER DEFAULT 0,
                overview             TEXT DEFAULT '',
                tagline              TEXT DEFAULT '',
                vote_average         REAL DEFAULT 0,
                vote_count           INTEGER DEFAULT 0,
                genres               TEXT DEFAULT '[]',
                runtime              INTEGER DEFAULT 0,
                poster_path          TEXT DEFAULT '',
                backdrop_path        TEXT DEFAULT '',
                cast_json            TEXT DEFAULT '[]',
                director             TEXT DEFAULT '',
                writer               TEXT DEFAULT '',
                composer             TEXT DEFAULT '',
                original_language    TEXT DEFAULT '',
                production_countries TEXT DEFAULT '[]',
                spoken_languages     TEXT DEFAULT '[]',
                budget               INTEGER DEFAULT 0,
                revenue              INTEGER DEFAULT 0,
                status               TEXT DEFAULT '',
                homepage             TEXT DEFAULT '',
                keywords_json        TEXT DEFAULT '[]',
                source               TEXT DEFAULT '',
                source_name          TEXT DEFAULT '',
                filename             TEXT DEFAULT '',
                images_cached        INTEGER DEFAULT 0,
                cached_at            TEXT DEFAULT '',
                user_rating          INTEGER DEFAULT 0,
                user_note            TEXT DEFAULT '',
                user_favorite        INTEGER DEFAULT 0,
                watch_status         TEXT DEFAULT 'À voir'
            );

            CREATE TABLE IF NOT EXISTS images (
                url       TEXT PRIMARY KEY,
                data      BLOB NOT NULL,
                cached_at TEXT DEFAULT ''
            );

            CREATE TABLE IF NOT EXISTS movie_stream_metadata (
                file_path TEXT PRIMARY KEY,
                size INTEGER NOT NULL,
                mtime_ns INTEGER NOT NULL,
                streams TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS api_cache (
                key       TEXT PRIMARY KEY,
                data      TEXT NOT NULL,
                cached_at INTEGER DEFAULT (strftime('%s','now'))
            );

            CREATE INDEX IF NOT EXISTS idx_movies_tmdb   ON movies(tmdb_id);
            CREATE INDEX IF NOT EXISTS idx_movies_year   ON movies(year);
            CREATE INDEX IF NOT EXISTS idx_movies_fav    ON movies(user_favorite);
            CREATE INDEX IF NOT EXISTS idx_movies_watch  ON movies(watch_status);
            CREATE INDEX IF NOT EXISTS idx_movies_rating ON movies(user_rating);

            CREATE TABLE IF NOT EXISTS tv_shows (
                show_key        TEXT PRIMARY KEY,
                source_name     TEXT DEFAULT '',
                show_name       TEXT DEFAULT '',
                tmdb_id         INTEGER DEFAULT 0,
                name            TEXT DEFAULT '',
                poster_path     TEXT DEFAULT '',
                backdrop_path   TEXT DEFAULT '',
                overview        TEXT DEFAULT '',
                vote_average    REAL DEFAULT 0,
                genres          TEXT DEFAULT '[]',
                first_air_date  TEXT DEFAULT '',
                number_of_seasons INTEGER DEFAULT 0,
                cached_at       TEXT DEFAULT ''
            );

            CREATE TABLE IF NOT EXISTS episodes (
                file_path       TEXT PRIMARY KEY,
                show_key        TEXT NOT NULL,
                source_name     TEXT DEFAULT '',
                smb_share       TEXT DEFAULT '',
                smb_path        TEXT DEFAULT '',
                filename        TEXT DEFAULT '',
                season_number   INTEGER DEFAULT 1,
                episode_number  INTEGER DEFAULT 1,
                title           TEXT DEFAULT '',
                overview        TEXT DEFAULT '',
                still_path      TEXT DEFAULT '',
                air_date        TEXT DEFAULT '',
                runtime         INTEGER DEFAULT 0,
                vote_average    REAL DEFAULT 0,
                cached_at       TEXT DEFAULT '',
                watch_status    TEXT DEFAULT 'À voir',
                watch_position  INTEGER DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS watch_progress (
                file_path       TEXT PRIMARY KEY,
                position_secs   INTEGER DEFAULT 0,
                duration_secs   INTEGER DEFAULT 0,
                updated_at      TEXT DEFAULT ''
            );

            CREATE INDEX IF NOT EXISTS idx_episodes_show   ON episodes(show_key);
            CREATE INDEX IF NOT EXISTS idx_episodes_season ON episodes(show_key, season_number);
            CREATE INDEX IF NOT EXISTS idx_episode_location ON episodes(smb_path COLLATE NOCASE, season_number, episode_number);
            CREATE INDEX IF NOT EXISTS idx_movie_location ON movies(file_path COLLATE NOCASE);
            CREATE TABLE IF NOT EXISTS media_moves (
                old_path TEXT PRIMARY KEY COLLATE NOCASE,
                new_path TEXT NOT NULL,
                kind TEXT NOT NULL
            );
        """)
        conn.commit()
        self._migrate()

    def _migrate(self):
        """Safely add columns missing from an older DB."""
        conn = self._conn()
        existing = {row[1] for row in conn.execute("PRAGMA table_info(movies)").fetchall()}
        new_cols = {
            "writer":               "TEXT DEFAULT ''",
            "composer":             "TEXT DEFAULT ''",
            "production_countries": "TEXT DEFAULT '[]'",
            "spoken_languages":     "TEXT DEFAULT '[]'",
            "budget":               "INTEGER DEFAULT 0",
            "revenue":              "INTEGER DEFAULT 0",
            "status":               "TEXT DEFAULT ''",
            "homepage":             "TEXT DEFAULT ''",
            "keywords_json":        "TEXT DEFAULT '[]'",
            "source":               "TEXT DEFAULT ''",
            "source_name":          "TEXT DEFAULT ''",
            "filename":             "TEXT DEFAULT ''",
            "images_cached":        "INTEGER DEFAULT 0",
            "user_rating":          "INTEGER DEFAULT 0",
            "user_note":            "TEXT DEFAULT ''",
            "user_favorite":        "INTEGER DEFAULT 0",
            "watch_status":         "TEXT DEFAULT 'À voir'",
            "tagline":              "TEXT DEFAULT ''",
            # « missing » = le fichier n'est plus sur le disque (disque mort / supprimé).
            # On MASQUE (au lieu de supprimer) → réversible si le fichier revient.
            "missing":              "INTEGER DEFAULT 0",
            # « added_at » (secondes unix) = PREMIÈRE fois que le fichier a été vu. NULL =
            # pas encore connu : rempli en fond d'après la date de modification du
            # fichier (voir added_at_pending / set_added_at). Badge NOUVEAU côté clients.
            "added_at":             "INTEGER",
            # « missing_since » (secondes unix) = moment où le fichier a été vu DISPARU
            # (page Santé : « disparu depuis le … »). NULL = présent, ou disparu avant
            # le suivi (29/09/2026).
            "missing_since":        "INTEGER",
        }
        for col, typedef in new_cols.items():
            if col not in existing:
                conn.execute(f"ALTER TABLE movies ADD COLUMN {col} {typedef}")
        # Même drapeau « missing » sur les épisodes de série.
        ep_cols = {row[1] for row in conn.execute("PRAGMA table_info(episodes)").fetchall()}
        if "missing" not in ep_cols:
            conn.execute("ALTER TABLE episodes ADD COLUMN missing INTEGER DEFAULT 0")
        if "added_at" not in ep_cols:
            conn.execute("ALTER TABLE episodes ADD COLUMN added_at INTEGER")
        if "missing_since" not in ep_cols:
            conn.execute("ALTER TABLE episodes ADD COLUMN missing_since INTEGER")
        conn.execute("CREATE INDEX IF NOT EXISTS idx_movie_presence ON movies(file_path COLLATE NOCASE, missing)")
        conn.commit()

    # ── Save / get movie metadata ────────────────────────────────────────────
    def save_movie(self, file_path: str, data: dict):
        conn = self._conn()
        conn.execute(
            """
            INSERT INTO movies
            (file_path, title, year, tmdb_id,
             overview, tagline, vote_average, vote_count,
             genres, runtime, poster_path, backdrop_path,
             cast_json, director, writer, composer,
             original_language, production_countries, spoken_languages,
             budget, revenue, status, homepage, keywords_json,
             source, source_name, filename, cached_at, added_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,
                    -- Première vue du film, y compris les copies disparues.
                    COALESCE((SELECT MIN(COALESCE(NULLIF(added_at,0),CAST(strftime('%s',cached_at,'utc') AS INTEGER)))
                              FROM movies WHERE tmdb_id=? AND tmdb_id>0),
                             (SELECT MIN(COALESCE(NULLIF(added_at,0),CAST(strftime('%s',cached_at,'utc') AS INTEGER)))
                              FROM movies WHERE filename=? COLLATE NOCASE AND filename!=''
                              AND (tmdb_id IS NULL OR tmdb_id=0 OR ?=0 OR tmdb_id=?)),
                             CAST(strftime('%s','now') AS INTEGER)))
            -- Préserve la première date et les données utilisateur à chaque rescan.
            -- ⚠️ SURTOUT PAS « INSERT OR REPLACE » : il SUPPRIME la ligne puis la
            -- réinsère, donc toute colonne non citée ici retombe à son DEFAULT.
            -- On perdait à chaque re-scan : user_favorite, user_rating, user_note,
            -- watch_status, missing, images_cached, video_height, video_codec.
            ON CONFLICT(file_path) DO UPDATE SET
                title = excluded.title,
                year = excluded.year,
                tmdb_id = excluded.tmdb_id,
                overview = excluded.overview,
                tagline = excluded.tagline,
                vote_average = excluded.vote_average,
                vote_count = excluded.vote_count,
                genres = excluded.genres,
                runtime = excluded.runtime,
                poster_path = excluded.poster_path,
                backdrop_path = excluded.backdrop_path,
                cast_json = excluded.cast_json,
                director = excluded.director,
                writer = excluded.writer,
                composer = excluded.composer,
                original_language = excluded.original_language,
                production_countries = excluded.production_countries,
                spoken_languages = excluded.spoken_languages,
                budget = excluded.budget,
                revenue = excluded.revenue,
                status = excluded.status,
                homepage = excluded.homepage,
                keywords_json = excluded.keywords_json,
                source = excluded.source,
                source_name = excluded.source_name,
                filename = excluded.filename,
                added_at = COALESCE(NULLIF(movies.added_at,0),
                                    CAST(strftime('%s',movies.cached_at,'utc') AS INTEGER), excluded.added_at),
                cached_at = excluded.cached_at
            """,
            (
                file_path,
                data.get("title", ""),
                data.get("year", 0),
                data.get("tmdb_id", 0),
                data.get("overview", ""),
                data.get("tagline", ""),
                data.get("vote_average", 0.0),
                data.get("vote_count", 0),
                json.dumps(data.get("genres", [])),
                data.get("runtime", 0),
                data.get("poster_path", ""),
                data.get("backdrop_path", ""),
                json.dumps(data.get("cast", [])),
                data.get("director", ""),
                data.get("writer", ""),
                data.get("composer", ""),
                data.get("original_language", ""),
                json.dumps(data.get("production_countries", [])),
                json.dumps(data.get("spoken_languages", [])),
                data.get("budget", 0),
                data.get("revenue", 0),
                data.get("status", ""),
                data.get("homepage", ""),
                json.dumps(data.get("keywords", [])),
                data.get("source", ""),
                data.get("source_name", ""),
                data.get("filename", ""),
                datetime.now().isoformat(),
                int(data.get("tmdb_id") or 0),
                _specific_name(data.get("filename") or file_path, 3),
                int(data.get("tmdb_id") or 0), int(data.get("tmdb_id") or 0),
            ),
        )
        if mixed_library.is_mixed_file(file_path) and mixed_library.file_kind(file_path) == "movie":
            self.reconcile_mixed_movie(file_path)
        else:
            conn.commit()

    def get_movie(self, file_path: str) -> dict | None:
        row = self._conn().execute(
            "SELECT * FROM movies WHERE file_path = ?", (file_path,)
        ).fetchone()
        return self._row_to_dict(row) if row else None

    def reconcile_mixed_movie(self, fp):
        """Un film de Série 2 peut déjà exister comme épisode dans l'ancien index."""
        conn = self._conn()
        with conn:
            conn.execute("""UPDATE movies SET added_at=e.added_at
                            FROM episodes AS e WHERE movies.file_path=? AND e.file_path=movies.file_path
                            AND e.added_at>0 AND (movies.added_at IS NULL OR movies.added_at>e.added_at)""", (fp,))
            conn.execute("""UPDATE episodes SET missing=1,missing_since=COALESCE(missing_since,unixepoch())
                            WHERE file_path=? AND COALESCE(missing,0)=0
                            AND EXISTS(SELECT 1 FROM movies WHERE file_path=?)""", (fp,fp))

    def get_all_movies(self, include_missing: bool = False) -> list[dict]:
        # Par défaut on masque les films dont le fichier a disparu (disque mort) : ils ne
        # doivent plus apparaître nulle part (catalogue, accueil, tendances…).
        where = "" if include_missing else "WHERE COALESCE(missing,0)=0"
        rows = self._conn().execute(
            f"SELECT * FROM movies {where} ORDER BY title COLLATE NOCASE"
        ).fetchall()
        return [self._row_to_dict(r) for r in rows]

    # ── Date d'ajout (added_at) : rattrapage en fond ──────────────────────────
    _ADDED_TABLES = ("movies", "episodes")

    def added_at_pending(self, table: str, limit: int = 500) -> list[str]:
        """Fichiers PRÉSENTS (missing=0) dont la date d'ajout est encore inconnue."""
        if table not in self._ADDED_TABLES:
            return []
        try:
            rows = self._conn().execute(
                f"SELECT file_path FROM {table} WHERE added_at IS NULL "
                f"AND COALESCE(missing,0)=0 AND file_path IS NOT NULL AND file_path!='' "
                f"LIMIT ?", (int(limit),)).fetchall()
        except sqlite3.Error:
            return []
        return [r[0] for r in rows]

    def added_at_pending_count(self) -> dict:
        out = {}
        for t in self._ADDED_TABLES:
            try:
                out[t] = self._conn().execute(
                    f"SELECT COUNT(*) FROM {t} WHERE added_at IS NULL "
                    f"AND COALESCE(missing,0)=0").fetchone()[0]
            except sqlite3.Error:
                out[t] = -1
        return out

    def set_added_at(self, table: str, pairs) -> int:
        """[(file_path, unix_s)] → n lignes mises à jour. N'écrase JAMAIS une date
        déjà connue (clause « added_at IS NULL ») : un rescan concurrent qui aurait
        posé la vraie date de première vue garde la main."""
        if table not in self._ADDED_TABLES:
            return 0
        pairs = [(int(ts), fp) for fp, ts in pairs if fp and ts and int(ts) > 0]
        if not pairs:
            return 0
        conn = self._conn()
        cur = conn.executemany(
            f"UPDATE {table} SET added_at=? WHERE file_path=? AND added_at IS NULL", pairs)
        conn.commit()
        return cur.rowcount if cur.rowcount is not None and cur.rowcount >= 0 else len(pairs)

    def repair_added_at(self, dry: bool = False) -> dict:
        """Rend leur date de PREMIÈRE VUE aux fichiers déjà connus sous un autre chemin
        (dossier de série renommé, film déplacé) : même nom de fichier « parlant » (et
        même saison / épisode pour une série) vu plus tôt → la date la plus ancienne.
        Avant le 29/09, un renommage de dossier refaisait passer toute la série pour
        une nouveauté (« Yellowstone.iNTEGRALE… » → « Yellowstone » : 53 épisodes).
        Ne fait que RECULER une date (jamais avancer) : idempotent."""
        out = {"episodes": 0, "movies": 0}
        conn = self._conn()
        try:
            groups: dict = {}
            for fp, fn, se, ep, at, m in conn.execute(
                    "SELECT file_path, filename, season_number, episode_number, added_at, "
                    "COALESCE(missing,0) FROM episodes WHERE added_at>0").fetchall():
                key = _specific_name(fn or fp)
                if key:
                    groups.setdefault((key.lower(), se, ep), []).append((fp, at, m))
            fixes = []
            for lst in groups.values():
                if len(lst) < 2:
                    continue
                first = min(x[1] for x in lst)
                fixes += [(first, fp) for fp, at, m in lst if not m and at > first + 86400]
            out["episodes"] = len(fixes)
            if fixes and not dry:
                conn.executemany("UPDATE episodes SET added_at=? WHERE file_path=?", fixes)
            mgroups = {}
            for fp, fn, tid, at in conn.execute(
                    "SELECT file_path, filename, tmdb_id, COALESCE(NULLIF(added_at,0), "
                    "CAST(strftime('%s',cached_at,'utc') AS INTEGER)) FROM movies"):
                name = _specific_name(fn or fp, 3)
                key = ("id", tid) if tid and tid > 0 else ("name", (name or "").casefold())
                if at and key[1]:
                    mgroups.setdefault(key, []).append((fp, at))
            mfix = []
            for copies in mgroups.values():
                first = min(at for _, at in copies)
                mfix.extend((first, fp) for fp, at in copies if at > first)
            out["movies"] = len(mfix)
            if mfix and not dry:
                conn.executemany("UPDATE movies SET added_at=? WHERE file_path=?", mfix)
            if not dry and (fixes or mfix):
                conn.commit()
        except sqlite3.Error as exc:
            out["error"] = str(exc)
        return out

    # ── Fichiers disparus (disque mort / supprimés) ───────────────────────────
    def sync_missing(self, table: str, present_paths, reachable_roots) -> dict:
        """Met à jour le drapeau « missing » d'après un scan RÉCENT.

        - `present_paths` : fichiers RÉELLEMENT trouvés lors du scan.
        - `reachable_roots` : partages/racines accessibles au moment du scan.

        On ne masque un fichier QUE s'il est sous une racine ACCESSIBLE et absent du
        scan (⇒ vraiment supprimé). Un fichier sous une racine injoignable (disque
        débranché) est laissé tel quel : on ne vide jamais la biblio par accident.
        Réversible : un fichier qui réapparaît est ré-affiché (missing=0).
        """
        if table not in ("movies", "episodes"):
            raise ValueError("table invalide")
        conn = self._conn()
        def _norm(p: str) -> str:
            return os.path.normcase(os.path.normpath(p))
        roots = [_norm(r).rstrip("\\/") + os.sep for r in reachable_roots if r]
        if not roots:
            return {"gone": 0, "back": 0, "skipped": 0}
        present = {_norm(p) for p in present_paths if p}

        # ── GARDE-FOU « disque détaché mais partage encore monté » ──────────────
        # Un partage peut être JOIGNABLE (net use OK, Path.exists) tout en étant VIDE
        # parce que le disque physique est détaché. Le scan y trouve alors 0 fichier →
        # sans garde-fou, sync_missing masquerait TOUS les films de ce disque d'un coup
        # (bug vécu : Films2 détaché a masqué 222 films). Règle : pour chaque racine, on
        # compte les fichiers PRÉSENTS trouvés dessous ; si c'est ~0 alors que la base
        # connaît beaucoup de fichiers dessous, on considère la racine SUSPECTE et on n'y
        # masque RIEN (fail-safe = garder visible). Réversible : dès que le disque revient
        # peuplé, le scan suivant re-bascule normalement.
        known_per_root = {r: 0 for r in roots}
        present_per_root = {r: 0 for r in roots}
        rows = conn.execute(f"SELECT file_path, COALESCE(missing,0) FROM {table}").fetchall()
        for fp, _m in rows:
            if not fp:
                continue
            np = _norm(fp)
            for r in roots:
                if np.startswith(r):
                    known_per_root[r] += 1
                    if np in present:
                        present_per_root[r] += 1
                    break
        suspect = set()
        for r in roots:
            known = known_per_root[r]
            seen = present_per_root[r]
            # racine qui DEVRAIT contenir des fichiers (>20 connus) mais n'en présente
            # quasi aucun (<5 %) → disque probablement détaché → on ne masque rien.
            if known >= 20 and seen < max(1, known * 0.05):
                suspect.add(r)

        gone = back = skipped = 0
        to_missing, to_present = [], []
        for fp, cur_missing in rows:
            if not fp:
                continue
            npath = _norm(fp)
            root = next((r for r in roots if npath.startswith(r)), None)
            if root is None:
                skipped += 1            # racine injoignable → on n'y touche pas
                continue
            if npath in present:
                if cur_missing:
                    to_present.append(fp); back += 1
            elif root in suspect:
                skipped += 1            # disque détaché-mais-monté → on ne masque pas
            elif not cur_missing:
                to_missing.append(fp); gone += 1
        # « Disparu depuis » (page Santé) : posé au passage à missing=1, effacé au retour.
        has_since = any(r[1] == "missing_since" for r in conn.execute(f"PRAGMA table_info({table})").fetchall())
        now = int(datetime.now().timestamp())
        for fp in to_missing:
            if has_since:
                conn.execute(f"UPDATE {table} SET missing=1, missing_since=? WHERE file_path=?", (now, fp))
            else:
                conn.execute(f"UPDATE {table} SET missing=1 WHERE file_path=?", (fp,))
        for fp in to_present:
            if has_since:
                conn.execute(f"UPDATE {table} SET missing=0, missing_since=NULL WHERE file_path=?", (fp,))
            else:
                conn.execute(f"UPDATE {table} SET missing=0 WHERE file_path=?", (fp,))
        conn.commit()
        return {"gone": gone, "back": back, "skipped": skipped}

    # ── Image cache flag ─────────────────────────────────────────────────────
    def mark_images_cached(self, file_path: str):
        conn = self._conn()
        conn.execute(
            "UPDATE movies SET images_cached = 1 WHERE file_path = ?", (file_path,)
        )
        conn.commit()

    def is_images_cached(self, file_path: str) -> bool:
        row = self._conn().execute(
            "SELECT images_cached FROM movies WHERE file_path = ?", (file_path,)
        ).fetchone()
        return bool(row and row[0])

    # ── User data ────────────────────────────────────────────────────────────
    def set_user_data(
        self,
        file_path: str,
        *,
        rating: int | None = None,
        note: str | None = None,
        favorite: bool | None = None,
        watch_status: str | None = None,
    ):
        fields, values = [], []
        if rating is not None:
            fields.append("user_rating = ?");   values.append(max(0, min(5, int(rating))))
        if note is not None:
            fields.append("user_note = ?");     values.append(str(note))
        if favorite is not None:
            fields.append("user_favorite = ?"); values.append(1 if favorite else 0)
        if watch_status is not None:
            fields.append("watch_status = ?");  values.append(watch_status)
        if not fields:
            return
        values.append(file_path)
        conn = self._conn()
        conn.execute(
            f"UPDATE movies SET {', '.join(fields)} WHERE file_path = ?", values
        )
        conn.commit()

    def get_global_favorite_paths(self) -> list[str]:
        """Anciens favoris GLOBAUX (colonne movies.user_favorite, commune à toute la
        famille). Lus UNE fois pour la migration vers les favoris par compte (C6) ;
        la colonne n'est pas remise à zéro, pour pouvoir revenir en arrière."""
        try:
            return [r[0] for r in self._conn().execute(
                "SELECT file_path FROM movies WHERE user_favorite=1 "
                "AND file_path IS NOT NULL AND file_path!=''").fetchall()]
        except Exception:
            return []

    def get_user_data(self, file_path: str) -> dict:
        row = self._conn().execute(
            "SELECT user_rating, user_note, user_favorite, watch_status "
            "FROM movies WHERE file_path = ?",
            (file_path,),
        ).fetchone()
        if row:
            return {
                "user_rating":   int(row["user_rating"] or 0),
                "user_note":     row["user_note"] or "",
                "user_favorite": bool(row["user_favorite"]),
                "watch_status":  row["watch_status"] or "À voir",
            }
        return {"user_rating": 0, "user_note": "", "user_favorite": False, "watch_status": "À voir"}

    # ── Stats ────────────────────────────────────────────────────────────────
    def get_stats(self) -> dict:
        conn = self._conn()
        total   = conn.execute("SELECT COUNT(*) FROM movies").fetchone()[0]
        avg_row = conn.execute(
            "SELECT AVG(vote_average) FROM movies WHERE vote_average > 0"
        ).fetchone()
        avg   = round(avg_row[0] or 0, 1)
        favs  = conn.execute("SELECT COUNT(*) FROM movies WHERE user_favorite = 1").fetchone()[0]
        rated = conn.execute("SELECT COUNT(*) FROM movies WHERE user_rating  > 0").fetchone()[0]
        watch_rows = conn.execute(
            "SELECT watch_status, COUNT(*) FROM movies GROUP BY watch_status"
        ).fetchall()
        by_watch = {r[0]: r[1] for r in watch_rows}
        return {
            "total":     total,
            "avg_tmdb":  avg,
            "favorites": favs,
            "rated":     rated,
            "by_watch":  by_watch,
            "size_mb":   self.cache_size_mb(),
        }

    # ── Images ───────────────────────────────────────────────────────────────
    def get_image(self, url: str) -> bytes | None:
        row = self._conn().execute(
            "SELECT data FROM images WHERE url = ?", (url,)
        ).fetchone()
        if row:
            # LRU : on note l'image comme « servie » EN MÉMOIRE (un simple add dans un
            # set) ; flush_image_touches() l'écrit en base par lots. Jamais d'écriture
            # SQLite sur ce chemin chaud (/api/image = des centaines d'appels par page).
            try:
                self._img_touch_set().add(url)
            except Exception:
                pass
        return row["data"] if row else None

    def _img_touch_set(self) -> set:
        s = getattr(self, "_img_touched", None)
        if s is None:
            s = self._img_touched = set()
        return s

    def flush_image_touches(self) -> int:
        """Écrit en base (un seul lot) la date de dernière lecture des images servies
        depuis le dernier flush → la purge par plafond garde les images utilisées."""
        s = self._img_touch_set()
        if not s:
            return 0
        urls = list(s)
        s.difference_update(urls)
        now = datetime.now().isoformat()
        try:
            conn = self._conn()
            for i in range(0, len(urls), 500):
                chunk = urls[i:i + 500]
                conn.execute(
                    "UPDATE images SET cached_at=? WHERE url IN (%s)" % ",".join("?" * len(chunk)),
                    [now] + chunk)
            conn.commit()
        except Exception:
            return 0
        return len(urls)

    def images_stats(self) -> dict:
        """Nombre et poids (Mo) des images en cache dans movies.db."""
        try:
            n, b = self._conn().execute(
                "SELECT COUNT(*), COALESCE(SUM(length(data)),0) FROM images").fetchone()
            return {"count": int(n or 0), "mb": round((b or 0) / 1048576, 1)}
        except Exception:
            return {"count": 0, "mb": 0.0}

    def prune_images(self, max_mb: float, dry: bool = False) -> dict:
        """Plafonne la table images : au-delà de `max_mb`, supprime les images les
        moins récemment servies jusqu'à 90 % du plafond. Ce ne sont QUE des copies
        (affiches/photos TMDB, TVMaze…) : elles se re-téléchargent à la demande.
        Ne fait PAS de VACUUM (verrouillerait 1,9 Go) : SQLite réutilise les pages."""
        out = {"before_mb": 0.0, "deleted": 0, "freed_mb": 0.0, "max_mb": max_mb, "dry_run": dry}
        try:
            if not dry:
                self.flush_image_touches()
            conn = self._conn()
            total = conn.execute("SELECT COALESCE(SUM(length(data)),0) FROM images").fetchone()[0] or 0
            out["before_mb"] = round(total / 1048576, 1)
            cap = float(max_mb) * 1048576
            if max_mb <= 0 or total <= cap:
                return out
            target = cap * 0.9
            victims, freed = [], 0
            for r in conn.execute("SELECT url, length(data) FROM images ORDER BY cached_at ASC"):
                if total - freed <= target:
                    break
                victims.append(r[0])
                freed += int(r[1] or 0)
            out["deleted"] = len(victims)
            out["freed_mb"] = round(freed / 1048576, 1)
            if dry or not victims:
                return out
            for i in range(0, len(victims), 500):
                chunk = victims[i:i + 500]
                conn.execute("DELETE FROM images WHERE url IN (%s)" % ",".join("?" * len(chunk)), chunk)
            # L'appli de bureau se fie à ce drapeau pour ne pas re-précharger : on le
            # remet à 0 pour qu'elle retélécharge ce qui manque.
            conn.execute("UPDATE movies SET images_cached = 0 WHERE images_cached = 1")
            conn.commit()
        except Exception as e:
            out["error"] = str(e)
        return out

    def save_image(self, url: str, data: bytes):
        conn = self._conn()
        conn.execute(
            "INSERT OR REPLACE INTO images (url, data, cached_at) VALUES (?, ?, ?)",
            (url, data, datetime.now().isoformat()),
        )
        conn.commit()

    def cache_size_mb(self) -> float:
        return self.db_path.stat().st_size / (1024 * 1024) if self.db_path.exists() else 0.0

    # ── Cache générique des réponses API (TMDB…) ─────────────────────────────
    def get_api_cache_row(self, key: str) -> tuple | None:
        """(data: str, cached_at: int epoch) SANS condition d'âge, ou None.
        Sert au client TMDB : durée de vie calculée d'après le contenu, et
        « stale-if-error » (resservir la copie périmée si l'API ne répond pas)."""
        try:
            row = self._conn().execute(
                "SELECT data, cached_at FROM api_cache WHERE key = ?", (key,)
            ).fetchone()
            if not row:
                return None
            return (row["data"], int(row["cached_at"] or 0))
        except Exception:
            return None

    def delete_api_cache(self, keys) -> int:
        """Supprime des entrées précises (purge ciblée d'un titre)."""
        keys = [k for k in (keys or []) if k]
        n = 0
        try:
            conn = self._conn()
            for i in range(0, len(keys), 500):
                chunk = keys[i:i + 500]
                n += conn.execute("DELETE FROM api_cache WHERE key IN (%s)"
                                  % ",".join("?" * len(chunk)), chunk).rowcount or 0
            conn.commit()
        except Exception:
            pass
        return n

    def delete_api_cache_like(self, patterns) -> int:
        """Supprime les entrées dont la clé correspond à un motif LIKE
        (ex. 'epcast:1399:%'). Motifs fournis par le code serveur, jamais par l'URL."""
        n = 0
        try:
            conn = self._conn()
            for pat in (patterns or []):
                if pat:
                    n += conn.execute("DELETE FROM api_cache WHERE key LIKE ?", (pat,)).rowcount or 0
            conn.commit()
        except Exception:
            pass
        return n

    def purge_api_cache_older(self, prefix: str, max_age_s: int, dry: bool = False) -> int:
        """Ménage : supprime les entrées `prefix*` plus vieilles que max_age_s (jamais
        relues depuis : une entrée relue et rafraîchie repart à zéro)."""
        import time as _t
        lim = int(_t.time()) - int(max_age_s)
        try:
            conn = self._conn()
            if dry:
                return int(conn.execute(
                    "SELECT COUNT(*) FROM api_cache WHERE key LIKE ? AND cached_at < ?",
                    (prefix + "%", lim)).fetchone()[0] or 0)
            n = conn.execute("DELETE FROM api_cache WHERE key LIKE ? AND cached_at < ?",
                             (prefix + "%", lim)).rowcount or 0
            conn.commit()
            return n
        except Exception:
            return 0

    def api_cache_stats(self) -> dict:
        """Nombre/poids des réponses API en cache, par famille de clé (tmdb:, rt:…)."""
        out = {"count": 0, "mb": 0.0, "by_prefix": {}}
        try:
            for pfx, n, b in self._conn().execute(
                    "SELECT substr(key, 1, instr(key, ':')), COUNT(*), COALESCE(SUM(length(data)),0) "
                    "FROM api_cache GROUP BY 1 ORDER BY 2 DESC"):
                out["by_prefix"][pfx or "?"] = {"count": int(n), "mb": round((b or 0) / 1048576, 1)}
                out["count"] += int(n)
                out["mb"] += (b or 0) / 1048576
            out["mb"] = round(out["mb"], 1)
        except Exception:
            pass
        return out

    def get_api_cache(self, key: str, max_age: int = 0) -> str | None:
        """Renvoie la réponse JSON cachée (str) ou None. max_age=0 → jamais expiré
        (réservé aux appelants qui gèrent eux-mêmes la fraîcheur ; le client TMDB
        passe par get_api_cache_row et ses durées de vie par endpoint)."""
        try:
            row = self._conn().execute(
                "SELECT data, cached_at FROM api_cache WHERE key = ?", (key,)
            ).fetchone()
            if not row:
                return None
            if max_age > 0:
                import time as _t
                if _t.time() - (row["cached_at"] or 0) > max_age:
                    return None
            return row["data"]
        except Exception:
            return None

    def set_api_cache(self, key: str, data: str):
        try:
            import time as _t
            conn = self._conn()
            conn.execute(
                "INSERT OR REPLACE INTO api_cache (key, data, cached_at) VALUES (?, ?, ?)",
                (key, data, int(_t.time())),
            )
            conn.commit()
        except Exception:
            pass

    def clear_api_cache(self, prefixes=None) -> int:
        """Vide le cache API. prefixes=None → TOUT (comportement historique) ;
        sinon seulement les clés commençant par l'un des préfixes (ex. ['tmdb:'])."""
        try:
            conn = self._conn()
            if not prefixes:
                n = conn.execute("SELECT COUNT(*) FROM api_cache").fetchone()[0]
                conn.execute("DELETE FROM api_cache")
            else:
                n = 0
                for pfx in prefixes:
                    if pfx:
                        n += conn.execute("DELETE FROM api_cache WHERE key LIKE ?",
                                          (pfx + "%",)).rowcount or 0
            conn.commit()
            return n
        except Exception:
            return 0

    # ── Utilities ────────────────────────────────────────────────────────────
    def clear_images(self):
        conn = self._conn()
        conn.execute("DELETE FROM images")
        conn.execute("UPDATE movies SET images_cached = 0")
        conn.commit()

    def clear_all(self):
        conn = self._conn()
        conn.executescript("DELETE FROM movies; DELETE FROM images;")
        conn.commit()

    @property
    def cache_dir_path(self) -> Path:
        return self.cache_dir

    # ── Internal ─────────────────────────────────────────────────────────────
    def _row_to_dict(self, row: sqlite3.Row) -> dict:
        d = dict(row)
        json_cols = ("genres", "cast_json", "production_countries",
                     "spoken_languages", "keywords_json")
        for key in json_cols:
            try:
                d[key] = json.loads(d[key]) if d.get(key) else []
            except (json.JSONDecodeError, TypeError):
                d[key] = []
        d["cast"]     = d.pop("cast_json", [])
        d["keywords"] = d.pop("keywords_json", [])
        d["user_favorite"] = bool(d.get("user_favorite", 0))
        return d

    # ── TV Shows ─────────────────────────────────────────────────────────────
    def save_tv_show(self, data: dict):
        conn = self._conn()
        conn.execute("""
            INSERT OR REPLACE INTO tv_shows
            (show_key, source_name, show_name, tmdb_id, name, poster_path,
             backdrop_path, overview, vote_average, genres, first_air_date,
             number_of_seasons, cached_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
        """, (
            data["show_key"], data.get("source_name",""), data.get("show_name",""),
            data.get("tmdb_id",0), data.get("name",""), data.get("poster_path",""),
            data.get("backdrop_path",""), data.get("overview",""),
            data.get("vote_average",0.0), json.dumps(data.get("genres",[])),
            data.get("first_air_date",""), data.get("number_of_seasons",0),
            datetime.now().isoformat(),
        ))
        conn.commit()

    def get_tv_show(self, show_key: str) -> dict | None:
        row = self._conn().execute(
            "SELECT * FROM tv_shows WHERE show_key = ?", (show_key,)
        ).fetchone()
        if not row:
            return None
        d = dict(row)
        try:
            d["genres"] = json.loads(d.get("genres","[]"))
        except Exception:
            d["genres"] = []
        return d

    def get_all_tv_shows(self, include_missing: bool = False) -> list[dict]:
        conn = self._conn()
        rows = conn.execute(
            "SELECT * FROM tv_shows ORDER BY name COLLATE NOCASE"
        ).fetchall()
        live: set | None = None
        if not include_missing:
            # Séries « vivantes » = au moins un épisode dont le fichier existe encore.
            # Celles dont TOUS les fichiers ont disparu (disque mort) sont masquées.
            try:
                live = {
                    r[0] for r in conn.execute(
                        "SELECT show_key FROM episodes "
                        "WHERE COALESCE(missing,0)=0 AND file_path IS NOT NULL AND file_path!='' "
                        "GROUP BY show_key"
                    ).fetchall()
                }
            except Exception:
                live = None   # souci SQL → on n'exclut rien (sécurité)
        result = []
        for row in rows:
            d = dict(row)
            if live is not None and d.get("show_key") not in live:
                continue
            try:
                d["genres"] = json.loads(d.get("genres","[]"))
            except Exception:
                d["genres"] = []
            result.append(d)
        return result

    # ── Episodes ─────────────────────────────────────────────────────────────
    def previous_show_for_transfer(self, show_key, episodes):
        """Reuse the catalog match when an indexed series folder changes disks."""
        identities = {}
        conn = self._conn()
        for ep in episodes:
            relative = ep.get("smb_path") or ""
            if not os.path.dirname(relative):
                continue
            for key, tid, source in conn.execute(
                "SELECT e.show_key,s.tmdb_id,e.file_path FROM episodes e JOIN tv_shows s ON s.show_key=e.show_key "
                "WHERE e.smb_path=? COLLATE NOCASE AND e.season_number=? AND e.episode_number=? "
                "AND e.show_key!=? AND s.tmdb_id>0",
                (relative, ep["season_number"], ep["episode_number"], show_key)
            ):
                if os.path.normcase(source) == os.path.normcase(ep["file_path"]):
                    continue
                try:
                    os.stat(source)
                except (FileNotFoundError, NotADirectoryError):
                    identities[tid] = key
                except OSError:
                    pass
                if len(identities) > 1:
                    return None
        return self.get_tv_show(next(iter(identities.values()))) if identities else None

    def group_scanned_episodes(self, episodes):
        groups, resolved = {}, {}
        # Un dossier déjà indexé garde sa clé (anciennes clés « ::Dossier ») : sinon
        # ses nouveaux épisodes ouvraient une 2e fiche, souvent non reconnue.
        # Le sous-dossier passe avant le dossier : un dossier qui regroupe plusieurs
        # séries (« Il était une fois ») garde chacune sur sa fiche.
        def _dirs(share, relative):
            parts = (relative or "").replace("/", "\\").split("\\")[:-1]
            share = os.path.normcase(share or "")
            return [(share, "\\".join(parts).lower()), (share, parts[0].lower())] if parts else []

        folders: dict = {}
        for share, relative, key in self._conn().execute(
                "SELECT smb_share,smb_path,show_key FROM episodes WHERE smb_share!=''"):
            for folder in set(_dirs(share, relative)):
                folders.setdefault(folder, set()).add(key)
        for ep in episodes:
            key = ep["show_key"]
            if not mixed_library.is_mixed_file(ep["file_path"]):
                dirs = _dirs(ep.get("smb_share"), ep.get("smb_path"))
                known = next((folders[d] for d in dirs if len(folders.get(d, ())) == 1), None)
                if known:
                    key = ep["show_key"] = next(iter(known))
                    if len(folders.get(dirs[1], ())) > 1:  # dossier partagé : nom de SA fiche
                        sheet = self.get_tv_show(key) or {}
                        ep["show_name"], ep["year_guess"] = sheet.get("show_name") or ep["show_name"], 0
            else:
                if key not in resolved:
                    # Les anciens partages et les disques locaux peuvent avoir deux
                    # clés pour la même série. Un homonyme avec un autre ID est ambigu.
                    name, year = ep["show_name"], ep.get("year_guess") or 0
                    matches = self._conn().execute(
                        "SELECT show_key,tmdb_id FROM tv_shows WHERE tmdb_id>0 "
                        "AND (show_name=? COLLATE NOCASE OR name=? COLLATE NOCASE) "
                        "AND (?=0 OR substr(first_air_date,1,4)=?) "
                        "ORDER BY (show_key=? COLLATE NOCASE) DESC,(show_key LIKE '::%') DESC,show_key",
                        (name, name, year, str(year), key)).fetchall()
                    resolved[key] = matches[0][0] if len({r[1] for r in matches}) == 1 else key
                key = resolved[key]
                ep["show_key"] = key
            groups.setdefault(key, []).append(ep)
        return groups

    def store_scanned_episode(self, ep, force=False):
        if mixed_library.is_mixed_file(ep["file_path"]):
            self.save_episode(ep, discovery=True)
        elif force or not self.get_episode(ep["file_path"]):
            self.save_episode(ep)

    def save_episode(self, data: dict, *, discovery=False):
        conn = self._conn()
        # Corriger un ancien classement sans écraser progression, date d'ajout,
        # statut vu ou enrichissement lors des passages suivants du pilote.
        conflict = (""" ON CONFLICT(file_path) DO UPDATE SET show_key=excluded.show_key,
                    season_number=excluded.season_number, episode_number=excluded.episode_number,
                    missing=0, missing_since=NULL WHERE episodes.show_key IS NOT excluded.show_key
                    OR episodes.season_number IS NOT excluded.season_number
                    OR episodes.episode_number IS NOT excluded.episode_number OR episodes.missing=1"""
                    if discovery else "")
        conn.execute(f"""
            INSERT {"OR REPLACE" if not discovery else ""} INTO episodes
            (file_path, show_key, source_name, smb_share, smb_path, filename,
             season_number, episode_number, title, overview, still_path,
             air_date, runtime, vote_average, cached_at, added_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,
                    -- « REPLACE » réécrit toute la ligne : added_at est RECOPIÉ tel quel
                    -- pour un fichier déjà connu (même NULL, rempli plus tard en fond) ;
                    -- nouveau fichier = PREMIÈRE VUE : une autre copie ENCORE PRÉSENTE du
                    -- même épisode, sinon le même NOM DE FICHIER déjà vu (dossier de
                    -- série RENOMMÉ : « Yellowstone.iNTEGRALE… » → « Yellowstone » ne
                    -- refait plus passer 53 épisodes pour des nouveautés), sinon maintenant.
                    CASE WHEN EXISTS (SELECT 1 FROM episodes x WHERE x.file_path = ?)
                         THEN (SELECT x.added_at FROM episodes x WHERE x.file_path = ?)
                         ELSE COALESCE((SELECT MIN(y.added_at) FROM episodes y
                                        WHERE y.show_key = ? AND y.season_number = ?
                                          AND y.episode_number = ? AND y.added_at > 0
                                          AND COALESCE(y.missing,0) = 0),
                                       (SELECT MIN(z.added_at) FROM episodes z
                                        WHERE z.filename = ? COLLATE NOCASE AND z.filename != ''
                                          AND z.season_number = ? AND z.episode_number = ?
                                          AND z.added_at > 0),
                                       CAST(strftime('%s','now') AS INTEGER)) END)
        """ + conflict, (
            data["file_path"], data["show_key"], data.get("source_name",""),
            data.get("smb_share",""), data.get("smb_path",""), data.get("filename",""),
            data.get("season_number",1), data.get("episode_number",1),
            data.get("title",""), data.get("overview",""), data.get("still_path",""),
            data.get("air_date",""), data.get("runtime",0), data.get("vote_average",0.0),
            datetime.now().isoformat(),
            data["file_path"], data["file_path"],
            data["show_key"], data.get("season_number",1), data.get("episode_number",1),
            _specific_name(data.get("filename") or data["file_path"]),
            data.get("season_number",1), data.get("episode_number",1),
        ))
        conn.commit()

    def get_episode(self, file_path: str) -> dict | None:
        row = self._conn().execute(
            "SELECT * FROM episodes WHERE file_path = ?", (file_path,)
        ).fetchone()
        return dict(row) if row else None

    def get_episodes_for_show(self, show_key: str, season: int | None = None) -> list[dict]:
        if season is not None:
            rows = self._conn().execute(
                "SELECT * FROM episodes WHERE show_key=? AND season_number=? "
                "ORDER BY episode_number",
                (show_key, season),
            ).fetchall()
        else:
            rows = self._conn().execute(
                "SELECT * FROM episodes WHERE show_key=? ORDER BY season_number, episode_number",
                (show_key,),
            ).fetchall()
        return [dict(r) for r in rows]

    def get_seasons_for_show(self, show_key: str) -> list[int]:
        rows = self._conn().execute(
            "SELECT DISTINCT season_number FROM episodes WHERE show_key=? ORDER BY season_number",
            (show_key,),
        ).fetchall()
        return [r[0] for r in rows]

    def set_episode_status(self, file_path: str, *, watch_status: str | None = None,
                           watch_position: int | None = None):
        fields, values = [], []
        if watch_status is not None:
            fields.append("watch_status=?"); values.append(watch_status)
        if watch_position is not None:
            fields.append("watch_position=?"); values.append(watch_position)
        if not fields:
            return
        values.append(file_path)
        conn = self._conn()
        conn.execute(f"UPDATE episodes SET {','.join(fields)} WHERE file_path=?", values)
        conn.commit()

    @staticmethod
    def _is_placeholder_title(t: str) -> bool:
        """Titre générique TMDB d'un épisode pas encore nommé (« Épisode 6 », « Episode 6 »)."""
        import re as _re
        return bool(_re.match(r"^(épisode|episode)\s+\d+$", (t or "").strip(), _re.I))

    def update_episode_tmdb(self, file_path: str, title: str, overview: str,
                            still_path: str, air_date: str, runtime: int, vote_average: float):
        """Écriture NON DESTRUCTIVE : on ne remplace JAMAIS une vraie valeur déjà en base
        par un placeholder/vide. Sinon un ré-enrichissement qui retombe sur un blob TMDB
        gelé (« Épisode 6 », still vide) écraserait un titre/affiche déjà correct."""
        conn = self._conn()
        cur = conn.execute(
            "SELECT title, overview, still_path, air_date, runtime, vote_average "
            "FROM episodes WHERE file_path=?", (file_path,)).fetchone()
        old = dict(cur) if cur else {}

        def _better_title(new, old_v):
            new = (new or "").strip()
            old_v = (old_v or "").strip()
            if not new or self._is_placeholder_title(new):
                # nouveau vide/placeholder → on garde l'ancien s'il est meilleur
                return old_v if (old_v and not self._is_placeholder_title(old_v)) else new
            return new

        def _better(new, old_v):
            new = new if new not in (None, "", 0, 0.0) else None
            return new if new is not None else (old_v if old_v not in (None, "") else new)

        title = _better_title(title, old.get("title"))
        overview   = _better(overview,   old.get("overview")) or ""
        still_path = _better(still_path, old.get("still_path")) or ""
        air_date   = _better(air_date,   old.get("air_date")) or ""
        runtime    = _better(runtime,    old.get("runtime")) or 0
        vote_average = vote_average if vote_average else (old.get("vote_average") or 0.0)
        conn.execute("""
            UPDATE episodes SET title=?,overview=?,still_path=?,air_date=?,
            runtime=?,vote_average=? WHERE file_path=?
        """, (title, overview, still_path, air_date, runtime, vote_average, file_path))
        conn.commit()

    def get_incomplete_episodes(self, only_aired: bool = True) -> list[dict]:
        """Épisodes PRÉSENTS dont les métadonnées sont incomplètes : titre vide OU
        placeholder « Épisode N » OU affiche (still) vide OU synopsis vide. Sert au
        ré-enrichissement automatique. `only_aired` : on ignore les épisodes pas encore
        diffusés (air_date dans le futur) — normal qu'ils n'aient rien."""
        import datetime as _dt
        today = _dt.date.today().isoformat()
        rows = self._conn().execute(
            "SELECT file_path, show_key, season_number, episode_number, title, "
            "overview, still_path, air_date FROM episodes "
            "WHERE COALESCE(missing,0)=0").fetchall()
        out = []
        for r in rows:
            d = dict(r)
            t = (d.get("title") or "").strip()
            incomplete = (not t or self._is_placeholder_title(t)
                          or not (d.get("still_path") or "").strip()
                          or not (d.get("overview") or "").strip())
            if not incomplete:
                continue
            if only_aired:
                ad = (d.get("air_date") or "").strip()
                if ad and ad > today:      # pas encore diffusé → on n'attend rien
                    continue
            out.append(d)
        return out

    # ── Watch progress ────────────────────────────────────────────────────────
    def save_watch_progress(self, file_path: str, position: int, duration: int):
        conn = self._conn()
        # R01 : une durée inconnue (0, lecteur fermé / beacon) n'écrase JAMAIS une vraie
        # durée déjà connue — sinon le titre perdait sa barre et sa règle « terminé ».
        conn.execute("""
            INSERT INTO watch_progress (file_path, position_secs, duration_secs, updated_at)
            VALUES (?,?,?,?)
            ON CONFLICT(file_path) DO UPDATE SET
              position_secs=excluded.position_secs,
              duration_secs=CASE WHEN excluded.duration_secs>0 THEN excluded.duration_secs
                                 ELSE watch_progress.duration_secs END,
              updated_at=excluded.updated_at
        """, (file_path, position, duration, datetime.now().isoformat()))
        conn.commit()

    def get_watch_progress(self, file_path: str) -> dict:
        row = self._conn().execute(
            "SELECT position_secs, duration_secs FROM watch_progress WHERE file_path=?",
            (file_path,)
        ).fetchone()
        if row:
            return {"position": row[0], "duration": row[1]}
        # Fallback: check movies table watch_position (legacy)
        return {"position": 0, "duration": 0}
