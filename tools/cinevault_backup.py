"""Sauvegardes CinéVault, sans arrêter le serveur et sans modifier ses données.

Par défaut, toutes les commandes sont en lecture seule. Voir --help et la notice.
Les seules suppressions possibles concernent des archives créées et vérifiées par
ce programme, après la réussite d'une nouvelle sauvegarde du même projet.
"""
from __future__ import annotations

import argparse
from contextlib import closing, contextmanager
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import sqlite3
import stat
import sys
import time
import uuid
import zipfile

FORMAT = "cinevault-backup"
VERSION = 1
MARKER = ".cinevault-backups-v1.json"
MANIFEST = "manifest.json"
CHUNK = 1024 * 1024
MAX_EXPANDED_BYTES = 16 * 1024 ** 3
VERIFY_RESERVE = 64 * 1024 ** 2
DEFAULT_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CONFIG = Path(__file__).with_name("cinevault_backup_config.json")
DATABASES = {
    "cache/movies.db": True,
    "cache/users.db": True,
    "cache/music.db": True,
    "cache/segments.db": False,
    "cache/radio/radio.db": False,
}
SOURCE_TREES = ("app", "static", "static_next", "keystores",
                "desktop_app/assets", "desktop_app/ui", "desktop_app/scripts",
                "flutter_app/lib", "flutter_app/assets", "flutter_app/android")
SMALL_TREES = ("tools", "scripts")
SKIP_DIRS = {".git", ".gradle", ".dart_tool", "build", "node_modules", "__pycache__",
             ".npm-cache", ".builder-cache", "test-profile", "captures", "screenshots", ".cxx", ".kotlin", ".idea"}
SKIP_SUFFIXES = {".pyc", ".pyo", ".log", ".apk", ".aab", ".idsig", ".tmp", ".part"}
ROOT_NAMES = {"requirements.txt", "remote_config.json", ".gitignore"}
DESKTOP_NAMES = {"main.js", "core.js", "preload.js", "defaults.json", "package.json",
                 "package-lock.json", "README.md", ".gitignore"}
FLUTTER_NAMES = {"pubspec.yaml", "pubspec.lock", "analysis_options.yaml", ".metadata", ".gitignore"}
STATE_FILES = ("cache/spotify.json", "cache/llm_key.txt", "cache/radio/stations.json",
               "cache/radio/accents.json")
STATE_TREES = ("cache/aisubs", "cache/music_lyrics")
STATE_SUFFIXES = {".json", ".lrc", ".vtt", ".srt", ".ass", ".txt"}
MONTH_RE = re.compile(r"^\d{4}-(?:0[1-9]|1[0-2])$")
WEEK_RE = re.compile(r"^Semaine-\d{4}-W(?:0[1-9]|[1-4]\d|5[0-3])$")
ARCHIVE_RE = re.compile(r"^cinevault-\d{8}T\d{6}Z-[0-9a-f]{8}\.zip$")


class BackupError(RuntimeError):
    pass


def json_bytes(value) -> bytes:
    return (json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")


def read_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(CHUNK), b""):
            h.update(block)
    return h.hexdigest()


def is_link(path: Path) -> bool:
    try:
        st = path.lstat()
        return stat.S_ISLNK(st.st_mode) or bool(getattr(st, "st_file_attributes", 0) & 0x400)
    except FileNotFoundError:
        return False


def no_links(path: Path) -> None:
    """Vérifie tous les ancêtres existants, jonctions Windows comprises."""
    for item in (path, *path.parents):
        if is_link(item):
            raise BackupError(f"Lien ou jonction refusé : {item}")


def within(path: Path, root: Path, *, direct=False) -> Path:
    no_links(path)
    no_links(root)
    value, parent = path.resolve(), root.resolve()
    try:
        relative = value.relative_to(parent)
    except ValueError as exc:
        raise BackupError("Chemin hors du dossier autorisé") from exc
    if not relative.parts or (direct and len(relative.parts) != 1):
        raise BackupError("La racine elle-même ne peut pas être modifiée")
    return value


def project_id(root: Path) -> str:
    return hashlib.sha256(os.path.normcase(str(root.resolve())).encode("utf-8")).hexdigest()


def atomic_json(path: Path, value) -> None:
    no_links(path)
    temporary = path.with_name(path.name + ".partial-" + uuid.uuid4().hex)
    try:
        with temporary.open("xb") as f:
            f.write(json_bytes(value))
            f.flush()
            os.fsync(f.fileno())
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()


