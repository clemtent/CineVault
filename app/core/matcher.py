# -*- coding: utf-8 -*-
"""Association fichier ↔ fiche TMDB, version 2 (29 sept 2026).

Le matcher historique (`scanner.match_movie` + `TMDBClient.search_movie`) exige que
le titre TMDB CONTIENNE le titre lu dans le nom du fichier. Il rate donc, mesuré
sur la vraie bibliothèque :

  1. le bruit de release resté collé au titre (« … KiRA », « … Opus », « Winks »,
     « Director S Cut », « FR EN acc », « LC-AAC », « H.265 ») : le nom est lu en
     entier, année au milieu, alors que TOUT ce qui suit l'année est technique ;
  2. les accents DÉCOMPOSÉS (NFD, fichiers venus d'un Mac) : « poe\\u0300tes » est
     envoyé tel quel à TMDB, qui ne trouve rien ;
  3. les titres presque identiques : « Nuit blanche à Seattle » (fichier) contre
     « Nuits blanches à Seattle » (TMDB), « Basile détective privé » contre
     « Basil, détective privé », « Vous avez un message » contre « Vous avez un
     mess@ge », une faute de frappe (« The Dreadfull ») ;
  4. le vrai titre ailleurs que devant l'année : entre parenthèses (« … (Beaucoup
     de bruit pour rien) », « (NI VU... NI CONNU...) »), après l'année
     (« Bourvil-Louis de Funès 1953 Poisson d'avril »), après un préfixe de groupe
     (« [H4KIG] A Marvel Television Special Presentation The Punisher One Last
     Kill ») ou dans « Titre - Acteurs » ;
  5. l'année décalée d'un an (sortie française, dossier-année approximatif).

Ce module génère plusieurs REQUÊTES candidates (titre principal, titre alternatif,
parties, sous-séquences…), interroge TMDB en français PUIS en anglais, compare
chaque résultat à TOUS ses noms (titre français, titre original, titre anglais,
titres alternatifs) avec une similarité tolérante, et note chaque proposition de
0 à 100 (« confiance »). Le scan n'applique tout seul qu'une proposition SÛRE ;
l'outil admin « Relancer l'association » montre tout le reste pour validation.

Aucune écriture en base ici : ce module ne fait que proposer.
"""
from __future__ import annotations

import difflib
import math
import os
import re
import time
import unicodedata

# ── Seuils de confiance ──────────────────────────────────────────────────────
CONF_SURE = 85        # appliqué tout seul par le scan ; pré-coché dans l'outil admin
CONF_PROBABLE = 70    # proposé, à valider d'un clic
CONF_CHECK = 55       # proposé « à vérifier » (décoché)
AUTO_MIN = CONF_SURE  # seuil du scan automatique (jamais en dessous)

_THIS_YEAR = time.localtime().tm_year


def level_of(conf: float) -> str:
    if conf >= CONF_SURE:
        return "sure"
    if conf >= CONF_PROBABLE:
        return "probable"
    if conf >= CONF_CHECK:
        return "check"
    return "weak"


# ══════════════════════════════════════════════════════════════════════════════
#  Normalisation et similarité
# ══════════════════════════════════════════════════════════════════════════════
def nfc(s: str) -> str:
    """Accents RECOMPOSÉS (NFC). Un nom de fichier venu d'un Mac arrive en NFD
    (« e » + accent combinant) : envoyé tel quel, TMDB ne trouve rien."""
    return unicodedata.normalize("NFC", s or "")


_LIGATURES = {"œ": "oe", "Œ": "oe", "æ": "ae", "Æ": "ae", "ß": "ss", "@": "a",
              "½": " 1 2", "²": "2", "³": "3", "ø": "o", "Ø": "o", "ł": "l", "Ł": "l",
              "đ": "d", "Đ": "d", "ı": "i"}
_ARTICLES = {"the", "a", "an", "le", "la", "les", "l", "un", "une", "des", "de", "du", "d",
             "el", "los", "las", "il", "lo", "der", "die", "das"}


def norm(s: str) -> str:
    """Forme de COMPARAISON : minuscules, sans accents, sans ponctuation.
    « & » et « and » deviennent « et » des deux côtés ; « @ » vaut « a »
    (« Vous avez un mess@ge »)."""
    s = nfc(s)
    s = "".join(_LIGATURES.get(c, c) for c in s).lower()
    s = unicodedata.normalize("NFKD", s)
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = s.replace("&", " et ")
    s = re.sub(r"\band\b", " et ", s)
    s = re.sub(r"[^\w\s]+", " ", s)
    s = s.replace("_", " ")
    return re.sub(r"\s+", " ", s).strip()


