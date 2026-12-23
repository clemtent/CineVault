# -*- coding: utf-8 -*-
"""Clips à télécharger : SUGGESTIONS tirées de la bibliothèque musique (contrat C-S1,
design/CONTRATS_V3.md). L'anti-doublon (« ce clip est-il déjà là ? ») vit dans music.py
(_clip_have / _clip_lookup / table clip_src) ; ce module s'en sert partout.

VIVIER (calcul local, sans réseau, ~1 s ; recalculé toutes les 12 h → nouveaux titres)
  Titres audio dont le clip n'est PAS dans les clips, au plus 12 par artiste (80 pour
  une page artiste) ; priorité
  forte aux artistes de la musique qui n'ont encore AUCUN clip (leurs 1 à 3 titres les plus
  populaires). Priorité globale = affinité (écoutes, scores, likes de TOUS les comptes,
  poids de l'artiste dans la biblio) + popularité Deezer (dz_rank) + bonus « aucun clip ».
  Exclus : artistes inconnus / « Divers », titres < 60 s ou > 15 min, intros / skits /
  interludes, versions live / remix / instrumentale / acoustique… quand l'original
  n'est pas aussi dans la bibliothèque.

RÉSOLUTION YouTube (fil de fond, doux)
  ~90 s après le démarrage, puis 1 recherche toutes les ~3 s, par priorité décroissante
  (« Artiste Titre official music video », repli « Artiste Titre ») ; le clip OFFICIEL est
  vérifié (bon artiste, bon morceau, ni paroles, ni audio seul, ni live, ni reprise…) ;
  ~250 résolutions par jour ; en pause dès que la file de téléchargement travaille ou que
  yt-dlp se met à jour ; « aucun clip » retenté après 14 jours ; tout est en base →
  reprise là où il en était après un redémarrage. Ne travaille que dans le VRAI serveur
  (ytdl.start() appelé dans server.py __main__), jamais dans un outil qui importe
  server.py. CV_CLIPSUGGEST=0 coupe tout ; CV_CLIPSUG_DAILY règle le plafond du jour.

ROUTES
  GET  /api/music/clip-suggestions?limit=30&offset=0&artist=   (compte connecté)
  POST /api/music/clip-suggestions/download {key}
  POST /api/music/clip-suggestions/hide {key}
  GET  /api/music/clip-suggestions/status                      (admin)
  GET  /api/music/yt-thumb/<yt_id>                              (vignette YouTube, cache disque)
"""
from __future__ import annotations
import media_work

import math
import os
import re
import threading
import time
import unicodedata
import urllib.request

from flask import abort, jsonify, request, send_file

import music

_ENABLED = os.environ.get("CV_CLIPSUGGEST", "1") != "0"
_DAILY_CAP = max(0, int(os.environ.get("CV_CLIPSUG_DAILY", "250") or 250))  # résolutions / jour
_PRIO_EXTRA = 100                    # en plus, pour les artistes demandés à la main (page artiste)
_SEARCH_GAP = 3.0                    # secondes entre deux recherches YouTube
_START_DELAY = 90                    # laisse le serveur démarrer tranquillement
_POOL_EVERY = 12 * 3600              # vivier recalculé (nouveaux titres)
_NONE_RETRY = 14 * 86400             # « aucun clip officiel » retenté après 14 jours
_PER_ARTIST = 12                     # vivier varié, sans se limiter aux trois premiers titres
_ARTIST_EXPAND = 80                  # large discographie quand une page artiste est consultée
_MAX_USER_JOBS = 15                  # tâches « clip » en file / en cours par compte
_PRIO_TTL = 3600                     # un artiste demandé reste prioritaire 1 h
_THUMB_DIR = music._BASE / "cache" / "yt_thumbs"

_cur_user = [lambda: None]
_admin = [lambda: False]
_lock = threading.Lock()
_pool_lock = threading.Lock()
_wake = threading.Event()
_started = [False]
_state = {"alive": False, "state": "arrêté", "since": 0.0, "pool_at": 0.0, "pool_size": 0,
          "pool_ms": 0, "building": False, "last_activity": 0.0, "last": None, "errors": 0,
          "last_error": "", "searches": 0, "found": 0, "missed": 0}
_prio_artists: dict = {}             # mk → horodatage (artiste demandé : résolu en premier)
_expanded: dict = {}                 # mk → horodatage du dernier élargissement (page artiste)
_aff_cache: dict = {}                # uid → (horodatage, affinités) — 60 s


# ── Titres : versions, intros, titre d'affichage ─────────────────────────────────
_SKIP_RX = re.compile(r"\b(intro|outro|interlude|skit|prelude|prologue|epilogue|reprise|interview|"
                      r"commentary|commentaire|voice memo|voicemail)\b")
# Versions qu'on ne propose PAS (le clip officiel est celui de l'original)…
_STRONG_VARIANT_RX = re.compile(
    r"\b(remix|rmx|live|en direct|en concert|concert|acoustic|acoustique|instrumental|instru|karaoke|"
    r"sped up|speed up|slowed|nightcore|8d|cover|unplugged|stripped|piano|orchestral|symphonic|"
    r"symphonique|demo|a ?cappella|acapella|reverb|lofi|lo fi|bootleg|rework|french|francais|francaise|"
    r"spanish|espanol|english version|version anglaise|italiano|portugues)\b")
# … sauf ces « décorations » qui désignent l'original (Radio Edit, Remastered, feat., From…)
_ORIG_RX = re.compile(
    r"\b(radio edit|radio mix|radio version|original mix|original version|extended mix|extended version|"
    r"extended|album version|single version|main version|clean|explicit|remaster(?:ed)?|mono|stereo|"
    r"feat|ft|featuring|with|from|deluxe|bonus|taylors version|edit|single|bande originale|soundtrack|"
    r"theme|prod)\b")
_VARIANT_RX = re.compile(r"\b(mix|version|vip|flip|dub|session|sessions|rehearsal)\b")
_BASE_TAIL_VARIANT = re.compile(r"\s(remix|rmx|instrumental|sped up|slowed|nightcore|8d)$")
# Décorations retirées du titre affiché / cherché (« (feat. X) », « - Remastered 2011 »…)
_DROP_DECOR = re.compile(
    r"\b(feat|ft|featuring|with|prod|remaster(?:ed)?|radio edit|radio mix|radio version|edit|"
    r"original mix|original version|extended mix|extended version|album version|single version|"
    r"main version|explicit|clean|mono|stereo|deluxe|bonus|taylors version|from|bande originale|"
    r"soundtrack|official|video|audio|lyrics?)\b")
