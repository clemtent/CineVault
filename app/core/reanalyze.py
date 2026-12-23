# -*- coding: utf-8 -*-
"""
Réanalyse complète de la bibliothèque — films, séries, musique.

POURQUOI CE MODULE EXISTE
─────────────────────────
`library_scan()` sait DÉCOUVRIR les nouveaux fichiers. Il ne sait pas RÉPARER
l'existant. Conséquence vécue : quand un fichier est renommé ou remplacé,

  • l'ancienne ligne reste en base avec un chemin mort → la fiche s'affiche
    mais la lecture échoue (« indisponible ») ;
  • le nouveau fichier crée une SECONDE ligne → doublon dans le catalogue ;
  • la progression de lecture, le « vu » et le favori restent accrochés à
    l'ancien chemin → on croit les avoir perdus.

Cette réanalyse recolle tout ça. Règle de sécurité absolue : **on ne supprime
jamais une ligne dont le fichier existe**, et un masquage est toujours
réversible (drapeau `missing`, pas un DELETE).

LES CINQ PHASES (par domaine)
─────────────────────────────
1. inventaire du disque ;
2. réconciliation des drapeaux `missing` dans LES DEUX SENS (un fichier revenu
   est ré-affiché, un fichier parti est masqué) ;
3. fusion des doublons de renommage : on garde la ligne dont le fichier EXISTE
   et on lui transfère les données utilisateur du fantôme ;
4. re-match TMDB des fiches non reconnues (`tmdb_id = 0`) ;
5. masquage de ce qui a réellement disparu.
"""
from __future__ import annotations

import os
import re
import sqlite3
from collections import Counter, defaultdict
from pathlib import Path

VIDEO_EXTS = {".mkv", ".mp4", ".avi", ".mov", ".wmv", ".m4v",
              ".flv", ".ts", ".m2ts", ".iso", ".mpg", ".mpeg"}
AUDIO_EXTS = {".mp3", ".m4a", ".flac", ".ogg", ".opus", ".wav", ".wma", ".aac"}

_APP_DIR  = Path(__file__).resolve().parent.parent.parent
_USERS_DB = _APP_DIR / "cache" / "users.db"

# Un partage peut être monté mais VIDE parce que le disque physique est détaché.
# Dans ce cas on ne masque RIEN dessous (on a déjà vécu « Films2 détaché masque
# 222 films »). Seuil : une racine qui devrait contenir >20 fichiers connus mais
# n'en présente presque aucun est déclarée suspecte.
_SUSPECT_MIN_KNOWN = 20
_SUSPECT_RATIO     = 0.05


# ══════════════════════════════════════════════════════════════════════════════
#  Utilitaires
# ══════════════════════════════════════════════════════════════════════════════
def _norm(p: str) -> str:
    return os.path.normcase(os.path.normpath(p or ""))


def walk_roots(roots, exts) -> dict:
    """{chemin normalisé: (chemin réel, taille)} pour tous les fichiers utiles."""
    found = {}
    skip = {"$RECYCLE.BIN", "SYSTEM VOLUME INFORMATION", "#RECYCLE",
            "$WINDOWS.~BT", "$WINDOWS.~WS", "$SYSRESET", ".RECYCLE.BIN"}

    # os.scandir plutôt que os.walk + getsize : sous Windows la TAILLE arrive
    # avec la liste du dossier (DirEntry.stat() ne refait pas d'aller-retour
    # SMB) — ~12 000 appels réseau de moins sur les partages séries.
    def _scan(d):
        try:
            it = os.scandir(d)
        except OSError:
            return
        with it:
            for e in it:
                try:
                    if e.is_dir(follow_symlinks=False):
                        if e.name.upper() not in skip:
                            _scan(e.path)
                        continue
                except OSError:
                    continue
                if os.path.splitext(e.name)[1].lower() not in exts:
                    continue
                try:
                    sz = e.stat().st_size
                except OSError:
                    sz = -1
                found[_norm(e.path)] = (e.path, sz)

    for root in roots:
        if not root:
            continue
        try:
            _scan(str(root))
        except Exception:
            # racine injoignable : on la traite comme telle plus bas
            continue
    return found


def reachable_roots(roots) -> list:
    """Racines réellement accessibles MAINTENANT (les autres sont ignorées)."""
    out = []
    for r in roots:
        try:
            if r and Path(r).exists():
                out.append(r)
        except Exception:
            pass
    return out


def _suspect_roots(rows_paths, present, roots) -> set:
    """Racines montées mais quasi vides → disque détaché → on n'y masque rien."""
    known = defaultdict(int)
    seen  = defaultdict(int)
    nroots = [(_norm(r) + os.sep, r) for r in roots]
    for p in rows_paths:
        np = _norm(p)
        for nr, r in nroots:
            if np.startswith(nr):
                known[r] += 1
                if np in present:
                    seen[r] += 1
                break
    bad = set()
    for r in roots:
        k = known.get(r, 0)
        if k >= _SUSPECT_MIN_KNOWN and seen.get(r, 0) < max(1, k * _SUSPECT_RATIO):
            bad.add(r)
    return bad


def _under_any(path: str, roots) -> bool:
    np = _norm(path)
    return any(np.startswith(_norm(r) + os.sep) for r in roots)


def unreadable_roots(present: dict, roots, sample: int = 8) -> dict:
    """Racines dont les fichiers sont LISTÉS mais dont les DONNÉES ne se lisent pas.

    Un disque défaillant reste parfaitement listable : noms, tailles et petits
    fichiers résidents dans la MFT répondent encore, mais toute lecture de
    données casse (EINVAL). Sans ce contrôle la bibliothèque paraît intacte et
    l'utilisateur ne comprend l'erreur qu'au moment de lancer un film.
    On échantillonne : lire 1 octet de quelques fichiers par racine suffit.
    Renvoie {racine: (testés, illisibles)} pour les racines 100 % illisibles.
    """
    par_racine = defaultdict(list)
    for np, (p, _sz) in present.items():
        for r in roots:
            if np.startswith(_norm(r) + os.sep):
                if len(par_racine[r]) < sample:
                    par_racine[r].append(p)
                break
    out = {}
    for r, paths in par_racine.items():
        ko = 0
        for p in paths:
            try:
                with open(p, "rb") as fh:
                    fh.read(1)
            except OSError:
                ko += 1
        if paths and ko == len(paths):
            out[r] = (len(paths), ko)
    return out