def _stem(tok: str) -> str:
    """Racine grossière : pluriels français/anglais (« nuits » = « nuit »)."""
    if len(tok) > 3 and tok.endswith(("s", "x")) and not tok.endswith("ss"):
        return tok[:-1]
    return tok


def _tokens(n: str) -> list:
    return [_stem(t) for t in n.split() if t]


def _drop_articles(n: str) -> str:
    return " ".join(t for t in n.split() if t not in _ARTICLES)


def similarity(a: str, b: str) -> float:
    """Similarité 0..1 entre deux titres, tolérante aux accents, à la ponctuation,
    aux articles, aux pluriels et aux petites fautes — mais PAS à l'ajout d'un
    sous-titre : « Cars » contre « Cars L'Insecte » reste faible (0,5)."""
    na, nb = norm(a), norm(b)
    if not na or not nb:
        return 0.0
    if na == nb:
        return 1.0
    ca, cb = na.replace(" ", ""), nb.replace(" ", "")
    if ca == cb:
        return 0.98
    da, db = _drop_articles(na), _drop_articles(nb)
    if da and da == db:
        return 0.96
    ta, tb = _tokens(na), _tokens(nb)
    if ta and ta == tb:
        return 0.95
    ratio = difflib.SequenceMatcher(None, ca, cb).ratio()
    sa, sb = set(ta), set(tb)
    jac = len(sa & sb) / len(sa | sb) if (sa | sb) else 0.0
    # Même mots, ordre différent (« Kate & Leopold » / « Leopold et Kate ») : Jaccard.
    return max(ratio, jac)


# ══════════════════════════════════════════════════════════════════════════════
#  Lecture du nom de fichier → requêtes candidates
# ══════════════════════════════════════════════════════════════════════════════
# Jetons TECHNIQUES « forts » : jamais dans un vrai titre. Dès qu'on en voit un, la
# suite du nom est de la technique (quand il n'y a pas d'année pour délimiter).
_STRONG = re.compile(r"""(?ix)(?<![a-z0-9])(
    2160p|1440p|1080[pi]|720p|576p|480p|360p|240p|4k(?:light)?|uhd|
    blu[\s.-]?ray|bdrip|brrip|bd[\s.-]?remux|remux|web[\s.-]?dl|webdl|web[\s.-]?rip|hdtv|tvrip|tvriphd|
    hdrip|dvd[\s.-]?rip|dvdscr|dvd9|dvd5|hdlight|mhdgz|mhd|hdr10(?:plus|\+)?|dolby[\s.-]?vision|
    x26[45]|h[\s.-]?26[45]|hevc|avc|av1|xvid|divx|mpeg2|10[\s.-]?bits?|8[\s.-]?bits?|
    e?ac[\s.-]?3|aac(?:[\s.-]?lc)?|lc[\s.-]?aac|dts(?:[\s.-]?hd)?(?:[\s.-]?ma)?|truehd|atmos|
    ddp?[\s.]?[257][\s.][01]|ddp|dd\+|flac|
    multi(?:[\s.-]?vf[f2iq]?)?|vff|vfi|vfq|vf2|vof|vostfr|vostvf|vost|truefrench|subfrench|
    amzn|dsnp|atvp|hmax|nf[\s.-]web
)(?![a-z0-9])""")
# Jetons « faibles » : techniques en fin de nom, mais possibles dans un titre
# (« Max », « Complete Unknown », « Real Steel »…) → retirés seulement en FIN.
_WEAK_TAIL = re.compile(r"""(?ix)(?:[\s.\-_,]+(
    french|english|eng|fr|en|vf|vo|web|hd|sd|fhd|full|complete|integrale|intégrale|proper|repack|
    extended|extented|remastered|restored|uncut|unrated|theatrical|custom|light|dv|hdr|sdr|imax|
    colori[sz]ed?|colorise|arte|max|internal|limited|real|director'?[\s.]?s?[\s.]?cut|dc|version[\s.]longue|
    ad|mkv|mp4|avi|multi|vff|vfi|vf2|vfq|vof|opus|acc|[257][\s.][01]
))+\s*$""")
_YEAR_RE = re.compile(r"(?<![0-9])(19[2-9][0-9]|20[0-9][0-9])(?![0-9])")
_PAREN_RE = re.compile(r"[(\[{]([^()\[\]{}]{1,90})[)\]}]")
# Préfixe de groupe : « [H4KIG] », « {grp} », « (Kouta-sama) » — mais PAS « (500) Days
# of Summer » (que des chiffres) ni un titre entre parenthèses (espaces).
_LEAD_GROUP = re.compile(r"^\s*(?:\[[^\]]{1,40}\]|\{[^}]{1,40}\}|\((?=[^)]*[A-Za-z])[A-Za-z0-9_.-]{2,20}\))[\s._-]*")
# Préfixe de site (« www.site.com - », « Torrent911.com ») — jamais « Back.to.the.Future »
# ni le film « Torrente » (domaine exigé).
_LEAD_SITE = re.compile(r"^\s*(?:www\.[a-z0-9-]+\.[a-z]{2,4}|[a-z0-9-]*torrent[a-z0-9-]*[\s.]"
                        r"(?:com|net|org|to|cc|fr|me|io|ws|tv|ch|nz|vc|pm|pw|re|biz|info|xyz))\b[\s._-]*", re.I)
