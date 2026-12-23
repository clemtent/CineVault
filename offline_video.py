"""Bounded preparation of seekable Windows offline video downloads."""

import hashlib
import os
import shutil
import threading
import time
from pathlib import Path

from flask import jsonify, request

import media_storage
import media_stream
from app.core import hidden_subprocess


_LOCK = threading.Lock()
_active = None
_failed = None
_MAX_OUTPUT = 12 * 1024**3
_CACHE_BUDGET = 24 * 1024**3
_FREE_RESERVE = 2 * 1024**3
_KEEP_SECONDS = 7 * 24 * 3600


def _reply(state, status, retry=None):
    reply = jsonify({"ok": status == 202, "state": state})
    reply.status_code = status
    reply.headers["Cache-Control"] = "no-store"
    if retry:
        reply.headers["Retry-After"] = str(retry)
    return reply


def _make_room(folder):
    now = time.time()
    for partial in folder.glob('*.part'):
        try:
            if now - partial.stat().st_mtime > 4 * 3600:
                partial.unlink()
        except OSError:
            continue
    files = []
    total = 0
    for item in folder.glob("*.mp4"):
        try:
            info = item.stat()
            files.append((info.st_mtime, info.st_size, item))
            total += info.st_size
        except OSError:
            continue
    for stamp, size, item in sorted(files):
        if now - stamp <= _KEEP_SECONDS and total + _MAX_OUTPUT <= _CACHE_BUDGET:
            break
        try:
            item.unlink()
            total -= size
        except OSError:
            continue
    free = shutil.disk_usage(folder).free - _FREE_RESERVE
    return min(_MAX_OUTPUT, _CACHE_BUDGET - total, free)


def _convert(fp, output, ffmpeg):
    global _active, _failed
    partial = output.with_suffix(".part")
    succeeded = False
    try:
        with _LOCK:
            budget = _make_room(output.parent)
        if budget < 256 * 1024**2:
            return
        command = [
            ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-xerror",
            "-threads", "2", "-i", str(fp), "-map", "0:V:0", "-map", "0:a:0?",
            "-vf", "scale=w='min(1920,iw)':h='min(1080,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "23", "-pix_fmt", "yuv420p",
            "-threads", "2", "-filter_threads", "1", "-c:a", "aac", "-ac", "2", "-b:a", "160k",
            "-movflags", "+faststart", "-fs", str(budget), "-f", "mp4", str(partial),
        ]
        options = {"creationflags": hidden_subprocess.BELOW_NORMAL_PRIORITY_CLASS} if os.name == "nt" else {}
        result = hidden_subprocess.run(command, stdout=hidden_subprocess.DEVNULL,
                                       stderr=hidden_subprocess.DEVNULL, timeout=3 * 3600, **options)
        if result.returncode != 0 or not partial.is_file():
            return
        size = partial.stat().st_size
        # FFmpeg enforces -fs approximately and may finish a few packets shy of the limit.
        if not 0 < size < budget - 1024**2:
            return
        os.replace(partial, output)
        succeeded = True
    except (OSError, hidden_subprocess.TimeoutExpired):
        return
    finally:
        try:
            partial.unlink(missing_ok=True)
        except OSError:
            pass
        with _LOCK:
            _active = None
            _failed = None if succeeded else (output, time.monotonic())


def response(fp: Path, *, cache_dir: Path, ffmpeg: str):
    """Serve the prepared copy, or start one deduplicated low-thread conversion."""
    global _active
    try:
        stamp = media_storage.stat(fp)
        if not stamp:
            return _reply("unavailable", 404)
        fingerprint = f"1\0{os.path.normcase(fp)}\0{stamp.st_size}\0{stamp.st_mtime_ns}"
        key = hashlib.sha256(fingerprint.encode("utf-8", errors="surrogatepass")).hexdigest()
        cache_dir.mkdir(parents=True, exist_ok=True)
        output = cache_dir / f"{key}.mp4"
        with _LOCK:
            if not output.is_file():
                if request.method == "HEAD" or _active is not None:
                    return _reply("preparing" if _active == output else "waiting", 202, 5)
                if _failed and _failed[0] == output and time.monotonic() - _failed[1] < 300:
                    return _reply("conversion_failed", 503)
                _active = output
                thread = threading.Thread(target=_convert, args=(fp, output, ffmpeg),
                                          name="cinevault-offline-video", daemon=True)
                try:
                    thread.start()
                except RuntimeError:
                    _active = None
                    return _reply("conversion_failed", 503)
                return _reply("preparing", 202, 5)
        ready = media_stream.send_file(output, mimetype="video/mp4", conditional=True,
                                       download_name=f"{fp.stem}.mp4")
        ready.headers["X-CineVault-Offline"] = "mp4"
        return ready
    except FileNotFoundError:
        return _reply("unavailable", 404)
    except OSError:
        return _reply("unavailable", 503)
