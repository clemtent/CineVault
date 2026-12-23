"""Supervision locale privée, indépendante des files HTTP de lecture.

Le détenteur de la session Windows possède déjà les fichiers du serveur. Un secret
aléatoire dans son AppData protège cette interface, liée exclusivement à loopback.
Les réponses du canal ne contiennent ni jeton de membre ni mot de passe.
"""
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import sqlite3
import subprocess
import threading
import time
from urllib.parse import urlsplit, parse_qs

import media_work
import media_storage
import media_stream
from app.core import segment_process
from app.core.account_image import AvatarError, MAX_AVATAR_BASE64
from app.core import console_plex
from app.core.console_activity import project_devices, project_watching, snapshot as web_presence
from app.core.console_hardware import merge_gpu_samples, nvidia_adapters
from app.core.console_history import HISTORY_BUCKET_SECONDS, TelemetryHistory
from app.core.console_journal import ActivityJournal
from app.core.console_management import AccountError, Management
from app.core.console_volume_inventory import VolumeInventory
from app.core.household_invitations import InvitationError
from app.core.library_preferences import LibraryPreferenceError


def private_folder():
    return Path(os.environ.get("LOCALAPPDATA") or Path.home()/".local"/"share")/"CineVaultServer"


def redact(text):
    text = str(text)
    # Les exceptions subprocess rendent la liste argv de net use, mot de passe inclus.
    if re.search(r"(?i)(?:net.{0,8}use|/user:)", text):
        return "[stockage] Connexion au partage indisponible (identifiants masqués)."
    return re.sub(r"(?i)((?:tk|token|password|secret|authorization)[=:\s]+)[^\s&,;]+", r"\1[masqué]", text)[:3000]


def _project_log(row):
    message = str(row.get('msg', ''))
    if row.get('tag') == 'req':
        request, separator, response = message.rpartition(' → ')
        route = (request if separator else message).split('?', 1)[0]
        message = route + (separator + response if separator else '')
        status = response.split(maxsplit=1)[0] if response.strip() else ''
        if re.fullmatch(r'[1-5][0-9]{2}', status):
            # Le statut HTTP prime sur les mots que contenait l'URL.
            level = 'error' if status.startswith('5') else 'warn' if status in ('408', '429') else 'info'
            row = {**row, 'level': level}
    return {**row, 'msg': redact(message)}


