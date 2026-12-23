# -*- coding: utf-8 -*-
"""Tableau de bord SANTÉ de la bibliothèque (admin) — rapport complet.

Demande (29 sept 2026) : « je veux voir dans quel dossier est chaque film non
associé ; voir aussi les disparus et les doublons, et où ils sont / étaient, sur
quel disque — complet ».

Pour chaque élément : nom de fichier, dossier complet, partage (films1…, serie2…
ou ANCIEN partage qui n'existe plus), chemin relatif au partage, taille quand elle
est sûre de répondre vite (fichier confirmé présent), dates connues.

  - non reconnus (films + séries ayant encore un épisode présent) ;
  - disparus (drapeau `missing`) : où ils étaient, depuis quand (colonne
    `missing_since`, remplie depuis le 29/09) ; les épisodes sont REGROUPÉS par
    série et par dossier (un disque mort = des centaines de lignes sinon) ;
  - déplacés / renommés : fiche fantôme dont le contenu existe ailleurs (même
    fiche TMDB, même nom de fichier ou même titre) → « était ici, est là » ;
  - doublons de films (même fiche TMDB) : chaque copie avec disque, dossier,
    taille, qualité, laquelle est SERVIE (celle que lit l'app) et la MEILLEURE ;
  - séries en plusieurs dossiers (même fiche TMDB) et épisodes en double.

Lecture seule : aucune écriture en base. Les `os.path.getsize` ne sont faits que
sur des fichiers déjà confirmés présents (jamais sur un disque mort, qui bloquerait
la requête ~20 s par appel SMB).
"""
from __future__ import annotations

import os
import re
import time
import unicodedata

CAP = 400                 # éléments max par liste (le compteur, lui, est exact)
_LOWQ = re.compile(r"(480p|360p|240p|dvdrip|dvd-rip|hdcam|\bcam\b|telesync|xvid|divx|webrip[ ._-]?480)", re.I)
# Corbeilles / dossiers système à IGNORER partout. ⚠️ PAS « :: » : c'est le préfixe
# NORMAL de tous les show_key des séries (« ::Dragon Ball »).
_JUNKDIR = ("$recycle.bin", "recycle.bin", "#recycle", "@eadir", "system volume information",
            "$winreagent", ".trashes", ".trash-", "found.000", "lost+found")
# Élément de corbeille Windows : « $R8ODUV1 » / « $I8B3AON » (et restauré sans « $ »).
_RECYC = re.compile(r"^\$?[RI][0-9A-Z]{6}$")


def junk(p: str) -> bool:
    p = (p or "").lstrip(":").replace("/", "\\")
    if any(x in p.lower() for x in _JUNKDIR):
        return True
    for seg in p.split("\\"):
        seg = seg.strip()
        base = seg.rsplit(".", 1)[0] if "." in seg else seg
        if _RECYC.match(base):
            return True
    return False


def _nt(t: str) -> str:
    return unicodedata.normalize("NFC", (t or "").strip()).lower()


def split_path(fp: str) -> dict:
    r"""\\MON-SERVEUR\films1\1986\Basil.mkv → share=\\MON-SERVEUR\films1,
    share_name=films1, folder=\\MON-SERVEUR\films1\1986, rel=1986\Basil.mkv."""
    p = (fp or "").replace("/", "\\")
    name = p.rsplit("\\", 1)[-1] if p else ""
    folder = p[: len(p) - len(name)].rstrip("\\") if name else ""
    share, share_name, rel = "", "", p
    if p.startswith("\\\\"):
        parts = [x for x in p[2:].split("\\") if x]
        if len(parts) >= 2:
            share = "\\\\" + parts[0] + "\\" + parts[1]
            share_name = parts[1]
            rel = "\\".join(parts[2:])
    else:
        drive = os.path.splitdrive(p)[0]
        if drive:
            share, share_name = drive + "\\", drive
            rel = p[len(drive):].lstrip("\\")
    return {"name": name, "folder": folder, "share": share, "share_name": share_name, "rel": rel}


def _norm_share(s: str) -> str:
    return (s or "").replace("/", "\\").rstrip("\\").lower()