_BAD_ARTIST_RX = re.compile(r"^(various|va|unknown|inconnu|divers|artistes? divers|multi ?interpr|"
                            r"compilation|original soundtrack|soundtrack|ost|spotify|youtube|deezer|"
                            r"karaoke|top hits|the hit crew|tribute)\b")


def _decor(title: str) -> tuple:
    """(titre de base, [décorations]) : contenus entre () [] {} + parties après « - »."""
    s = unicodedata.normalize("NFKC", str(title or ""))
    decos = re.findall(r"[\(\[\{]([^\(\)\[\]\{\}]*)[\)\]\}]", s)
    parts = re.split(r"\s+[-–—]\s+", music._strip_parens(s))
    return parts[0].strip(), decos + parts[1:]


def _kind(title: str) -> str:
    """"orig" (l'original, éventuellement Radio Edit / Remastered / feat.), "variant"
    (live, remix, acoustique… : la VERSION n'est pas dans le nom d'origine) ou "skip"
    (intro, skit, interlude…)."""
    base, decos = _decor(title)
    nb = music._clip_norm(base)
    if not nb or _SKIP_RX.search(nb):
        return "skip"
    for d in decos:
        nd = music._clip_norm(d)
        if not nd:
            continue
        if _SKIP_RX.search(nd):
            return "skip"
        if _STRONG_VARIANT_RX.search(nd):
            return "variant"
        if _ORIG_RX.search(nd):
            continue
        if _VARIANT_RX.search(nd):
            return "variant"
    if len(nb.split()) >= 2 and _BASE_TAIL_VARIANT.search(nb):
        return "variant"
    return "orig"


def _display_title(title: str, artist: str) -> str:
    """Titre affiché et cherché : « Wolves (feat. X) [Remastered] » → « Wolves » ; les
    parenthèses qui font partie du nom restent (« Who Do I Call Now? (Hellbent) »)."""
    s = unicodedata.normalize("NFKC", str(title or "")).strip()
    parts = re.split(r"\s+[-–—]\s+", s, maxsplit=1)
    if len(parts) == 2 and music._clip_akey(parts[0]) in {music._clip_akey(artist),
                                                           music._clip_akey(music._primary(artist))}:
        s = parts[1]                                       # étiquette « Artiste - Titre »
    s = re.sub(r"\s*[\(\[\{]([^\(\)\[\]\{\}]*)[\)\]\}]",
               lambda m: "" if _DROP_DECOR.search(music._clip_norm(m.group(1))) else m.group(0), s)
    m = re.search(r"\s+[-–—]\s+(.+)$", s)
    if m and _DROP_DECOR.search(music._clip_norm(m.group(1))):
        s = s[:m.start()]
    s = re.sub(r"\s+(?:feat\.?|ft\.?|featuring)\s.*$", "", s, flags=re.I)
    s = re.sub(r"\s{2,}", " ", s).strip(" -–—")
    return s or str(title or "").strip()


def _bad_artist(name: str, mk: str) -> bool:
    if not mk or len(mk) < 2 or mk in music._CLIP_NO_ARTIST:
        return True
    n = music._clip_norm(name)
    return not n or bool(_BAD_ARTIST_RX.search(n))


# ── Vivier : calcul local ────────────────────────────────────────────────────────
def _day_start() -> float:
    lt = time.localtime()
    return time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1))


def _signals(c) -> tuple:
    """Écoutes, scores (apprentissage) et likes de TOUS les comptes, par titre."""
    plays = {r[0]: r[1] for r in c.execute("SELECT item_id, COUNT(*) FROM plays GROUP BY item_id")}
    scores = {r[0]: float(r[1] or 0) for r in c.execute(
        "SELECT item_id, SUM(score) FROM track_scores GROUP BY item_id")}
    likes = {r[0]: r[1] for r in c.execute("SELECT item_id, COUNT(*) FROM music_liked GROUP BY item_id")}
    return plays, scores, likes


def _collect(c, only_mk: str | None = None) -> tuple:
    """Titres de la biblio regroupés par morceau (clé artiste|titre normalisé) + poids des
    artistes. Un groupe est « original » s'il contient au moins une version d'origine."""
    plays, scores, likes = _signals(c)
    arts, groups = {}, {}
    sql = "SELECT id, title, artist, primary_artist, merge_key, duration, dz_rank FROM tracks"
    for r in c.execute(sql + (" WHERE merge_key=?" if only_mk else ""), (only_mk,) if only_mk else ()):
        name = (r["primary_artist"] or music._primary(r["artist"] or "")).strip()
        mk = r["merge_key"] or music._merge_key(name)
        if _bad_artist(name, mk):
            continue
        tid = r["id"]
        p, sc, lk = plays.get(tid, 0), scores.get(tid, 0.0), likes.get(tid, 0)
        a = arts.get(mk)
        if a is None:
            a = arts[mk] = {"name": name, "n": 0, "plays": 0, "likes": 0, "score": 0.0}
        a["n"] += 1
        a["plays"] += p
        a["likes"] += lk
        a["score"] += max(0.0, sc)
        kind = _kind(r["title"])
        if kind == "skip":
            continue
        dur = float(r["duration"] or 0)
        if dur and (dur < 60 or dur > 900):
            continue
        disp = _display_title(r["title"], name)
        tn = music._clip_tnorm(disp, [name, r["artist"] or ""])
        if len(tn.replace(" ", "")) < 2:
            continue
        key = f"{mk}|{tn}"
        g = groups.get(key)
        if g is None:
            g = groups[key] = {"key": key, "mk": mk, "artist": name, "title": disp, "track_id": tid,
                               "orig": False, "dz": 0, "plays": 0, "score": 0.0, "likes": 0, "best": -1}
        g["plays"] += p
        g["score"] += max(0.0, sc)
        g["likes"] += lk
        dz = int(r["dz_rank"] or 0)
        g["dz"] = max(g["dz"], dz)
        if kind == "orig":
            rank = dz + p * 20000 + lk * 100000
            if not g["orig"] or rank > g["best"]:
                g.update(orig=True, best=rank, track_id=tid, title=disp)
    return groups, arts


def _track_pop(g: dict) -> float:
    pop = min(1.0, (g["dz"] or 0) / 1e6)
    return 4.0 * pop * pop + 2.0 * math.log1p(g["plays"]) + 0.5 * min(12.0, g["score"]) \
        + 3.0 * min(3, g["likes"])


