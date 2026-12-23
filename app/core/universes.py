# -*- coding: utf-8 -*-
"""
Univers / sagas — films ET séries reliés (contrat C7).

Deux sources fusionnées :
  • univers CURÉS : app/data/universes.json, produit par scripts/build_universes.py
    (MCU complet avec séries Disney+, Star Wars, DC, Terre du Milieu…), ordre de
    SORTIE + ordre CHRONOLOGIQUE quand il a un sens ;
  • univers AUTOMATIQUES : la collection TMDB (belongs_to_collection) de CHAQUE film
    de la bibliothèque. Une collection dont tous les volets SORTIS figurent déjà dans
    un univers curé n'est pas dupliquée (« Avengers » est dans le MCU, etc.).

Rien ici ne bloque une requête sur TMDB : les définitions sont servies depuis la
mémoire (ou l'ancienne version, « stale-while-revalidate ») pendant qu'un fil de
fond les reconstruit — d'abord depuis le cache disque api_cache (≈ 1 s), puis en
complétant par le réseau ce qui manque.

L'état PAR COMPTE (en biblio, vu, progression, demandé) est calculé à chaque appel
à partir d'un index de la bibliothèque mémoïsé 30 s et des tables users.db du compte.

Le module ne connaît pas server.py : server.py lui passe ses accès via configure()
(get_cache, get_tmdb, get_user_db, valid_paths, is_finished).
"""
from __future__ import annotations

import datetime as _dt
import json
import re
import threading
import time
from pathlib import Path

DATA_PATH = Path(__file__).resolve().parent.parent / "data" / "universes.json"

DEFS_TTL_OK = 24 * 3600        # définitions complètes : reconstruites une fois par jour
DEFS_TTL_PARTIAL = 30 * 60     # une collection n'a pas répondu : on réessaie vite
LIB_TTL = 30.0                 # index bibliothèque (suit un scan en ≤ 30 s)
MIN_COLLECTION_PARTS = 2       # une « collection » d'un seul film n'est pas une saga

_REQ_STATUS = {"pending": "pending", "accepted": "accepted", "added": "accepted",
               "refused": "refused", "not_found": "refused", "rejected": "refused"}

_hooks: dict = {}


def configure(**hooks) -> None:
    """Branche les accès du serveur : get_cache, get_tmdb, get_user_db (callables),
    valid_paths (callable → set de chemins en minuscules, vide si pas encore calculé),
    is_finished(fp, pos, dur) → bool (règle unique C4)."""
    _hooks.update(hooks)


def _h(name):
    fn = _hooks.get(name)
    if fn is None:
        raise RuntimeError(f"universes: accès '{name}' non configuré")
    return fn


def _today() -> str:
    return _dt.date.today().isoformat()


def _log(msg: str) -> None:
    """Journal console en ASCII (console cp1252 : un caractère exotique dans un message
    d'exception ne doit jamais faire échouer la requête qui l'écrit)."""
    try:
        print(msg.encode("ascii", "backslashreplace").decode("ascii"), flush=True)
    except Exception:
        pass


# ══════════════════════════════════════════════════════════════════════════════
#  Définitions (curées + collections)
# ══════════════════════════════════════════════════════════════════════════════
_defs: dict | None = None          # {"ts", "ttl", "mtime", "list", "by_id", "index"}
_defs_lock = threading.Lock()
_building = threading.Event()
_build_lock = threading.Lock()


def _load_curated() -> tuple[list, float]:
    """Univers curés du JSON (liste vide si le fichier manque/est illisible)."""
    try:
        mtime = DATA_PATH.stat().st_mtime
        data = json.loads(DATA_PATH.read_text(encoding="utf-8"))
    except Exception as e:
        _log(f"[univers] universes.json illisible : {e}")
        return [], 0.0
    out = []
    for u in data.get("universes") or []:
        entries = []
        for e in u.get("entries") or []:
            if not e.get("tmdb_id"):
                continue
            entries.append({
                "key": e.get("key") or str(e["tmdb_id"]),
                "tmdb_id": int(e["tmdb_id"]),
                "media_type": "tv" if e.get("media_type") == "tv" else "movie",
                "season": e.get("season") or None,
                "title": e.get("title") or "",
                "year": int(e.get("year") or 0),
                "date": e.get("date") or "",
                "poster_path": e.get("poster_path") or "",
                "backdrop_path": e.get("backdrop_path") or "",
                "overview": e.get("overview") or "",
                "label": e.get("label") or "",
            })
        if not entries:
            continue
        chrono = None
        keys = [x["key"] for x in entries]
        if u.get("chronological"):
            pos = {k: i for i, k in enumerate(keys)}
            chrono = [pos[k] for k in u["chronological"] if k in pos]
            chrono += [i for i in range(len(entries)) if i not in set(chrono)]
            if chrono == list(range(len(entries))):
                chrono = None                # identique à la sortie : pas d'onglet inutile
        out.append({
            "id": str(u["id"]), "name": u.get("name") or str(u["id"]), "kind": "curated",
            "logo_emoji": u.get("emoji") or "🎬",
            "poster_path": u.get("poster_path") or entries[0]["poster_path"],
            "backdrop_path": u.get("backdrop_path") or entries[0]["backdrop_path"],
            "entries": entries, "chrono": chrono,
        })
    return out, mtime


