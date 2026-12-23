"""Approximate IP locations from a local MaxMind-format database."""
from __future__ import annotations

import ipaddress
import os
import re
import threading
import time
from pathlib import Path

try:
    import maxminddb
except ImportError:
    maxminddb = None


_LOCAL_NETWORKS = tuple(ipaddress.ip_network(network) for network in (
    '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', 'fc00::/7',
))
_DATABASE_FILENAMES = ('dbip-city-lite.mmdb', 'GeoLite2-City.mmdb')


def _address(value):
    if not isinstance(value, str) or len(value) > 120:
        return None
    try:
        address = ipaddress.ip_address(value.strip().split('%', 1)[0])
    except ValueError:
        return None
    if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped is not None:
        return address.ipv4_mapped
    return address


def _name(record):
    if not isinstance(record, dict) or not isinstance(record.get('names'), dict):
        return None
    names = record['names']
    for language in ('fr', 'en'):
        value = names.get(language)
        if isinstance(value, str):
            label = ' '.join(value.split())
            if label and label.isprintable():
                return label[:100]
    return None


def _location_fields(record):
    if not isinstance(record, dict):
        return {}
    subdivisions = record.get('subdivisions')
    region = (
        next((name for entry in subdivisions if (name := _name(entry))), None)
        if isinstance(subdivisions, list) else None
    )
    country = record.get('country')
    code = country.get('iso_code') if isinstance(country, dict) else None
    if not isinstance(code, str) or not re.fullmatch(r'[A-Za-z]{2}', code):
        code = None
    return {key: value for key, value in (
        ('city', _name(record.get('city'))),
        ('region', region),
        ('country', _name(country)),
        ('country_code', code.upper() if code else None),
    ) if value}


def _database_source(database_type):
    if database_type.startswith('DBIP-'):
        return 'DB-IP Lite' if 'Lite' in database_type else 'DB-IP'
    if database_type.startswith('GeoLite2-'):
        return 'GeoLite2'
    return 'Base locale'


class ConnectionGeo:
    """Lazily open the optional local database without querying a remote API."""

    def __init__(self, root):
        root = Path(root)
        override = (os.environ.get('CV_CONNECTION_GEO_DB') or '').strip()
        self._paths = (root / Path(override).expanduser(),) if override else tuple(
            root / 'cache' / name for name in _DATABASE_FILENAMES
        )
        self._lock = threading.Lock()
        self._reader = None
        self._source = None
        self._retry_at = 0.0

    def _load(self):
        now = time.monotonic()
        if self._reader is not None or maxminddb is None or now < self._retry_at:
            return
        self._retry_at = now + 30
        for path in self._paths:
            try:
                reader = maxminddb.open_database(str(path))
            except (OSError, RuntimeError, ValueError):
                continue
            try:
                source = _database_source(reader.metadata().database_type)
            except (OSError, RuntimeError, ValueError):
                reader.close()
                continue
            self._reader = reader
            self._source = source
            return

    def available(self):
        with self._lock:
            self._load()
            return self._reader is not None

    def lookup(self, ip):
        address = _address(ip)
        if address is None:
            return {'scope': 'unknown'}
        if address.is_loopback or address.is_link_local or any(address in net for net in _LOCAL_NETWORKS):
            return {'scope': 'local'}
        if not address.is_global or address.is_multicast or address.is_reserved:
            return {'scope': 'unknown'}
        with self._lock:
            self._load()
            if self._reader is None:
                return {'scope': 'public'}
            try:
                fields = _location_fields(self._reader.get(str(address)))
            except (OSError, RuntimeError, ValueError):
                return {'scope': 'public'}
            if not fields:
                return {'scope': 'public'}
            return {'scope': 'public', **fields, 'source': self._source}

    def close(self):
        with self._lock:
            if self._reader is not None:
                self._reader.close()
                self._reader = None
                self._source = None
            self._retry_at = 0.0