_RELEASE_TAIL = re.compile(r"[-–]\s*[A-Za-z0-9]{2,16}\s*$")
_PART_RE = re.compile(r"(?i)\b(?:\d+(?:e|er|ère|ere|eme|ème)?\s*partie|partie\s*\d+|part\s*\d+|cd\s*\d|dis[ck]\s*\d)\b")
_NON_FILM = re.compile(r"(?i)(?<![a-z])(bonus|sample|trailer|bande[\s.-]?annonce|teaser|featurette|making[\s.-]?of|extras?|deleted[\s.-]?scenes?|sc[eè]nes?[\s.-]coup[ée]es|menu|interview)(?![a-z])")
_GENERIC_FOLDERS = {"inconnue", "inconnu", "films", "film", "movies", "movie", "divers", "autres",
                    "nouveau dossier", "new folder", "a trier", "à trier", "downloads", "telechargements",
                    "téléchargements", "video", "videos", "vidéos", "complete", "torrent"}


def _acronyms(s: str) -> str:
    """« S.H.I.E.L.D » → « SHIELD », « L.A. Confidential » → « LA Confidential »
    (avant que les points ne deviennent des espaces)."""
    return re.sub(r"(?<![A-Za-z])((?:[A-Za-z]\.){2,}[A-Za-z]?)(?![A-Za-z])",
                  lambda m: m.group(1).replace(".", ""), s)


def _spaces(s: str) -> str:
    s = re.sub(r"[._]+", " ", s)
    s = re.sub(r"\s+", " ", s)
    return s.strip(" -–—:,;|")


def _cut_strong(s: str) -> str:
    """Coupe au premier jeton technique fort (nom SANS année)."""
    m = _STRONG.search(s)
    return s[: m.start()] if m else s


def _clean_segment(s: str, keep: bool = True) -> str:
    """Nettoie un morceau de titre : coupe la technique, retire la fin faible
    (« FRENCH », « Director's Cut », « CUSTOM ») et les séparateurs qui traînent.
    `keep` : ne jamais VIDER un titre principal (« Opus », « Max ») ; un morceau
    annexe (après l'année) peut, lui, disparaître entièrement."""
    s = _spaces(_cut_strong(s))
    for _ in range(4):
        s2 = _spaces(_WEAK_TAIL.sub("", " " + s))
        if s2 == s or (keep and not s2):
            break
        s = s2
    return s


def _plausible_year(y: int) -> bool:
    return 1920 <= y <= _THIS_YEAR + 1