def build_report(conn, *, valid_paths=None, reach=(), film_shares=(), series_shares=(),
                 disk_usage=None, theme_exists=None, quality_label=None, quality_score=None,
                 parse_name=None, copy_rank=None) -> dict:
    """Rapport complet. `valid_paths` = fichiers confirmés présents (minuscules),
    vide/None = inconnu (démarrage à froid : on se fie au drapeau `missing`)."""
    t0 = time.time()
    valid = valid_paths or set()
    configured = {_norm_share(s): ("series" if s in series_shares else "movies")
                  for s in list(film_shares) + list(series_shares)}
    reach_n = {_norm_share(s) for s in (reach or ())}
    qlabel = quality_label or (lambda fp, h=0: "")
    qscore = quality_score or (lambda fp: 1)

    def status_of(share: str) -> str:
        n = _norm_share(share)
        if n in configured:
            return "online" if n in reach_n else "offline"
        return "legacy"

    def ok(p):          # présent (ou inconnu au démarrage à froid)
        return (not valid) or ((p or "").lower() in valid)

    def present_sure(p):  # CONFIRMÉ présent → getsize ne bloquera pas
        return bool(valid) and ((p or "").lower() in valid)

    def size_mb(p):
        if not present_sure(p):
            return None
        try:
            return round(os.path.getsize(p) / (1024 * 1024))
        except Exception:
            return None

    def cols(table):
        try:
            return {r[1] for r in conn.execute(f"PRAGMA table_info({table})").fetchall()}
        except Exception:
            return set()
    mcols, ecols = cols("movies"), cols("episodes")
    has_msince_m = "missing_since" in mcols
    has_msince_e = "missing_since" in ecols

    def where(fp, disk_hint=""):
        sp = split_path(fp)
        return {"path": fp or "", "folder": sp["folder"], "share": sp["share"],
                "rel": sp["rel"], "share_status": status_of(sp["share"]) if sp["share"] else "",
                "disk": disk_hint or sp["share_name"]}

    counts = {"movies": 0, "episodes": 0, "series": 0, "duplicates": 0, "low_quality": 0,
              "unmatched": 0, "unmatched_movies": 0, "unmatched_series": 0, "missing_posters": 0,
              "missing_themes": 0, "missing_files": 0, "missing_movies": 0, "missing_episodes": 0,
              "relocated": 0, "series_duplicates": 0, "episode_duplicates": 0}
    duplicates, low_quality, unmatched, missing_posters, missing_files = [], [], [], [], []
    relocated, missing_groups, series_dups, episode_dups = [], [], [], []
    issues_by_share: dict = {}

    def bump(share, key):
        d = issues_by_share.setdefault(_norm_share(share), {"unmatched": 0, "missing": 0, "duplicates": 0,
                                                              "low_quality": 0})
        d[key] = d.get(key, 0) + 1

    # ── Films ────────────────────────────────────────────────────────────────
    ms_col = ", missing_since" if has_msince_m else ""
    mrows = conn.execute(
        "SELECT file_path, title, year, tmdb_id, poster_path, source_name, filename, "
        "COALESCE(missing,0) AS mm, COALESCE(video_height,0) AS vh, COALESCE(video_codec,'') AS vc, "
        f"added_at{ms_col} FROM movies WHERE file_path IS NOT NULL AND file_path!='' "
        "ORDER BY title COLLATE NOCASE").fetchall()
    by_tmdb: dict = {}
    present_titles, present_names = {}, {}
    present_tmdb_path: dict = {}
    for m in mrows:
        fp = m["file_path"]
        if junk(fp) or m["mm"] or not ok(fp):
            continue
        counts["movies"] += 1
        name = os.path.basename(fp.replace("\\", "/"))
        present_titles.setdefault((_nt(m["title"] or name), m["year"]), fp)
        present_names.setdefault((_nt(name), 0 if not m["tmdb_id"] else 1), fp)
        tid = int(m["tmdb_id"] or 0)
        disk = m["source_name"] or split_path(fp)["share_name"]
        if tid:
            by_tmdb.setdefault(tid, []).append(m)
            present_tmdb_path.setdefault(tid, fp)
        else:
            counts["unmatched"] += 1
            counts["unmatched_movies"] += 1
            w = where(fp, disk)
            bump(w["share"], "unmatched")
            if len(unmatched) < CAP:
                stem = os.path.splitext(name)[0]
                guess = {}
                if parse_name:
                    try:
                        sp = split_path(fp)["rel"].split("\\")
                        guess = parse_name(stem, sp[-2] if len(sp) >= 2 else "", sp[-3] if len(sp) >= 3 else "")
                    except Exception:
                        guess = {}
                hint = ""
                if guess.get("non_film"):
                    hint = "bonus"
                elif guess.get("multipart"):
                    hint = "multipart"
                unmatched.append({"type": "movie", "title": m["title"] or name, "name": name,
                                  **w, "size_mb": size_mb(fp),
                                  "title_guess": guess.get("title") or "", "year_guess": guess.get("year") or 0,
                                  "hint": hint, "added_at": m["added_at"]})
        reason = ""
        if _LOWQ.search(name):
            reason = "résolution faible (nom)"
        elif present_sure(fp):
            s = size_mb(fp)
            if s is not None and s < 350:
                reason = f"petit fichier ({s} Mo)"
        if reason:
            counts["low_quality"] += 1
            w = where(fp, disk)
            bump(w["share"], "low_quality")
            if len(low_quality) < CAP:
                low_quality.append({"type": "movie", "title": m["title"] or name, "year": m["year"] or "",
                                    "name": name, "reason": reason, **w})
        if tid and not (m["poster_path"] or ""):
            counts["missing_posters"] += 1
            if len(missing_posters) < CAP:
                missing_posters.append({"type": "movie", "title": m["title"] or name, "disk": disk})
        if theme_exists and not theme_exists(m["title"] or "", False):
            counts["missing_themes"] += 1

    # Doublons : chaque copie, la copie SERVIE (même règle que /api/movies : ordre du
    # titre puis `copy_rank` — définition réelle, puis nom) et la MEILLEURE (hauteur
    # réelle, puis taille).
    rank = copy_rank or (lambda d: (0, qscore(d.get("file_path", ""))))
    for tid, lst in by_tmdb.items():
        if len(lst) < 2:
            continue
        counts["duplicates"] += 1
        kept = lst[0]
        for c in lst[1:]:
            if rank({"file_path": c["file_path"], "height": int(c["vh"] or 0)}) > \
                    rank({"file_path": kept["file_path"], "height": int(kept["vh"] or 0)}):
                kept = c
        files = []
        for c in lst:
            fp = c["file_path"]
            w = where(fp, c["source_name"] or "")
            bump(w["share"], "duplicates")
            # size_mb : 0 = inconnu (l'APK affiche « N Mo » tel quel, jamais « null »)
            files.append({"name": os.path.basename(fp.replace("\\", "/")), "size_mb": size_mb(fp) or 0, **w,
                          "quality": qlabel(fp, int(c["vh"] or 0)), "height": int(c["vh"] or 0),
                          "codec": c["vc"] or "", "kept": c is kept, "added_at": c["added_at"]})
        def _rank(f):
            return (f["height"] or {"4K": 2160, "1440p": 1440, "1080p": 1080, "720p": 720,
                                    "480p": 480}.get(f["quality"], 0), f["size_mb"] or 0)
        best = max(files, key=_rank)
        for f in files:
            f["best"] = f is best
        if len(duplicates) < CAP:
            first = lst[0]
            duplicates.append({"title": first["title"] or "?", "year": first["year"] or "", "tmdb_id": tid,
                               "poster_path": first["poster_path"] or "", "count": len(lst),
                               "disk": files[0]["disk"], "files": files,
                               "size_total_mb": sum(f["size_mb"] or 0 for f in files)})

    # ── Séries ───────────────────────────────────────────────────────────────
    eps_cols = "file_path, filename, show_key, source_name, smb_share, season_number, episode_number, " \
               "COALESCE(missing,0) AS mm, added_at" + (", missing_since" if has_msince_e else "")
    erows = conn.execute(f"SELECT {eps_cols} FROM episodes WHERE file_path IS NOT NULL AND file_path!=''").fetchall()
    shows = {r["show_key"]: r for r in conn.execute(
        "SELECT show_key, name, show_name, tmdb_id, poster_path, first_air_date FROM tv_shows").fetchall()}
    show_tmdb = {k: int(v["tmdb_id"] or 0) for k, v in shows.items() if int(v["tmdb_id"] or 0)}
    present_ep_keys, present_ep_names = {}, {}      # identité → chemin PRÉSENT
    present_show_of: dict = {}       # chemin présent → show_key (titre des « déplacés »)
    show_present: dict = {}          # show_key → [épisodes présents]
    for e in erows:
        fp = e["file_path"]
        if junk(fp) or e["mm"] or not ok(fp):
            continue
        counts["episodes"] += 1
        sk = e["show_key"] or ""
        show_present.setdefault(sk, []).append(e)
        present_show_of[fp] = sk
        present_ep_keys.setdefault((sk, e["season_number"], e["episode_number"]), fp)
        if show_tmdb.get(sk):
            present_ep_keys.setdefault(("t", show_tmdb[sk], e["season_number"], e["episode_number"]), fp)
        fn = e["filename"] or os.path.basename(fp.replace("\\", "/"))
        present_ep_names.setdefault(_nt(fn), fp)
        if fn and _LOWQ.search(fn):
            counts["low_quality"] += 1
            w = where(fp, e["source_name"] or "")
            bump(w["share"], "low_quality")
            if len(low_quality) < CAP:
                low_quality.append({"type": "episode", "title": fn, "year": "", "name": sk,
                                    "reason": "résolution faible (nom)", **w})

    def show_folder(eps):
        """Dossier de la série = 1er niveau sous le partage (repli : dossier du 1er fichier)."""
        fp = eps[0]["file_path"] if eps else ""
        sp = split_path(fp)
        top = sp["rel"].split("\\")[0] if "\\" in sp["rel"] else ""
        return (sp["share"] + "\\" + top) if (sp["share"] and top) else sp["folder"]

    for sk, s in shows.items():
        if junk(sk) or junk(s["name"] or ""):
            continue
        eps = show_present.get(sk) or []
        if not eps:
            continue                     # série sans aucun épisode présent : voir « disparus »
        counts["series"] += 1
        tid = int(s["tmdb_id"] or 0)
        sp = split_path(eps[0]["file_path"])
        disk = eps[0]["source_name"] or sp["share_name"]
        if not tid:
            counts["unmatched"] += 1
            counts["unmatched_series"] += 1
            bump(sp["share"], "unmatched")
            if len(unmatched) < CAP:
                folder = show_folder(eps)
                seasons = sorted({int(x["season_number"] or 0) for x in eps})
                unmatched.append({"type": "series", "title": s["name"] or s["show_name"] or sk,
                                  "name": sk, "path": folder, "folder": folder, "share": sp["share"],
                                  "rel": split_path(folder)["rel"] if folder else "",
                                  "share_status": status_of(sp["share"]), "disk": disk,
                                  "episodes": len(eps), "seasons": seasons,
                                  "title_guess": "", "year_guess": 0, "hint": "",
                                  "added_at": max((x["added_at"] or 0) for x in eps) or None,
                                  "size_mb": None})
        elif not (s["poster_path"] or ""):
            counts["missing_posters"] += 1
            if len(missing_posters) < CAP:
                missing_posters.append({"type": "series", "title": s["name"] or sk, "disk": disk})
        if theme_exists and not theme_exists(s["name"] or "", True):
            counts["missing_themes"] += 1

    # Séries en PLUSIEURS dossiers (même fiche TMDB) : doublon OU mauvaise association
    # (« Perdus » associé à « Lost in Space », « Knight Rider (2008) » à « K2000 »).
    by_show_tmdb: dict = {}
    for sk, eps in show_present.items():
        tid = show_tmdb.get(sk)
        if tid and not junk(sk):
            by_show_tmdb.setdefault(tid, []).append(sk)
    for tid, keys in sorted(by_show_tmdb.items(), key=lambda kv: -len(kv[1])):
        if len(keys) < 2:
            continue
        counts["series_duplicates"] += 1
        if len(series_dups) < CAP:
            folders = []
            for sk in sorted(keys):
                eps = show_present.get(sk) or []
                sp = split_path(eps[0]["file_path"]) if eps else {"share": "", "share_name": ""}
                row = shows.get(sk)
                folders.append({"show_key": sk, "name": (row["show_name"] if row else "") or sk.lstrip(":"),
                                "disk": (eps[0]["source_name"] if eps else "") or sp["share_name"],
                                "folder": show_folder(eps), "share": sp["share"],
                                "episodes": len(eps),
                                "seasons": sorted({int(x["season_number"] or 0) for x in eps})})
            s0 = shows.get(keys[0]) or {}
            series_dups.append({"tmdb_id": tid, "title": (s0["name"] if s0 else "") or keys[0],
                                "poster_path": (s0["poster_path"] if s0 else "") or "",
                                "first_air_date": (s0["first_air_date"] if s0 else "") or "",
                                "folders": folders})

    # Épisodes en double (même série TMDB — ou même dossier —, même saison, même épisode).
    slots: dict = {}
    for sk, eps in show_present.items():
        for e in eps:
            key = ("t", show_tmdb[sk]) if show_tmdb.get(sk) else ("k", sk)
            slots.setdefault((key, int(e["season_number"] or 0), int(e["episode_number"] or 0)), []).append(e)
    per_show: dict = {}
    for (key, se, ep), lst in slots.items():
        if len(lst) < 2:
            continue
        counts["episode_duplicates"] += 1
        per_show.setdefault(key, []).append((se, ep, lst))
    for key, items in sorted(per_show.items(), key=lambda kv: -len(kv[1])):
        if len(episode_dups) >= 150:
            break
        items.sort()
        sk0 = items[0][2][0]["show_key"]
        s0 = shows.get(sk0)
        samples = []
        for se, ep, lst in items[:8]:
            samples.append({"code": f"S{se:02d}E{ep:02d}",
                            "files": [{"name": x["filename"] or os.path.basename(x["file_path"].replace("\\", "/")),
                                       "folder": split_path(x["file_path"])["folder"],
                                       "disk": x["source_name"] or split_path(x["file_path"])["share_name"]}
                                      for x in lst]})
        episode_dups.append({"show_key": sk0, "title": ((s0["name"] or s0["show_name"]) if s0 else sk0) or sk0,
                             "slots": len(items), "folders": len({x["show_key"] for _a, _b, l in items for x in l}),
                             "samples": samples})

    # ── Disparus : où ils étaient, depuis quand — sauf ceux qui existent AILLEURS ──
    for m in mrows:
        if not m["mm"] or junk(m["file_path"]):
            continue
        fp = m["file_path"]
        name = os.path.basename(fp.replace("\\", "/"))
        tid = int(m["tmdb_id"] or 0)
        now_at = (present_tmdb_path.get(tid) if tid else None) \
            or (present_titles.get((_nt(m["title"]), m["year"])) if not tid and m["title"] else None) \
            or present_names.get((_nt(name), 0)) \
            or (present_names.get((_nt(name), 1)) if not tid else None)
        w = where(fp, m["source_name"] or "")
        since = m["missing_since"] if has_msince_m else None
        if now_at:
            counts["relocated"] += 1
            if len(relocated) < CAP:
                nw = split_path(now_at)
                relocated.append({"type": "movie", "title": m["title"] or name, "name": name,
                                  "was": fp, "was_disk": w["disk"], "was_status": w["share_status"],
                                  "now": now_at, "now_disk": nw["share_name"], "since": since})
            continue
        counts["missing_files"] += 1
        counts["missing_movies"] += 1
        bump(w["share"], "missing")
        missing_files.append({"type": "movie", "title": m["title"] or name, "name": name, **w,
                                  "tmdb_id": tid, "year": m["year"] or 0, "poster_path": m["poster_path"] or "",
                                  "since": since, "added_at": m["added_at"]})
    def top_folder(path):
        sp = split_path(path)
        return (sp["share"] + "\\" + sp["rel"].split("\\")[0]) if (sp["share"] and "\\" in sp["rel"]) else sp["folder"]

    groups: dict = {}
    reloc_groups: dict = {}
    for e in erows:
        if not e["mm"] or junk(e["file_path"]):
            continue
        fp = e["file_path"]
        sk = e["show_key"] or ""
        se, ep = e["season_number"], e["episode_number"]
        fn = e["filename"] or os.path.basename(fp.replace("\\", "/"))
        now_at = (present_ep_keys.get((sk, se, ep))
                  or (present_ep_keys.get(("t", show_tmdb[sk], se, ep)) if show_tmdb.get(sk) else None)
                  or present_ep_names.get(_nt(fn)))
        if now_at:
            # Dossier de série RENOMMÉ / déplacé : regroupé (« était ici, est là »).
            counts["relocated"] += 1
            # Titre : celui de la série telle qu'elle est MAINTENANT (dossier renommé).
            s = shows.get(present_show_of.get(now_at) or sk) or shows.get(sk)
            was_top, now_top = top_folder(fp), top_folder(now_at)
            g = reloc_groups.setdefault((sk, was_top, now_top), {
                "type": "episodes", "title": ((s["name"] or s["show_name"]) if s else "") or sk.lstrip(":"),
                "name": "", "was": was_top, "was_disk": e["source_name"] or split_path(fp)["share_name"],
                "was_status": status_of(split_path(fp)["share"]) if split_path(fp)["share"] else "",
                "now": now_top, "now_disk": split_path(now_at)["share_name"], "since": None, "count": 0})
            g["count"] += 1
            since = e["missing_since"] if has_msince_e else None
            if since:
                g["since"] = min(g["since"] or since, since)
            continue
        counts["missing_files"] += 1
        counts["missing_episodes"] += 1
        w = where(fp, e["source_name"] or "")
        bump(w["share"], "missing")
        since = e["missing_since"] if has_msince_e else None
        code = ""
        try:
            code = f" S{int(se):02d}E{int(ep):02d}"
        except Exception:
            pass
        s = shows.get(sk)
        stitle = ((s["name"] or s["show_name"]) if s else "") or sk.lstrip(":")
        if counts["missing_episodes"] <= CAP:
            missing_files.append({"type": "episode", "title": f"{stitle}{code}".strip(), "name": fn, **w,
                                  "show_key": sk, "code": code.strip(), "since": since, "added_at": e["added_at"]})
        gfolder = top_folder(fp)
        g = groups.setdefault((sk, gfolder), {
            "kind": "show", "show_key": sk, "title": stitle, "disk": w["disk"], "share": w["share"],
            "share_status": w["share_status"], "folder": gfolder, "count": 0, "seasons": set(),
            "since_min": None, "since_max": None, "poster_path": (s["poster_path"] if s else "") or "",
            "samples": []})
        g["count"] += 1
        try:
            g["seasons"].add(int(se or 0))
        except Exception:
            pass
        if since:
            g["since_min"] = min(g["since_min"] or since, since)
            g["since_max"] = max(g["since_max"] or since, since)
        if len(g["samples"]) < 4:
            g["samples"].append(fn)
    for g in sorted(groups.values(), key=lambda g: -g["count"]):
        g["seasons"] = sorted(g["seasons"])
        if len(missing_groups) < CAP:
            missing_groups.append(g)
    for g in sorted(reloc_groups.values(), key=lambda g: -g["count"]):
        if len(relocated) < CAP:
            g["name"] = f"{g['count']} épisode{'s' if g['count'] > 1 else ''}"
            relocated.append(g)

    # ── Disques : espace (partages JOIGNABLES seulement) + problèmes par disque ──
    disks = []
    for share in list(film_shares) + list(series_shares):
        n = _norm_share(share)
        dname = str(share).rstrip("\\").split("\\")[-1]
        is_series = share in series_shares
        d = {"name": dname, "share": str(share), "kind": "series" if is_series else "movies",
             "online": n in reach_n, "total": 0, "used": 0, "free": 0, "pct": 0, "count": 0,
             "issues": issues_by_share.get(n, {"unmatched": 0, "missing": 0, "duplicates": 0, "low_quality": 0})}
        if d["online"] and disk_usage:
            try:
                u = disk_usage(share)
                d.update(total=u.total, used=u.used, free=u.free,
                         pct=round(u.used * 100 / u.total) if u.total else 0)
            except Exception:
                pass
        try:
            tbl = "episodes" if is_series else "movies"
            d["count"] = conn.execute(f"SELECT count(*) FROM {tbl} WHERE file_path LIKE ? "
                                      "AND COALESCE(missing,0)=0", (str(share).rstrip("\\") + "\\%",)).fetchone()[0]
        except Exception:
            pass
        disks.append(d)
    # Anciens partages encore cités en base (disques morts, adresses IP d'avant la
    # migration MON-SERVEUR) : combien de fiches y pointent encore.
    legacy: dict = {}
    for rows_, kind in ((mrows, "movies"), (erows, "episodes")):
        for r in rows_:
            sp = split_path(r["file_path"])
            if not sp["share"] or _norm_share(sp["share"]) in configured:
                continue
            L = legacy.setdefault(_norm_share(sp["share"]), {"share": sp["share"], "name": sp["share_name"],
                                                             "movies": 0, "episodes": 0,
                                                             "issues": issues_by_share.get(_norm_share(sp["share"]), {})})
            L[kind] += 1
    tot = sum(x["total"] for x in disks)
    used = sum(x["used"] for x in disks)
    return {
        "counts": counts,
        "duplicates": duplicates, "low_quality": low_quality, "unmatched": unmatched,
        "missing_posters": missing_posters, "missing_files": missing_files,
        "missing_groups": missing_groups, "relocated": relocated,
        "series_duplicates": series_dups, "episode_duplicates": episode_dups,
        "disks": disks, "legacy_shares": sorted(legacy.values(), key=lambda x: -(x["movies"] + x["episodes"])),
        "storage": {"server": "MON-SERVEUR", "total": tot, "used": used, "free": tot - used,
                    "pct": round(used * 100 / tot) if tot else 0,
                    "online_count": sum(1 for x in disks if x["online"]), "disk_count": len(disks)},
        "missing_since_tracked": bool(has_msince_m and has_msince_e),
        "generated_at": int(time.time()),
        "took_ms": int((time.time() - t0) * 1000),
    }
