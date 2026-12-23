"""Extraction et téléchargement hors du serveur, avec budget partagé de ressources.

Ce module n'importe jamais le serveur ni la bibliothèque musicale. Le processus
enfant charge seul yt-dlp ; le parent garde l'authentification, la file et les bases.
"""
from __future__ import annotations

import copy
import hashlib
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import threading
import time


class Busy(RuntimeError):
    pass


_condition = threading.Condition()
_active = {"probe": 0, "download": 0, "playback": 0}
_pending_stop = {}
_playing_until = 0.0
_cache = {}
_flights = {}
_background_paused = False
_download_mbps = 8


def status():
    _reap_workers()
    with _condition:
        return {"active": dict(_active), "playback_priority": playback_active(),
                "pending_stop": {lane:sum(item['lane'] == lane for item in _pending_stop.values()) for lane in _active},
                "paused": _background_paused, "download_mbps": _download_mbps,
                "effective_bps": _budget()}


def _reap_workers():
    with _condition:
        done = [(p,item) for p,item in _pending_stop.items() if p.poll() is not None]
        for process, _ in done:
            _pending_stop.pop(process)
        if done: _condition.notify_all()
    for process, item in done:
        reader = item['reader']
        if reader: reader.join(timeout=.3)
        if not reader or not reader.is_alive():
            for pipe in (process.stdin, process.stdout):
                if pipe:
                    try: pipe.close()
                    except (OSError,ValueError): pass


def pause_background(paused):
    global _background_paused
    with _condition:
        _background_paused = bool(paused)
        _condition.notify_all()


def set_download_budget(mbps):
    global _download_mbps
    with _condition:
        _download_mbps = max(1, min(100, int(mbps)))



def touch_playback():
    global _playing_until
    with _condition:
        _playing_until = time.monotonic() + 45


def playback_active():
    return time.monotonic() < _playing_until


def background_deferred():
    return _background_paused or playback_active()


def busy():
    with _condition:
        return any(_active.values()) or playback_active()


def _budget():
    name = "CV_DOWNLOAD_PLAYBACK_BPS" if playback_active() else "CV_DOWNLOAD_BPS"
    if _background_paused:
        return 128 * 1024
    default = min(2, _download_mbps) * 1024**2 if playback_active() else _download_mbps * 1024**2
    try:
        return max(128 * 1024, int(os.environ.get(name, default))) // max(1, _active["download"])
    except ValueError:
        return default // max(1, _active["download"])