def parse_name(stem: str, parent: str = "", grandparent: str = "") -> dict:
    """Lit un nom de fichier (sans extension) → {title, year, folder_year, alts,
    queries: [(texte, genre)], non_film, multipart}. Les requêtes sont ordonnées
    de la plus sûre à la plus permissive."""
    raw = nfc(stem or "").strip()
    out = {"title": "", "year": 0, "folder_year": 0, "alts": [], "queries": [],
           "non_film": "", "multipart": False}
    if not raw:
        return out
    m = _NON_FILM.search(raw)
    if m:
        out["non_film"] = m.group(1).lower()
    out["multipart"] = bool(_PART_RE.search(raw))

    s = _LEAD_SITE.sub("", raw)
    s = _LEAD_GROUP.sub("", s)
    s = _LEAD_GROUP.sub("", s)                     # « [grp] (grp2) Titre »
    s = _acronyms(s)

    # Groupes entre parenthèses / crochets : année, technique, partie, morceau du
    # titre (« Natacha (presque) hôtesse de l'air ») ou TITRE ALTERNATIF en fin de
    # nom (« (Beaucoup De Bruit Pour Rien) », « … - QTZ (I Am Legend) »).
    alts = []
    first_year = _YEAR_RE.search(s)
    def _paren(mo):
        inner = mo.group(1).strip()
        # année « (1997) » ou nombre du titre « (500) Days of Summer » : gardés en ligne
        if _YEAR_RE.fullmatch(inner) or inner.isdigit():
            return " " + inner + " "
        if _PART_RE.search(inner) or _STRONG.search(inner) or _NON_FILM.search(inner):
            return " "
        # Suivi d'un vrai mot du titre (pas d'année, pas de technique, pas d'autre
        # parenthèse) et placé AVANT l'année : c'est un morceau du titre, gardé en ligne.
        after = mo.string[mo.end():]
        nxt = re.match(r"[\s._-]*([^\s._()\[\]{}-]+)", after)
        before_year = not first_year or mo.start() < first_year.start()
        if (nxt and before_year and not _YEAR_RE.fullmatch(nxt.group(1))
                and not _STRONG.fullmatch(nxt.group(1))):
            return " " + inner + " "
        # « (Director's Cut) », « (VF) » : que de la technique faible → ignoré
        cand = _clean_segment(inner, keep=False)
        if len(norm(cand)) >= 3 and not cand.isdigit():
            alts.append(cand)
        return " "
    s = _PAREN_RE.sub(_paren, s)

    years = [mo for mo in _YEAR_RE.finditer(s) if _plausible_year(int(mo.group(1)))]
    head, tail, year = s, "", 0
    if years:
        ym = years[-1]
        # « Blade Runner 2049 » sans année de sortie : le seul « nombre-année » en fin
        # de TITRE (rien derrière) n'est pas une année s'il est plus tard que l'an prochain.
        year = int(ym.group(1))
        head, tail = s[: ym.start()], s[ym.end():]
        if not _spaces(head) and len(years) == 1:
            # « 2012.mkv », « 1917 (2019) » déjà traité : l'année EST le titre
            head, year = s[: ym.end()], 0
    head_c = _clean_segment(head) if year else _clean_segment(s)
    tail_c = ""
    if year and tail:
        t = _RELEASE_TAIL.sub(" ", tail)
        t = _cut_strong(t)
        tail_c = _clean_segment(t, keep=False)
    out["year"] = year
    out["alts"] = alts

    # Année d'un dossier-année (films3\1986\…) : indice FAIBLE (les rips « mHDgz »
    # sont rangés dans de faux dossiers-années), jamais une pénalité.
    for f in (parent, grandparent):
        f = (f or "").strip()
        if re.fullmatch(r"(19|20)\d\d", f) and _plausible_year(int(f)):
            out["folder_year"] = int(f)
            break

    queries: list = []
    seen: set = set()
    def add(q, kind):
        q = _spaces(q or "")
        nq = norm(q)
        if len(nq.replace(" ", "")) < 2 or nq in seen:
            return
        # un morceau fait uniquement de technique ou d'un groupe de release : non
        # (le titre principal, lui, est gardé : un film peut s'appeler « Opus »)
        if kind != "primary" and not _cut_strong(q).strip():
            return
        seen.add(nq)
        queries.append((q, kind))

    add(head_c, "primary")
    for a in alts:
        add(a, "alt")
    # Titre complet (tête + ce qui suit l'année) : « Superman V (2006) - Returns ».
    if tail_c and len(norm(tail_c)) >= 3:
        add(f"{head_c} {tail_c}", "headtail")
        add(tail_c, "tail")
    # Morceaux séparés par « - », « , », « | » ou une AUTRE année
    # (« Chouans ! - Philippe Noiret, Sophie Marceau », « DE FUNES 1958, NI VU… »).
    parts = [p for p in re.split(r"\s[-–—|]\s|,|(?<![0-9])(?:19|20)\d\d(?![0-9])", head_c) if p]
    if len(parts) > 1:
        for p in parts:
            add(_clean_segment(p, keep=False), "part")
    # Sous-séquences de fin d'un titre long (« A Marvel Television Special
    # Presentation The Punisher One Last Kill » → « The Punisher One Last Kill »).
    words = norm(head_c).split()
    raw_words = _spaces(head_c).split()
    if len(raw_words) >= 6:
        for k in (5, 4, 3):
            if len(raw_words) > k:
                add(" ".join(raw_words[-k:]), "window")
        add(" ".join(raw_words[:4]), "window")
    # Dossier parent quand le nom du fichier ne dit rien d'utilisable (« film.mkv »,
    # « VTS_01_1 », « CD1 ») — `parent` / `grandparent` sont relatifs au partage.
    generic = re.fullmatch(r"(?i)(film|movie|video|vts[\s_]\d+[\s_]\d+|cd\s?\d|part\s?\d|sample|\d{1,3})", _spaces(head_c))
    if not words or len("".join(words)) <= 2 or generic:
        for f in (parent, grandparent):
            ff = nfc(f or "").strip()
            if not ff or re.fullmatch(r"(19|20)\d\d", ff) or norm(ff) in _GENERIC_FOLDERS:
                continue
            fp = parse_name(ff) if ff != raw else None
            if fp and fp.get("title"):
                add(fp["title"], "folder")
                if not out["year"] and fp.get("year"):
                    out["year"] = fp["year"]
            break
    # Faute de frappe de release : consonne doublée en fin de mot long (« Dreadfull »,
    # jamais « Still » ni « Fall »).
    typo = re.sub(r"(?i)\b([a-z]{4,}?)([lstfnr])\2\b", r"\1\2", head_c)
    if typo != head_c:
        add(typo, "typo")
    out["title"] = head_c or (alts[0] if alts else "")
    out["queries"] = queries[:8]
    return out


