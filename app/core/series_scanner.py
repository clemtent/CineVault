"""
Series scanner — walks \\\\MON-SERVEUR\\serie1/2/3 and extracts
show/season/episode information from the folder structure.

Ne JAMAIS indexer un partage films comme séries : voir `_under_film_root` et
`_looks_like_film_share` (incident des 68 fausses séries « 2014 », « 2017 »…).
"""
from __future__ import annotations

import re
import os
from app.core import hidden_subprocess as subprocess
import time
from pathlib import Path
from typing import Callable

VIDEO_EXTENSIONS = {
    ".mkv", ".mp4", ".avi", ".mov", ".wmv",
    ".m4v", ".flv", ".ts", ".m2ts", ".iso", ".mpg", ".mpeg",
}

# Aucun dossier d'avance : chaque installation ajoute les siens.
SERIES_SHARES: list[str] = []

from app.core.library_sources import paths as _library_source_paths, legacy_defaults as _legacy_defaults
from app.core import mixed_library
SERIES_SHARES = _library_source_paths("series", _legacy_defaults(SERIES_SHARES))

_NAS_USER = "utilisateur"
from app.core.api_keys import nas_password  # mot de passe : CV_NAS_PASS ou personal_keys.py, jamais dans le code

# Un « s » en fin de mot suivi d'un séparateur n'est pas une saison, et le numéro
# ne coupe pas une année : « Les Amériques.1991 » donnait la saison 19.
_SEASON_RE  = re.compile(r"(?:(?<![^\W\d_])s(?:aisons?|easons?)?[\s._-]?|s(?:aisons?|easons?)?)"
                         r"(\d{1,2})(?!\d)", re.IGNORECASE)
_EP_RE      = re.compile(r"[Ss](\d{1,2})[Ee](\d{1,3})", re.IGNORECASE)
_EP_NxEE_RE = re.compile(r"(?<![\d.])([0-9]{1,2})[xX]([0-9]{1,3})(?!\d)")  # 1x02, 2x15
_EP2_RE     = re.compile(r"(?<!\d)[Ee](?:p(?:isode)?)?[\s._-]?(\d{1,3})(?!\d)", re.IGNORECASE)
# Vieilles séries / mini-séries SANS marqueur S/E explicite (ex. "01 - Titre.mkv",
# "Titre - 01.mkv") : numéro isolé en tête ou en fin de nom (séparé par un espace/tiret/point).
_EP3_LEAD_RE  = re.compile(r"^(\d{1,3})(?=[\s._-])")
_EP3_TRAIL_RE = re.compile(r"(?<=[\s._-])(\d{1,3})$")
_YEAR_RE    = re.compile(r"\(?((?:19|20)\d{2})\)?")
# Dossier de 1er niveau qui n'est QU'UNE année (« 2014 ») : c'est le rangement des
# partages FILMS (films1\2014\Film (2014).mkv), jamais un nom de série — sauf vraie
# série au titre-année (« 1923 »), qui contient alors au moins un marqueur d'épisode
# (S01E01 / 1x01 ou dossier « Saison 1 ») — voir `_year_folder_is_series`.
_YEAR_FOLDER_RE = re.compile(r"^(?:19|20)\d{2}$")
# Un partage dont au moins la MOITIÉ des dossiers de 1er niveau (et au moins 5) sont
# des années est un partage de films : on refuse de l'indexer comme séries.
_FILM_SHARE_MIN_YEARS = 5
_FILM_SHARE_RATIO     = 0.5


def _film_roots() -> list[str]:
    """Racines des partages FILMS (source unique : app/core/scanner.py)."""
    try:
        from app.core.scanner import NETWORK_SHARES
        return [str(r) for r in NETWORK_SHARES]
    except Exception:
        return []


def _normp(p: str) -> str:
    return os.path.normcase(os.path.normpath(str(p or "")))


def _under_film_root(path: str, film_roots: list[str]) -> bool:
    """Le chemin est-il un partage films, ou situé dessous ?
    Incident du 22 sept : 802 films de films1 indexés comme épisodes de 68 fausses
    séries (« 2014 », « 2017 »…). Un fichier sous une racine films n'est JAMAIS un
    épisode, quelle que soit la configuration des partages séries."""
    np = _normp(path)
    for r in film_roots:
        nr = _normp(r).rstrip("\\/")
        if nr and (np == nr or np.startswith(nr + os.sep)):
            return True
    return False


