"""
CinéVault — Multi-user account system.
Stored in cache/users.db (separate from movies.db).
"""
from __future__ import annotations

import hashlib, os, secrets, sqlite3, threading, time
from collections import Counter, defaultdict
from datetime import datetime as _dt
from functools import wraps
from pathlib import Path

_APP_DIR   = Path(__file__).resolve().parent.parent.parent
_DB_PATH   = _APP_DIR / "cache" / "users.db"
_TOKEN_TTL = 30 * 86400   # 30 jours
_TOKEN_SLIDE = 15 * 86400  # prolongé de 30 j dès qu'il reste moins de 15 j (glissant)
_OWNERSHIP_KEY = 'server_ownership_v1'
_LEGACY_ADMIN_USERNAMES = frozenset()  # Import ponctuel des anciens comptes.
_MEMBER_TABLES_WITHOUT_CASCADE = (
    'library_access',
    'cv_notification_state',
    'cv_calendar_follows',
    'music_saved_sessions',
    'offline_music_progress',
    'cv_video_list_members',
    'cv_video_plan_responses',
)

# Règle UNIQUE « terminé » (contrat C4) : un titre est terminé à 92 % de sa durée
# (server.py ajoute « OU position ≥ début du générique » quand segments.db le connaît).
# Terminé ⇒ marqué vu pour le compte, sorti de « Reprendre », « Lire » repart de 0.
# server.py IMPORTE cette constante : ne jamais la redéfinir ailleurs.
FINISHED_RATIO = 0.92


class ProgressBusy(RuntimeError):
    """Écriture temporairement occupée ; le lecteur doit conserver sa progression."""


class OwnerSetupRequired(ValueError):
    """Le premier administrateur doit être créé depuis la console locale."""


class OwnerSetupUnavailable(ValueError):
    """La création du premier administrateur est réservée à un serveur neuf."""


class MemberDeletionRefused(ValueError):
    """Le compte est administrateur ou ne correspond plus à la confirmation."""

class DuplicateMovieRequest(ValueError):
    def __init__(self, existing: dict):
        super().__init__("Déjà demandé")
        self.existing = existing


def _progress_transaction(method):
    """Lecture et écriture atomiques, avec attente bornée et rollback systématique."""
    @wraps(method)
    def guarded(self, *args, **kwargs):
        conn = self._conn()
        # Une opération précédente interrompue ne doit retenir ni verrou ni ancien
        # snapshot WAL dans ce thread réutilisé par le serveur HTTP.
        self.rollback_pending()
        timeout = int(conn.execute("PRAGMA busy_timeout").fetchone()[0])
        try:
            conn.execute("PRAGMA busy_timeout=500")
            with conn:
                # Prendre le tour d'écriture AVANT de lire l'ancienne position :
                # deux lecteurs ne créditent pas deux fois les mêmes secondes.
                conn.execute("BEGIN IMMEDIATE")
                return method(self, *args, **kwargs)
        except sqlite3.OperationalError as exc:
            if (getattr(exc, "sqlite_errorcode", 0) & 255) in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
                raise ProgressBusy("Sauvegarde temporairement occupée ; réessaie dans un instant.") from exc
            raise
        finally:
            conn.execute(f"PRAGMA busy_timeout={timeout}")
    return guarded


# Langues audio proposables par défaut (« orig » = première piste du fichier, souvent la VO).
AUDIO_LANGUAGES = ('fr', 'en', 'es', 'de', 'it', 'pt', 'ja', 'ko', 'orig')


