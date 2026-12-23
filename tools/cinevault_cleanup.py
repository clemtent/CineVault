"""Quarantaine des anciens fichiers generes. Simulation par defaut, aucun ZIP purge.

monthly --apply archive les candidats dans des ZIP verifies avant de retirer leur
copie du projet. archive-initial traite exclusivement le dossier de tri du 15/10.
Les bases, medias, dependances, sources et worktrees ne sont jamais candidats.
"""
from __future__ import annotations

import argparse
import contextlib
import csv
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import time
import uuid
import zipfile
from datetime import datetime, timezone

DEFAULT_ARCHIVES = Path(r"D:\CineVault\Archives projet")
INITIAL_FOLDER = "_archives_a_supprimer_20261015"
ZIP_MANIFEST = "_cinevault_archive_manifest.json"
BACKUP_RE = re.compile(r"^(?P<family>_backup[\w-]*?)_(?P<stamp>20\d{6}(?:_\d{6})?)$")
EXE_RE = re.compile(r"^CineVault-Windows-(\d+)\.(\d+)\.(\d+)\.exe$", re.I)
BUILD_PATHS = ("flutter_app/build/app/intermediates", "filmly/build/app/intermediates")
BUSY_NAMES = {"dart", "flutter", "java", "javaw", "gradle", "electron"}
SOURCE_EXTS = {".py", ".ps1", ".bat", ".cmd", ".js", ".cjs", ".json", ".yaml", ".yml", ".toml", ".html"}
SKIP_DIRS = {".git", ".claude", ".venv", "node_modules", "build", ".dart_tool", ".gradle", "cache", "logs", "dist", "_Archives", INITIAL_FOLDER, ".npm-cache", ".builder-cache", "__pycache__"}


class SafetyError(RuntimeError):
    pass


def is_link(path: Path) -> bool:
    try:
        info = path.lstat()
    except FileNotFoundError:
        return False
    return bool(getattr(info, "st_file_attributes", 0) & 0x400) or stat.S_ISLNK(info.st_mode)


class Progress:
    def __init__(self, label: str):
        self.label = label
        self.last = time.monotonic()

    def update(self, count: int, size: int):
        if time.monotonic() - self.last >= 15:
            print(f"{self.label} : {count} fichiers, {size / 1024 ** 2:.1f} Mio", file=sys.stderr, flush=True)
            self.last = time.monotonic()


class ScanGuard:
    """Ancetres verifies une fois PAR phase ; chaque entree reste lstat sans suivi.

    Les dossiers sont recontroles a leur entree dans os.walk. Aucun cache ne
    traverse les phases analyse/copie/verification/retrait.
    """
    def __init__(self, root: Path):
        self.root = absolute(root)
        self.directories: set[Path] = set()
        contained(self.root, self.root, allow_root=True)

    def check(self, path: Path, directory: bool = False):
        path = absolute(path)
        if not path.is_relative_to(self.root):
            raise SafetyError(f"Chemin hors du projet : {path}")
        cursor = path.parent if path != self.root else self.root
        missing = []
        while cursor not in self.directories:
            if not cursor.is_relative_to(self.root):
                raise SafetyError(f"Ancetre hors du projet : {cursor}")
            info = cursor.lstat()
            if bool(getattr(info, "st_file_attributes", 0) & 0x400) or stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
                raise SafetyError(f"Ancetre lien ou non-dossier refuse : {cursor}")
            missing.append(cursor)
            if cursor == self.root:
                break
            cursor = cursor.parent
        self.directories.update(missing)
        info = path.lstat()  # L'entree elle-meme n'est JAMAIS reprise du cache.
        if bool(getattr(info, "st_file_attributes", 0) & 0x400) or stat.S_ISLNK(info.st_mode):
            raise SafetyError(f"Lien ou jonction refuse : {path}")
        if directory:
            if not stat.S_ISDIR(info.st_mode):
                raise SafetyError(f"Dossier remplace pendant l'analyse : {path}")
            self.directories.add(path)
        elif not stat.S_ISREG(info.st_mode):
            raise SafetyError(f"Fichier special refuse : {path}")
        return info


def walk_error(error):
    raise error  # Un dossier illisible doit bloquer l'archive, jamais etre omis.


def no_link_ancestors(path: Path):
    cursor = absolute(path)
    while True:
        if is_link(cursor):
            raise SafetyError(f"Lien ou jonction refuse : {cursor}")
        if cursor == cursor.parent:
            break
        cursor = cursor.parent