# ══════════════════════════════════════════════════════════════════════════════
#  Recherche TMDB + notation
# ══════════════════════════════════════════════════════════════════════════════
_KIND_PENALTY = {"primary": 0, "alt": 2, "headtail": 3, "tail": 5, "part": 6,
                 "window": 10, "folder": 5, "typo": 3, "show": 0, "drop": 6, "keyword": 8}
_STOPWORDS = _ARTICLES | {"et", "of", "and", "in", "on", "au", "aux", "en", "pour", "par", "sur",
                          "avec", "sans", "dans", "to", "for", "with", "my", "your", "est", "is"}


def _year_of(it: dict, tv: bool = False) -> int:
    d = (it.get("first_air_date") if tv else it.get("release_date")) or ""
    return int(d[:4]) if d[:4].isdigit() else 0


def _names(it: dict, tv: bool = False) -> list:
    keys = ("name", "original_name", "_en", "_alts") if tv else ("title", "original_title", "_en", "_alts")
    out = []
    for k in keys:
        v = it.get(k)
        if isinstance(v, list):
            out.extend(x for x in v if x)
        elif v:
            out.append(v)
    return out


def score_candidate(it: dict, query: str, kind: str, title: str, year: int,
                    folder_year: int = 0, tv: bool = False) -> dict:
    """Note un résultat TMDB (0..100) pour ce fichier. Renvoie aussi le détail."""
    names = _names(it, tv)
    # Un mot-clé ou une requête amputée d'un mot ne sert qu'à FAIRE REMONTER le film
    # dans la recherche : la ressemblance se juge contre le titre complet du fichier.
    texts = [t for t in ((title,) if kind in ("keyword", "drop") and title else (query, title)) if t]
    best_sim, best_name = 0.0, ""
    for n in names:
        for t in texts:
            sim = similarity(t, n)
            if sim > best_sim:
                best_sim, best_name = sim, n
    conf = 70.0 * best_sim
    cy = _year_of(it, tv)
    dy = None
    if year and cy:
        dy = abs(year - cy)
        conf += {0: 25, 1: 15, 2: 2}.get(dy, -20 - 3 * min(dy - 3, 10))
    elif year and not cy:
        conf += 0
    elif folder_year and cy:
        d2 = abs(folder_year - cy)
        conf += {0: 12, 1: 6}.get(d2, 0)
        if d2 <= 1:
            dy = d2                 # l'année du dossier confirme : même valeur qu'une année lue
    else:
        # Sans année : norme pour une série (dossier « Dark »), plus rare pour un film.
        conf += 14 if tv else 10
    votes = int(it.get("vote_count") or 0)
    conf += min(5.0, 1.25 * math.log10(1 + votes))
    conf -= _KIND_PENALTY.get(kind, 6)
    derived = kind not in ("primary", "alt", "show")
    year_ok = dy is not None and dy <= 1
    if derived and not year_ok:
        conf -= 10
        # Un seul mot tiré d'un morceau du nom (« Cars » dans « Cars - L'Insecte »),
        # sans année pour confirmer : c'est la franchise, pas le film. Jamais proposé.
        if len(_drop_articles(norm(query)).split()) <= 1:
            conf = min(conf, 40.0)
    # Nom trop différent (« Out of Reach » pour « Halo The Fall of Reach ») : jamais
    # proposé, quelle que soit l'année.
    if best_sim < 0.7:
        conf = min(conf, 50.0)
    return {"confidence": max(0.0, min(100.0, round(conf, 1))), "similarity": round(best_sim, 3),
            "matched_name": best_name, "year_delta": dy}


def _search(tmdb, tv: bool, query: str, year: int = 0, lang: str = "") -> list:
    ep = "search/tv" if tv else "search/movie"
    params = {"query": query}
    if year:
        params["first_air_date_year" if tv else "primary_release_year"] = year
    if lang:
        params["language"] = lang
    try:
        data = tmdb._get(ep, params) or {}
    except Exception:
        data = {}
    return list(data.get("results") or [])


def _alt_titles(tmdb, tid: int, tv: bool = False) -> list:
    try:
        data = tmdb._get(f"{'tv' if tv else 'movie'}/{int(tid)}/alternative_titles") or {}
    except Exception:
        return []
    rows = data.get("results") if tv else data.get("titles")
    return [r.get("title") for r in (rows or []) if r.get("title")]


