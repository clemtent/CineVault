import re
import os
from app.core import hidden_subprocess as subprocess
import time
import unicodedata
from pathlib import Path
from typing import Callable

VIDEO_EXTENSIONS = {
    ".mkv", ".mp4", ".avi", ".mov", ".wmv",
    ".m4v", ".flv", ".ts", ".m2ts", ".iso", ".mpg", ".mpeg",
}

# Aucun dossier d'avance : chaque installation ajoute les siens.
NETWORK_SHARES: list[str] = []

from app.core.library_sources import paths as _library_source_paths, legacy_defaults as _legacy_defaults
from app.core import mixed_library
NETWORK_SHARES = _library_source_paths("movies", _legacy_defaults(NETWORK_SHARES))


def movie_scan_roots():
    from app.core.series_scanner import SERIES_SHARES
    return list(dict.fromkeys([*NETWORK_SHARES, *(r for r in SERIES_SHARES if mixed_library.is_mixed_root(r))]))

# NAS credentials
_NAS_USER = "utilisateur"
from app.core.api_keys import nas_password  # mot de passe : CV_NAS_PASS ou personal_keys.py, jamais dans le code


# Un partage injoignable n'est PAS re-tenté avant ce délai. Le pilote automatique
# repasse toutes les 10 s : sans ce frein, un identifiant devenu invalide produit
# des centaines de tentatives d'authentification par minute.
_RETRY_COOLDOWN = 300.0
_last_fail: dict = {}
_locked_out: set = set()


def _connect_share(share: str) -> bool:
    """Rendre le partage UNC accessible.

    ⚠️ L'ORDRE EST CRUCIAL — accès direct D'ABORD, identifiants seulement après.

    Les partages sont le plus souvent déjà montés par l'utilisateur : dans ce cas
    aucune authentification n'est nécessaire. L'ancienne version tentait un
    `net use` AVANT de vérifier l'accès, donc chaque passage du pilote automatique
    (toutes les 10 s, 7 partages) valait 7 tentatives de connexion. Le jour où le
    mot de passe codé en dur n'a plus correspondu, ça a VERROUILLÉ le compte côté
    serveur (WinError 1909, vécu le 20/09/2026) — et la bibliothèque entière est
    devenue inaccessible à cause du client, pas du NAS.

    Elle faisait aussi `net use * /delete /y` en cas de conflit, ce qui supprimait
    TOUS les montages de l'utilisateur, y compris ceux d'autres serveurs.
    Supprimé : on ne touche jamais aux sessions qu'on n'a pas créées.
    """
    from pathlib import Path as _Path

    def _direct() -> bool:
        # exists() peut LEVER (et pas seulement renvoyer False) sur un partage en
        # erreur : compte verrouillé, hôte injoignable…
        try:
            return _Path(share).exists()
        except OSError as exc:
            if getattr(exc, "winerror", None) == 1909:
                _locked_out.add(share)
            return False

    # ── 1. Accès direct : le cas NORMAL, aucun identifiant en jeu ────────────
    if _direct():
        return True
    if not str(share).startswith("\\\\"):
        return False  # disque local ou monté : jamais de net use avec les identifiants NAS

    # ── 2. Compte déjà vu verrouillé → on n'insiste SURTOUT pas ──────────────
    if share in _locked_out:
        print(f"[Scanner] {share} : compte « {_NAS_USER} » VERROUILLÉ côté serveur "
              f"(WinError 1909). Aucune nouvelle tentative — réessayer aggrave le "
              f"verrouillage. Débloque le compte sur le NAS, ou monte le partage "
              f"à la main, puis relance le scan.")
        return False

    # ── 3. Frein : un partage qui vient d'échouer n'est pas re-tenté ─────────
    if time.time() - _last_fail.get(share, 0.0) < _RETRY_COOLDOWN:
        return False

    # ── 4. UNE seule tentative authentifiée ──────────────────────────────────
    password = nas_password()
    if not password:
        _last_fail[share] = time.time()
        print(f"[Scanner] {share} injoignable et aucun mot de passe réseau configuré "
              f"(CV_NAS_PASS) : monte le partage à la main.")
        return False
    try:
        r = subprocess.run(
            ["net", "use", share, password, f"/user:{_NAS_USER}", "/persistent:no"],
            capture_output=True, encoding="cp850", timeout=20,
        )
        if r.returncode == 0:
            print(f"[Scanner] Connecté via net use : {share}")
            return True
        combined = ((r.stdout or "") + (r.stderr or "")).lower()
        if "1909" in combined or "verrouill" in combined:
            _locked_out.add(share)
            print(f"[Scanner] {share} : COMPTE VERROUILLÉ (1909) — on arrête là.")
        elif "1219" in combined:
            # Session déjà ouverte vers ce serveur avec un autre compte. On ne
            # casse PAS les sessions existantes : l'accès direct a déjà été testé
            # en 1, donc il n'y a rien de plus à tenter sans nuire.
            print(f"[Scanner] {share} : session existante avec un autre compte (1219) "
                  f"et accès direct refusé. Monte le partage à la main.")
        else:
            print(f"[Scanner] net use échoué ({r.returncode}) : {(r.stderr or '').strip()}")
    except Exception as exc:
        if getattr(exc, "winerror", None) == 1909:
            _locked_out.add(share)
        # TimeoutExpired recopie toute la commande, mot de passe compris : on le masque.
        print(f"[Scanner] Erreur net use {share} : {str(exc).replace(password, '***')}")

    _last_fail[share] = time.time()
    print(f"[Scanner] Impossible d'accéder à {share}")
    return False