def absolute(path: Path) -> Path:
    return Path(os.path.abspath(path))


def contained(path: Path, root: Path, allow_root: bool = False) -> Path:
    path, root = absolute(path), absolute(root)
    if not path.is_relative_to(root) or (path == root and not allow_root):
        raise SafetyError(f"Chemin hors du dossier autorise : {path}")
    cursor = path
    while True:
        if is_link(cursor):
            raise SafetyError(f"Lien ou jonction refuse : {cursor}")
        if cursor == root:
            break
        cursor = cursor.parent
    if not path.resolve().is_relative_to(root.resolve()):
        raise SafetyError(f"Chemin resolu hors du projet : {path}")
    return path


def validate_project(root: Path) -> Path:
    root = absolute(root)
    if is_link(root) or not (root / "server.py").is_file():
        raise SafetyError("Racine CinéVault invalide ou lien symbolique.")
    result = subprocess.run(["git", "-C", str(root), "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if result.returncode or Path(result.stdout.strip()).resolve() != root.resolve():
        raise SafetyError("Le projet doit etre la racine d'un depot Git existant.")
    return root


def validate_archive_root(root: Path, destination: Path) -> Path:
    destination = absolute(destination)
    if len(destination.parts) < 3 or destination == root or root.is_relative_to(destination):
        raise SafetyError("Destination archive trop large ou parent du projet.")
    if destination.is_relative_to(root) and not destination.is_relative_to(root / "_Archives"):
        raise SafetyError("Dans le projet, les archives sont autorisees uniquement dans _Archives.")
    cursor = destination
    while cursor != cursor.parent:
        if is_link(cursor):
            raise SafetyError(f"Destination avec lien/jonction : {cursor}")
        cursor = cursor.parent
    return destination


def snapshot(path: Path, root: Path, label: str = "Analyse") -> dict:
    path = contained(path, root)
    if not path.exists():
        raise SafetyError(f"Source absente : {path}")
    files, directories, directory_times = [], [], []
    guard = ScanGuard(root)
    progress = Progress(label)
    size = 0

    def record(file: Path):
        nonlocal size
        info = guard.check(file)
        files.append({"path": file.relative_to(root).as_posix(), "bytes": info.st_size, "mtime_ns": info.st_mtime_ns})
        size += info.st_size
        progress.update(len(files), size)

    if path.is_file():
        record(path)
    elif path.is_dir():
        for base, dirs, names in os.walk(path, followlinks=False, onerror=walk_error):
            base = Path(base)
            info = guard.check(base, directory=True)
            if any(name.casefold() == ".git" for name in dirs + names):
                raise SafetyError(f"Depot Git ou worktree imbrique protege : {base}")
            directories.append(base.relative_to(root).as_posix())
            directory_times.append((base.relative_to(root).as_posix(), info.st_mtime_ns))
            for name in dirs:
                guard.check(base / name, directory=True)
            # Les fichiers sont verifies pendant la visite de leur dossier,
            # jamais apres un parcours complet qui aurait vieilli le cache.
            for name in names:
                record(base / name)
    else:
        raise SafetyError(f"Type de source refuse : {path}")
    files.sort(key=lambda entry: entry["path"])
    signature = hashlib.sha256(json.dumps([files, sorted(directory_times)], sort_keys=True).encode()).hexdigest()
    newest = max([path.stat().st_mtime] + [entry["mtime_ns"] / 1e9 for entry in files] + [mtime / 1e9 for _, mtime in directory_times])
    return {"bytes": sum(entry["bytes"] for entry in files), "files": files, "directories": sorted(directories), "fingerprint": signature, "newest": newest}


def tracked(root: Path, relative: str) -> bool:
    result = subprocess.run(["git", "-C", str(root), "ls-files", "-z", "--", relative], capture_output=True)
    if result.returncode:
        raise SafetyError("Verification des fichiers Git impossible.")
    return bool(result.stdout)


def active_source_texts(root: Path) -> list[tuple[str, str]]:
    texts = []
    for base, dirs, names in os.walk(root, followlinks=False, onerror=walk_error):
        base = Path(base)
        dirs[:] = [name for name in dirs if name not in SKIP_DIRS and not name.startswith("_backup") and not name.startswith("static_avant_") and not is_link(base / name)]
        for name in names:
            file = base / name
            if file.relative_to(root).as_posix() in {"tools/cinevault_cleanup.py", "tools/test_cinevault_cleanup.py"}:
                continue  # Les constantes de cette liste blanche ne sont pas des dependances runtime.
            if file.suffix.lower() in SOURCE_EXTS and not is_link(file) and file.stat().st_size < 4 * 1024 * 1024:
                texts.append((file.relative_to(root).as_posix(), file.read_text(encoding="utf-8", errors="replace").replace("\\", "/").casefold()))
    return texts


def candidate_refs(relative: str, texts: list[tuple[str, str]]) -> list[str]:
    needle = relative.casefold()
    if "/" not in relative or relative.startswith("dist/windows/"):
        needle = Path(relative).name.casefold()
    return [name for name, text in texts if not name.startswith(relative.rstrip("/") + "/") and needle in text]


def current_version(root: Path) -> tuple[int, int, int] | None:
    try:
        value = json.loads((root / "desktop_app/package.json").read_text(encoding="utf-8"))["version"]
        if not re.fullmatch(r"\d+\.\d+\.\d+", value):
            return None
        return tuple(map(int, value.split(".")))
    except (OSError, ValueError, KeyError):
        return None


def allowed_source(root: Path, relative: str, initial: bool = False) -> bool:
    if initial:
        return relative == INITIAL_FOLDER
    if relative in BUILD_PATHS:
        return True
    path = Path(relative)
    if len(path.parts) == 1:
        return bool(BACKUP_RE.fullmatch(relative))
    if path.parent.as_posix() == "dist/windows":
        name = path.name
        return bool(EXE_RE.fullmatch(name) or (path.suffix in {".sha256", ".sha1"} and EXE_RE.fullmatch(path.stem + ".exe")))
    return False


def build_plan(root: Path, archives: Path, now: float | None = None, min_age_days: int = 30) -> dict:
    root = validate_project(root)
    archives = validate_archive_root(root, archives)
    if min_age_days < 30:
        raise SafetyError("L'age minimum ne peut pas etre inferieur a 30 jours.")
    now = time.time() if now is None else now
    cutoff = now - min_age_days * 86400
    proposed, kept = [], []
    families: dict[str, list] = {}
    for path in sorted(root.iterdir()):
        match = BACKUP_RE.fullmatch(path.name)
        if match and path.is_dir():
            try:
                stamp = datetime.strptime(match["stamp"], "%Y%m%d_%H%M%S" if "_" in match["stamp"] else "%Y%m%d").replace(tzinfo=timezone.utc).timestamp()
            except ValueError:
                continue
            family = match["family"]
            for category in ("_backup_static", "_backup_flutter", "_backup_avant"):
                if family.startswith(category):
                    family = category
                    break
            families.setdefault(family, []).append((stamp, path.name))
    for records in families.values():
        records.sort(reverse=True)
        kept.extend({"path": name, "reason": "Deux sauvegardes les plus recentes de cette famille conservees."} for _, name in records[:2])
        proposed.extend((name, "Ancienne sauvegarde manuelle", stamp) for stamp, name in records[2:])
    versions = []
    for path in (root / "dist/windows").glob("CineVault-Windows-*.exe"):
        match = EXE_RE.fullmatch(path.name)
        if match:
            versions.append((tuple(map(int, match.groups())), path))
    protected = {version for version, _ in sorted(versions, reverse=True)[:2]}
    current = current_version(root)
    if current:
        protected.add(current)
    for version, path in versions:
        relative = path.relative_to(root).as_posix()
        if not current or version in protected:
            kept.append({"path": relative, "reason": "Version courante/deux dernieres versions, ou version courante inconnue."})
            continue
        proposed.append((relative, "Ancien executable Windows", 0))
        for extension in (".sha256", ".sha1"):
            sidecar = path.with_suffix(extension)
            if sidecar.exists():
                proposed.append((sidecar.relative_to(root).as_posix(), "Empreinte de l'ancien executable", 0))
    for relative in BUILD_PATHS:
        if (root / relative).exists():
            proposed.append((relative, "Intermediaires Flutter regenerables ; outputs/APK conserves", 0))
    texts = active_source_texts(root)
    candidates = []
    for relative, reason, stamp in proposed:
        try:
            source = contained(root / relative, root)
            if not allowed_source(root, relative) or tracked(root, relative):
                raise SafetyError("Chemin non autorise ou fichiers suivis par Git.")
            refs = candidate_refs(relative, texts)
            if refs:
                raise SafetyError("Reference dans le code actif : " + ", ".join(refs))
            state = snapshot(source, root)
            if max(stamp, state["newest"]) > cutoff:
                raise SafetyError(f"Modifie il y a moins de {min_age_days} jours.")
            candidates.append({"path": relative, "reason": reason, "bytes": state["bytes"], "files": len(state["files"]), "fingerprint": state["fingerprint"]})
        except (OSError, SafetyError) as exc:
            kept.append({"path": relative, "reason": str(exc)})
    return {"mode": "simulation", "projectRoot": str(root), "archiveRoot": str(archives), "createdAt": datetime.fromtimestamp(now, timezone.utc).isoformat(), "minAgeDays": min_age_days, "totalBytes": sum(item["bytes"] for item in candidates), "candidates": candidates, "kept": kept}


def busy_processes() -> list[str]:
    if os.name == "nt":
        result = subprocess.run(["tasklist", "/FO", "CSV", "/NH"], capture_output=True, creationflags=subprocess.CREATE_NO_WINDOW)
        if result.returncode or not isinstance(result.stdout, bytes) or not result.stdout.strip():
            raise SafetyError("Lecture des processus impossible, archivage refuse.")
        try:
            # tasklist ecrit dans la page OEM Windows, meme avec PYTHONUTF8=1.
            decoded = result.stdout.decode("oem", errors="strict")
            rows = list(csv.reader(io.StringIO(decoded), strict=True))
        except (LookupError, UnicodeError, csv.Error) as exc:
            raise SafetyError("Sortie tasklist illisible, archivage refuse.") from exc
        if not rows or any(len(row) != 5 or not row[0].strip() or not row[1].strip().isdecimal() for row in rows):
            raise SafetyError("Liste des processus incomplete ou invalide, archivage refuse.")
        names = {Path(row[0].strip()).stem.casefold() for row in rows}
    else:
        result = subprocess.run(["ps", "-eo", "comm="], capture_output=True, text=True)
        if result.returncode:
            raise SafetyError("Lecture des processus impossible.")
        names = {Path(line.strip()).stem.casefold() for line in result.stdout.splitlines()}
    return sorted(names & BUSY_NAMES)


@contextlib.contextmanager
def maintenance_lock(root: Path):
    path = contained(root / "logs/.cinevault_maintenance.lock", root)
    path.parent.mkdir(exist_ok=True)
    no_link_ancestors(path)
    handle = path.open("a+b")
    try:
        if handle.seek(0, 2) == 0:
            handle.write(b"0")
            handle.flush()
        handle.seek(0)
        try:
            if os.name == "nt":
                import msvcrt
                msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            raise SafetyError("Sauvegarde ou autre entretien deja en cours.") from exc
        yield
    finally:
        handle.close()


def file_hash(file: Path, label: str | None = None) -> str:
    with file.open("rb") as stream:
        if label is None:
            return hashlib.file_digest(stream, "sha256").hexdigest()
        digest, size = hashlib.sha256(), 0
        progress = Progress(label)
        while chunk := stream.read(1024 * 1024):
            digest.update(chunk)
            size += len(chunk)
            progress.update(1, size)
        return digest.hexdigest()


def verify_zip(path: Path, entries: list[dict]):
    """Lecture integrale : ZipExtFile valide le CRC a EOF, puis on compare SHA-256."""
    progress, size = Progress("Verification CRC + SHA-256"), 0
    with zipfile.ZipFile(path, "r") as archive:
        expected_names = {entry["path"] for entry in entries} | {ZIP_MANIFEST}
        actual_names = {info.filename for info in archive.infolist() if not info.is_dir()}
        if actual_names != expected_names:
            raise SafetyError("Contenu du ZIP different du manifeste, source conservee.")
        try:
            metadata = json.loads(archive.read(ZIP_MANIFEST))  # Verifie egalement son CRC.
        except (ValueError, KeyError) as exc:
            raise SafetyError("Manifeste interne illisible, source conservee.") from exc
        if metadata.get("files") != entries:
            raise SafetyError("Manifeste interne different, source conservee.")
        if any(info.file_size or info.CRC for info in archive.infolist() if info.is_dir()):
            raise SafetyError("Entree dossier ZIP invalide, source conservee.")
        for count, entry in enumerate(entries, 1):
            digest = hashlib.sha256()
            with archive.open(entry["path"], "r") as stream:
                while chunk := stream.read(1024 * 1024):
                    digest.update(chunk)
                    size += len(chunk)
                    progress.update(count, size)
            if archive.getinfo(entry["path"]).file_size != entry["bytes"] or digest.hexdigest() != entry["sha256"]:
                raise SafetyError(f"Copie differente, source conservee : {entry['path']}")


def write_json(path: Path, value: dict):
    no_link_ancestors(path)
    temporary = path.with_name(f".{path.name}.{uuid.uuid4().hex}.tmp")
    with temporary.open("x", encoding="utf-8") as stream:
        stream.write(json.dumps(value, ensure_ascii=False, indent=2) + "\n")
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temporary, path)


def archive_one(root: Path, relative: str, destination: Path, expected: str, *, initial: bool = False) -> dict:
    """ZIP+SHA verifies, puis retrait de la source exacte (deplacement en quarantaine)."""
    root = validate_project(root)
    if not allowed_source(root, relative, initial):
        raise SafetyError(f"Source hors liste blanche : {relative}")
    source = contained(root / relative, root)
    if tracked(root, relative):
        raise SafetyError(f"Source suivie par Git : {relative}")
    state = snapshot(source, root, "Verification avant copie")
    if state["fingerprint"] != expected:
        raise SafetyError(f"Source modifiee depuis le plan : {relative}")
    destination = absolute(destination)
    validate_archive_root(root, destination.parent)
    if destination.suffix.casefold() != ".zip" or any(path.exists() for path in (destination, destination.with_suffix(".zip.partial"), destination.with_suffix(".zip.receipt.json"), destination.with_suffix(".zip.receipt.json.tmp"))):
        raise SafetyError("Archive existante ou destination ZIP invalide.")
    if busy_processes():
        raise SafetyError("Tests Electron ou compilation en cours ; aucun processus ne sera arrete.")
    destination.parent.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(destination.parent).free < state["bytes"] + 16 * 1024 * 1024:
        raise SafetyError("Espace libre insuffisant pour une copie complete avant deplacement.")
    temporary = destination.with_suffix(".zip.partial")
    entries = []
    progress, copied_bytes = Progress("Compression ZIP"), 0
    copy_guard = ScanGuard(root)
    with zipfile.ZipFile(temporary, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=6, allowZip64=True) as archive:
        for directory in state["directories"]:
            archive.writestr(directory.rstrip("/") + "/", b"")
        for entry in state["files"]:
            file = root / entry["path"]
            copy_guard.check(file)
            digest = hashlib.sha256()
            info = zipfile.ZipInfo.from_file(file, arcname=entry["path"], strict_timestamps=False)
            info.compress_type = zipfile.ZIP_DEFLATED
            with file.open("rb") as stream, archive.open(info, "w", force_zip64=True) as output:
                while chunk := stream.read(1024 * 1024):
                    digest.update(chunk)
                    output.write(chunk)
                    copied_bytes += len(chunk)
                    progress.update(len(entries) + 1, copied_bytes)
            entries.append({"path": entry["path"], "bytes": entry["bytes"], "sha256": digest.hexdigest()})
        archive.writestr(ZIP_MANIFEST, json.dumps({"source": relative, "projectRoot": str(root), "files": entries}, ensure_ascii=False, indent=2))
    # Une seule decompression complete valide CRC ET SHA, avec progression.
    verify_zip(temporary, entries)
    if snapshot(source, root, "Verification apres copie")["fingerprint"] != expected or busy_processes():
        raise SafetyError("Source ou etat de compilation modifie pendant la copie ; source conservee.")
    with temporary.open("rb+") as stream:
        os.fsync(stream.fileno())
    os.replace(temporary, destination)
    digest = file_hash(destination, "Empreinte du ZIP")
    # Derniere verification des chemins absolus et liens avant le retrait recursif.
    source = contained(root / relative, root)
    if not allowed_source(root, relative, initial) or source == root or snapshot(source, root, "Verification avant retrait")["fingerprint"] != expected or tracked(root, relative):
        raise SafetyError("Verification finale refusee ; ZIP et source conserves.")
    receipt = {"source": str(source), "zip": str(destination), "sha256": digest, "bytes": state["bytes"], "zipBytes": destination.stat().st_size, "files": len(entries), "verified": True, "sourceRemoved": False}
    receipt_path = destination.with_suffix(".zip.receipt.json")
    write_json(receipt_path, receipt)
    if source.is_dir():
        shutil.rmtree(source)
    else:
        source.unlink()
    receipt["sourceRemoved"] = True
    write_json(receipt_path, receipt)
    return receipt


def apply_plan(plan: dict, force: bool = False) -> dict:
    root = validate_project(Path(plan["projectRoot"]))
    archives = validate_archive_root(root, Path(plan["archiveRoot"]))
    if busy_processes():
        raise SafetyError("Tests ou compilation en cours, tri reporte.")
    with maintenance_lock(root):
        now = datetime.now(timezone.utc)
        month = now.strftime("%Y-%m")
        marker = contained(root / "logs/maintenance" / f"cleanup_monthly_{month}.json", root)
        if marker.exists() and not force:
            previous = json.loads(marker.read_text(encoding="utf-8"))
            if previous.get("ok") and previous.get("month") == month:
                return {"mode": "already_complete", "month": month, "marker": str(marker), "operations": []}
        # Recalcul complet : age, protections, Git et references doivent toujours passer.
        fresh = build_plan(root, archives, min_age_days=int(plan["minAgeDays"]))
        fresh_map = {item["path"]: item for item in fresh["candidates"]}
        for item in plan["candidates"]:
            if item["path"] not in fresh_map or fresh_map[item["path"]]["fingerprint"] != item["fingerprint"]:
                raise SafetyError(f"Plan perime : {item['path']}")
        if not plan["candidates"]:
            marker.parent.mkdir(parents=True, exist_ok=True)
            write_json(marker, {"ok": True, "month": month, "at": now.isoformat(), "operations": 0})
            return {**plan, "mode": "apply", "operations": []}
        batch = archives / now.strftime("%Y-%m") / now.strftime("Tri mensuel %Y%m%dT%H%M%S%fZ")
        batch.mkdir(parents=True, exist_ok=False)
        result = {**plan, "mode": "apply", "batch": str(batch), "operations": []}
        write_json(batch / "manifest.json", result)
        (batch / "LIRE-MOI.txt").write_text("Quarantaine CinéVault. Aucune archive n'est supprimee automatiquement.\nChaque ZIP contient les chemins relatifs d'origine et un manifeste SHA-256.\nPour restaurer : verifier le recu SHA-256, puis extraire a la racine du projet sans ecraser les fichiers actuels.\nLes APK dans build/app/outputs, les sources, DB, medias et dependances restent dans le projet.\n", encoding="utf-8")
        for item in plan["candidates"]:
            try:
                destination = batch / (item["path"].replace("/", "__") + ".zip")
                receipt = archive_one(root, item["path"], destination, item["fingerprint"])
                result["operations"].append({"path": item["path"], "status": "archived", **receipt})
            except (OSError, SafetyError, zipfile.BadZipFile) as exc:
                result["operations"].append({"path": item["path"], "status": "failed", "error": str(exc)})
                result["incomplete"] = True
                write_json(batch / "manifest.json", result)
                return result
            write_json(batch / "manifest.json", result)
        marker.parent.mkdir(parents=True, exist_ok=True)
        write_json(marker, {"ok": True, "month": month, "at": now.isoformat(), "operations": len(result["operations"]), "batch": str(batch)})
        return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("monthly", "archive-initial"), nargs="?", default="monthly")
    parser.add_argument("--project-root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--archive-root", type=Path, default=DEFAULT_ARCHIVES)
    parser.add_argument("--apply", action="store_true", help="Effectuer les deplacements verifies ; sinon simulation.")
    parser.add_argument("--force", action="store_true", help="monthly : ignorer le marqueur du mois deja termine.")
    parser.add_argument("--min-age-days", type=int, default=30)
    parser.add_argument("--source", type=Path, help="archive-initial : dossier exact de tri initial.")
    parser.add_argument("--destination", type=Path, help="archive-initial : nom du ZIP, doit etre absent.")
    args = parser.parse_args(argv)
    try:
        root = validate_project(args.project_root)
        if args.command == "monthly":
            result = build_plan(root, args.archive_root, min_age_days=args.min_age_days)
            if args.apply:
                result = apply_plan(result, force=args.force)
        else:
            source = absolute(args.source or (root / INITIAL_FOLDER))
            if source != root / INITIAL_FOLDER:
                raise SafetyError("archive-initial refuse tout autre dossier que le tri initial exact.")
            destination = absolute(args.destination or (args.archive_root / "2026-10/Tri initial 20261015.zip"))
            validate_archive_root(root, destination.parent)
            state = snapshot(source, root)
            result = {"mode": "simulation", "source": str(source), "zip": str(destination), "bytes": state["bytes"], "files": len(state["files"])}
            if args.apply:
                with maintenance_lock(root):
                    result = {"mode": "apply", **archive_one(root, INITIAL_FOLDER, destination, state["fingerprint"], initial=True)}
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 1 if result.get("incomplete") else 0
    except (OSError, ValueError, SafetyError, zipfile.BadZipFile, subprocess.SubprocessError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