def find_matches(tmdb, parsed: dict, tv: bool = False, rejects=(), max_queries: int = 6,
                 stop_at: float = 88.0, deadline: float = 0.0) -> list:
    """Interroge TMDB pour les requêtes de `parsed` → propositions triées
    (meilleure d'abord), chacune {tmdb_id, title, original_title, year,
    poster_path, vote_count, confidence, level, similarity, query, kind}."""
    rejects = {int(x) for x in (rejects or ()) if str(x).isdigit() or isinstance(x, int)}
    title, year, fy = parsed.get("title") or "", int(parsed.get("year") or 0), int(parsed.get("folder_year") or 0)
    pool: dict = {}        # tmdb_id → meilleure note

    def consider(it, q, kind):
        tid = it.get("id")
        if not tid or tid in rejects:
            return
        sc = score_candidate(it, q, kind, title, year, fy, tv)
        cur = pool.get(tid)
        if cur is None or sc["confidence"] > cur["confidence"]:
            pool[tid] = {"it": it, "query": q, "kind": kind, **sc}

    def best_conf():
        b = max(pool.values(), key=lambda p: p["confidence"], default=None)
        return b["confidence"] if b else 0.0

    def run(q, kind, year_only=0):
        """Une requête : avec l'année (si connue), sans année, puis en anglais si le
        nom ne colle toujours pas. `year_only` = recherche FILTRÉE seulement (mot-clé)."""
        if year_only:
            res = _search(tmdb, tv, q, year_only)
        else:
            res = _search(tmdb, tv, q, year) if year else []
            ids = {x.get("id") for x in res}
            res = res + [r for r in _search(tmdb, tv, q) if r.get("id") not in ids]
        for it in res[:20]:
            consider(it, q, kind)
        if best_conf() >= stop_at or year_only:
            return
        b = max(pool.values(), key=lambda p: p["confidence"], default=None)
        # Titre anglais : film au titre original non latin (japonais, coréen…) ou
        # nom de fichier en anglais d'un film français (et inversement).
        if not b or b["similarity"] < 0.9:
            by_id = {x.get("id"): x for x in res}
            for e in _search(tmdb, tv, q, year, lang="en-US")[:20]:
                it = dict(by_id.get(e.get("id")) or e)
                it["_en"] = e.get("name") if tv else e.get("title")
                consider(it, q, kind)

    for q, kind in list(parsed.get("queries") or [])[:max_queries]:
        if deadline and time.time() > deadline:
            break
        run(q, kind)
        if best_conf() >= stop_at:
            break

    # ── Rattrapage : rien de probable. TMDB cherche MOT À MOT (« nuit » ≠ « nuits ») :
    # on retire un mot à la fois (« Basile Detective Prive » → « Detective Prive »),
    # puis on cherche les mots les plus longs FILTRÉS par l'année (« seattle » en 1993
    # → « Nuits blanches à Seattle »). La note se calcule toujours contre le titre
    # COMPLET du fichier : un mot-clé seul ne suffit jamais.
    if best_conf() < CONF_PROBABLE and title and not (deadline and time.time() > deadline):
        words = [w for w in _spaces(title).split() if w]
        extra = []
        if 3 <= len(words) <= 6:
            for i in range(len(words)):
                v = " ".join(words[:i] + words[i + 1:])
                if norm(words[i]) not in _STOPWORDS:
                    extra.append((v, "drop"))
        yref = year or fy
        if yref:
            keys = sorted({w for w in (norm(x) for x in words)
                           if len(w) >= 5 and w not in _STOPWORDS}, key=len, reverse=True)[:2]
            extra += [(k, "keyword") for k in keys]
        tried = {norm(q) for q, _k in (parsed.get("queries") or [])}
        n = 0
        for q, kind in extra:
            if n >= 6 or best_conf() >= CONF_PROBABLE or (deadline and time.time() > deadline):
                break
            if norm(q) in tried:
                continue
            tried.add(norm(q))
            n += 1
            run(q, kind, year_only=(yref if kind == "keyword" else 0))
    # Titres alternatifs des 2 meilleurs quand le nom ne colle pas assez (« Nuits
    # blanches à Seattle » est aussi « Nuit blanche à Seattle » au Québec…).
    ranked = sorted(pool.values(), key=lambda p: p["confidence"], reverse=True)
    for p in ranked[:2]:
        if p["similarity"] >= 0.93 or (deadline and time.time() > deadline):
            continue
        alts = _alt_titles(tmdb, p["it"].get("id"), tv)
        if alts:
            it = dict(p["it"])
            it["_alts"] = alts
            consider(it, p["query"], p["kind"])
    ranked = sorted(pool.values(), key=lambda p: (p["confidence"], int(p["it"].get("vote_count") or 0)), reverse=True)

    # Ambiguïté : plusieurs fiches aussi proches du nom et aucune année pour trancher
    # (remake, homonyme) → toutes baissent d'un cran, SANS changer l'ordre (la plus
    # connue reste devant).
    if len(ranked) >= 2 and not year:
        top = ranked[0]["similarity"]
        ties = [p for p in ranked if p["similarity"] >= 0.9 and p["similarity"] >= top - 0.02]
        if top >= 0.9 and len(ties) >= 2:
            for p in ties:
                p["confidence"] = round(max(0.0, p["confidence"] - 8), 1)

    out = []
    for p in ranked[:5]:
        it = p["it"]
        out.append({
            "tmdb_id": it.get("id"),
            "title": (it.get("name") if tv else it.get("title")) or "",
            "original_title": (it.get("original_name") if tv else it.get("original_title")) or "",
            "year": _year_of(it, tv),
            "poster_path": it.get("poster_path") or "",
            "vote_count": int(it.get("vote_count") or 0),
            "overview": (it.get("overview") or "")[:220],
            "confidence": p["confidence"],
            "level": level_of(p["confidence"]),
            "similarity": p["similarity"],
            "matched_name": p["matched_name"],
            "query": p["query"],
            "kind": p["kind"],
        })
    return out


