"""Fonctions « médiathèque » du canal privé de la console (façon Plex Media Server).

* Historique de lecture de tous les comptes (jamais la bibliothèque privée « Autre »).
* Correspondances TMDB : retrouver une fiche et lui appliquer le bon film / la bonne série.
* Planification : analyse périodique des bibliothèques + état des tâches de maintenance
  existantes (sauvegarde hebdomadaire, tri mensuel, cache vidéo, ménage disque).
* Accès à distance : adresse publique, test de joignabilité, ouverture du port par UPnP.

Le module ne démarre rien à l'import ; Console.start() lance le planificateur.
"""
from __future__ import annotations

import datetime as dt
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import threading
import time
from urllib.parse import urljoin, urlsplit
from urllib.request import Request, urlopen
from xml.etree import ElementTree

from app.core import library_sources as sources

SCAN_CHOICES = (0, 1, 3, 6, 12, 24)
TASKS = ("scan", "housekeeping", "weekly", "monthly", "hls")


def _private_roots():
    try:
        return sources.paths("other", [])
    except Exception:
        return []


def _is_private(path, roots):
    try:
        return bool(roots and path and sources.under(path, roots))
    except (TypeError, ValueError, OSError):
        return False


def _iso(ts):
    try:
        return dt.datetime.fromtimestamp(float(ts)).astimezone().isoformat(timespec="seconds") if ts else None
    except (TypeError, ValueError, OSError, OverflowError):
        return None


# ── Historique de lecture ───────────────────────────────────────────────────
def watch_history(state, days=30, limit=300):
    days = max(1, min(365, int(days)))
    limit = max(1, min(1000, int(limit)))
    getter = state.get("get_user_db")
    if not callable(getter):
        raise RuntimeError("Base des comptes indisponible")
    db = getter()
    since = int(time.time()) - days * 86400
    conn = db._conn()
    rows = conn.execute(
        """SELECT h.id, h.media_type, h.file_path, h.title, h.year, h.poster_path, h.series_title,
                  h.season, h.episode, h.duration_total, h.completed, h.watched_at,
                  COALESCE(h.source, 'play') AS source, u.username, u.display_name, u.avatar_color
             FROM watch_history h JOIN users u ON u.id = h.user_id
            WHERE h.watched_at >= ? AND COALESCE(h.source, 'play') = 'play'
            ORDER BY h.watched_at DESC LIMIT ?""",
        (since, limit * 2)).fetchall()
    private = _private_roots()
    items, per_user, per_day, total_seconds = [], {}, {}, 0
    for row in rows:
        row = dict(row)
        if _is_private(row["file_path"], private):
            continue      # la bibliothèque privée n'apparaît jamais ailleurs que dans sa section
        if len(items) < limit:
            items.append({
                "id": row["id"],
                "kind": "episode" if row["media_type"] in ("episode", "series", "tv") else row["media_type"],
                "title": row["title"] or Path(row["file_path"]).stem,
                "series": row["series_title"] or "",
                "season": row["season"] or 0,
                "episode": row["episode"] or 0,
                "year": row["year"] or 0,
                "poster_path": row["poster_path"] or "",
                "duration": row["duration_total"] or 0,
                "completed": bool(row["completed"]),
                "at": _iso(row["watched_at"]),
                "user": row["display_name"] or row["username"],
                "username": row["username"],
                "color": row["avatar_color"] or "",
            })
        name = row["display_name"] or row["username"]
        per_user[name] = per_user.get(name, 0) + 1
        day = dt.datetime.fromtimestamp(row["watched_at"]).date().isoformat()
        per_day[day] = per_day.get(day, 0) + 1
        total_seconds += row["duration_total"] or 0
    return {
        "days": days,
        "items": items,
        "total": sum(per_user.values()),
        "hours": round(total_seconds / 3600, 1),
        "users": sorted(({"name": k, "count": v} for k, v in per_user.items()), key=lambda r: -r["count"]),
        "per_day": [{"day": k, "count": per_day[k]} for k in sorted(per_day)],
    }