def _artist_aff(a: dict) -> float:
    return 0.8 * math.log1p(a["n"]) + 1.2 * math.log1p(a["plays"]) + 1.0 * min(3, a["likes"]) \
        + 0.04 * min(50.0, a["score"])


def _select(groups: dict, arts: dict, idx: dict, expand: bool = False) -> tuple:
    """Candidats retenus : au plus 12 par artiste (80 pour une page artiste) ; artiste SANS
    aucun clip → ses 1 à 3 titres les plus populaires, avec un gros bonus de priorité."""
    by_mk, have_keys = {}, set()
    for g in groups.values():
        if not g["orig"]:
            continue                                     # que des versions (live, remix…) : rien
        if music._clip_have(g["artist"], g["title"], idx):
            have_keys.add(g["key"])
            continue
        by_mk.setdefault(g["mk"], []).append(g)
    pool = []
    for mk, gs in by_mk.items():
        a = arts[mk]
        no_clip = not (idx["by_any"].get(music._clip_akey(a["name"])) or idx["by_any"].get(mk))
        if expand:
            k = _ARTIST_EXPAND
        elif no_clip:
            k = 1 if a["n"] <= 2 else (2 if a["n"] <= 6 else 3)
        else:
            k = _PER_ARTIST
        aff = _artist_aff(a)
        gs.sort(key=lambda g: -_track_pop(g))
        for g in gs[:k]:
            pool.append({**g, "source": "artist" if no_clip else "track",
                         "prio": round(_track_pop(g) + aff + (3.0 if no_clip else 0.0), 3)})
    return pool, have_keys


def _store(c, pool: list, have_keys: set, idx: dict, scope_mk: str | None = None) -> None:
    """Fusionne le vivier calculé avec la base : nouveaux → « pending » ; existants gardent
    leur résolution YouTube (priorité / titre mis à jour) ; ceux qui ont maintenant leur
    clip → « have » ; candidats en attente sortis du vivier → retirés (les résolus restent,
    tant que leur titre est encore dans la bibliothèque)."""
    now = time.time()
    src = music._clip_src_map()
    q = "SELECT key, mk, status, yt_id, track_id, checked_at FROM clip_suggest"
    rows = {r["key"]: dict(r) for r in c.execute(q + (" WHERE mk=?" if scope_mk else ""),
                                                 (scope_mk,) if scope_mk else ())}
    keys = set()
    for p in pool:
        keys.add(p["key"])
        old = rows.get(p["key"])
        if old is None:
            c.execute("""INSERT INTO clip_suggest(key, mk, artist, title, track_id, source, prio, status)
                         VALUES(?,?,?,?,?,?,?,'pending')""",
                      (p["key"], p["mk"], p["artist"], p["title"], p["track_id"], p["source"], p["prio"]))
            continue
        st = old["status"] or "pending"
        if st == "have" and not music._clip_by_yt(old["yt_id"] or "", idx, src):
            st = "ok" if old["yt_id"] else "pending"       # le clip a disparu depuis : re-suggérable
        elif st == "ok" and music._clip_by_yt(old["yt_id"] or "", idx, src):
            st = "have"
        c.execute("""UPDATE clip_suggest SET mk=?, artist=?, title=?, track_id=?, source=?, prio=?, status=?
                     WHERE key=?""",
                  (p["mk"], p["artist"], p["title"], p["track_id"], p["source"], p["prio"], st, p["key"]))
    for k in have_keys & set(rows):
        c.execute("UPDATE clip_suggest SET status='have' WHERE key=?", (k,))
    if scope_mk is None:
        tracks = {r[0] for r in c.execute("SELECT id FROM tracks")}
        with _lock:
            prio = {mk for mk, ts in _prio_artists.items() if now - ts < _PRIO_TTL}
        for k, old in rows.items():
            if k in keys or k in have_keys:
                continue
            stale_none = old["status"] == "none" and (old["checked_at"] or 0) < now - _NONE_RETRY
            if (old["status"] == "pending" and old["mk"] not in prio) or stale_none \
                    or old["track_id"] not in tracks:
                c.execute("DELETE FROM clip_suggest WHERE key=?", (k,))
    c.commit()


def _meta_get(c, key: str) -> str:
    r = c.execute("SELECT val FROM reco_meta WHERE key=?", (key,)).fetchone()
    return r[0] if r else ""


def _pool_at() -> float:
    with _lock:
        if _state["pool_at"]:
            return _state["pool_at"]
    c = music._conn()
    try:
        music._init_db(c)
        v = float(_meta_get(c, "clipsug_pool_at") or 0)
    except Exception:
        v = 0.0
    finally:
        c.close()
    with _lock:
        _state["pool_at"] = v
    return v


def build_pool() -> int | None:
    """(Re)calcule le vivier — local, sans réseau. None si un calcul est déjà en cours."""
    if not _pool_lock.acquire(blocking=False):
        return None
    t0 = time.time()
    with _lock:
        _state["building"] = True
    try:
        try:
            n_src = music._clip_src_backfill()   # liens YouTube des anciens clips (.json voisins)
            if n_src:
                print(f"[clipsuggest] {n_src} lien(s) YouTube d'anciens clips retenus", flush=True)
        except Exception as exc:
            print(f"[clipsuggest] liens des anciens clips : {ascii(str(exc))[:160]}", flush=True)
        c = music._conn()
        try:
            music._init_db(c)
            idx = music._clip_index(force=True)
            groups, arts = _collect(c)
            pool, have_keys = _select(groups, arts, idx)
            _store(c, pool, have_keys, idx)
            now = time.time()
            c.execute("INSERT OR REPLACE INTO reco_meta(key, val) VALUES('clipsug_pool_at', ?)", (str(now),))
            c.commit()
        finally:
            c.close()
        ms = int((time.time() - t0) * 1000)
        n_art = len({p["mk"] for p in pool if p["source"] == "artist"})
        with _lock:
            _state.update(pool_at=now, pool_size=len(pool), pool_ms=ms)
        print(f"[clipsuggest] vivier : {len(pool)} candidats, {n_art} artistes sans clip ({ms} ms)",
              flush=True)
        return len(pool)
    finally:
        with _lock:
            _state["building"] = False
        _pool_lock.release()