def _table_has_column(conn, table: str, col: str) -> bool:
    return any(r[1] == col for r in conn.execute("PRAGMA table_info(%s)" % table))


def _ensure_missing_column(conn, table: str):
    """Ajoute un drapeau `missing` réversible s'il n'existe pas (musique)."""
    if not _table_has_column(conn, table, "missing"):
        conn.execute("ALTER TABLE %s ADD COLUMN missing INTEGER DEFAULT 0" % table)
        conn.commit()


def _set_missing(conn, table: str, fp: str, flag: bool) -> None:
    """Drapeau `missing` d'un film / épisode + « disparu depuis » (page Santé) quand
    la colonne existe : posé au masquage, effacé au retour."""
    if _table_has_column(conn, table, "missing_since"):
        if flag:
            conn.execute("UPDATE %s SET missing=1, missing_since=CAST(strftime('%%s','now') AS INTEGER) "
                         "WHERE file_path=?" % table, (fp,))
        else:
            conn.execute("UPDATE %s SET missing=0, missing_since=NULL WHERE file_path=?" % table, (fp,))
    else:
        conn.execute("UPDATE %s SET missing=? WHERE file_path=?" % table, (1 if flag else 0, fp))


# ══════════════════════════════════════════════════════════════════════════════
#  Transfert des données utilisateur d'un chemin vers un autre
# ══════════════════════════════════════════════════════════════════════════════
def _table_exists(conn, table: str) -> bool:
    return conn.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",
                        (table,)).fetchone() is not None


def _data_cols(conn, table: str, keys) -> list:
    """Colonnes « données » d'une table (tout sauf la clé) — lues dynamiquement
    pour transporter aussi les colonnes ajoutées plus tard (ex. `finished`)."""
    return [r[1] for r in conn.execute("PRAGMA table_info(%s)" % table)
            if r[1] not in keys]


def _newer(a, b) -> bool:
    """`a` est-il plus récent que `b` ? (entiers epoch OU texte ISO, None = jamais)."""
    if a is None or a == "":
        return False
    if b is None or b == "":
        return True
    try:
        return float(a) > float(b)
    except (TypeError, ValueError):
        return str(a) > str(b)


def _merge_keyed_rows(conn, table: str, owner_col, old: str, new: str,
                      dry: bool, stamp_col: str, merge: bool) -> int:
    """Déplace les lignes `old` → `new` d'une table à clé (owner_col, file_path),
    UNE LIGNE À LA FOIS, sans jamais toucher à la ligne d'un autre compte.

    - pas de ligne `new` pour ce compte → la ligne est simplement re-pointée ;
    - conflit (le compte a déjà `new`) :
        merge=True  → on garde la plus RÉCENTE (`stamp_col`) : si c'est celle du
                      fantôme, ses données sont recopiées sur `new` ;
        merge=False → `new` existe déjà (ex. « vu ») : rien à recopier ;
      puis la ligne `old` de CE compte seulement est supprimée.
    `owner_col` = None pour une table globale (watch_progress, clé = file_path).
    Renvoie le nombre de lignes dont les données ont réellement été transférées.
    """
    keys = {"file_path"} | ({owner_col} if owner_col else set())
    cols = _data_cols(conn, table, keys)
    sel = ", ".join(cols) if cols else "1"
    if owner_col:
        olds = conn.execute("SELECT %s, %s FROM %s WHERE file_path=?"
                            % (owner_col, sel, table), (old,)).fetchall()
    else:
        olds = [(None,) + tuple(r) for r in conn.execute(
            "SELECT %s FROM %s WHERE file_path=?" % (sel, table), (old,)).fetchall()]
    moved = 0
    for row in olds:
        owner, vals = row[0], dict(zip(cols, row[1:]))
        where_o = (" AND %s=?" % owner_col) if owner_col else ""
        args_o = (owner,) if owner_col else ()
        tgt = conn.execute("SELECT %s FROM %s WHERE file_path=?%s"
                           % (sel, table, where_o), (new,) + args_o).fetchone()
        if tgt is None:
            moved += 1
            if not dry:
                conn.execute("UPDATE %s SET file_path=? WHERE file_path=?%s"
                             % (table, where_o), (new, old) + args_o)
            continue
        tvals = dict(zip(cols, tgt))
        if merge and cols and _newer(vals.get(stamp_col), tvals.get(stamp_col)):
            moved += 1
            if not dry:
                conn.execute("UPDATE %s SET %s WHERE file_path=?%s"
                             % (table, ", ".join("%s=?" % c for c in cols), where_o),
                             [vals[c] for c in cols] + [new] + list(args_o))
        if not dry:
            # Seule la ligne en conflit DE CE COMPTE disparaît — ses données sont
            # déjà sur `new` (recopiées, ou plus anciennes que celles de `new`).
            conn.execute("DELETE FROM %s WHERE file_path=?%s" % (table, where_o),
                         (old,) + args_o)
    return moved


