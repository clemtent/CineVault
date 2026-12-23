"""Classe les fichiers du disque Série 2 d'après leur nom et leurs dossiers."""
import os
import re
from pathlib import Path
from typing import NamedTuple


ROOT = "F:\\"
_FULL = re.compile(r"(?<![a-z0-9])(?:s(?:aison|eason)?[ ._-]*(\d{1,2})[ ._-]*"
                   r"[eé](?:p(?:isode)?)?[ ._-]*(\d{1,3})|(\d{1,2})x(\d{1,3}))(?!\d)", re.I)
_EP = re.compile(r"(?<![a-z0-9])[eé](?:p(?:isode)?)?[ ._-]*(\d{1,3})(?![a-z0-9])", re.I)
_SEASON = re.compile(r"(?<!\w)(?:saison|season|s)[ ._-]*(\d{1,2})(?![a-z0-9])", re.I)
_NUMBER = re.compile(r"^(\d{1,3})(?:[ ._-]|$)|[ ._-](\d{1,3})$")
_YEAR = re.compile(r"(?:^|\s)[(\[]?((?:19|20)\d{2})[)\]]?$")
_GENERIC = re.compile(r"(?:films?|movies?|s[eé]ries?|tv(?: shows?)?|shows|downloads?|(?:dvd|disc|disque)\s*\d+|"
                      r"t[eé]l[eé]chargements?|incoming|vrac|complete|int[eé]grale|(?:19|20)\d\d)", re.I)
_SKIP = {"system volume information", "recycler", "found.000", "#recycle",
         "extras", "bonus", "samples", "sample", "trailers", "featurettes"}
VIDEO_EXTENSIONS = {".mkv", ".mp4", ".avi", ".mov", ".wmv", ".m4v", ".flv", ".ts", ".m2ts", ".iso", ".mpg", ".mpeg"}

if os.name == "nt":
    import ctypes
    from ctypes import wintypes
    _kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    _open = _kernel.CreateFileW
    _open.argtypes = (wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, wintypes.LPVOID,
                      wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE)
    _open.restype = wintypes.HANDLE
    _kernel.CloseHandle.argtypes = (wintypes.HANDLE,)


def available_for_scan(fp):
    if os.name != "nt":
        return True
    # Ouvrir en lecture (aucun octet lu) avec FILE_SHARE_READ | FILE_SHARE_DELETE.
    # Un handle sans droit de lecture contournerait la vérification de partage.
    handle = _open(str(fp), 0x80000000, 1 | 4, None, 3, 0, None)
    if handle == ctypes.c_void_p(-1).value:
        return False
    _kernel.CloseHandle(handle)
    return True


def is_mixed_root(path):
    return os.path.normcase(os.path.normpath(path)) == os.path.normcase(os.path.normpath(ROOT))


def is_mixed_file(path):
    return os.path.normcase(os.path.abspath(path)).startswith(
        os.path.normcase(os.path.abspath(ROOT)).rstrip(os.sep) + os.sep)


def file_kind(path):
    return classify(Path(path).relative_to(ROOT))[0]


class Episode(NamedTuple):
    title: str
    year: int
    season: int
    number: int


def _name(raw):
    return re.sub(r"\s+", " ", re.sub(r"[._]+", " ", raw)).strip(" \t-–—[]")


def classify(relative):
    """Renvoie ('episode', identité), ('movie', None) ou ('skip', None)."""
    parts = Path(relative).parts
    stem = Path(parts[-1]).stem
    parents = [_name(p) for p in reversed(parts[:-1])]
    if (any(p.casefold() in _SKIP or p.startswith(("$", ".")) for p in parts[:-1])
            or re.search(r"(?:^|[._ -])(?:sample|trailer)$", stem, re.I)):
        return "skip", None
    label = _name(stem)
    season_index = next((i for i, p in enumerate(parents) if _SEASON.search(p)), None)
    season = _SEASON.search(parents[season_index]) if season_index is not None else None
    full = _FULL.search(label)
    prefix = ""
    if full:
        sn, number = int(full[1] or full[3]), int(full[2] or full[4])
        prefix = label[:full.start()]
    else:
        pack = next(((p, m) for p in parents if (m := _FULL.search(p))), None)
        marker = _EP.search(label)
        if marker:
            sn, number = int(season[1]) if season else 1, int(marker[1])
            prefix = label[:marker.start()]
        elif pack:
            p, m = pack
            sn, number = int(m[1] or m[3]), int(m[2] or m[4])
            prefix = p[:m.start()]
        elif season:
            numbered = _NUMBER.search(label)
            if not numbered:
                return "skip", None  # saison connue, numéro indéterminé
            sn, number = int(season[1]), int(numbered[1] or numbered[2])
        else:
            # Anciennes séries rangées par nom : « Série/Série - 03 » ou
            # « Série/03 - Pilote ». Un simple « Taxi 2 » reste un film.
            numbered = re.fullmatch(r"(?:(.+?)\s+-\s+(\d{2,3})|(\d{2,3})\s+-\s+.+)", label)
            if not (numbered and parents and not _GENERIC.fullmatch(parents[0])
                    and (not numbered[1] or numbered[1].casefold() == parents[0].casefold())):
                return "movie", None
            sn, number = 1, int(numbered[2] or numbered[3])
    names = [prefix, *parents]
    if season:
        # Dans « Orbit/Saison 2/Pilote.S02E01 », le titre du fichier peut être
        # celui de l'épisode. Le dossier de série est alors la meilleure source.
        names = [parents[season_index][:season.start()], *parents[season_index+1:], *names]
    for name in names:
        name = _name(re.split(r"(?<!\w)(?:saison|season|s)[ ._-]*\d{1,2}\b", name, flags=re.I)[0])
        marker = _FULL.search(name)
        if marker:
            name = _name(name[:marker.start()])
        numeric_show = name.isdigit() and (name == _name(prefix) or
                       (season and name in parents[season_index+1:season_index+2]))
        if name and (not _GENERIC.fullmatch(name) or numeric_show):
            year = _YEAR.search(name)
            if year and year.start() > 0:
                return "episode", Episode(_name(name[:year.start()]), int(year[1]), sn, number)
            return "episode", Episode(name, 0, sn, number)
    return "skip", None  # S02E01 seul à la racine ne donne aucun nom de série


def movie_stem(relative):
    path = Path(relative)
    if re.fullmatch(r"(?:video|film|movie|(?:cd|disc|disque)[ ._-]*\d+|[0-9a-f]{16,})", path.stem, re.I):
        for parent in path.parents:
            if parent.name and not _GENERIC.fullmatch(_name(parent.name)):
                return parent.name
    return path.stem


def videos(root, excluded=None):
    """Un inventaire en lecture seule. Une exclusion de dossier évite de le parcourir."""
    root = Path(root)
    for folder, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if not d.startswith(("$", ".")) and d.casefold() not in _SKIP
                         and not (excluded and excluded(d)))
        for name in sorted(files):
            fp = Path(folder) / name
            if fp.suffix.lower() in VIDEO_EXTENSIONS and not (excluded and excluded(name)):
                kind, episode = classify(fp.relative_to(root))
                if kind != "skip" and available_for_scan(fp):
                    yield fp, kind, episode
