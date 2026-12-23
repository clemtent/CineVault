"""Server-owned schedules; the same journals and gates are used by Windows tasks.

Importing this module starts nothing. The server calls start() after bootstrap;
only the existing maintenance runner performs backups or cache/file cleanup.
"""
from __future__ import annotations

from contextlib import contextmanager
import datetime as dt
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import threading
import uuid

MODES = ("monthly", "weekly", "hls")
RETRY_SECONDS = 30 * 60
HLS_SECONDS = 2 * 3600
_instances = {}
_instances_lock = threading.Lock()


class MaintenanceError(RuntimeError):
    pass


class Busy(MaintenanceError):
    pass


def _safe(path: Path) -> None:
    for part in (path, *path.parents):
        try:
            info = part.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & 0x400:
            raise MaintenanceError(f"Maintenance: lien ou jonction refuse: {part}")


def folder(root: Path) -> Path:
    root = Path(os.path.abspath(root))
    target = root / "logs" / "maintenance"
    _safe(root)
    _safe(target)
    target.mkdir(parents=True, exist_ok=True)
    _safe(target)
    return target


def atomic_json(path: Path, value: dict) -> None:
    _safe(path)
    temporary = path.with_name(path.name + ".tmp-" + uuid.uuid4().hex)
    try:
        with temporary.open("x", encoding="utf-8", newline="\n") as stream:
            json.dump(value, stream, ensure_ascii=False, indent=2)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        _safe(path)
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