def _move_keyed_extras(uconn, old: str, new: str, dry: bool) -> int:
    """Tables par compte ajoutées après coup, elles aussi indexées par chemin :
      - user_favorites (C6, kind='movie', key = chemin) : sans ce transfert, la
        fusion d'un fantôme de renommage faisait disparaître le film de « Ma
        liste » de chaque compte ;
      - user_watch_time (temps regardé par jour) : en conflit (même compte, même
        jour), les secondes s'ADDITIONNENT — ce sont deux visionnages distincts ;
      - user_resume_hidden (clé 'file:<chemin en minuscules>').
    `UPDATE OR IGNORE` ne saute QUE la ligne en conflit de CE compte ; le DELETE
    qui suit ne vise donc que des lignes déjà présentes sur `new` pour ce même
    compte (jamais celles d'un autre). Appelé dans la transaction de l'appelant."""
    n = 0
    if _table_exists(uconn, "user_favorites"):
        if dry:
            n += uconn.execute("SELECT COUNT(*) FROM user_favorites f "
                               "WHERE kind='movie' AND key=? AND NOT EXISTS ("
                               " SELECT 1 FROM user_favorites t WHERE t.kind='movie'"
                               " AND t.key=? AND t.user_id=f.user_id)", (old, new)).fetchone()[0]
        else:
            n += uconn.execute("UPDATE OR IGNORE user_favorites SET key=? "
                               "WHERE kind='movie' AND key=?", (new, old)).rowcount
            uconn.execute("DELETE FROM user_favorites WHERE kind='movie' AND key=?", (old,))
    if _table_exists(uconn, "user_watch_time"):
        if dry:
            n += uconn.execute("SELECT COUNT(*) FROM user_watch_time "
                               "WHERE file_path=?", (old,)).fetchone()[0]
        else:
            # 1) conflits (même compte + même jour) : cumul sur la ligne `new`…
            n += uconn.execute(
                "UPDATE user_watch_time SET secs = COALESCE(secs,0) + COALESCE(("
                " SELECT o.secs FROM user_watch_time o WHERE o.file_path=?"
                " AND o.user_id=user_watch_time.user_id AND o.day=user_watch_time.day),0)"
                " WHERE file_path=? AND EXISTS (SELECT 1 FROM user_watch_time o"
                " WHERE o.file_path=? AND o.user_id=user_watch_time.user_id"
                " AND o.day=user_watch_time.day)", (old, new, old)).rowcount
            # …puis la ligne `old` correspondante (déjà cumulée) disparaît ;
            uconn.execute(
                "DELETE FROM user_watch_time WHERE file_path=? AND EXISTS ("
                " SELECT 1 FROM user_watch_time t WHERE t.file_path=?"
                " AND t.user_id=user_watch_time.user_id AND t.day=user_watch_time.day)",
                (old, new))
            # 2) le reste est simplement re-pointé.
            n += uconn.execute("UPDATE OR IGNORE user_watch_time SET file_path=? "
                               "WHERE file_path=?", (new, old)).rowcount
    if _table_exists(uconn, "user_resume_hidden"):
        ko, kn = "file:" + old.lower(), "file:" + new.lower()
        if ko != kn:
            if dry:
                n += uconn.execute("SELECT COUNT(*) FROM user_resume_hidden h WHERE key=?"
                                   " AND NOT EXISTS (SELECT 1 FROM user_resume_hidden t"
                                   " WHERE t.key=? AND t.user_id=h.user_id)",
                                   (ko, kn)).fetchone()[0]
            else:
                n += uconn.execute("UPDATE OR IGNORE user_resume_hidden SET key=? "
                                   "WHERE key=?", (kn, ko)).rowcount
                uconn.execute("DELETE FROM user_resume_hidden WHERE key=?", (ko,))
    return n


def _move_user_data(mconn, old: str, new: str, dry: bool, *, users_path=None) -> int:
    """Rapatrie progression / vu / historique de `old` vers `new`.

    Ces lignes vivent dans DEUX bases : watch_progress (movies.db) et
    user_progress / user_watched / watch_history (users.db), plus les favoris,
    le temps regardé et « retiré de Reprendre » (_move_keyed_extras). Sans ce transfert,
    renommer un fichier donne l'impression d'avoir perdu sa progression.

    ⚠️ Compte PAR COMPTE (vu-13) : l'ancien code faisait un seul
    `UPDATE … WHERE file_path=old` pour tous les comptes, et, dès qu'UN compte
    possédait déjà `new` (clé user_id+file_path), l'UPDATE entier échouait puis
    un `DELETE … WHERE file_path=old` effaçait la progression et les « vu » de
    TOUS les autres comptes. Désormais chaque ligne est traitée seule, dans une
    transaction par base : un conflit ne concerne que le compte concerné, et sa
    progression la plus RÉCENTE est conservée.
    Renvoie le nombre de lignes réellement transférées (déplacées ou fusionnées).
    """
    if not old or not new or old == new:
        return 0
    moved = 0

    # movies.db — watch_progress (héritage global, clé = file_path, updated_at ISO).
    # SAVEPOINT plutôt que BEGIN : l'appelant peut avoir une transaction ouverte
    # sur cette même connexion (drapeaux `missing` en attente de commit).
    if _table_exists(mconn, "watch_progress"):
        try:
            mconn.execute("SAVEPOINT mv_user_data")
            try:
                moved += _merge_keyed_rows(mconn, "watch_progress", None, old, new,
                                           dry, "updated_at", merge=True)
                mconn.execute("RELEASE mv_user_data")
            except sqlite3.Error:
                mconn.execute("ROLLBACK TO mv_user_data")
                mconn.execute("RELEASE mv_user_data")
            if not dry:
                mconn.commit()
        except sqlite3.Error:
            pass

    # users.db — par compte.
    try:
        uconn = sqlite3.connect(str(users_path or _USERS_DB), timeout=15)
    except Exception:
        return moved
    try:
        uconn.isolation_level = None                 # transaction explicite
        # simulation = simple lecture : on ne prend pas le verrou d'écriture
        # de la base vivante du serveur.
        uconn.execute("BEGIN" if dry else "BEGIN IMMEDIATE")
        try:
            n = 0
            if _table_exists(uconn, "user_progress"):
                n += _merge_keyed_rows(uconn, "user_progress", "user_id", old, new,
                                       dry, "updated_at", merge=True)
            if _table_exists(uconn, "user_watched"):
                n += _merge_keyed_rows(uconn, "user_watched", "user_id", old, new,
                                       dry, "updated_at", merge=False)
            if _table_exists(uconn, "watch_history"):
                # Journal (id AUTOINCREMENT) : pas de contrainte d'unicité sur le
                # chemin → un simple re-pointage, OR IGNORE si un index unique
                # venait à être ajouté (la ligne resterait alors sur `old`).
                if dry:
                    n += uconn.execute("SELECT COUNT(*) FROM watch_history "
                                       "WHERE file_path=?", (old,)).fetchone()[0]
                else:
                    n += uconn.execute("UPDATE OR IGNORE watch_history SET file_path=? "
                                       "WHERE file_path=?", (new, old)).rowcount
            n += _move_keyed_extras(uconn, old, new, dry)
            uconn.execute("ROLLBACK" if dry else "COMMIT")
            moved += n
        except sqlite3.Error:
            uconn.execute("ROLLBACK")
    except sqlite3.Error:
        pass
    finally:
        try:
            uconn.close()
        except Exception:
            pass
    return moved