class Console:
    def __init__(self, state, port, dispatcher):
        self.state, self.port, self.dispatcher = state, port, dispatcher
        self.started = time.time()
        self.journal = ActivityJournal(self.started)
        self.token = secrets.token_urlsafe(40)
        self.data, self.logs, self.catalog = {}, [], {}
        self.gpus = ()
        self._transcoding = {'status': 'checking'}
        self.history = deque(maxlen=120)
        self.telemetry_history = None
        self._playing_files = {}
        self.volume_inventory = VolumeInventory(Path(self.state.get('BASE') or '.').absolute().anchor)
        self.closed = threading.Event()
        self.http = None
        from app.core.console_telemetry import Telemetry
        self.management=Management(state, self.closed)
        self.scheduler=console_plex.Scheduler(self)
        self.telemetry=Telemetry()
        if state.get('app') is not None: self.telemetry.attach(state['app'])

    def playback_busy(self):
        streams_active = self.state.get('_streams_active', lambda: False)
        return bool(streams_active() or media_stream.status()['active'] or
                    any(item.get('state') in ('playing', 'buffering', 'paused') and item.get('now')
                        and time.time() - (item.get('last_seen') or 0) < 30
                        for item in self.data.get('devices', [])))

    def incidents(self):
        reports = self.state.get('_playback_reports')
        entries = reports.recent() if reports else []
        alerts = []
        storage = self.state.get('_storage_alerts')
        if storage and storage.lock.acquire(timeout=.02):
            try:
                for path, state in storage.reports.items():
                    if state.state in ('offline', 'empty'):
                        alerts.append({'kind': 'Stockage', 'detail': redact(path), 'status': state.state})
            finally:
                storage.lock.release()
        if media_storage.status()['cooldown_shares']:
            alerts.append({'kind': 'Stockage', 'detail': 'Des partages répondent trop lentement.', 'status': 'Délais dépassés'})
        root = self.state.get('BASE')
        for mode, label in (('weekly', 'Sauvegarde hebdomadaire'), ('monthly', 'Tri mensuel'), ('hls', 'Cache vidéo')):
            if not root:
                break
            path = Path(root) / 'logs' / 'maintenance' / f'{mode}-schedule.json'
            try:
                result = json.loads(path.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                continue
            if isinstance(result, dict) and result.get('last_error'):
                alerts.append({'kind': label, 'detail': redact(result['last_error']), 'status': 'Échec'})
        for row in reversed(self.logs):
            if len(alerts) >= 30:
                break
            if row.get('tag') in ('stream', 'hls', 'ffmpeg', 'storage') and row.get('level') in ('warn', 'error'):
                alerts.append({'kind': row['tag'], 'detail': row['msg'], 'status': row['level'], 'time': row['ts']})
        return {'reports': entries, 'alerts': alerts, 'health': reports.health() if reports else []}

    def collect(self):
        import psutil
        process = psutil.Process()
        cpu, vm, net = psutil.cpu_percent(), psutil.virtual_memory(), psutil.net_io_counters()
        previous = getattr(self, "_net", None)
        self._net = (time.monotonic(), net.bytes_sent, net.bytes_recv)
        dt = max(.1, self._net[0] - previous[0]) if previous else 1
        system = {"cpu": cpu, "ram_pct": vm.percent, "ram_used": vm.used,
                  "ram_total": vm.total, "process_ram": process.memory_info().rss,
                  "threads": process.num_threads(), "hostname": __import__("socket").gethostname(),
                  "upload_bps": max(0, (net.bytes_sent-previous[1])/dt) if previous else 0,
                  "download_bps": max(0, (net.bytes_recv-previous[2])/dt) if previous else 0}
        devices = []
        device_sample_time = time.time()
        lock = self.state.get("_devices_lock")
        if lock and lock.acquire(timeout=.02):
            try:
                for d in self.state.get("_devices", {}).values():
                    if device_sample_time - d.get('last_seen', 0) < 150:
                        devices.append(dict(d))
            finally:
                lock.release()
        recent_watching = {uid: w for uid, w in list(self.state.get('_now_watching', {}).items())
                           if device_sample_time - w.get('ts', 0) < 150}
        files = {}
        devices = project_devices(devices, web_presence(), recent_watching,
                                  self.state.get('BASE'), device_sample_time,
                                  files=files, secret=self.token)
        self._playing_files = files
        watching = [project_watching(row) for row in recent_watching.values()]
        loglock = self.state.get("_LOG_LOCK")
        if loglock and loglock.acquire(timeout=.02):
            try:
                rows = list(self.state.get("_LOG_RING", []))[-500:]
            finally:
                loglock.release()
            self.logs = [_project_log(row) for row in rows]
        downloader = self.state.get("_ytdl")
        jobs = downloader.jobs(admin=True, limit=100) if downloader else []
        # Le résultat public peut contenir des chemins ; seuls les champs utiles sortent.
        jobs = [{k: j.get(k) for k in ("id", "kind", "user", "status", "pct", "phase", "title", "channel", "error", "created", "finished")}
                for j in jobs]
        tasks = []
        for key, label in (("_autopilot", "Pilote automatique"), ("_segments_worker", "Analyse des génériques")):
            obj = self.state.get(key)
            if obj:
                tasks.append({"name": label, **dict(obj.stats)})
        for key, label in (("_admin_scan", "Indexation"), ("_deep_rescan", "Analyse approfondie"), ("_rematch", "Identification")):
            obj = self.state.get(key)
            if isinstance(obj, dict):
                tasks.append({"name": label, **obj})
        workers = media_work.status()
        capacities = self.dispatcher.snapshot() if self.dispatcher else []
        detail=self.telemetry.sample(memory=vm)
        gpus = self.gpus
        gpu = {**gpus[0], 'present': True} if gpus else {'present': False}
        for source, legacy in (('dedicated_used_bytes', 'mem_used'),
                               ('dedicated_total_bytes', 'mem_total')):
            if source in gpu:
                gpu[legacy] = gpu[source] / 1024**2
        sampled_at = time.time()
        history_row = {"ts": sampled_at, "cpu": cpu, "ram": vm.percent,
                             'ram_used': vm.used, 'ram_total': vm.total, 'ram_available': vm.available,
                             "upload": system["upload_bps"], "download": system["download_bps"],
                             "waiting": sum(c["waiting"] for c in capacities),
                             **({'gpu_id': gpu['id']} if 'id' in gpu else {}),
                             **{label: gpu[key] for label, key in (('gpu', 'util'), ('vram', 'mem_used'),
                                                                   ('vram_total', 'mem_total'),
                                                                   ('encode', 'enc'), ('decode', 'dec'))
                                if key in gpu},
                             'disk_read':detail['disk_read_bps'],'disk_write':detail['disk_write_bps'],
                             'rps':detail['http']['rps'],'p95':detail['http']['p95_ms'],
                             'errors':detail['http']['errors_per_second'],'server_ram':system['process_ram']}
        self.history.append(history_row)
        if self.telemetry_history is not None:
            if previous is None:
                # The first differential sample has no baseline. Keep the live
                # legacy snapshot intact, without persisting startup zeroes.
                self.telemetry_history.record({key: value for key, value in history_row.items()
                                               if key not in {'cpu', 'upload', 'download', 'disk_read', 'disk_write', 'rps', 'errors'}})
            else:
                self.telemetry_history.record(history_row)
        self.journal.observe(sampled_at, devices, jobs, tasks)
        catalog = dict(self.catalog)
        volumes = self.volume_inventory.snapshot()
        if volumes is not None:
            catalog['volumes'] = volumes
        session_counters = self.state.get('_transcode_session_counters')
        transcoding = ({**self._transcoding, 'sessions': session_counters()}
                       if callable(session_counters) else None)
        self.data = {"version": 1, "ts": sampled_at, "pid": os.getpid(), "port": self.port,
                     "uptime": sampled_at-self.started, "system": system, "gpu": gpu, "gpus": gpus,
                     "devices": devices, "watching": watching, "downloads": jobs, "tasks": tasks,
                     "workers": workers,
                     **({'transcoding': transcoding} if transcoding is not None else {}),
                     "storage": {**media_storage.status(), "readers":media_stream.status(),
                         "encoders": segment_process.status()}, "capacities": capacities,
                     "history": list(self.history), "catalog": catalog, **detail,
                     'history_supported': self.telemetry_history is not None,
                     'playing_files_supported': True,
                     'library_management_supported': True,
                     'restart_supported': True, 'accounts_supported': self.management.accounts_supported,
                     'invitations_supported': self.management.accounts_supported,
                     'signup_policy_supported': self.management.accounts_supported,
                     'avatar_upload_supported': self.management.avatar_upload_supported,
                     'journal_supported': True,
                     'connections_supported': self.state.get('_connection_history') is not None}

    def _catalog_loop(self):
        import sqlite3
        import shutil
        from contextlib import closing
        from release_updates import release_overview
        root = Path(self.state.get("BASE", ".")).absolute()
        queries = {"movies.db": {"Films": "SELECT COUNT(*) FROM movies", "Séries": "SELECT COUNT(*) FROM tv_shows", "Épisodes": "SELECT COUNT(*) FROM episodes"},
                   "music.db": {"Titres": "SELECT COUNT(*) FROM tracks", "Albums": "SELECT COUNT(DISTINCT album) FROM tracks", "Artistes": "SELECT COUNT(DISTINCT artist) FROM tracks", "Clips": "SELECT COUNT(*) FROM videos", "Playlists": "SELECT COUNT(*) FROM playlists"}}
        while not self.closed.is_set():
            result = dict(self.catalog)
            for filename, tables in queries.items():
                path = root/"cache"/filename
                try:
                    with closing(sqlite3.connect(path.as_uri()+"?mode=ro", uri=True, timeout=.05)) as conn:
                        conn.set_progress_handler(lambda: int(self.closed.is_set()), 10000)
                        for label, sql in tables.items():
                            try: result[label] = conn.execute(sql).fetchone()[0]
                            except sqlite3.Error: pass
                except sqlite3.Error: pass
            try:
                disk = shutil.disk_usage(root.anchor)
                result["local_disk"] = {"root": root.anchor, "free": disk.free, "total": disk.total}
            except OSError: pass
            result["releases"] = release_overview(root / "dist")
            self.catalog = result
            self.closed.wait(30)

    def _loop(self):
        while not self.closed.is_set():
            try:
                self.collect()
            except Exception as exc:
                self.data = {**self.data, "monitor_error": redact(exc)}
            self.closed.wait(1.5)

    def _gpu_loop(self):
        from app.core.console_gpu import WindowsGPUCollector

        windows = WindowsGPUCollector() if os.name == 'nt' else None
        nvidia = shutil.which('nvidia-smi')
        try:
            while not self.closed.is_set():
                adapters = windows.sample() if windows else []
                secondary = []
                if nvidia and (not adapters or any(row.get('vendor_id') == 0x10DE for row in adapters)):
                    try:
                        result = subprocess.run(
                            [nvidia, '--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu,utilization.encoder,utilization.decoder',
                             '--format=csv,noheader,nounits'], capture_output=True, text=True, errors='replace',
                            timeout=2, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0),
                        )
                        if result.returncode == 0:
                            secondary = nvidia_adapters(result.stdout)
                    except (OSError, subprocess.TimeoutExpired):
                        pass
                self.gpus = tuple(merge_gpu_samples(adapters, secondary))
                self.closed.wait(3)
        finally:
            if windows:
                windows.close()

    def _check_transcoding(self, probe):
        try:
            self._transcoding = {'status': 'ready', **probe()}
        except Exception:
            self._transcoding = {'status': 'unavailable'}

    def start(self, folder=None):
        console = self
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args): pass

            def reply(self, code, data):
                raw = json.dumps(data, ensure_ascii=True, default=str).encode()
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                try: self.wfile.write(raw)
                except (BrokenPipeError,ConnectionResetError): pass

            def authorized(self):
                # Les sites web et les autres machines n'ont aucun accès à ce canal.
                if self.headers.get("Origin") or not hmac.compare_digest(
                        self.headers.get("Authorization", ""), "Bearer "+console.token):
                    self.reply(403, {"error": "Accès local privé"})
                    return False
                return True

            def account_response(self, status, action, *args, event=None):
                try:
                    data = action(*args)
                except (AccountError, AvatarError, InvitationError) as exc:
                    self.reply(exc.status, {'error': str(exc)})
                except sqlite3.Error:
                    self.reply(503, {'error': 'Les comptes sont temporairement indisponibles.'})
                else:
                    if event and data.get('ok') is True:
                        console.journal.record('accounts', event)
                    self.reply(status, data)

            def library_response(self, action, *args, event=None):
                try:
                    data = action(*args)
                except LibraryPreferenceError as exc:
                    self.reply(exc.status, {'error': str(exc)})
                else:
                    if event:
                        console.journal.record('library', event)
                    self.reply(200, data)

            def do_GET(self):
                if not self.authorized(): return
                if self.path == "/snapshot": self.reply(200, console.data)
                elif self.path == '/incidents': self.reply(200, console.incidents())
                elif self.path == '/sources': self.reply(200,{'sources':console.management.source_rows(),'drives':os.listdrives() if hasattr(os,'listdrives') else ['/']})
                elif self.path == '/libraries': self.library_response(console.management.libraries)
                elif self.path == '/requests': self.reply(200,console.management.requests())
                elif self.path == '/recordings-settings':
                    try:
                        import livetv
                        self.reply(200, livetv.get_dvr().get_settings())
                    except Exception as exc:
                        self.reply(503, {'error': f'Enregistreur indisponible : {redact(exc)}'})
                elif urlsplit(self.path).path == '/playing-file':
                    parameters = parse_qs(urlsplit(self.path).query, keep_blank_values=True)
                    devices, keys = parameters.get('device', []), parameters.get('key', [])
                    if (len(devices) != 1 or not 1 <= len(devices[0]) <= 150
                            or len(keys) != 1 or not re.fullmatch('[a-f0-9]{24}', keys[0])):
                        self.reply(400, {'error': 'Référence de lecture invalide.'})
                        return
                    current = console._playing_files.get(devices[0])
                    if current is None:
                        self.reply(404, {'error': 'Le fichier de cette lecture est indisponible.'})
                        return
                    try:
                        kind = {'music': 'music', 'movie': 'movies', 'episode': 'series'}[current.kind]
                        roots = [row['path'] for row in console.management.roots() if row['kind'] == kind]
                        file = current.authorize(keys[0], roots, console.state.get('_library_of_path'))
                    except FileNotFoundError:
                        file = None
                    except (OSError, ValueError, media_storage.Unavailable):
                        self.reply(503, {'error': 'Le volume du fichier ne répond pas.'})
                        return
                    latest = console._playing_files.get(devices[0])
                    if file is None or latest is None or latest.key != current.key:
                        self.reply(404, {'error': 'La lecture ou son fichier a changé.'})
                    else:
                        self.reply(200, file)
                elif self.path == '/accounts': self.account_response(200, console.management.accounts)
                elif self.path == '/invitations': self.account_response(200, console.management.invitations)
                elif self.path == '/signup-policy': self.account_response(200, console.management.signup_settings)
                elif urlsplit(self.path).path == '/browse':
                    try:
                        parameters=parse_qs(urlsplit(self.path).query)
                        path=parameters.get('path',[''])[0]
                        if not path or not os.path.isabs(path): raise ValueError('Chemin absolu requis')
                        self.reply(200,console.management.browse(path,int(parameters.get('offset',[0])[0]),parameters.get('q',[''])[0]))
                    except (OSError,ValueError) as exc: self.reply(503,{'error':str(exc)})
                elif urlsplit(self.path).path == "/logs":
                    try: since = int(parse_qs(urlsplit(self.path).query).get("since", [0])[0])
                    except ValueError: since = 0
                    rows = console.logs
                    self.reply(200, {"items": [r for r in rows if r.get("seq", 0) > since],
                                     "last_seq": rows[-1].get("seq", 0) if rows else 0})
                elif urlsplit(self.path).path == '/journal':
                    try: since = max(0, int(parse_qs(urlsplit(self.path).query).get('since', [0])[0]))
                    except ValueError: since = 0
                    self.reply(200, console.journal.since(since))
                elif urlsplit(self.path).path == '/history':
                    query = parse_qs(urlsplit(self.path).query, keep_blank_values=True)
                    try:
                        values = query.get('minutes', ['15'])
                        if len(values) != 1 or int(values[0]) not in HISTORY_BUCKET_SECONDS:
                            raise ValueError('Période invalide')
                        minutes = int(values[0])
                    except ValueError:
                        self.reply(400, {'error': 'Période d’historique invalide.'})
                        return
                    try:
                        self.reply(200, console.telemetry_history.read(minutes))
                    except (OSError, sqlite3.Error, ValueError):
                        self.reply(503, {'error': 'Historique des mesures temporairement indisponible.'})
                elif urlsplit(self.path).path == '/connections':
                    history = console.state.get('_connection_history')
                    if history is None:
                        self.reply(404, {'error': 'Historique de connexion indisponible'})
                        return
                    query = parse_qs(urlsplit(self.path).query)
                    try:
                        limit = max(1, min(200, int(query.get('limit', [100])[0])))
                        since = int(query['since'][0]) if 'since' in query else None
                        before = int(query['before'][0]) if 'before' in query else None
                        if (since is not None and before is not None or
                                any(not 0 <= value < 2**63 for value in (since, before) if value is not None)):
                            raise ValueError('Curseur invalide')
                    except ValueError:
                        self.reply(400, {'error': 'Paramètres de l’historique invalides'})
                        return
                    try:
                        self.reply(200, history.page(limit=limit, since=since, before=before))
                    except (OSError, sqlite3.Error, ValueError):
                        self.reply(503, {'error': 'L’historique de connexion est temporairement indisponible.'})
                elif urlsplit(self.path).path in ('/watch-history', '/match/search', '/match/tmdb', '/schedule', '/remote'):
                    route = urlsplit(self.path).path
                    query = {k: v[0] for k, v in parse_qs(urlsplit(self.path).query).items() if v}
                    try:
                        if route == '/watch-history':
                            data = console_plex.watch_history(console.state, query.get('days', 30), query.get('limit', 300))
                        elif route == '/match/search':
                            data = console_plex.match_search(console.state, query.get('q', ''))
                        elif route == '/match/tmdb':
                            data = console_plex.match_candidates(console.state, query.get('q', ''), query.get('kind', 'movie'))
                        elif route == '/schedule':
                            data = console.scheduler.status()
                        else:
                            data = console_plex.remote_status(console)
                    except ValueError:
                        self.reply(400, {'error': 'Paramètres incorrects'}); return
                    except (RuntimeError, OSError, sqlite3.Error) as exc:
                        self.reply(503, {'error': redact(exc) if isinstance(exc, RuntimeError) else 'Service temporairement indisponible.'}); return
                    self.reply(200, data)
                else: self.reply(404, {"error": "Route inconnue"})

            def do_POST(self):
                if not self.authorized(): return
                try:
                    size = int(self.headers.get("Content-Length", "0"))
                    maximum = MAX_AVATAR_BASE64 + 8192 if self.path in ('/accounts', '/accounts/owner') else 8192
                    if not 0 < size <= maximum:
                        self.reply(413, {'error': 'Le formulaire dépasse la taille permise.'})
                        return
                    data = json.loads(self.rfile.read(size))
                    if self.path == "/pause":
                        media_work.pause_background(bool(data["paused"]))
                    elif self.path == '/restart-when-idle':
                        from app.core.restart_gate import gate
                        ready = data.get('pid') == os.getpid() and gate.reserve(console.playback_busy)
                        self.reply(200, {'ready': ready}); return
                    elif self.path == '/prepare-stop':
                        # Fermer l'écoute AVANT TerminateProcess : même une lecture
                        # disque qui reste coincée ne doit plus retenir le port HTTP.
                        callback = console.state.get('_prepare_server_stop')
                        if data.get('pid') != os.getpid() or not callable(callback):
                            self.reply(409, {'error': 'Ce serveur ne peut pas préparer son arrêt'}); return
                        callback()
                    elif self.path == "/budget":
                        media_work.set_download_budget(int(data["mbps"]))
                    elif self.path == "/cancel":
                        downloader = console.state.get("_ytdl")
                        if not downloader or not downloader.cancel(int(data["id"]), admin=True):
                            self.reply(409, {"error": "Cette tâche est déjà terminée"}); return
                    elif self.path == '/sources/add':
                        return self.library_response(console.management.add_source, data)
                    elif self.path == '/sources/remove':
                        console.management.remove_source(data['id'])
                    elif self.path in ('/libraries/add', '/libraries/update', '/libraries/remove'):
                        action = self.path.rsplit('/', 1)[1]
                        return self.library_response(console.management.change_library, action, data,
                                                     event='Bibliothèques mises à jour')
                    elif self.path == '/requests/update': console.management.request_update(data)
                    elif self.path == '/recordings-settings':
                        try:
                            import livetv
                            from app.core.live_dvr import DvrError
                            settings = livetv.get_dvr().update_settings(data)
                        except DvrError as exc:
                            self.reply(exc.status, {'error': str(exc)}); return
                        console.journal.record('library', 'Réglages des enregistrements TV modifiés')
                        self.reply(200, settings); return
                    elif self.path == '/accounts':
                        return self.account_response(201, console.management.create_account, data, event='Compte membre créé')
                    elif self.path == '/accounts/owner':
                        return self.account_response(201, console.management.create_owner, data, event='Premier administrateur créé')
                    elif self.path == '/accounts/access':
                        return self.account_response(200, console.management.update_account_access, data, event='Accès d’un membre modifiés')
                    elif self.path == '/accounts/delete':
                        return self.account_response(200, console.management.delete_member, data, event='Compte membre supprimé')
                    elif self.path == '/invitations':
                        return self.account_response(201, console.management.create_invitation, data, event='Invitation créée')
                    elif self.path == '/invitations/revoke':
                        return self.account_response(200, console.management.revoke_invitation, data, event='Invitation révoquée')
                    elif self.path == '/signup-policy':
                        return self.account_response(200, console.management.update_signup_settings, data,
                                                     event='Réglage de création de comptes modifié')
                    elif self.path == '/scan': console.management.scan(data.get('kind','all'))
                    elif self.path in ('/match/apply', '/schedule', '/schedule/run', '/remote/test', '/remote/upnp'):
                        try:
                            if self.path == '/match/apply':
                                result = console_plex.match_apply(console.state, data)
                                if result.get('ok'):
                                    console.journal.record('library', 'Correspondance corrigée')
                            elif self.path == '/schedule':
                                result = console.scheduler.update(data)
                            elif self.path == '/schedule/run':
                                result = console.scheduler.run(data['task'])
                            elif self.path == '/remote/test':
                                result = console_plex.remote_test(console)
                            else:
                                result = console_plex.upnp_open(console)
                        except RuntimeError as exc:
                            self.reply(503, {'error': redact(exc)}); return
                        except sqlite3.Error:
                            self.reply(503, {'error': 'Catalogue temporairement indisponible.'}); return
                        self.reply(200, result); return
                    else:
                        self.reply(404, {"error": "Action inconnue"}); return
                    self.reply(200, {"ok": True})
                except (ValueError, KeyError, TypeError):
                    self.reply(400, {"error": "Paramètres incorrects"})

        self.http = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.http.daemon_threads = True
        target = Path(folder) if folder else private_folder()
        target.mkdir(parents=True, exist_ok=True)
        descriptor = target/"connection.json"
        temp = descriptor.with_suffix(".tmp")
        temp.write_text(json.dumps({"pid": os.getpid(), "port": self.http.server_port,
                                   "created": __import__('psutil').Process().create_time(),
                                   "token": self.token, "root": str(self.state.get("BASE", "")),
                                   "server_port": self.port}), encoding="utf-8")
        try: temp.chmod(0o600)
        except OSError: pass
        temp.replace(descriptor)
        root = Path(self.state.get('BASE') or target)
        self.telemetry_history = TelemetryHistory(root / 'cache' / 'dashboard_history.db')
        self.telemetry_history.start()
        threading.Thread(target=self.http.serve_forever, name="cv-console-http", daemon=True).start()
        threading.Thread(target=self._loop, name="cv-console-metrics", daemon=True).start()
        threading.Thread(target=self._gpu_loop, name="cv-console-gpu", daemon=True).start()
        probe = self.state.get('_probe_console_transcoding')
        if callable(probe):
            threading.Thread(target=self._check_transcoding, args=(probe,),
                             name="cv-console-transcoding", daemon=True).start()
        threading.Thread(target=self._catalog_loop, name="cv-console-catalog", daemon=True).start()
        self.scheduler.start()
        return self

    def stop(self):
        self.closed.set()
        if self.http:
            self.http.shutdown()
            self.http.server_close()
        if self.telemetry_history is not None:
            self.telemetry_history.stop()


def start(state, port, dispatcher=None):
    try:
        return Console(state, port, dispatcher).start()
    except Exception as exc:
        print(f"[console] supervision indisponible : {type(exc).__name__}")
        return None
