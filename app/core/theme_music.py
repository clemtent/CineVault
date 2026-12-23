"""Quelle musique jouer sur la fiche d'un film ou d'une série.

Ordre, du plus sûr au moins sûr :
  1. ThemerrDB — générique choisi à la main par la communauté (clé = identifiant TMDB).
  2. Bande originale officielle (Deezer, puis iTunes) — l'album doit porter EXACTEMENT
     le titre de l'œuvre ; on joue son morceau le plus écouté.
  3. YouTube, à conditions strictes (vieux génériques de séries surtout).
Rien de sûr → aucune musique : le silence vaut mieux que la mauvaise.

Module pur : le réseau passe par `get_json(url, params)` (None = « n'existe pas »,
exception = panne passagère) et `yt_search(requête)`.
"""
from __future__ import annotations

import re
import unicodedata

THEMERR = "https://raw.githubusercontent.com/LizardByte/ThemerrDB/database/{kind}/themoviedb/{tmdb}.json"
DEEZER = "https://api.deezer.com"
ITUNES = "https://itunes.apple.com/search"


# ── Comparaison des titres ──────────────────────────────────────────────────

def norm(text: str) -> str:
    s = unicodedata.normalize("NFKD", str(text or ""))
    s = "".join(c for c in s if not unicodedata.combining(c)).lower()
    s = s.replace("&", " and ").replace("œ", "oe")
    return " ".join(re.sub(r"[^a-z0-9]+", " ", s).split())


def title_variants(titles) -> list[str]:
    """Formes comparables des titres connus (anglais, original, français)."""
    out: list[str] = []
    for title in titles or []:
        t = norm(title)
        for v in (t, re.sub(r"^(marvel s|dc s|disney s) ", "", t), re.sub(r"^(the|les|la|le|l) ", "", t)):
            if len(v) >= 2 and v not in out:
                out.append(v)
    return out


# Mots qu'un nom d'album officiel peut ajouter au titre de l'œuvre — et rien d'autre.
_NOISE = frozenset("""
a album amazon an and anniversary apple bande by collector collectors complete deluxe disney de
du edition expanded extended film for from generique hbo hulu inspired l la le limited max
miniseries motion movie music musique netflix of ost originale original paramount picture prime
remaster remastered s score serie series show single soundtrack sound special television the to
track tv version video ep hbomax
""".split())
_MARKERS = ("soundtrack", "sound track", "score", "ost", "bande originale", "generique",
            "musique", "motion picture", "music from")


def _rest_is_noise(rest: str, is_series: bool) -> bool:
    words = rest.split()
    i = 0
    while i < len(words):
        w, nxt = words[i], (words[i + 1] if i + 1 < len(words) else "")
        if w == "inspired" and (i == 0 or words[i - 1] != "and"):
            return False                                 # « inspiré par » seul = autre musique
        if w in _NOISE:
            i += 1
        elif re.fullmatch(r"(19|20)\d\d", w) or re.fullmatch(r"\d+(st|nd|rd|th)", w):
            i += 1                                       # « remastered 2009 », « 20th anniversary »
        elif w in ("season", "saison") and is_series and nxt.isdigit():
            i += 2
        elif w in ("vol", "volume") and nxt and (nxt in ("1", "one", "i") or
                                                 (is_series and (nxt.isdigit() or nxt in ("ii", "iii", "two")))):
            i += 2                                       # « vol 2 » d'un film = la suite, pas lui
        else:
            return False
    return True


def album_match(name: str, titles: list[str], is_series: bool = False) -> str | None:
    """Ce qui reste du nom d'album une fois le titre retiré, si ce reste n'est que de
    l'habillage (« original motion picture soundtrack »…). None = pas le bon album."""
    a = f" {norm(name)} "
    for t in titles:
        start = a.find(f" {t} ")
        if start < 0 or f" the {t} show " in a:        # « The Manifest Show » ≠ « Manifest »
            continue
        rest = " ".join((a[:start] + " " + a[start + len(t) + 2:]).split())
        if _rest_is_noise(rest, is_series):
            return rest
    return None


