"""Chemin partage du cache HLS ; aucune creation implicite ni repli de disque.

Sans app/data/video_cache.json, l'ancien cache du projet reste valide. Une config
presente active uniquement son dossier externe dedie. Les outils de suppression
exigent son marqueur de proprietaire et refusent liens, jonctions ou volume absent.
"""
from __future__ import annotations

import ctypes
from ctypes import wintypes
import json
import os
from pathlib import Path, PureWindowsPath
import re
import stat
import uuid

CONFIG_RELATIVE = Path("app/data/video_cache.json")
MARKER_NAME = ".cinevault-cache.json"
CONFIG_KEYS = {"version", "root", "owner", "hls_subfolder"}
MARKER_KEYS = {"version", "owner", "role"}


class VideoCacheError(RuntimeError):
    pass


def _no_links_existing(path: Path) -> None:
    """Controle meme un lien pendant ; n'impose pas de creer la cible absente."""
    for item in (*reversed(path.parents), path):
        try:
            info = item.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & 0x400:
            raise VideoCacheError(f"Lien ou jonction refuse pour le cache video : {item}")
        if item != path and not stat.S_ISDIR(info.st_mode):
            raise VideoCacheError(f"Ancetre du cache non-dossier : {item}")


def _project(root: Path) -> Path:
    root = Path(os.path.abspath(root))
    _no_links_existing(root)
    server = root / "server.py"
    _no_links_existing(server)
    if not root.is_dir() or not server.is_file():
        raise VideoCacheError("Racine du projet invalide pour le cache video.")
    return root


def _json_object(path: Path) -> dict:
    _no_links_existing(path)
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_size > 4096:
        raise VideoCacheError(f"Fichier de configuration cache invalide : {path}")
    try:
        value = json.loads(path.read_text(encoding="utf-8-sig"), object_pairs_hook=_unique_object)
    except (ValueError, OSError) as error:
        raise VideoCacheError(f"Configuration cache illisible : {path}") from error
    if not isinstance(value, dict):
        raise VideoCacheError(f"Objet JSON attendu : {path}")
    return value


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Cle JSON dupliquee")
        result[key] = value
    return result


def _configuration(root: Path) -> dict | None:
    path = root / CONFIG_RELATIVE
    if not os.path.lexists(path):
        _no_links_existing(path)
        return None
    value = _json_object(path)
    if set(value) != CONFIG_KEYS or type(value["version"]) is not int or value["version"] != 1:
        raise VideoCacheError("Schema de configuration du cache video invalide.")
    owner = value["owner"]
    try:
        valid_owner = isinstance(owner, str) and str(uuid.UUID(owner)) == owner
    except (ValueError, AttributeError):
        valid_owner = False
    if not valid_owner or value["hls_subfolder"] != "hls":
        raise VideoCacheError("Proprietaire ou sous-dossier HLS invalide.")
    raw = value["root"]
    if not isinstance(raw, str) or not re.match(r"^[A-Za-z]:[\\/]", raw) or raw.startswith("\\\\"):
        raise VideoCacheError("Le cache externe exige un chemin absolu sur un disque local.")
    components = re.split(r"[\\/]", raw[3:])
    if not components or any(not part or part in {".", ".."} or part.rstrip(" .") != part
                             or any(char in part for char in '<>:"|?*\x00') for part in components):
        raise VideoCacheError("Chemin de cache externe ambigu ou trop large.")
    target = PureWindowsPath(raw)
    if target.name.casefold() != "cache video cinevault" or len(target.parts) < 2:
        raise VideoCacheError("La racine doit etre un dossier dedie nomme cache video cinevault.")
    project = PureWindowsPath(str(root))
    if target.is_relative_to(project) or project.is_relative_to(target):
        raise VideoCacheError("Le cache externe ne peut pas contenir le projet ni etre dans le projet.")
    return value


def configured_hls_dir(root: Path) -> Path:
    """Lit seulement la configuration ; aucune sonde ou creation sur le disque cible."""
    root = _project(root)
    config = _configuration(root)
    return root / "cache" / "hls" if config is None else Path(config["root"]) / "hls"


