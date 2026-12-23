"""Archive les seules anciennes copies de DB inventoriees le 15 octobre 2026.

Simulation par defaut. Douze chemins exacts autorises ; les DB vivantes ne sont
jamais admissibles. Les sources sont verrouillees exclusivement pendant toute
la copie, la verification CRC/SHA du ZIP et leur retrait sur les memes handles.
"""
from __future__ import annotations

import argparse
import contextlib
import ctypes
from ctypes import wintypes
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import time
import uuid
import zipfile

from cinevault_cleanup import (SafetyError, ZIP_MANIFEST, Progress, contained,
                               file_hash, maintenance_lock, no_link_ancestors,
                               tracked, validate_archive_root, validate_project,
                               verify_zip, write_json)
from cinevault_hls_cleanup import _windows_exclusive, identity, no_links, regular

ROOT = Path(__file__).resolve().parents[1]
PLAN = ROOT / "logs/old_db_archive_allowlist_20261015.json"
ARCHIVES = Path(r"D:\CineVault\Archives projet\Anciennes bases")
ALLOWED = {
    "cache/_sauvegarde_reanalyse_20260920_205914": ("movies.db", "music.db", "users.db"),
    "cache/_sauvegarde_reanalyse_20260923_084544": ("movies.db", "music.db", "users.db", "users.db-shm", "users.db-wal"),
    "cache/_sauvegarde_reanalyse_20260927_001635": ("segments.db", "segments.db-shm", "segments.db-wal"),
    "cache/movies.db.bak-115to135": None,
}


def expected_files() -> set[str]:
    return {f"{source}/{name}" if names else source
            for source, names in ALLOWED.items() for name in (names or (None,))}


def prepare(root: Path, plan: dict) -> dict:
    root = validate_project(root)
    if Path(plan.get("project", "")).resolve() != root.resolve():
        raise SafetyError("Le plan des anciennes bases appartient a un autre projet.")
    groups = plan.get("candidates", [])
    if {group.get("path") for group in groups} != set(ALLOWED) or len(groups) != len(ALLOWED):
        raise SafetyError("La liste des quatre anciennes copies est differente.")
    entries = [entry for group in groups for entry in group.get("files", [])]
    if {entry.get("path") for entry in entries} != expected_files() or len(entries) != len(expected_files()):
        raise SafetyError("Seuls les douze fichiers exacts du plan sont autorises.")
    snapshots = []
    for source, names in ALLOWED.items():
        path = contained(root / source, root)
        if tracked(root, source):
            raise SafetyError(f"Ancienne copie suivie par Git : {source}")
        if names and {p.name for p in path.iterdir()} != set(names):
            raise SafetyError(f"Contenu de l'ancienne copie modifie : {source}")
    for entry in entries:
        path = contained(root / entry["path"], root)
        no_links(path)
        info = path.lstat()
        if not regular(info) or any(getattr(info, attr) != entry[key] for attr, key in
                                   (("st_size", "bytes"), ("st_mtime_ns", "mtime_ns"), ("st_ino", "inode"))):
            raise SafetyError(f"Ancien fichier modifie depuis l'inventaire : {entry['path']}")
        if time.time() - info.st_mtime < 7 * 86400:
            raise SafetyError(f"Ancien fichier devenu recent : {entry['path']}")
        snapshots.append({"path": entry["path"], **identity(info)})
    if sum(entry["bytes"] for entry in snapshots) != plan.get("total_bytes"):
        raise SafetyError("Taille totale du plan differente.")
    return {"root": str(root), "files": sorted(snapshots, key=lambda row: row["path"]),
            "bytes": sum(row["bytes"] for row in snapshots)}