_CARRY = ("user_favorite", "user_rating", "user_note", "watch_status")


def _carry_flags(conn, ghost_path: str, keep_path: str, dry: bool) -> list:
    """Reporte favori / note / statut du fantôme vers la fiche gardée,
    UNIQUEMENT si la fiche gardée n'a rien (on n'écrase jamais un choix récent)."""
    carried = []
    cols = [c for c in _CARRY if _table_has_column(conn, "movies", c)]
    if not cols:
        return carried
    g = conn.execute("SELECT %s FROM movies WHERE file_path=?" % ",".join(cols),
                     (ghost_path,)).fetchone()
    k = conn.execute("SELECT %s FROM movies WHERE file_path=?" % ",".join(cols),
                     (keep_path,)).fetchone()
    if not g or not k:
        return carried
    for i, c in enumerate(cols):
        gv, kv = g[i], k[i]
        if gv and not kv:
            carried.append(c)
            if not dry:
                conn.execute("UPDATE movies SET %s=? WHERE file_path=?" % c,
                             (gv, keep_path))
    if carried and not dry:
        conn.commit()
    return carried


# ══════════════════════════════════════════════════════════════════════════════
#  FILMS
# ══════════════════════════════════════════════════════════════════════════════
def _check_readable(conn, table: str, rows, present: dict, usable, dry: bool,
                    log) -> int:
    """Marque `missing=1` les fiches dont le fichier est là mais ILLISIBLE.

    Coûteux (un aller-retour SMB par fichier, ~30 ms) donc optionnel. C'est
    pourtant le seul moyen d'avoir un catalogue qui ne propose que ce qui se lit
    VRAIMENT : un disque défaillant garde des métadonnées impeccables.
    """
    n = 0
    for r in rows:
        fp = r["file_path"]
        if _norm(fp) not in present or not usable(fp):
            continue
        try:
            with open(fp, "rb") as fh:
                fh.read(1)
        except OSError:
            n += 1
            if not dry:
                _set_missing(conn, table, fp, True)
    if n and not dry:
        conn.commit()
    if n:
        log("%d fichier(s) présents mais ILLISIBLES → masqués" % n)
    return n


def reanalyze_movies(cache, tmdb, roots, dry=False, log=lambda m: None,
                     check_readable=False) -> dict:
    rep = {"sur_disque": 0, "en_base": 0, "reaffiches": 0, "masques": 0,
           "fusionnes": 0, "progressions_recuperees": 0, "rematchs": 0,
           "rematchs_echoues": 0, "racines_ignorees": [], "racines_illisibles": [],
           "illisibles_masques": 0, "exemples": []}

    roots = reachable_roots(roots)
    if not roots:
        log("aucune racine films joignable — rien touché")
        return rep

    present = walk_roots(roots, VIDEO_EXTS)
    from app.core import mixed_library
    present = {k: v for k, v in present.items()
               if not mixed_library.is_mixed_file(v[0]) or mixed_library.file_kind(v[0]) == "movie"}
    rep["sur_disque"] = len(present)
    conn = cache._conn()
    rows = conn.execute(
        "SELECT file_path, title, tmdb_id, COALESCE(missing,0) AS m FROM movies"
    ).fetchall()
    rep["en_base"] = len(rows)

    suspect = _suspect_roots([r["file_path"] for r in rows], present, roots)
    rep["racines_ignorees"] = sorted(suspect)
    for r in suspect:
        log("racine suspecte (montée mais vide) → ignorée : %s" % r)

    # Disque qui liste encore mais ne rend plus ses données : à signaler FORT,
    # sinon la biblio paraît saine et l'erreur ne sort qu'au lancement d'un film.
    for root, (n, ko) in unreadable_roots(present, roots).items():
        nb = sum(1 for r in rows if _under_any(r["file_path"], [root]))
        rep["racines_illisibles"].append({"racine": root, "testes": n, "fiches": nb})
        log("DONNÉES ILLISIBLES sur %s (%d/%d testés) — %d fiches concernées"
            % (root, ko, n, nb))

    def usable(path):
        """Ligne dont on a le droit de modifier le drapeau : sous une racine
        joignable ET non suspecte (sinon disque détaché = on ne touche à rien)."""
        return _under_any(path, roots) and not _under_any(path, suspect)

    alive, dead = [], []
    for r in rows:
        (alive if _norm(r["file_path"]) in present else dead).append(r)

    # ── Phase 2 : drapeaux dans les deux sens ────────────────────────────────
    for r in alive:
        if r["m"]:
            rep["reaffiches"] += 1
            if not dry:
                _set_missing(conn, "movies", r["file_path"], False)

    # ── Phase 3 : fusion des doublons de renommage (clé = tmdb_id) ───────────
    alive_by_tmdb = defaultdict(list)
    for r in alive:
        if r["tmdb_id"]:
            alive_by_tmdb[r["tmdb_id"]].append(r["file_path"])

    still_dead = []
    for r in dead:
        keep = alive_by_tmdb.get(r["tmdb_id"] or -1)
        if not keep or not usable(r["file_path"]):
            still_dead.append(r)
            continue
        keep_path = keep[0]
        moved   = _move_user_data(conn, r["file_path"], keep_path, dry)
        carried = _carry_flags(conn, r["file_path"], keep_path, dry)
        if r["m"] and not moved and not carried:
            continue
        rep["fusionnes"] += 1
        rep["progressions_recuperees"] += moved
        if len(rep["exemples"]) < 15:
            rep["exemples"].append({
                "titre": r["title"] or "",
                "fantome": os.path.basename(r["file_path"]),
                "garde": os.path.basename(keep_path),
                "donnees_recuperees": moved,
                "reports": carried,
            })
        if not dry and not r["m"]:
            _set_missing(conn, "movies", r["file_path"], True)

    # ── Phase 5 : masquage de ce qui a vraiment disparu ──────────────────────
    for r in still_dead:
        if not usable(r["file_path"]):
            continue                      # racine absente/suspecte → on ne touche pas
        if not r["m"]:
            rep["masques"] += 1
            if not dry:
                _set_missing(conn, "movies", r["file_path"], True)
    if not dry:
        conn.commit()

    if check_readable:
        rep["illisibles_masques"] = _check_readable(
            conn, "movies", alive, present, usable, dry, log)

    # ── Phase 4 : re-match des fiches non reconnues ──────────────────────────
    if tmdb is not None:
        from app.core.scanner import MovieScanner, match_movie
        unknown = conn.execute(
            "SELECT file_path, filename, source, source_name FROM movies "
            "WHERE COALESCE(tmdb_id,0)=0 AND COALESCE(missing,0)=0"
        ).fetchall()
        for r in unknown:
            fp = r["file_path"]
            if _norm(fp) not in present:
                continue
            stem = Path(fp).stem
            title, year = MovieScanner._parse_filename(stem)
            try:
                rejects = ()
                try:
                    from app.core.matcher import load_rejects
                    rejects = load_rejects(conn, "movie", fp)
                except Exception:
                    rejects = ()
                hit = match_movie(tmdb, title, year or None, stem=os.path.basename(fp),
                                  path=fp, rejects=rejects)
            except Exception as e:
                log("re-match %s : %s" % (stem[:50], e))
                hit = None
            if not hit:
                rep["rematchs_echoues"] += 1
                continue
            rep["rematchs"] += 1
            if len(rep["exemples"]) < 30:
                rep["exemples"].append({
                    "titre": hit.get("title") or title,
                    "rematch": os.path.basename(fp),
                    "tmdb_id": hit.get("tmdb_id"),
                })
            if not dry:
                data = dict(hit)
                # mêmes champs que le scan normal, sinon on perdrait la source
                data.update(file_path=fp,
                            source=r["source"] or "",
                            source_name=r["source_name"] or "",
                            filename=r["filename"] or os.path.basename(fp))
                cache.save_movie(fp, data)
    return rep