def _strong_episode_marker(stem: str) -> bool:
    """S01E02 ou 1x02 : seul marqueur assez fort pour accepter un dossier-année."""
    return bool(_EP_RE.search(stem) or _EP_NxEE_RE.search(stem))


# Sous-dossier de saison explicite (« Saison 1 », « Season 02 », « S03 ») : lui
# aussi prouve une série. Volontairement STRICT (ancré en tête de nom) — le
# `_SEASON_RE` du parseur est bien trop large pour trancher (« Films 1978 » y
# matche « s 19 »).
# Le numéro doit être SUIVI d'un séparateur ou de la fin du nom : sinon un dossier
# de film « S1m0ne (2002) » rangé sous films\2002 ferait passer l'année pour une série.
_SEASON_FOLDER_RE = re.compile(r"^(?:saison|season|s)[\s._-]*\d{1,2}(?=$|[\s._\-(\[])",
                               re.IGNORECASE)


def _year_folder_is_series(folder: Path) -> bool:
    """Un dossier de série nommé par une ANNÉE (« 1883 », « 1923 », « 2014 ») est-il
    une vraie série ? Oui dès qu'il contient UN marqueur d'épisode : fichier vidéo
    S01E02 / 1x02, ou sous-dossier de saison explicite. Un dossier-année qui ne
    contient que des « Titre (AAAA).mkv » est un rangement de FILMS (incident
    films1 du 22 sept) → ignoré en entier.
    Décision par DOSSIER (et non par fichier) : les fichiers sans marqueur d'une
    vraie série (« 1883 - Making-of.mkv ») restent indexés avec leurs frères."""
    for dirpath, dirnames, filenames in os.walk(str(folder)):
        dirnames[:] = [d for d in dirnames if not d.startswith(("$", "."))]
        if dirpath != str(folder) and _SEASON_FOLDER_RE.match(os.path.basename(dirpath)):
            return True
        for fname in filenames:
            stem, ext = os.path.splitext(fname)
            if ext.lower() in VIDEO_EXTENSIONS and _strong_episode_marker(stem):
                return True
    return False


def _looks_like_film_share(root: Path) -> bool:
    """Le partage est-il rangé PAR ANNÉES, comme un partage films ?
    Pendant une renumérotation des partages, un partage « serie1 » a pointé
    quelques heures sur le contenu de films1 : sans ce contrôle, le scan en fait
    des dizaines de fausses séries. Mieux vaut ne rien indexer ce tour-ci."""
    try:
        dirs = [e.name for e in os.scandir(str(root))
                if e.is_dir() and not e.name.startswith(("$", "."))]
    except OSError:
        return False
    if len(dirs) < _FILM_SHARE_MIN_YEARS:
        return False
    years = sum(1 for d in dirs if _YEAR_FOLDER_RE.match(d))
    return years >= _FILM_SHARE_MIN_YEARS and years >= len(dirs) * _FILM_SHARE_RATIO


_RETRY_COOLDOWN = 300.0
_last_fail: dict = {}
_locked_out: set = set()


def _connect_share(share: str) -> bool:
    """Accès direct D'ABORD, identifiants seulement si vraiment nécessaire.
    Mêmes garde-fous que `app/core/scanner.py` : un compte verrouillé (WinError
    1909) n'est JAMAIS re-sollicité, et un échec impose un délai avant nouvelle
    tentative — sinon le pilote automatique (toutes les 10 s) verrouille le
    compte côté serveur en quelques minutes."""
    def _direct() -> bool:
        try:
            return Path(share).exists()
        except OSError as exc:
            if getattr(exc, "winerror", None) == 1909:
                _locked_out.add(share)
            return False

    if _direct():
        return True
    if share in _locked_out:
        print(f"[SeriesScanner] {share} : compte « {_NAS_USER} » VERROUILLÉ (1909) — "
              f"aucune nouvelle tentative.")
        return False
    if time.time() - _last_fail.get(share, 0.0) < _RETRY_COOLDOWN:
        return False
    password = nas_password()
    if not password:
        _last_fail[share] = time.time()
        print(f"[SeriesScanner] {share} injoignable et aucun mot de passe réseau "
              f"configuré (CV_NAS_PASS) : monte le partage à la main.")
        return False

    try:
        r = subprocess.run(
            ["net", "use", share, password, f"/user:{_NAS_USER}", "/persistent:no"],
            capture_output=True, encoding="cp850", timeout=20,
        )
        if r.returncode == 0:
            return _direct()
        combined = ((r.stdout or "") + (r.stderr or "")).lower()
        if "1909" in combined or "verrouill" in combined:
            _locked_out.add(share)
            print(f"[SeriesScanner] {share} : COMPTE VERROUILLÉ (1909) — on arrête là.")
        else:
            print(f"[SeriesScanner] net use échoué ({r.returncode}) : "
                  f"{(r.stderr or '').strip()}")
    except Exception as exc:
        if getattr(exc, "winerror", None) == 1909:
            _locked_out.add(share)
        # TimeoutExpired recopie toute la commande, mot de passe compris : on le masque.
        print(f"[SeriesScanner] net use {share}: {str(exc).replace(password, '***')}")

    _last_fail[share] = time.time()
    return False