def load_config(path=DEFAULT_CONFIG, *, destination=None) -> dict:
    config = read_json(Path(path))
    if config.get("version") != VERSION:
        raise BackupError("Version de configuration inconnue")
    for key, low, high in (("keep_per_past_month", 1, 2), ("max_archive_mb", 32, 65536),
                           ("minimum_free_mb", 64, 65536), ("sqlite_timeout_seconds", 10, 3600),
                           ("compression_level", 1, 9)):
        value = config.get(key)
        if type(value) is not int or not low <= value <= high:
            raise BackupError(f"Configuration invalide : {key}")
    if type(config.get("compact_rebuildable_tables")) is not bool:
        raise BackupError("Configuration invalide : compact_rebuildable_tables")
    config["backup_root"] = str(destination or config["backup_root"])
    return config


def resolve_roots(root: Path, config: dict) -> tuple[Path, Path]:
    root = root.absolute()
    destination = Path(config["backup_root"])
    if not destination.is_absolute():
        raise BackupError("Le dossier de sauvegarde doit être absolu")
    no_links(root)
    no_links(destination)
    root, destination = root.resolve(), destination.resolve()
    if not (root / "server.py").is_file() or not (root / "app").is_dir():
        raise BackupError("Le projet CinéVault n'a pas été reconnu")
    if destination == root or root in destination.parents or destination in root.parents:
        raise BackupError("Les sauvegardes doivent être en dehors du projet")
    return root, destination


def walk_files(base: Path, root: Path):
    if not base.exists():
        return
    within(base, root)
    def traversal_error(error):
        raise error

    for directory, dirs, files in os.walk(base, followlinks=False, onerror=traversal_error):
        parent = Path(directory)
        no_links(parent)
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        for name in dirs:
            no_links(parent / name)
        for name in sorted(files):
            path = parent / name
            within(path, root)
            if path.suffix.lower() not in SKIP_SUFFIXES and ".bak" not in name.lower():
                yield path


def inventory(root: Path) -> list[dict]:
    files: dict[str, dict] = {}

    def add(path: Path, kind: str):
        if not path.exists():
            return
        within(path, root)
        if not path.is_file():
            raise BackupError(f"Fichier attendu : {path.relative_to(root)}")
        relative = path.relative_to(root).as_posix()
        files[relative] = {"path": relative, "kind": kind, "bytes": path.stat().st_size}

    for path in root.iterdir():
        if path.is_file() and (path.suffix.lower() in {".py", ".bat", ".ps1"}
                               or path.name in ROOT_NAMES or path.name == ".env"
                               or path.name.startswith(".env.")):
            add(path, "source")
    for relative in SOURCE_TREES:
        for path in walk_files(root / relative, root):
            add(path, "source" if not relative.startswith("keystores") else "private_config")
    for relative in SMALL_TREES:
        for path in walk_files(root / relative, root):
            if path.suffix.lower() in {".py", ".ps1", ".bat", ".json", ".md", ".txt"}:
                add(path, "source")
    for name in DESKTOP_NAMES:
        add(root / "desktop_app" / name, "source")
    for name in FLUTTER_NAMES:
        add(root / "flutter_app" / name, "source")
    for relative in STATE_FILES:
        add(root / relative, "private_config")
    for relative in STATE_TREES:
        for path in walk_files(root / relative, root):
            if path.suffix.lower() in STATE_SUFFIXES:
                add(path, "subtitles_or_lyrics")
    for relative, required in DATABASES.items():
        path = root / relative
        if required and not path.is_file():
            raise BackupError(f"Base obligatoire absente : {relative}")
        if path.exists():
            if path.stat().st_size < 512:
                raise BackupError(f"Base vide ou invalide : {relative}")
            add(path, "database")
    return [files[name] for name in sorted(files)]


