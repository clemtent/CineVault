"""Nettoyage prudent du seul cache HLS, simulation par defaut.

Un segment .ts non relu depuis six heures est recreable par /api/hls/seg.
Un .part orphelin de meme cle MD5 suit ce delai. Les fichiers recents, ouverts,
remplaces, liens, fichiers inconnus et autres caches restent
intacts. Le plafond de 8 Gio est souple : il ne sacrifie jamais les six dernieres
heures de lecture. Aucun serveur n'est importe, redemarre ou interrompu.
"""
from __future__ import annotations

import argparse
import contextlib
import ctypes
from ctypes import wintypes
import json
import os
from pathlib import Path
import re
import stat
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
from app.core.video_cache import VideoCacheError, validated_hls_dir, validated_legacy_hls_dir

MIN_IDLE_SECONDS = 6 * 3600
MAX_BYTES = 8 * 1024 ** 3
SEGMENT_RE = re.compile(r"^[a-f0-9]{32}\.(?:ts|part)$")


class SafetyError(RuntimeError):
    pass


def no_links(path: Path) -> None:
    for item in (path, *path.parents):
        info = item.lstat()
        if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & 0x400:
            raise SafetyError(f"Lien ou jonction refuse : {item}")


def cache_root(root: Path, *, legacy: bool = False) -> Path:
    try:
        return (validated_legacy_hls_dir if legacy else validated_hls_dir)(root)
    except (OSError, VideoCacheError) as error:
        raise SafetyError(str(error)) from error


def identity(info) -> dict:
    return {"bytes": info.st_size, "mtime_ns": info.st_mtime_ns,
            "device": info.st_dev, "inode": info.st_ino}


def regular(info) -> bool:
    return stat.S_ISREG(info.st_mode) and not getattr(info, "st_file_attributes", 0) & 0x400


def build_plan(root: Path = ROOT, *, now: float | None = None,
               max_bytes: int = MAX_BYTES, excluded_paths=(), _legacy: bool = False) -> dict:
    now = time.time() if now is None else now
    target = cache_root(root, legacy=_legacy)
    excluded = {os.path.normcase(os.path.abspath(p)) for p in excluded_paths}
    candidates, kept = [], []
    total = 0
    if target.exists():
        for path in sorted(target.iterdir()):
            # Les cles du serveur sont exclusivement des MD5 minuscules ; aucun
            # glob recursif, autre type de fichier ou sous-dossier n'est accepte.
            if not SEGMENT_RE.fullmatch(path.name):
                continue
            info = path.lstat()
            if not regular(info):
                kept.append({"name": path.name, "reason": "Lien ou fichier special"})
                continue
            total += info.st_size
            entry = {"name": path.name, **identity(info)}
            if os.path.normcase(os.path.abspath(path)) in excluded:
                kept.append({**entry, "reason": "Generation en cours"})
            elif now - info.st_mtime < MIN_IDLE_SECONDS:
                kept.append({**entry, "reason": "Lu ou genere depuis moins de six heures"})
            else:
                candidates.append(entry)
    candidates.sort(key=lambda row: (row["mtime_ns"], row["name"]))
    removable = sum(row["bytes"] for row in candidates)
    return {"ok": True, "dry_run": True, "target": str(target), "at": now,
            "idle_seconds": MIN_IDLE_SECONDS, "max_bytes": int(max_bytes),
            "files": len(candidates) + sum("bytes" in row for row in kept),
            "bytes": total, "candidate_bytes": removable,
            "remaining_bytes": total - removable,
            "budget_exceeded_protected": total - removable > max_bytes,
            "candidates": candidates, "kept": kept}