def _parse_season(name: str) -> int | None:
    m = _SEASON_RE.search(name)
    return int(m.group(1)) if m else None


def _parse_episode(filename: str) -> tuple[int, int, bool]:
    """Return (season, episode, confident) from filename.
    confident=False = AUCUN marqueur trouvé (numéro par défaut) : plusieurs fichiers
    distincts peuvent alors retomber sur le même (1,1) → le scanner doit éviter la
    collision lui-même (sinon le dédoublonnage à l'affichage en fait disparaître)."""
    # Priority 1: S01E02 or S1E2
    m = _EP_RE.search(filename)
    if m:
        return int(m.group(1)), int(m.group(2)), True
    # Priority 2: 1x02 / 2x15 (NxEE format — e.g. "Show - 1x02 - Title")
    m = _EP_NxEE_RE.search(filename)
    if m:
        return int(m.group(1)), int(m.group(2)), True
    # Priority 3: E02 / Ep02
    m2 = _EP2_RE.search(filename)
    if m2:
        return 1, int(m2.group(1)), True
    # Priority 4 : vieilles séries SANS AUCUN marqueur (juste un numéro dans le nom,
    # ex. mini-séries des années 80/90) — numéro isolé en tête ou en fin de nom.
    m3 = _EP3_LEAD_RE.match(filename) or _EP3_TRAIL_RE.search(filename)
    if m3:
        return 1, int(m3.group(1)), True
    # Aucun numéro trouvable du tout → défaut (1,1), PAS fiable.
    return 1, 1, False


def _clean_title(name: str) -> str:
    """Remove common noise tokens from a show/episode filename."""
    noise = re.compile(
        r"\b(720p|1080p|2160p|4k|uhd|hdrip|bluray|blu-?ray|bdrip|brrip|"
        r"webrip|web-?dl|webdl|dvdrip|dvd|hdtv|x264|x265|h264|h265|hevc|"
        r"aac|dts|ac3|truehd|xvid|divx|repack|proper|extended|"
        r"multi|french|english|vf|vostfr|vo|remux|10bit)\b",
        re.IGNORECASE,
    )
    name = noise.sub("", name)
    name = re.sub(r"[\[\(][^\]\)]*[\]\)]", "", name)  # remove [text] (text)
    name = re.sub(r"[._\-]+", " ", name)
    return name.strip()