# ── Correspondances TMDB ───────────────────────────────────────────────────
def match_search(state, query, limit=40):
    query = (query or "").strip()
    if not 1 <= len(query) <= 120:
        return {"items": []}
    getter = state.get("get_cache")
    if not callable(getter):
        raise RuntimeError("Catalogue indisponible")
    conn = getter()._conn()
    like = f"%{query}%"
    private = _private_roots()
    items = []
    for row in conn.execute(
            "SELECT file_path, title, year, tmdb_id, poster_path FROM movies "
            "WHERE title LIKE ? OR file_path LIKE ? ORDER BY title LIMIT ?", (like, like, limit)):
        if _is_private(row[0], private):
            continue
        items.append({"kind": "movie", "key": row[0], "title": row[1] or Path(row[0]).stem,
                      "year": row[2] or 0, "tmdb_id": row[3] or 0, "poster_path": row[4] or "",
                      "file": Path(row[0]).name})
    for row in conn.execute(
            "SELECT show_key, name, show_name, first_air_date, tmdb_id, poster_path FROM tv_shows "
            "WHERE name LIKE ? OR show_name LIKE ? ORDER BY name LIMIT ?", (like, like, limit)):
        items.append({"kind": "series", "key": row[0], "title": row[1] or row[2] or row[0],
                      "year": int(str(row[3] or "0")[:4] or 0) if str(row[3] or "")[:4].isdigit() else 0,
                      "tmdb_id": row[4] or 0, "poster_path": row[5] or "", "file": row[2] or ""})
    return {"items": items[:limit]}


def match_candidates(state, query, kind):
    finder = state.get("_tmdb_candidates")
    if not callable(finder):
        raise RuntimeError("Recherche TMDB indisponible")
    return {"results": finder(query, "tv" if kind == "series" else "movie")}


def match_apply(state, data):
    apply = state.get("_apply_fix_match")
    if not callable(apply):
        raise RuntimeError("Correction indisponible")
    kind, key = data.get("kind"), data.get("key")
    if not isinstance(key, str) or kind not in ("movie", "series"):
        raise ValueError("Fiche invalide")
    if kind == "movie" and _is_private(key, _private_roots()):
        raise ValueError("Fiche invalide")
    return apply(kind, key, int(data.get("tmdb_id") or 0))