# ══════════════════════════════════════════════════════════════════════════════
#  SÉRIES — fausses séries nées de films (incident films1 du 22 sept)
# ══════════════════════════════════════════════════════════════════════════════
_YEAR_ONLY_RE = re.compile(r"^(?:19|20)\d{2}$")
_STRONG_EP_RE = re.compile(r"[Ss]\d{1,2}[Ee]\d{1,3}|(?<![\d.])\d{1,2}[xX]\d{1,3}(?!\d)")
# Garde-fou de purge_fake_series (même valeur que scripts/repair_fake_series.py).
_FAKE_MAX_DELETE = 1500


def _rel(p: str) -> str:
    """Chemin relatif à la racine du partage, normalisé
    (\\\\MON-SERVEUR\\films1\\2014\\X.mkv → 2014\\x.mkv)."""
    return _norm(os.path.splitdrive(p or "")[1]).lstrip("\\/")


def _show_folder(show_key: str) -> str:
    return (show_key or "").split("::", 1)[-1]


def _series_folder_on_disk(fp: str, roots) -> str:
    """Dossier de la SÉRIE sur le disque = premier niveau sous la racine qui
    contient `fp` (\\\\MON-SERVEUR\\serie1\\2024\\X.mkv → …\\serie1\\2024).
    Chaîne vide si `fp` n'est sous aucune des racines."""
    p = os.path.normpath(fp or "")
    for r in roots or []:
        base = os.path.normpath(r or "")
        if r and _norm(p).startswith(_norm(base) + os.sep):
            first = p[len(base) + 1:].split(os.sep, 1)[0]   # normpath garde les longueurs
            return os.path.join(base, first) if first else ""
    return ""


def find_fake_series(conn, film_roots, series_roots) -> dict:
    """Repère les épisodes qui sont en réalité des FILMS.

    Cause : pendant une renumérotation des partages, `serie1` a pointé sur le
    contenu de films1. Le scan séries a pris chaque dossier d'année (« 2014 »)
    pour une série et chaque film pour un épisode ; un script de relocalisation a
    ensuite reporté ces lignes sur les chemins films1.

    RÈGLE STRICTE (même logique que scripts/repair_fake_series.py) — SEULES les
    séries dont le dossier n'est QU'UNE année (show_key « …::2014 ») sont
    examinées, et la décision « marqueur d'épisode » se prend PAR DOSSIER de
    série (fichiers catalogués S01E02/1x02, puis disque : fichier à marqueur ou
    sous-dossier « Saison N », via series_scanner._year_folder_is_series). Une
    série-année qui porte un marqueur (« 1923 », « 2020 » de vraie série) n'est
    JAMAIS touchée. Les séries au nom normal rangées sur un partage films
    (« Cars toons », « Inconnue » sous films1) ne sont PAS concernées.

      A. « sous_racine_films » : l'épisode pointe sous un partage FILMS (le film
         reste intact dans `movies`, même chemin).
      B. « fantome_annee » : l'épisode pointe encore sous un partage SÉRIES
         joignable, le fichier N'EXISTE PAS, ET son chemin relatif est celui
         d'un film connu (preuve qu'il s'agit du fantôme d'un film).

    Renvoie {"episodes": [(file_path, show_key, raison, chemin_film|None)],
             "shows": [show_key à supprimer], "shows_vides_preexistants": [...],
             "gardees": {raison: nombre}}.
    """
    film_roots = [r for r in (film_roots or []) if r]
    reach_series = reachable_roots(series_roots or [])
    rows = conn.execute("SELECT file_path, show_key FROM episodes").fetchall()

    # Seules les séries-années sont candidates.
    by_show = defaultdict(list)
    for fp, sk in rows:
        if fp and _YEAR_ONLY_RE.match(_show_folder(sk)):
            by_show[sk].append(fp)

    try:
        from app.core.series_scanner import _year_folder_is_series
    except Exception:                                   # pragma: no cover
        _year_folder_is_series = None

    # Marqueurs d'épisode PAR DOSSIER de série : fichiers catalogués, puis disque.
    # Le disque est aussi lu sous les partages FILMS : une vraie série « 1923 »
    # rangée là avec des fichiers sans S01E02 mais un dossier « Saison 1 » n'est
    # jamais prise pour un rangement de films (famille A).
    disk_roots = (reach_series + reachable_roots(film_roots)) if by_show else []
    markers: dict = {}
    for sk, fps in by_show.items():
        has = any(_STRONG_EP_RE.search(os.path.basename(fp)) for fp in fps)
        if not has and _year_folder_is_series is not None:
            folders = {_series_folder_on_disk(fp, disk_roots) for fp in fps}
            for folder in sorted(f for f in folders if f):
                try:
                    if os.path.isdir(folder) and _year_folder_is_series(Path(folder)):
                        has = True
                        break
                except OSError:
                    has = True                          # disque capricieux : on ne prouve rien
                    break
        markers[sk] = has

    movie_by_rel = defaultdict(list)
    for (fp,) in conn.execute("SELECT file_path FROM movies"):
        movie_by_rel[_rel(fp)].append(fp)

    fake, kept = [], Counter()
    for sk, fps in by_show.items():
        for fp in fps:
            if markers[sk]:
                kept["serie_avec_marqueurs"] += 1
            elif _under_any(fp, film_roots):
                fake.append((fp, sk, "sous_racine_films", fp))
            elif not _under_any(fp, reach_series):
                kept["racine_injoignable"] += 1         # inexistence non prouvée
            elif os.path.exists(fp):
                kept["fichier_present"] += 1
            else:
                films = movie_by_rel.get(_rel(fp)) or []
                if not films:
                    kept["aucun_film_correspondant"] += 1
                    continue
                fake.append((fp, sk, "fantome_annee", films[0] if len(films) == 1 else None))

    fake_paths = {f[0] for f in fake}
    touched = {f[1] for f in fake}
    remaining = defaultdict(int)
    for fp, sk in rows:
        if fp not in fake_paths:
            remaining[sk] += 1
    shows, empty_before = [], []
    for (sk,) in conn.execute("SELECT show_key FROM tv_shows"):
        if remaining.get(sk):
            continue                              # garde toute série qui a des épisodes
        if sk in touched or _YEAR_ONLY_RE.match(_show_folder(sk)):
            shows.append(sk)                      # série-année vidée (ou déjà vide)
        else:
            empty_before.append(sk)               # fiche vide sans rapport : signalée seulement
    return {"episodes": fake, "shows": sorted(shows),
            "shows_vides_preexistants": sorted(empty_before),
            "gardees": dict(kept)}