def plan(root: Path, config: dict) -> dict:
    root, destination = resolve_roots(root, config)
    items = inventory(root)
    categories = {}
    for item in items:
        cat = categories.setdefault(item["kind"], {"files": 0, "bytes": 0})
        cat["files"] += 1
        cat["bytes"] += item["bytes"]
    databases = [i for i in items if i["kind"] == "database"]
    ordinary_bytes = sum(i["bytes"] for i in items if i["kind"] != "database")
    # Un seul instantané à la fois ; VACUUM nécessite jusqu'à une seconde copie.
    required_free = 2 * max((i["bytes"] for i in databases), default=0)
    required_free += 2 * ordinary_bytes + config["minimum_free_mb"] * 1024 ** 2
    available = Path(destination.anchor).exists()
    existing = destination
    while not existing.exists() and existing != existing.parent:
        existing = existing.parent
    free = shutil.disk_usage(existing).free if available else None
    return {"ok": True, "dry_run": True, "source": str(root), "destination": str(destination),
            "destination_available": available, "categories": categories,
            "raw_selected_bytes": sum(i["bytes"] for i in items),
            "required_free_bytes": required_free, "available_free_bytes": free,
            "archive_limit_bytes": config["max_archive_mb"] * 1024 ** 2,
            "retention": {"current_month": "all", "per_past_month": config["keep_per_past_month"],
                          "automatic_age_limit": None, "minimum_global": 2},
            "excluded": ["media originals", "re-downloadable image BLOBs (copy only)",
                         "recomputable fingerprints (copy only)", "WAL/SHM raw files", "Git history",
                         "builds, dependencies, executables", "temporary transcodes, frames and logs"],
            "files": items}


def ensure_destination(root: Path, destination: Path) -> None:
    if not Path(destination.anchor).exists():
        raise BackupError("Le lecteur de sauvegarde est indisponible ; aucun repli vers C:")
    no_links(destination)
    destination.mkdir(parents=True, exist_ok=True)
    marker = destination / MARKER
    identity = project_id(root)
    if marker.exists():
        existing = read_json(marker)
        if not isinstance(existing, dict) or existing.get("format") != FORMAT or existing.get("source_id") != identity:
            raise BackupError("Ce dossier appartient à un autre projet ou son marqueur est invalide")
    else:
        # Ne jamais adopter silencieusement un dossier qui contient déjà des ZIP.
        if any(destination.glob("*/*/cinevault-*.zip")):
            raise BackupError("Archives préexistantes sans marqueur : vérification manuelle nécessaire")
        value = {"format": FORMAT, "version": VERSION, "source_id": identity,
                 "source_root": str(root), "created_at": datetime.now(timezone.utc).isoformat()}
        try:
            # Création exclusive : deux projets ne peuvent pas s'adopter le même dossier.
            with marker.open("xb") as handle:
                handle.write(json_bytes(value))
                handle.flush()
                os.fsync(handle.fileno())
        except FileExistsError:
            existing = read_json(marker)
            if not isinstance(existing, dict) or existing.get("format") != FORMAT or existing.get("source_id") != identity:
                raise BackupError("Destination adoptée simultanément par un autre projet")


@contextmanager
def file_lock(path: Path, parent: Path):
    within(path, parent, direct=True)
    with path.open("a+b") as handle:
        handle.seek(0, 2)
        if not handle.tell():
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
            raise BackupError("Une autre maintenance ou sauvegarde est déjà en cours") from exc
        try:
            yield
        finally:
            handle.seek(0)
            if os.name == "nt":
                import msvcrt
                msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)
            else:
                import fcntl
                fcntl.flock(handle.fileno(), fcntl.LOCK_UN)


def destination_lock(destination: Path):
    return file_lock(destination / ".cinevault-backup.lock", destination)


@contextmanager
def maintenance_lock(root: Path):
    logs = root / "logs"
    within(logs, root, direct=True)
    logs.mkdir(exist_ok=True)
    with file_lock(logs / ".cinevault_maintenance.lock", logs):
        yield


def safe_remove_stage(stage: Path, destination: Path) -> None:
    within(stage, destination, direct=True)
    if not stage.name.startswith(".cv-backup-stage-"):
        raise BackupError("Dossier temporaire non reconnu")
    if stage.exists():
        for directory, dirs, files in os.walk(stage, followlinks=False):
            for name in dirs + files:
                no_links(Path(directory) / name)
        shutil.rmtree(stage)


