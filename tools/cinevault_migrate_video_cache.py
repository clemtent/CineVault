"""Migration verifiee du cache HLS local vers son emplacement configure.

Simulation par defaut. Seuls les segments MD5.ts complets, stables et recents
sont copies. Les lecteurs ouverts et les fabrications en cours sont conserves.
La copie ne verrouille pas longtemps la source : le verrou exclusif ne sert
qu'aux controles d'identite et a l'effacement final sur le handle d'origine.
Aucune base, aucun media de bibliotheque et aucun serveur ne sont touches.
"""
from __future__ import annotations

import argparse
import ast
import contextlib
import ctypes
from ctypes import wintypes
import hashlib
import functools
import json
import os
from pathlib import Path
import re
import stat
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from app.core.video_cache import ensure_hls_dir, validated_hls_dir
from tools.cinevault_hls_cleanup import SafetyError, _windows_exclusive, cleanup_legacy, identity, no_links, regular

SEGMENT_RE = re.compile(r"^[a-f0-9]{32}\.ts$")
MIN_STABLE_SECONDS = 30
MAX_IDLE_SECONDS = 6 * 3600
DEFAULT_MAX_SECONDS = 12 * 60
CHUNK = 1024 * 1024


class MigrationBusy(SafetyError):
    pass


class TimeBudget(SafetyError):
    pass


def _absolute(path):
    return Path(os.path.abspath(path))


def _same(left, right):
    return os.path.normcase(os.path.abspath(left)) == os.path.normcase(os.path.abspath(right))


def legacy_source(root):
    root = _absolute(root)
    no_links(root)
    if not (root / "server.py").is_file():
        raise SafetyError("Racine du projet invalide : server.py absent.")
    no_links(root / "server.py")
    source = root / "cache" / "hls"
    if (root / "cache").exists():
        no_links(root / "cache")
    if source.exists():
        no_links(source)
        if not source.is_dir() or source.resolve() != root.resolve() / "cache" / "hls":
            raise SafetyError("La source doit etre exactement le dossier cache/hls du projet.")
    return source


def _same_identity(info, entry):
    return regular(info) and identity(info) == {key: entry[key] for key in identity(info)}


@functools.lru_cache(maxsize=8)
def _parse_version(path, size, mtime):
    tree = ast.parse(Path(path).read_text(encoding="utf-8-sig"))
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id == "_HLS_VER" for target in node.targets):
            value = ast.literal_eval(node.value)
            if type(value) is int and value > 0:
                return str(value)
    raise SafetyError("Version HLS du serveur impossible a determiner sans l'importer.")


def _expected_version(root):
    server = root / "server.py"
    no_links(server)
    info = server.lstat()
    try:
        return _parse_version(str(server), info.st_size, info.st_mtime_ns)
    except (SyntaxError, ValueError) as error:
        raise SafetyError("Version HLS du serveur illisible : aucun import ni deplacement.") from error


def _bounded_version(path, expected=None):
    no_links(path)
    info = path.lstat()
    if not regular(info) or info.st_size > 32:
        raise SafetyError("Marqueur .ver invalide.")
    data = path.read_bytes()
    value = data.decode("ascii", "strict").strip()
    if expected is not None and value != expected:
        raise SafetyError("Version HLS devenue obsolete pendant la migration : import ignore.")
    if identity(path.lstat()) != identity(info):
        raise SafetyError("Marqueur .ver modifie pendant sa lecture.")
    return data