def _clean_collection_name(name: str) -> str:
    n = (name or "").strip()
    n = re.sub(r"\s*[-–—:]\s*(la\s+)?saga$", "", n, flags=re.I)
    n = re.sub(r"\s*\((la\s+)?saga\)$", "", n, flags=re.I)
    n = re.sub(r"^(la\s+)?saga\s+", "", n, flags=re.I)
    n = re.sub(r"\s+collection$", "", n, flags=re.I)
    return n.strip() or (name or "").strip()


def _cached_json(cache, tmdb, endpoint: str):
    """Réponse TMDB lue UNIQUEMENT dans api_cache (même clé que tmdb._get), sans réseau."""
    try:
        row = cache.get_api_cache_row(tmdb.cache_key(endpoint))
        return json.loads(row[0]) if row else None
    except Exception:
        return None


# ── Réponses 404 de TMDB (collection supprimée/fusionnée, film retiré) ────────
# tmdb._get renvoie None AUSSI BIEN pour un 404 que pour une panne réseau sans
# copie en cache. Sans mémoire, une collection disparue de TMDB rendait CHAQUE
# reconstruction « incomplète » → nouvel essai (et nouvel appel TMDB) en boucle,
# à chaque invalidation. On vérifie donc le code HTTP une fois, et un vrai 404 est
# retenu comme « absent » (mémoire + api_cache, survit au redémarrage) : il ne
# rend plus les définitions incomplètes et n'est plus redemandé avant 7 jours.
MISSING_TTL = 7 * 24 * 3600
_missing_mem: dict = {}            # endpoint -> epoch du 404 constaté (0 = inconnu)


def _missing_key(endpoint: str) -> str:
    return "univ:404:" + endpoint


def _known_missing(cache, endpoint: str) -> bool:
    ts = _missing_mem.get(endpoint)
    if ts is None:
        try:
            row = cache.get_api_cache_row(_missing_key(endpoint))
            ts = float(row[1] or 0) if row else 0.0
        except Exception:
            ts = 0.0
        _missing_mem[endpoint] = ts
    return ts > 0 and time.time() - ts < MISSING_TTL


def _remember_missing(cache, endpoint: str) -> None:
    _missing_mem[endpoint] = time.time()
    try:
        cache.set_api_cache(_missing_key(endpoint), json.dumps({"status": 404}))
    except Exception:
        pass


def _answers_404(tmdb, endpoint: str) -> bool:
    """TMDB répond-il VRAIMENT 404 pour cet endpoint ? (False si réseau KO / 5xx /
    client sans session : dans le doute, on retentera plus tard.)"""
    sess = getattr(tmdb, "_session", None)
    if sess is None:
        return False
    try:
        from app.api.tmdb import BASE_URL
        r = sess.get(f"{BASE_URL}/{endpoint}", params={"language": "fr-FR"}, timeout=8)
        return r.status_code == 404
    except Exception:
        return False


def _fetch_or_missing(cache, tmdb, endpoint: str, fetch):
    """(données | None, absent_sur_tmdb: bool) — réseau autorisé."""
    if _known_missing(cache, endpoint):
        return None, True
    try:
        data = fetch()
    except Exception:
        data = None
    if data:
        return data, False
    if _answers_404(tmdb, endpoint):
        _remember_missing(cache, endpoint)
        _log(f"[univers] {endpoint} : 404 TMDB, retenu comme absent (7 j)")
        return None, True
    return None, False


