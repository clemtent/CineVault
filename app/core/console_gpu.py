"""Windows GPU inventory from DXGI and system-wide WDDM counters from PDH."""

import ctypes
import math
import re
import sys
import time
from uuid import UUID


_SYSTEM32 = 0x800
_DXGI_ERROR_NOT_FOUND = 0x887A0002
_DXGI_ADAPTER_FLAG_SOFTWARE = 2
_DXGI_ADAPTER_FLAG_REMOTE = 1
_IID_FACTORY1 = UUID('770aae78-f26f-4dba-a829-253c83d1b387').bytes_le
_KMTQAITYPE_ADAPTERTYPE = 15
_KMT_RENDER_SUPPORTED = 1 << 0
_KMT_SOFTWARE_DEVICE = 1 << 2
_KMT_INDIRECT_DISPLAY = 1 << 6
_PDH_MORE_DATA = 0x800007D2
_PDH_FMT_DOUBLE = 0x200
_PDH_FMT_LARGE = 0x400
_PDH_FMT_NOSCALE = 0x1000
_PDH_FMT_NOCAP100 = 0x8000
_MAX_COUNTER_BYTES = 8 * 1024 * 1024
_COUNTERS = {
    'dedicated_used_bytes': (r'\GPU Adapter Memory(*)\Dedicated Usage', _PDH_FMT_LARGE),
    'shared_used_bytes': (r'\GPU Adapter Memory(*)\Shared Usage', _PDH_FMT_LARGE),
    'engines': (r'\GPU Engine(*)\Utilization Percentage', _PDH_FMT_DOUBLE),
}

_MEMORY_INSTANCE = re.compile(r'(luid_0x[\da-f]+_0x[\da-f]+)_phys_(\d+)', re.I)
_ENGINE_INSTANCE = re.compile(
    r'pid_(\d+)_(luid_0x[\da-f]+_0x[\da-f]+)_phys_(\d+)_eng_(\d+)_engtype_(.+)', re.I
)


class _Luid(ctypes.Structure):
    _fields_ = [('low', ctypes.c_uint32), ('high', ctypes.c_int32)]


class _AdapterDescription(ctypes.Structure):
    _fields_ = [
        ('description', ctypes.c_wchar * 128),
        ('vendor_id', ctypes.c_uint32),
        ('device_id', ctypes.c_uint32),
        ('subsystem_id', ctypes.c_uint32),
        ('revision', ctypes.c_uint32),
        ('dedicated_video_memory', ctypes.c_size_t),
        ('dedicated_system_memory', ctypes.c_size_t),
        ('shared_system_memory', ctypes.c_size_t),
        ('luid', _Luid),
        ('flags', ctypes.c_uint32),
    ]


class _OpenAdapter(ctypes.Structure):
    _fields_ = [('luid', _Luid), ('handle', ctypes.c_uint32)]


class _AdapterQuery(ctypes.Structure):
    _fields_ = [
        ('handle', ctypes.c_uint32), ('type', ctypes.c_uint32),
        ('data', ctypes.c_void_p), ('size', ctypes.c_uint32),
    ]


class _CounterValue(ctypes.Union):
    _fields_ = [('real', ctypes.c_double), ('integer', ctypes.c_int64)]


class _FormattedValue(ctypes.Structure):
    _fields_ = [('status', ctypes.c_uint32), ('value', _CounterValue)]


class _CounterItem(ctypes.Structure):
    _fields_ = [('name', ctypes.c_wchar_p), ('sample', _FormattedValue)]


def _com_method(interface, index, result_type, *argument_types):
    table = ctypes.cast(interface, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))).contents
    return ctypes.WINFUNCTYPE(result_type, ctypes.c_void_p, *argument_types)(table[index])