def purge_fake_series(conn, film_roots, series_roots, dry=True, log=lambda m: None,
                      sdb=None, drop_empty_shows=False) -> dict:
    """Supprime les fausses séries repérées par `find_fake_series`.

    - lignes `episodes` des films pris pour des épisodes : SUPPRIMÉES (le film
      reste intact dans `movies`, avec le même chemin pour la famille A) ;
    - données utilisateur : celles de la famille A restent sur le chemin du film
      (toujours valides) ; celles de la famille B sont rapatriées vers le film ;
    - fiches `tv_shows` des SÉRIES-ANNÉES (dossier « 2014 ») restées sans épisode
      supprimées ; les autres fiches vides sont seulement signalées ;
    - segments.db (si `sdb`) : on oublie l'analyse audio croisée entre films ;
    - garde-fou : au-delà de `_FAKE_MAX_DELETE` épisodes, la règle est jugée
      folle → rien n'est écrit (rapport `refuse`).
    """
    found = find_fake_series(conn, film_roots, series_roots)
    eps = found["episodes"]
    rep = {"episodes": len(eps),
           "par_raison": dict(Counter(e[2] for e in eps)),
           "par_racine": dict(Counter(os.path.splitdrive(e[0])[0] for e in eps)),
           "series_supprimees": len(found["shows"]),
           "series_vides_preexistantes": found["shows_vides_preexistants"],
           "gardees": found.get("gardees", {}),
           "donnees_rapatriees": 0, "segments_oublies": {},
           "exemples": [{"serie": e[1], "fichier": e[0], "raison": e[2]} for e in eps[:10]]}
    if not dry and len(eps) > _FAKE_MAX_DELETE:
        rep["refuse"] = ("%d épisodes à supprimer (> %d) : règle suspecte, rien écrit"
                         % (len(eps), _FAKE_MAX_DELETE))
        log("fausses séries : " + rep["refuse"])
        return rep
    for e in eps:
        if e[2] == "fantome_annee" and e[3]:
            rep["donnees_rapatriees"] += _move_user_data(conn, e[0], e[3], dry)
    shows = list(found["shows"])
    if drop_empty_shows:
        shows += found["shows_vides_preexistants"]
    if not dry:
        paths = [e[0] for e in eps]
        for i in range(0, len(paths), 400):
            chunk = paths[i:i + 400]
            conn.execute("DELETE FROM episodes WHERE file_path IN (%s)"
                         % ",".join("?" * len(chunk)), chunk)
        for i in range(0, len(shows), 400):
            chunk = shows[i:i + 400]
            conn.execute("DELETE FROM tv_shows WHERE show_key IN (%s)"
                         % ",".join("?" * len(chunk)), chunk)
        conn.commit()
    if sdb is not None and eps:
        try:
            rep["segments_oublies"] = sdb.drop_audiofp_rows([e[0] for e in eps], dry=dry)
        except Exception as ex:
            rep["segments_oublies"] = {"erreur": str(ex)}
    if eps:
        log("%d épisode(s) qui sont des films, %d fausse(s) série(s)%s"
            % (len(eps), len(found["shows"]), " (simulation)" if dry else " supprimés"))
    return rep