def rel_dirs(file_path: str) -> tuple:
    """(dossier parent, grand-parent) RELATIFS au partage : jamais l'hôte
    (« 192.168.1.50 ») ni la racine (« films4 », « Videos ») comme indice."""
    fp = nfc(file_path or "")
    parts = [x for x in re.split(r"[\\/]+", fp) if x] if fp else []
    if fp.startswith(("\\\\", "//")):
        parts = parts[2:]
    elif parts and re.fullmatch(r"[A-Za-z]:", parts[0]):
        parts = parts[1:]
    dirs = parts[:-1]
    return (dirs[-1] if len(dirs) >= 1 else "", dirs[-2] if len(dirs) >= 2 else "")


def propose_movie(tmdb, file_path: str = "", stem: str = "", rejects=(), max_queries: int = 6,
                  deadline: float = 0.0) -> dict:
    """Proposition(s) pour UN fichier film. {parsed, proposals, reason}."""
    fp = nfc(file_path or "")
    if not stem:
        stem = os.path.splitext(os.path.basename(fp))[0]
    stem = nfc(stem)
    parent, grand = rel_dirs(fp)
    parsed = parse_name(stem, parent, grand)
    res = {"parsed": {k: parsed[k] for k in ("title", "year", "folder_year", "alts", "non_film", "multipart")},
           "queries": [q for q, _k in parsed["queries"]], "proposals": [], "reason": ""}
    if parsed["non_film"]:
        res["reason"] = "bonus"
        return res
    if not parsed["queries"]:
        res["reason"] = "illisible"
        return res
    props = find_matches(tmdb, parsed, tv=False, rejects=rejects, max_queries=max_queries,
                         deadline=deadline)
    # Fichier en plusieurs parties (« 1ère partie », « CD1 ») : jamais « sûr ».
    if parsed["multipart"]:
        for p in props:
            p["confidence"] = min(p["confidence"], CONF_PROBABLE - 1)
            p["level"] = level_of(p["confidence"])
    res["proposals"] = props
    if not props:
        res["reason"] = "introuvable"
    elif props[0]["confidence"] < CONF_CHECK:
        res["reason"] = "incertain"
    return res


# ── Séries ───────────────────────────────────────────────────────────────────
_SEASON_CUT = re.compile(r"(?i)(?<![a-z0-9])(?:s[\s.]?\d{1,2}(?![0-9])(?:[\s.]?e\d{1,3})?|saison[\s.]?\d+|season[\s.]?\d+|"
                         r"int[ée]grale|complete|the[\s.]complete[\s.]series|coffret)(?![a-z])")


def parse_show_name(name: str) -> dict:
    """Nom de dossier de série → {title, year, queries}. « Nouvelle.Ecole.S02.MULTI.
    VFF.1080p.WEB… » → « Nouvelle Ecole » ; « Knight Rider (2008) » → 2008."""
    # Le scan passe la clé de série (« F:::Dossier ») : le préfixe de disque
    # faisait échouer TOUS les dossiers au nom de release sur F:, J: et O:.
    raw = nfc(name or "").split("::", 1)[-1].lstrip(":").strip()
    s = _LEAD_SITE.sub("", raw)
    s = _LEAD_GROUP.sub("", s)
    s = _acronyms(s)
    year = 0
    m = re.search(r"[(\[]((?:19|20)\d\d)[)\]]", s)
    if m and _plausible_year(int(m.group(1))):
        year = int(m.group(1))
        s = s[: m.start()] + " " + s[m.end():]
    cut = _SEASON_CUT.search(s)
    if cut:
        s = s[: cut.start()]
    s = _PAREN_RE.sub(" ", s)
    title = _clean_segment(s)
    if not year:
        ys = [mo for mo in _YEAR_RE.finditer(title) if _plausible_year(int(mo.group(1)))]
        # « Yellowstone 2018 » : année en fin de nom de dossier (pas « 1923 » tout seul)
        if ys and ys[-1].end() == len(title) and len(title.split()) > 1:
            year = int(ys[-1].group(1))
            title = _spaces(title[: ys[-1].start()])
    queries = []
    if title:
        queries.append((title, "show"))
        d = _drop_articles(norm(title))
        if d and d != norm(title):
            queries.append((d, "part"))
    return {"title": title, "year": year, "folder_year": 0, "queries": queries,
            "alts": [], "non_film": "", "multipart": False}