def snapshot_database(source: Path, target: Path, config: dict) -> dict:
    """Copie transactionnelle comprenant les écritures validées du WAL."""
    no_links(source)
    deadline = time.monotonic() + config["sqlite_timeout_seconds"]
    started = datetime.now(timezone.utc).isoformat()

    def progress(_status, _remaining, _total):
        if time.monotonic() > deadline:
            raise BackupError("Délai maximal de sauvegarde SQLite dépassé")

    with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True, timeout=5)) as src:
        with closing(sqlite3.connect(str(target), timeout=10)) as dst:
            src.backup(dst, pages=512, progress=progress, sleep=0.05)
    compacted = {}
    with closing(sqlite3.connect(str(target), timeout=10)) as db:
        db.execute("PRAGMA journal_mode=DELETE")
        tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if config["compact_rebuildable_tables"]:
            table = "images" if source.name == "movies.db" else "fingerprints" if source.name == "segments.db" else None
            if table and table in tables:
                compacted[table] = db.execute('SELECT COUNT(*) FROM "' + table + '"').fetchone()[0]
                db.execute('DELETE FROM "' + table + '"')
                if table == "images" and "movies" in tables:
                    columns = {row[1] for row in db.execute("PRAGMA table_info(movies)")}
                    if "images_cached" in columns:
                        db.execute("UPDATE movies SET images_cached=0")
                db.commit()
        db.execute("VACUUM")
        results = [row[0] for row in db.execute("PRAGMA integrity_check")]
        if results != ["ok"]:
            raise BackupError(f"Intégrité de l'instantané incorrecte : {source.name}")
    return {"snapshot_started_at": started, "snapshot_finished_at": datetime.now(timezone.utc).isoformat(),
            "source_bytes": source.stat().st_size, "snapshot_bytes": target.stat().st_size,
            "copy_only_emptied_tables": compacted, "integrity_check": "ok"}