@contextmanager
def gate(root: Path, family: str):
    if family not in ("backups", "hls", "supervisor"):
        raise ValueError("Unknown maintenance gate")
    path = folder(root) / (".schedule-" + family + ".lock")
    _safe(path)
    with path.open("a+b") as stream:
        stream.seek(0, 2)
        if not stream.tell():
            stream.write(b"0")
            stream.flush()
        stream.seek(0)
        try:
            if os.name == "nt":
                import msvcrt
                msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(stream.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as error:
            raise Busy("Une execution de cette maintenance est deja active") from error
        try:
            yield
        finally:
            stream.seek(0)
            if os.name == "nt":
                msvcrt.locking(stream.fileno(), msvcrt.LK_UNLCK, 1)
            else:
                fcntl.flock(stream.fileno(), fcntl.LOCK_UN)


def _read(path: Path) -> dict:
    _safe(path)
    try:
        if path.stat().st_size > 1024 * 1024:
            return {}
        value = json.loads(path.read_text(encoding="utf-8"))
        return value if isinstance(value, dict) else {}
    except (FileNotFoundError, ValueError, UnicodeError):
        return {}


def _stamp(value):
    try:
        result = dt.datetime.fromisoformat(value)
        return result if result.tzinfo is not None else None
    except (ValueError, TypeError):
        return None


def slot(mode: str, now: dt.datetime) -> str:
    """Calendar jobs use the same Windows local wall time as the native tasks."""
    if now.tzinfo is None:
        raise ValueError("An aware local datetime is required")
    if mode == "hls":
        return str(int(now.timestamp()) // HLS_SECONDS)
    if mode == "weekly":
        date = now.date() - dt.timedelta(days=(now.weekday() - 6) % 7)
        if date == now.date() and now.time().replace(tzinfo=None) < dt.time(3):
            date -= dt.timedelta(days=7)
        return date.isoformat()
    if mode == "monthly":
        date = now.date().replace(day=1)
        if now.day == 1 and now.time().replace(tzinfo=None) < dt.time(4):
            date = (date - dt.timedelta(days=1)).replace(day=1)
        return date.strftime("%Y-%m")
    raise ValueError("Unknown maintenance mode")


def _backup_step(report: dict) -> dict | None:
    for step in report.get("steps", []):
        if step.get("tool") != "cinevault_backup.py" or step.get("exit_code", 0) != 0:
            continue
        payload = step.get("report")
        if not isinstance(payload, dict):
            try:
                payload = json.loads(step.get("output", ""))
            except (TypeError, ValueError):
                continue
        if payload.get("ok") is True and payload.get("verified") is True:
            return payload
    return None


def state(root: Path, mode: str, now: dt.datetime) -> dict:
    if mode not in MODES:
        raise ValueError("Unknown maintenance mode")
    logs = Path(root) / "logs" / "maintenance"
    journal = _read(logs / (mode + "-schedule.json"))
    if journal.get("version") == 1 and journal.get("mode") == mode:
        return journal
    result = {"version": 1, "mode": mode}
    # Existing successful native-task reports are durable evidence too. A monthly
    # verified backup also fulfils that week's backup, avoiding a duplicate on boot.
    reports = [_read(logs / (mode + "-last.json"))]
    if mode == "weekly":
        reports.append(_read(logs / "monthly-last.json"))
    valid = []
    for previous in reports:
        finished = _stamp(previous.get("finished"))
        if previous.get("ok") is not True or finished is None or finished.timestamp() > now.timestamp() + 300:
            continue
        if mode != "hls" and not _backup_step(previous):
            continue
        valid.append(finished)
    if valid:
        finished = max(valid)
        result.update(last_success=finished.isoformat(), success_slot=slot(mode, finished), adopted_report=True)
    return result


def due(root: Path, mode: str, now: dt.datetime) -> dict:
    current = state(root, mode, now)
    wanted = slot(mode, now)
    success = _stamp(current.get("last_success"))
    age = now.timestamp() - success.timestamp() if success else None
    completed = (age is not None and -300 <= age < HLS_SECONDS) if mode == "hls" else (
        age is not None and age >= -300 and current.get("success_slot") == wanted)
    if completed:
        return {"due": False, "reason": "already_complete", "slot": wanted, "state": current}
    attempted = _stamp(current.get("last_attempt"))
    if attempted and 0 <= now.timestamp() - attempted.timestamp() < RETRY_SECONDS:
        return {"due": False, "reason": "retry_backoff", "slot": wanted, "state": current}
    return {"due": True, "reason": "due", "slot": wanted, "state": current}


class Job:
    def __init__(self, root, mode, wanted, current):
        self.root, self.mode, self.slot, self.state = root, mode, wanted, current
        self.path = folder(root) / (mode + "-schedule.json")

    def checkpoint(self, value: dict) -> None:
        self.state["checkpoint"] = {"slot": self.slot, **value}
        atomic_json(self.path, self.state)


def run_job(root: Path, mode: str, action, *, force=False, now=None) -> dict:
    fixed_clock = now is not None
    now = now or dt.datetime.now().astimezone()
    if mode not in MODES:
        raise ValueError("Unknown maintenance mode")
    try:
        with gate(root, "hls" if mode == "hls" else "backups"):
            check = due(root, mode, now)
            if not check["due"] and not force:
                return {"ok": check["reason"] == "already_complete", "mode": mode, "skipped": check["reason"], "schedule_slot": check["slot"]}
            current = check["state"]
            current.update(version=1, mode=mode, last_attempt=now.isoformat(), attempt_slot=check["slot"])
            job = Job(root, mode, check["slot"], current)
            atomic_json(job.path, current)
            try:
                result = action(job)
                if not isinstance(result, dict):
                    raise MaintenanceError("Maintenance returned an invalid report")
            except Exception as error:
                result = {"ok": False, "error": f"{type(error).__name__}: {error}"}
            result.update(mode=mode, schedule_slot=check["slot"])
            finished = now if fixed_clock else dt.datetime.now().astimezone()
            if result.get("ok") is True:
                current.update(last_success=finished.isoformat(), success_slot=check["slot"])
                current.pop("checkpoint", None)
                current.pop("last_error", None)
            else:
                current["last_error"] = str(result.get("error", "Maintenance failed"))[:4000]
            current["last_finished"] = finished.isoformat()
            atomic_json(job.path, current)
            return result
    except Busy:
        return {"ok": True, "mode": mode, "skipped": "busy"}


class Supervisor:
    def __init__(self, root: Path, logger=print, *, interval=60, startup_delay=180):
        self.root = Path(root).resolve()
        self.logger, self.interval, self.startup_delay = logger, interval, startup_delay
        self.stop_event = threading.Event()
        self.jobs, self.results = {}, {}
        self.lock = threading.Lock()
        self.thread = threading.Thread(target=self._loop, daemon=True, name="cv-maintenance")

    def _execute(self, mode):
        command = [sys.executable, "-X", "utf8", str(self.root / "tools/cinevault_maintenance.py"), mode, "--apply"]
        try:
            completed = subprocess.run(command, cwd=self.root, capture_output=True, text=True, encoding="utf-8", errors="replace",
                                       timeout=31 * 60 if mode == "hls" else 8 * 3600,
                                       creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
                                       env={**os.environ, "PYTHONUTF8": "1"})
            payload = json.loads(completed.stdout)
            if not isinstance(payload, dict):
                raise MaintenanceError("Invalid runner report")
            summary = {"ok": completed.returncode == 0 and payload.get("ok") is True,
                       "finished": dt.datetime.now().astimezone().isoformat(), "skipped": payload.get("skipped")}
            if not summary["ok"]:
                summary["error"] = str(payload.get("error") or payload.get("skipped") or completed.stderr)[-2000:]
        except Exception as error:
            summary = {"ok": False, "error": f"{type(error).__name__}: {error}", "finished": dt.datetime.now().astimezone().isoformat()}
        with self.lock:
            self.results[mode] = summary
        if not summary["ok"]:
            self.logger(f"[maintenance] {mode}: {summary.get('error', 'echec')}")

    def tick(self, now=None):
        now = now or dt.datetime.now().astimezone()
        schedule = {}
        for mode in MODES:
            try:
                check = due(self.root, mode, now)
                schedule[mode] = {key: check[key] for key in ("due", "reason", "slot")}
                with self.lock:
                    running = self.jobs.get(mode)
                    if check["due"] and not (running and running.is_alive()):
                        worker = threading.Thread(target=self._execute, args=(mode,), daemon=True, name="cv-maintenance-" + mode)
                        self.jobs[mode] = worker
                        worker.start()
            except Exception as error:
                schedule[mode] = {"due": False, "error": str(error)[:2000]}
        with self.lock:
            status = {"version": 1, "at": now.isoformat(), "pid": os.getpid(), "schedule": schedule,
                      "running": [mode for mode, worker in self.jobs.items() if worker.is_alive()], "results": dict(self.results)}
        atomic_json(folder(self.root) / "server-last.json", status)
        return status

    def _loop(self):
        try:
            with gate(self.root, "supervisor"):
                if self.stop_event.wait(self.startup_delay):
                    return
                self.logger("[maintenance] sauvegardes, tri mensuel et cache supervises par le serveur")
                while not self.stop_event.is_set():
                    try:
                        self.tick()
                    except Exception as error:
                        self.logger(f"[maintenance] superviseur: {error}")
                    self.stop_event.wait(self.interval)
        except Busy:
            self.logger("[maintenance] un autre superviseur du meme projet est deja actif")
        except Exception as error:
            self.logger(f"[maintenance] demarrage differe: {error}")


def start(root: Path, logger=print) -> Supervisor:
    key = os.path.normcase(str(Path(root).resolve()))
    with _instances_lock:
        previous = _instances.get(key)
        if previous is not None and previous.thread.is_alive():
            return previous
        current = Supervisor(Path(root), logger)
        _instances[key] = current
        current.thread.start()
        return current
