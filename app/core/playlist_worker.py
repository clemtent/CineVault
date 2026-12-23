"""Import de playlist dans un processus à part : le réseau ne ralentit jamais la lecture."""
import json
from pathlib import Path
import subprocess
import sys
import threading

ROOT = Path(__file__).resolve().parents[2]
_slots = threading.BoundedSemaphore(2)


class Busy(OSError):
    pass


def run(payload, *, timeout=40, max_output=4 * 1024 * 1024):
    if not _slots.acquire(blocking=False):
        raise Busy("Deux imports sont déjà en cours. Réessaie dans un instant.")
    try:
        done = subprocess.run(
            [sys.executable, "-u", "-m", "playlist_imports"], cwd=ROOT, capture_output=True, timeout=timeout,
            input=json.dumps(payload, ensure_ascii=True).encode() + b"\n",
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)
            | getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0))
    except subprocess.TimeoutExpired:
        raise Busy("L'import a pris trop de temps. Essaie un export de fichier.")
    finally:
        _slots.release()
    if done.returncode or len(done.stdout) > max_output:
        raise Busy("L'import a été interrompu. Réessaie dans un instant.")
    return done.stdout
