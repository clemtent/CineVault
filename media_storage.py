"""Métadonnées de stockage bornées : un partage lent ne retient pas les workers HTTP.

Les appels Windows de résolution/stat/lecture peuvent dépasser les délais réseau.
Ils tournent dans quatre processus ordinaires et deux places réservées à la lecture.
Chaque disque/partage est isolé ; aucun import du serveur ni écriture dans les médias.
"""
from __future__ import annotations

from collections import OrderedDict
from contextvars import ContextVar
import errno
import json
import ntpath
import os
from pathlib import Path
import shutil
import stat as stat_modes
import subprocess
import sys
import threading
import time
from types import SimpleNamespace


class Unavailable(OSError):
    retry_after = 3

    def __init__(self, message="Le stockage répond trop lentement. Réessaie dans quelques secondes."):
        super().__init__(errno.ETIMEDOUT, message)


class Busy(Unavailable):
    retry_after = 1


class ProbeTimeout(Unavailable):
    pass


_lock = threading.Lock()
_capacity_changed = threading.Condition(_lock)
_playback_priority = ContextVar('cv_storage_playback', default=False)
_reservations = {}
_tickets = {}
_quarantined = set()
_processes = set()
_flights = {}
_cache = OrderedDict()
_last_stat = OrderedDict()
_cooldown = {}
_TTL = {"realpath": 300.0, "stat": 5.0, "readable": 60.0, "subtitle_files": 30.0, "directory": 5.0}
_MAX_CACHE = 8192


def status():
    with _lock:
        return {"active": len(_processes), "limit": 6, "reserved_playback": 2,
                "volumes_busy": len({v for v, _ in _reservations.values()}),
                "quarantined": len(_quarantined), "cached": len(_cache),
                "inflight": len(_flights), "timeout": _TIMEOUT,
                "cooldown_shares": sum(t > time.monotonic() for t in _cooldown.values())}

try:
    _TIMEOUT = max(.2, min(5., float(os.environ.get("CV_STORAGE_TIMEOUT", "2"))))
except ValueError:
    _TIMEOUT = 2.


def _share(path):
    text = str(path).replace("/", "\\")
    if text.startswith("\\\\"):
        parts = text[2:].split("\\")
        if len(parts) >= 2:
            return "\\\\" + parts[0].casefold() + "\\" + parts[1].casefold()
    return ""


def set_playback_priority(active):
    """Priorité locale à la requête ; les threads de fond ne l'héritent pas."""
    _playback_priority.set(bool(active))


def _volume(path):
    return _share(path) or ntpath.splitdrive(str(path))[0].casefold() or '/'


def _release_ticket(ticket):
    with _capacity_changed:
        _reservations.pop(ticket, None)
        _quarantined.discard(ticket)
        _capacity_changed.notify_all()


def _admit(path):
    """Un partage bloqué ne prend pas toutes les places, même après kill() différé."""
    volume = _volume(path)
    priority = _playback_priority.get()
    deadline = time.monotonic() + (.75 if priority else .35)
    while True:
        _reap()
        with _capacity_changed:
            entries = list(_reservations.values())
            if any(_reservations[t][0] == volume for t in _quarantined if t in _reservations):
                raise Unavailable()
            ordinary = sum(not p for _, p in entries)
            if (len(entries) < (6 if priority else 4) and
                    (priority or ordinary < 4) and
                    sum(v == volume for v, _ in entries) < (3 if priority else 2)):
                ticket = object()
                _reservations[ticket] = (volume, priority)
                return ticket
            left = deadline - time.monotonic()
            if left <= 0:
                raise Busy("Le stockage est déjà en vérification. Réessaie dans une seconde.")
            _capacity_changed.wait(min(left, .05))


def _reap():
    # Un appel noyau peut différer TerminateProcess : sa place reste réservée
    # jusqu'à sa vraie sortie, au lieu d'accumuler des enfants bloqués.
    pipes_to_close = []
    with _capacity_changed:
        for process in list(_processes):
            if process.poll() is not None:
                _processes.remove(process)
                ticket = _tickets.pop(process)
                abandoned = ticket in _quarantined
                _reservations.pop(ticket, None)
                _quarantined.discard(ticket)
                _capacity_changed.notify_all()
                if abandoned:
                    pipes_to_close.extend((process.stdin, process.stdout))
    # Le propriétaire de communicate() ferme lui-même ses tubes normaux ; aucun
    # autre thread ne doit fermer son stdout avant la récupération du JSON.
    for pipe in pipes_to_close:
        if pipe is not None:
            try:
                pipe.close()
            except (OSError, ValueError):
                pass