class UserDB:
    def __init__(self, *, legacy_admin_usernames=_LEGACY_ADMIN_USERNAMES):
        _DB_PATH.parent.mkdir(parents=True, exist_ok=True)
        self._local = threading.local()
        self._init()
        self._migrate_server_ownership(legacy_admin_usernames)

    # ── Connection (one per thread) ───────────────────────────────────────────
    def _conn(self) -> sqlite3.Connection:
        if not getattr(self._local, "conn", None):
            c = sqlite3.connect(str(_DB_PATH), check_same_thread=False)
            c.row_factory = sqlite3.Row
            c.execute("PRAGMA journal_mode=WAL")
            c.execute("PRAGMA foreign_keys=ON")
            self._local.conn = c
        return self._local.conn

    def rollback_pending(self):
        """Libère une transaction abandonnée, sans ouvrir de nouvelle connexion."""
        conn = getattr(self._local, "conn", None)
        if conn is not None and conn.in_transaction:
            conn.rollback()

    def close_thread_connection(self):
        """Libère la connexion d'un thread de requête dédié."""
        conn = getattr(self._local, "conn", None)
        if conn is not None:
            conn.close()
            del self._local.conn

    # ── Schema ────────────────────────────────────────────────────────────────
    def _init(self):
        self._conn().executescript("""
            CREATE TABLE IF NOT EXISTS users (
                id            INTEGER PRIMARY KEY AUTOINCREMENT,
                username      TEXT    UNIQUE NOT NULL COLLATE NOCASE,
                display_name  TEXT    NOT NULL,
                password_hash TEXT    NOT NULL,
                avatar_color  TEXT    DEFAULT '#64c8ff',
                created_at    INTEGER DEFAULT (strftime('%s','now'))
            );
            CREATE TABLE IF NOT EXISTS server_administrators (
                user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS household_invitations (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                token_hash TEXT NOT NULL UNIQUE,
                email TEXT NOT NULL DEFAULT '',
                libraries TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                expires_at INTEGER NOT NULL,
                accepted_at INTEGER,
                accepted_by INTEGER REFERENCES users(id) ON DELETE SET NULL,
                revoked_at INTEGER
            );
            CREATE TABLE IF NOT EXISTS sessions (
                token      TEXT    PRIMARY KEY,
                user_id    INTEGER NOT NULL,
                expires_at INTEGER NOT NULL,
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            -- Droits par bibliothèque (voir library_access.py) : une ligne = une exception posée par l'admin.
            CREATE TABLE IF NOT EXISTS library_access (
                user_id    INTEGER NOT NULL,
                library    TEXT    NOT NULL,
                allowed    INTEGER NOT NULL,
                updated_at INTEGER DEFAULT (strftime('%s','now')),
                PRIMARY KEY (user_id, library)
            );
            CREATE TABLE IF NOT EXISTS user_progress (
                user_id    INTEGER NOT NULL,
                file_path  TEXT    NOT NULL,
                position   INTEGER DEFAULT 0,
                duration   INTEGER DEFAULT 0,
                updated_at INTEGER DEFAULT (strftime('%s','now')),
                PRIMARY KEY (user_id, file_path),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS watch_history (
                id             INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id        INTEGER NOT NULL,
                media_type     TEXT    NOT NULL,
                file_path      TEXT    NOT NULL,
                title          TEXT    DEFAULT '',
                year           INTEGER DEFAULT 0,
                tmdb_id        INTEGER DEFAULT 0,
                poster_path    TEXT    DEFAULT '',
                series_title   TEXT    DEFAULT '',
                season         INTEGER DEFAULT 0,
                episode        INTEGER DEFAULT 0,
                duration_total INTEGER DEFAULT 0,
                completed      INTEGER DEFAULT 0,
                watched_at     INTEGER DEFAULT (strftime('%s','now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS movie_requests (
                id          INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id     INTEGER NOT NULL,
                username    TEXT    DEFAULT '',
                tmdb_id     INTEGER DEFAULT 0,
                media_type  TEXT    DEFAULT 'movie',
                title       TEXT    NOT NULL,
                year        INTEGER DEFAULT 0,
                poster_path TEXT    DEFAULT '',
                overview    TEXT    DEFAULT '',
                status      TEXT    DEFAULT 'pending',
                watch_link  TEXT    DEFAULT '',
                admin_note  TEXT    DEFAULT '',
                season      INTEGER DEFAULT 0,
                episode     INTEGER DEFAULT 0,
                created_at  INTEGER DEFAULT (strftime('%s','now')),
                updated_at  INTEGER DEFAULT (strftime('%s','now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS idx_up_user  ON user_progress(user_id, updated_at);
            CREATE INDEX IF NOT EXISTS idx_wh_user  ON watch_history(user_id, watched_at);
            CREATE INDEX IF NOT EXISTS idx_wh_fp    ON watch_history(user_id, file_path);
            CREATE INDEX IF NOT EXISTS idx_sess_uid ON sessions(user_id);
            CREATE INDEX IF NOT EXISTS idx_req_user ON movie_requests(user_id, created_at);
            CREATE TABLE IF NOT EXISTS app_suggestions (
                id          INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id     INTEGER NOT NULL,
                username    TEXT    DEFAULT '',
                text        TEXT    NOT NULL,
                status      TEXT    DEFAULT 'new',
                admin_note  TEXT    DEFAULT '',
                created_at  INTEGER DEFAULT (strftime('%s','now')),
                updated_at  INTEGER DEFAULT (strftime('%s','now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS idx_sug_user ON app_suggestions(user_id, created_at);
            -- « Vu » PAR COMPTE (le crochet est propre à chaque utilisateur, pas global).
            CREATE TABLE IF NOT EXISTS user_watched (
                user_id     INTEGER NOT NULL,
                file_path   TEXT    NOT NULL,
                updated_at  INTEGER DEFAULT (strftime('%s','now')),
                PRIMARY KEY (user_id, file_path),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            -- « Ma liste » PAR COMPTE (contrat C6) : kind = 'movie' (key = file_path)
            -- ou 'show' (key = show_key). Remplace l'ancienne colonne GLOBALE
            -- movies.user_favorite, qui mélangeait les listes de toute la famille.
            CREATE TABLE IF NOT EXISTS user_favorites (
                user_id   INTEGER NOT NULL,
                kind      TEXT    NOT NULL,
                key       TEXT    NOT NULL,
                added_at  INTEGER DEFAULT (strftime('%s','now')),
                PRIMARY KEY (user_id, kind, key),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS idx_fav_user ON user_favorites(user_id, added_at);
            -- Préférences privées du compte : chaque clé est mise à jour séparément.
            CREATE TABLE IF NOT EXISTS user_preferences (
                user_id INTEGER NOT NULL,
                key TEXT NOT NULL,
                value TEXT NOT NULL,
                PRIMARY KEY (user_id, key),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            -- Temps RÉELLEMENT regardé, cumulé par jour (bilan / heures de profil).
            -- Alimenté par save_progress avec le delta de position entre deux
            -- sauvegardes : un seek, un retour en arrière ou une remise à 0 n'y
            -- retirent ni n'y ajoutent rien (avant : SUM(position) écrasable).
            CREATE TABLE IF NOT EXISTS user_watch_time (
                user_id    INTEGER NOT NULL,
                file_path  TEXT    NOT NULL,
                day        TEXT    NOT NULL,
                secs       INTEGER DEFAULT 0,
                PRIMARY KEY (user_id, file_path, day),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS idx_wt_user ON user_watch_time(user_id, day);
            -- Drapeaux de migrations UNIQUES (ne pas les déduire du contenu des tables :
            -- un premier favori d'un compte de test bloquerait sinon la reprise admin).
            CREATE TABLE IF NOT EXISTS app_meta (
                key    TEXT PRIMARY KEY,
                value  TEXT DEFAULT ''
            );
        """)
        # Origine d'une ligne d'historique : 'play' (vraie lecture ≥ 90 %) ou 'manual'
        # (crochet « Vu » posé à la main). Un marquage n'est pas un visionnage daté :
        # on l'exclut de la série de jours, du fil « récent » et du bilan par période.
        try:
            self._conn().execute("ALTER TABLE watch_history ADD COLUMN source TEXT DEFAULT 'play'")
        except Exception:
            pass
        try:
            self._backfill_watch_time_once()
        except Exception as e:
            print(f"[userdb] backfill temps regarde echoue : {e}", flush=True)
        # Add optional profile columns (idempotent)
        for col, defn in [
            ("bio",               "TEXT DEFAULT ''"),
            ("favorite_quote",    "TEXT DEFAULT ''"),
            ("quote_author",      "TEXT DEFAULT ''"),
            ("profile_backdrop",  "TEXT DEFAULT ''"),
            ("avatar_url",        "TEXT DEFAULT ''"),
            ("share_watching",    "INTEGER DEFAULT 1"),  # « Qui regarde quoi » (live)
        ]:
            try:
                self._conn().execute(f"ALTER TABLE users ADD COLUMN {col} {defn}")
            except Exception:
                pass
        # Colonnes saison/épisode pour les demandes (idempotent)
        # + contrat R1 (29/09) : titre ORIGINAL et titre anglais (bouton « Copier » :
        #   « The Strangers 2008 »), passage AUTOMATIQUE à « Ajoutée » (auto_status = 1
        #   autorisé ; 0 = l'admin a imposé un autre statut alors que le titre était déjà
        #   là, ou signalement « fichier cassé »), date de ce passage, drapeau « cassé ».
        for col, defn in [("season", "INTEGER DEFAULT 0"), ("episode", "INTEGER DEFAULT 0"),
                          ("original_title", "TEXT"), ("title_en", "TEXT"),
                          ("imdb_id", "TEXT"), ("metadata_checked_at", "INTEGER"),
                          ("auto_status", "INTEGER DEFAULT 1"), ("auto_added_at", "INTEGER"),
                          ("broken", "INTEGER DEFAULT 0")]:
            try:
                self._conn().execute(f"ALTER TABLE movie_requests ADD COLUMN {col} {defn}")
            except Exception:
                pass
        # Progression multi-appareils (R13) : identifiant de la LECTURE (session du
        # lecteur) qui a écrit la ligne en dernier → une session en pause ne peut plus
        # écraser celle qui lit ailleurs au même moment. '' = ancien client.
        try:
            self._conn().execute("ALTER TABLE user_progress ADD COLUMN session_id TEXT DEFAULT ''")
        except Exception:
            pass
        # « Retirer de Reprendre » PAR COMPTE (R09/vu-02). key = 'show:<show_key>' pour
        # une série (toutes ses cartes), 'file:<chemin en minuscules>' pour un film /
        # une vidéo YouTube. La carte revient d'elle-même dès qu'une lecture réelle (ou
        # un « vu ») est PLUS RÉCENTE que hidden_at : on ne touche pas à la progression.
        self._conn().execute("""
            CREATE TABLE IF NOT EXISTS user_resume_hidden (
                user_id    INTEGER NOT NULL,
                key        TEXT    NOT NULL,
                hidden_at  INTEGER NOT NULL,
                PRIMARY KEY (user_id, key),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )""")
        self._conn().commit()

    # ── Administration du serveur ────────────────────────────────────────────
    @staticmethod
    def _has_user_history(conn) -> bool:
        return bool(conn.execute(
            "SELECT EXISTS(SELECT 1 FROM users) OR EXISTS("
            "SELECT 1 FROM sqlite_sequence WHERE name='users' AND seq>0)"
        ).fetchone()[0])

    def _migrate_server_ownership(self, legacy_admin_usernames) -> None:
        with self._conn() as conn:
            conn.execute("BEGIN IMMEDIATE")
            if conn.execute("SELECT 1 FROM app_meta WHERE key=?", (_OWNERSHIP_KEY,)).fetchone():
                return
            names = {name.lower() for name in legacy_admin_usernames}
            for user in conn.execute("SELECT id,username FROM users"):
                if user['username'].lower() in names:
                    conn.execute("INSERT INTO server_administrators(user_id) VALUES(?)", (user['id'],))
            state = 'existing' if self._has_user_history(conn) else 'pending'
            conn.execute("INSERT INTO app_meta(key,value) VALUES(?,?)", (_OWNERSHIP_KEY, state))

    def owner_setup_required(self) -> bool:
        conn = self._conn()
        state = conn.execute("SELECT value FROM app_meta WHERE key=?", (_OWNERSHIP_KEY,)).fetchone()
        return bool(state and state['value'] == 'pending' and not self._has_user_history(conn))

    def is_administrator(self, user_id: int) -> bool:
        return type(user_id) is int and bool(self._conn().execute(
            "SELECT 1 FROM server_administrators WHERE user_id=?", (user_id,)
        ).fetchone())

    # ── Drapeaux de migration (app_meta) ──────────────────────────────────────
    def get_meta(self, key: str, default: str = "") -> str:
        try:
            r = self._conn().execute("SELECT value FROM app_meta WHERE key=?", (key,)).fetchone()
            return r["value"] if r and r["value"] is not None else default
        except Exception:
            return default

    def set_meta(self, key: str, value: str):
        conn = self._conn()
        conn.execute("INSERT INTO app_meta(key,value) VALUES(?,?) "
                     "ON CONFLICT(key) DO UPDATE SET value=excluded.value", (key, str(value)))
        conn.commit()

    def offline_server_id(self) -> str:
        identifier = self.get_meta('offline_server_id')
        if identifier:
            return identifier
        with self._conn() as conn:
            conn.execute('INSERT OR IGNORE INTO app_meta(key,value) VALUES(?,?)',
                         ('offline_server_id', secrets.token_hex(16)))
            return conn.execute('SELECT value FROM app_meta WHERE key=?', ('offline_server_id',)).fetchone()[0]

    @staticmethod
    def _day(ts: int) -> str:
        """Jour LOCAL 'AAAA-MM-JJ' d'un horodatage (même fuseau que le bilan)."""
        return _dt.fromtimestamp(int(ts)).strftime("%Y-%m-%d")

    def _backfill_watch_time_once(self):
        """UNE SEULE FOIS : initialise user_watch_time depuis l'existant, pour que le
        total d'heures ne s'effondre pas au déploiement. Durée complète de chaque
        visionnage TERMINÉ (historique 'play'), au jour du visionnage ; plus la
        position des titres entamés sans visionnage terminé, au jour de leur dernière
        sauvegarde. Les marquages manuels ne comptent pas (aucun temps regardé)."""
        if self.get_meta("watch_time_v1"):
            return
        conn = self._conn()
        acc: dict = defaultdict(int)
        done: set = set()
        for r in conn.execute(
                "SELECT user_id, file_path, duration_total, watched_at FROM watch_history "
                "WHERE completed=1 AND COALESCE(source,'play')='play'").fetchall():
            done.add((r["user_id"], r["file_path"]))
            secs = int(r["duration_total"] or 0)
            if secs > 0:
                acc[(r["user_id"], r["file_path"], self._day(r["watched_at"] or 0))] += secs
        for r in conn.execute(
                "SELECT user_id, file_path, position, updated_at FROM user_progress "
                "WHERE position>0").fetchall():
            if (r["user_id"], r["file_path"]) in done:
                continue
            acc[(r["user_id"], r["file_path"], self._day(r["updated_at"] or 0))] += int(r["position"] or 0)
        with conn:
            conn.executemany(
                "INSERT INTO user_watch_time(user_id,file_path,day,secs) VALUES(?,?,?,?) "
                "ON CONFLICT(user_id,file_path,day) DO UPDATE SET secs=secs+excluded.secs",
                [(u, fp, d, s) for (u, fp, d), s in acc.items()])
            conn.execute("INSERT OR REPLACE INTO app_meta(key,value) VALUES('watch_time_v1',?)",
                         (str(int(time.time())),))

    # ── Password helpers ──────────────────────────────────────────────────────
    @staticmethod
    def _hash_pw(pw: str) -> str:
        salt = os.urandom(16)
        dk   = hashlib.pbkdf2_hmac("sha256", pw.encode("utf-8"), salt, 260_000)
        return salt.hex() + ":" + dk.hex()

    @staticmethod
    def _verify_pw(pw: str, stored: str) -> bool:
        try:
            salt_hex, dk_hex = stored.split(":")
            salt = bytes.fromhex(salt_hex)
            dk   = hashlib.pbkdf2_hmac("sha256", pw.encode("utf-8"), salt, 260_000)
            return secrets.compare_digest(dk.hex(), dk_hex)
        except Exception:
            return False

    # ── User CRUD ─────────────────────────────────────────────────────────────
    @classmethod
    def _account_password_hash(cls, username: str, password: str) -> str:
        if len(password) < 4:
            raise ValueError("Le mot de passe doit faire au moins 4 caractères.")
        if not username.strip():
            raise ValueError("Le nom d'utilisateur ne peut pas être vide.")
        return cls._hash_pw(password)

    @staticmethod
    def _insert_user(conn, username, display_name, password_hash, avatar_color):
        try:
            cursor = conn.execute(
                "INSERT INTO users (username,display_name,password_hash,avatar_color) VALUES (?,?,?,?)",
                (username.strip(), (display_name or username).strip(), password_hash, avatar_color),
            )
        except sqlite3.IntegrityError:
            raise ValueError("Ce nom d'utilisateur est déjà pris.") from None
        return cursor.lastrowid

    def create_user(self, username: str, display_name: str, password: str,
                    avatar_color: str = "#64c8ff", *, library_access: dict[str, bool] | None = None,
                    require_initialized: bool = False, avatar_url: str = '') -> dict:
        if require_initialized and self.owner_setup_required():
            raise OwnerSetupRequired('Crée d’abord le compte administrateur dans Régie.')
        password_hash = self._account_password_hash(username, password)
        with self._conn() as conn:
            if require_initialized:
                conn.execute("BEGIN IMMEDIATE")
                if self.owner_setup_required():
                    raise OwnerSetupRequired('Crée d’abord le compte administrateur dans Régie.')
            user_id = self._insert_user(conn, username, display_name, password_hash, avatar_color)
            if avatar_url:
                conn.execute('UPDATE users SET avatar_url=? WHERE id=?', (avatar_url, user_id))
            if library_access:
                self._write_library_access(conn, user_id, library_access)
            user = self.get_user_by_id(user_id)
        return user  # type: ignore

    def create_first_owner(self, username: str, display_name: str, password: str, *,
                           avatar_url: str = '', avatar_color: str = '#64c8ff') -> dict:
        password_hash = self._account_password_hash(username, password)
        with self._conn() as conn:
            conn.execute("BEGIN IMMEDIATE")
            if not self.owner_setup_required():
                raise OwnerSetupUnavailable('La création du premier administrateur est réservée à un serveur neuf.')
            user_id = self._insert_user(conn, username, display_name, password_hash, avatar_color)
            if avatar_url:
                conn.execute('UPDATE users SET avatar_url=? WHERE id=?', (avatar_url, user_id))
            conn.execute("INSERT INTO server_administrators(user_id) VALUES(?)", (user_id,))
            conn.execute("UPDATE app_meta SET value='configured' WHERE key=?", (_OWNERSHIP_KEY,))
            user = self.get_user_by_id(user_id)
        return user  # type: ignore

    def delete_member(self, user_id: int, username: str) -> bool:
        with self._conn() as conn:
            conn.execute('BEGIN IMMEDIATE')
            target = conn.execute('SELECT username FROM users WHERE id=?', (user_id,)).fetchone()
            if target is None:
                return False
            if target['username'] != username:
                raise MemberDeletionRefused('L’identifiant ne correspond plus à ce compte.')
            if self.is_administrator(user_id):
                raise MemberDeletionRefused('Un administrateur ne peut pas être supprimé.')

            # Les tables facultatives existent seulement si leur fonctionnalité a été utilisée.
            # Les listes et soirées partagées restent disponibles à leurs autres participants.
            existing = {r['name'] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            for table in _MEMBER_TABLES_WITHOUT_CASCADE:
                if table in existing:
                    conn.execute(f'DELETE FROM {table} WHERE user_id=?', (user_id,))
            # Les sessions et les données liées au compte par clé étrangère suivent en cascade.
            conn.execute('DELETE FROM users WHERE id=?', (user_id,))
        return True

    def get_user_by_id(self, uid: int) -> dict | None:
        r = self._conn().execute(
            "SELECT id,username,display_name,avatar_color,avatar_url,created_at,bio,favorite_quote,quote_author,profile_backdrop FROM users WHERE id=?", (uid,)
        ).fetchone()
        return dict(r) if r else None

    def get_user_by_username(self, username: str) -> dict | None:
        r = self._conn().execute(
            "SELECT id,username,display_name,avatar_color,avatar_url,created_at,bio,favorite_quote,quote_author,profile_backdrop FROM users WHERE username=?",
            (username,)
        ).fetchone()
        return dict(r) if r else None

    # ── Accès aux bibliothèques ───────────────────────────────────────────────
    def library_overrides(self, user_id: int) -> dict:
        rows = self._conn().execute(
            "SELECT library, allowed FROM library_access WHERE user_id=?", (user_id,)).fetchall()
        return {r["library"]: int(r["allowed"]) for r in rows}

    def all_library_overrides(self) -> dict:
        out: dict = {}
        for r in self._conn().execute("SELECT user_id, library, allowed FROM library_access").fetchall():
            out.setdefault(r["user_id"], {})[r["library"]] = int(r["allowed"])
        return out

    def set_library_access(self, user_id: int, library: str, allowed: bool) -> None:
        self.set_library_accesses(user_id, {library: allowed})

    def set_library_accesses(self, user_id: int, grants: dict[str, bool]) -> bool:
        with self._conn() as conn:
            conn.execute('BEGIN IMMEDIATE')
            if not conn.execute('SELECT 1 FROM users WHERE id=?', (user_id,)).fetchone():
                return False
            self._write_library_access(conn, user_id, grants)
        return True

    @staticmethod
    def _write_library_access(conn, user_id, grants):
        conn.executemany(
            "INSERT INTO library_access(user_id, library, allowed, updated_at) VALUES(?,?,?,strftime('%s','now')) "
            "ON CONFLICT(user_id, library) DO UPDATE SET allowed=excluded.allowed, updated_at=excluded.updated_at",
            [(int(user_id), str(library), int(bool(allowed))) for library, allowed in grants.items()],
        )

    def list_users(self) -> list[dict]:
        rows = self._conn().execute(
            "SELECT id,username,display_name,avatar_color,avatar_url,created_at,bio FROM users ORDER BY display_name"
        ).fetchall()
        return [dict(r) for r in rows]

    def get_preferences(self, user_id: int) -> dict:
        rows = self._conn().execute(
            "SELECT key,value FROM user_preferences WHERE user_id=? "
            "AND key IN ('music_pip_theme','music_pip_color_mode','music_lyrics_motion',"
            "'music_animations_enabled','music_lyrics_word_effects','playback_audio_language')",
            (user_id,),
        ).fetchall()
        stored = {row[0]: row[1] for row in rows}
        theme = stored.get("music_pip_theme", "clear")
        mode = stored.get("music_pip_color_mode", "dark")
        motion = stored.get("music_lyrics_motion", "full")
        return {"music_pip_theme": theme if theme in {"immersive", "clear", "vinyl"} else "clear",
                "music_pip_color_mode": mode if mode in {"dark", "light"} else "dark",
                "music_lyrics_motion": motion if motion in {"full", "auto", "reduced"} else "full",
                "music_animations_enabled": stored.get("music_animations_enabled") != "false",
                "music_lyrics_word_effects": stored.get("music_lyrics_word_effects") != "false",
                # Langue de l'audio quand le film / l'épisode en propose plusieurs (« orig » = 1re piste du fichier)
                "playback_audio_language": stored.get('playback_audio_language') if stored.get('playback_audio_language') in AUDIO_LANGUAGES else 'fr'}

    def set_preferences(self, user_id: int, values: dict) -> dict:
        allowed = {"music_pip_theme": {"immersive", "clear", "vinyl"},
                   "music_pip_color_mode": {"dark", "light"},
                   "music_lyrics_motion": {"full", "auto", "reduced"},
                   "music_animations_enabled": None,
                   "music_lyrics_word_effects": None,
                   "playback_audio_language": set(AUDIO_LANGUAGES)}
        if not isinstance(values, dict) or not values or not set(values).issubset(allowed):
            raise ValueError("Préférence inconnue.")
        for key, value in values.items():
            if allowed[key] is None:
                if type(value) is not bool:
                    raise ValueError("La préférence musicale doit être un booléen.")
            elif not isinstance(value, str) or value not in allowed[key]:
                raise ValueError("Préférence d’apparence musicale inconnue.")
        conn = self._conn()
        with conn:
            conn.executemany(
                "INSERT INTO user_preferences(user_id,key,value) VALUES(?,?,?) "
                "ON CONFLICT(user_id,key) DO UPDATE SET value=excluded.value",
                [(user_id, key, ("true" if value else "false") if type(value) is bool else value)
                 for key, value in values.items()],
            )
        return self.get_preferences(user_id)

    def update_profile(self, user_id: int, display_name: str = "",
                       bio: str = "", favorite_quote: str = "",
                       quote_author: str = "", avatar_color: str = "",
                       profile_backdrop: str = "", avatar_url: str = ""):
        fields = []
        vals   = []
        if display_name:        fields.append("display_name=?");      vals.append(display_name[:60])
        if bio is not None:     fields.append("bio=?");               vals.append(bio[:80])
        if favorite_quote is not None: fields.append("favorite_quote=?"); vals.append(favorite_quote[:150])
        if quote_author is not None:   fields.append("quote_author=?");   vals.append(quote_author[:60])
        if avatar_color:        fields.append("avatar_color=?");      vals.append(avatar_color)
        if profile_backdrop is not None: fields.append("profile_backdrop=?"); vals.append(profile_backdrop)
        if avatar_url:          fields.append("avatar_url=?");        vals.append(avatar_url)
        if not fields:
            return
        vals.append(user_id)
        self._conn().execute(f"UPDATE users SET {', '.join(fields)} WHERE id=?", vals)
        self._conn().commit()

    # ── « Qui regarde quoi » (partage d'activité, opt-out) ──────────────────────
    def set_share_watching(self, user_id: int, enabled: bool):
        self._conn().execute("UPDATE users SET share_watching=? WHERE id=?", (1 if enabled else 0, user_id))
        self._conn().commit()

    def get_share_watching(self, user_id: int) -> bool:
        try:
            row = self._conn().execute("SELECT share_watching FROM users WHERE id=?", (user_id,)).fetchone()
            return bool(row[0]) if row and row[0] is not None else True
        except Exception:
            return True

    # ── Sessions ──────────────────────────────────────────────────────────────
    def login(self, username: str, password: str) -> str | None:
        r = self._conn().execute(
            "SELECT id,password_hash FROM users WHERE username=?", (username.strip(),)
        ).fetchone()
        if not r or not self._verify_pw(password, r["password_hash"]):
            return None
        return self._create_token(r["id"])

    def _create_token(self, uid: int) -> str | None:
        token = secrets.token_urlsafe(32)
        with self._conn() as conn:
            created = conn.execute(
                "INSERT INTO sessions (token,user_id,expires_at) SELECT ?,id,? FROM users WHERE id=?",
                (token, int(time.time()) + _TOKEN_TTL, uid),
            ).rowcount
        return token if created else None

    def validate_token(self, token: str) -> dict | None:
        """Utilisateur du jeton, None s'il est inconnu ou expiré.
        Expiration GLISSANTE (R14) : un jeton UTILISÉ alors qu'il lui reste moins de
        _TOKEN_SLIDE s est prolongé de _TOKEN_TTL — une app utilisée régulièrement ne
        se déconnecte plus au bout de 30 jours ; un jeton abandonné expire toujours.
        (Une écriture au plus tous les ~15 jours par jeton : coût négligeable.)"""
        if not token:
            return None
        now = int(time.time())
        conn = self._conn()
        r = conn.execute(
            "SELECT user_id, expires_at FROM sessions WHERE token=? AND expires_at>?",
            (token, now),
        ).fetchone()
        if not r:
            return None
        if int(r["expires_at"] or 0) - now < _TOKEN_SLIDE:
            try:
                with conn:
                    conn.execute("UPDATE sessions SET expires_at=? WHERE token=?",
                                 (now + _TOKEN_TTL, token))
            except sqlite3.Error:
                pass                     # base occupée : on prolongera au prochain appel
        return self.get_user_by_id(r["user_id"])

    def purge_expired_sessions(self) -> int:
        """Supprime les sessions expirées (appelé au démarrage). Renvoie leur nombre."""
        try:
            conn = self._conn()
            with conn:
                n = conn.execute("DELETE FROM sessions WHERE expires_at<=?",
                                 (int(time.time()),)).rowcount
            return int(n or 0)
        except sqlite3.Error:
            return 0

    def logout(self, token: str):
        self._conn().execute("DELETE FROM sessions WHERE token=?", (token,))
        self._conn().commit()

    # ── Progress (user-scoped) ────────────────────────────────────────────────
    @_progress_transaction
    def save_progress(self, user_id: int, file_path: str, position: int, duration: int,
                      title: str = "", year: int = 0, tmdb_id: int = 0,
                      poster_path: str = "", media_type: str = "movie",
                      series_title: str = "", season: int = 0, episode: int = 0,
                      finished: bool | None = None, client_ts=None,
                      session_id: str | None = None, playing: bool | None = None) -> dict:
        """Enregistre la position d'un titre pour CE compte. Renvoie
        {applied, finished, reason?, position, duration, updated_at}.

        Garde-fous (l'écriture est IGNORÉE, applied=False, la ligne existante reste) :
        - durée inconnue (≤ 0) : on garde l'ancienne durée ; et si la position RECULE de
          plus de 30 s par rapport à une ligne connue, c'est un envoi fantôme (lecteur
          fermé, beacon d'onglet) → ignoré (R01) ;
        - client_ts (epoch s ou ms, APK hors-ligne) antérieur à la dernière écriture :
          position périmée → ignorée (R13) ;
        - playing=False alors que la dernière écriture vient d'une AUTRE session de
          lecture (quel que soit son âge ; < 30 s si elle n'avait pas de session_id) :
          session périmée, un onglet resté en pause n'écrase pas la position plus
          récente d'un autre appareil (R13, reason 'other_session_active' si l'autre lit
          encore, 'stale_session' sinon). Une écriture « terminé » passe toujours.
        finished (calculé par server.py : 92 % OU générique) ⇒ « vu » pour ce compte
        (user_watched, MÊME horodatage que la progression) + historique (C4)."""
        now  = int(time.time())
        conn = self._conn()
        try:
            position = max(0, int(float(position or 0)))
        except (TypeError, ValueError):
            position = 0
        try:
            duration = max(0, int(float(duration or 0)))
        except (TypeError, ValueError):
            duration = 0
        if duration > 0 and position > duration:
            position = duration
        if finished is None:
            finished = duration > 0 and position >= duration * FINISHED_RATIO
        finished = bool(finished)
        old = conn.execute(
            "SELECT position, duration, updated_at, COALESCE(session_id,'') AS session_id "
            "FROM user_progress WHERE user_id=? AND file_path=?",
            (user_id, file_path)).fetchone()

        def _refused(reason: str) -> dict:
            return {"applied": False, "reason": reason,
                    "position": int(old["position"] or 0) if old else 0,
                    "duration": int(old["duration"] or 0) if old else 0,
                    "updated_at": int(old["updated_at"] or 0) if old else 0,
                    "finished": bool(old and old["duration"] and
                                     (old["position"] or 0) >= old["duration"] * FINISHED_RATIO)}

        if old is not None:
            old_pos, old_dur = int(old["position"] or 0), int(old["duration"] or 0)
            old_ts = int(old["updated_at"] or 0)
            # 1) Durée inconnue : jamais de 0 enregistré par-dessus une vraie durée.
            if duration <= 0:
                if old_dur > 60 and position < old_pos - 30:
                    return _refused("no_duration_regress")
                duration = old_dur
            # 2) Position datée par le client (synchro hors-ligne) plus vieille que la
            #    dernière écriture → périmée. Tolérance 60 s : l'horodatage vient de
            #    l'HORLOGE DE L'APPAREIL (box TV / téléphone décalés de quelques dizaines
            #    de secondes) ; un vrai cas périmé (autre appareil) a des minutes d'écart.
            cts = 0
            try:
                cts = float(client_ts or 0)
                if cts > 1e11:                      # millisecondes → secondes
                    cts /= 1000.0
            except (TypeError, ValueError):
                cts = 0
            if cts > 0 and old_ts > cts + 60 and abs(position - old_pos) > 2:
                return _refused("stale")
            # 3) Session PÉRIMÉE : la dernière écriture vient d'une AUTRE session de
            #    lecture et celle-ci est en pause. Si elle avait relu depuis, c'est
            #    elle qui aurait écrit en dernier ; sa position date donc d'AVANT la
            #    lecture sur l'autre appareil (onglet resté en pause qui se ferme une
            #    heure plus tard, beacon de sortie…) → elle n'écrase pas la position
            #    plus récente. Pas de fenêtre de temps : c'est exactement le cas « des
            #    heures après ». Une écriture « terminé » ou EN LECTURE passe toujours.
            #    (Dernier écrivain SANS session_id = ancien client : on ne sait pas
            #    s'il lit encore → seulement s'il a écrit il y a moins de 30 s.)
            other = (old["session_id"] != session_id if old["session_id"]
                     else now - old_ts < 30)
            if (playing is False and session_id and not finished and other
                    and abs(position - old_pos) > 2):
                return _refused("other_session_active" if now - old_ts < 30
                                else "stale_session")
        # Temps regardé (bilan) : AVANT l'UPSERT, qui écrase l'ancienne position.
        try:
            self._accumulate_watch_time(conn, user_id, file_path, position, now)
        except sqlite3.Error:
            # Ne jamais continuer dans une transaction SQLite ayant échoué : le
            # décorateur annule aussi les compteurs déjà écrits.
            raise
        except Exception:
            pass
        conn.execute("""
            INSERT INTO user_progress (user_id,file_path,position,duration,updated_at,session_id)
            VALUES (?,?,?,?,?,?)
            ON CONFLICT(user_id,file_path) DO UPDATE SET
              position=excluded.position,
              duration=CASE WHEN excluded.duration>0 THEN excluded.duration
                            ELSE user_progress.duration END,
              updated_at=excluded.updated_at,
              session_id=excluded.session_id
        """, (user_id, file_path, position, duration, now, (session_id or "")[:64]))
        if finished:
            # « Vu » pour CE compte, horodaté comme la progression : get_in_progress
            # exclut ainsi le titre (vu ≥ progression) et « Épisode suivant » avance.
            conn.execute(
                "INSERT INTO user_watched(user_id,file_path,updated_at) VALUES(?,?,?) "
                "ON CONFLICT(user_id,file_path) DO UPDATE SET updated_at=excluded.updated_at",
                (user_id, file_path, now))
            # Historique : une ligne « terminé » par visionnage (au plus toutes les 12 h ;
            # pas pour les vidéos de moins d'une minute).
            last = conn.execute("""
                SELECT watched_at FROM watch_history
                WHERE user_id=? AND file_path=? AND completed=1
                ORDER BY watched_at DESC LIMIT 1
            """, (user_id, file_path)).fetchone()
            if duration > 60 and (not last or (now - last["watched_at"]) > 43200):
                conn.execute("""
                    INSERT INTO watch_history
                    (user_id,media_type,file_path,title,year,tmdb_id,poster_path,
                     series_title,season,episode,duration_total,completed,watched_at)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,1,?)
                """, (user_id, media_type, file_path, title, year, tmdb_id,
                      poster_path, series_title, season, episode, duration, now))
        return {"applied": True, "finished": finished, "position": position,
                "duration": duration, "updated_at": now}

    # Écart maximal crédité entre deux sauvegardes : les lecteurs sauvegardent toutes
    # les 5 s (web) / 8 s (APK) ; au-delà de 3 min d'avance d'un coup, c'est un seek.
    _WT_MAX_STEP = 180

    def _accumulate_watch_time(self, conn, user_id: int, file_path: str,
                               position, now: int):
        """Ajoute au jour courant le temps RÉELLEMENT regardé depuis la dernière
        sauvegarde : delta de position, crédité seulement si 0 < delta ≤ temps écoulé
        + 15 s (tolérance de latence) et ≤ _WT_MAX_STEP. Ignore donc les sauts en
        avant, les reculs, les remises à 0 (fin web, « Recommencer ») et les onglets
        périmés qui renvoient une vieille position."""
        try:
            pos = int(float(position or 0))
        except (TypeError, ValueError):
            return
        if pos <= 0:
            return
        old = conn.execute(
            "SELECT position, updated_at FROM user_progress WHERE user_id=? AND file_path=?",
            (user_id, file_path)).fetchone()
        if old is None:
            # Première sauvegarde du titre : les quelques secondes déjà lues.
            credit = pos if pos <= 20 else 0
        else:
            delta   = pos - int(old["position"] or 0)
            elapsed = now - int(old["updated_at"] or 0)
            credit  = delta if (0 < delta <= elapsed + 15 and delta <= self._WT_MAX_STEP) else 0
        if credit <= 0:
            return
        conn.execute(
            "INSERT INTO user_watch_time(user_id,file_path,day,secs) VALUES(?,?,?,?) "
            "ON CONFLICT(user_id,file_path,day) DO UPDATE SET secs=secs+excluded.secs",
            (user_id, file_path, self._day(now), int(credit)))

    def watch_time_secs(self, user_id: int, since_ts: int | None = None) -> int:
        """Secondes réellement regardées (toutes périodes, ou depuis since_ts)."""
        if since_ts is None:
            r = self._conn().execute(
                "SELECT COALESCE(SUM(secs),0) FROM user_watch_time WHERE user_id=?",
                (user_id,)).fetchone()
        else:
            r = self._conn().execute(
                "SELECT COALESCE(SUM(secs),0) FROM user_watch_time WHERE user_id=? AND day>=?",
                (user_id, self._day(since_ts))).fetchone()
        return int(r[0] or 0) if r else 0

    def reset_progress(self, user_id: int, file_path: str):
        """Remet la progression à 0 SANS toucher l'historique (le film reste « vu »).
        → « Recommencer depuis le début » : plus de mauvaise reprise."""
        conn = self._conn()
        conn.execute(
            "UPDATE user_progress SET position=0, updated_at=? WHERE user_id=? AND file_path=?",
            (int(time.time()), user_id, file_path))
        conn.commit()

    def get_progress(self, user_id: int, file_path: str) -> dict:
        """{position, duration, updated_at} (updated_at epoch s, 0 si aucune ligne)."""
        r = self._conn().execute(
            "SELECT position,duration,updated_at FROM user_progress WHERE user_id=? AND file_path=?",
            (user_id, file_path)
        ).fetchone()
        return dict(r) if r else {"position": 0, "duration": 0, "updated_at": 0}

    def progress_rows(self, user_id: int) -> list[dict]:
        """TOUTES les progressions du compte (quelques centaines de lignes) — base du
        calcul « Reprendre » / « Épisode suivant » (plus de fenêtres LIMIT 40 qui
        faisaient disparaître des séries après une saison cochée d'un coup)."""
        try:
            return [dict(r) for r in self._conn().execute(
                "SELECT file_path, position, duration, updated_at FROM user_progress "
                "WHERE user_id=?", (user_id,)).fetchall()]
        except Exception:
            return []

    # ── « Retirer de Reprendre » (masquage par compte, R09 / vu-02) ─────────────
    def hide_resume(self, user_id: int, key: str, hidden_at: int | None = None):
        if not key:
            return
        conn = self._conn()
        conn.execute(
            "INSERT INTO user_resume_hidden(user_id,key,hidden_at) VALUES(?,?,?) "
            "ON CONFLICT(user_id,key) DO UPDATE SET hidden_at=excluded.hidden_at",
            (user_id, key[:1024], int(hidden_at or time.time())))
        conn.commit()

    def resume_hidden(self, user_id: int) -> dict:
        """{key: hidden_at} des cartes retirées de « Reprendre » par ce compte."""
        try:
            return {r["key"]: int(r["hidden_at"] or 0) for r in self._conn().execute(
                "SELECT key, hidden_at FROM user_resume_hidden WHERE user_id=?",
                (user_id,)).fetchall()}
        except Exception:
            return {}

    def unhide_resume(self, user_id: int, keys):
        """Purge des masquages devenus caducs (une lecture plus récente a eu lieu)."""
        keys = [k for k in (keys or []) if k]
        if not keys:
            return
        conn = self._conn()
        conn.executemany("DELETE FROM user_resume_hidden WHERE user_id=? AND key=?",
                         [(user_id, k) for k in keys])
        conn.commit()

    def get_progress_batch(self, user_id: int, paths) -> dict:
        """Progressions de MANY chemins en UNE requête (plus de plafond à 500 ni d'un
        SELECT par chemin) : la table ne compte que quelques centaines de lignes par
        compte, on la lit entière et on filtre en Python. paths=None → toutes."""
        wanted = None if paths is None else {p for p in paths if isinstance(p, str) and p}
        result = {}
        for r in self._conn().execute(
                "SELECT file_path,position,duration,updated_at FROM user_progress "
                "WHERE user_id=? AND duration>10", (user_id,)).fetchall():
            if wanted is None or r["file_path"] in wanted:
                result[r["file_path"]] = {"position": r["position"], "duration": r["duration"],
                                          "updated_at": int(r["updated_at"] or 0)}
        return result

    # ── « Vu » PAR COMPTE (crochet propre à chaque utilisateur) ─────────────────
    def set_watched(self, user_id: int, file_path: str, watched: bool):
        """Marque (watched=True) ou dé-marque (False) un film/épisode VU pour CE compte."""
        conn = self._conn()
        if watched:
            conn.execute(
                "INSERT OR REPLACE INTO user_watched(user_id, file_path, updated_at) VALUES(?,?,?)",
                (user_id, file_path, int(time.time())))
        else:
            conn.execute("DELETE FROM user_watched WHERE user_id=? AND file_path=?",
                         (user_id, file_path))
            # « Non vu » : une progression restée « terminée » (≥ 92 %) le ferait
            # compter comme fini partout (Reprendre, épisode suivant) → on la remet à 0.
            conn.execute(
                "UPDATE user_progress SET position=0 WHERE user_id=? AND file_path=? "
                "AND duration>0 AND CAST(position AS REAL)/duration >= ?",
                (user_id, file_path, FINISHED_RATIO))
        conn.commit()

    def set_watched_many(self, user_id: int, paths, watched: bool,
                         meta: dict | None = None) -> int:
        """Marquage « vu » / « non vu » EN LOT, dans UNE transaction (une saison ou une
        série entière = une requête, un commit). Pour watched=True, updated_at croît
        dans l'ordre reçu (saison/épisode) → « dernier vu » reste ordonné.

        meta = {file_path: {media_type,title,year,tmdb_id,poster_path,series_title,
        season,episode,duration_total}} : chaque marquage MANUEL écrit aussi une ligne
        watch_history source='manual' (si aucun visionnage terminé n'existe déjà), pour
        que « Mon activité », les compteurs du profil et les recos voient le « vu ».
        Au dé-marquage, seules ces lignes 'manual' sont retirées : un vrai visionnage
        reste de l'historique. Renvoie le nombre de chemins traités."""
        paths = [p for p in dict.fromkeys(paths or []) if isinstance(p, str) and p]
        if not paths:
            return 0
        now  = int(time.time())
        conn = self._conn()
        with conn:
            if watched:
                base = now - len(paths) + 1          # jamais dans le futur
                conn.executemany(
                    "INSERT INTO user_watched(user_id,file_path,updated_at) VALUES(?,?,?) "
                    "ON CONFLICT(user_id,file_path) DO UPDATE SET updated_at=excluded.updated_at",
                    [(user_id, p, base + i) for i, p in enumerate(paths)])
                # Le lot est daté dans le PASSÉ (base = now - n) : un épisode entamé il
                # y a quelques secondes aurait un « vu » plus ancien que sa progression
                # et resterait dans « Reprendre » (règle vu ≥ progression). Un marquage
                # explicite couvre toujours la progression existante : on le remonte à
                # sa date (≤ now ; à date égale, l'ancre C5 départage par S/E).
                conn.executemany(
                    "UPDATE user_watched SET updated_at = MAX(updated_at, COALESCE(("
                    "  SELECT p.updated_at FROM user_progress p"
                    "  WHERE p.user_id=user_watched.user_id AND p.file_path=user_watched.file_path"
                    "), 0)) WHERE user_id=? AND file_path=?",
                    [(user_id, p) for p in paths])
                if meta:
                    have = set()
                    for i in range(0, len(paths), 500):
                        chunk = paths[i:i + 500]
                        q = ",".join("?" * len(chunk))
                        have.update(r[0] for r in conn.execute(
                            f"SELECT DISTINCT file_path FROM watch_history WHERE user_id=? "
                            f"AND completed=1 AND file_path IN ({q})", (user_id, *chunk)))
                    # Déjà dans l'historique sous une AUTRE copie (même film, même
                    # épisode d'un dossier jumeau) : pas de 2e ligne, sinon le film
                    # compterait « vu 2 fois » (contrat H1, `times`).
                    seen_ids = set()
                    for r in conn.execute(
                            "SELECT media_type, tmdb_id, title, series_title, season, episode "
                            "FROM watch_history WHERE user_id=? AND completed=1", (user_id,)):
                        seen_ids.add(self._hist_ident(r["media_type"], r["tmdb_id"], r["title"],
                                                      r["series_title"], r["season"], r["episode"]))
                    seen_ids.discard(None)
                    rows = []
                    for i, p in enumerate(paths):
                        m = meta.get(p)
                        if not m or p in have:
                            continue
                        ident = self._hist_ident(m.get("media_type") or "movie", m.get("tmdb_id"),
                                                 m.get("title"), m.get("series_title"),
                                                 m.get("season"), m.get("episode"))
                        if ident is not None:
                            if ident in seen_ids:
                                continue
                            seen_ids.add(ident)
                        rows.append((user_id, m.get("media_type") or "movie", p,
                                     m.get("title") or "", int(m.get("year") or 0),
                                     int(m.get("tmdb_id") or 0), m.get("poster_path") or "",
                                     m.get("series_title") or "", int(m.get("season") or 0),
                                     int(m.get("episode") or 0), int(m.get("duration_total") or 0),
                                     base + i))
                    if rows:
                        conn.executemany("""
                            INSERT INTO watch_history
                            (user_id,media_type,file_path,title,year,tmdb_id,poster_path,
                             series_title,season,episode,duration_total,completed,watched_at,source)
                            VALUES (?,?,?,?,?,?,?,?,?,?,?,1,?,'manual')
                        """, rows)
            else:
                conn.executemany("DELETE FROM user_watched WHERE user_id=? AND file_path=?",
                                 [(user_id, p) for p in paths])
                conn.executemany("DELETE FROM watch_history WHERE user_id=? AND file_path=? "
                                 "AND source='manual'", [(user_id, p) for p in paths])
                # Même règle que set_watched(False) : une progression restée « terminée »
                # le ferait encore compter comme fini partout → remise à 0.
                conn.executemany(
                    "UPDATE user_progress SET position=0 WHERE user_id=? AND file_path=? "
                    "AND duration>0 AND CAST(position AS REAL)/duration >= ?",
                    [(user_id, p, FINISHED_RATIO) for p in paths])
        return len(paths)

    def watched_paths(self, user_id: int) -> set:
        """Tous les file_path VUS par ce compte — pour annoter les listes films/séries."""
        try:
            return {r["file_path"] for r in self._conn().execute(
                "SELECT file_path FROM user_watched WHERE user_id=?", (user_id,)).fetchall()}
        except Exception:
            return set()

    def watched_times(self, user_id: int) -> dict:
        """{file_path: updated_at} des « vus » de ce compte (date du marquage)."""
        try:
            return {r["file_path"]: int(r["updated_at"] or 0) for r in self._conn().execute(
                "SELECT file_path, updated_at FROM user_watched WHERE user_id=?",
                (user_id,)).fetchall()}
        except Exception:
            return {}

    def watched_at(self, user_id: int, file_path: str) -> int | None:
        """Horodatage du « vu » de ce fichier pour ce compte, None s'il n'est pas vu."""
        try:
            r = self._conn().execute(
                "SELECT updated_at FROM user_watched WHERE user_id=? AND file_path=?",
                (user_id, file_path)).fetchone()
            return int(r["updated_at"] or 0) if r else None
        except Exception:
            return None

    def is_watched(self, user_id: int, file_path: str) -> bool:
        try:
            return bool(self._conn().execute(
                "SELECT 1 FROM user_watched WHERE user_id=? AND file_path=?",
                (user_id, file_path)).fetchone())
        except Exception:
            return False

    # ── « Ma liste » PAR COMPTE (contrat C6) ─────────────────────────────────
    def set_favorite(self, user_id: int, kind: str, key: str, favorite: bool,
                     also_remove=()) -> None:
        """Ajoute / retire un favori. also_remove = autres clés du MÊME titre (autres
        copies d'un film, dossiers jumeaux d'une série) à retirer aussi : sinon un
        favori posé sur une ancienne copie resterait impossible à enlever."""
        if kind not in ("movie", "show", "live_channel") or not key:
            return
        conn = self._conn()
        with conn:
            if favorite:
                conn.execute(
                    "INSERT OR IGNORE INTO user_favorites(user_id,kind,key,added_at) VALUES(?,?,?,?)",
                    (user_id, kind, key, int(time.time())))
            else:
                keys = [key] + [k for k in (also_remove or ()) if k and k != key]
                conn.executemany(
                    "DELETE FROM user_favorites WHERE user_id=? AND kind=? AND key=?",
                    [(user_id, kind, k) for k in keys])

    def favorite_keys(self, user_id: int, kind: str) -> dict:
        """{key: added_at} des favoris de ce compte pour un type ('movie' | 'show')."""
        try:
            return {r["key"]: int(r["added_at"] or 0) for r in self._conn().execute(
                "SELECT key, added_at FROM user_favorites WHERE user_id=? AND kind=?",
                (user_id, kind)).fetchall()}
        except Exception:
            return {}

    def import_favorites(self, user_id: int, kind: str, keys) -> int:
        """Ajout en lot (migration de l'ancien favori global) — idempotent."""
        keys = [k for k in dict.fromkeys(keys or []) if k]
        if not keys:
            return 0
        now = int(time.time())
        conn = self._conn()
        with conn:
            conn.executemany(
                "INSERT OR IGNORE INTO user_favorites(user_id,kind,key,added_at) VALUES(?,?,?,?)",
                [(user_id, kind, k, now) for k in keys])
        return len(keys)

    def any_watched(self) -> bool:
        """Un 'vu' par compte existe-t-il déjà ? (garde-fou pour la migration unique)."""
        try:
            return bool(self._conn().execute("SELECT 1 FROM user_watched LIMIT 1").fetchone())
        except Exception:
            return False

    def get_in_progress(self, user_id: int) -> list[dict]:
        """Titres ENTAMÉS et non terminés (C4 : < FINISHED_RATIO), du plus récent au plus
        ancien. Un titre coché « vu » APRÈS sa dernière progression n'y est plus (même
        règle pour tous les clients) ; relancé après le « vu » (revisionnage), il revient.
        (Le critère « générique » de segments.db est appliqué par server.py.)"""
        rows = self._conn().execute("""
            SELECT p.file_path, p.position, p.duration, p.updated_at
            FROM user_progress p
            WHERE p.user_id=? AND p.duration>60 AND p.position>8
              AND CAST(p.position AS REAL)/p.duration < ?
              AND NOT EXISTS (SELECT 1 FROM user_watched w
                              WHERE w.user_id=p.user_id AND w.file_path=p.file_path
                                AND w.updated_at >= p.updated_at)
            ORDER BY p.updated_at DESC LIMIT 60
        """, (user_id, FINISHED_RATIO)).fetchall()
        return [dict(r) for r in rows]

    def recent_watched(self, user_id: int, limit: int = 40) -> list[dict]:
        """Fichiers récemment marqués « vus » à la main (crochet), du plus récent au plus
        ancien. Sert à avancer « Reprendre » au prochain épisode : marquer vu et finir
        l'épisode doivent avoir le MÊME effet. Sans ça, cocher « vu » remettait la
        progression à zéro et la série disparaîssait purement et simplement."""
        rows = self._conn().execute("""
            SELECT file_path, 0 AS position, 0 AS duration, updated_at
            FROM user_watched
            WHERE user_id=?
            ORDER BY updated_at DESC LIMIT ?
        """, (user_id, int(limit))).fetchall()
        return [dict(r) for r in rows]

    def get_recent_finished(self, user_id: int) -> list[dict]:
        """Titres RÉCEMMENT TERMINÉS (≥ FINISHED_RATIO). (Conservé pour compatibilité :
        /api/in-progress s'appuie désormais sur progress_rows + watched_times.)"""
        rows = self._conn().execute("""
            SELECT file_path, position, duration, updated_at
            FROM user_progress
            WHERE user_id=? AND duration>60
              AND CAST(position AS REAL)/duration >= ?
            ORDER BY updated_at DESC LIMIT 40
        """, (user_id, FINISHED_RATIO)).fetchall()
        return [dict(r) for r in rows]

    def title_activity(self, user_id: int, tmdb_id: int, media_type: str = "movie") -> list[dict]:
        """Historique de visionnage de l'utilisateur pour un titre (film ou série)."""
        mt = "episode" if media_type == "tv" else "movie"
        rows = self._conn().execute("""
            SELECT watched_at, season, episode, title, file_path,
                   COALESCE(source,'play') AS source
            FROM watch_history
            WHERE user_id=? AND tmdb_id=? AND media_type=?
            ORDER BY watched_at DESC
        """, (user_id, tmdb_id, mt)).fetchall()
        return [dict(r) for r in rows]

    def recent_watched_movies(self, user_id: int, limit: int = 8) -> list[dict]:
        """Derniers films vus (distincts par tmdb_id) — pour les recommandations."""
        rows = self._conn().execute("""
            SELECT title, year, poster_path, MAX(watched_at) AS watched_at, tmdb_id
            FROM watch_history
            WHERE user_id=? AND media_type='movie' AND tmdb_id IS NOT NULL AND tmdb_id!=0
            GROUP BY tmdb_id
            ORDER BY watched_at DESC LIMIT ?
        """, (user_id, limit)).fetchall()
        return [dict(r) for r in rows]

    # ── Historique détaillé et identités (contrat H1) ─────────────────────────
    @staticmethod
    def norm_title(t) -> str:
        """Titre normalisé (casse, espaces) pour dédoublonner un titre SANS tmdb_id."""
        return " ".join(str(t or "").lower().split())

    @classmethod
    def movie_key(cls, tmdb_id, title) -> tuple:
        """Identité d'un FILM : tmdb_id, sinon titre normalisé. Un film vu 4 fois, ou
        sur deux copies, reste UN film (bug « 4 fois Thunderbolts* »)."""
        try:
            tid = int(tmdb_id or 0)
        except (TypeError, ValueError):
            tid = 0
        return ("t", tid) if tid else ("n", cls.norm_title(title))

    @classmethod
    def episode_key(cls, tmdb_id, series_title, season, episode) -> tuple:
        """Identité d'un ÉPISODE : (série, saison, épisode) ; série = tmdb_id de la
        série, sinon son titre normalisé."""
        try:
            s, e = int(season or 0), int(episode or 0)
        except (TypeError, ValueError):
            s, e = 0, 0
        return (cls.movie_key(tmdb_id, series_title), s, e)

    @classmethod
    def _hist_ident(cls, media_type, tmdb_id, title, series_title, season, episode):
        """Identité film / épisode d'une ligne d'historique ; None si trop vague pour
        dédoublonner (ni tmdb_id ni titre, épisode sans numéro)."""
        if media_type == "episode":
            k = cls.episode_key(tmdb_id, series_title, season, episode)
            if k[0] == ("n", "") or (not k[1] and not k[2]):
                return None
            return ("e",) + k
        k = cls.movie_key(tmdb_id, title)
        return None if k == ("n", "") else ("m",) + k

    def history_rows(self, user_id: int) -> list[dict]:
        """TOUTES les lignes d'historique du compte — visionnages réels ('play') ET
        marquages « Vu » à la main ('manual') —, de la plus récente à la plus ancienne.
        Quelques centaines de lignes par compte : lues en une requête."""
        rows = self._conn().execute("""
            SELECT id, media_type, file_path, title, year, tmdb_id, poster_path,
                   series_title, season, episode, duration_total, watched_at,
                   COALESCE(source,'play') AS source
            FROM watch_history WHERE user_id=? AND completed=1
            ORDER BY watched_at DESC, id DESC
        """, (user_id,)).fetchall()
        return [dict(r) for r in rows]

    def watch_time_by_path(self, user_id: int) -> dict:
        """{file_path: secondes RÉELLEMENT regardées} (toutes périodes)."""
        try:
            return {r[0]: int(r[1] or 0) for r in self._conn().execute(
                "SELECT file_path, SUM(secs) FROM user_watch_time WHERE user_id=? "
                "GROUP BY file_path", (user_id,)).fetchall()}
        except Exception:
            return {}

    def watch_time_by_day(self, user_id: int, since_ts: int | None = None,
                          until_ts: int | None = None) -> dict:
        """{'AAAA-MM-JJ': secondes regardées ce jour-là} ; bornes incluse / exclue."""
        sql = "SELECT day, SUM(secs) FROM user_watch_time WHERE user_id=?"
        args: list = [user_id]
        if since_ts is not None:
            sql += " AND day>=?"
            args.append(self._day(since_ts))
        if until_ts is not None:
            sql += " AND day<?"
            args.append(self._day(until_ts))
        try:
            return {r[0]: int(r[1] or 0) for r in self._conn().execute(
                sql + " GROUP BY day", args).fetchall()}
        except Exception:
            return {}

    def activity_days(self, user_id: int, min_secs: int = 300) -> set:
        """Jours (locaux) où le compte a VRAIMENT regardé : un visionnage terminé, ou
        au moins 5 min de lecture cumulée. Un crochet « Vu » posé à la main n'en fait
        pas un jour de visionnage."""
        days = {self._day(r[0]) for r in self._conn().execute(
            "SELECT watched_at FROM watch_history WHERE user_id=? AND completed=1 "
            "AND COALESCE(source,'play')='play'", (user_id,)).fetchall() if r[0]}
        days.update(d for d, s in self.watch_time_by_day(user_id).items() if s >= min_secs)
        return days

    @staticmethod
    def longest_run(days) -> int:
        """Plus longue suite de jours consécutifs dans un ensemble de 'AAAA-MM-JJ'."""
        from datetime import date, timedelta
        ds = set()
        for d in days or ():
            try:
                ds.add(date.fromisoformat(d))
            except (TypeError, ValueError):
                pass
        best = 0
        for d in ds:
            if d - timedelta(days=1) in ds:
                continue                       # pas le début d'une suite
            n = 1
            while d + timedelta(days=n) in ds:
                n += 1
            best = max(best, n)
        return best

    def streak_days(self, user_id: int) -> int:
        """Jours d'affilée avec activité jusqu'à aujourd'hui — ou jusqu'à hier : la
        série n'est pas cassée tant que la journée en cours n'est pas finie."""
        from datetime import date, timedelta
        days = self.activity_days(user_id)
        today = date.today()
        d = today if today.isoformat() in days else today - timedelta(days=1)
        n = 0
        while d.isoformat() in days:
            n += 1
            d -= timedelta(days=1)
        return n

    def last_activity_at(self, user_id: int) -> int:
        """Dernière activité : visionnage, marquage ou lecture (progression)."""
        conn = self._conn()
        a = conn.execute("SELECT MAX(watched_at) FROM watch_history WHERE user_id=?",
                         (user_id,)).fetchone()
        b = conn.execute("SELECT MAX(updated_at) FROM user_progress WHERE user_id=? "
                         "AND position>0", (user_id,)).fetchone()
        return max(int((a and a[0]) or 0), int((b and b[0]) or 0))

    # ── Stats ─────────────────────────────────────────────────────────────────
    def get_stats(self, user_id: int) -> dict:
        """Chiffres du profil (forme historique, gardée pour les anciens clients).
        DÉDOUBLONNÉS (contrat H1) : un film vu 4 fois = 1 film (`times: 4`), un
        épisode revu = 1 épisode. server.py y ajoute ensuite les « Vu » sans ligne
        d'historique et le temps des titres marqués à la main (_h1_overlay_stats)."""
        conn = self._conn()
        films: dict = {}                     # identité film → dernière ligne + times
        eps: set = set()
        series: dict = {}                    # identité série → épisodes distincts
        for r in self.history_rows(user_id):          # du plus récent au plus ancien
            if r["media_type"] == "episode":
                k = self.episode_key(r["tmdb_id"], r["series_title"], r["season"], r["episode"])
                eps.add(k)
                if r["series_title"]:
                    s = series.setdefault(k[0], {"series_title": r["series_title"], "eps": set(),
                                                 "poster": r["poster_path"] or "",
                                                 "tmdb_id": r["tmdb_id"] or 0,
                                                 "watched_at": r["watched_at"] or 0})
                    s["eps"].add(k[1:])
                    if not s["poster"] and r["poster_path"]:
                        s["poster"] = r["poster_path"]
                continue
            k = self.movie_key(r["tmdb_id"], r["title"])
            f = films.get(k)
            if f is None:
                films[k] = {"title": r["title"] or "", "year": r["year"] or 0,
                            "poster_path": r["poster_path"] or "", "tmdb_id": r["tmdb_id"] or 0,
                            "watched_at": r["watched_at"] or 0, "times": 1}
            else:
                f["times"] += 1
                if not f["poster_path"] and r["poster_path"]:
                    f["poster_path"] = r["poster_path"]

        # Temps RÉELLEMENT regardé (cumul des deltas de lecture), plus la somme des
        # positions actuelles : celle-ci retombait à 0 à chaque « Marquer vu »,
        # « Recommencer » ou fin de lecture web, et ne comptait qu'un revisionnage.
        total_secs = self.watch_time_secs(user_id)

        # Dernier / récents = vrais VISIONNAGES : un crochet « Vu » n'a pas de date.
        last = conn.execute("""
            SELECT title,poster_path,series_title,media_type,watched_at
            FROM watch_history WHERE user_id=? AND COALESCE(source,'play')='play'
            ORDER BY watched_at DESC LIMIT 1
        """, (user_id,)).fetchone()

        recent = conn.execute("""
            SELECT title,series_title,media_type,poster_path,season,episode,watched_at
            FROM watch_history WHERE user_id=? AND COALESCE(source,'play')='play'
            ORDER BY watched_at DESC LIMIT 20
        """, (user_id,)).fetchall()

        top_series = sorted(series.values(), key=lambda s: (-len(s["eps"]), -s["watched_at"]))[:6]
        return {
            "movies_count":   len(films),
            "episodes_count": len(eps),
            "series_count":   len(series),
            "total_hours":    round(total_secs / 3600, 1),
            "total_days":     round(total_secs / 86400, 1),
            "last_watched":   dict(last) if last else None,
            "top_series":     [{"series_title": s["series_title"], "ep_count": len(s["eps"]),
                                "poster": s["poster"], "tmdb_id": s["tmdb_id"]} for s in top_series],
            # Dédoublonnés, du plus récemment vu au plus ancien ; `times` = visionnages.
            "top_movies":     sorted(films.values(), key=lambda f: -f["watched_at"])[:6],
            "recent":         [dict(r) for r in recent],
            "streak_days":    self.streak_days(user_id),
        }

    # ── Recap ─────────────────────────────────────────────────────────────────
    _MOIS_FR = ("janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août",
                "septembre", "octobre", "novembre", "décembre")
    _JOURS_FR = ("Lundi", "Mardi", "Mercredi", "Jeudi", "Vendredi", "Samedi", "Dimanche")

    def _recap_bounds(self, period: str, now: int) -> tuple:
        """(début, début de la période PRÉCÉDENTE, libellé), calendrier local. Libellé
        toujours en français (strftime('%B') suivait la langue de la machine :
        « September 2026 »)."""
        d = _dt.fromtimestamp(now)
        if period == "last4":
            since = now - 4 * 86400
            return since, since - 4 * 86400, "4 derniers jours"
        if period == "month":
            py, pm = (d.year, d.month - 1) if d.month > 1 else (d.year - 1, 12)
            return (int(_dt(d.year, d.month, 1).timestamp()), int(_dt(py, pm, 1).timestamp()),
                    f"{self._MOIS_FR[d.month - 1].capitalize()} {d.year}")
        if period == "year":
            return int(_dt(d.year, 1, 1).timestamp()), int(_dt(d.year - 1, 1, 1).timestamp()), str(d.year)
        since = now - 7 * 86400                                  # « week »
        return since, since - 7 * 86400, "7 derniers jours"

    def get_recap(self, user_id: int, period: str, rows: list | None = None) -> dict:
        """Bilan d'une période (web : récit plein écran ; APK : écran Bilan).
        Forme historique conservée (movies_count, episodes_count, series_count,
        total_minutes, total_hours, avg_per_day, best_day, top_series [title, count,
        poster], top_movies, has_data, items_count) — désormais DÉDOUBLONNÉE (un film
        revu = 1 film, `times` = visionnages) — plus les habitudes de la période :
        jours actifs, plus longue série de jours, temps par jour (ou par mois pour
        l'année) et par jour de semaine, moments de la journée, plus gros marathon,
        séries découvertes, comparaison avec la période précédente. server.py y ajoute
        images et genres (_h1_enrich_recap). `rows` : lignes d'historique déjà
        corrigées par l'appelant (type suivant la bibliothèque), sinon lues ici."""
        now = int(time.time())
        if period not in ("last4", "week", "month", "year"):
            period = "week"
        since, prev_since, label = self._recap_bounds(period, now)
        if rows is None:
            rows = self.history_rows(user_id)              # du plus récent au plus ancien
        # Bilan d'une PÉRIODE = ce qu'on a réellement regardé pendant cette période :
        # les crochets « Vu » posés à la main (une saison entière cochée d'un coup)
        # n'y entrent pas, ils n'ont pas de date de visionnage.
        items = [r for r in rows if r["source"] == "play" and (r["watched_at"] or 0) >= since]
        movies = [i for i in items if i["media_type"] == "movie"]
        episodes = [i for i in items if i["media_type"] == "episode"]

        films: dict = {}
        for i in movies:
            k = self.movie_key(i["tmdb_id"], i["title"])
            f = films.get(k)
            if f is None:
                films[k] = {"title": i["title"] or "", "year": i["year"] or 0,
                            "tmdb_id": i["tmdb_id"] or 0, "poster_path": i["poster_path"] or "",
                            "file_path": i["file_path"], "watched_at": i["watched_at"] or 0,
                            "times": 1}
            else:
                f["times"] += 1
        ep_keys: set = set()
        shows: dict = {}
        for i in episodes:
            k = self.episode_key(i["tmdb_id"], i["series_title"], i["season"], i["episode"])
            ep_keys.add(k)
            if not i["series_title"]:
                continue
            s = shows.setdefault(k[0], {"title": i["series_title"], "poster": i["poster_path"] or "",
                                        "tmdb_id": i["tmdb_id"] or 0, "eps": set(), "plays": 0,
                                        "watched_at": i["watched_at"] or 0})
            s["eps"].add(k[1:])
            s["plays"] += 1
            if not s["poster"] and i["poster_path"]:
                s["poster"] = i["poster_path"]
        top_series = sorted(shows.values(), key=lambda s: (-len(s["eps"]), -s["plays"], -s["watched_at"]))[:5]
        top_movies = sorted(films.values(), key=lambda f: (-f["times"], -f["watched_at"]))[:6]

        # Heures de la période = temps réellement regardé CES jours-là (et non la
        # position actuelle des titres touchés depuis `since`).
        total_secs = self.watch_time_secs(user_id, since)
        prev_secs = sum(self.watch_time_by_day(user_id, prev_since, since).values())
        by_day_secs = self.watch_time_by_day(user_id, since)
        wd_secs = [0] * 7
        for d, s in by_day_secs.items():
            try:
                wd_secs[_dt.strptime(d, "%Y-%m-%d").weekday()] += s
            except ValueError:
                pass
        today = _dt.fromtimestamp(now)
        if period == "year":
            months = [0] * 12
            for d, s in by_day_secs.items():
                try:
                    months[int(d[5:7]) - 1] += s
                except (ValueError, IndexError):
                    pass
            by_day, by_month = [], [{"month": m + 1, "minutes": round(months[m] / 60)}
                                    for m in range(today.month)]
        else:
            from datetime import date, timedelta
            d0 = date.fromisoformat(self._day(since))
            by_day = [{"day": (d0 + timedelta(days=n)).isoformat(),
                       "minutes": round(by_day_secs.get((d0 + timedelta(days=n)).isoformat(), 0) / 60)}
                      for n in range((today.date() - d0).days + 1)]
            by_month = []

        # Jour préféré : celui où l'on regarde le PLUS LONGTEMPS (à défaut, le plus de titres).
        if any(wd_secs):
            best_day = self._JOURS_FR[max(range(7), key=lambda i: wd_secs[i])]
        else:
            cnt = Counter(_dt.fromtimestamp(i["watched_at"]).weekday() for i in items)
            best_day = self._JOURS_FR[cnt.most_common(1)[0][0]] if cnt else None

        # Moments de la journée : milieu du visionnage (fin − durée/2), pas l'heure de fin.
        hours = [0] * 24
        for i in items:
            ts, dur = int(i["watched_at"] or 0), int(i["duration_total"] or 0)
            if 0 < dur < 6 * 3600:
                ts -= dur // 2
            hours[_dt.fromtimestamp(ts).hour] += 1
        dayparts = {"matin": sum(hours[5:12]), "apres_midi": sum(hours[12:18]),
                    "soiree": sum(hours[18:24]), "nuit": sum(hours[0:5])}

        # Plus gros marathon : le plus d'épisodes d'UNE série en une journée (≥ 2).
        per_day: dict = defaultdict(int)
        for i in episodes:
            if i["series_title"]:
                per_day[(self._day(i["watched_at"]), self.movie_key(i["tmdb_id"], i["series_title"]))] += 1
        binge = None
        if per_day:
            (bday, bkey), bn = max(per_day.items(), key=lambda kv: (kv[1], kv[0][0]))
            if bn >= 2:
                s = shows.get(bkey) or {}
                binge = {"title": s.get("title", ""), "count": bn, "day": bday,
                         "poster": s.get("poster", ""), "tmdb_id": s.get("tmdb_id", 0)}

        # Séries DÉCOUVERTES pendant la période : aucun épisode vu (ni marqué) avant.
        first_seen: dict = {}
        for r in rows:                                     # le plus ancien écrit en dernier
            if r["media_type"] == "episode" and r["series_title"]:
                first_seen[self.movie_key(r["tmdb_id"], r["series_title"])] = r["watched_at"] or 0
        new_series = sum(1 for k in shows if first_seen.get(k, 0) >= since)

        act = {d for d in self.activity_days(user_id) if d >= self._day(since)}
        period_days = max(1, -(-(now - since) // 86400))
        first = items[-1] if items else None
        user = self.get_user_by_id(user_id)
        return {
            "period":         period,
            "label":          label,
            "user":           user,
            "since":          since,
            "until":          now,
            "period_days":    period_days,
            "movies_count":   len(films),                 # films DISTINCTS
            "episodes_count": len(ep_keys),               # épisodes DISTINCTS
            "series_count":   len(shows),
            "plays_count":    len(items),                 # visionnages (revus compris)
            "total_minutes":  total_secs // 60,
            "total_hours":    round(total_secs / 3600, 1),
            "prev_total_hours": round(prev_secs / 3600, 1),
            "avg_per_day":    round(len(items) / period_days, 1),
            "best_day":       best_day,
            "weekday_minutes": [round(s / 60) for s in wd_secs],   # lundi → dimanche
            "by_day":         by_day,
            "by_month":       by_month,
            "dayparts":       dayparts,
            "peak_hour":      max(range(24), key=lambda h: hours[h]) if items else None,
            "days_active":    len(act),
            "longest_streak": self.longest_run(act),
            "binge":          binge,
            "new_series":     new_series,
            "first_watch":    ({"kind": first["media_type"], "title": first["title"] or "",
                                "series_title": first["series_title"] or "",
                                "season": first["season"] or 0, "episode": first["episode"] or 0,
                                "poster_path": first["poster_path"] or "",
                                "watched_at": first["watched_at"] or 0} if first else None),
            "top_series":     [{"title": s["title"], "count": len(s["eps"]), "plays": s["plays"],
                                "poster": s["poster"], "tmdb_id": s["tmdb_id"]} for s in top_series],
            "top_movies":     top_movies,
            "has_data":       bool(items) or total_secs >= 600,
            "items_count":    len(items),
        }

    # ── Demandes de films (movie requests) ────────────────────────────────────
    @staticmethod
    def _req_row(r) -> dict:
        d = dict(r)
        d.pop('metadata_checked_at', None)
        return d

    # Demande « ouverte » : le titre n'est pas encore arrivé (contrat R1 : elle passe
    # toute seule à « added » dès qu'il est détecté dans la bibliothèque).
    REQ_OPEN = ("pending", "accepted", "not_found")

    def household_request_rows(self, *, tv_id: int | None = None, actor_id: int = 0) -> list[dict]:
        statuses = self.REQ_OPEN + ("added",)
        placeholders = ",".join("?" for _ in statuses)
        query = (
            "SELECT tmdb_id, LOWER(COALESCE(NULLIF(TRIM(media_type),''),'movie')) AS media_type, "
            "COALESCE(season,0) AS season, COALESCE(episode,0) AS episode, status, user_id=? AS mine "
            f"FROM movie_requests WHERE tmdb_id>0 AND status IN ({placeholders})"
        )
        params = [actor_id, *statuses]
        if tv_id is not None:
            query += " AND tmdb_id=? AND LOWER(TRIM(media_type))='tv'"
            params.append(tv_id)
        # Prefer a live request to an old fulfilled one for the same scope.
        query += " ORDER BY (status='added'), mine DESC, created_at DESC, id DESC"
        return [dict(row) for row in self._conn().execute(query, params)]

    def find_household_request(self, tmdb_id, media_type, season, episode, statuses):
        if not tmdb_id or not statuses:
            return None
        placeholders = ",".join("?" for _ in statuses)
        row = self._conn().execute(
            "SELECT * FROM movie_requests WHERE tmdb_id=? "
            "AND LOWER(COALESCE(NULLIF(TRIM(media_type),''),'movie'))=? "
            f"AND status IN ({placeholders}) AND ("
            "(COALESCE(season,0)=? AND COALESCE(episode,0)=?) OR "
            "(status!='added' AND COALESCE(episode,0)=0 AND COALESCE(season,0) IN (0,?))) "
            "ORDER BY (status='added'), created_at DESC, id DESC LIMIT 1",
            (tmdb_id, media_type, *statuses, season, episode, season),
        ).fetchone()
        return self._req_row(row) if row else None

    def find_request(self, user_id: int, tmdb_id: int, media_type: str = "movie",
                     season: int = 0, episode: int = 0, statuses=REQ_OPEN) -> dict | None:
        """Demande existante de CE compte pour ce titre (tmdb_id ET type : un film et une
        série TMDB peuvent partager le même id), même saison/épisode, dans `statuses`.
        Anciennes lignes sans type = film."""
        if not tmdb_id or not statuses:
            return None
        media_type = (media_type or "movie").strip().lower() or "movie"
        ph = ",".join("?" * len(statuses))
        row = self._conn().execute(
            "SELECT * FROM movie_requests WHERE user_id=? AND tmdb_id=? "
            "AND LOWER(COALESCE(NULLIF(TRIM(media_type),''),'movie'))=? "
            f"AND season=? AND episode=? AND status IN ({ph}) ORDER BY created_at DESC LIMIT 1",
            (user_id, int(tmdb_id), media_type, int(season or 0), int(episode or 0), *statuses),
        ).fetchone()
        return self._req_row(row) if row else None

    def create_request(self, user_id: int, username: str, title: str,
                       tmdb_id: int = 0, media_type: str = "movie", year: int = 0,
                       poster_path: str = "", overview: str = "",
                       season: int = 0, episode: int = 0,
                       original_title: str | None = None, title_en: str | None = None,
                       broken: bool = False, auto_status: int = 1,
                       dup_statuses=REQ_OPEN + ("added",)) -> dict:
        if not title.strip():
            raise ValueError("Titre manquant.")
        conn = self._conn()
        media_type = (media_type or "movie").strip().lower() or "movie"
        ot = (original_title or "").strip() or None
        te = (title_en or "").strip() or None
        with conn:
            conn.execute("BEGIN IMMEDIATE")
            duplicate = self.find_household_request(tmdb_id, media_type, season, episode, dup_statuses)
            if duplicate:
                raise DuplicateMovieRequest(duplicate)
            cur = conn.execute(
                "INSERT INTO movie_requests "
                "(user_id, username, tmdb_id, media_type, title, year, poster_path, overview, season, episode, "
                " original_title, title_en, broken, auto_status) "
                "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (user_id, username, tmdb_id, media_type, title.strip(), year, poster_path, overview, season, episode,
                 ot, te, 1 if broken else 0, 1 if auto_status else 0),
            )
            row = conn.execute("SELECT * FROM movie_requests WHERE id=?", (cur.lastrowid,)).fetchone()
        return self._req_row(row)

    def fill_request_metadata(self, req_id: int, fields: dict, *, checked: bool) -> None:
        """Complète les champs absents sans écraser les valeurs de la demande."""
        conn = self._conn()
        conn.execute("""UPDATE movie_requests SET
            original_title=CASE WHEN COALESCE(TRIM(original_title), '')='' THEN COALESCE(NULLIF(?, ''), original_title) ELSE original_title END,
            title_en=CASE WHEN COALESCE(TRIM(title_en), '')='' THEN COALESCE(NULLIF(?, ''), title_en) ELSE title_en END,
            poster_path=CASE WHEN COALESCE(TRIM(poster_path), '')='' THEN COALESCE(NULLIF(?, ''), poster_path) ELSE poster_path END,
            year=CASE WHEN COALESCE(year, 0)<=0 AND ?>0 THEN ? ELSE year END,
            imdb_id=COALESCE(NULLIF(imdb_id, ''), NULLIF(?, ''), imdb_id),
            metadata_checked_at=CASE WHEN ? THEN unixepoch() ELSE metadata_checked_at END
            WHERE id=?""",
            (fields.get('original_title', ''), fields.get('title_en', ''), fields.get('poster_path', ''),
             fields.get('year', 0), fields.get('year', 0), fields.get('imdb_id', ''), checked, int(req_id)))
        conn.commit()

    def requests_needing_metadata(self, limit: int) -> list[dict]:
        rows = self._conn().execute(
            """SELECT id, tmdb_id, media_type, original_title, title_en, poster_path, year, imdb_id
            FROM movie_requests WHERE tmdb_id > 0 AND (
                metadata_checked_at IS NULL OR (metadata_checked_at < unixepoch()-86400 AND (
                    COALESCE(TRIM(original_title), '')='' OR COALESCE(TRIM(title_en), '')='' OR
                    COALESCE(TRIM(poster_path), '')='' OR COALESCE(year, 0)<=0)))
            ORDER BY metadata_checked_at IS NOT NULL,
                CASE WHEN COALESCE(TRIM(poster_path), '')='' OR COALESCE(year, 0)<=0 THEN 0 ELSE 1 END,
                created_at DESC, id DESC LIMIT ?""",
            (int(limit),)).fetchall()
        return [dict(r) for r in rows]

    def open_requests(self) -> list[dict]:
        """Demandes encore ouvertes (+ leur droit au passage automatique)."""
        ph = ",".join("?" * len(self.REQ_OPEN))
        rows = self._conn().execute(
            f"SELECT id, user_id, tmdb_id, media_type, season, episode, status, "
            f"COALESCE(auto_status,1) AS auto_status, COALESCE(broken,0) AS broken "
            f"FROM movie_requests WHERE status IN ({ph}) AND tmdb_id>0", self.REQ_OPEN).fetchall()
        return [dict(r) for r in rows]

    def auto_add_requests(self, ids) -> int:
        """Passage AUTOMATIQUE à « added » (le titre est arrivé). Jamais sur une demande
        dont l'admin a imposé le statut (auto_status = 0), jamais sur une demande close."""
        ids = [int(i) for i in (ids or [])]
        if not ids:
            return 0
        conn = self._conn()
        ph = ",".join("?" * len(self.REQ_OPEN))
        n = 0
        for i in range(0, len(ids), 400):
            chunk = ids[i:i + 400]
            ids_ph = ",".join("?" * len(chunk))
            n += conn.execute(
                "UPDATE movie_requests SET status='added', auto_added_at=strftime('%s','now'), "
                f"updated_at=strftime('%s','now') WHERE id IN ({ids_ph}) AND status IN ({ph}) "
                "AND COALESCE(auto_status,1)=1",
                (*chunk, *self.REQ_OPEN)).rowcount or 0
        conn.commit()
        return n

    def set_requests_auto(self, ids, allowed: bool) -> int:
        ids = [int(i) for i in (ids or [])]
        if not ids:
            return 0
        conn = self._conn()
        n = 0
        for i in range(0, len(ids), 400):
            chunk = ids[i:i + 400]
            n += conn.execute("UPDATE movie_requests SET auto_status=? WHERE id IN (%s)"
                              % ",".join("?" * len(chunk)), (1 if allowed else 0, *chunk)).rowcount or 0
        conn.commit()
        return n

    def list_requests(self, user_id: int | None = None) -> list[dict]:
        conn = self._conn()
        if user_id is None:                     # admin → toutes les demandes
            rows = conn.execute(
                "SELECT * FROM movie_requests ORDER BY "
                "CASE status WHEN 'pending' THEN 0 WHEN 'accepted' THEN 1 "
                "WHEN 'added' THEN 2 ELSE 3 END, created_at DESC, id DESC"
            ).fetchall()
        else:
            rows = conn.execute(
                "SELECT * FROM movie_requests WHERE user_id=? ORDER BY created_at DESC, id DESC",
                (user_id,),
            ).fetchall()
        return [self._req_row(r) for r in rows]

    def update_request(self, req_id: int, status: str | None = None,
                       watch_link: str | None = None, admin_note: str | None = None,
                       auto_status: int | None = None) -> dict | None:
        conn = self._conn()
        sets, vals = [], []
        if status is not None:      sets.append("status=?");     vals.append(status)
        if watch_link is not None:  sets.append("watch_link=?"); vals.append(watch_link)
        if admin_note is not None:  sets.append("admin_note=?"); vals.append(admin_note)
        if auto_status is not None: sets.append("auto_status=?"); vals.append(1 if auto_status else 0)
        if status is not None and status != "added":
            sets.append("auto_added_at=NULL")      # changé à la main : plus « automatique »
        if not sets:
            return None
        sets.append("updated_at=strftime('%s','now')")
        vals.append(req_id)
        conn.execute(f"UPDATE movie_requests SET {', '.join(sets)} WHERE id=?", vals)
        conn.commit()
        row = conn.execute("SELECT * FROM movie_requests WHERE id=?", (req_id,)).fetchone()
        return self._req_row(row) if row else None

    def get_request(self, req_id: int) -> dict | None:
        row = self._conn().execute("SELECT * FROM movie_requests WHERE id=?", (req_id,)).fetchone()
        return self._req_row(row) if row else None

    def delete_request(self, req_id: int) -> None:
        conn = self._conn()
        conn.execute("DELETE FROM movie_requests WHERE id=?", (req_id,))
        conn.commit()

    def count_pending_requests(self) -> int:
        return self._conn().execute(
            "SELECT COUNT(*) FROM movie_requests WHERE status='pending'"
        ).fetchone()[0]

    # ── Suggestions d'amélioration de l'app (texte libre) ─────────────────────
    def create_suggestion(self, user_id: int, username: str, text: str) -> dict:
        text = (text or "").strip()
        if not text:
            raise ValueError("Suggestion vide.")
        conn = self._conn()
        cur = conn.execute(
            "INSERT INTO app_suggestions (user_id, username, text) VALUES (?,?,?)",
            (user_id, username, text[:2000]),
        )
        conn.commit()
        row = conn.execute("SELECT * FROM app_suggestions WHERE id=?", (cur.lastrowid,)).fetchone()
        return dict(row)

    def list_suggestions(self, user_id: int | None = None) -> list[dict]:
        conn = self._conn()
        if user_id is None:   # admin → toutes, les nouvelles d'abord
            rows = conn.execute(
                "SELECT * FROM app_suggestions ORDER BY "
                "CASE status WHEN 'new' THEN 0 WHEN 'planned' THEN 1 "
                "WHEN 'done' THEN 2 ELSE 3 END, created_at DESC"
            ).fetchall()
        else:
            rows = conn.execute(
                "SELECT * FROM app_suggestions WHERE user_id=? ORDER BY created_at DESC",
                (user_id,),
            ).fetchall()
        return [dict(r) for r in rows]

    def update_suggestion(self, sug_id: int, status: str | None = None,
                          admin_note: str | None = None) -> dict | None:
        conn = self._conn()
        sets, vals = [], []
        if status is not None:     sets.append("status=?");     vals.append(status)
        if admin_note is not None: sets.append("admin_note=?"); vals.append(admin_note)
        if not sets:
            return self.get_suggestion(sug_id)
        sets.append("updated_at=strftime('%s','now')")
        vals.append(sug_id)
        conn.execute(f"UPDATE app_suggestions SET {', '.join(sets)} WHERE id=?", vals)
        conn.commit()
        return self.get_suggestion(sug_id)

    def get_suggestion(self, sug_id: int) -> dict | None:
        row = self._conn().execute("SELECT * FROM app_suggestions WHERE id=?", (sug_id,)).fetchone()
        return dict(row) if row else None

    def delete_suggestion(self, sug_id: int) -> None:
        conn = self._conn()
        conn.execute("DELETE FROM app_suggestions WHERE id=?", (sug_id,))
        conn.commit()

    def count_new_suggestions(self) -> int:
        return self._conn().execute(
            "SELECT COUNT(*) FROM app_suggestions WHERE status='new'"
        ).fetchone()[0]
