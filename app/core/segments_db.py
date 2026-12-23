"""Persistance des segments à sauter (récap / intro / générique / post-générique).

Pourquoi une base et pas un dict Python : jusqu'ici tout vivait dans
`_skip_segments_cache` (server.py) — donc la détection repartait de ZÉRO à chaque
redémarrage du serveur, y compris les 120 s d'analyse blackdetect. Ici tout est
écrit sur disque une fois pour toutes.

Base SÉPARÉE (cache/segments.db) et pas une table de movies.db : elle est
purgeable et recalculable sans jamais risquer le catalogue.

Deux tables :
  - `segments` : ce qu'on a trouvé, avec sa CONFIANCE et sa SOURCE.
  - `analysis` : ce qu'on a TENTÉ, pour distinguer « analysé, rien trouvé »
    (ne pas refaire) de « échec / disque absent » (à refaire plus tard).
"""
import os
import sqlite3
import threading
from datetime import datetime
from pathlib import Path

_APP_DIR   = Path(__file__).resolve().parent.parent.parent
_CACHE_DIR = _APP_DIR / "cache"

KINDS = ("recap", "intro", "credits", "post_credits")

# Seuil de PUBLICATION par type. En dessous, le segment est enregistré (traçable,
# corrigible) mais JAMAIS renvoyé au client : pas de bouton plutôt qu'un faux bouton.
# Le coût d'une erreur n'est pas le même partout : un faux « générique » téléporte
# à la fin du fichier (épisode marqué vu, enchaînement armé) — donc seuil plus haut.
# Un faux « post-générique » est pire encore : c'est un spoiler irréversible.
GATE = {
    "recap":        0.75,
    "intro":        0.75,
    "credits":      0.80,
    "post_credits": 0.90,
}

# Rang des sources en cas de désaccord (le plus grand gagne).
SOURCE_RANK = {
    "manual":   100,   # l'utilisateur a corrigé → autorité absolue
    "chapters":  80,   # marqueurs de chapitre SÉMANTIQUES
    "audiofp":   60,   # empreinte audio croisée entre épisodes
    "subs":      50,   # sous-titres (« Précédemment dans… »)
    "black":     20,   # fondu au noir seul : indice faible
}