def _run(operation, path, timeout, parameters=None):
    ticket = _admit(path)
    process = None
    try:
        process = subprocess.Popen(
            [sys.executable, "-u", str(Path(__file__).absolute()), "--storage-worker"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, encoding="utf-8", errors="replace",
            creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
        with _lock:
            _processes.add(process)
            _tickets[process] = ticket
        payload = json.dumps({"operation": operation, "path": str(path),"parameters":parameters or {}}, ensure_ascii=True)
        try:
            output, _ = process.communicate(payload + "\n", timeout=timeout)
        except subprocess.TimeoutExpired:
            with _lock:
                if ticket in _reservations:
                    _quarantined.add(ticket)
            try:
                process.kill()
            except OSError:
                pass
            # Ne jamais faire communicate()/wait() sans délai après kill().
            try:
                process.wait(timeout=.15)
            except subprocess.TimeoutExpired:
                pass
            timeout_error = ProbeTimeout if operation == 'volume_usage' else Unavailable
            raise timeout_error() from None
        if process.returncode or len(output) > (4 * 1024**2 if operation == 'directory' else 1024 * 1024):
            raise Unavailable("La vérification du stockage a échoué temporairement.")
        result = json.loads(output)
        if "error" in result:
            raise OSError(result.get("errno") or errno.EIO, result["error"], str(path))
        return result["value"]
    finally:
        if process is None:
            _release_ticket(ticket)
        else:
            _reap()
            if process.poll() is not None:
                for pipe in (process.stdin, process.stdout):
                    if pipe:
                        try:
                            pipe.close()
                        except (OSError, ValueError):
                            pass


def _raise_copy(error):
    # Une exception conservée ne doit pas accumuler les traces des requêtes HTTP.
    if isinstance(error, Unavailable):
        raise type(error)(error.strerror) from None
    if isinstance(error, OSError):
        raise OSError(error.errno, error.strerror, error.filename) from None
    raise Unavailable("La vérification du stockage a échoué temporairement.") from None


def _call(operation, path, timeout=None, parameters=None):
    path = str(path)
    key = (operation, path) if not parameters else (operation,path,json.dumps(parameters,sort_keys=True))
    timeout = _TIMEOUT if timeout is None else max(.05, min(_TIMEOUT, float(timeout)))
    now = time.monotonic()
    share = _share(path)
    with _lock:
        hit = _cache.get(key)
        # Une lecture active réutilise 30 s un stat réussi ; les tâches de fond
        # gardent leur fraîcheur habituelle de 5 s. Aucun cache d'erreur prolongé.
        playback_grace = 25. if operation == 'stat' and _playback_priority.get() and hit and hit[2] is None else 0.
        if hit and now < hit[0] + playback_grace:
            _cache.move_to_end(key)
            if hit[2] is not None:
                _raise_copy(hit[2])
            return hit[1]
        if share and now < _cooldown.get(share, 0):
            raise Unavailable()
        flight = _flights.get(key)
        owner = flight is None
        if owner:
            flight = {"event": threading.Event(), "value": None, "error": None}
            _flights[key] = flight
    if not owner:
        if not flight["event"].wait(timeout + .2):
            raise Unavailable()
        if flight["error"] is not None:
            _raise_copy(flight["error"])
        return flight["value"]
    try:
        flight["value"] = _run(operation, path, timeout, parameters) if parameters else _run(operation,path,timeout)
    except Exception as error:
        flight["error"] = error
    finally:
        with _lock:
            error = flight["error"]
            ttl = _TTL[operation] if error is None else .15 if isinstance(error, Busy) else 2.
            _cache[key] = (time.monotonic() + ttl, flight["value"], error)
            if operation == 'stat' and error is None:
                _last_stat[path] = (time.monotonic(), flight['value'])
                _last_stat.move_to_end(path)
                while len(_last_stat) > _MAX_CACHE:
                    _last_stat.popitem(last=False)
            _cache.move_to_end(key)
            if operation == 'directory':
                directory_keys = [k for k in _cache if k[0] == 'directory']
                for old in directory_keys[:-16]:
                    _cache.pop(old, None)
            while len(_cache) > _MAX_CACHE:
                _cache.popitem(last=False)
            if isinstance(error, Unavailable) and not isinstance(error, Busy) and share:
                _cooldown[share] = time.monotonic() + 3.
            for root in [root for root, until in _cooldown.items() if until <= time.monotonic()]:
                _cooldown.pop(root, None)
            _flights.pop(key, None)
            flight["event"].set()
    if flight["error"] is not None:
        _raise_copy(flight["error"])
    return flight["value"]


def realpath(path):
    return _call("realpath", path)


def cached_realpath(path):
    """Consultation sans aucun accès disque, pour construire les racines autorisées."""
    with _lock:
        hit = _cache.get(("realpath", str(path)))
        return hit[1] if hit and hit[2] is None and time.monotonic() < hit[0] else None


def stat(path):
    try:
        return SimpleNamespace(**_call("stat", path))
    except Unavailable:
        # SMB peut retarder un stat alors que ffmpeg lit encore correctement.
        # Repli limité à CE fichier connu, à la lecture et à deux minutes.
        # Un vrai ENOENT/EACCES et la garde de chemins ne sont jamais contournés.
        with _lock:
            known = _last_stat.get(str(path)) if _playback_priority.get() else None
        if known and time.monotonic() - known[0] < 120.:
            return SimpleNamespace(**known[1])
        raise


def exists(path):
    try:
        stat(path)
        return True
    except Unavailable:
        raise
    except OSError:
        return False


def readable(path):
    return bool(_call("readable", path))


def subtitle_files(path):
    return _call("subtitle_files", path)


def directory(path, offset=0, query=''):
    return _call("directory", path, parameters={"offset":max(0,int(offset)),"query":str(query)[:200]})


def volume_usage(path):
    """Sonde passive bornée, sans parcours ni mise en attente des lectures."""
    with _lock:
        if time.monotonic() < _cooldown.get(_share(path), 0):
            raise Busy()
    return _run('volume_usage', path, _TIMEOUT)


def _worker():
    payload = json.loads(sys.stdin.readline(8192))
    path, operation = payload["path"], payload["operation"]
    try:
        if operation == "realpath":
            value = os.path.realpath(path)
        elif operation == "stat":
            info = os.stat(path)
            value = {name: getattr(info, name) for name in ("st_size", "st_mtime_ns", "st_mtime", "st_mode")}
        elif operation == "readable":
            with open(path, "rb") as stream:
                stream.read(1)
            value = True
        elif operation == 'volume_usage':
            started = time.perf_counter()
            if not stat_modes.S_ISDIR(os.stat(path).st_mode):
                raise NotADirectoryError(errno.ENOTDIR, 'Un dossier est requis', path)
            space = shutil.disk_usage(path)
            value = {'total_bytes': space.total, 'used_bytes': space.used, 'free_bytes': space.free,
                     'latency_ms': round((time.perf_counter() - started) * 1000, 1)}
        elif operation == "directory":
            value={"path":path,"entries":[],"truncated":False}
            parameters=payload.get('parameters') or {}
            offset=max(0,int(parameters.get('offset',0)))
            query=str(parameters.get('query','')).casefold()
            space=shutil.disk_usage(path)
            value["space"]={"total":space.total,"used":space.used,"free":space.free}
            with os.scandir(path) as entries:
                ordered=sorted((e for e in entries if not query or query in e.name.casefold()),key=lambda e:(not e.is_dir(follow_symlinks=False),e.name.casefold()))
                value.update(total=len(ordered),offset=offset,next_offset=offset+500 if len(ordered)>offset+500 else None)
                value['truncated']=value['next_offset'] is not None
                for entry in ordered[offset:offset+500]:
                    try:
                        info=entry.stat(follow_symlinks=False)
                        value["entries"].append({"name":entry.name,"path":entry.path,
                            "directory":entry.is_dir(follow_symlinks=False),"size":info.st_size,"modified":info.st_mtime})
                    except OSError: pass
            value["entries"].sort(key=lambda r:(not r["directory"],r["name"].casefold()))
        elif operation == "subtitle_files":
            video = Path(path)
            folders = [video.parent]
            seen = {os.path.normcase(str(video.parent))}
            with os.scandir(video.parent) as entries:
                for entry in entries:
                    if entry.name.casefold() in {"subs", "subtitles", "sub"} and entry.is_dir():
                        key = os.path.normcase(entry.path)
                        if key not in seen:
                            seen.add(key)
                            folders.append(Path(entry.path))
            value = []
            for folder in folders:
                with os.scandir(folder) as entries:
                    value.extend(entry.path for entry in entries
                                 if Path(entry.name).suffix.lower() in {".srt", ".vtt", ".ass", ".ssa", ".sub", ".smi"})
        else:
            raise ValueError("Opération de stockage inconnue")
        result = {"value": value}
    except OSError as error:
        result = {"error": str(error), "errno": error.errno}
    sys.stdout.write(json.dumps(result, ensure_ascii=True))


if __name__ == "__main__" and "--storage-worker" in sys.argv:
    _worker()