def _library_movie_ids(cache) -> list:
    try:
        return [int(r[0]) for r in cache._conn().execute(
            "SELECT DISTINCT tmdb_id FROM movies WHERE tmdb_id>0 AND file_path!='' "
            "AND COALESCE(missing,0)=0").fetchall()]
    except Exception:
        return []


def _build_collections(curated: list, network: bool) -> tuple[list, bool]:
    """Univers automatiques depuis les collections TMDB des films de la bibliothèque.
    network=False : cache disque seulement (instantané). Renvoie (univers, complet?)."""
    cache, tmdb = _h("get_cache")(), _h("get_tmdb")()
    today = _today()
    covered = {e["tmdb_id"] for u in curated for e in u["entries"] if e["media_type"] == "movie"}
    complete = True
    coll_ids: dict = {}                      # collection_id -> nom (repli)
    for tid in _library_movie_ids(cache):
        det = _cached_json(cache, tmdb, f"movie/{tid}")
        if det is None and network:
            det, gone = _fetch_or_missing(cache, tmdb, f"movie/{tid}",
                                          lambda: tmdb.get_details(tid))
            if det is None and not gone:     # hors ligne : sa collection manque
                complete = False             # peut-être → nouvel essai dans 30 min, pas 24 h
        if det is None:                      # ne bloque pas les autres collections
            continue                         # (404 retenu : film retiré de TMDB, rien à attendre)
        bc = det.get("belongs_to_collection") or {}
        if bc.get("id"):
            coll_ids.setdefault(int(bc["id"]), bc.get("name") or "")
    out = []
    for cid, fallback_name in coll_ids.items():
        data = _cached_json(cache, tmdb, f"collection/{cid}")
        gone = False
        if data is None and network:
            data, gone = _fetch_or_missing(cache, tmdb, f"collection/{cid}",
                                           lambda: tmdb.get_collection(cid))
        elif data is None:
            gone = _known_missing(cache, f"collection/{cid}")
        if not data:
            if not gone:                     # 404 retenu ≠ incomplet : pas de boucle de
                complete = False             # reconstruction pour une collection disparue
            continue
        parts = [p for p in (data.get("parts") or []) if p.get("id")]
        parts.sort(key=lambda p: (p.get("release_date") or "9999-99-99", p.get("title") or ""))
        if len(parts) < MIN_COLLECTION_PARTS:
            continue
        released = [p for p in parts if (p.get("release_date") or "") and p["release_date"] <= today]
        if released and all(int(p["id"]) in covered for p in released):
            continue                         # déjà entièrement dans un univers curé
        entries = []
        for p in parts:
            rd = p.get("release_date") or ""
            entries.append({
                "key": str(p["id"]), "tmdb_id": int(p["id"]), "media_type": "movie",
                "season": None, "title": p.get("title") or p.get("original_title") or "",
                "year": int(rd[:4]) if rd[:4].isdigit() else 0, "date": rd,
                "poster_path": p.get("poster_path") or "",
                "backdrop_path": p.get("backdrop_path") or "",
                "overview": (p.get("overview") or "").strip(), "label": "",
            })
        out.append({
            "id": f"collection-{cid}", "name": _clean_collection_name(data.get("name") or fallback_name),
            "kind": "collection", "logo_emoji": "🎬",
            "poster_path": data.get("poster_path") or entries[0]["poster_path"],
            "backdrop_path": data.get("backdrop_path") or entries[-1]["backdrop_path"],
            "entries": entries, "chrono": None,
        })
    return out, complete


def _publish(curated: list, collections: list, mtime: float, ttl: float) -> dict:
    global _defs
    lst = curated + collections
    index: dict = {}
    for u in lst:
        seen = set()
        n = len(u["entries"])
        for i, e in enumerate(u["entries"]):
            k = (e["media_type"], e["tmdb_id"])
            if k in seen:                    # série découpée en saisons : 1ʳᵉ position
                continue
            seen.add(k)
            index.setdefault(k, []).append((u["id"], i + 1, n))
    d = {"ts": time.time(), "ttl": ttl, "mtime": mtime, "list": lst,
         "by_id": {u["id"]: u for u in lst}, "index": index}
    _defs = d
    return d