def _kill(process):
    if process.poll() is not None:
        return
    if os.name == "nt":
        try:
            subprocess.run(["taskkill", "/PID", str(process.pid), "/T", "/F"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           creationflags=subprocess.CREATE_NO_WINDOW, timeout=5)
        except (OSError, subprocess.TimeoutExpired):
            pass
    else:
        import signal
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    if process.poll() is None:
        process.kill()
    process.wait(timeout=5)


def _run(payload, hooks=(), cancel=None, lane="probe", timeout=120):
    started = time.monotonic()
    while True:
        _reap_workers()
        with _condition:
            blocked = (lane != "playback" and _background_paused or
                       _active[lane]+sum(item['lane'] == lane for item in _pending_stop.values()) >=
                       (1 if lane == "playback" or lane == "download" and playback_active() else 2))
            if not blocked:
                _active[lane] += 1
                break
            if cancel:
                cancel()
            # Les recherches ne peuvent occuper tous les threads HTTP en attente.
            if lane != "download" and not threading.current_thread().name.startswith("ytdl-worker-") and time.monotonic() - started > .3:
                raise Busy("Recherche déjà occupée, réessaie dans quelques secondes.")
            if time.monotonic() - started > timeout:
                raise TimeoutError("Délai de mise en file dépassé")
            _condition.wait(.1)
    process = None
    reader = None
    stopping = threading.Event()
    try:
        flags = 0
        if os.name == "nt":
            flags = subprocess.CREATE_NO_WINDOW
            if lane != "playback":
                flags |= subprocess.BELOW_NORMAL_PRIORITY_CLASS
        process = subprocess.Popen([sys.executable, "-u", str(Path(__file__).resolve()), "--worker"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, encoding="utf-8", creationflags=flags, start_new_session=os.name != "nt")
        payload = dict(payload, rate=_budget(), low_priority=lane != "playback")
        process.stdin.write(json.dumps(payload, ensure_ascii=True) + "\n")
        process.stdin.flush()
        messages = queue.Queue(maxsize=32)

        def offer(value):
            while not stopping.is_set():
                try:
                    messages.put(value,timeout=.1)
                    return
                except queue.Full:
                    pass

        def read():
            try:
                for line in iter(lambda: process.stdout.readline(16 * 1024**2), ""):
                    if stopping.is_set(): break
                    offer(line)
            except (OSError,ValueError):
                pass
            finally:
                offer(None)

        reader = threading.Thread(target=read, name="media-ipc", daemon=True)
        reader.start()
        last_control = 0
        while True:
            if cancel:
                cancel()
            now = time.monotonic()
            if now - started > timeout:
                raise TimeoutError("Le traitement YouTube a dépassé le délai autorisé")
            if payload.get("download") and now - last_control > .5 and process.poll() is None:
                try:
                    process.stdin.write(json.dumps({"rate": _budget()}) + "\n")
                    process.stdin.flush()
                except (BrokenPipeError, OSError):
                    pass
                last_control = now
            try:
                line = messages.get(timeout=.15)
            except queue.Empty:
                continue
            if line is None:
                raise RuntimeError("Le processus YouTube s'est arrêté sans résultat")
            message = json.loads(line)
            if message.get("event") == "progress":
                for hook in hooks:
                    hook(message["data"])
            elif message.get("event") == "error":
                raise RuntimeError(message.get("error") or "Échec du processus YouTube")
            elif message.get("event") == "result":
                process.wait(timeout=5)
                return message["data"]
    finally:
        stopping.set()
        try:
            if process: _kill(process)
        except (OSError,subprocess.TimeoutExpired):
            pass
        finally:
            # Un arrêt Windows différé ou une fermeture de tube ne doit jamais
            # empêcher la remise en état de la file ; les enfants vivants restent comptés.
            with _condition:
                if process and process.poll() is None:
                    _pending_stop[process] = {'lane':lane,'reader':reader}
                _active[lane] -= 1
                _condition.notify_all()
        if reader: reader.join(timeout=.3)
        if process and process.poll() is not None and (not reader or not reader.is_alive()):
            for pipe in (process.stdin,process.stdout):
                if pipe:
                    try: pipe.close()
                    except (OSError,ValueError): pass


def transfer(url, dest, *, cancel=None, hook=None):
    """Repli HTTP d'un clip : même processus isolé et même budget que yt-dlp."""
    return _run({"operation": "transfer", "url": url, "dest": str(dest), "download": True},
                [hook] if hook else [], cancel, "download", 12*3600)


class YoutubeDL:
    """Petit adaptateur de l'API utilisée ici ; aucun extracteur dans le serveur."""
    def __init__(self, opts=None, *, cancel=None, playback=False):
        self.opts, self.cancel, self.playback = dict(opts or {}), cancel, playback
        self.filename = ""

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def prepare_filename(self, info):
        return self.filename

    def download(self, urls):
        for url in urls:
            self.extract_info(url, download=True)
        return 0

    def extract_info(self, url, download=True, process=True):
        opts = dict(self.opts)
        hooks = opts.pop("progress_hooks", [])
        if opts.pop("match_filter", None) is not None:
            opts["_cv_max_duration"] = 6 * 3600
        if "download_ranges" in opts:
            raise ValueError("Utiliser _cv_ranges pour les plages de téléchargement isolées")
        payload = {"url": url, "opts": opts, "download": download, "process": process}
        lane = "download" if download else "playback" if self.playback else "probe"
        key = hashlib.sha256(json.dumps(payload, sort_keys=True).encode()).hexdigest()
        owner = False
        if not download:
            with _condition:
                cached = _cache.get(key)
                if cached and cached[0] > time.monotonic():
                    return copy.deepcopy(cached[1])
                event = _flights.get(key)
                if event is None:
                    event = threading.Event(); _flights[key] = event; owner = True
            if not owner:
                if event.wait(.3):
                    with _condition:
                        cached = _cache.get(key)
                    if cached and cached[0] > time.monotonic():
                        return copy.deepcopy(cached[1])
                raise Busy("Cette recherche est déjà en cours, réessaie dans quelques secondes.")
        try:
            data = _run(payload, hooks, self.cancel, lane, 12 * 3600 if download else 120)
            self.filename = data.get("filename", "")
            info = data.get("info")
            if not download:
                with _condition:
                    if len(_cache) >= 48:
                        _cache.pop(next(iter(_cache)))
                    _cache[key] = (time.monotonic() + 180, copy.deepcopy(info))
            return info
        finally:
            if owner:
                with _condition:
                    _flights.pop(key, None)
                    event.set()


def _worker():
    # JSON seulement sur stdout : les logs de l'extracteur vont sur stderr.
    output = sys.stdout
    sys.stdout = sys.stderr
    def emit(event, data=None, **fields):
        output.write(json.dumps({"event": event, "data": data, **fields}, ensure_ascii=True) + "\n")
        output.flush()
    try:
        payload = json.loads(sys.stdin.readline())
        if payload.get("low_priority") and os.name != "nt":
            os.nice(10)
        rate = [int(payload.get("rate") or 1024**2)]
        def control():
            for line in sys.stdin:
                try:
                    rate[0] = max(64*1024, int(json.loads(line)["rate"]))
                except (ValueError, KeyError):
                    pass
        threading.Thread(target=control, daemon=True).start()
        if payload.get("operation") == "transfer":
            import urllib.request
            dest = Path(payload["dest"])
            part = dest.with_name(dest.name + ".part")
            got, sent = 0, 0.
            with urllib.request.urlopen(payload["url"], timeout=120) as response, part.open("wb") as stream:
                total = int(response.headers.get("Content-Length") or 0)
                while True:
                    began = time.monotonic()
                    block = response.read(64*1024)
                    if not block:
                        break
                    stream.write(block); got += len(block)
                    time.sleep(max(0, len(block)/rate[0]-(time.monotonic()-began)))
                    if time.monotonic()-sent >= .25:
                        emit("progress", {"status": "downloading", "downloaded_bytes": got, "total_bytes": total})
                        sent = time.monotonic()
            if got < 100000 or total and got != total:
                raise RuntimeError("Fichier de clip incomplet")
            os.replace(part, dest)
            emit("result", {"path": str(dest), "bytes": got})
            return
        # Fixture locale : vérifie le transport réel sans réseau ni téléchargement.
        if payload.get("fixture"):
            for _ in range(int(payload.get("ticks", 1))):
                time.sleep(.05)
                emit("progress", {"status": "downloading", "downloaded_bytes": 42})
            emit("result", {"pid": os.getpid(), "server_loaded": "server" in sys.modules,
                            "music_loaded": "music" in sys.modules})
            return
        if payload.get("operation") == "physical_edition":
            from music_physical_editions import job
            emit("result", {"info":job(payload["root"],payload["artist"],payload["album"])})
            return
        if payload.get("operation") == "music_chart":
            from music_charts import fetch_definition
            emit("result",{"info":fetch_definition(payload['definition'])})
            return
        import yt_dlp
        opts = payload["opts"]
        duration = opts.pop("_cv_max_duration", 0)
        ranges = opts.pop("_cv_ranges", None)
        if ranges:
            opts["download_ranges"] = yt_dlp.utils.download_range_func(None, ranges)
        if duration:
            def refuse(info, *, incomplete=False):
                if info.get("live_status") in {"is_live", "is_upcoming"}:
                    return "vidéo en direct : impossible à télécharger"
                if (info.get("duration") or 0) > duration:
                    return "vidéo trop longue (plus de 6 h)"
            opts["match_filter"] = refuse
        last = [0., time.monotonic(), "", 0, 0.]
        def progress(data):
            now = time.monotonic()
            size, filename = int(data.get("downloaded_bytes") or 0), data.get("filename") or ""
            if filename != last[2] or size < last[3]:
                last[2], last[3], last[4], last[1] = filename, size, 0., now
            last[4] += max(0, size-last[3]); last[3] = size
            # Budget dynamique : baisse aussi sur un téléchargement déjà en cours.
            while last[4] > 0:
                tick = time.monotonic()
                last[4] = max(-rate[0]*.25, last[4]-(tick-last[1]) * rate[0]); last[1] = tick
                if last[4] > 0:
                    time.sleep(min(.1, last[4]/rate[0]))
            if now-last[0] >= .25 or data.get("status") == "finished":
                emit("progress", {k: data[k] for k in ("status", "downloaded_bytes", "total_bytes", "total_bytes_estimate", "filename") if k in data})
                last[0] = now
        if payload["download"]:
            opts["concurrent_fragment_downloads"] = 1
            opts["ratelimit"] = max(rate[0], 8*1024**2)
            opts["progress_hooks"] = [progress]
        with yt_dlp.YoutubeDL(opts) as ydl:
            if opts.get("cookiefile"):
                # Charge une copie en mémoire ; aucun processus ne réécrit l'export partagé.
                _ = ydl.cookiejar
                ydl.params["cookiefile"] = None
            info = ydl.extract_info(payload["url"], download=payload["download"], process=payload["process"])
            filename = ydl.prepare_filename(info) if info and payload["download"] else ""
            safe = ydl.sanitize_info(info) if info else info
        emit("result", {"info": safe, "filename": filename})
    except Exception as exc:
        emit("error", error=str(exc)[:1000])


if __name__ == "__main__" and sys.argv[1:] == ["--worker"]:
    _worker()