def archive(root: Path, plan: dict, destination_root: Path, *, apply: bool = False) -> dict:
    state = prepare(root, plan)
    root = Path(state["root"])
    destination_root = validate_archive_root(root, destination_root)
    result = {"ok": True, "dry_run": not apply, "source_bytes": state["bytes"],
              "files": len(state["files"]), "archive_root": str(destination_root),
              "removed_bytes": 0, "removed": [], "kept": []}
    if not apply:
        return result
    no_link_ancestors(destination_root)
    destination_root.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(destination_root).free < state["bytes"] + 16 * 1024 ** 2:
        raise SafetyError("Q: manque d'espace pour une copie complete avant retrait.")
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    destination = destination_root / f"anciennes-bases-{stamp}-{uuid.uuid4().hex[:8]}.zip"
    temporary = destination.with_suffix(".zip.partial")
    if destination.exists() or temporary.exists():
        raise SafetyError("Archive deja existante.")
    with maintenance_lock(root), contextlib.ExitStack() as locks:
        held = []
        # Tous les handles sont acquis AVANT la copie. Une seule DB ouverte ou
        # remplacee annule l'operation avant tout effacement.
        for entry in state["files"]:
            path = contained(root / entry["path"], root)
            kernel, handle, descriptor = locks.enter_context(_windows_exclusive(path, read=True))
            info = os.fstat(descriptor)
            if not regular(info) or identity(info) != {key: entry[key] for key in identity(info)}:
                raise SafetyError(f"Fichier change avant verrouillage : {entry['path']}")
            held.append((entry, kernel, handle, descriptor))
        progress, copied = Progress("Compression des anciennes bases"), 0
        manifest = []
        with zipfile.ZipFile(temporary, "x", compression=zipfile.ZIP_DEFLATED,
                             compresslevel=6, allowZip64=True) as output:
            for count, (entry, kernel, handle, descriptor) in enumerate(held, 1):
                digest = hashlib.sha256()
                when = time.localtime(entry["mtime_ns"] / 1e9)[:6]
                info = zipfile.ZipInfo(entry["path"], date_time=when)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = (stat.S_IFREG | 0o600) << 16
                os.lseek(descriptor, 0, os.SEEK_SET)
                with output.open(info, "w", force_zip64=True) as target:
                    while chunk := os.read(descriptor, 1024 ** 2):
                        digest.update(chunk)
                        target.write(chunk)
                        copied += len(chunk)
                        progress.update(count, copied)
                manifest.append({"path": entry["path"], "bytes": entry["bytes"], "sha256": digest.hexdigest()})
            output.writestr(ZIP_MANIFEST, json.dumps({"projectRoot": str(root),
                            "sources": list(ALLOWED), "files": manifest,
                            "original_identity": state["files"], "retention": "Aucune purge automatique"},
                            ensure_ascii=False, indent=2))
        verify_zip(temporary, manifest)
        with temporary.open("rb+") as stream:
            os.fsync(stream.fileno())
        os.replace(temporary, destination)
        result.update({"zip": str(destination), "zip_bytes": destination.stat().st_size,
                       "sha256": file_hash(destination, "Empreinte du ZIP"), "verified": True,
                       "manifest": manifest})
        receipt = destination.with_suffix(".zip.receipt.json")
        write_json(receipt, result)
        # Les handles n'ont jamais ete fermes : aucune autre application n'a pu
        # rouvrir ou modifier ces copies entre lecture, verification et retrait.
        for entry, kernel, handle, descriptor in held:
            path = contained(root / entry["path"], root)
            no_links(path)
            if identity(os.fstat(descriptor)) != {key: entry[key] for key in identity(os.fstat(descriptor))}:
                raise SafetyError(f"Identite finale differente : {entry['path']}")
        for entry, kernel, handle, descriptor in held:
            delete = wintypes.BOOL(True)
            if kernel.SetFileInformationByHandle(handle, 4, ctypes.byref(delete), ctypes.sizeof(delete)):
                result["removed"].append(entry["path"])
                result["removed_bytes"] += entry["bytes"]
            else:
                result["kept"].append({"path": entry["path"], "reason": str(ctypes.WinError(ctypes.get_last_error()))})
        # Le recu est ecrit avant de liberer les handles et leurs suppressions.
        result["ok"] = not result["kept"]
        write_json(receipt, result)
    # Retire seulement les trois dossiers devenus vides ; jamais de rmtree.
    for relative, names in ALLOWED.items():
        if names:
            path = contained(root / relative, root)
            try:
                path.rmdir()
            except OSError:
                pass
    for relative in result["removed"]:
        if (root / relative).exists():
            raise SafetyError(f"Retrait non confirme : {relative}")
    result["source_removed"] = not result["kept"]
    write_json(receipt, result)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    try:
        result = archive(ROOT, json.loads(PLAN.read_text(encoding="utf-8")), ARCHIVES, apply=args.apply)
    except (OSError, SafetyError, ValueError, zipfile.BadZipFile) as error:
        result = {"ok": False, "error": str(error), "dry_run": not args.apply}
    if args.apply:
        write_json(ROOT / "logs/old_db_archive_applied_20261015.json", result)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    sys.exit(0 if result["ok"] else 1)