# ══════════════════════════════════════════════════════════════════════════════
#  SÉRIES
# ══════════════════════════════════════════════════════════════════════════════
def reanalyze_series(cache, roots, dry=False, log=lambda m: None,
                     check_readable=False) -> dict:
    rep = {"sur_disque": 0, "en_base": 0, "reaffiches": 0, "masques": 0,
           "fusionnes": 0, "progressions_recuperees": 0, "racines_ignorees": [],
           "racines_illisibles": [], "illisibles_masques": 0, "exemples": []}

    roots = reachable_roots(roots)
    if not roots:
        log("aucune racine séries joignable — rien touché")
        return rep

    present = walk_roots(roots, VIDEO_EXTS)
    from app.core import mixed_library
    present = {k: v for k, v in present.items()
               if not mixed_library.is_mixed_file(v[0]) or mixed_library.file_kind(v[0]) == "episode"}
    rep["sur_disque"] = len(present)
    conn = cache._conn()

    # ── Phase 0 : films pris pour des épisodes (fausses séries « 2014 »…) ────
    try:
        from app.core.scanner import NETWORK_SHARES as _film_roots
    except Exception:
        _film_roots = []
    try:
        rep["fausses_series"] = purge_fake_series(conn, _film_roots, roots, dry=dry,
                                                  log=log, sdb=_sdb())
    except Exception as e:
        log("fausses séries : %s" % e)

    rows = conn.execute(
        "SELECT file_path, show_key, season_number, episode_number, title, "
        "COALESCE(missing,0) AS m FROM episodes"
    ).fetchall()
    rep["en_base"] = len(rows)

    suspect = _suspect_roots([r["file_path"] for r in rows], present, roots)
    rep["racines_ignorees"] = sorted(suspect)
    for root, (n, ko) in unreadable_roots(present, roots).items():
        nb = sum(1 for r in rows if _under_any(r["file_path"], [root]))
        rep["racines_illisibles"].append({"racine": root, "testes": n, "fiches": nb})
        log("DONNÉES ILLISIBLES sur %s (%d/%d testés) — %d épisodes concernés"
            % (root, ko, n, nb))

    def usable(path):
        return _under_any(path, roots) and not _under_any(path, suspect)

    alive, dead = [], []
    for r in rows:
        (alive if _norm(r["file_path"]) in present else dead).append(r)

    for r in alive:
        if r["m"]:
            rep["reaffiches"] += 1
            if not dry:
                _set_missing(conn, "episodes", r["file_path"], False)

    # Pour un épisode la clé naturelle n'est pas un tmdb_id mais le triplet
    # (série, saison, épisode).
    alive_key = {}
    for r in alive:
        alive_key.setdefault(
            (r["show_key"], r["season_number"], r["episode_number"]), r["file_path"])

    for r in dead:
        if not usable(r["file_path"]):
            continue
        keep_path = alive_key.get(
            (r["show_key"], r["season_number"], r["episode_number"]))
        if keep_path:
            moved = _move_user_data(conn, r["file_path"], keep_path, dry)
            rep["fusionnes"] += 1
            rep["progressions_recuperees"] += moved
            if len(rep["exemples"]) < 15:
                rep["exemples"].append({
                    "titre": "%s S%02dE%02d" % (r["show_key"], r["season_number"] or 0,
                                                r["episode_number"] or 0),
                    "fantome": os.path.basename(r["file_path"]),
                    "garde": os.path.basename(keep_path),
                    "donnees_recuperees": moved,
                })
            if not dry:
                _set_missing(conn, "episodes", r["file_path"], True)
        elif not r["m"]:
            rep["masques"] += 1
            if not dry:
                _set_missing(conn, "episodes", r["file_path"], True)
    if not dry:
        conn.commit()

    if check_readable:
        rep["illisibles_masques"] = _check_readable(
            conn, "episodes", alive, present, usable, dry, log)

    # ── Phase 6 : segments.db suit les chemins (intro / générique) ───────────
    # Après une migration de partages, les segments restaient accrochés aux
    # anciens chemins (\\192.168.1.50\Series1…) : plus de bouton « Passer
    # l'intro » ni de carte « Épisode suivant » au bon moment, et ré-analyse
    # audio complète. On les recolle aux vrais fichiers (chemin relatif + taille).
    sdb = _sdb()
    if sdb is not None:
        try:
            known = {r[0] for r in conn.execute(
                "SELECT file_path FROM episodes WHERE COALESCE(missing,0)=0")}
            known |= {r[0] for r in conn.execute(
                "SELECT file_path FROM movies WHERE COALESCE(missing,0)=0")}
            rep["segments"] = sdb.remap_orphans(present, known, dry=dry,
                                                purge=False, log=log)
        except Exception as e:
            log("segments : %s" % e)
    return rep


def _sdb():
    """Base des segments (None si indisponible : la réanalyse n'en dépend pas)."""
    try:
        from app.core.segments_db import get_segments_db
        return get_segments_db()
    except Exception:
        return None


# ══════════════════════════════════════════════════════════════════════════════
#  MUSIQUE
# ══════════════════════════════════════════════════════════════════════════════
def reanalyze_music(music_db: str, dry=False, log=lambda m: None) -> dict:
    """Pistes et clips : on MASQUE (drapeau réversible), on ne supprime jamais —
    les playlists référencent les id des pistes."""
    rep = {"pistes_en_base": 0, "pistes_masquees": 0, "pistes_reaffichees": 0,
           "clips_en_base": 0, "clips_masques": 0, "clips_reaffiches": 0,
           "racines_ignorees": []}
    if not os.path.exists(music_db):
        log("music.db absent — musique ignorée")
        return rep

    conn = sqlite3.connect(music_db)
    conn.row_factory = sqlite3.Row

    for table, exts, k_base, k_hide, k_show in (
        ("tracks", AUDIO_EXTS, "pistes_en_base", "pistes_masquees", "pistes_reaffichees"),
        ("videos", VIDEO_EXTS, "clips_en_base", "clips_masques", "clips_reaffiches"),
    ):
        try:
            rows = conn.execute("SELECT id, path, COALESCE(missing,0) AS m "
                                "FROM %s" % table).fetchall()
        except sqlite3.OperationalError:
            _ensure_missing_column(conn, table)
            rows = conn.execute("SELECT id, path, COALESCE(missing,0) AS m "
                                "FROM %s" % table).fetchall()
        rep[k_base] = len(rows)
        if not rows:
            continue
        _ensure_missing_column(conn, table)

        # Les pistes vivent sur des disques LOCAUX (J:\, O:\). Si le disque n'est
        # pas monté, tout paraîtrait disparu → on saute cette racine entièrement.
        drives = {os.path.splitdrive(r["path"])[0] for r in rows if r["path"]}
        offline = {d for d in drives if d and not os.path.exists(d + os.sep)}
        if offline:
            rep["racines_ignorees"].extend(sorted(offline))
            log("disque(s) musique hors ligne, ignoré(s) : %s" % ", ".join(sorted(offline)))

        hide, show = [], []
        for r in rows:
            p = r["path"] or ""
            if os.path.splitdrive(p)[0] in offline:
                continue
            here = os.path.exists(p)
            if here and r["m"]:
                show.append(r["id"])
            elif not here and not r["m"]:
                hide.append(r["id"])
        rep[k_hide] = len(hide)
        rep[k_show] = len(show)
        if not dry:
            for ids, val in ((hide, 1), (show, 0)):
                for i in range(0, len(ids), 400):
                    chunk = ids[i:i + 400]
                    conn.execute(
                        "UPDATE %s SET missing=? WHERE id IN (%s)"
                        % (table, ",".join("?" * len(chunk))), [val] + chunk)
            conn.commit()
    conn.close()
    return rep