def has_marker(rest: str) -> bool:
    return any(f" {m} " in f" {rest} " for m in _MARKERS)


_BAD_ARTIST = ("tribute", "karaoke", "cover", "piano", "lullaby", "8 bit", "lofi", "lo fi",
               "orchestra academy", "soundtrack band", "movie sounds unlimited", "tv sounds",
               "made famous", "ringtone", "relax", "meditation", "music box", "players",
               "soundtrack ensemble", "movie tunes", "hit crew", "tv theme")
_BAD_TRACK = ("karaoke", "tribute", "cover version", "made famous", "originally performed",
              "in the style of", "8 bit", "lullaby", "piano version", "remix", "commentary",
              "interview", "dialogue")


def _bad(text: str, words) -> bool:
    t = f" {norm(text)} "
    return any(f" {w} " in t for w in words)


# Séries dont TMDB ne donne pas le compositeur et qui attiraient un album étranger (id TMDB).
EXTRA_COMPOSERS = {72002: ("Paul Leonard-Morgan",),      # Dynastie (2017)
                   254013: ("Lydia Ainsworth",)}         # Revival (2025)


def composer_match(composers, artist: str, aliases=()) -> bool:
    a = f" {norm(artist)} "
    for c in composers or []:
        n = norm(c)
        if not n:
            continue
        last = n.split()[-1]
        if f" {n} " in a or (len(last) >= 4 and f" {last} " in a):
            return True
    for c in aliases or []:                  # noms de scène : en entier seulement
        n = norm(c)
        if n and (n == a.strip() or (" " in n and f" {n} " in a)):
            return True
    return False


_GENERIC_ARTIST = ("various", "various artists", "multi interpretes", "artistes varies", "divers",
                   "soundtrack", "cast")


def signed_by_other(info: dict, artist: str) -> bool:
    """Compositeur connu mais album signé par quelqu'un d'autre : autre œuvre du même nom
    (un film pris pour la série, ou l'inverse). Les compilations restent permises."""
    if not info.get("composers") \
            or composer_match(info["composers"], artist, info.get("aliases")):
        return False
    a = f" {norm(artist)} "
    if any(f" {g} " in a for g in _GENERIC_ARTIST):
        return False
    return not any(f" {t} " in a for t in title_variants(info.get("titles")))


def _year(value) -> int:
    m = re.match(r"(19|20)\d\d", str(value or ""))
    return int(m.group(0)) if m else 0


_TV_MARKERS = ("series", "serie", "television", "tv", "season", "saison", "show", "miniseries",
               "generique")


def _unsigned_ok(info: dict, rest: str, year: int) -> bool:
    """Album que le compositeur ne signe pas : il faut la bonne date (remakes, homonymes)
    et, pour une série, qu'il se dise « de série » (sinon c'est le film du même nom)."""
    ref = info.get("year") or 0
    if not ref or not year or not has_marker(rest):
        return False
    if info.get("is_series"):
        end = max(info.get("end_year") or 0, ref)
        return ref - 1 <= year <= end + 2 and any(f" {m} " in f" {rest} " for m in _TV_MARKERS)
    # Film : un album « de série » est celui d'une autre œuvre (sauf téléfilm).
    text = re.sub(r" (tv|television) (movie|film) ", " ", f" {rest} ")
    if any(f" {m} " in text for m in _TV_MARKERS if m != "generique"):
        return False
    return abs(year - ref) <= 2


_THEME_WORDS = ("main title", "main titles", "main theme", "theme", "opening", "generique",
                "intro", "title sequence", "end title")


