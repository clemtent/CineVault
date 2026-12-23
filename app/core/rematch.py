# -*- coding: utf-8 -*-
"""« Relancer l'association » (admin, page Santé) : SIMULATION puis application.

1. `collect()` liste ce qu'il faut (ré)associer :
   - films et séries NON RECONNUS (tmdb_id = 0) encore présents ;
   - associations DOUTEUSES : films regroupés sous une même fiche TMDB alors que
     leurs noms n'ont rien à voir (11 films « …10.bits… » rattachés à « Harry Hill:
     New Bits & Greatest Hits » par un ancien parseur), films dont l'année du nom
     s'écarte de 2 ans ou plus de celle de la fiche (« Blade Runner 2049 (2017) »
     associé au Blade Runner de 1982), dossiers de séries partageant une fiche avec
     un autre dossier au nom différent (« Perdus » / « Lost in Space »).
2. `propose()` interroge TMDB avec le matcher v2 (app/core/matcher.py) — RIEN n'est
   écrit en base.
3. `apply_movie()` / `apply_series()` appliquent les choix VALIDÉS par l'admin
   (même effet que « Corriger » : les métadonnées TMDB changent, favoris, statut
   vu et progression restent attachés au fichier).
"""
from __future__ import annotations

import json
import os
import time

from app.core import matcher as M
from app.core.library_health import junk, split_path


def collect(conn, valid_paths=None, include_missing: bool = False, suspects: bool = True,
            reach=()) -> list:
    valid = valid_paths or set()
    reach_n = {(r or "").rstrip("\\").lower() for r in (reach or ())}

    def ok(p):
        return (not valid) or ((p or "").lower() in valid)

    items = []
    rows = conn.execute(
        "SELECT file_path, title, year, tmdb_id, poster_path, source_name, COALESCE(missing,0) AS mm "
        "FROM movies WHERE file_path IS NOT NULL AND file_path!=''").fetchall()
    present = [r for r in rows if not r["mm"] and ok(r["file_path"]) and not junk(r["file_path"])]

    def base(fp, disk=""):
        sp = split_path(fp)
        st = ""
        if sp["share"]:
            st = "online" if sp["share"].rstrip("\\").lower() in reach_n else "offline"
        return {"name": sp["name"], "folder": sp["folder"], "share": sp["share"],
                "disk": disk or sp["share_name"], "share_status": st}

    for r in rows:
        if int(r["tmdb_id"] or 0) or junk(r["file_path"]):
            continue
        if r["mm"] and not include_missing:
            continue
        if not r["mm"] and not ok(r["file_path"]):
            continue
        items.append({"kind": "movie", "key": r["file_path"], "section": "unmatched",
                      "missing": bool(r["mm"]), **base(r["file_path"], r["source_name"] or ""),
                      "current": None, "reason": ""})

    if suspects:
        groups: dict = {}
        for r in present:
            if int(r["tmdb_id"] or 0):
                groups.setdefault(int(r["tmdb_id"]), []).append(r)
        for r in present:
            tid = int(r["tmdb_id"] or 0)
            if not tid:
                continue
            fp = r["file_path"]
            stem = os.path.splitext(os.path.basename(fp.replace("\\", "/")))[0]
            par, gp = M.rel_dirs(fp)
            p = M.parse_name(stem, par, gp)
            sim = M.similarity(p["title"], r["title"] or "")
            why = []
            if len(groups.get(tid) or ()) > 1 and sim < 0.6:
                why.append("same_tmdb_other_title")
            if p["year"] and r["year"] and abs(int(p["year"]) - int(r["year"])) >= 2:
                why.append("year_gap")
            if why:
                items.append({"kind": "movie", "key": fp, "section": "suspect", "missing": False,
                              **base(fp, r["source_name"] or ""),
                              "current": {"tmdb_id": tid, "title": r["title"] or "", "year": r["year"] or 0,
                                          "poster_path": r["poster_path"] or ""},
                              "reason": ",".join(why)})

    # Séries non reconnues (au moins un épisode présent)
    eps = conn.execute("SELECT show_key, file_path, source_name, COALESCE(missing,0) AS mm FROM episodes "
                       "WHERE file_path IS NOT NULL AND file_path!=''").fetchall()
    live: dict = {}
    for e in eps:
        if e["mm"] or not ok(e["file_path"]) or junk(e["file_path"]):
            continue
        live.setdefault(e["show_key"], []).append(e)
    shows = conn.execute("SELECT show_key, name, show_name, tmdb_id, poster_path, first_air_date FROM tv_shows").fetchall()
    by_tmdb: dict = {}
    for s in shows:
        sk = s["show_key"]
        if junk(sk) or sk not in live:
            continue
        tid = int(s["tmdb_id"] or 0)
        e0 = live[sk][0]
        sp = split_path(e0["file_path"])
        top = sp["rel"].split("\\")[0] if "\\" in sp["rel"] else ""
        folder = (sp["share"] + "\\" + top) if (sp["share"] and top) else sp["folder"]
        info = {"kind": "series", "key": sk, "name": (s["show_name"] or sk.lstrip(":")), "folder": folder,
                "share": sp["share"], "disk": e0["source_name"] or sp["share_name"],
                "share_status": ("online" if sp["share"].rstrip("\\").lower() in reach_n else "offline") if sp["share"] else "",
                "episodes": len(live[sk]), "missing": False}
        if not tid:
            items.append({**info, "section": "unmatched", "current": None, "reason": ""})
        else:
            by_tmdb.setdefault(tid, []).append((s, info))
    if suspects:
        for tid, lst in by_tmdb.items():
            if len(lst) < 2:
                continue
            for s, info in lst:
                folder_name = M.parse_show_name(s["show_key"])["title"]
                sim = M.similarity(folder_name, s["name"] or "")
                if sim < 0.6:
                    fad = (s["first_air_date"] or "")[:4]
                    items.append({**info, "section": "suspect",
                                  "current": {"tmdb_id": tid, "title": s["name"] or "",
                                              "year": int(fad) if fad.isdigit() else 0,
                                              "poster_path": s["poster_path"] or ""},
                                  "reason": "same_tmdb_other_folder"})
    return items