def _dxgi_adapters():
    dxgi = ctypes.WinDLL('dxgi.dll', winmode=_SYSTEM32)
    create = dxgi.CreateDXGIFactory1
    create.argtypes = (ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p))
    create.restype = ctypes.c_int32
    factory = ctypes.c_void_p()
    if create(ctypes.create_string_buffer(_IID_FACTORY1), ctypes.byref(factory)) != 0:
        return []
    adapters = []
    try:
        # IDXGIFactory1::EnumAdapters1 follows the IDXGIFactory vtable (slot 12).
        enumerate_adapter = _com_method(factory, 12, ctypes.c_int32, ctypes.c_uint32,
                                        ctypes.POINTER(ctypes.c_void_p))
        for index in range(32):
            adapter = ctypes.c_void_p()
            status = enumerate_adapter(factory, index, ctypes.byref(adapter)) & 0xFFFFFFFF
            if status == _DXGI_ERROR_NOT_FOUND:
                break
            if status != 0 or not adapter:
                break
            try:
                description = _AdapterDescription()
                # IDXGIAdapter1::GetDesc1 follows the IDXGIAdapter vtable (slot 10).
                get_description = _com_method(adapter, 10, ctypes.c_int32,
                                              ctypes.POINTER(_AdapterDescription))
                if get_description(adapter, ctypes.byref(description)) == 0:
                    row = _adapter_row(description, _display_adapter_type(description.luid))
                    if row:
                        adapters.append(row)
            finally:
                _com_method(adapter, 2, ctypes.c_uint32)(adapter)
    finally:
        _com_method(factory, 2, ctypes.c_uint32)(factory)
    return adapters


def _display_adapter_type(luid):
    try:
        gdi = ctypes.WinDLL('gdi32.dll', winmode=_SYSTEM32)
        open_adapter = gdi.D3DKMTOpenAdapterFromLuid
        open_adapter.argtypes = (ctypes.POINTER(_OpenAdapter),)
        query_adapter = gdi.D3DKMTQueryAdapterInfo
        query_adapter.argtypes = (ctypes.POINTER(_AdapterQuery),)
        close_adapter = gdi.D3DKMTCloseAdapter
        close_adapter.argtypes = (ctypes.POINTER(ctypes.c_uint32),)
    except (AttributeError, OSError):
        return None
    adapter = _OpenAdapter(luid, 0)
    if open_adapter(ctypes.byref(adapter)) != 0:
        return None
    try:
        flags = ctypes.c_uint32()
        query = _AdapterQuery(adapter.handle, _KMTQAITYPE_ADAPTERTYPE,
                              ctypes.addressof(flags), ctypes.sizeof(flags))
        return flags.value if query_adapter(ctypes.byref(query)) == 0 else None
    finally:
        # D3DKMT_CLOSEADAPTER contains just the adapter handle (UINT).
        close_adapter(ctypes.byref(ctypes.c_uint32(adapter.handle)))


def _adapter_row(description, adapter_type=None):
    if description.flags & (_DXGI_ADAPTER_FLAG_SOFTWARE | _DXGI_ADAPTER_FLAG_REMOTE):
        return None
    if adapter_type is not None and (
        adapter_type & _KMT_SOFTWARE_DEVICE or
        (adapter_type & _KMT_INDIRECT_DISPLAY and not adapter_type & _KMT_RENDER_SUPPORTED)
    ):
        # A remote-display clone may mirror the physical adapter's DXGI description.
        return None
    name = ' '.join(description.description.split())
    if not name or name.casefold() in {'microsoft basic render driver', 'microsoft remote display adapter'}:
        return None
    high = description.luid.high & 0xFFFFFFFF
    return {
        'id': f'luid_0x{high:08x}_0x{description.luid.low:08x}',
        'name': name,
        'vendor_id': description.vendor_id,
        'dedicated_total_bytes': description.dedicated_video_memory + description.dedicated_system_memory,
        'shared_total_bytes': description.shared_system_memory,
        'source': 'Windows',
    }