def _rebuild_bg() -> None:
    """Fil de fond : cache disque d'abord (publié tout de suite), puis réseau."""
    with _build_lock:                        # test-et-pose atomique : un seul fil à la fois
        if _building.is_set():
            return
        _building.set()

    def run():
        try:
            curated, mtime = _load_curated()
            try:
                cols, _ = _build_collections(curated, network=False)
                prev = _defs
                # On ne remplace pas un index complet par une version réduite (cache vide).
                if prev is None or len(cols) >= sum(1 for u in prev["list"] if u["kind"] == "collection"):
                    _publish(curated, cols, mtime, 0.0)
            except Exception as e:
                _log(f"[univers] collections (cache) : {e}")
            cols, complete = _build_collections(curated, network=True)
            _publish(curated, cols, mtime, DEFS_TTL_OK if complete else DEFS_TTL_PARTIAL)
            _log(f"[univers] {len(curated)} cures + {len(cols)} collections"
                 + ("" if complete else " (incomplet, nouvel essai dans 30 min)"))
        except Exception as e:
            _log(f"[univers] reconstruction echouee : {e}")
            if _defs is not None:
                _defs["ttl"] = DEFS_TTL_PARTIAL
                _defs["ts"] = time.time()
        finally:
            _building.clear()

    threading.Thread(target=run, name="universes-build", daemon=True).start()


def definitions() -> dict:
    """Définitions courantes, JAMAIS bloquantes sur TMDB. Premier appel : les univers
    curés (lecture du JSON) tout de suite, les collections arrivent en fond."""
    d = _defs
    if d is None:
        with _defs_lock:
            d = _defs
            if d is None:
                curated, mtime = _load_curated()
                d = _publish(curated, [], mtime, 0.0)
        _rebuild_bg()
        return d
    try:
        mtime = DATA_PATH.stat().st_mtime
    except OSError:
        mtime = d["mtime"]
    if mtime != d["mtime"]:                   # JSON régénéré : curés rechargés tout de suite
        with _defs_lock:
            if _defs is d:
                curated, _ = _load_curated()
                cols = [u for u in d["list"] if u["kind"] == "collection"]
                d = _publish(curated, cols, mtime, 0.0)
        _rebuild_bg()
    elif time.time() - d["ts"] > d["ttl"]:
        _rebuild_bg()                         # sert l'ancienne version pendant ce temps
    return d


def invalidate() -> None:
    """Force une reconstruction au prochain appel (après un scan, une réanalyse…)."""
    d = _defs
    if d is not None:
        d["ttl"] = 0.0


# ══════════════════════════════════════════════════════════════════════════════
#  Index de la bibliothèque (mémoïsé 30 s)
# ══════════════════════════════════════════════════════════════════════════════
_lib_memo: list = [0.0, None]
_lib_lock = threading.Lock()


def _library() -> dict:
    memo = _lib_memo
    if memo[1] is not None and time.time() - memo[0] <= LIB_TTL:
        return memo[1]
    with _lib_lock:
        if memo[1] is not None and time.time() - memo[0] <= LIB_TTL:
            return memo[1]
        conn = _h("get_cache")()._conn()
        try:
            vp = _h("valid_paths")() or set()
        except Exception:
            vp = set()

        def live(fp: str, missing) -> bool:
            if not fp:
                return False
            return fp.lower() in vp if vp else not missing

        movies: dict = {}                     # tmdb_id -> [file_path…] (présents)
        for r in conn.execute("SELECT file_path, tmdb_id, COALESCE(missing,0) AS missing "
                              "FROM movies WHERE tmdb_id>0 AND file_path!='' "
                              "ORDER BY file_path").fetchall():
            if live(r["file_path"], r["missing"]):
                movies.setdefault(int(r["tmdb_id"]), []).append(r["file_path"])
        shows: dict = {}                      # tmdb_id -> [show_key…]
        for r in conn.execute("SELECT show_key, tmdb_id FROM tv_shows WHERE tmdb_id>0").fetchall():
            shows.setdefault(int(r["tmdb_id"]), []).append(r["show_key"])
        wanted = {k for ks in shows.values() for k in ks}
        eps: dict = {}                        # show_key -> [(S, E, file_path)…] (présents)
        # Un fichier présent dans `movies` reste un FILM (pseudo-séries « ::2015 »).
        movie_paths = {fp for fps in movies.values() for fp in fps}
        for r in conn.execute("SELECT show_key, season_number, episode_number, file_path, "
                              "COALESCE(missing,0) AS missing FROM episodes "
                              "WHERE file_path IS NOT NULL AND file_path!=''").fetchall():
            sk = r["show_key"]
            if sk not in wanted or r["file_path"] in movie_paths:
                continue
            if live(r["file_path"], r["missing"]):
                eps.setdefault(sk, []).append((int(r["season_number"] or 0),
                                               int(r["episode_number"] or 0), r["file_path"]))
        lib = {"movies": movies, "shows": shows, "eps": eps}
        memo[0], memo[1] = time.time(), lib
        return lib