def _track_score(info: dict, track_title: str, popularity: float) -> float:
    s = max(1.0, float(popularity or 0))
    t = f" {norm(track_title)} "
    if any(f" {w} " in t for w in _THEME_WORDS):
        # Une série se reconnaît à son générique ; un film à son morceau le plus écouté.
        s *= 4.0 if info.get("is_series") else 1.3
    return s


# ── 1. ThemerrDB ─────────────────────────────────────────────────────────────

def themerr(info: dict, get_json) -> dict | None:
    if not info.get("tmdb_id"):
        return None
    kind = "tv_shows" if info.get("is_series") else "movies"
    data = get_json(THEMERR.format(kind=kind, tmdb=int(info["tmdb_id"])), None)
    url = str((data or {}).get("youtube_theme_url") or "")
    if not url.startswith("https://www.youtube.com/") and not url.startswith("https://youtu.be/"):
        return None
    return {"source": "themerrdb", "kind": "youtube", "url": url, "label": "ThemerrDB"}


# ── 2. Bandes originales officielles ─────────────────────────────────────────

def _queries(info: dict) -> list[str]:
    titles = [t for t in info.get("titles") or [] if t]
    if not titles:
        return []
    main = titles[0]
    out = [f"{main} soundtrack"]
    if info.get("composers"):
        out.append(f"{main} {info['composers'][0]}")
    for other in titles[1:]:
        if norm(other) != norm(main):
            out.append(f"{other} bande originale")
    out.append(main)
    return out


# Recherche qui donne toujours des résultats : vide = Deezer ne répond plus vraiment.
_CANARY = "hans zimmer"


def _deezer_data(get_json, path: str, params=None) -> dict:
    data = get_json(DEEZER + path, params) or {}
    if data.get("error"):                       # quota dépassé : réponse 200 avec « error »
        code = (data["error"] or {}).get("code")
        if code != 800:                         # 800 = introuvable, ce n'est pas une panne
            raise RuntimeError(f"Deezer {data['error']}")
        return {}
    # Trop de demandes : Deezer répond « 0 résultat » sans erreur. Sans ce contrôle,
    # un blocage passager serait noté « aucune musique ».
    if path == "/search/album" and data.get("data") == [] and (params or {}).get("q") != _CANARY:
        check = get_json(DEEZER + path, {"q": _CANARY, "limit": 1}) or {}
        if check.get("data") == []:
            raise RuntimeError("Deezer ne répond que du vide (trop de demandes)")
    return data


def deezer(info: dict, get_json) -> dict | None:
    """Meilleur morceau de l'album officiel, ou None."""
    is_series = bool(info.get("is_series"))
    titles = title_variants(info.get("titles"))
    found: dict = {}
    for q in _queries(info):
        for a in _deezer_data(get_json, "/search/album", {"q": q, "limit": 25}).get("data") or []:
            rest = album_match(a.get("title"), titles, is_series)
            artist = (a.get("artist") or {}).get("name") or ""
            if rest is None or _bad(artist, _BAD_ARTIST) or a.get("id") in found:
                continue
            comp = composer_match(info.get("composers"), artist, info.get("aliases"))
            if comp or has_marker(rest):
                found[a["id"]] = (comp, int(a.get("nb_tracks") or 0), rest)
        if len(found) >= 6:
            break
    best, best_score = None, 0.0
    order = sorted(found, key=lambda i: found[i], reverse=True)[:6]
    for album_id in order:
        comp, _count, rest = found[album_id]
        album = _deezer_data(get_json, f"/album/{album_id}")
        year = _year(album.get("release_date"))
        if not comp and not _unsigned_ok(info, rest, year):
            continue
        tracks = (album.get("tracks") or {}).get("data") or []
        # Un album d'un seul auteur qui n'est pas le compositeur = une autre œuvre ;
        # une compilation de chansons (plusieurs interprètes) reste permise.
        single = len({norm((t.get("artist") or {}).get("name")) for t in tracks}) <= 1
        if single and signed_by_other(info, (album.get("artist") or {}).get("name") or ""):
            continue
        weight = 1.25 if comp else 1.0
        if not is_series and info.get("year") and year and abs(year - info["year"]) > 3:
            weight *= 0.7
        for tr in tracks:
            if not tr.get("preview") or _bad(tr.get("title"), _BAD_TRACK):
                continue
            score = _track_score(info, tr.get("title"), tr.get("rank")) * weight
            if score > best_score:
                artist = (tr.get("artist") or {}).get("name") or ""
                best_score = score
                best = {"source": "deezer", "kind": "audio", "url": tr["preview"],
                        "label": f"{artist} – {tr.get('title')}", "album": album.get("title") or "",
                        "artist": (album.get("artist") or {}).get("name") or "",
                        "image": album.get("cover_big") or "", "link": album.get("link") or ""}
    return best