# ── Planification ───────────────────────────────────────────────────────────
class Scheduler:
    """Analyse automatique des bibliothèques toutes les N heures + « Lancer maintenant »."""

    def __init__(self, console):
        self.console = console
        root = Path(console.state.get("BASE") or ".")
        self.root = root
        self.path = root / "cache" / "console_schedule.json"
        self.lock = threading.Lock()
        self.running = {}

    def config(self):
        try:
            raw = json.loads(self.path.read_text(encoding="utf-8"))
            return raw if isinstance(raw, dict) else {}
        except (OSError, ValueError):
            return {}

    def _save(self, value):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        temp = self.path.with_suffix(".tmp")
        temp.write_text(json.dumps(value, ensure_ascii=True), encoding="utf-8")
        temp.replace(self.path)

    def update(self, data):
        hours = int(data.get("scan_hours"))
        if hours not in SCAN_CHOICES:
            raise ValueError("Fréquence invalide")
        with self.lock:
            value = self.config()
            value["scan_hours"] = hours
            value.setdefault("last_scan", time.time())   # première analyse dans N h, pas tout de suite
            self._save(value)
        self.console.journal.record("library", "Analyse planifiée : " + (f"toutes les {hours} h" if hours else "désactivée"))
        return self.status()

    def _mark(self, task, ok=True, error=None):
        with self.lock:
            value = self.config()
            runs = value.setdefault("runs", {})
            runs[task] = {"at": time.time(), "ok": ok, **({"error": str(error)[:500]} if error else {})}
            if task == "scan":
                value["last_scan"] = time.time()
            self._save(value)

    def run(self, task):
        if task not in TASKS:
            raise ValueError("Tâche inconnue")
        with self.lock:
            worker = self.running.get(task)
            if worker and worker.is_alive():
                return {"ok": True, "already": True}
            worker = threading.Thread(target=self._execute, args=(task,), daemon=True, name="cv-console-task-" + task)
            self.running[task] = worker
        worker.start()
        self.console.journal.record("library" if task == "scan" else "maintenance", f"Tâche lancée : {_LABELS[task]}")
        return {"ok": True}

    def _execute(self, task):
        try:
            if task == "scan":
                self.console.management.scan("all")
            elif task == "housekeeping":
                action = self.console.state.get("_housekeeping")
                if not callable(action):
                    raise RuntimeError("Ménage indisponible")
                report = action(dry=False)
                if isinstance(report, dict) and report.get("ok") is False and not report.get("busy"):
                    raise RuntimeError(report.get("error") or "Échec du ménage")
            else:
                command = [sys.executable, "-X", "utf8", str(self.root / "tools" / "cinevault_maintenance.py"),
                           task, "--apply", "--force"]
                done = subprocess.run(command, cwd=self.root, capture_output=True, text=True, encoding="utf-8",
                                      errors="replace", timeout=31 * 60 if task == "hls" else 8 * 3600,
                                      creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
                                      env={**os.environ, "PYTHONUTF8": "1"})
                if done.returncode != 0:
                    raise RuntimeError((done.stdout or done.stderr or "Échec")[-400:])
        except Exception as error:   # rapporté dans la console, jamais fatal
            self._mark(task, ok=False, error=f"{type(error).__name__}: {error}")
        else:
            self._mark(task)

    def tick(self, now=None):
        now = now or time.time()
        value = self.config()
        hours = value.get("scan_hours") or 0
        if hours in SCAN_CHOICES and hours > 0 and now - float(value.get("last_scan") or 0) >= hours * 3600:
            self.run("scan")

    def loop(self):
        closed = self.console.closed
        if closed.wait(120):
            return
        while not closed.is_set():
            try:
                self.tick()
            except Exception as error:
                print(f"[console] planification : {type(error).__name__}", flush=True)
            closed.wait(60)

    def start(self):
        threading.Thread(target=self.loop, name="cv-console-schedule", daemon=True).start()
        return self

    def status(self):
        value = self.config()
        runs = value.get("runs") or {}
        hours = value.get("scan_hours") or 0
        last_scan = value.get("last_scan")
        now = dt.datetime.now().astimezone()
        tasks = [{
            "id": "scan", "label": _LABELS["scan"],
            "detail": "Ajoute les nouveaux films, séries et morceaux des dossiers configurés.",
            "when": f"Toutes les {hours} h" if hours else "Manuelle seulement",
            "next": _iso(float(last_scan) + hours * 3600) if hours and last_scan else None,
            "last": _iso((runs.get("scan") or {}).get("at") or last_scan),
            "ok": (runs.get("scan") or {}).get("ok"), "error": (runs.get("scan") or {}).get("error"),
        }]
        hk = self.console.state.get("_hk_last") or {}
        hk_interval = int(self.console.state.get("_HK_INTERVAL") or 6 * 3600)
        tasks.append({
            "id": "housekeeping", "label": _LABELS["housekeeping"],
            "detail": "Libère l'espace du cache vidéo, des images et des anciennes copies.",
            "when": f"Toutes les {round(hk_interval / 3600)} h",
            "last": _iso((runs.get("housekeeping") or {}).get("at")) or (hk.get("finished") if isinstance(hk.get("finished"), str) else None),
            "ok": (runs.get("housekeeping") or {}).get("ok", hk.get("ok") if hk else None),
            "error": (runs.get("housekeeping") or {}).get("error") or (hk.get("error") if hk else None),
        })
        try:
            from app.core import server_maintenance as maintenance
        except Exception:
            maintenance = None
        for mode, when in (("weekly", "Chaque dimanche vers 3 h"), ("monthly", "Le 1er du mois vers 4 h"), ("hls", "Toutes les 2 h")):
            row = {"id": mode, "label": _LABELS[mode], "detail": _DETAILS[mode], "when": when}
            if maintenance is not None:
                try:
                    current = maintenance.state(self.root, mode, now)
                    row["last"] = current.get("last_success") or current.get("last_finished")
                    row["ok"] = None if not (current.get("last_success") or current.get("last_error")) else not current.get("last_error")
                    row["error"] = current.get("last_error")
                except Exception:
                    pass
            if mode in runs:
                manual = runs[mode]
                if not row.get("last") or (_iso(manual.get("at")) or "") > str(row.get("last")):
                    row.update(last=_iso(manual.get("at")), ok=manual.get("ok"), error=manual.get("error"))
            tasks.append(row)
        for row in tasks:
            worker = self.running.get(row["id"])
            row["running"] = bool(worker and worker.is_alive())
        return {"scan_hours": hours, "choices": list(SCAN_CHOICES), "tasks": tasks}


_LABELS = {
    "scan": "Analyse des bibliothèques",
    "housekeeping": "Ménage du disque",
    "weekly": "Sauvegarde de l'index",
    "monthly": "Tri mensuel et vérification",
    "hls": "Nettoyage du cache vidéo",
}
_DETAILS = {
    "weekly": "Copie vérifiée des bases (catalogue, comptes, musique).",
    "monthly": "Sauvegarde complète puis tri des fichiers temporaires anciens.",
    "hls": "Retire les segments vidéo préparés qui ne servent plus.",
}