class SeriesScanner:
    """Scans NAS series shares and returns a list of episode dicts."""

    def __init__(self):
        # Partages REFUSÉS au dernier scan (racine films, ou partage rangé par
        # années = contenu films) : {partage: raison}. Un appelant qui masque les
        # disparus (sync_missing) doit les traiter comme injoignables.
        self.skipped_shares: dict[str, str] = {}
        self.skipped_files = 0

    def scan_all(
        self, progress_cb: Callable[[dict], None] | None = None
    ) -> list[dict]:
        episodes: list[dict] = []
        # « au dernier scan » : une instance réutilisée ne garde pas les refus
        # d'un scan précédent (le partage a pu redevenir normal entre-temps).
        self.skipped_shares = {}
        self.skipped_files = 0
        for share in SERIES_SHARES:
            episodes.extend(self.scan_share(share, progress_cb))
        return episodes

    def scan_share(
        self, share_path: str,
        progress_cb: Callable[[dict], None] | None = None,
        *, excluded=None,
    ) -> list[dict]:
        episodes: list[dict] = []
        film_roots = _film_roots()
        # Garde-fou n°1 : une racine films (ou un dossier dessous) n'est jamais
        # un partage de séries, même par erreur de configuration.
        if _under_film_root(share_path, film_roots):
            self.skipped_shares[share_path] = "racine films"
            print(f"[SeriesScanner] {share_path} est un partage FILMS : ignore.")
            return episodes
        if not _connect_share(share_path):
            print(f"[SeriesScanner] Cannot connect: {share_path}")
            return episodes

        root = Path(share_path)
        if not root.exists():
            print(f"[SeriesScanner] Inaccessible: {share_path}")
            return episodes
        if mixed_library.is_mixed_root(root):
            source = root.name or root.drive or str(root)
            for fp, kind, identity in mixed_library.videos(root, excluded):
                if kind != "episode":
                    continue
                folder = identity.title + (f" ({identity.year})" if identity.year else "")
                ep = dict(file_path=str(fp), show_key=f"{source}::{folder.title()}",
                          source_name=source, smb_share=share_path, smb_path=str(fp.relative_to(root)),
                          filename=fp.name, show_folder=folder, show_name=identity.title, year_guess=identity.year,
                          season_number=identity.season, episode_number=identity.number, title="")
                episodes.append(ep)
                if progress_cb:
                    progress_cb(ep)
            return episodes
        # Garde-fou n°2 : partage séries qui présente en réalité un rangement de
        # films par années (renumérotation des partages en cours) → rien indexé.
        if _looks_like_film_share(root):
            self.skipped_shares[share_path] = "rangement films (dossiers-annees)"
            print(f"[SeriesScanner] {share_path} ressemble a un partage FILMS "
                  f"(dossiers-annees) : ignore ce tour-ci.")
            return episodes

        source_name = root.name or root.drive or str(root)  # e.g. "F:"

        # Anti-collision : évite que PLUSIEURS fichiers d'une même série/saison sans
        # marqueur S/E (ex. vieille mini-série) retombent tous sur le même numéro
        # d'épisode par défaut → ils seraient sinon silencieusement écrasés par le
        # dédoublonnage (season, episode) à l'affichage (fichiers présents mais absents
        # de la fiche). Un numéro trouvé AVEC CONFIANCE n'est jamais renuméroté (les
        # vrais doublons — même épisode re-téléchargé — continuent de bien fusionner).
        used_ep: dict[tuple[str, int], set[int]] = {}

        # Use os.walk and skip Windows system/garbage folders at every level.
        _SKIP = {'$RECYCLE.BIN', 'SYSTEM VOLUME INFORMATION',
                 '$WINDOWS.~BT', '$WINDOWS.~WS', '$SYSRESET',
                 '#RECYCLE', '.RECYCLE.BIN', 'RECYCLER', 'FOUND.000',
                 'SYSTEM VOLUME INFORMATION'}
        # Regex: skip folders that look like random Windows temp names
        # (all uppercase letters + digits, 6+ chars, no spaces → e.g. "R8UDUV1")
        _GARBAGE_RE = re.compile(r'^[A-Z0-9]{6,}$')
        # Verdict « vraie série au titre-année ? » par dossier-année, calculé une
        # seule fois (voir `_year_folder_is_series`).
        year_folder_ok: dict[str, bool] = {}
        for dirpath, dirnames, filenames in os.walk(str(root)):
            dirnames[:] = [
                d for d in dirnames
                if d.upper() not in _SKIP
                and not d.startswith('$')
                and not d.startswith('.')
                and not _GARBAGE_RE.match(d)
            ]
            # Ordre alphabétique STABLE (os.walk ne le garantit pas) : pour les fichiers
            # sans marqueur S/E, un tri "01, 02, 03…" donne un ordre d'épisodes sensé.
            for fname in sorted(filenames):
                fp = Path(dirpath) / fname
                if fp.suffix.lower() not in VIDEO_EXTENSIONS:
                    continue

                parts = fp.relative_to(root).parts  # (ShowFolder, [Season], filename)
                show_folder = parts[0] if len(parts) >= 2 else ""
                if not show_folder:
                    continue
                # Skip system/garbage show folders
                if (show_folder.startswith('$') or show_folder.startswith('.')
                        or show_folder.upper() in _SKIP
                        or _GARBAGE_RE.match(show_folder)):
                    continue
                # Garde-fous anti « fausses séries » (incident films1, 22 sept) :
                #  - un fichier sous une racine films n'est jamais un épisode ;
                #  - un dossier de série qui n'est QU'UNE année (« 2014 ») n'est
                #    ignoré que s'il ne contient AUCUN marqueur d'épisode (que des
                #    « Titre (AAAA).mkv » = rangement de films). Une vraie série au
                #    titre-année (« 1883 », « 1923 ») est indexée en entier.
                if _under_film_root(str(fp), film_roots):
                    self.skipped_files += 1
                    continue
                if _YEAR_FOLDER_RE.match(show_folder):
                    ok = year_folder_ok.get(show_folder)
                    if ok is None:
                        ok = year_folder_ok[show_folder] = _year_folder_is_series(root / show_folder)
                        if not ok:
                            print(f"[SeriesScanner] {share_path}\\{show_folder} : dossier-annee "
                                  f"sans marqueur d'episode (films ?) : ignore.")
                    if not ok:
                        self.skipped_files += 1
                        continue

                season_number = 1
                # Try to get season from intermediate folder names
                for part in parts[1:-1]:
                    s = _parse_season(part)
                    if s is not None:
                        season_number = s
                        break

                # Try from filename itself
                sn, ep_num, confident = _parse_episode(fp.stem)
                if season_number == 1 and sn != 1:
                    season_number = sn

                show_key = f"{source_name}::{show_folder}"

                # Anti-collision (voir commentaire plus haut) : seuls les numéros DEVINÉS
                # (confident=False) sont décalés en cas de conflit — un numéro trouvé avec
                # certitude n'est jamais modifié (les vrais doublons fusionnent comme avant).
                season_key = (show_key, season_number)
                used = used_ep.setdefault(season_key, set())
                if not confident:
                    while ep_num in used:
                        ep_num += 1
                used.add(ep_num)

                # Année du NOM DE DOSSIER (« Little House On the Prairie (2026) ») captée
                # AVANT _clean_title qui supprime les parenthèses — sinon un remake est
                # matché au show d'origine (« La Petite Maison 2025 » → fiche de 1974).
                _ym = re.search(r"\((\d{4})\)|\b(19\d{2}|20\d{2})\b", show_folder)
                year_guess = int(_ym.group(1) or _ym.group(2)) if _ym else 0
                info = {
                    "file_path":      str(fp),
                    "show_key":       show_key,
                    "source_name":    source_name,
                    "smb_share":      share_path,
                    "smb_path":       str(fp.relative_to(root)),
                    "filename":       fp.name,
                    "show_folder":    show_folder,
                    "show_name":      _clean_title(show_folder),
                    "year_guess":     year_guess,
                    "season_number":  season_number,
                    "episode_number": ep_num,
                    "title":          "",   # will be enriched via TMDB
                }
                episodes.append(info)
                if progress_cb:
                    progress_cb(info)

        return episodes