def itunes(info: dict, get_json) -> dict | None:
    """Repli quand Deezer n'a rien (l'ordre d'iTunes suit à peu près la popularité)."""
    is_series = bool(info.get("is_series"))
    titles = title_variants(info.get("titles"))
    names = [t for t in info.get("titles") or [] if t]
    if not names:
        return None
    best, best_score = None, 0.0
    for name, country in ((names[0], "US"), (names[-1], "FR")):
        data = get_json(ITUNES, {"term": f"{name} soundtrack", "media": "music", "entity": "song",
                                 "limit": 50, "country": country}) or {}
        for i, it in enumerate(data.get("results") or []):
            rest = album_match(it.get("collectionName"), titles, is_series)
            artist = it.get("collectionArtistName") or it.get("artistName") or ""
            if rest is None or not it.get("previewUrl") or _bad(artist, _BAD_ARTIST) \
                    or _bad(it.get("trackName"), _BAD_TRACK) \
                    or signed_by_other(info, f"{artist} {it.get('artistName') or ''}"
                                       if it.get("collectionArtistName") is None else artist):
                continue
            comp = composer_match(info.get("composers"), f"{artist} {it.get('artistName') or ''}",
                                  info.get("aliases"))
            if not comp and not _unsigned_ok(info, rest, _year(it.get("releaseDate"))):
                continue
            score = _track_score(info, it.get("trackName"), 1000 - i * 10) * (1.25 if comp else 1.0)
            if score > best_score:
                best_score = score
                art = str(it.get("artworkUrl100") or "").replace("100x100bb", "400x400bb")
                best = {"source": "itunes", "kind": "audio", "url": it["previewUrl"],
                        "label": f"{it.get('artistName')} – {it.get('trackName')}",
                        "album": it.get("collectionName") or "", "artist": artist, "image": art,
                        "link": it.get("collectionViewUrl") or ""}
        if best:
            break
    return best


def official_album(info: dict, get_json) -> dict | None:
    """L'album officiel seul (bouton « Écouter la bande originale »)."""
    for source in (deezer, itunes):
        try:
            choice = source(info, get_json)
        except Exception:
            continue
        if choice:
            return choice
    return None


# ── 3. YouTube, à conditions strictes ────────────────────────────────────────

_YT_BAD = ("cover", "remix", "piano", "guitar", "violin", "flute", "drum", "tutorial", "lesson",
           "reaction", "reacts", "karaoke", "hour", "hours", "loop", "slowed", "reverb", "8 bit",
           "nightcore", "fan made", "fanmade", "parody", "parodie", "meme", "ringtone", "lofi",
           "trailer", "bande annonce", "teaser", "review", "critique", "episode", "scene",
           "behind the scenes", "compilation", "mashup", "amv", "tribute", "reorchestrated",
           "synthesia", "midi", "mix", "playlist", "full album", "recreation", "remake of",
           "game", "gameplay", "forza", "walkthrough", "jukebox", "source music", "bonus track",
           "alternate", "unused", "outtake", "dies", "logo", "marvel intro", "arr", "arranged",
           "arrangement", "vs", "versus", "comparison")