def environment_snapshot() -> dict:
    """Valeurs privées archivées, jamais écrites dans les rapports de console."""
    def selected(name):
        return (name.startswith(("CV_", "CINEVAULT_", "SPOTIFY_", "SHAZAM_")) or name == "PORT")
    result = {"process": {k: v for k, v in os.environ.items() if selected(k)}, "windows": {}}
    if os.name == "nt":
        import winreg
        for label, hive, key in (("user", winreg.HKEY_CURRENT_USER, "Environment"),
                                 ("machine", winreg.HKEY_LOCAL_MACHINE,
                                  r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment")):
            values = {}
            try:
                with winreg.OpenKey(hive, key) as handle:
                    index = 0
                    while True:
                        try:
                            name, value, kind = winreg.EnumValue(handle, index)
                        except OSError:
                            break
                        index += 1
                        if selected(name) and isinstance(value, str):
                            values[name] = {"value": value, "registry_type": kind}
            except OSError:
                pass
            result["windows"][label] = values
    return result


def add_file(archive: zipfile.ZipFile, source: Path, name: str, kind: str) -> dict:
    no_links(source)
    before = source.stat()
    h, size = hashlib.sha256(), 0
    with source.open("rb") as reader, archive.open(name, "w", force_zip64=True) as writer:
        for block in iter(lambda: reader.read(CHUNK), b""):
            writer.write(block)
            h.update(block)
            size += len(block)
    after = source.stat()
    if before.st_size != after.st_size or before.st_mtime_ns != after.st_mtime_ns or size != before.st_size:
        raise BackupError(f"Fichier modifié pendant sa copie ; sauvegarde non publiée : {name}")
    return {"path": name, "kind": kind, "bytes": size, "sha256": h.hexdigest()}


def add_bytes(archive: zipfile.ZipFile, name: str, payload: bytes, kind: str) -> dict:
    archive.writestr(name, payload)
    return {"path": name, "kind": kind, "bytes": len(payload), "sha256": hashlib.sha256(payload).hexdigest()}


def valid_member(name: str) -> bool:
    if not isinstance(name, str):
        return False
    path = PurePosixPath(name)
    reserved = {"CON", "PRN", "AUX", "NUL", *(f"COM{i}" for i in range(1, 10)),
                *(f"LPT{i}" for i in range(1, 10))}
    return bool(name and "\\" not in name and ":" not in name and not path.is_absolute()
                and all(part not in {"", ".", ".."} and not part.endswith((" ", "."))
                        and part.split(".", 1)[0].upper() not in reserved
                        for part in name.split("/")))


def verify_archive(path: Path, *, source_id=None, require_sidecar=True, deep=True) -> dict:
    path = path.absolute()
    no_links(path)
    digest = sha256_file(path)
    sidecar = path.with_name(path.name + ".sha256.json")
    if require_sidecar:
        no_links(sidecar)
        record = read_json(sidecar)
        if not isinstance(record, dict):
            raise BackupError("Fichier de vérification invalide")
        if record.get("sha256") != digest or record.get("bytes") != path.stat().st_size:
            raise BackupError("Empreinte de l'archive incorrecte")
        if record.get("format") != FORMAT or record.get("version") != VERSION:
            raise BackupError("Fichier de vérification inconnu")
    with zipfile.ZipFile(path) as archive:
        infos = archive.infolist()
        names = [item.filename for item in infos]
        if len(names) != len({name.casefold() for name in names}) or any(not valid_member(name) for name in names):
            raise BackupError("Chemins ZIP invalides ou doublons")
        if MANIFEST not in names or archive.getinfo(MANIFEST).file_size > 16 * 1024 * 1024:
            raise BackupError("Manifeste absent ou invalide")
        manifest = json.loads(archive.read(MANIFEST).decode("utf-8"))
        if (not isinstance(manifest, dict) or manifest.get("format") != FORMAT or manifest.get("version") != VERSION
                or manifest.get("status") != "complete"
                or (source_id and manifest.get("source_id") != source_id)):
            raise BackupError("Cette archive n'appartient pas au projet attendu")
        if not re.fullmatch(r"[0-9a-f]{64}", str(manifest.get("source_id", ""))):
            raise BackupError("Identité du projet invalide")
        if not isinstance(manifest.get("created_at"), str):
            raise BackupError("Horodatage de sauvegarde invalide")
        created = datetime.fromisoformat(manifest["created_at"])
        if created.tzinfo is None:
            raise BackupError("Horodatage de sauvegarde invalide")
        entries = manifest.get("files", [])
        if (not isinstance(entries, list) or any(not isinstance(item, dict) or not valid_member(item.get("path", ""))
                or type(item.get("bytes")) is not int or not 0 <= item["bytes"] <= MAX_EXPANDED_BYTES
                or not isinstance(item.get("sha256"), str)
                or not re.fullmatch(r"[0-9a-f]{64}", item.get("sha256", "")) for item in entries)
                or len({item["path"] for item in entries}) != len(entries)
                or set(names) != {MANIFEST, *(item["path"] for item in entries)}):
            raise BackupError("Inventaire de l'archive incorrect")
        total = sum(item["bytes"] for item in entries)
        if total > MAX_EXPANDED_BYTES or any(archive.getinfo(item["path"]).file_size != item["bytes"] for item in entries):
            raise BackupError("Taille décompressée invalide ou supérieure au plafond de sécurité de 16 Gio")
        largest_db = max((item["bytes"] for item in entries if item["kind"] == "database"), default=0)
        if deep and shutil.disk_usage(path.parent).free < largest_db + VERIFY_RESERVE:
            raise BackupError("Espace insuffisant pour vérifier les bases sans risque")
        for item in entries:
            h, size = hashlib.sha256(), 0
            with archive.open(item["path"]) as stream:
                for block in iter(lambda: stream.read(CHUNK), b""):
                    h.update(block)
                    size += len(block)
                    if size > item["bytes"]:
                        raise BackupError("Taille ZIP supérieure à celle annoncée")
            if h.hexdigest() != item["sha256"] or size != item["bytes"]:
                raise BackupError(f"Fichier endommagé dans l'archive : {item['path']}")
            if deep and item["kind"] == "database":
                # Dossier unique à côté du ZIP, jamais les bases de l'application.
                stage = path.parent / (".verify-db-" + uuid.uuid4().hex)
                within(stage, path.parent, direct=True)
                try:
                    with stage.open("xb") as dest, archive.open(item["path"]) as src:
                        shutil.copyfileobj(src, dest, CHUNK)
                    with closing(sqlite3.connect(stage.as_uri() + "?mode=ro", uri=True)) as db:
                        if [r[0] for r in db.execute("PRAGMA integrity_check")] != ["ok"]:
                            raise BackupError("Base restaurée non intègre")
                finally:
                    if stage.exists():
                        within(stage, path.parent, direct=True).unlink()
    if require_sidecar and (record.get("source_id") != manifest.get("source_id")
                            or record.get("created_at") != manifest.get("created_at")):
        raise BackupError("Manifeste et fichier de vérification incohérents")
    return {"ok": True, "archive": str(path), "bytes": path.stat().st_size,
            "sha256": digest, "source_id": manifest["source_id"],
            "created_at": manifest["created_at"], "files": len(entries),
            "expanded_bytes": total, "database_integrity_checked": bool(deep), "manifest": manifest}


def create_backup(root: Path, config: dict, *, now=None, prune=False, once_per_week=False) -> dict:
    root, destination = resolve_roots(root, config)
    estimate = plan(root, config)
    if not estimate["destination_available"]:
        raise BackupError("Le lecteur de sauvegarde est indisponible ; aucune donnée supprimée")
    ensure_destination(root, destination)
    with maintenance_lock(root), destination_lock(destination):
        now = now or datetime.now().astimezone()
        created = now.astimezone(timezone.utc).isoformat()
        week = now.isocalendar()
        folder = destination / now.strftime("%Y-%m") / f"Semaine-{week.year}-W{week.week:02d}"
        within(folder, destination)
        if once_per_week and not prune and folder.is_dir():
            for previous in sorted(folder.glob("cinevault-*.zip"), reverse=True):
                if not ARCHIVE_RE.fullmatch(previous.name):
                    continue
                try:
                    checked = verify_archive(previous, source_id=project_id(root), deep=False)
                except (BackupError, OSError, ValueError, KeyError, zipfile.BadZipFile):
                    continue
                age = (now.astimezone(timezone.utc) - datetime.fromisoformat(checked["created_at"])).total_seconds()
                if (0 <= age <= 86400 and checked["manifest"].get("local_month") == now.strftime("%Y-%m")
                        and checked["manifest"].get("iso_week") == f"{week.year}-W{week.week:02d}"):
                    return {"ok": True, "archive": str(previous), "bytes": checked["bytes"],
                            "sha256": checked["sha256"], "created_at": checked["created_at"],
                            "verified": True, "already_completed_this_week": True}
        if shutil.disk_usage(destination).free < estimate["required_free_bytes"]:
            raise BackupError("Espace de sécurité insuffisant sur le lecteur de sauvegarde")
        folder.mkdir(parents=True, exist_ok=True)
        name = now.astimezone(timezone.utc).strftime("cinevault-%Y%m%dT%H%M%SZ-") + uuid.uuid4().hex[:8] + ".zip"
        final = folder / name
        temporary = folder / (name + ".partial")
        stage = destination / (".cv-backup-stage-" + uuid.uuid4().hex)
        within(stage, destination, direct=True)
        stage.mkdir()
        try:
            files, databases = [], {}
            with zipfile.ZipFile(temporary, "x", compression=zipfile.ZIP_DEFLATED,
                                 compresslevel=config["compression_level"], allowZip64=True) as archive:
                for item in estimate["files"]:
                    source = root / item["path"]
                    within(source, root)
                    if item["kind"] == "database":
                        snapshot = stage / "snapshot.db"
                        databases[item["path"]] = snapshot_database(source, snapshot, config)
                        files.append(add_file(archive, snapshot, item["path"], item["kind"]))
                        within(snapshot, stage, direct=True).unlink()
                    else:
                        files.append(add_file(archive, source, item["path"], item["kind"]))
                    if archive.fp.tell() > config["max_archive_mb"] * 1024 ** 2:
                        raise BackupError("Archive trop volumineuse ; augmentez max_archive_mb après contrôle")
                files.append(add_bytes(archive, "restauration/environnement-prive.json",
                                       json_bytes(environment_snapshot()), "private_config"))
                instructions = ("CinéVault — restauration\n\n"
                    "Cette archive contient des informations privées (comptes, clés, configuration).\n"
                    "Vérifier puis extraire avec tools/cinevault_backup.py restore vers un NOUVEAU dossier.\n"
                    "Arrêter le serveur seulement au moment d'une restauration réelle des bases.\n"
                    "Ne jamais remplacer une DB ouverte, ni réutiliser ses anciens fichiers -wal/-shm.\n"
                    "Les images de catalogue et empreintes audio se reconstruisent ; les médias originaux,\n"
                    "les dépendances Python/Node/Flutter, ffmpeg et l'historique Git ne sont pas inclus.\n"
                    "Les instantanés SQLite sont intègres séparément ; le serveur reste en service.\n"
                    "Les préférences uniquement enregistrées sur les appareils clients restent sur ces appareils.\n"
                    "Réinstaller les dépendances depuis les manifestes et rétablir les chemins des médias.\n"
                    "Le fichier environnement-prive.json est informatif ; il ne s'applique pas automatiquement.\n")
                files.append(add_bytes(archive, "restauration/LISEZ-MOI.txt", instructions.encode("utf-8"), "instructions"))
                manifest = {"format": FORMAT, "version": VERSION, "status": "complete", "source_id": project_id(root),
                            "source_root": str(root), "created_at": created, "local_month": now.strftime("%Y-%m"),
                            "iso_week": f"{week.year}-W{week.week:02d}", "files": files,
                            "databases": databases, "excluded": estimate["excluded"]}
                archive.writestr(MANIFEST, json_bytes(manifest))
            if temporary.stat().st_size > config["max_archive_mb"] * 1024 ** 2:
                raise BackupError("Archive trop volumineuse ; sauvegarde non publiée")
            checked = verify_archive(temporary, source_id=project_id(root), require_sidecar=False, deep=True)
            with temporary.open("r+b") as handle:
                os.fsync(handle.fileno())
            no_links(final)
            if final.exists():
                raise BackupError("Nom d'archive déjà présent ; aucun écrasement")
            os.replace(temporary, final)
            record = {key: checked[key] for key in ("bytes", "sha256", "source_id", "created_at")}
            record.update(format=FORMAT, version=VERSION, archive=final.name)
            atomic_json(final.with_name(final.name + ".sha256.json"), record)
            result = {"ok": True, "archive": str(final), "bytes": record["bytes"],
                      "sha256": record["sha256"], "files": len(files), "databases": databases,
                      "created_at": created, "verified": True}
            if prune:
                result["retention"] = prune_archives(root, config, now=now, after_backup=final, apply=True,
                                                      lock_held=True)
            return result
        finally:
            if temporary.exists():
                within(temporary, folder, direct=True).unlink()
            safe_remove_stage(stage, destination)


def managed_archives(root: Path, destination: Path) -> tuple[list[dict], list[dict]]:
    valid, ignored = [], []
    for month in sorted(destination.iterdir()):
        if not MONTH_RE.fullmatch(month.name) or not month.is_dir():
            continue
        no_links(month)
        for week in sorted(month.iterdir()):
            if not WEEK_RE.fullmatch(week.name) or not week.is_dir():
                continue
            no_links(week)
            for path in sorted(week.glob("*.zip")):
                if not ARCHIVE_RE.fullmatch(path.name):
                    continue
                try:
                    within(path, destination)
                    checked = verify_archive(path, source_id=project_id(root), deep=False)
                    manifest = checked.pop("manifest")
                    if (manifest.get("local_month") != month.name
                            or "Semaine-" + manifest.get("iso_week", "") != week.name):
                        raise BackupError("Classement du manifeste incohérent")
                    valid.append(dict(checked, month=month.name))
                except (BackupError, OSError, ValueError, KeyError, zipfile.BadZipFile) as exc:
                    ignored.append({"archive": str(path), "reason": type(exc).__name__})
    return valid, ignored


def prune_archives(root: Path, config: dict, *, now=None, after_backup=None, apply=False,
                   lock_held=False) -> dict:
    root, destination = resolve_roots(root, config)
    if not destination.exists():
        return {"ok": True, "dry_run": not apply, "deleted": [], "would_delete": [], "ignored": []}
    no_links(destination)
    marker = read_json(destination / MARKER)
    if not isinstance(marker, dict) or marker.get("format") != FORMAT or marker.get("source_id") != project_id(root):
        raise BackupError("Rotation refusée : marqueur de projet incorrect")
    if not lock_held:
        with destination_lock(destination):
            return prune_archives(root, config, now=now, after_backup=after_backup,
                                  apply=apply, lock_held=True)
    now = now or datetime.now().astimezone()
    valid, ignored = managed_archives(root, destination)
    valid.sort(key=lambda item: item["created_at"], reverse=True)
    protected = {item["archive"] for item in valid[:2]}
    if apply:
        if after_backup is None:
            raise BackupError("Rotation réelle autorisée seulement après backup --apply --prune")
        after_backup = within(Path(after_backup), destination)
        known = next((item for item in valid if item["archive"] == str(after_backup)), None)
        if not known or known["archive"] not in protected:
            raise BackupError("La nouvelle sauvegarde vérifiée manque ; aucune suppression")
        age = (datetime.now(timezone.utc) - datetime.fromisoformat(known["created_at"])).total_seconds()
        if not -300 <= age <= 86400:
            raise BackupError("La sauvegarde doit venir de réussir avant une rotation")
    counts, candidates = {}, []
    current = now.strftime("%Y-%m")
    for item in valid:
        month = item["month"]
        counts[month] = counts.get(month, 0) + 1
        if month < current and counts[month] > config["keep_per_past_month"] and item["archive"] not in protected:
            candidates.append(item)
    deleted = []
    for item in candidates:
        if apply:
            path = within(Path(item["archive"]), destination)
            # Revalider juste avant de supprimer ce fichier précis et son contrôle.
            checked = verify_archive(path, source_id=project_id(root), deep=False)
            if checked["sha256"] != item["sha256"]:
                raise BackupError("Archive modifiée pendant la rotation")
            sidecar = within(path.with_name(path.name + ".sha256.json"), destination)
            path.unlink()
            sidecar.unlink()
            deleted.append(item["archive"])
    return {"ok": True, "dry_run": not apply, "kept": len(valid) - len(candidates), "ignored": ignored,
            "would_delete": [item["archive"] for item in candidates], "deleted": deleted,
            "reclaimed_bytes": sum(i["bytes"] for i in candidates) if apply else 0,
            "policy": "all current month; last 2 per past month; at least 2 globally"}


def restore_archive(path: Path, target: Path) -> dict:
    target = target.absolute()
    no_links(target)
    if target.exists():
        raise BackupError("La restauration exige un nouveau dossier inexistant ; aucun écrasement")
    checked = verify_archive(path, deep=True)
    existing = target.parent
    while not existing.exists() and existing != existing.parent:
        existing = existing.parent
    if shutil.disk_usage(existing).free < checked["expanded_bytes"] + VERIFY_RESERVE:
        raise BackupError("Espace insuffisant pour la restauration ; aucun dossier créé")
    target.mkdir(parents=True, exist_ok=False)
    incomplete = target / ".cinevault-restauration-incomplete"
    incomplete.write_text("Extraction en cours : ne pas utiliser ce dossier avant sa vérification finale.\n", encoding="utf-8")
    with zipfile.ZipFile(path) as archive:
        for item in checked["manifest"]["files"]:
            destination = target.joinpath(*PurePosixPath(item["path"]).parts)
            within(destination, target)
            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(item["path"]) as src, destination.open("xb") as dst:
                shutil.copyfileobj(src, dst, CHUNK)
        atomic_json(target / MANIFEST, checked["manifest"])
    within(incomplete, target, direct=True).unlink()
    return {"ok": True, "restored_to": str(target), "files": checked["files"], "verified": True,
            "live_project_modified": False}


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project-root", type=Path, default=DEFAULT_ROOT)
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    parser.add_argument("--destination", type=Path, help="Autre dossier absolu, hors projet")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("plan", help="Inventaire et estimation, aucune écriture")
    backup = sub.add_parser("backup", help="Créer une sauvegarde vérifiée")
    backup.add_argument("--apply", action="store_true")
    backup.add_argument("--prune", action="store_true", help="Rotation sûre après réussite du nouveau ZIP")
    backup.add_argument("--once-per-week", action="store_true", help="Éviter les doublons des relances rapprochées : ZIP vérifié de moins de 24 h, même semaine")
    prune = sub.add_parser("prune", help="Prévisualiser la rotation (réelle via backup --prune)")
    prune.add_argument("--apply", action="store_true")
    verify = sub.add_parser("verify", help="Vérifier SHA, contenu et intégrité des DB")
    verify.add_argument("archive", type=Path)
    restore = sub.add_parser("restore", help="Extraire vers un nouveau dossier, sans écrasement")
    restore.add_argument("archive", type=Path)
    restore.add_argument("--to", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        config = load_config(args.config, destination=args.destination)
        if args.command == "plan" or (args.command == "backup" and not args.apply):
            result = plan(args.project_root, config)
        elif args.command == "backup":
            result = create_backup(args.project_root, config, prune=args.prune, once_per_week=args.once_per_week)
        elif args.command == "prune":
            result = prune_archives(args.project_root, config, apply=args.apply)
        elif args.command == "verify":
            result = verify_archive(args.archive)
            result.pop("manifest", None)
        else:
            result = restore_archive(args.archive, args.to)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0
    except (BackupError, OSError, ValueError, KeyError, sqlite3.Error, zipfile.BadZipFile) as exc:
        # Aucun contenu de fichier / valeur privée dans le rapport d'erreur.
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