# ══════════════════════════════════════════════════════════════════════════════
#  État PAR COMPTE
# ══════════════════════════════════════════════════════════════════════════════
class _UserState:
    """Vus / progressions / demandes d'UN compte, lus une fois par requête."""

    def __init__(self, uid):
        self.uid = uid
        self.watched: set = set()
        self.progress: dict = {}
        self.requests: dict = {}
        self._fin = _hooks.get("is_finished")
        if uid is None:
            return
        udb = _h("get_user_db")()
        try:
            self.watched = udb.watched_paths(uid)
        except Exception:
            pass
        try:
            self.progress = {r["file_path"]: r for r in udb.progress_rows(uid)}
        except Exception:
            pass
        try:
            # list_requests : plus récentes d'abord → la 1ʳᵉ vue par titre l'emporte.
            # Clé (type, tmdb_id) → {saison demandée (0 = titre entier): statut}.
            for r in udb.list_requests(uid):
                mt = "movie" if (r.get("media_type") or "movie") == "movie" else "tv"
                k = (mt, int(r.get("tmdb_id") or 0))
                st = _REQ_STATUS.get(r.get("status") or "")
                season = int(r.get("season") or 0) if mt == "tv" else 0
                if k[1] and st:
                    self.requests.setdefault(k, {}).setdefault(season, st)
        except Exception:
            pass

    def requested(self, e: dict):
        """Statut de demande d'une entrée. Une entrée « saison n » ne reprend que la
        demande de CETTE saison ou du titre entier (demander Loki S2 ne marque pas S1)."""
        by_season = self.requests.get((e["media_type"], e["tmdb_id"]))
        if not by_season:
            return None
        try:
            if e.get("season"):
                return by_season.get(int(e["season"])) or by_season.get(0)
            return by_season.get(0) or next(iter(by_season.values()))
        except Exception:
            return None

    def finished(self, fp: str) -> bool:
        p = self.progress.get(fp)
        if not p or not self._fin:
            return False
        try:
            return bool(self._fin(fp, p.get("position"), p.get("duration")))
        except Exception:
            return False

    def ep_seen(self, fp: str) -> bool:
        return fp in self.watched or self.finished(fp)


def _entry_state(e: dict, lib: dict, st: _UserState) -> dict:
    out = {"in_library": False, "file_path": None, "show_key": None, "watched": False,
           "progress": 0.0, "finished": False,
           "requested": st.requested(e)}
    if e["media_type"] == "movie":
        fps = lib["movies"].get(e["tmdb_id"]) or []
        if not fps:
            return out
        out["in_library"] = True
        watched = any(fp in st.watched for fp in fps)
        # Copie de référence : celle dont la progression est la plus récente, sinon la 1ʳᵉ.
        best, best_ts = fps[0], -1
        for fp in fps:
            p = st.progress.get(fp)
            if p and int(p.get("updated_at") or 0) > best_ts:
                best, best_ts = fp, int(p.get("updated_at") or 0)
        out["file_path"] = best
        fin = watched or any(st.finished(fp) for fp in fps)
        p = st.progress.get(best) or {}
        pos, dur = float(p.get("position") or 0), float(p.get("duration") or 0)
        prog = 1.0 if fin else (min(1.0, pos / dur) if dur > 0 else 0.0)
        out.update(watched=bool(fin), finished=bool(fin), progress=round(prog, 3))
        return out
    keys = lib["shows"].get(e["tmdb_id"]) or []
    season = e.get("season")
    slots: dict = {}
    per_key: dict = {}
    for sk in keys:
        for s, ep, fp in lib["eps"].get(sk) or []:
            if season is not None:
                if s != season:
                    continue
            elif s <= 0:                      # série entière : spéciaux exclus
                continue
            per_key[sk] = per_key.get(sk, 0) + 1
            slots[(s, ep)] = slots.get((s, ep), False) or st.ep_seen(fp)
    if not slots:
        return out
    seen = sum(1 for v in slots.values() if v)
    done = seen == len(slots)
    out.update(in_library=True, show_key=max(per_key, key=per_key.get),
               watched=done, finished=done, progress=round(seen / len(slots), 3))
    return out


