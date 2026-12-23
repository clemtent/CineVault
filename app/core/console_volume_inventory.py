"""Read mounted volumes for the private dashboard without holding its sampler."""
from __future__ import annotations

import ctypes
import json
import os
import re
import threading
import time

import psutil

import media_storage
from app.core import hidden_subprocess as subprocess


_REFRESH_SECONDS = 60
_QUERY_TIMEOUT = 6
_LETTER = re.compile(r"([A-Z]):\\", re.I)
_VOLUME_TYPES = {'fixed': 'local', 'removable': 'removable', 'remote': 'network',
                 'ramdisk': 'ram', 'cd-rom': 'optical', 'cdrom': 'optical'}
_DRIVE_TYPES = {2: 'removable', 3: 'local', 4: 'network', 5: 'optical', 6: 'ram'}

_GET_VOLUMES = r"""
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$volumes = @(Storage\Get-Volume -ErrorAction Stop | ForEach-Object {
    [pscustomobject]@{
        id = [string]$_.Path
        letter = [string]$_.DriveLetter
        label = [string]$_.FileSystemLabel
        filesystem = [string]$_.FileSystem
        type = [string]$_.DriveType
        total = $_.Size
        free = $_.SizeRemaining
    }
})
ConvertTo-Json -InputObject $volumes -Compress
"""


def _capacity(total, free):
    if type(total) is int and type(free) is int and total > 0 and 0 <= free <= total:
        return {'total': total, 'free': free}
    return {}


def _win_provider_rows():
    powershell = os.path.join(os.environ.get('SystemRoot', r'C:\Windows'),
                             r'System32\WindowsPowerShell\v1.0\powershell.exe')
    try:
        result = subprocess.run(
            [powershell, '-NoProfile', '-NonInteractive', '-Command', _GET_VOLUMES],
            check=True, capture_output=True, encoding='utf-8-sig', timeout=_QUERY_TIMEOUT,
        )
        records = json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return []
    return [row for row in records if isinstance(row, dict)] if isinstance(records, list) else []


def _win_roots():
    if hasattr(os, 'listdrives'):
        return os.listdrives()
    mask = ctypes.windll.kernel32.GetLogicalDrives()
    return [f'{chr(65 + i)}:\\' for i in range(26) if mask & (1 << i)]


def _win_mounts():
    listvolumes = getattr(os, 'listvolumes', lambda: ())
    listmounts = getattr(os, 'listmounts', lambda _: ())
    mounted = {}
    for volume in listvolumes():
        try:
            paths = listmounts(volume)
        except OSError:
            # Mounts can change while Windows is enumerating them.
            continue
        if paths:
            mounted[volume.casefold()] = list(paths)
    return mounted


def _win_drive_type(path):
    get_type = ctypes.windll.kernel32.GetDriveTypeW
    get_type.argtypes = [ctypes.c_wchar_p]
    get_type.restype = ctypes.c_uint
    return _DRIVE_TYPES.get(get_type(path), 'unknown')


def _windows_inventory(roots, mounted, provider, anchor, get_drive_type):
    letters = {}
    identities = {}
    for row in provider:
        if isinstance(row.get('id'), str) and row['id']:
            identities[row['id'].casefold()] = row
        letter = row.get('letter')
        if isinstance(letter, str) and re.fullmatch(r'[a-zA-Z]', letter):
            letters[f'{letter.casefold()}:\\'] = row

    def sort_path(path):
        return (path.casefold() != anchor.casefold(), not bool(_LETTER.fullmatch(path)), path.casefold())

    rows = []
    known_paths = set()
    for volume, mount_points in mounted.items():
        unique = {path.casefold(): path for path in mount_points}
        mounts = sorted(unique.values(), key=sort_path)
        if not mounts:
            continue
        root, *aliases = mounts
        known_paths.update(unique)
        metadata = identities.get(volume, letters.get(root.casefold(), {}))
        rows.append(_windows_row(root, aliases, metadata, get_drive_type))

    for root in dict.fromkeys([*roots, *letters]):
        if root.casefold() not in known_paths:
            rows.append(_windows_row(root, [], letters.get(root.casefold(), {}), get_drive_type))
            known_paths.add(root.casefold())
    return sorted(rows, key=lambda row: sort_path(row['root']))


def _windows_row(root, aliases, metadata, get_drive_type):
    if _LETTER.fullmatch(root):
        root = root.upper()
    kind = _VOLUME_TYPES.get(str(metadata.get('type', '')).casefold())
    row = {'root': root, 'type': kind or get_drive_type(root)}
    for key in ('label', 'filesystem'):
        value = metadata.get(key)
        if isinstance(value, str) and value.strip():
            row[key] = value.strip()[:128]
    if aliases:
        row['mounts'] = aliases
    return {**row, **_capacity(metadata.get('total'), metadata.get('free'))}


def _inventory(anchor):
    if os.name == 'nt':
        provider = _win_provider_rows()
        try:
            roots = _win_roots()
        except OSError:
            roots = []
        try:
            mounted = _win_mounts()
        except OSError:
            mounted = {}
        return _windows_inventory(roots, mounted, provider, anchor, _win_drive_type)

    volumes = {}
    for partition in psutil.disk_partitions():
        mount = partition.mountpoint
        filesystem = partition.fstype
        volumes[mount] = {'root': mount, 'filesystem': filesystem,
                          'type': 'network' if filesystem.startswith(('cifs', 'nfs', 'smb')) else 'local'}
    if anchor and anchor not in volumes:
        volumes[anchor] = {'root': anchor, 'type': 'local'}
    return sorted(volumes.values(), key=lambda row: (row['root'] != anchor, row['root']))


class VolumeInventory:
    """Publish cached rows and fill unavailable capacities in a bounded worker."""

    def __init__(self, anchor):
        self._anchor = anchor
        self._lock = threading.Lock()
        self._rows = None
        self._next_probe = 0.0
        self._refreshing = False

    def snapshot(self):
        with self._lock:
            now = time.monotonic()
            if not self._refreshing and now >= self._next_probe:
                self._refreshing = True
                self._next_probe = now + _REFRESH_SECONDS
                try:
                    threading.Thread(target=self._refresh, name='cv-console-volumes', daemon=True).start()
                except RuntimeError:
                    self._refreshing = False
            return self._rows

    def _publish(self, rows):
        with self._lock:
            self._rows = tuple(rows)

    def _refresh(self):
        try:
            rows = _inventory(self._anchor)
            if not rows:
                return
            self._publish(rows)
            for index, row in enumerate(rows):
                if 'total' in row or row['type'] == 'optical':
                    continue
                try:
                    usage = media_storage.volume_usage(row['root'])
                except (OSError, ValueError):
                    continue
                measured = _capacity(usage.get('total_bytes'), usage.get('free_bytes'))
                if measured:
                    rows[index] = {**row, **measured}
                    self._publish(rows)
        except (OSError, RuntimeError, ValueError, psutil.Error):
            # A failing inventory should not hide the last usable reading.
            pass
        finally:
            with self._lock:
                self._refreshing = False
                self._next_probe = max(self._next_probe, time.monotonic() + 10)