# ── Accès à distance ────────────────────────────────────────────────────────
def remote_status(console):
    state = console.state
    module = sys.modules.get("publicip")
    current = module.current() if module else {}
    url = module.public_url() if module else ""
    configured = os.environ.get("CV_PUBLIC_URL", "")
    tunnel = False
    try:
        import psutil
        tunnel = any((p.info.get("name") or "").lower().startswith("cloudflared") for p in psutil.process_iter(["name"]))
    except Exception:
        pass
    remote_seen = None
    remote_count = 0
    history = state.get("_connection_history")
    if history is not None:
        try:
            for row in history.page(limit=200).get("items", []):
                if (row.get("location") or {}).get("scope") == "public":
                    remote_count += 1
                    remote_seen = remote_seen or row.get("ts")
        except Exception:
            pass
    return {
        "public_ip": current.get("ip") or "",
        "checked": _iso(current.get("checked")),
        "public_url": url,
        "configured_url": configured,
        "port": console.port,
        "local_ips": _local_ips(),
        "tunnel": tunnel,
        "remote_connections": remote_count,
        "last_remote": _iso(remote_seen) if isinstance(remote_seen, (int, float)) else remote_seen,
        "upnp": dict(_upnp_last),
    }


def _local_ips():
    found = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if not ip.startswith("127.") and ip not in found:
                found.append(ip)
    except OSError:
        pass
    return found


def remote_test(console):
    status = remote_status(console)
    ip, port = status["public_ip"], console.port
    if not ip:
        return {"ok": False, "reachable": False, "message": "Adresse publique inconnue pour le moment."}
    started = time.time()
    try:
        with socket.create_connection((ip, port), timeout=4):
            pass
    except OSError:
        return {"ok": True, "reachable": False,
                "message": "Le port ne répond pas depuis ce PC. Ouvre-le (UPnP ou routeur), puis vérifie avec un téléphone en données mobiles : certains routeurs bloquent ce test depuis l'intérieur."}
    return {"ok": True, "reachable": True, "ms": round((time.time() - started) * 1000),
            "message": f"Le serveur répond sur {ip}:{port}."}


_upnp_last = {}


def _upnp_gateway(timeout=3):
    message = ("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\n"
               "ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n").encode()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP) as sock:
        sock.settimeout(timeout)
        sock.sendto(message, ("239.255.255.250", 1900))
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                data, _ = sock.recvfrom(4096)
            except socket.timeout:
                break
            match = re.search(rb"(?im)^location:\s*(\S+)", data)
            if match:
                return match.group(1).decode("ascii", "ignore")
    return None


def _upnp_service(location):
    with urlopen(location, timeout=4) as response:   # noqa: S310 (adresse du routeur local, découverte SSDP)
        tree = ElementTree.fromstring(response.read())
    for service in tree.iter():
        if not service.tag.endswith("service"):
            continue
        fields = {child.tag.split("}")[-1]: (child.text or "").strip() for child in service}
        kind = fields.get("serviceType", "")
        if "WANIPConnection" in kind or "WANPPPConnection" in kind:
            return kind, urljoin(location, fields.get("controlURL", ""))
    return None, None


def _upnp_call(control, kind, action, arguments):
    body = "".join(f"<{k}>{v}</{k}>" for k, v in arguments.items())
    envelope = ('<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
                's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
                f'<u:{action} xmlns:u="{kind}">{body}</u:{action}></s:Body></s:Envelope>').encode()
    request = Request(control, data=envelope, headers={"Content-Type": 'text/xml; charset="utf-8"',
                                                        "SOAPAction": f'"{kind}#{action}"'})
    with urlopen(request, timeout=5) as response:   # noqa: S310
        return response.read().decode("utf-8", "replace")


def upnp_open(console):
    """Demande au routeur (UPnP IGD) de rediriger le port du serveur vers ce PC.
    Uniquement sur clic explicite dans la console."""
    port = int(console.port)
    try:
        location = _upnp_gateway()
        if not location:
            raise RuntimeError("Aucun routeur UPnP trouvé sur le réseau (UPnP désactivé sur la box ?).")
        kind, control = _upnp_service(location)
        if not control:
            raise RuntimeError("Le routeur ne propose pas la redirection de port UPnP.")
        host = urlsplit(location).hostname
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect((host, 1900))
            local_ip = probe.getsockname()[0]
        _upnp_call(control, kind, "AddPortMapping", {
            "NewRemoteHost": "", "NewExternalPort": port, "NewProtocol": "TCP", "NewInternalPort": port,
            "NewInternalClient": local_ip, "NewEnabled": 1,
            "NewPortMappingDescription": "CineVault Serveur", "NewLeaseDuration": 0,
        })
    except Exception as error:
        message = str(error) if isinstance(error, RuntimeError) else "Le routeur a refusé la redirection automatique."
        _upnp_last.clear()
        _upnp_last.update(ok=False, message=message, at=_iso(time.time()))
        return dict(_upnp_last)
    _upnp_last.clear()
    _upnp_last.update(ok=True, message=f"Port {port} redirigé vers {local_ip} par le routeur.", at=_iso(time.time()))
    console.journal.record("network", f"Redirection UPnP du port {port} activée")
    return dict(_upnp_last)