@contextlib.contextmanager
def _windows_exclusive(path: Path, *, read: bool = False):
    """Handle sans aucun partage ; un fichier en lecture/ecriture reste protege.

    L'effacement est programme SUR ce handle avant sa fermeture : aucun intervalle
    entre la verification du fichier et DeleteFile sur un chemin remplaçable.
    """
    if os.name != "nt":
        raise SafetyError("Effacement refuse hors Windows : protection exclusive indisponible.")
    import msvcrt
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                                  wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    kernel.CreateFileW.restype = wintypes.HANDLE
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel.CloseHandle.restype = wintypes.BOOL
    kernel.GetFinalPathNameByHandleW.argtypes = [wintypes.HANDLE, wintypes.LPWSTR,
                                               wintypes.DWORD, wintypes.DWORD]
    kernel.GetFinalPathNameByHandleW.restype = wintypes.DWORD
    kernel.SetFileInformationByHandle.argtypes = [wintypes.HANDLE, ctypes.c_int,
                                                 wintypes.LPVOID, wintypes.DWORD]
    kernel.SetFileInformationByHandle.restype = wintypes.BOOL
    # DELETE | FILE_READ_ATTRIBUTES ; OPEN_EXISTING | OPEN_REPARSE_POINT.
    access = 0x10000 | 0x80 | (0x80000000 if read else 0)
    handle = kernel.CreateFileW(str(path), access, 0, None, 3, 0x00200000, None)
    if handle == wintypes.HANDLE(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    descriptor = None
    try:
        buffer = ctypes.create_unicode_buffer(32768)
        size = kernel.GetFinalPathNameByHandleW(handle, buffer, len(buffer), 0)
        if not size or size >= len(buffer):
            raise SafetyError("Chemin reel du handle impossible a verifier.")
        final = buffer.value
        if final.startswith("\\\\?\\UNC\\"):
            final = "\\\\" + final[8:]
        elif final.startswith("\\\\?\\"):
            final = final[4:]
        # resolve normalise aussi un alias DOS 8.3 legitime (UTILIS~1).
        if os.path.normcase(os.path.abspath(final)) != os.path.normcase(str(path.resolve(strict=True))):
            raise SafetyError("Le handle pointe hors du chemin exact autorise.")
        descriptor = msvcrt.open_osfhandle(handle, os.O_RDONLY)
        # Le descripteur devient proprietaire du handle ; fstat porte sur le
        # fichier effectivement verrouille, avec le meme identifiant que lstat.
        yield kernel, handle, descriptor
    finally:
        if descriptor is not None:
            os.close(descriptor)
        else:
            kernel.CloseHandle(handle)


def delete_candidate(root: Path, entry: dict, *, now: float | None = None, _legacy: bool = False) -> int:
    now = time.time() if now is None else now
    target = cache_root(root, legacy=_legacy)
    name = entry.get("name", "")
    if not isinstance(name, str) or not SEGMENT_RE.fullmatch(name):
        raise SafetyError("Nom de segment non autorise.")
    path = target / name
    no_links(path)
    with _windows_exclusive(path) as (kernel, handle, descriptor):
        current = os.fstat(descriptor)
        if not regular(current) or identity(current) != {key: entry[key] for key in identity(current)}:
            raise SafetyError("Segment modifie ou remplace depuis l'analyse.")
        if now - current.st_mtime < MIN_IDLE_SECONDS:
            raise SafetyError("Segment devenu recent depuis l'analyse.")
        # On revalide les ancetres pendant que le fichier est verrouille.
        if cache_root(root, legacy=_legacy) != target:
            raise SafetyError("Cible modifiee pendant le nettoyage.")
        no_links(path)
        delete = wintypes.BOOL(True)
        if not kernel.SetFileInformationByHandle(handle, 4, ctypes.byref(delete), ctypes.sizeof(delete)):
            raise ctypes.WinError(ctypes.get_last_error())
        return current.st_size


def cleanup(root: Path = ROOT, *, apply: bool = False, now: float | None = None,
            max_bytes: int = MAX_BYTES, excluded_paths=(), _legacy: bool = False) -> dict:
    root = Path(os.path.abspath(root))
    plan = build_plan(root, now=now, max_bytes=max_bytes, excluded_paths=excluded_paths, _legacy=_legacy)
    result = {**plan, "dry_run": not apply, "deleted": 0, "freed_bytes": 0,
              "skipped": [], "errors": []}
    if apply:
        for entry in plan["candidates"]:
            try:
                result["freed_bytes"] += delete_candidate(root, entry, now=now, _legacy=_legacy)
                result["deleted"] += 1
            except (OSError, SafetyError) as error:
                # Partage Windows, disparition, retouche ou remplacement : on
                # conserve ce segment et poursuit uniquement les autres candidats.
                result["skipped"].append({"name": entry["name"], "reason": str(error)})
        after = build_plan(root, now=now, max_bytes=max_bytes, excluded_paths=excluded_paths, _legacy=_legacy)
        result["remaining_bytes"] = after["bytes"]
        result["budget_exceeded_protected"] = after["bytes"] > max_bytes
    result["mb"] = round(plan["bytes"] / 1048576, 1)
    result["freed_mb"] = round((result["freed_bytes"] if apply else plan["candidate_bytes"]) / 1048576, 1)
    return result


def cleanup_legacy(root: Path = ROOT, *, apply: bool = False, now: float | None = None,
                   max_bytes: int = MAX_BYTES, excluded_paths=()) -> dict:
    """Residus de l'ancien emplacement exact, apres migration externe reussie.

    Cette API explicite n'est jamais un repli pour la generation ou le cache
    principal. Elle ne suit aucune cible fournie dans la configuration externe.
    """
    return cleanup(root, apply=apply, now=now, max_bytes=max_bytes,
                   excluded_paths=excluded_paths, _legacy=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Retirer les seuls segments inactifs verifies")
    args = parser.parse_args()
    try:
        report = cleanup(apply=args.apply)
    except (OSError, SafetyError) as error:
        report = {"ok": False, "error": str(error), "dry_run": not args.apply}
    print(json.dumps(report, ensure_ascii=False, indent=2))
    sys.exit(0 if report["ok"] else 1)