class SegmentsDB:
    def __init__(self):
        _CACHE_DIR.mkdir(parents=True, exist_ok=True)
        self.db_path = _CACHE_DIR / "segments.db"
        self._local  = threading.local()
        self._init_db()

    def _conn(self) -> sqlite3.Connection:
        if not getattr(self._local, "conn", None):
            conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA journal_mode=WAL")
            conn.execute("PRAGMA synchronous=NORMAL")
            conn.execute("PRAGMA busy_timeout=5000")   # worker + requêtes écrivent en //
            self._local.conn = conn
        return self._local.conn

    def _init_db(self):
        self._conn().executescript("""
            CREATE TABLE IF NOT EXISTS segments (
                file_path   TEXT NOT NULL,
                kind        TEXT NOT NULL,
                start       REAL NOT NULL,
                end         REAL NOT NULL,
                source      TEXT NOT NULL DEFAULT 'chapters',
                confidence  REAL NOT NULL DEFAULT 0,
                file_size   INTEGER NOT NULL DEFAULT 0,
                updated_at  TEXT    NOT NULL DEFAULT '',
                PRIMARY KEY (file_path, kind)
            );
            CREATE TABLE IF NOT EXISTS analysis (
                file_path   TEXT NOT NULL,
                detector    TEXT NOT NULL,
                status      TEXT NOT NULL,
                detail      TEXT NOT NULL DEFAULT '',
                file_size   INTEGER NOT NULL DEFAULT 0,
                updated_at  TEXT    NOT NULL DEFAULT '',
                PRIMARY KEY (file_path, detector)
            );
            -- Empreintes audio (zlib) : décodées UNE fois, réutilisées à vie.
            CREATE TABLE IF NOT EXISTS fingerprints (
                file_path   TEXT NOT NULL,
                window      TEXT NOT NULL,          -- 'head' | 'tail'
                fp          BLOB NOT NULL,
                total_dur   REAL NOT NULL DEFAULT 0, -- durée totale de l'épisode (s)
                win_offset  REAL NOT NULL DEFAULT 0, -- début de la fenêtre analysée (s)
                file_size   INTEGER NOT NULL DEFAULT 0,
                updated_at  TEXT    NOT NULL DEFAULT '',
                PRIMARY KEY (file_path, window)
            );
            CREATE INDEX IF NOT EXISTS idx_seg_kind ON segments(kind);
        """)
        self._conn().commit()

    # ── Empreintes audio ─────────────────────────────────────────────────────
    def get_fp(self, file_path: str, window: str, file_size: int = 0):
        r = self._conn().execute(
            "SELECT * FROM fingerprints WHERE file_path=? AND window=?",
            (file_path, window)).fetchone()
        if not r:
            return None
        if file_size and (not r["file_size"] or r["file_size"] != file_size):
            return None            # empreinte d'une AUTRE version du fichier
        return dict(r)

    def put_fp(self, file_path: str, window: str, blob: bytes,
               total_dur: float = 0.0, win_offset: float = 0.0, file_size: int = 0):
        self._conn().execute(
            "INSERT OR REPLACE INTO fingerprints"
            " (file_path, window, fp, total_dur, win_offset, file_size, updated_at)"
            " VALUES (?,?,?,?,?,?,?)",
            (file_path, window, blob, float(total_dur), float(win_offset),
             int(file_size), datetime.now().isoformat(timespec="seconds")))
        self._conn().commit()

    # ── Écriture ────────────────────────────────────────────────────────────
    def put(self, file_path: str, kind: str, start: float, end: float,
            source: str = "chapters", confidence: float = 0.0, file_size: int = 0):
        """Enregistre un segment. Ne dégrade JAMAIS une source de rang supérieur
        (une correction manuelle ne peut pas être écrasée par une ré-analyse)."""
        if kind not in KINDS or end <= start:
            return False
        cur = self.get_raw(file_path, kind)
        # Une ligne PÉRIMÉE (calculée sur une autre version du fichier) est déjà
        # invisible en lecture : elle ne doit pas non plus bloquer une écriture
        # fraîche au nom de son rang, sinon le fichier ré-encodé n'aurait plus
        # jamais de segment.
        if cur and file_size and cur["file_size"] and cur["file_size"] != file_size:
            cur = None
        if cur and SOURCE_RANK.get(cur["source"], 0) > SOURCE_RANK.get(source, 0):
            return False
        self._conn().execute(
            "INSERT OR REPLACE INTO segments"
            " (file_path, kind, start, end, source, confidence, file_size, updated_at)"
            " VALUES (?,?,?,?,?,?,?,?)",
            (file_path, kind, float(start), float(end), source,
             float(confidence), int(file_size), datetime.now().isoformat(timespec="seconds")))
        self._conn().commit()
        return True

    def drop(self, file_path: str, kind: str):
        self._conn().execute("DELETE FROM segments WHERE file_path=? AND kind=?", (file_path, kind))
        self._conn().commit()

    def drop_source(self, file_path: str, kind: str, source: str):
        """Invalidate a detector's result without deleting a concurrent manual edit."""
        self._conn().execute("DELETE FROM segments WHERE file_path=? AND kind=? AND source=?",
                             (file_path, kind, source))
        self._conn().commit()

    def mark(self, file_path: str, detector: str, status: str, detail: str = "", file_size: int = 0):
        """status: 'ok' | 'none' (analysé, rien trouvé) | 'error' | 'unreachable'."""
        self._conn().execute(
            "INSERT OR REPLACE INTO analysis (file_path, detector, status, detail, file_size, updated_at)"
            " VALUES (?,?,?,?,?,?)",
            (file_path, detector, status, detail, int(file_size),
             datetime.now().isoformat(timespec="seconds")))
        self._conn().commit()

    # ── Lecture ─────────────────────────────────────────────────────────────
    def get_raw(self, file_path: str, kind: str):
        r = self._conn().execute(
            "SELECT * FROM segments WHERE file_path=? AND kind=?", (file_path, kind)).fetchone()
        return dict(r) if r else None

    def analysis_row(self, file_path: str, detector: str):
        r = self._conn().execute(
            "SELECT status, detail, file_size FROM analysis WHERE file_path=? AND detector=?",
            (file_path, detector)).fetchone()
        return dict(r) if r else None

    def done(self, file_path: str, detector: str, file_size: int = 0) -> bool:
        """Ce détecteur a-t-il DÉJÀ tourné sur ce fichier (dans cette version) ?
        Un échec ou un disque absent ne compte pas → sera retenté."""
        r = self._conn().execute(
            "SELECT status, file_size FROM analysis WHERE file_path=? AND detector=?",
            (file_path, detector)).fetchone()
        if not r or r["status"] not in ("ok", "none"):
            return False            # 'error' / 'unreachable' → à refaire
        if file_size:
            # Une taille STOCKÉE à 0 signifie « on n'a pas pu vérifier le fichier » :
            # ce n'est PAS un joker « vaut pour toutes les versions », sinon un échec
            # de stat() (partage tombé) condamnerait le fichier à ne plus jamais
            # être analysé.
            if not r["file_size"] or r["file_size"] != file_size:
                return False        # taille inconnue ou fichier remplacé → ré-analyser
        return True

    def segments(self, file_path: str, file_size: int = 0, published_only: bool = True) -> dict:
        """Renvoie {'recap':…, 'intro':…, 'credits':…, 'post_credits':…}.
        `published_only` applique le GATE : sous le seuil → None (pas de bouton)."""
        out = {k: None for k in KINDS}
        for r in self._conn().execute("SELECT * FROM segments WHERE file_path=?", (file_path,)):
            if file_size and (not r["file_size"] or r["file_size"] != file_size):
                continue           # segment calculé sur une AUTRE version du fichier
            if published_only and r["confidence"] < GATE.get(r["kind"], 0.75):
                continue
            out[r["kind"]] = {
                "start": round(r["start"], 2),
                "end":   round(r["end"], 2),
                "source": r["source"],
                "confidence": round(r["confidence"], 3),
            }
        return out

    # ── Maintenance : chemins orphelins (migration de partages) ─────────────
    def drop_audiofp_rows(self, paths, dry: bool = True) -> dict:
        """Oublie tout ce que l'empreinte audio a calculé pour ces chemins
        (segments source='audiofp', analyse 'audiofp', empreintes). Sert quand
        des fichiers n'auraient jamais dû être traités comme des épisodes (films
        rangés par années pris pour une « saison ») : le vote croisé entre films
        n'a aucun sens et ne doit jamais produire de bouton."""
        out = {"segments": 0, "analysis": 0, "fingerprints": 0}
        paths = list(paths or [])
        c = self._conn()
        for i in range(0, len(paths), 400):
            chunk = paths[i:i + 400]
            ph = ",".join("?" * len(chunk))
            for table, extra in (("segments", " AND source='audiofp'"),
                                 ("analysis", " AND detector='audiofp'"),
                                 ("fingerprints", "")):
                if dry:
                    out[table] += c.execute(
                        "SELECT COUNT(*) FROM %s WHERE file_path IN (%s)%s"
                        % (table, ph, extra), chunk).fetchone()[0]
                else:
                    out[table] += c.execute(
                        "DELETE FROM %s WHERE file_path IN (%s)%s"
                        % (table, ph, extra), chunk).rowcount
        if not dry:
            c.commit()
        return out

    def remap_orphans(self, real_files: dict, known_paths, dry: bool = True,
                      purge: bool = False, log=lambda m: None,
                      protect_paths=None) -> dict:
        """Recolle les lignes dont le chemin n'existe plus (partages renommés /
        renumérotés : \\\\192.168.1.50\\Series1 → \\\\MON-SERVEUR\\serie3…).

        Même méthode que la migration des partages : on indexe les VRAIS fichiers
        par chemin RELATIF à leur racine de partage, et on n'accepte un candidat
        que si sa TAILLE est identique à celle mémorisée (sinon c'est une autre
        version du fichier, les segments seraient faux). Repli : nom de fichier +
        taille, s'il désigne un fichier unique.

        real_files  : {chemin normalisé: (chemin réel, taille)} (reanalyze.walk_roots)
        known_paths : chemins encore référencés par le catalogue et NON masqués
                      (épisodes + films, missing=0) : jamais considérés orphelins
        purge       : supprime ensuite les orphelins restés sans correspondance,
                      SAUF ceux de `protect_paths` (ex. toute fiche du catalogue,
                      même masquée : un disque réparé retrouve ses segments).

        Règles par ligne (jamais de perte d'information utile) :
          - segments    : la cible garde sa ligne si elle est à jour et de rang ≥ ;
          - analysis    : un verdict 'ok'/'none' à jour sur la cible est gardé ;
          - fingerprints: une empreinte à jour sur la cible est gardée ;
        sinon la ligne orpheline est re-pointée vers la cible.
        """
        def norm(p):
            return os.path.normcase(os.path.normpath(p or ""))

        def rel(p):
            # \\hôte\partage\Série\S1\ep.mkv → série\s1\ep.mkv (normcase)
            return norm(os.path.splitdrive(p or "")[1]).lstrip("\\/")

        rep = {"orphelins": 0, "recolles_chemin_relatif": 0, "recolles_nom_taille": 0,
               "sans_correspondance": 0, "version_differente": 0, "ambigus": 0,
               "segments": {"deplaces": 0, "remplaces": 0, "redondants": 0, "perimes": 0},
               "analysis": {"deplaces": 0, "remplaces": 0, "redondants": 0, "perimes": 0},
               "fingerprints": {"deplaces": 0, "remplaces": 0, "redondants": 0, "perimes": 0},
               "purges": 0, "orphelins_par_racine": {}}

        known = {norm(p) for p in known_paths or ()}
        by_rel, by_name = {}, {}
        for np_, (real, size) in (real_files or {}).items():
            by_rel.setdefault(rel(real), []).append((real, size))
            by_name.setdefault((os.path.basename(np_), size), []).append((real, size))

        c = self._conn()
        if not dry:
            c.commit()                        # pas de transaction implicite pendante
            c.execute("BEGIN IMMEDIATE")      # décisions ET écritures sous le même verrou
        try:
            # table: (colonne de sous-clé, colonne qualitative lue pour arbitrer)
            tables = {
                "segments":     ("kind",     "source"),
                "analysis":     ("detector", "status"),
                "fingerprints": ("window",   "''"),
            }
            # Instantané {table: {chemin: {sous-clé: (taille, qualif)}}} — tenu à
            # jour au fil des décisions : deux orphelins (ancienne IP ET ancienne
            # numérotation) peuvent viser la MÊME cible, le second doit voir ce que
            # le premier vient d'y mettre (sinon conflit de clé → tout annulé).
            rows = {t: {} for t in tables}
            for t, (sub, qual) in tables.items():
                for r in c.execute("SELECT file_path, %s AS sub, file_size, %s AS q FROM %s"
                                   % (sub, qual, t)):
                    rows[t].setdefault(r["file_path"], {})[r["sub"]] = (
                        int(r["file_size"] or 0), r["q"])
            all_paths = set()
            for t in rows.values():
                all_paths.update(t.keys())
            orphans = sorted(p for p in all_paths
                             if norm(p) not in known and norm(p) not in real_files)
            rep["orphelins"] = len(orphans)

            ops = []                              # (sql, args), exécutés en fin de lot
            leftover = []
            for old in orphans:
                sizes = {sz for t in rows.values()
                         for sz, _q in t.get(old, {}).values() if sz}
                same_rel = by_rel.get(rel(old), [])
                cands = [x for x in same_rel if x[1] in sizes]
                how = "recolles_chemin_relatif"
                if len(cands) != 1:
                    name = os.path.basename(norm(old))
                    cands = [x for s in sizes for x in by_name.get((name, s), [])]
                    how = "recolles_nom_taille"
                if len(cands) != 1:
                    if len(cands) > 1:
                        rep["ambigus"] += 1
                    elif same_rel:
                        rep["version_differente"] += 1   # même chemin, autre taille
                    else:
                        rep["sans_correspondance"] += 1
                    leftover.append(old)
                    continue
                new, new_size = cands[0]
                n_ops = len(ops)
                for t, (subcol, _q) in tables.items():
                    olds = rows[t].get(old, {})
                    tgts = rows[t].setdefault(new, {})
                    st = rep[t]
                    for sub, (osz, oq) in list(olds.items()):
                        if osz != new_size:
                            st["perimes"] += 1        # calculé sur une autre version
                            continue
                        if t == "analysis" and oq not in ("ok", "none"):
                            st["perimes"] += 1        # un échec ne vaut pas d'être recollé
                            continue
                        tg = tgts.get(sub)
                        fresh = tg is not None and tg[0] == new_size
                        if t == "segments":
                            keep_tgt = fresh and (SOURCE_RANK.get(tg[1], 0)
                                                  >= SOURCE_RANK.get(oq, 0))
                        elif t == "analysis":
                            # 'ok' (segments trouvés) prime sur 'none' (« rien
                            # trouvé », « saison<3 », « illisible x3 »…).
                            keep_tgt = fresh and (tg[1] == "ok"
                                                  or (tg[1] == "none" and oq == "none"))
                        else:
                            keep_tgt = fresh
                        if keep_tgt:
                            st["redondants"] += 1
                            ops.append(("DELETE FROM %s WHERE file_path=? AND %s=?"
                                        % (t, subcol), (old, sub)))
                            olds.pop(sub, None)
                            continue
                        if tg is not None:
                            st["remplaces"] += 1
                            ops.append(("DELETE FROM %s WHERE file_path=? AND %s=?"
                                        % (t, subcol), (new, sub)))
                        else:
                            st["deplaces"] += 1
                        ops.append(("UPDATE %s SET file_path=? WHERE file_path=? AND %s=?"
                                    % (t, subcol), (new, old, sub)))
                        tgts[sub] = (osz, oq)
                        olds.pop(sub, None)
                # Compté seulement s'il y avait réellement quelque chose à recoller
                # (un 2e passage sur une base déjà réparée affiche alors 0).
                if len(ops) > n_ops:
                    rep[how] += 1
            for p in leftover:
                root = os.path.splitdrive(p)[0] or "?"
                rep["orphelins_par_racine"][root] = rep["orphelins_par_racine"].get(root, 0) + 1
            if purge:
                # Tout ce qui reste sur un chemin orphelin (sans correspondance, ou
                # ligne périmée d'un chemin recollé) : poids mort, on le jette.
                protect = {norm(x) for x in protect_paths or ()}
                for p in orphans:
                    if norm(p) in protect:
                        continue
                    for t in tables:
                        n = len(rows[t].get(p, {}))
                        if n:
                            rep["purges"] += n
                            ops.append(("DELETE FROM %s WHERE file_path=?" % t, (p,)))
            if not dry:
                for sql, args in ops:
                    c.execute(sql, args)
                c.execute("COMMIT")
        except Exception:
            if not dry:
                c.execute("ROLLBACK")
            raise
        log("segments : %d orphelins, %d recollés (chemin relatif), %d (nom+taille)"
            % (rep["orphelins"], rep["recolles_chemin_relatif"], rep["recolles_nom_taille"]))
        return rep

    def stats(self) -> dict:
        c = self._conn()
        out = {"total": c.execute("SELECT COUNT(*) n FROM segments").fetchone()["n"]}
        for k in KINDS:
            out[k] = c.execute(
                "SELECT COUNT(*) n FROM segments WHERE kind=? AND confidence>=?",
                (k, GATE[k])).fetchone()["n"]
        out["analysed"] = c.execute("SELECT COUNT(DISTINCT file_path) n FROM analysis").fetchone()["n"]
        return out


_db = None
_lock = threading.Lock()


def get_segments_db() -> SegmentsDB:
    global _db
    if _db is None:
        with _lock:
            if _db is None:
                _db = SegmentsDB()
    return _db
