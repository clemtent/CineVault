"""Optional local Windows volume metadata for the Régie source list."""

import json
import os
import re
import threading
import time

from app.core import hidden_subprocess as subprocess
from app.core.console_disk_health import DiskHealth


_DRIVE_ROOT = re.compile(r"(?:\\\\\?\\)?([a-zA-Z]):\\+")
_DRIVE_TYPE = {"fixed": "local", "removable": "removable", "remote": "network"}
_VOLUME_HEALTH = {"healthy", "warning", "unhealthy"}
_CACHE_SECONDS = 60
_QUERY_TIMEOUT = 6

_GET_VOLUMES = r"""
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$volumes = @(Storage\Get-Volume -ErrorAction Stop | ForEach-Object {
    [pscustomobject]@{
        letter = [string]$_.DriveLetter
        name = [string]$_.FileSystemLabel
        filesystem = [string]$_.FileSystem
        health = [string]$_.HealthStatus
        type = [string]$_.DriveType
    }
})
ConvertTo-Json -InputObject $volumes -Compress
"""


def _read_volumes():
    powershell = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"),
                             r"System32\WindowsPowerShell\v1.0\powershell.exe")
    try:
        result = subprocess.run(
            [powershell, "-NoProfile", "-NonInteractive", "-Command", _GET_VOLUMES],
            check=True, capture_output=True, encoding="utf-8-sig", timeout=_QUERY_TIMEOUT,
        )
        rows = json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return {}
    if not isinstance(rows, list):
        return {}

    volumes = {}
    for row in rows:
        if not isinstance(row, dict):
            continue
        letter = row.get("letter")
        if not isinstance(letter, str) or not re.fullmatch(r"[a-zA-Z]", letter):
            continue
        drive_type = _DRIVE_TYPE.get(str(row.get("type")).lower())
        volume = {}
        if drive_type:
            volume["drive_type"] = drive_type
        if drive_type != "network":
            for field, key in (("name", "volume_name"), ("filesystem", "filesystem")):
                value = row.get(field)
                if isinstance(value, str) and value.strip():
                    volume[key] = value.strip()
            health = str(row.get("health")).lower()
            volume["volume_health"] = health if health in _VOLUME_HEALTH else "unknown"
        volumes[letter.upper()] = volume
    return volumes


class VolumeHealth:
    """Look up the most recent local inventory without delaying the console."""

    def __init__(self):
        self._lock = threading.Lock()
        self._next_refresh = 0
        self._volumes = {}
        self._hardware = DiskHealth()

    def _refresh(self):
        volumes = _read_volumes()
        with self._lock:
            self._volumes = volumes

    def metadata(self, path):
        path = path.replace("/", "\\")
        if path.lower().startswith("\\\\?\\unc\\") or (
            path.startswith("\\\\") and not path.startswith(("\\\\?\\", "\\\\.\\"))
        ):
            return {"drive_type": "network"}
        # A nested source can be a junction or a volume mounted in a folder.
        # Attribute the Storage provider's result only to the drive root itself.
        match = _DRIVE_ROOT.fullmatch(path)
        if os.name != "nt" or not match:
            return {}
        letter = match[1].upper()
        with self._lock:
            now = time.monotonic()
            if now >= self._next_refresh:
                self._next_refresh = now + _CACHE_SECONDS
                try:
                    threading.Thread(target=self._refresh, name="cv-volume-health", daemon=True).start()
                except RuntimeError:
                    # The process can temporarily run out of worker threads.
                    pass
            volume = self._volumes.get(letter, {}).copy()
        if volume.get("drive_type") != "network":
            disk = self._hardware.metadata(letter)
            if disk:
                volume["disk"] = disk
        return volume