# Tokens to strip from filenames before using as search query
_NOISE = re.compile(
    r"\b("
    r"720p|1080p|2160p|4k|4klight|uhd|hdr(?:10)?\+?|hdrip|"
    r"bluray|blu[-\s]?ray|bdrip|brrip|"
    r"webrip|web-?dl|webdl|"
    r"dvdrip|dvdscr|dvd|"
    r"hdtv|pdtv|ts|tc|cam|scr|"
    r"x264|x265|h264|h265|hevc|avc|"
    r"aac|dts|ac3|mp3|truehd|atmos|"
    r"xvid|divx|"
    r"repack|proper|extended|theatrical|directors.?cut|unrated|"
    r"multi|french|english|truefrench|truefench|vf|vff|vfi|vf2|vfq|vf1|vostfr|vo|"
    # « 10 bits » s'écrit aussi avec une espace et un « s » (« WEBRip.10.bits »)
    r"remux|10\s?bits?|8\s?bits?|sdr|mhd|hdlight|dolby|dv|custom|mpeg2|"
    r"\d{2}th\s+anniversary(?:\s+edition)?|"
    r"eac3|dd5|dts-hd|ddp|dcp|avc|"
    # tags/plateformes et groupes de release fréquents dans cette bibliothèque
    r"amzn|nf|dsnp|atvp|hmax|web|dl|hdl|mhdgz|hdlight|slay3r|gl0p|av1|"
    r"vostvf|subfrench|imax|remastered|colorise|colorisé|integrale|intégrale|"
    r"criterion(?:\s+collection)?"
    r")\b",
    re.IGNORECASE,
)

# Strip trailing language codes ("Fr En", "Fr", "En") that appear at the END
# of a title after the real words — but NOT at the start (e.g. "En Avant" is valid).
# ── Pré-nettoyage appliqué au nom BRUT (avant que « . » et « - » ne deviennent
# des espaces et ne perdent leur sens) ────────────────────────────────────────
# Spec audio TOUJOURS collée à un codec : « AAC.2.0 », « DDP5.1 », « DTS-HD.MA5.1 ».
# C'est la seule façon de distinguer le bruit « AAC 2 0 » du VRAI titre « Ralph 2.0 » :
# une fois les points transformés en espaces, les deux sont identiques.
_AUDIO_SPEC = re.compile(
    r"\b(?:e?ac3|he[-. ]?aac|aac|dts(?:[-. ]?hd)?(?:[-. ]?ma)?|ddp?|dd|truehd|"
    r"atmos|mp3|flac|opus|lpcm|pcm)[-. ]?\d(?:[-. ]\d)?\b",
    re.IGNORECASE,
)

# Groupe de release collé en fin (« -QTZ », « -Freek911 », « -Slay3R »).
# ⚠️ Ne JAMAIS l'appliquer avant l'année : « Ant-Man » y perdrait son « -Man ».
# On ne l'applique donc qu'à ce qui SUIT l'année (= de la technique 9 fois sur 10).
_RELEASE_GROUP = re.compile(r"[-–]\s*[A-Za-z0-9]{2,12}\s*$")

_TRAILING_LANG = re.compile(
    r"(?:\s+\b(?:fr|en|vf|vff|vfi|vfq|vf2|multi|ad)\b)+$",
    re.IGNORECASE,
)

_YEAR_RE = re.compile(r"(?<!\d)((?:19|20)\d{2})(?!\d)")