def propose(tmdb, items, progress=None, rejects_for=None, per_item_s: float = 40.0) -> list:
    """Propositions pour chaque élément (aucune écriture). `rejects_for(kind, key)`
    → fiches TMDB déjà refusées par l'admin pour cet élément."""
    out = []
    n = len(items)
    for i, it in enumerate(items):
        if progress:
            try:
                progress(i, n, it.get("name") or it.get("key"))
            except Exception:
                pass
        rej = set()
        if rejects_for:
            try:
                rej = set(rejects_for(it["kind"], it["key"]))
            except Exception:
                rej = set()
        deadline = time.time() + per_item_s
        try:
            if it["kind"] == "series":
                res = M.propose_show(tmdb, it["key"], rejects=rej, deadline=deadline)
            else:
                res = M.propose_movie(tmdb, file_path=it["key"], rejects=rej, deadline=deadline)
        except Exception as exc:
            res = {"proposals": [], "reason": "erreur", "error": str(exc), "parsed": {}}
        props = res.get("proposals") or []
        cur = it.get("current")
        # Association douteuse : on ne propose QUE si le matcher trouve AUTRE CHOSE,
        # avec assurance ; si la meilleure fiche est l'actuelle, elle est confirmée.
        if it.get("section") == "suspect":
            if not props or (cur and props[0]["tmdb_id"] == cur.get("tmdb_id")):
                res["reason"] = "confirmed"
                props = []
            else:
                props = [p for p in props if not cur or p["tmdb_id"] != cur.get("tmdb_id")]
                if not props:
                    res["reason"] = "confirmed"
                elif props[0]["confidence"] < M.CONF_PROBABLE:
                    res["reason"] = "incertain"
        best = props[0] if props else None
        out.append({**it, "parsed": res.get("parsed") or {}, "queries": res.get("queries") or [],
                    "proposals": props[:4], "best": best,
                    "level": best["level"] if best else ("bonus" if res.get("reason") == "bonus" else "none"),
                    "reason_code": res.get("reason") or ""})
    if progress:
        try:
            progress(n, n, "")
        except Exception:
            pass
    return out