_YT_SERIES = ("theme", "themes", "opening", "intro", "generique", "main title", "title sequence",
              "theme song", "opening credits")
_YT_MOVIE = ("theme", "soundtrack", "ost", "main title", "score", "bande originale", "generique")


def _video_ok(info: dict, video: dict) -> bool:
    name = f" {norm(video.get('title'))} "
    is_series = bool(info.get("is_series"))
    duration = video.get("duration") or 0
    if not duration or not ((20 <= duration <= 240) if is_series else (60 <= duration <= 420)):
        return False
    titles = title_variants(info.get("titles"))
    hit = next((t for t in titles if f" {t} " in name), None)
    if not hit:
        return False
    after = name.split(f" {hit} ", 1)[1].split()
    if after and after[0] in ("2", "3", "4", "5", "ii", "iii", "iv", "part", "chapter"):
        return False                                    # la suite, pas cette œuvre
    around = name.replace(f" {hit} ", " ")
    if any(f" {w} " in around for w in _YT_BAD):
        return False
    if is_series and any(f" {w} " in around for w in ("movie", "film")):
        return False                                    # le film du même nom
    if not any(f" {w} " in around for w in (_YT_SERIES if is_series else _YT_MOVIE)):
        return False
    ref = info.get("year") or 0
    years = [int(y) for y in re.findall(r" ((?:19|20)\d\d)(?= )", around)]
    if ref and years and min(abs(y - ref) for y in years) > 2:
        return False
    signed = composer_match(info.get("composers"), f"{video.get('title')} {video.get('channel')}",
                            info.get("aliases"))
    if len(hit.split()) == 1 and not name.startswith(f" {hit} ") and not (ref and ref in years):
        return False                          # « Dinosaur Revolution » n'est pas « Revolution »
    if not is_series:
        return signed                                   # film : il faut le bon compositeur
    if len(hit.split()) == 1:                           # « Forever », « Racines » : trop vague seul
        return signed or bool(ref and ref in years) or \
            any(f" {w} " in around for w in ("tv", "serie", "series"))
    return True


def youtube(info: dict, yt_search) -> list[dict]:
    """Jusqu'à trois vidéos sûres, la plus regardée d'abord (la suivante sert de secours)."""
    titles = [t for t in info.get("titles") or [] if t]
    if not titles:
        return []
    main, year = titles[0], info.get("year") or ""
    composer = (info.get("composers") or [""])[0]
    if info.get("is_series"):
        queries = [f"{main} {year} tv opening theme"]
        if norm(titles[-1]) != norm(main):
            queries.append(f"{titles[-1]} générique série")
    elif composer:
        queries = [f"{main} {composer} theme"]
    else:
        return []
    for query in queries:
        ok = [v for v in (yt_search(query.strip()) or []) if v.get("id") and _video_ok(info, v)]
        if ok:
            ok.sort(key=lambda e: e.get("view_count") or 0, reverse=True)
            return [{"source": "youtube", "kind": "youtube",
                     "url": f"https://www.youtube.com/watch?v={v['id']}", "label": v.get("title") or ""}
                    for v in ok[:3]]
    return []


def candidates(info: dict, get_json, yt_search=None, errors: list | None = None):
    """Choix successifs, du plus sûr au moins sûr (l'appelant s'arrête au premier qui
    se télécharge). `errors` reçoit les pannes : rien trouvé + panne ≠ « n'existe pas »."""
    steps = [("themerrdb", lambda: themerr(info, get_json)),
             ("deezer", lambda: deezer(info, get_json)),
             ("itunes", lambda: itunes(info, get_json))]
    if yt_search:
        steps.append(("youtube", lambda: youtube(info, yt_search)))
    for name, step in steps:
        try:
            choice = step()
        except Exception as exc:
            if errors is not None:
                errors.append(f"{name}: {exc}")
            continue
        if isinstance(choice, list):
            yield from choice
        elif choice:
            yield choice