def _ensure_artist(mk: str) -> int:
    """Page artiste : jusqu'à 80 candidats pour CET artiste, ajoutés « pending »."""
    now = time.time()
    with _lock:
        if now - _expanded.get(mk, 0) < _PRIO_TTL:
            return 0
        _expanded[mk] = now
    with _pool_lock:
        c = music._conn()
        try:
            music._init_db(c)
            idx = music._clip_index()
            groups, arts = _collect(c, only_mk=mk)
            if mk not in arts:
                return 0
            pool, have_keys = _select(groups, arts, idx, expand=True)
            existing = {r[0] for r in c.execute("SELECT key FROM clip_suggest WHERE mk=?", (mk,))}
            n = 0
            for p in pool:
                if p["key"] in existing:
                    continue
                c.execute("""INSERT INTO clip_suggest(key, mk, artist, title, track_id, source, prio, status)
                             VALUES(?,?,?,?,?,?,?,'pending')""",
                          (p["key"], p["mk"], p["artist"], p["title"], p["track_id"], p["source"], p["prio"]))
                n += 1
            for k in have_keys & existing:
                c.execute("UPDATE clip_suggest SET status='have' WHERE key=?", (k,))
            c.commit()
            return n
        finally:
            c.close()


# ── Résolution YouTube : le clip OFFICIEL de chaque candidat ────────────────────────
_YT_BAD = re.compile(
    r"\b(lyrics?|paroles|letra|testo|audio|visuali[sz]er|cover|covers|reaction|react|karaoke|"
    r"instrumental|live|concert|remix|rmx|sped up|speed up|slowed|nightcore|8d|tutorial|lesson|"
    r"fan|fans|fanmade|fan made|fan video|non officiel|unofficial|pas officiel|concept|teaser|trailer|"
    r"preview|snippet|hours?|loop|shorts|behind the scenes|making|dance practice|choreography|"
    r"dance cover|performance|acoustic|acoustique|unplugged|reversed|bass boosted|extended|mashup|"
    r"medley|parody|parodie|amv|tiktok|interview|vlog|piano|athome|at home|legendado|subtitulado|"
    r"traducida|traduction|traduzione|vostfr|sous titres?)\b")
# En plus, pour une chaîne qui n'est NI celle de l'artiste NI VEVO : « 8K AI-ENHANCED »…
_YT_BAD_UNTRUSTED = re.compile(r"\b(remaster(?:ed)?|8k|60fps|ai|enhanced|upscaled?|4k)\b")
_YT_OFFICIAL = re.compile(r"\b(official (?:music )?video|official mv|clip officiel|video officielle|"
                          r"video oficial|music video|official m v|m v|mv)\b")
_LABEL_RX = re.compile(r"(records|recordings|entertainment|labels?|studios|productions|music ?group|"
                       r"musique|vevo|officiel|official|oficial)")
_ARTIST_CH_SUFFIX = {"", "official", "officiel", "oficial", "vevo", "music", "musique", "tv", "channel",
                     "band", "officialmusic", "officialchannel", "officialtv", "officialvevo", "records"}
_YT_NOISE = {"official", "officiel", "officielle", "music", "musical", "video", "clip", "mv", "m", "v",
             "hd", "4k", "uhd", "hq", "feat", "ft", "featuring", "with", "x", "and", "et", "the", "vevo",
             "prod", "by", "new", "version", "remastered", "remaster", "explicit", "clean", "director",
             "directors", "cut", "full", "song", "nouveau", "premiere", "exclusive", "60fps", "8k", "dir",
             "y", "e", "a", "de", "la", "le", "les", "du", "des", "vs", "ost", "from", "movie", "film"}


def _trust(e: dict, artist: str, nt: str) -> int:
    """Confiance dans la CHAÎNE : 3 = celle de l'artiste (« Avicii », « officialpsy »,
    « TaylorSwiftVEVO ») ; 2 = un label (« … Records », « … Entertainment ») ; 1 = autre chaîne,
    acceptée seulement si le titre dit « Official Video / Clip officiel / MV » ET ≥ 20 M de
    vues (réupload du vrai clip) ; 0 = refusé (fan, réupload douteuse)."""
    ch = music._clip_norm(e.get("channel") or "")
    cch = ch.replace(" ", "")
    if cch.endswith("vevo"):
        return 3
    for n in {artist, music._primary(artist), *music._clip_artists(artist)}:
        ac = music._clip_norm(n).replace(" ", "")
        if len(ac) >= 2 and ac in cch and cch.replace(ac, "", 1) in _ARTIST_CH_SUFFIX:
            return 3
    mk = music._merge_key(artist)                       # (G)I-DLE → « idle »
    if len(mk) >= 3 and mk in cch and cch.replace(mk, "", 1) in _ARTIST_CH_SUFFIX:
        return 3
    if cch and _LABEL_RX.search(cch):
        return 2
    if _YT_OFFICIAL.search(nt) and int(e.get("views") or 0) >= 20_000_000:
        return 1
    return 0


def _artist_in(artist: str, nt: str, nch: str) -> bool:
    """L'artiste apparaît dans le titre YouTube (sa TÊTE, avant « - » / « : » s'il y en a un)
    ou dans la chaîne (« TaylorSwiftVEVO »)."""
    ct, cch = nt.replace(" ", ""), nch.replace(" ", "")
    names = [artist, music._primary(artist), *music._clip_artists(artist)]
    for n in names:
        an = music._clip_norm(n)
        ac = an.replace(" ", "")
        if not ac:
            continue
        if len(ac) >= 4:
            if ac in ct or ac in cch:
                return True
        elif f" {an} " in f" {nt} " or f" {an} " in f" {nch} " or cch.startswith(ac):
            return True
    mk = music._merge_key(artist)                       # (G)I-DLE → « idle » (parenthèses ôtées)
    return len(mk) >= 4 and (mk in ct or mk in cch)