# ══════════════════════════════════════════════════════════════════════════════
#  Orchestration
# ══════════════════════════════════════════════════════════════════════════════
def _slim_movies_backup(path) -> None:
    """Allège la COPIE de movies.db : la table `images` (affiches/fonds en BLOB,
    ~1,6 Go) n'est qu'un cache re-téléchargeable depuis TMDB — la garder faisait
    peser chaque sauvegarde ~1,85 Go (3 gardées = 5,5 Go). On la vide sur la copie,
    on remet images_cached=0 (une base restaurée re-télécharge ses images d'elle-même),
    puis VACUUM pour rendre la place. La base VIVANTE n'est jamais touchée. En cas
    d'échec, la copie complète est gardée telle quelle (sauvegarde plus lourde, mais
    toujours valable)."""
    try:
        d = sqlite3.connect(str(path), timeout=30)
    except Exception:
        return
    try:
        if not _table_exists(d, "images"):
            return
        with d:
            d.execute("DELETE FROM images")
            if _table_exists(d, "movies") and _table_has_column(d, "movies", "images_cached"):
                d.execute("UPDATE movies SET images_cached=0")
        # Fichier autonome (pas de -wal à côté) puis compactage.
        try:
            d.execute("PRAGMA journal_mode=DELETE")
        except sqlite3.Error:
            pass
        d.execute("VACUUM")
    except Exception as exc:
        print(f"[sauvegarde] allegement de movies.db impossible ({exc}) : copie complete gardee",
              flush=True)
    finally:
        try:
            d.close()
        except Exception:
            pass


def backup_dbs(extra=(), only=None, keep_images: bool = False) -> str:
    """Copie de sûreté des bases AVANT toute écriture. La réanalyse fusionne et
    supprime des lignes fantômes : on veut pouvoir revenir en arrière.
    `extra` : bases supplémentaires (ex. "segments.db", ~1 Go, seulement quand
    on y écrit). `only` : remplace la liste par défaut (ex. ("segments.db",)
    pour une réparation qui n'écrit que là).
    Sur la COPIE de movies.db, la table `images` (cache d'affiches) est vidée puis
    compactée (~1,85 Go → quelques centaines de Mo) ; keep_images=True pour une copie
    intégrale. ⚠️ Restaurer cette copie = les images se re-téléchargent (TMDB)."""
    import shutil
    from datetime import datetime
    cdir = _APP_DIR / "cache"
    dest = cdir / ("_sauvegarde_reanalyse_" + datetime.now().strftime("%Y%m%d_%H%M%S"))
    dest.mkdir(parents=True, exist_ok=True)
    names = tuple(only) if only else ("movies.db", "users.db", "music.db") + tuple(extra or ())
    for name in names:
        src = cdir / name
        if not src.exists():
            continue
        # sqlite3.backup() plutôt qu'une copie brute : la base est en WAL et
        # peut être écrite au même moment par le serveur.
        try:
            s = sqlite3.connect(str(src))
            d = sqlite3.connect(str(dest / name))
            with d:
                s.backup(d)
            d.close(); s.close()
        except Exception:
            shutil.copy2(str(src), str(dest / name))
        if name == "movies.db" and not keep_images:
            _slim_movies_backup(dest / name)
    return str(dest)


def deep_rescan(cache, tmdb, *, kinds=("movies", "series", "music"),
                dry=False, check_readable=False, progress=None) -> dict:
    """Réanalyse complète. `progress(phase, detail)` est appelé à chaque étape."""
    def log(m):
        if progress:
            progress(_cur["phase"], str(m))

    _cur = {"phase": "démarrage"}
    out = {"dry_run": bool(dry), "films": {}, "series": {}, "musique": {},
           "sauvegarde": "", "erreurs": []}

    if not dry:
        if progress:
            progress("sauvegarde", "copie des bases avant écriture…")
        try:
            # segments.db n'est écrite que par la phase séries (recollage).
            out["sauvegarde"] = backup_dbs(
                extra=("segments.db",) if "series" in kinds else ())
        except Exception as e:
            out["erreurs"].append("sauvegarde: %s" % e)

    if "movies" in kinds:
        _cur["phase"] = "films"
        if progress:
            progress("films", "inventaire…")
        try:
            from app.core.scanner import movie_scan_roots
            out["films"] = reanalyze_movies(cache, tmdb, movie_scan_roots(), dry=dry,
                                            log=log, check_readable=check_readable)
        except Exception as e:
            out["erreurs"].append("films: %s" % e)

    if "series" in kinds:
        _cur["phase"] = "séries"
        if progress:
            progress("séries", "inventaire…")
        try:
            from app.core.series_scanner import SERIES_SHARES
            out["series"] = reanalyze_series(cache, SERIES_SHARES, dry=dry,
                                             log=log, check_readable=check_readable)
        except Exception as e:
            out["erreurs"].append("séries: %s" % e)

    if "music" in kinds:
        _cur["phase"] = "musique"
        if progress:
            progress("musique", "inventaire…")
        try:
            out["musique"] = reanalyze_music(str(_APP_DIR / "cache" / "music.db"),
                                             dry=dry, log=log)
        except Exception as e:
            out["erreurs"].append("musique: %s" % e)

    if progress:
        progress("terminé", "")
    return out