def propose_show(tmdb, show_name: str, rejects=(), deadline: float = 0.0) -> dict:
    parsed = parse_show_name(show_name)
    res = {"parsed": {"title": parsed["title"], "year": parsed["year"]},
           "queries": [q for q, _k in parsed["queries"]], "proposals": [], "reason": ""}
    if not parsed["queries"]:
        res["reason"] = "illisible"
        return res
    res["proposals"] = find_matches(tmdb, parsed, tv=True, rejects=rejects, max_queries=3,
                                    deadline=deadline)
    if not res["proposals"]:
        res["reason"] = "introuvable"
    elif res["proposals"][0]["confidence"] < CONF_CHECK:
        res["reason"] = "incertain"
    return res


def tv_show_dict(tmdb, tmdb_id: int, fallback_name: str = "") -> dict | None:
    """Fiche série normalisée (même forme que TMDBClient.fetch_full_tv_show)."""
    try:
        det = tmdb.get_tv_details(int(tmdb_id))
    except Exception:
        det = None
    if not det:
        return None
    return {
        "tmdb_id": int(tmdb_id),
        "name": det.get("name") or fallback_name,
        "overview": det.get("overview", ""),
        "poster_path": det.get("poster_path") or "",
        "backdrop_path": det.get("backdrop_path") or "",
        "vote_average": det.get("vote_average", 0.0),
        "genres": [g["name"] for g in det.get("genres", [])],
        "first_air_date": det.get("first_air_date", ""),
        "number_of_seasons": det.get("number_of_seasons", 0),
    }


def auto_match_show(tmdb, show_name: str, rejects=()):
    """Utilisé par le scan des séries quand l'ancienne recherche n'a rien trouvé
    (dossier « Nouvelle.Ecole.S02.MULTI.VFF.1080p… ») : fiche SÛRE seulement."""
    try:
        res = propose_show(tmdb, show_name, rejects=rejects, deadline=time.time() + 20)
    except Exception:
        return None
    props = res.get("proposals") or []
    if props and props[0]["confidence"] >= AUTO_MIN:
        return tv_show_dict(tmdb, props[0]["tmdb_id"], show_name)
    return None


def auto_match_movie(tmdb, file_path: str = "", stem: str = "", rejects=()):
    """Utilisé par le SCAN quand l'ancien matcher n'a rien trouvé : la meilleure
    proposition seulement si elle est SÛRE (≥ AUTO_MIN), sinon None."""
    try:
        res = propose_movie(tmdb, file_path=file_path, stem=stem, rejects=rejects,
                            deadline=time.time() + 25)
    except Exception:
        return None
    props = res.get("proposals") or []
    if props and props[0]["confidence"] >= AUTO_MIN:
        return props[0]
    return None


# ── Refus mémorisés (l'admin a dit « ce n'est pas ce film ») ─────────────────
def ensure_rejects_table(conn) -> None:
    conn.execute("CREATE TABLE IF NOT EXISTS match_rejects ("
                 "kind TEXT NOT NULL, key TEXT NOT NULL, tmdb_id INTEGER NOT NULL, "
                 "at INTEGER DEFAULT (strftime('%s','now')), PRIMARY KEY (kind, key, tmdb_id))")


def load_rejects(conn, kind: str, key: str) -> set:
    try:
        return {int(r[0]) for r in conn.execute(
            "SELECT tmdb_id FROM match_rejects WHERE kind=? AND key=?", (kind, key)).fetchall()}
    except Exception:
        return set()


def add_rejects(conn, rows) -> int:
    """rows = [(kind, key, tmdb_id)] ; renvoie le nombre enregistré."""
    rows = [(k, key, int(t)) for (k, key, t) in rows if key and t]
    if not rows:
        return 0
    ensure_rejects_table(conn)
    conn.executemany("INSERT OR IGNORE INTO match_rejects (kind, key, tmdb_id) VALUES (?,?,?)", rows)
    conn.commit()
    return len(rows)