def _verify(e: dict, artist: str, title: str) -> int:
    """Vrai clip officiel DU BON MORCEAU ? → niveau de confiance de la chaîne (cf. _trust),
    0 = refusé. Exige : bon artiste (tête du titre ou chaîne), tous les mots du titre, pas
    une autre version (paroles, audio, live, remix, reprise, fan, non officiel…), peu de
    mots en trop (pas une compilation / un autre morceau)."""
    yt_t, ch = e.get("title") or "", e.get("channel") or ""
    d = int(e.get("duration") or 0)
    if d and not (60 <= d <= 900):
        return 0
    if ch.strip().lower().endswith("- topic"):
        return 0                                       # audio seul sur image fixe
    nt, nch = music._clip_norm(yt_t), music._clip_norm(ch)
    bare = music._strip_parens(unicodedata.normalize("NFKC", yt_t))
    parts = re.split(r"\s+[-–—|:]\s+|\s*[:|｜]\s+", bare, maxsplit=1)
    head = music._clip_norm(parts[0]) if len(parts) == 2 else nt
    if not _artist_in(artist, head, nch):              # « 2CELLOS - Wake Me Up - Avicii » : reprise
        return 0
    tn = music._clip_tnorm(title, [artist])
    yw = set(nt.split())
    tw = tn.split()
    if not tw:
        return 0
    if any(w not in yw for w in tw) and tn.replace(" ", "") not in nt.replace(" ", ""):
        return 0
    allowed = set(music._clip_norm(title).split()) | set(tw) | set(music._clip_norm(artist).split())
    if any(not set(m.group(0).split()) <= allowed for m in _YT_BAD.finditer(nt)):
        return 0                                       # paroles, audio, live, remix, fan… non demandés
    tier = _trust(e, artist, nt)
    if tier < 3 and any(not set(m.group(0).split()) <= allowed for m in _YT_BAD_UNTRUSTED.finditer(nt)):
        return 0
    nb = music._clip_norm(bare)
    aw = set(music._clip_norm(" ".join([artist, *music._clip_artists(artist)])).split())
    left = [w for w in nb.split() if w not in _YT_NOISE and w not in aw and w not in allowed
            and not w.isdigit()]
    return tier if len(left) <= 4 else 0


def _pick(entries: list, artist: str, title: str):
    """Les meilleurs clips selon ytdl.pick_clip, VÉRIFIÉS ; parmi eux la chaîne la plus sûre
    (artiste / VEVO > label > réupload très vue). None si aucun ne passe."""
    import ytdl
    pool = [e for e in (entries or []) if e and e.get("id") and not e.get("live")]
    q = f"{artist} {title}"
    best, best_tier = None, 0
    for _ in range(5):
        cand = ytdl.pick_clip(pool, q)
        if not cand:
            break
        t = _verify(cand, artist, title)
        if t > best_tier:
            best, best_tier = cand, t
        if t == 3:
            break
        pool = [e for e in pool if e is not cand]
    return best


def resolve(row: dict) -> str:
    """Cherche le clip officiel d'un candidat et range le résultat : "ok" | "none" | "have"."""
    import ytdl
    a, t = row["artist"], row["title"]
    picked = None
    for i, q in enumerate((f"{a} {t} official music video", f"{a} {t}")):
        if i:
            time.sleep(_SEARCH_GAP)
        entries = ytdl.search(q, 8)
        with _lock:
            _state["searches"] += 1
        picked = _pick(entries, a, t)
        if picked:
            break
    now = time.time()
    status, vals = "none", (None, None, None, None, None)
    if picked:
        yid = picked["id"]
        have = music._clip_by_yt(yid) or music._clip_have(a, t)
        status = "have" if have else "ok"
        vals = (yid, (picked.get("title") or "")[:300], (picked.get("channel") or "")[:120],
                int(picked.get("duration") or 0), int(picked.get("views") or 0))
    c = music._conn()
    try:
        c.execute("""UPDATE clip_suggest SET status=?, yt_id=?, yt_title=?, channel=?, duration=?, views=?,
                     checked_at=? WHERE key=?""", (status, *vals, now, row["key"]))
        c.commit()
    finally:
        c.close()
    with _lock:
        _state["last_activity"] = now
        _state["last"] = {"key": row["key"], "artist": a, "title": t, "status": status,
                          "yt_title": vals[1] or "", "at": now}
        _state["found" if status == "ok" else "missed"] += 1
        n = _state["found"] + _state["missed"]
        found, missed = _state["found"], _state["missed"]
    if n % 25 == 0:
        print(f"[clipsuggest] {n} recherches depuis le demarrage : {found} clips trouves, "
              f"{missed} sans clip officiel", flush=True)
    return status


# ── Fil de fond ─────────────────────────────────────────────────────────────────
def _set_state(st: str) -> None:
    with _lock:
        if _state["state"] != st:
            _state["since"] = time.time()
        _state["state"] = st


def _ytdl_ready() -> bool:
    """Seulement dans le VRAI serveur : ytdl.start() n'est appelé que dans server.py __main__."""
    try:
        import ytdl
        return bool(ytdl._cfg.get("started"))
    except Exception:
        return False


def _ytdl_busy() -> str:
    """La file de téléchargement travaille (ou yt-dlp se met à jour) → on se tait."""
    try:
        import ytdl
        if ytdl._upd.get("updating"):
            return "mise à jour de yt-dlp"
        with ytdl._lock:
            if any(j["status"] in ("queued", "running") for j in ytdl._jobs):
                return "téléchargements en cours"
    except Exception:
        return "file de téléchargement indisponible"
    return ""


def _resolved_today(c=None) -> int:
    own = c is None
    c = c or music._conn()
    try:
        return c.execute("SELECT COUNT(*) FROM clip_suggest WHERE checked_at>=?", (_day_start(),)).fetchone()[0]
    finally:
        if own:
            c.close()


def _next_candidate() -> tuple:
    """(candidat, prioritaire?) : artistes demandés d'abord, puis la priorité globale ;
    « aucun clip » de plus de 14 jours retentés après les nouveaux."""
    now = time.time()
    with _lock:
        prio = [mk for mk, ts in _prio_artists.items() if now - ts < _PRIO_TTL]
    c = music._conn()
    try:
        if prio:
            ph = ",".join("?" * len(prio))
            r = c.execute(f"""SELECT * FROM clip_suggest WHERE status='pending' AND mk IN ({ph})
                              ORDER BY prio DESC LIMIT 1""", prio).fetchone()
            if r:
                return dict(r), True
        r = c.execute("""SELECT * FROM clip_suggest WHERE status='pending'
                         OR (status='none' AND COALESCE(checked_at, 0) < ?)
                         ORDER BY (status='pending') DESC, prio DESC LIMIT 1""", (now - _NONE_RETRY,)).fetchone()
        return (dict(r) if r else None), False
    finally:
        c.close()