def _released(e: dict, today: str) -> bool:
    return bool(e["date"]) and e["date"] <= today


def _summary(u: dict, lib: dict, st: _UserState, today: str) -> dict:
    total = in_lib = watched = upcoming = 0
    for e in u["entries"]:
        if not _released(e, today):
            upcoming += 1
            continue
        total += 1
        s = _entry_state(e, lib, st)
        in_lib += 1 if s["in_library"] else 0
        watched += 1 if s["watched"] else 0
    return {
        "id": u["id"], "name": u["name"], "kind": u["kind"],
        "backdrop_path": u["backdrop_path"], "poster_path": u["poster_path"],
        "logo_emoji": u["logo_emoji"],
        "orders": ["release", "chronological"] if u["chrono"] else ["release"],
        "counts": {"total": total, "in_library": in_lib, "watched": watched,
                   "upcoming": upcoming},
    }


# ══════════════════════════════════════════════════════════════════════════════
#  API publique (routes C7)
# ══════════════════════════════════════════════════════════════════════════════
def list_universes(uid) -> list:
    """GET /api/universes — ceux dont on possède le plus d'entrées d'abord."""
    d, lib, st, today = definitions(), _library(), _UserState(uid), _today()
    out = [_summary(u, lib, st, today) for u in d["list"]]
    out = [u for u in out if u["counts"]["total"] > 0 or u["kind"] == "curated"]
    out.sort(key=lambda u: (-u["counts"]["in_library"], u["kind"] != "curated",
                            -u["counts"]["total"], u["name"].lower()))
    return out


def get_universe(uid_univ: str, uid, order: str = "release") -> dict | None:
    """GET /api/universes/<id>?order=release|chronological (None si inconnu)."""
    d = definitions()
    u = d["by_id"].get(uid_univ)
    if u is None:
        return None
    lib, st, today = _library(), _UserState(uid), _today()
    orders = ["release", "chronological"] if u["chrono"] else ["release"]
    if order not in orders:
        order = "release"
    idx = u["chrono"] if order == "chronological" else range(len(u["entries"]))
    entries = []
    for pos, i in enumerate(idx, 1):
        e = u["entries"][i]
        s = _entry_state(e, lib, st)
        entries.append({
            "position": pos, "tmdb_id": e["tmdb_id"], "media_type": e["media_type"],
            "season": e["season"], "title": e["title"], "year": e["year"], "date": e["date"],
            "poster_path": e["poster_path"], "backdrop_path": e["backdrop_path"],
            "overview": e["overview"], "label": e["label"],
            "upcoming": not _released(e, today), **s,
        })
    summ = _summary(u, lib, st, today)
    # « Prochain à voir » : 1ʳᵉ entrée sortie, en biblio, pas encore vue (dans CET ordre).
    nxt = next((x["position"] for x in entries
                if x["in_library"] and not x["watched"] and not x["upcoming"]), None)
    return {"id": u["id"], "name": u["name"], "kind": u["kind"], "order": order,
            "orders": orders, "logo_emoji": u["logo_emoji"],
            "poster_path": u["poster_path"], "backdrop_path": u["backdrop_path"],
            "counts": summ["counts"], "next_position": nxt, "entries": entries}


def universes_for(tmdb_id: int, media_type: str = "movie") -> list:
    """GET /api/universes/for — univers contenant ce titre (position en ordre de sortie)."""
    mt = "tv" if media_type == "tv" else "movie"
    d = definitions()
    out = []
    for uid_univ, pos, total in d["index"].get((mt, int(tmdb_id)), []):
        u = d["by_id"].get(uid_univ)
        if u is not None:
            out.append({"id": uid_univ, "name": u["name"], "kind": u["kind"],
                        "position": pos, "total": total})
    out.sort(key=lambda x: (x["kind"] != "curated", x["total"]))
    return out


def saga_movie_lists() -> dict:
    """{nom d'univers: [tmdb_id des FILMS, ordre de sortie]} — chaînes TV « saga »."""
    today = _today()
    out: dict = {}
    for u in definitions()["list"]:
        ids, seen = [], set()
        for e in u["entries"]:
            if e["media_type"] != "movie" or e["tmdb_id"] in seen or not _released(e, today):
                continue
            seen.add(e["tmdb_id"])
            ids.append(e["tmdb_id"])
        if ids and u["name"] not in out:
            out[u["name"]] = ids
    return out
