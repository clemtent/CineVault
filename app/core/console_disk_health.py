"""Read-only Windows disk health for volumes with a verified partition."""

import json
import os
import re
import threading
import time

from app.core import hidden_subprocess as subprocess


_CACHE_SECONDS = 60
_QUERY_TIMEOUT = 12
_DISK_INSTANCE = re.compile(r"(\d+)(?:\s+[A-Za-z]:)*")
_HEALTH = {"healthy", "warning", "unhealthy"}

_GET_DISKS = r"""
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$partitions = @(Storage\Get-Partition -ErrorAction Stop | Where-Object {
    ([string]$_.DriveLetter -match '^[A-Za-z]$') -and ($null -ne $_.DiskNumber)
})
$numbers = @{}
foreach ($partition in $partitions) {
    $numbers[[string]$partition.DiskNumber] = $true
}
$disks = @(Storage\Get-Disk -ErrorAction Stop | Where-Object {
    ($null -ne $_.Number) -and $numbers.ContainsKey([string]$_.Number)
})

$details = @(foreach ($disk in $disks) {
    $model = [string]$disk.Model
    if ([string]::IsNullOrWhiteSpace($model)) { $model = [string]$disk.FriendlyName }
    $counter = $null
    try {
        $counters = @(Storage\Get-StorageReliabilityCounter -Disk $disk -ErrorAction Stop)
        if ($counters.Count -eq 1) { $counter = $counters[0] }
    } catch {
        # Certaines liaisons et certains pilotes ne publient aucun compteur.
    }
    [pscustomobject]@{
        number = $disk.Number
        model = $model
        bus = [string]$disk.BusType
        health = [string]$disk.HealthStatus
        temperature_c = $counter.Temperature
        power_on_hours = $counter.PowerOnHours
        wear_percent = $counter.Wear
        read_errors_uncorrected = $counter.ReadErrorsUncorrected
        write_errors_uncorrected = $counter.WriteErrorsUncorrected
    }
})

$activity = @()
try {
    $activity = @(Get-CimInstance -ClassName Win32_PerfFormattedData_PerfDisk_PhysicalDisk `
        -Property Name,PercentIdleTime -OperationTimeoutSec 4 -ErrorAction Stop | ForEach-Object {
        [pscustomobject]@{ name = [string]$_.Name; idle_percent = $_.PercentIdleTime }
    })
} catch {
    # La santé et les compteurs du disque restent disponibles sans les mesures WMI.
}

$result = @{
    partitions = @($partitions | ForEach-Object {
        [pscustomobject]@{ letter = [string]$_.DriveLetter; number = $_.DiskNumber }
    })
    disks = $details
    activity = $activity
}
ConvertTo-Json -InputObject $result -Depth 3 -Compress
"""


def _rows(payload, key):
    rows = payload.get(key)
    return (row for row in rows if isinstance(row, dict)) if isinstance(rows, list) else ()


def _disk_details(payload, checked_at):
    if not isinstance(payload, dict):
        return {}

    mapped = {}
    for row in _rows(payload, "partitions"):
        letter, number = row.get("letter"), row.get("number")
        if isinstance(letter, str) and re.fullmatch(r"[A-Za-z]", letter) and type(number) is int and number >= 0:
            mapped.setdefault(letter.upper(), set()).add(number)

    activity = {}
    for row in _rows(payload, "activity"):
        name, idle = row.get("name"), row.get("idle_percent")
        match = _DISK_INSTANCE.fullmatch(name.strip()) if isinstance(name, str) else None
        if match:
            activity.setdefault(int(match[1]), []).append(idle)

    disks = {}
    for row in _rows(payload, "disks"):
        number = row.get("number")
        if type(number) is not int or number < 0:
            continue
        if number in disks:
            disks[number] = None  # Plusieurs candidats rendent la correspondance ambiguë.
            continue
        health = str(row.get("health")).strip().lower()
        disk = {"number": number, "health": health if health in _HEALTH else "unknown", "checked_at": checked_at}
        for name in ("model", "bus"):
            value = row.get(name)
            if isinstance(value, str) and value.strip() and value.strip().lower() != "unknown":
                disk[name] = value.strip()[:140]
        for name in ("temperature_c", "power_on_hours", "wear_percent", "read_errors_uncorrected", "write_errors_uncorrected"):
            value = row.get(name)
            if type(value) is not int or value < 0:
                continue
            if name == "temperature_c" and not 0 < value < 255:
                continue
            if name == "wear_percent" and value > 100:
                continue
            disk[name] = value
        idle_samples = activity.get(number, [])
        if len(idle_samples) == 1:
            idle = idle_samples[0]
            if type(idle) in (float, int) and 0 <= idle <= 100:
                disk["active_percent"] = round(100 - idle, 1)
        disks[number] = disk

    result = {}
    for letter, numbers in mapped.items():
        if len(numbers) == 1 and (disk := disks.get(next(iter(numbers)))):
            result[letter] = disk
    return result


def _read_disks():
    powershell = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"),
                             r"System32\WindowsPowerShell\v1.0\powershell.exe")
    try:
        response = subprocess.run(
            [powershell, "-NoProfile", "-NonInteractive", "-Command", _GET_DISKS],
            check=True, capture_output=True, encoding="utf-8-sig", timeout=_QUERY_TIMEOUT,
        )
        payload = json.loads(response.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    if not isinstance(payload, dict) or not all(isinstance(payload.get(key), list) for key in ("partitions", "disks")):
        return None
    return _disk_details(payload, round(time.time()))


class DiskHealth:
    """Cache hardware reports independently of the logical volume and library scans."""

    def __init__(self):
        self._lock = threading.Lock()
        self._next_refresh = 0.0
        self._refreshing = False
        self._disks = {}

    def _refresh(self):
        try:
            disks = _read_disks()
            if disks is not None:
                with self._lock:
                    self._disks = disks
        finally:
            with self._lock:
                self._refreshing = False

    def metadata(self, letter):
        with self._lock:
            now = time.monotonic()
            if now >= self._next_refresh and not self._refreshing:
                self._next_refresh = now + _CACHE_SECONDS
                self._refreshing = True
                try:
                    threading.Thread(target=self._refresh, name="cv-disk-health", daemon=True).start()
                except RuntimeError:
                    self._refreshing = False
            return self._disks.get(letter, {}).copy()