def _worker() -> None:
    with _lock:
        _state["alive"] = True
    _set_state("démarrage")
    time.sleep(_START_DELAY)
    fails, fail_key = 0, ("", 0)
    while True:
        row = None
        try:
            if not _ytdl_ready():
                _set_state("en attente du serveur")
                _wake.wait(60)
                _wake.clear()
                continue
            if music._scan["running"] or media_work.playback_active():
                _set_state("priorité à la lecture ou au scan en cours")
                time.sleep(20)
                continue
            if time.time() - _pool_at() >= _POOL_EVERY:
                _set_state("calcul du vivier")
                build_pool()
            busy = _ytdl_busy()
            if busy:
                _set_state("pause : " + busy)
                _wake.wait(20)
                _wake.clear()
                continue
            row, prio = _next_candidate()
            if row is None:
                _set_state("rien à chercher")
                _wake.wait(600)
                _wake.clear()
                continue
            if _resolved_today() >= _DAILY_CAP + (_PRIO_EXTRA if prio else 0):
                _set_state("plafond du jour atteint")
                _wake.wait(900)
                _wake.clear()
                continue
            _set_state("recherche" + (" (artiste demandé)" if prio else ""))
            resolve(row)
            fails = 0
            time.sleep(_SEARCH_GAP)
        except media_work.Busy:
            _set_state("recherche différée : priorité à la lecture")
            _wake.wait(15)
            _wake.clear()
        except Exception as exc:
            fails += 1
            msg = ascii(str(exc))[:200]
            with _lock:
                _state["errors"] += 1
                _state["last_error"] = msg
            print(f"[clipsuggest] erreur : {msg[:160]}", flush=True)
            # Le MÊME candidat échoue 3 fois de suite → « aucun clip » (retenté dans 14 jours)
            k = (row or {}).get("key") or ""
            fail_key = (k, fail_key[1] + 1) if k and k == fail_key[0] else (k, 1)
            if k and fail_key[1] >= 3:
                try:
                    c = music._conn()
                    c.execute("UPDATE clip_suggest SET status='none', checked_at=? WHERE key=?", (time.time(), k))
                    c.commit()
                    c.close()
                except Exception:
                    pass
                fail_key = ("", 0)
            _set_state("erreur, nouvel essai bientôt")
            time.sleep(min(1800, 60 * fails))


def start() -> None:
    """Démarre le fil de fond (une fois). Appelé par music.prefetch_music()."""
    if not _ENABLED or _started[0]:
        return
    _started[0] = True
    threading.Thread(target=_worker, name="clipsuggest", daemon=True).start()


def _worker_on() -> bool:
    with _lock:
        alive = _state["alive"]
    return alive and _ytdl_ready()


# ── Classement PAR COMPTE ───────────────────────────────────────────────────────
def _user_aff(c, uid) -> tuple:
    """Ce que CE compte écoute : par morceau (clé artiste|titre) et par artiste (clé de fusion)."""
    hit = _aff_cache.get(uid)
    if hit and time.time() - hit[0] < 60:
        return hit[1]
    tk, ak = {}, {}

    def put(r, field, val):
        name = (r["primary_artist"] or music._primary(r["artist"] or "")).strip()
        mk = r["merge_key"] or music._merge_key(name)
        key = f"{mk}|{music._clip_tnorm(_display_title(r['title'], name), [name, r['artist'] or ''])}"
        for d, k in ((tk, key), (ak, mk)):
            e = d.setdefault(k, {"plays": 0, "score": 0.0, "like": 0})
            e[field] += val

    cols = "t.title, t.artist, t.primary_artist, t.merge_key"
    for r in c.execute(f"""SELECT {cols}, p.n FROM (SELECT item_id, COUNT(*) n FROM plays WHERE user_id=?
                           GROUP BY item_id) p JOIN tracks t ON t.id=p.item_id""", (uid,)):
        put(r, "plays", int(r["n"] or 0))
    for r in c.execute(f"""SELECT {cols}, s.score FROM track_scores s JOIN tracks t ON t.id=s.item_id
                           WHERE s.user_id=? AND s.score!=0""", (uid,)):
        put(r, "score", float(r["score"] or 0))
    for r in c.execute(f"""SELECT {cols} FROM music_liked l JOIN tracks t ON t.id=l.item_id
                           WHERE l.user_id=?""", (uid,)):
        put(r, "like", 1)
    with _lock:
        _aff_cache[uid] = (time.time(), (tk, ak))
        while len(_aff_cache) > 50:
            _aff_cache.pop(next(iter(_aff_cache)), None)
    return tk, ak


def _score(base: float, ut: dict | None, ua: dict | None) -> float:
    s = float(base or 0)
    if ut:
        s += 2.5 * math.log1p(ut["plays"]) + 0.4 * max(-6.0, min(12.0, ut["score"])) + 4.0 * min(1, ut["like"])
    if ua:
        s += 1.2 * math.log1p(ua["plays"]) + 0.08 * max(-10.0, min(40.0, ua["score"])) + 1.5 * min(3, ua["like"])
    return s


def _reason(ut: dict | None, ua: dict | None, no_clip: bool, dz: int) -> str:
    if ut and ut["like"]:
        return "Tu l'as aimé"
    if ut and (ut["plays"] >= 3 or ut["score"] >= 3):
        return "Tu l'écoutes souvent"
    if no_clip:
        return "Aucun clip de cet artiste pour l'instant"
    if ua and (ua["plays"] >= 5 or ua["like"] or ua["score"] >= 8):
        return "Un de tes artistes"
    if dz >= 850000:
        return "Un de ses titres phares"
    return "Dans ta musique"


def _diversify(items: list) -> list:
    """Pas deux clips du même artiste d'affilée (quand c'est possible)."""
    out, rest = [], list(items)
    while rest:
        prev = out[-1]["_mk"] if out else None
        i = next((k for k in range(min(len(rest), 60)) if rest[k]["_mk"] != prev), 0)
        out.append(rest.pop(i))
    return out


def _job_brief(j: dict | None) -> dict | None:
    if not j:
        return None
    return {"id": j.get("id"), "status": j.get("status"), "pct": j.get("pct") or 0,
            "phase": j.get("phase") or "", "position": j.get("position") or 0}


def _artist_mk(name: str) -> str:
    return music._merge_key(music._primary(name)) if name else ""