def build_plan(root=ROOT, *, now=None, excluded_paths=()):
    root = _absolute(root)
    now = time.time() if now is None else now
    source, target = legacy_source(root), validated_hls_dir(root)
    expected = _expected_version(root)
    candidates, kept = [], []
    excluded = {os.path.normcase(os.path.abspath(path)) for path in excluded_paths}
    source_bytes = 0
    if source.exists() and not _same(source, target):
        for path in sorted(source.iterdir()):
            if not SEGMENT_RE.fullmatch(path.name):
                continue
            info = path.lstat()
            if not regular(info):
                kept.append({"name": path.name, "reason": "Lien ou fichier special"})
                continue
            source_bytes += info.st_size
            entry = {"name": path.name, **identity(info)}
            if os.path.normcase(os.path.abspath(path)) in excluded or path.with_suffix(".part").exists():
                kept.append({**entry, "reason": "Generation en cours"})
            elif now - info.st_mtime < MIN_STABLE_SECONDS:
                kept.append({**entry, "reason": "Segment utilise depuis moins de trente secondes"})
            elif now - info.st_mtime >= MAX_IDLE_SECONDS:
                kept.append({**entry, "reason": "Cache ancien recreable : nettoyage prudent separe"})
            elif info.st_size == 0:
                kept.append({**entry, "reason": "Segment vide"})
            elif info.st_size < 376 or info.st_size % 188:
                kept.append({**entry, "reason": "Segment MPEG-TS incomplet"})
            else:
                candidates.append(entry)
    source_version, version_skipped = None, False
    if candidates:
        if os.path.lexists(source / ".ver"):
            source_version = _bounded_version(source / ".ver").decode("ascii").strip()
        if source_version != expected:
            version_skipped = True
            kept.extend({**entry, "reason": "Version ancienne ou inconnue : recreable, import ignore"} for entry in candidates)
            candidates = []
        if (target / ".ver").exists():
            _bounded_version(target / ".ver")
    candidates.sort(key=lambda entry: (entry["mtime_ns"], entry["name"]), reverse=True)
    return {"ok": True, "dry_run": True, "source": str(source), "target": str(target),
            "source_bytes": source_bytes, "planned_files": len(candidates),
            "planned_bytes": sum(entry["bytes"] for entry in candidates),
            "version": expected, "source_version": source_version, "import_skipped_version": version_skipped,
            "candidates": candidates, "kept": kept,
            "already_configured_here": _same(source, target), "at": now}


