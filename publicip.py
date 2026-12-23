# -*- coding: utf-8 -*-
"""Adresse PUBLIQUE de la maison (IP de la box) — contrat N1.

Le fournisseur d'accès change cette adresse de temps en temps : l'appli Android, qui
la gardait en dur (198.51.100.125), ne joignait plus le serveur hors de la maison. Un fil
de fond la relit toutes les 10 min auprès de services « quelle est mon IP » (trois, au
cas où l'un tombe) ; l'appli la redemande à chaque connexion (GET /api/server/addresses,
compte requis) et la garde pour la prochaine sortie. Un changement est noté dans le
journal et dans l'historique de cache/public_ip.json.
"""
from __future__ import annotations

import json
import ipaddress
import os
import re
import threading
import time
import urllib.request
from urllib.parse import urlsplit

from flask import jsonify

_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "cache", "public_ip.json")
_SOURCES = ("https://api.ipify.org", "https://ifconfig.me/ip", "https://icanhazip.com")
_EVERY = 600                          # secondes entre deux vérifications
_RX = re.compile(r"^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$")
_lock = threading.Lock()
_state = {"ip": "", "since": 0.0, "checked": 0.0, "history": []}
_started = [False]
_port = [5174]


def _valid(ip: str) -> bool:
    m = _RX.match(ip or "")
    if not m:
        return False
    a = [int(x) for x in m.groups()]
    if any(x > 255 for x in a):
        return False
    # adresse privée / locale : ce n'est pas l'IP publique de la box
    return not (a[0] in (0, 10, 127) or (a[0] == 192 and a[1] == 168) or (a[0] == 172 and 16 <= a[1] <= 31)
                or (a[0] == 169 and a[1] == 254) or (a[0] == 100 and 64 <= a[1] <= 127))


def _load() -> None:
    try:
        with open(_FILE, encoding="utf-8") as f:
            d = json.load(f)
        if isinstance(d, dict) and _valid(d.get("ip", "")):
            _state.update(ip=d["ip"], since=float(d.get("since") or 0), checked=float(d.get("checked") or 0),
                          history=list(d.get("history") or [])[-20:])
    except Exception:
        pass


def _save() -> None:
    try:
        os.makedirs(os.path.dirname(_FILE), exist_ok=True)
        tmp = _FILE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(_state, f, ensure_ascii=False, indent=1)
        os.replace(tmp, _FILE)
    except Exception:
        pass


def _fetch() -> str:
    for src in _SOURCES:
        try:
            req = urllib.request.Request(src, headers={"User-Agent": "CineVault/1.0 (adresse publique)"})
            with urllib.request.urlopen(req, timeout=8) as r:
                ip = r.read(64).decode("ascii", "ignore").strip()
            if _valid(ip):
                return ip
        except Exception:
            continue
    return ""


def check() -> str:
    """Relit l'adresse publique ; '' si aucun service n'a répondu (on garde la dernière)."""
    ip = _fetch()
    now = time.time()
    with _lock:
        _state["checked"] = now
        old = _state["ip"]
        if ip and ip != old:
            if old:
                _state["history"] = (_state["history"] + [{"ip": old, "since": _state["since"], "until": now}])[-20:]
                print(f"[ip] adresse publique changee : {old} -> {ip}", flush=True)
            else:
                print(f"[ip] adresse publique : {ip}", flush=True)
            _state["ip"] = ip
            _state["since"] = now
        _save()
    return ip


def _loop() -> None:
    while True:
        try:
            check()
        except Exception as exc:
            print(f"[ip] verification : {ascii(str(exc))[:120]}", flush=True)
        time.sleep(_EVERY)


def start(port: int | None = None) -> None:
    """Fil de fond (une fois) — appelé par server.py au démarrage du vrai serveur."""
    if port:
        _port[0] = int(port)
    if _started[0]:
        return
    _started[0] = True
    threading.Thread(target=_loop, name="publicip", daemon=True).start()


def current() -> dict:
    with _lock:
        return {"ip": _state["ip"], "since": _state["since"], "checked": _state["checked"]}


def _public_address(host):
    address = ipaddress.ip_address(host)
    if address.is_global and not (address.is_multicast or address.is_reserved or getattr(address, 'is_site_local', False)):
        return address
    return None


def _configured_origin(value):
    """Read an explicit origin without accepting request-controlled hosts or local names."""
    try:
        value = value.strip()
        if not value or len(value) > 2048 or any(char.isspace() or ord(char) < 32 for char in value):
            return ''
        parsed = urlsplit(value)
        host, port = parsed.hostname, parsed.port
        if (parsed.scheme not in ('https', 'http') or not host or port == 0 or parsed.username is not None
                or parsed.path not in ('', '/') or parsed.query or parsed.fragment):
            return ''
        try:
            address = _public_address(host)
        except ValueError:
            if '[' in parsed.netloc:
                return ''
            host = host.rstrip('.').encode('idna').decode('ascii').lower()
            labels = host.split('.')
            if (len(labels) < 2 or len(host) > 253 or not re.fullmatch(r'[a-z][a-z0-9-]{1,62}', labels[-1])
                    or labels[-1] in ('localhost', 'local', 'localdomain', 'lan', 'internal', 'intranet', 'corp',
                                      'home', 'arpa', 'test', 'invalid', 'example', 'onion')
                    or any(not re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', label) for label in labels)):
                return ''
        else:
            if address is None or '%' in host:
                return ''
            host = f'[{address.compressed}]' if address.version == 6 else address.compressed
        default_port = 443 if parsed.scheme == 'https' else 80
        suffix = f':{port}' if port is not None and port != default_port else ''
        return f'{parsed.scheme}://{host}{suffix}'
    except (ValueError, UnicodeError):
        return ''


def public_url() -> str:
    """Configured public origin, or the currently cached routable address and port."""
    configured = _configured_origin(os.environ.get('CV_PUBLIC_URL', ''))
    if configured:
        return configured
    try:
        address = _public_address(current()['ip'])
    except ValueError:
        return ''
    if address is None:
        return ''
    host = f'[{address.compressed}]' if address.version == 6 else address.compressed
    port = _port[0]
    return f'http://{host}:{port}' if 1 <= port <= 65535 else ''


def register_routes(app, current_user) -> None:
    _load()

    @app.route("/api/server/addresses")
    def _server_addresses():
        u = current_user() or {}
        if not u.get("id"):
            return jsonify({"ok": False, "error": "Connexion requise"}), 401
        st = current()
        return jsonify({"ok": True, "public_ip": st["ip"], "since": st["since"], "checked_at": st["checked"],
                        "port": _port[0],
                        "public_url": public_url()})