def suggestions(uid, artist: str = "", limit: int = 30, offset: int = 0) -> dict:
    """Liste classée POUR CE COMPTE (cf. route GET /api/music/clip-suggestions)."""
    mk = _artist_mk(artist)
    if artist and mk:
        _ensure_artist(mk)
    idx = music._clip_index()
    src = music._clip_src_map()
    jobs = music._clip_active_jobs()
    c = music._conn()
    try:
        music._init_db(c)
        q = """SELECT s.*, COALESCE(t.dz_rank, 0) AS dz FROM clip_suggest s
               LEFT JOIN tracks t ON t.id=s.track_id WHERE s.status='ok'"""
        rows = [dict(r) for r in c.execute(q + (" AND s.mk=?" if mk else ""), (mk,) if mk else ())]
        hidden = {r[0] for r in c.execute("SELECT key FROM clip_suggest_hide WHERE user_id=?", (uid,))}
        blocked = {r[0] for r in c.execute("SELECT merge_key FROM blocked_artists WHERE user_id=?", (uid,))}
        tk, ak = _user_aff(c, uid)
        items, now_have, seen_yt = [], [], {}
        for r in rows:
            if r["key"] in hidden or r["mk"] in blocked:
                continue
            yid = r["yt_id"] or ""
            if not yid:
                continue
            if music._clip_by_yt(yid, idx, src) or music._clip_have(r["artist"], r["title"], idx):
                now_have.append(r["key"])                  # téléchargé depuis : plus une suggestion
                continue
            ut, ua = tk.get(r["key"]), ak.get(r["mk"])
            no_clip = not (idx["by_any"].get(music._clip_akey(r["artist"])) or idx["by_any"].get(r["mk"]))
            sc = _score(r["prio"], ut, ua)
            it = {"key": r["key"], "artist": r["artist"], "title": r["title"],
                  "reason": _reason(ut, ua, no_clip, int(r["dz"] or 0)),
                  "source": r["source"] or "track", "no_clip_artist": no_clip,
                  "yt": {"id": yid, "title": r["yt_title"] or "", "channel": r["channel"] or "",
                         "duration": int(r["duration"] or 0), "views": int(r["views"] or 0),
                         "url": f"https://www.youtube.com/watch?v={yid}",
                         "thumb": f"/api/music/yt-thumb/{yid}"},
                  "job": _job_brief(jobs.get(yid)), "_mk": r["mk"], "_s": sc}
            prev = seen_yt.get(yid)                         # même clip pour deux titres : le mieux classé
            if prev is not None:
                if prev["_s"] >= sc:
                    continue
                items.remove(prev)
            seen_yt[yid] = it
            items.append(it)
        if now_have:
            c.executemany("UPDATE clip_suggest SET status='have' WHERE key=?", [(k,) for k in now_have])
            c.commit()
        pend_q = "SELECT COUNT(*) FROM clip_suggest WHERE status='pending'"
        pending = c.execute(pend_q + (" AND mk=?" if mk else ""), (mk,) if mk else ()).fetchone()[0]
    finally:
        c.close()
    items.sort(key=lambda x: -x["_s"])
    if not mk:
        items = _diversify(items)
    total = len(items)
    page = items[offset:offset + limit]
    for it in page:
        it.pop("_mk", None)
        it.pop("_s", None)
    worker = _worker_on()
    if mk:
        if pending:
            with _lock:
                _prio_artists[mk] = time.time()        # résolution PRIORITAIRE de cet artiste
            _wake.set()
        building = worker and pending > 0
    else:
        never = not _pool_at()
        if never and worker:
            threading.Thread(target=build_pool, daemon=True).start()
        with _lock:
            b = _state["building"]
        building = b or (worker and (never or (pending > 0 and total < 12)))
    return {"ok": True, "items": page, "total": total, "building": bool(building), "pending": int(pending)}