@contextlib.contextmanager
def _windows_read(path, *, freeze=False):
    """Read with sharing; copying never denies reads or the server's atomic writes.

    freeze=True denies new writes/deletes, while permitting concurrent readers;
    it is only held for the final, short source-delete identity check.
    """
    if os.name != "nt":
        raise SafetyError("Migration refusee hors Windows : protections de handles indisponibles.")
    import msvcrt
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                                  wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    kernel.CreateFileW.restype = wintypes.HANDLE
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel.CloseHandle.restype = wintypes.BOOL
    kernel.GetFinalPathNameByHandleW.argtypes = [wintypes.HANDLE, wintypes.LPWSTR, wintypes.DWORD, wintypes.DWORD]
    kernel.GetFinalPathNameByHandleW.restype = wintypes.DWORD
    handle = kernel.CreateFileW(str(path), 0x80000000, 1 if freeze else 7, None, 3, 0x00200000, None)
    if handle == wintypes.HANDLE(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    descriptor = None
    try:
        buffer = ctypes.create_unicode_buffer(32768)
        size = kernel.GetFinalPathNameByHandleW(handle, buffer, len(buffer), 0)
        if not size or size >= len(buffer):
            raise SafetyError("Chemin reel du fichier impossible a verifier.")
        final = buffer.value
        if final.startswith("\\\\?\\UNC\\"):
            final = "\\\\" + final[8:]
        elif final.startswith("\\\\?\\"):
            final = final[4:]
        if not _same(final, path.resolve(strict=True)):
            raise SafetyError("Le handle de lecture pointe hors du chemin autorise.")
        descriptor = msvcrt.open_osfhandle(handle, os.O_RDONLY | os.O_BINARY)
        if not regular(os.fstat(descriptor)):
            raise SafetyError("Le handle de lecture ne designe pas un fichier normal.")
        yield descriptor
    finally:
        if descriptor is None:
            kernel.CloseHandle(handle)
        else:
            os.close(descriptor)


def _deadline(deadline):
    if time.monotonic() >= deadline:
        raise TimeBudget("Budget de temps atteint ; reprise au prochain passage.")


def _hash_file(path, deadline):
    no_links(path)
    with _windows_read(path) as descriptor:
        before = os.fstat(descriptor)
        digest, count = hashlib.sha256(), 0
        while True:
            _deadline(deadline)
            chunk = os.read(descriptor, CHUNK)
            if not chunk:
                break
            digest.update(chunk)
            count += len(chunk)
        if identity(os.fstat(descriptor)) != identity(before) or identity(path.lstat()) != identity(before) or count != before.st_size:
            raise SafetyError("Fichier modifie pendant la verification SHA-256.")
    return digest.hexdigest(), identity(before)


def _mark_delete(kernel, handle):
    delete = wintypes.BOOL(True)
    if not kernel.SetFileInformationByHandle(handle, 4, ctypes.byref(delete), ctypes.sizeof(delete)):
        raise ctypes.WinError(ctypes.get_last_error())


@contextlib.contextmanager
def _migration_lock(root):
    folder = root / "logs" / "maintenance"
    ancestor = folder
    while not ancestor.exists():
        ancestor = ancestor.parent
    no_links(ancestor)
    folder.mkdir(parents=True, exist_ok=True)
    no_links(folder)
    lock_path = folder / "hls-migrate.lock"
    try:
        with lock_path.open("xb"):
            pass
    except FileExistsError:
        pass
    no_links(lock_path)
    stack = contextlib.ExitStack()
    try:
        kernel, handle, descriptor = stack.enter_context(_windows_exclusive(lock_path))
    except OSError as error:
        stack.close()
        if getattr(error, "winerror", None) in (5, 32, 33):
            raise MigrationBusy("Une autre migration est deja en cours.") from error
        raise
    try:
        yield
    finally:
        try:
            _mark_delete(kernel, handle)
        finally:
            stack.close()


def _validate_locations(root, source, target):
    if not _same(legacy_source(root), source) or not _same(validated_hls_dir(root), target):
        raise SafetyError("Un emplacement a change pendant la migration.")
    no_links(source)
    no_links(target)
    _bounded_version(source / ".ver", _expected_version(root))
    _bounded_version(target / ".ver")


def _remove_original(root, source, target, entry, destination_identity):
    src, dest = source / entry["name"], target / entry["name"]
    _validate_locations(root, source, target)
    no_links(src)
    no_links(dest)
    if src.with_suffix(".part").exists():
        raise SafetyError("Generation en cours : source conservee.")
    # Destination held for reading while the original is removed. No hash, copy
    # or network/volume check takes place under the source's exclusive handle.
    with _windows_read(dest, freeze=True) as dest_descriptor:
        if identity(os.fstat(dest_descriptor)) != destination_identity:
            raise SafetyError("La copie verifiee a ete modifiee ou remplacee.")
        with _windows_exclusive(src, read=True) as (kernel, handle, descriptor):
            current = os.fstat(descriptor)
            if not _same_identity(current, entry):
                raise SafetyError("La source a ete modifiee ou remplacee : conservee.")
            if src.with_suffix(".part").exists():
                raise SafetyError("Generation apparue pendant la copie : source conservee.")
            no_links(src)
            no_links(dest)
            if identity(os.fstat(dest_descriptor)) != destination_identity:
                raise SafetyError("La destination a change : source conservee.")
            _mark_delete(kernel, handle)
            return current.st_size


def _discard_temp(path):
    if not path.exists():
        return
    no_links(path)
    with _windows_exclusive(path) as (kernel, handle, descriptor):
        if not regular(os.fstat(descriptor)):
            raise SafetyError("Fichier temporaire non normal : conserve.")
        _mark_delete(kernel, handle)


def _ensure_version(root, source, target):
    no_links(target)
    expected = _expected_version(root)
    source_data = _bounded_version(source / ".ver", expected)
    marker = target / ".ver"
    if marker.exists():
        _bounded_version(marker)
        return
    temporary = target / (".cv-hls-migrate-" + uuid.uuid4().hex + ".tmp")
    try:
        with temporary.open("xb") as stream:
            stream.write(source_data)
            stream.flush()
            os.fsync(stream.fileno())
        _bounded_version(temporary, expected)
        try:
            os.rename(temporary, marker)  # Windows rename never replaces an existing destination.
        except FileExistsError:
            _bounded_version(marker)
    finally:
        _discard_temp(temporary)


def _migrate_one(root, source, target, entry, deadline):
    src, dest = source / entry["name"], target / entry["name"]
    _deadline(deadline)
    _validate_locations(root, source, target)
    no_links(src)
    if src.with_suffix(".part").exists():
        raise SafetyError("Generation en cours : source conservee.")
    # Short readiness probe. An already-open source is never copied or removed.
    with _windows_exclusive(src, read=True) as (_, _, descriptor):
        if not _same_identity(os.fstat(descriptor), entry):
            raise SafetyError("Source modifiee depuis l'analyse.")
    if dest.exists():
        source_hash, source_identity = _hash_file(src, deadline)
        dest_hash, dest_identity = _hash_file(dest, deadline)
        if source_identity != {key: entry[key] for key in source_identity}:
            raise SafetyError("Source modifiee depuis l'analyse.")
        if source_hash != dest_hash or source_identity["bytes"] != dest_identity["bytes"]:
            return {"status": "conflict", "name": entry["name"], "reason": "Contenu different : deux fichiers conserves"}
        freed = _remove_original(root, source, target, entry, dest_identity)
        return {"status": "duplicate", "name": entry["name"], "bytes": freed}
    temporary = target / (".cv-hls-migrate-" + uuid.uuid4().hex + ".tmp")
    try:
        digest, copied = hashlib.sha256(), 0
        with _windows_read(src) as descriptor, temporary.open("xb") as output:
            before = os.fstat(descriptor)
            if not _same_identity(before, entry):
                raise SafetyError("Source modifiee avant la copie.")
            while True:
                _deadline(deadline)
                chunk = os.read(descriptor, CHUNK)
                if not chunk:
                    break
                output.write(chunk)
                digest.update(chunk)
                copied += len(chunk)
            output.flush()
            os.fsync(output.fileno())
            if copied != entry["bytes"] or not _same_identity(os.fstat(descriptor), entry) or not _same_identity(src.lstat(), entry):
                raise SafetyError("Source modifiee ou remplacee pendant la copie.")
        actual, copied_identity = _hash_file(temporary, deadline)
        if actual != digest.hexdigest() or copied_identity["bytes"] != entry["bytes"]:
            raise SafetyError("La copie ne correspond pas au SHA-256 de la source.")
        os.utime(temporary, ns=(before.st_atime_ns, before.st_mtime_ns))
        _validate_locations(root, source, target)
        no_links(src)
        no_links(temporary)
        if not _same_identity(src.lstat(), entry) or src.with_suffix(".part").exists():
            raise SafetyError("Source modifiee apres verification SHA-256 : aucune publication.")
        try:
            os.rename(temporary, dest)
        except FileExistsError:
            # Another writer won. Preserve source and destination for the next
            # pass, which compares complete hashes instead of overwriting.
            raise SafetyError("Destination apparue pendant la copie : source conservee.")
        no_links(dest)
        dest_identity = identity(dest.lstat())
        freed = _remove_original(root, source, target, entry, dest_identity)
        return {"status": "moved", "name": entry["name"], "bytes": freed}
    finally:
        _discard_temp(temporary)


def migrate(root=ROOT, *, apply=False, excluded_paths=(), max_seconds=DEFAULT_MAX_SECONDS, now=None):
    started = time.monotonic()
    root = _absolute(root)
    result = {"ok": False, "dry_run": not apply, "source": str(root / "cache/hls"),
              "target": None, "moved_files": 0, "moved_bytes": 0, "duplicate_files": 0,
              "duplicate_removed_bytes": 0, "skipped": [], "conflicts": [], "busy": False,
              "time_budget_reached": False, "remaining_bytes": 0, "legacy_freed_bytes": 0}
    try:
        if not 0 < float(max_seconds) <= 14 * 60:
            raise ValueError("Le budget de migration doit etre compris entre 1 et 840 secondes.")
        plan = build_plan(root, now=now, excluded_paths=excluded_paths)
        result.update(plan)
        result["dry_run"] = not apply
        result["remaining_bytes"] = plan["source_bytes"]
        if not apply or plan["already_configured_here"]:
            result["ok"] = True
            return result
        deadline = started + float(max_seconds)
        source = Path(plan["source"])
        with _migration_lock(root):
            target = ensure_hls_dir(root)
            if not _same(target, plan["target"]):
                raise SafetyError("La destination configuree a change depuis l'analyse.")
            if plan["candidates"]:
                _ensure_version(root, source, target)
            for entry in plan["candidates"]:
                try:
                    outcome = _migrate_one(root, source, target, entry, deadline)
                    if outcome["status"] == "moved":
                        result["moved_files"] += 1
                        result["moved_bytes"] += outcome["bytes"]
                    elif outcome["status"] == "duplicate":
                        result["duplicate_files"] += 1
                        result["duplicate_removed_bytes"] += outcome["bytes"]
                    else:
                        result["conflicts"].append(outcome)
                except TimeBudget as error:
                    result["time_budget_reached"] = True
                    result["skipped"].append({"name": entry["name"], "reason": str(error)})
                    break
                except (OSError, SafetyError) as error:
                    result["skipped"].append({"name": entry["name"], "reason": str(error)})
        result["ok"] = not result["conflicts"]
        if result["ok"]:
            legacy = cleanup_legacy(root, apply=True, now=now, excluded_paths=excluded_paths)
            result["legacy_cleanup"] = {key: value for key, value in legacy.items()
                                        if key not in ("candidates", "kept", "skipped", "errors")}
            result["legacy_cleanup"]["skipped_count"] = len(legacy.get("skipped", []))
            result["legacy_freed_bytes"] = legacy.get("freed_bytes", 0)
            if not legacy.get("ok"):
                result["ok"] = False
        result["remaining_bytes"] = build_plan(root, now=now, excluded_paths=excluded_paths)["source_bytes"]
    except MigrationBusy:
        result.update(ok=True, busy=True)
    except (OSError, RuntimeError, ValueError) as error:
        result.update(ok=False, error=f"{type(error).__name__}: {error}")
    finally:
        result["seconds"] = round(time.monotonic() - started, 2)
        result["freed_bytes"] = result["moved_bytes"] + result["duplicate_removed_bytes"] + result["legacy_freed_bytes"]
        result["skipped_count"] = len(result["skipped"])
        result["conflicts_count"] = len(result["conflicts"])
    return result


def compact(report):
    return {key: value for key, value in report.items() if key not in ("candidates", "kept", "skipped", "conflicts")}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--max-seconds", type=float, default=DEFAULT_MAX_SECONDS)
    parser.add_argument("--report", type=Path, help="Rapport detaille dans logs/maintenance du projet")
    args = parser.parse_args()
    report = migrate(apply=args.apply, max_seconds=args.max_seconds)
    if args.report:
        try:
            target = _absolute(args.report)
            allowed = ROOT / "logs/maintenance"
            if not target.is_relative_to(allowed) or target.suffix.lower() != ".json":
                raise SafetyError("Le rapport doit etre un .json dans logs/maintenance du projet.")
            allowed.mkdir(parents=True, exist_ok=True)
            no_links(allowed)
            if target.exists():
                no_links(target)
            target.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        except (OSError, SafetyError) as error:
            report.update(ok=False, error="Rapport refuse : " + str(error))
    print(json.dumps(compact(report), ensure_ascii=False))
    sys.exit(0 if report["ok"] else 1)