def _fixed_ntfs_volume(target: Path) -> None:
    if os.name != "nt":
        raise VideoCacheError("Le cache externe configure exige un volume Windows fixe NTFS.")
    drive = target.anchor
    if not drive or not Path(drive).is_dir():
        raise VideoCacheError(f"Disque du cache video indisponible : {drive}")
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.GetDriveTypeW.argtypes = [wintypes.LPCWSTR]
    kernel.GetDriveTypeW.restype = wintypes.UINT
    if kernel.GetDriveTypeW(drive) != 3:
        raise VideoCacheError("Le cache video doit rester sur un disque local fixe.")
    kernel.GetVolumeInformationW.argtypes = [wintypes.LPCWSTR, wintypes.LPWSTR, wintypes.DWORD,
                                           wintypes.LPDWORD, wintypes.LPDWORD, wintypes.LPDWORD,
                                           wintypes.LPWSTR, wintypes.DWORD]
    kernel.GetVolumeInformationW.restype = wintypes.BOOL
    filesystem = ctypes.create_unicode_buffer(64)
    if not kernel.GetVolumeInformationW(drive, None, 0, None, None, None, filesystem, len(filesystem)):
        raise VideoCacheError("Impossible de verifier le volume du cache video.")
    if filesystem.value.casefold() != "ntfs":
        raise VideoCacheError("Le cache video exige un volume NTFS.")


def _check_marker(target: Path, config: dict) -> None:
    marker = target / MARKER_NAME
    if not os.path.lexists(marker):
        raise VideoCacheError("Cache externe sans marqueur proprietaire ; aucun nettoyage autorise.")
    value = _json_object(marker)
    if (set(value) != MARKER_KEYS or type(value["version"]) is not int or value["version"] != 1
            or value["owner"] != config["owner"] or value["role"] != "hls"):
        raise VideoCacheError("Marqueur proprietaire du cache externe different ou invalide.")


def _validated(root: Path, config: dict | None) -> Path:
    target = root / "cache" / "hls" if config is None else Path(config["root"]) / "hls"
    if config is not None:
        _fixed_ntfs_volume(target)
    _no_links_existing(target)
    if os.path.lexists(target):
        if not target.is_dir():
            raise VideoCacheError("La cible HLS n'est pas un dossier.")
        if config is not None:
            _check_marker(target, config)
    return target


def validated_hls_dir(root: Path) -> Path:
    """Validation sans creation. Cible absente = vide seulement si disque disponible.

    Une cible externe deja existante exige toujours le bon marqueur. Une config
    invalide, un disque absent ou un marqueur manquant ne declenchent aucun repli.
    """
    root = _project(root)
    return _validated(root, _configuration(root))


def validated_legacy_hls_dir(root: Path) -> Path:
    """Ancien dossier exact, pour finir la migration/nettoyer ses residus seulement."""
    return _validated(_project(root), None)


def ensure_hls_dir(root: Path) -> Path:
    """Creation explicite pour le serveur/migrateur ; n'adopte jamais un dossier rempli."""
    root = _project(root)
    config = _configuration(root)
    if config is None:
        target = _validated(root, None)
        target.mkdir(parents=True, exist_ok=True)
        return _validated(root, None)
    target = Path(config["root"]) / "hls"
    _fixed_ntfs_volume(target)
    _no_links_existing(target)
    target.mkdir(parents=True, exist_ok=True)
    _no_links_existing(target)
    marker = target / MARKER_NAME
    if not os.path.lexists(marker):
        if any(target.iterdir()):
            # Une instance concurrente a pu publier le marqueur entre les deux
            # lectures. Son contenu complet doit alors etre verifie normalement.
            if not os.path.lexists(marker):
                raise VideoCacheError("Refus d'adopter un dossier HLS non vide sans marqueur proprietaire.")
            _check_marker(target, config)
        else:
            value = {"version": 1, "owner": config["owner"], "role": "hls"}
            # Publication atomique et SANS remplacement. Le temporaire reside
            # dans le parent pour que deux createurs voient toujours hls vide.
            temporary = target.parent / f".cinevault-cache-{uuid.uuid4().hex}.tmp"
            with temporary.open("x", encoding="utf-8") as stream:
                stream.write(json.dumps(value, ensure_ascii=False, indent=2) + "\n")
                stream.flush()
                os.fsync(stream.fileno())
            temp_identity = temporary.lstat()
            try:
                try:
                    os.link(temporary, marker)
                except FileExistsError:
                    pass  # Une autre instance a gagne ; jamais d'ecrasement.
            finally:
                _no_links_existing(temporary)
                if temporary.lstat().st_ino == temp_identity.st_ino:
                    temporary.unlink()
    return _validated(root, config)
