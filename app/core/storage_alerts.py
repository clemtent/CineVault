"""Join per-directory movie presence to personal, one-shot storage alerts."""
import os
import threading
from dataclasses import dataclass


def _norm(path):
    return os.path.normcase(os.path.normpath(path))


def _volume(root):
    return os.path.splitdrive(root)[0] or root


def _label(volume):
    if volume.startswith("\\\\"):
        return "Partage " + volume.rstrip("\\").rsplit("\\", 1)[-1]
    return "Disque " + (volume.upper() if volume.endswith(":") else os.path.basename(volume) or volume)


@dataclass(frozen=True)
class DriveReport:
    state: str
    available: frozenset


class StorageAlerts:
    def __init__(self, roots, store):
        self.roots = roots
        self.store = store
        self.reports = {}
        self.lock = threading.RLock()

    def _info(self, volume):
        roots = {_norm(r) for r in self.roots() if _volume(_norm(r)) == volume}
        reports = [self.reports[r] for r in roots if r in self.reports]
        available = frozenset().union(*(r.available for r in reports if r.state == "online"))
        if any(r.state == "online" for r in reports):
            return "online", available
        if len(reports) != len(roots) or any(r.state == "unknown" for r in reports):
            return "unknown", available
        return ("empty" if any(r.state == "empty" for r in reports) else "offline"), available

    def report(self, root, state, available):
        root = _norm(root)
        volume = _volume(root)
        with self.lock:
            self.reports[root] = DriveReport(state, frozenset(_norm(p) for p in available))
            state, files = self._info(volume)
            if state != "unknown":
                self.store().storage_checked(volume, _label(volume), state != "online", files)

    def status(self, movie, uid, watch=None, expected_scope=None):
        path = _norm(movie["file_path"])
        roots = [_norm(r) for r in self.roots()]
        root = max((r for r in roots if path.startswith(r.rstrip(os.sep) + os.sep)),
                   key=len, default=None)
        if root is None:
            return {"state": "unmonitored"}
        volume = _volume(root)
        label = _label(volume)
        with self.lock:
            state, available = self._info(volume)
            if state == "online" and path in available:
                return {"state": "available", "label": label}
            report = self.reports.get(root)
            if state == "unknown" or report is None or report.state == "unknown":
                return {"state": "unknown", "label": label}
            if state == "online":
                if not movie["missing"]:
                    return {"state": "unknown", "label": label}
                state = "file"
            subject = path if state == "file" else ""
            scope = "file" if subject else "disk"
            if uid is None:
                return {"state": state, "label": label, "can_watch": False}
            if expected_scope != scope:
                watch = None
            subscribed = self.store().storage_watch(uid, volume, subject, movie["title"], watch)
            return {"state": state, "label": label, "scope": scope, "can_watch": True, "watching": subscribed}