_ROMAN_RE = re.compile(r"^(?=[MDCLXVI]+$)M*(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3})$", re.I)
_ROMAN_VAL = {"I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000}


def _smart_case(w: str) -> str:
    """Capitalise un mot SANS casser les chiffres romains ni les sigles.
    « iii » → « III », « vi » → « VI », « s.h.i.e.l.d » reste tel quel."""
    if not w:
        return w
    core = w.strip("()[],.:;!?'\"")
    if len(core) > 1 and _ROMAN_RE.match(core):
        return w.upper()
    if w.isupper() and len(w) > 1:          # sigle déjà en majuscules
        return w
    return w.capitalize()


def _roman_to_int(r: str) -> int:
    r = r.upper()
    if not _ROMAN_RE.match(r):
        return 0
    tot = prev = 0
    for ch in reversed(r):
        v = _ROMAN_VAL.get(ch, 0)
        tot = tot - v if v < prev else tot + v
        prev = max(prev, v)
    return tot


def title_variants(title: str) -> list[str]:
    """Variantes de recherche TMDB, de la plus fidèle à la plus permissive.
    Beaucoup de fichiers portent une numérotation « fan » ou un sous-titre collé :
    « Superman V - Returns » → « Superman Returns », « Saw III » → « Saw 3 »."""
    t = (title or "").strip()
    out, seen = [], set()

    def add(x):
        x = re.sub(r"\s{2,}", " ", (x or "")).strip(" -–—:,")
        if x and x.lower() not in seen:
            seen.add(x.lower())
            out.append(x)

    add(t)
    # chiffre romain ↔ arabe (Saw III ↔ Saw 3)
    def _swap(m):
        n = _roman_to_int(m.group(0))
        return str(n) if n else m.group(0)
    swapped = re.sub(r"\b[MDCLXVI]{1,6}\b", _swap, t, flags=re.I)
    if swapped != t:
        add(swapped)
    # retire une numérotation de saga suivie d'un vrai sous-titre :
    # « Superman V Returns » → « Superman Returns » ; « Resident Evil 4 Afterlife » → « Resident Evil Afterlife »
    m = re.match(r"^(.*?)\s+(?:\d{1,2}|[MDCLXVI]{1,6})\s+(.+)$", t, re.I)
    if m and len(m.group(2)) > 2:
        add(f"{m.group(1)} {m.group(2)}")
        add(m.group(2))                      # parfois le vrai titre est le sous-titre seul
    # coupe au premier séparateur fort (« Titre - Sous-titre »)
    if " - " in t:
        add(t.split(" - ")[0])
    # sans la numérotation finale (« Cars 2 » garde « Cars »)
    add(re.sub(r"\s+(?:\d{1,2}|[MDCLXVI]{1,6})$", "", t, flags=re.I))
    return out[:6]



_TMDB_IN_NAME = re.compile(r"[\[{(]\s*tmdb(?:id)?[-=: ]\s*(\d{2,9})\s*[\]})]", re.I)


def tmdb_id_from_name(name: str) -> int:
    """Identifiant TMDB écrit DANS le nom du fichier (convention Jellyfin/Plex :
    « A-X-L (2018) {tmdb-438590} »). C'est la source la plus fiable qui soit —
    aucune recherche par titre ne fera mieux, donc on la tente en premier."""
    m = _TMDB_IN_NAME.search(name or "")
    return int(m.group(1)) if m else 0


def match_movie(tmdb, title: str, year: int | None, stem: str | None = None,
                path: str | None = None, rejects=()):
    """Cherche un film sur TMDB en essayant plusieurs variantes du titre.
    Ordre : identifiant écrit dans le nom du fichier → titre exact AVEC l'année
    (le plus sûr) → variantes AVEC l'année → titre exact SANS année → variantes
    SANS année. On s'arrête au 1er résultat.
    Rien trouvé → matcher v2 (app/core/matcher.py : titre principal, titre
    alternatif, parties du nom, titre anglais, titres alternatifs TMDB, année ±1,
    ressemblance tolérante) — appliqué SEULEMENT s'il est sûr (confiance ≥ 85).
    `rejects` : fiches TMDB que l'admin a refusées pour ce fichier."""
    title = unicodedata.normalize("NFC", title or "")
    rejects = set(rejects or ())
    tid = tmdb_id_from_name(stem or "")
    if tid:
        try:
            d = tmdb.fetch_full_by_id(tid)
            if d:
                return d
        except Exception:
            pass
    variants = title_variants(title)
    if year:
        for v in variants:
            d = tmdb.fetch_full(v, year)
            if d and d.get("tmdb_id") not in rejects:
                return d
    for v in variants:
        d = tmdb.fetch_full(v, None)
        if d and d.get("tmdb_id") not in rejects:
            return d
    try:
        from app.core.matcher import auto_match_movie
        base = os.path.splitext(os.path.basename(stem or path or ""))[0]
        best = auto_match_movie(tmdb, file_path=path or "", stem=base, rejects=rejects)
        if best:
            d = tmdb.fetch_full_by_id(best["tmdb_id"], title, year)
            if d:
                print(f"[Scanner] matcher v2 : {ascii(base[:60])} -> {best['tmdb_id']} "
                      f"(confiance {best['confidence']:.0f})")
                return d
    except Exception as exc:
        print(f"[Scanner] matcher v2 : {exc}")
    return None


class MovieScanner:
    """Scans network shares and extracts video file metadata."""

    def scan_all(
        self, progress_cb: Callable[[dict], None] | None = None
    ) -> list[dict]:
        movies: list[dict] = []
        for share in movie_scan_roots():
            movies.extend(self.scan_share(share, progress_cb))
        return movies

    def scan_share(
        self,
        share_path: str,
        progress_cb: Callable[[dict], None] | None = None,
        *, excluded=None,
    ) -> list[dict]:
        movies: list[dict] = []

        # ── Authenticate first ───────────────────────────────────────────────
        if not _connect_share(share_path):
            print(f"[Scanner] Impossible de se connecter à {share_path}")
            return movies

        try:
            root = Path(share_path)
            if not root.exists():
                print(f"[Scanner] Inaccessible : {share_path}")
                return movies

            if mixed_library.is_mixed_root(root):
                for fp, kind, _ in mixed_library.videos(root, excluded):
                    if kind == "movie":
                        info = self._file_info(root, share_path, fp, mixed_library.movie_stem(fp.relative_to(root)))
                        movies.append(info)
                        if progress_cb:
                            progress_cb(info)
                return movies

            # Use os.walk so folders starting with $ (e.g. $Movie Name) are traversed;
            # only skip known Windows system folders.
            _SKIP = {'$RECYCLE.BIN', 'SYSTEM VOLUME INFORMATION',
                     '$WINDOWS.~BT', '$WINDOWS.~WS', '$SYSRESET',
                     '#RECYCLE', '.RECYCLE.BIN'}
            for dirpath, dirnames, filenames in os.walk(str(root)):
                dirnames[:] = [d for d in dirnames if d.upper() not in _SKIP]
                for fname in filenames:
                    fp = Path(dirpath) / fname
                    if fp.suffix.lower() not in VIDEO_EXTENSIONS:
                        continue

                    info = self._file_info(root, share_path, fp)
                    movies.append(info)
                    if progress_cb:
                        progress_cb(info)

        except PermissionError:
            print(f"[Scanner] Accès refusé : {share_path}")
        except OSError as exc:
            print(f"[Scanner] Erreur sur {share_path} : {exc}")

        return movies

    def _file_info(self, root, share, fp, stem=None):
        title, year = self._parse_filename(stem or fp.stem)
        return dict(file_path=str(fp), source=share, source_name=root.name or root.drive or str(root),
                    filename=fp.name, title_guess=title, year_guess=year)

    # ── Filename parsing ─────────────────────────────────────────────────────
    @staticmethod
    def _parse_filename(stem: str) -> tuple[str, int]:
        """Return (clean_title, year) from a video filename stem."""
        # Accents RECOMPOSÉS : un nom venu d'un Mac arrive décomposé (NFD, « e » +
        # accent combinant) ; envoyé tel quel, TMDB ne trouvait rien (« Le cercle des
        # poètes disparus » restait non reconnu à chaque scan).
        stem = unicodedata.normalize("NFC", stem or "")
        raw = stem

        # Find year — sur le nom BRUT, tant que « . » et « - » ont encore un sens.
        # On prend la DERNIÈRE année trouvée, pas la première : quand le TITRE
        # contient lui-même une année (Blade Runner 2049, 1917, 2012, 300…), la
        # première est celle du titre et la vraie année de sortie suit.
        # « Blade.Runner.2049.2017.… » donnait « Blade Runner » + année 2049 et
        # laissait « 2017 » dans le titre → aucune correspondance TMDB.
        year = 0
        _years = list(_YEAR_RE.finditer(raw))
        m = _years[-1] if _years else None
        if m:
            year = int(m.group(1))
            # On garde AUSSI ce qui suit l'année : beaucoup de fichiers placent le
            # vrai sous-titre après (« Superman V (2006) - Returns »). Le nettoyage
            # du bruit juste en dessous supprime les tags techniques qui traînent.
            head, tail = raw[: m.start()], raw[m.end():]
            # Le groupe de release ne se retire QUE dans la partie d'après l'année.
            tail = _RELEASE_GROUP.sub(" ", tail)
            raw = head + " " + tail

        # Spec audio collée au codec, à retirer AVANT le passage aux espaces.
        raw = _AUDIO_SPEC.sub(" ", raw)

        # Replace separators with spaces
        s = re.sub(r"[._\-\[\](){}]+", " ", raw).strip()

        # Strip noise tokens (codecs, quality tags, language markers)
        s = _NOISE.sub(" ", s).strip()
        # Strip trailing standalone language codes ("Fr En", "En", etc.)
        # but only at the END so "En Avant" is not mangled
        s = _TRAILING_LANG.sub("", s).strip()
        s = re.sub(r"\s{2,}", " ", s).strip()

        # Résidu de spec audio « 5.1 » devenu « 5 1 » après remplacement des séparateurs
        s = re.sub(r"\b[257] 1\b", " ", s)
        # Retire les SIGLES de groupe restés en fin (« ENG GHT », « BYOR », « TFA »,
        # « HD »). On s'arrête aux chiffres romains (Saw III) et on ne touche JAMAIS
        # aux chiffres (« Frere des Ours 2 » garde son 2).
        _toks = s.split()
        while len(_toks) > 1:
            last = _toks[-1]
            if _ROMAN_RE.match(last) or not last.isupper() or len(last) > 8:
                break
            _toks.pop()
        s = " ".join(_toks)
        # Retire un éventuel groupe de release collé en fin (« -mHDgz », « -GL0P »)
        s = re.sub(r"[-–]\s*[A-Za-z0-9]{3,10}\s*$", "", s).strip()

        # Mise en forme du titre : `capitalize()` cassait les CHIFFRES ROMAINS
        # (« III » → « Iii », « VI » → « Vi ») et les sigles, ce qui faisait
        # échouer la recherche TMDB (Saw III, Gladiator II, Scream VI...).
        if s:
            s = " ".join(_smart_case(w) for w in s.split())

        return s or stem, year


class Scanner:
    """Full movie scanner: file discovery + TMDB enrichment + cache storage."""

    def __init__(self, cache, tmdb):
        self._cache = cache
        self._tmdb = tmdb
        self._file_scanner = MovieScanner()

    def scan_all(self, force: bool = False) -> list[dict]:
        from app.core.media_relocation import reconcile_moves
        files = self._file_scanner.scan_all()
        results = self.index_files(files, force)
        reconcile_moves(self._cache, "movies", (f["file_path"] for f in files),
                        [root for root in movie_scan_roots() if os.path.isdir(root)])
        return results

    def index_files(self, files, force=False):
        results: list[dict] = []
        for fi in files:
            fp = fi["file_path"]
            # Use cached data unless force=True
            if not force:
                existing = self._cache.get_movie(fp)
                if existing and existing.get("tmdb_id"):
                    if mixed_library.is_mixed_file(fp):
                        self._cache.reconcile_mixed_movie(fp)
                    results.append(dict(existing))
                    continue
            # Fetch from TMDB — plusieurs VARIANTES du titre avant d'abandonner
            # (numérotation « fan », sous-titre collé, chiffre romain ↔ arabe).
            data = None
            try:
                rejects = ()
                try:
                    from app.core.matcher import load_rejects
                    rejects = load_rejects(self._cache._conn(), "movie", fp)
                except Exception:
                    rejects = ()
                data = match_movie(self._tmdb, fi["title_guess"], fi["year_guess"] or None,
                                   stem=fi.get("filename") or "", path=fp, rejects=rejects)
            except Exception as exc:
                print(f"[Scanner] TMDB {fi['title_guess']}: {exc}")
                data = None
            if data:
                data.update(
                    file_path=fp,
                    source=fi.get("source", ""),
                    source_name=fi["source_name"],
                    filename=fi["filename"],
                )
            else:
                data = {
                    **fi,
                    "title": fi["title_guess"],
                    "year": fi["year_guess"],
                    "overview": "",
                    "vote_average": 0.0,
                    "vote_count": 0,
                    "genres": [],
                    "cast": [],
                    "poster_path": "",
                    "backdrop_path": "",
                    "director": "",
                    "tagline": "",
                    "runtime": 0,
                    "original_language": "",
                    "writer": "",
                    "composer": "",
                    "production_countries": [],
                    "spoken_languages": [],
                    "budget": 0,
                    "revenue": 0,
                    "status": "",
                    "homepage": "",
                    "keywords": [],
                    "tmdb_id": 0,
                }
            self._cache.save_movie(fp, data)
            results.append(data)
        return results