# ── Routes ──────────────────────────────────────────────────────────────────────
def register_routes(app, admin_check=None, current_user=None) -> None:
    if current_user:
        _cur_user[0] = current_user
    if admin_check:
        _admin[0] = admin_check

    def _user():
        u = _cur_user[0]() or {}
        return u if u.get("id") else None

    def _is_admin() -> bool:
        try:
            return bool(_admin[0]())
        except Exception:
            return False

    @app.route("/api/music/clip-suggestions")
    def _cs_list():
        u = _user()
        if not u:
            return jsonify({"ok": False, "error": "Connexion requise"}), 401
        try:
            limit = max(1, min(500, int(request.args.get("limit") or 30)))
            offset = max(0, int(request.args.get("offset") or 0))
        except ValueError:
            return jsonify({"ok": False, "error": "limit / offset invalides"}), 400
        artist = (request.args.get("artist") or "").strip()[:200]
        return jsonify(suggestions(u["id"], artist, limit, offset))

    @app.route("/api/music/clip-suggestions/download", methods=["POST"])
    def _cs_download():
        u = _user()
        if not u:
            return jsonify({"ok": False, "error": "Connexion requise"}), 401
        key = str((request.get_json(silent=True) or {}).get("key") or "").strip()[:400]
        if not key:
            return jsonify({"ok": False, "error": "key manquante"}), 400
        c = music._conn()
        try:
            r = c.execute("SELECT * FROM clip_suggest WHERE key=?", (key,)).fetchone()
        finally:
            c.close()
        if not r:
            return jsonify({"ok": False, "error": "Suggestion inconnue"}), 404
        r = dict(r)
        yid = r.get("yt_id") or ""
        if not yid:
            return jsonify({"ok": False, "error": "Clip officiel pas encore trouvé"}), 409
        url = f"https://www.youtube.com/watch?v={yid}"
        artist, title = r["artist"], r["title"]
        # ANTI-DOUBLON : déjà là (même lien, ou même artiste + titre) → on le dit, rien en file
        have = music._clip_lookup(url=url, artist=artist, title=title)
        if have:
            cc = music._conn()
            try:
                cc.execute("UPDATE clip_suggest SET status='have' WHERE key=?", (key,))
                cc.commit()
            finally:
                cc.close()
            return jsonify({"ok": True, "exists": True, "match": have["match"],
                            "video": {k: have[k] for k in ("id", "title", "artist")}})
        jb = music._clip_active_job(yt_id=yid)
        if jb:                                          # déjà en file / en cours : la même tâche
            return jsonify({"ok": True, "exists": False, "already_queued": True,
                            "request_id": jb.get("req_id"), "job": jb})
        import ytdl
        name = u.get("username") or ""
        with ytdl._lock:
            mine = sum(1 for j in ytdl._jobs if j["kind"] == "clip" and j.get("user") == name
                       and j["status"] in ("queued", "running"))
        if mine >= _MAX_USER_JOBS:
            return jsonify({"ok": False, "error": f"Déjà {mine} clips en file pour ton compte : "
                                                  "attends qu'ils soient téléchargés."}), 429
        q = f"{artist} - {title}"[:200]
        c = music._conn()
        try:
            cur = c.execute("""INSERT INTO mv_requests(user_id, username, query, status, note, created_at)
                               VALUES(?,?,?,?,?,?)""", (u["id"], name, q, "pending", "", time.time()))
            rid = cur.lastrowid
            c.commit()
        finally:
            c.close()
        try:
            job = ytdl.submit("clip", user=name, url=url, yt_id=yid, query=q, artist=artist,
                              clip_title=title, req_id=rid, title=q, source="suggestion")
        except (RuntimeError, ValueError) as exc:
            c = music._conn()
            try:
                c.execute("DELETE FROM mv_requests WHERE id=?", (rid,))
                c.commit()
            finally:
                c.close()
            return jsonify({"ok": False, "error": str(exc)}), 429
        return jsonify({"ok": True, "exists": False, "request_id": rid, "job": job})

    @app.route("/api/music/clip-suggestions/hide", methods=["POST"])
    def _cs_hide():
        u = _user()
        if not u:
            return jsonify({"ok": False, "error": "Connexion requise"}), 401
        b = request.get_json(silent=True) or {}
        key = str(b.get("key") or "").strip()[:400]
        if not key:
            return jsonify({"ok": False, "error": "key manquante"}), 400
        c = music._conn()
        try:
            if b.get("undo"):                           # « Annuler » juste après avoir masqué
                c.execute("DELETE FROM clip_suggest_hide WHERE user_id=? AND key=?", (u["id"], key))
            else:
                c.execute("INSERT OR IGNORE INTO clip_suggest_hide(user_id, key) VALUES(?,?)", (u["id"], key))
            c.commit()
        finally:
            c.close()
        return jsonify({"ok": True})

    @app.route("/api/music/clip-suggestions/status")
    def _cs_status():
        if not _is_admin():
            return jsonify({"ok": False, "error": "forbidden"}), 403
        now = time.time()
        c = music._conn()
        try:
            music._init_db(c)
            counts = {r[0]: r[1] for r in c.execute("SELECT status, COUNT(*) FROM clip_suggest GROUP BY status")}
            src = {r[0] or "track": r[1] for r in c.execute(
                "SELECT source, COUNT(*) FROM clip_suggest GROUP BY source")}
            no_clip_artists = c.execute(
                "SELECT COUNT(DISTINCT mk) FROM clip_suggest WHERE source='artist'").fetchone()[0]
            retry = c.execute("SELECT COUNT(*) FROM clip_suggest WHERE status='none' AND COALESCE(checked_at,0)<?",
                              (now - _NONE_RETRY,)).fetchone()[0]
            today = _resolved_today(c)
            recent = [dict(r) for r in c.execute(
                """SELECT key, artist, title, status, yt_id, yt_title, channel, checked_at FROM clip_suggest
                   WHERE checked_at IS NOT NULL ORDER BY checked_at DESC LIMIT 10""")]
            top = [dict(r) for r in c.execute(
                """SELECT key, artist, title, source, prio FROM clip_suggest WHERE status='pending'
                   ORDER BY prio DESC LIMIT 10""")]
            hidden = c.execute("SELECT COUNT(*) FROM clip_suggest_hide").fetchone()[0]
            n_src = c.execute("SELECT COUNT(*) FROM clip_src").fetchone()[0]
            pool_at = float(_meta_get(c, "clipsug_pool_at") or 0)
        finally:
            c.close()
        with _lock:
            st = {k: _state[k] for k in ("alive", "state", "since", "pool_size", "pool_ms", "building",
                                          "last_activity", "last", "errors", "last_error", "searches",
                                          "found", "missed")}
            prio = sorted(mk for mk, ts in _prio_artists.items() if now - ts < _PRIO_TTL)
        return jsonify({"ok": True, "enabled": _ENABLED, "server_ready": _ytdl_ready(),
                        "counts": {k: int(counts.get(k, 0)) for k in ("pending", "ok", "none", "have")},
                        "total": int(sum(counts.values())), "by_source": src,
                        "no_clip_artists": int(no_clip_artists), "none_to_retry": int(retry),
                        "resolved_today": int(today), "daily_cap": _DAILY_CAP, "prio_extra": _PRIO_EXTRA,
                        "pool_built_at": pool_at, "next_pool_at": (pool_at + _POOL_EVERY) if pool_at else 0,
                        "worker": st, "busy": _ytdl_busy(), "priority_artists": prio,
                        "hidden": int(hidden), "clip_src": int(n_src),
                        "recent": recent, "next": top})

    @app.route("/api/music/yt-thumb/<yt_id>")
    def _cs_thumb(yt_id):
        """Vignette YouTube mise en cache disque (cache/yt_thumbs/<id>.jpg) : hq720, sinon
        mqdefault ; échec retenu 1 jour (marqueur .fail, purgé par le ménage disque)."""
        if not re.fullmatch(r"[A-Za-z0-9_-]{11}", yt_id or ""):
            return abort(404)
        fp = _THUMB_DIR / f"{yt_id}.jpg"
        fail = _THUMB_DIR / f"{yt_id}.fail"
        try:
            if fp.is_file() and fp.stat().st_size > 0:
                return send_file(str(fp), mimetype="image/jpeg", conditional=True, max_age=30 * 86400)
            if fail.is_file() and time.time() - fail.stat().st_mtime < 86400:
                return abort(404)
            _THUMB_DIR.mkdir(parents=True, exist_ok=True)
        except OSError:
            return abort(404)
        for name in ("hq720.jpg", "mqdefault.jpg"):
            try:
                req = urllib.request.Request(f"https://i.ytimg.com/vi/{yt_id}/{name}",
                                             headers={"User-Agent": "Mozilla/5.0"})
                with urllib.request.urlopen(req, timeout=8) as resp:
                    data = resp.read(3_000_000)
                if len(data) > 1500 and data[:3] == b"\xff\xd8\xff":
                    tmp = fp.with_suffix(".tmp")
                    tmp.write_bytes(data)
                    os.replace(tmp, fp)
                    return send_file(str(fp), mimetype="image/jpeg", conditional=True, max_age=30 * 86400)
            except Exception:
                continue
        try:
            fail.write_text("1")
        except OSError:
            pass
        return abort(404)