class _PdhQuery:
    def __init__(self):
        self._pdh = ctypes.WinDLL('pdh.dll', winmode=_SYSTEM32)
        self._query = ctypes.c_void_p()
        self._counters = {}
        self._has_baseline = False
        handle = ctypes.c_void_p
        handle_pointer = ctypes.POINTER(handle)
        dword = ctypes.c_uint32
        dword_pointer = ctypes.POINTER(dword)
        api = {
            'PdhOpenQueryW': (ctypes.c_wchar_p, ctypes.c_size_t, handle_pointer),
            'PdhAddEnglishCounterW': (handle, ctypes.c_wchar_p, ctypes.c_size_t, handle_pointer),
            'PdhCollectQueryData': (handle,),
            'PdhGetFormattedCounterArrayW': (handle, dword, dword_pointer, dword_pointer, ctypes.c_void_p),
            'PdhCloseQuery': (handle,),
        }
        for function, arguments in api.items():
            call = getattr(self._pdh, function)
            call.argtypes = arguments
            call.restype = dword
        if self._pdh.PdhOpenQueryW(None, 0, ctypes.byref(self._query)) != 0:
            return
        for field, (path, format_type) in _COUNTERS.items():
            counter = handle()
            if self._pdh.PdhAddEnglishCounterW(self._query, path, 0, ctypes.byref(counter)) == 0:
                self._counters[field] = (counter, format_type)

    def close(self):
        if self._query:
            self._pdh.PdhCloseQuery(self._query)
            self._query = ctypes.c_void_p()

    @property
    def ready(self):
        return bool(self._query and self._counters)

    def sample(self):
        if not self._counters or not self._query or self._pdh.PdhCollectQueryData(self._query) != 0:
            self._has_baseline = False
            return {}
        has_baseline = self._has_baseline
        self._has_baseline = True
        return {
            field: self._array(counter, format_type)
            for field, (counter, format_type) in self._counters.items()
            if field != 'engines' or has_baseline
        }

    def _array(self, counter, format_type):
        format_flags = format_type | _PDH_FMT_NOSCALE | _PDH_FMT_NOCAP100
        array = self._pdh.PdhGetFormattedCounterArrayW
        size = ctypes.c_uint32()
        count = ctypes.c_uint32()
        if array(counter, format_flags, ctypes.byref(size), ctypes.byref(count), None) != _PDH_MORE_DATA:
            return []
        stride = ctypes.sizeof(_CounterItem)
        if not stride <= size.value <= _MAX_COUNTER_BYTES:
            return []
        buffer = ctypes.create_string_buffer(size.value)
        if array(counter, format_flags, ctypes.byref(size), ctypes.byref(count), buffer) != 0:
            return []
        if count.value > len(buffer) // stride:
            return []
        items = ctypes.cast(buffer, ctypes.POINTER(_CounterItem))
        return [
            (item.name, item.sample.value.real if format_type == _PDH_FMT_DOUBLE else item.sample.value.integer)
            for item in items[:count.value]
            if item.name and item.sample.status in (0, 1)
        ]


def _measure_adapters(adapters, readings):
    measurements = {adapter['id']: dict(adapter) for adapter in adapters}
    for field in ('dedicated_used_bytes', 'shared_used_bytes'):
        segments = {}
        for name, value in readings.get(field, ()):
            match = _MEMORY_INSTANCE.fullmatch(name)
            if match and type(value) is int and value >= 0:
                luid, physical = match.groups()
                luid = luid.lower()
                if luid in measurements:
                    segments[luid, physical] = value
        for (luid, _), value in segments.items():
            adapter = measurements[luid]
            adapter[field] = adapter.get(field, 0) + value

    engines = {}
    for name, value in readings.get('engines', ()):
        match = _ENGINE_INSTANCE.fullmatch(name)
        if not match or not math.isfinite(value) or value < 0:
            continue
        _pid, luid, physical, engine, kind = match.groups()
        luid = luid.lower()
        if luid in measurements:
            key = luid, physical, engine, kind.casefold()
            engines[key] = engines.get(key, 0.0) + value
    for (luid, _physical, _engine, kind), value in engines.items():
        adapter = measurements[luid]
        level = round(min(100, value), 1)
        adapter['util'] = max(adapter.get('util', 0), level)
        field = {'videoencode': 'enc', 'videodecode': 'dec'}.get(kind)
        if field:
            adapter[field] = max(adapter.get(field, 0), level)
    measured_fields = ('util', 'dedicated_used_bytes', 'shared_used_bytes')
    return sorted(measurements.values(), key=lambda row: not any(field in row for field in measured_fields))


class WindowsGPUCollector:
    """Keep one PDH query so rate counters have consecutive observations."""

    def __init__(self):
        self._adapters = []
        self._query = None
        self._next_inventory = 0

    def sample(self):
        if sys.platform != 'win32':
            return []
        now = time.monotonic()
        if now >= self._next_inventory:
            try:
                self._adapters = _dxgi_adapters()
            except (AttributeError, OSError):
                self._adapters = []
            self._next_inventory = now + 60
            if self._query and (not self._adapters or not self._query.ready):
                self._query.close()
                self._query = None
            if self._query is None and self._adapters:
                try:
                    self._query = _PdhQuery()
                except (AttributeError, OSError):
                    self._query = None
        readings = self._query.sample() if self._query else {}
        return _measure_adapters(self._adapters, readings)

    def close(self):
        if self._query:
            self._query.close()