def summarize(results) -> dict:
    s = {"total": len(results), "sure": 0, "probable": 0, "check": 0, "weak": 0, "none": 0, "bonus": 0,
         "unmatched": 0, "suspect": 0, "suspect_changes": 0, "confirmed": 0}
    for r in results:
        s[r["section"]] = s.get(r["section"], 0) + 1
        if r.get("reason_code") == "confirmed":
            s["confirmed"] += 1
            continue
        lvl = r.get("level") or "none"
        s[lvl] = s.get(lvl, 0) + 1
        if r["section"] == "suspect" and r.get("best"):
            s["suspect_changes"] += 1
    return s


# ── Application (choix validés par l'admin) ──────────────────────────────────
def apply_movie(cache, tmdb, file_path: str, tmdb_id: int) -> dict:
    """Même effet que /api/admin/fix-match (film) : champs TMDB seulement — favori,
    statut vu, source, date d'ajout et drapeau `missing` du fichier sont conservés."""
    d = tmdb.fetch_full_by_id(int(tmdb_id))
    if not d:
        return {"ok": False, "error": "TMDB introuvable"}
    conn = cache._conn()
    cur = conn.execute(
        "UPDATE movies SET tmdb_id=?,title=?,year=?,overview=?,tagline=?,vote_average=?,"
        "vote_count=?,genres=?,runtime=?,poster_path=?,backdrop_path=?,cast_json=?,director=?,"
        "writer=?,composer=?,original_language=?,production_countries=?,keywords_json=?,"
        "images_cached=0 WHERE file_path=?",
        (d["tmdb_id"], d["title"], d["year"], d["overview"], d.get("tagline", ""),
         d["vote_average"], d.get("vote_count", 0), json.dumps(d["genres"]), d.get("runtime", 0),
         d["poster_path"], d["backdrop_path"], json.dumps(d["cast"]), d.get("director", ""),
         d.get("writer", ""), d.get("composer", ""), d.get("original_language", ""),
         json.dumps(d.get("production_countries", [])), json.dumps(d.get("keywords", [])), file_path))
    conn.commit()
    if not cur.rowcount:
        return {"ok": False, "error": "fichier inconnu"}
    return {"ok": True, "name": d["title"], "year": d["year"], "tmdb_id": d["tmdb_id"]}


def apply_series(cache, tmdb, show_key: str, tmdb_id: int) -> dict:
    """Même effet que /api/admin/fix-match (série) : fiche série + titres d'épisodes."""
    show = cache.get_tv_show(show_key)
    if not show:
        return {"ok": False, "error": "série introuvable"}
    det = tmdb.get_tv_details(int(tmdb_id))
    if not det:
        return {"ok": False, "error": "TMDB introuvable"}
    cache.save_tv_show({
        "show_key": show_key, "source_name": show.get("source_name", ""),
        "show_name": show.get("show_name", ""), "tmdb_id": int(tmdb_id),
        "name": det.get("name") or show.get("show_name", ""),
        "poster_path": det.get("poster_path") or "", "backdrop_path": det.get("backdrop_path") or "",
        "overview": det.get("overview", ""), "vote_average": det.get("vote_average", 0.0),
        "genres": [g["name"] for g in det.get("genres", [])],
        "first_air_date": det.get("first_air_date", ""),
        "number_of_seasons": det.get("number_of_seasons", 0),
    })
    eps = cache.get_episodes_for_show(show_key)
    updated = 0
    for sn in sorted({e.get("season_number", 0) for e in eps}):
        try:
            tmdb_eps = tmdb.get_tv_season(int(tmdb_id), sn)
        except Exception:
            continue
        for te in tmdb_eps:
            local = next((e for e in eps if e.get("season_number") == sn
                          and e.get("episode_number") == te.get("episode_number")), None)
            if local and local.get("file_path"):
                cache.update_episode_tmdb(local["file_path"], te.get("title", ""),
                                          te.get("overview", ""), te.get("still_path", ""),
                                          te.get("air_date", ""), te.get("runtime", 0),
                                          te.get("vote_average", 0.0))
                updated += 1
    return {"ok": True, "name": det.get("name"), "episodes_updated": updated, "tmdb_id": int(tmdb_id)}
