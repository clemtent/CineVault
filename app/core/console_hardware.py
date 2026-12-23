"""Optional host measurements for the private Régie telemetry snapshot."""

import csv
import math
from pathlib import Path
import platform
import sys
import time

import psutil


def optional_measurement(call, *args, **kwargs):
    if call is None:
        return None
    try:
        return call(*args, **kwargs)
    except (NotImplementedError, OSError, RuntimeError, psutil.Error):
        return None


def valid_number(value, minimum=0, maximum=math.inf):
    return type(value) in (int, float) and math.isfinite(value) and minimum <= value <= maximum


def _cpu_model(system):
    try:
        if system == 'Windows':
            import winreg

            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r'HARDWARE\DESCRIPTION\System\CentralProcessor\0') as key:
                name, _ = winreg.QueryValueEx(key, 'ProcessorNameString')
            return name if isinstance(name, str) else None
        if system == 'Linux':
            with Path('/proc/cpuinfo').open(encoding='utf-8', errors='replace') as file:
                for line in file:
                    key, _, value = line.partition(':')
                    if key.strip() == 'model name' and value.strip():
                        return value
    except OSError:
        pass
    return None


def _cpu_temperature():
    read_sensors = getattr(psutil, 'sensors_temperatures', None)
    sensors = optional_measurement(read_sensors)
    if not sensors:
        return None
    readings = [
        reading.current
        for driver in ('coretemp', 'k10temp', 'zenpower', 'cpu_thermal')
        for reading in sensors.get(driver, ())
        if valid_number(reading.current, -40, 150)
    ]
    return max(readings) if readings else None


class HardwareTelemetry:
    def __init__(self):
        self._platform = platform.system()
        self._host = {}
        self._cpu = {}
        self._memory = {}
        self._boot = None
        self._initialized = False
        self._next_details = 0
        self._has_cpu_baseline = False

    def _identify(self):
        if self._platform == 'Windows':
            version = f'Windows (build {sys.getwindowsversion().build})'
        else:
            version = f'{self._platform} {platform.release()}'.strip()
        architecture = platform.machine()
        self._host = {key: value[:150] for key, value in {'os': version, 'architecture': architecture}.items() if value}
        model = _cpu_model(self._platform)
        if model and model.strip():
            self._cpu['model'] = ' '.join(model.split())[:150]
        for logical, label in ((False, 'physical_cores'), (True, 'logical_cores')):
            count = optional_measurement(psutil.cpu_count, logical=logical)
            if valid_number(count, 1):
                self._cpu[label] = count
        self._boot = optional_measurement(psutil.boot_time)
        self._initialized = True

    def _sample_optional_fields(self):
        frequencies = optional_measurement(getattr(psutil, 'cpu_freq', None))
        frequency = getattr(frequencies, 'current', None)
        frequency_key = 'current_mhz' if self._platform == 'Linux' else 'nominal_mhz'
        if valid_number(frequency, 1):
            self._cpu[frequency_key] = frequency
        else:
            self._cpu.pop(frequency_key, None)

        temperature = _cpu_temperature()
        if temperature is None:
            self._cpu.pop('temperature_c', None)
        else:
            self._cpu['temperature_c'] = round(temperature, 1)

        swap = optional_measurement(psutil.swap_memory)
        total, used = getattr(swap, 'total', None), getattr(swap, 'used', None)
        self._memory = {}
        if valid_number(total) and valid_number(used, 0, total):
            self._memory = {'swap_total_bytes': total, 'swap_used_bytes': used}

    def sample(self, now, memory):
        if not self._initialized:
            self._identify()
        if now >= self._next_details:
            self._sample_optional_fields()
            self._next_details = now + 10

        cpu, host, memory_data = dict(self._cpu), dict(self._host), dict(self._memory)
        loads = optional_measurement(psutil.cpu_percent, percpu=True)
        if self._has_cpu_baseline and loads and all(valid_number(item, 0, 100) for item in loads):
            cpu['loads_percent'] = loads
        self._has_cpu_baseline = bool(loads)
        if memory is not None and valid_number(memory.available, 0, memory.total):
            memory_data['available_bytes'] = memory.available
        if valid_number(self._boot, 1):
            uptime = time.time() - self._boot
            if uptime >= 0:
                host['uptime_seconds'] = int(uptime)
        return {'cpu': cpu, 'memory': memory_data, 'host': host}


def nvidia_snapshot(output):
    first = next(csv.reader(output.splitlines()), [])
    return _nvidia_sample(first)


def _nvidia_sample(first):
    if not first or not first[0].strip():
        return {'present': False}
    gpu = {'present': True, 'name': first[0].strip()[:150]}
    for key, value in zip(('util', 'mem_used', 'mem_total', 'temp', 'enc', 'dec'), first[1:]):
        try:
            value = float(value.strip())
        except ValueError:
            continue
        minimum = 1 if key == 'mem_total' else 0
        maximum = math.inf if key.startswith('mem_') else 200 if key == 'temp' else 100
        if valid_number(value, minimum, maximum):
            gpu[key] = value
    return gpu


def nvidia_adapters(output):
    devices = []
    for index, row in enumerate(csv.reader(output.splitlines())):
        sample = _nvidia_sample(row)
        if not sample.pop('present'):
            continue
        adapter = {**sample, 'id': f'nvidia:{index}', 'vendor_id': 0x10DE,
                   'source': 'NVIDIA SMI'}
        for old, current in (('mem_used', 'dedicated_used_bytes'),
                             ('mem_total', 'dedicated_total_bytes')):
            if old in adapter:
                adapter[current] = round(adapter.pop(old) * 1024**2)
        devices.append(adapter)
    return devices


def merge_gpu_samples(windows, nvidia):
    if not windows:
        return nvidia
    if not nvidia:
        return windows

    def model(row):
        return ' '.join(row['name'].casefold().removeprefix('nvidia ').split())

    os_nvidia = [row for row in windows if row.get('vendor_id') == 0x10DE]
    if not os_nvidia:
        return [*windows, *nvidia]

    result = []
    for row in windows:
        if row.get('vendor_id') == 0x10DE:
            matches = [other for other in nvidia if model(other) == model(row)]
            if len(matches) == 1 and sum(model(other) == model(row) for other in os_nvidia) == 1:
                other = matches[0]
                supplements = {key: other[key] for key in (
                    'util', 'enc', 'dec', 'temp', 'dedicated_used_bytes', 'dedicated_total_bytes',
                ) if key in other and key not in row}
                if supplements:
                    row = {**row, **supplements, 'source': 'Windows et NVIDIA SMI'}
        result.append(row)
    return result