def index_series_group(cache, tmdb, show_key, eps, force=False):
    """Indexe les épisodes et enrichit la fiche commune à tous les modes de scan."""
    for ep in eps:
        cache.store_scanned_episode(ep, force)
    existing = cache.get_tv_show(show_key)
    if not force and existing and existing.get("tmdb_id"):
        data = dict(existing)
    else:
        previous = cache.previous_show_for_transfer(show_key, eps)
        if previous and existing and existing.get("tmdb_id") not in (None, 0, previous["tmdb_id"]):
            previous = None
        data = previous or tmdb.fetch_full_tv_show(eps[0]["show_name"], year=eps[0].get("year_guess") or None)
        if not data:
            # Dossier au nom de release (« Nouvelle.Ecole.S02.MULTI.VFF… ») : matcher
            # v2, appliqué seulement s'il est SÛR (app/core/matcher.py).
            try:
                from app.core.matcher import auto_match_show, load_rejects
                data = auto_match_show(tmdb, show_key,
                                       rejects=load_rejects(cache._conn(), "series", show_key))
            except Exception as _me:
                print(f"[scan] matcher v2 series : {_me}")
                data = None
        # Rien sur TMDB : une fiche déjà illustrée (compilation posée à la main)
        # n'est pas remplacée par une fiche vide.
        if not data and existing and existing.get("poster_path"):
            data = dict(existing)
        data = data or {
            "name": eps[0]["show_name"], "tmdb_id": 0, "poster_path": "",
            "backdrop_path": "", "overview": "", "vote_average": 0.0, "genres": [],
            "first_air_date": "", "number_of_seasons": 0}
        data["show_key"] = show_key
        data["source_name"] = eps[0]["source_name"]
        data["show_name"] = eps[0]["show_name"]
        cache.save_tv_show(data)
    tid = data.get("tmdb_id", 0)
    if tid:
        for sn in sorted({e["season_number"] for e in eps}):
            try:
                for te in tmdb.get_tv_season(tid, sn):
                    local = next((e for e in eps if e["season_number"] == sn
                                  and e["episode_number"] == te["episode_number"]), None)
                    if local:
                        cache.update_episode_tmdb(local["file_path"], te["title"],
                            te["overview"], te["still_path"], te["air_date"],
                            te["runtime"], te["vote_average"])
            except Exception:
                pass
    return data
