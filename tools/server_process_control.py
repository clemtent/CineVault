"""Contrôle local des processus CinéVault, sans importer le serveur.

L'identité repose sur le vrai script, le dossier courant et le port, jamais sur
le seul nom python.exe. Le PID et sa date de création sont revérifiés avant kill.
"""
from __future__ import annotations

import json
import ctypes
import os
from pathlib import Path
import subprocess
import sys
import time
import tempfile
import urllib.request

import psutil


PYTHON_NAMES = {"python", "python.exe", "pythonw.exe", "python3", "python3.exe", "py.exe"}


def canonical(path):
    return os.path.normcase(os.path.realpath(os.path.abspath(path)))


def script_identity(argv, cwd, root):
    """Résout aussi « python server.py » et refuse « python -c … server.py »."""
    for i, argument in enumerate(argv[1:], 1):
        if argument in {"-c", "-m"}:
            if argument == "-m" and argv[i+1:i+2] == ["server"] and canonical(cwd) == canonical(root):
                return i+1
            return None
        if Path(argument).name.casefold() == "server.py":
            script = argument if os.path.isabs(argument) else os.path.join(cwd, argument)
            return i if canonical(script) == canonical(os.path.join(root, "server.py")) else None
    return None


def declared_port(argv, script_index, environ):
    try:
        raw = environ.get("PORT") or (argv[script_index+1] if len(argv) > script_index+1 else 5174)
        return int(raw)
    except (ValueError, TypeError):
        return None


def listeners(port):
    return {c.pid for c in psutil.net_connections(kind="tcp")
            if c.status == psutil.CONN_LISTEN and c.laddr.port == port and c.pid}


def discover(root, port):
    matches, denied = [], []
    for process in psutil.process_iter(["pid", "name"]):
        name = (process.info.get("name") or "").casefold()
        if name not in PYTHON_NAMES and not (name.startswith("python3.") and name.endswith(".exe")):
            continue
        try:
            if process.pid == os.getpid():
                continue
            argv = process.cmdline()
            index = script_identity(argv, process.cwd(), root)
            if index is None:
                continue
            try:
                env = process.environ()
            except psutil.AccessDenied:
                env = {}
            if declared_port(argv, index, env) != port:
                continue
            matches.append({"pid": process.pid, "created": process.create_time(), "port": port})
        except psutil.AccessDenied:
            denied.append(process.pid)
        except (psutil.NoSuchProcess, psutil.ZombieProcess, OSError):
            continue
    return matches, denied


def same_process(identity):
    try:
        process = psutil.Process(identity["pid"])
        return process if abs(process.create_time()-identity["created"]) < .01 and process.is_running() else None
    except (psutil.NoSuchProcess, psutil.ZombieProcess):
        return None


def windows_state(pid):
    """Distingue un refus de droits d'un arrêt déjà engagé, bloqué dans Windows."""
    if os.name != "nt":
        return {}
    from ctypes import wintypes
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
    kernel.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    handle = kernel.OpenProcess(0x1000 | 0x100000, False, pid)
    if not handle:
        return {"access_denied": ctypes.get_last_error() == 5}
    try:
        code = wintypes.DWORD()
        if not kernel.GetExitCodeProcess(handle, ctypes.byref(code)):
            return {}
        waiting = kernel.WaitForSingleObject(handle, 0) == 258
        return {"exit_code": code.value, "kernel_pending": code.value != 259 and waiting}
    finally:
        kernel.CloseHandle(handle)


def elevated_stop(root, port):
    """UAC Windows, sans console ni commande shell ; le script revérifie les cibles."""
    from ctypes import wintypes
    class ShellInfo(ctypes.Structure):
        _fields_ = [("cbSize", wintypes.DWORD), ("fMask", ctypes.c_ulong),
                    ("hwnd", wintypes.HWND), ("lpVerb", wintypes.LPCWSTR),
                    ("lpFile", wintypes.LPCWSTR), ("lpParameters", wintypes.LPCWSTR),
                    ("lpDirectory", wintypes.LPCWSTR), ("nShow", ctypes.c_int),
                    ("hInstApp", wintypes.HINSTANCE), ("lpIDList", ctypes.c_void_p),
                    ("lpClass", wintypes.LPCWSTR), ("hkeyClass", wintypes.HKEY),
                    ("dwHotKey", wintypes.DWORD), ("hIcon", wintypes.HANDLE),
                    ("hProcess", wintypes.HANDLE)]
    with tempfile.TemporaryDirectory(prefix="cv-force-elevated-") as folder:
        request, output = Path(folder)/"request.json", Path(folder)/"result.json"
        request.write_text(json.dumps({"operation": "stop", "root": root, "port": port}), encoding="utf-8")
        executable = Path(sys.executable)
        hidden = executable.with_name("pythonw.exe")
        if hidden.is_file(): executable = hidden
        info = ShellInfo()
        info.cbSize, info.fMask, info.nShow = ctypes.sizeof(info), 0x40 | 0x400, 0
        info.lpVerb, info.lpFile = "runas", str(executable)
        info.lpParameters = subprocess.list2cmdline([str(Path(__file__).resolve()),
            "--elevated-request", str(request), str(output)])
        shell = ctypes.WinDLL("shell32", use_last_error=True)
        shell.ShellExecuteExW.argtypes = [ctypes.POINTER(ShellInfo)]
        if not shell.ShellExecuteExW(ctypes.byref(info)):
            error = ctypes.get_last_error()
            return {"ok": False, "port_free": False, "errors": [
                "Autorisation administrateur annulée dans Windows." if error == 1223 else
                f"Windows n’a pas pu lancer l’arrêt administrateur (code {error})."]}
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        try:
            # L'UAC a déjà reçu le choix de l'utilisateur avant de rendre ce handle.
            if not info.hProcess or kernel.WaitForSingleObject(info.hProcess, 30000) == 258:
                return {"ok": False, "port_free": False, "errors": ["L’arrêt administrateur n’a pas répondu à temps."]}
            return json.loads(output.read_text(encoding="utf-8"))
        finally:
            if info.hProcess: kernel.CloseHandle(info.hProcess)


def prepare_stop(root, port, identities, folder=None):
    """Libère l'écoute via le canal privé, même si la file Waitress est saturée.

    Une ancienne version ou un serveur déjà en terminaison peut ne plus répondre :
    l'échec n'empêche jamais l'arrêt forcé. Aucun jeton n'est écrit dans les logs.
    """
    target = Path(folder) if folder else Path(os.environ.get('LOCALAPPDATA') or Path.home()/'.local'/'share')/'CineVaultServer'
    try:
        descriptor = json.loads((target/'connection.json').read_text(encoding='utf-8'))
        identity = next((i for i in identities if i['pid'] == descriptor.get('pid') and
                         abs(i['created']-float(descriptor.get('created', 0))) < .01), None)
        if (not identity or not same_process(identity) or
            canonical(descriptor.get('root', '')) != canonical(root) or
            descriptor.get('server_port') != port):
            return False
        control_port = int(descriptor['port'])
        if not 1 <= control_port <= 65535: return False
        request = urllib.request.Request(f'http://127.0.0.1:{control_port}/prepare-stop',
            headers={'Authorization': 'Bearer '+descriptor['token'], 'Content-Type': 'application/json'},
            data=json.dumps({'pid': identity['pid']}).encode())
        # Ignorer les proxys système : ce canal reste exclusivement sur loopback.
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=1.2) as reply:
            return reply.status == 200 and json.load(reply).get('ok') is True
    except (OSError, ValueError, KeyError, TypeError, StopIteration):
        return False


def stop(root, port):
    matches, denied = discover(root, port)
    prepared = prepare_stop(root, port, matches)
    stopped, survivors, failures = [], [], []
    ancestors = {p.pid for p in psutil.Process().parents()} | {os.getpid()}
    for identity in matches:
        if identity["pid"] in ancestors:
            failures.append("Un processus parent du contrôleur ne peut pas être arrêté.")
            continue
        process = same_process(identity)
        if not process:
            continue
        # Garder les identités des enfants AVANT l'arrêt du parent : même si
        # Windows les réattribue ensuite, les survivants restent vérifiables.
        descendants = []
        try:
            for child in process.children(recursive=True):
                try: descendants.append({"pid": child.pid, "created": child.create_time()})
                except psutil.NoSuchProcess: pass
            if not same_process(identity):
                continue
            if os.name == "nt":
                result = subprocess.run(["taskkill.exe", "/PID", str(process.pid), "/T", "/F"],
                                        capture_output=True, text=True, errors="replace", timeout=8,
                                        creationflags=subprocess.CREATE_NO_WINDOW)
                if result.returncode and same_process(identity):
                    process.kill()
            else:
                process.kill()
            pending = []
            for candidate in [*descendants, identity]:
                alive = same_process(candidate)
                if alive:
                    alive.kill()
                    pending.append(alive)
            if pending:
                _, alive = psutil.wait_procs(pending, timeout=3)
                survivors.extend(p.pid for p in alive)
            stopped.append(identity["pid"])
        except psutil.AccessDenied:
            failures.append("Windows refuse l’arrêt : ouvre CinéVault Serveur en tant qu’administrateur.")
        except (psutil.NoSuchProcess, psutil.ZombieProcess):
            pass
        except (OSError, subprocess.TimeoutExpired) as exc:
            failures.append(str(exc))
    deadline = time.monotonic()+3
    remaining = [p for p in matches if same_process(p)]
    occupied = listeners(port)
    while (remaining or occupied) and time.monotonic() < deadline and not failures:
        time.sleep(.1)
        remaining = [p for p in matches if same_process(p)]
        occupied = listeners(port)
    blockers = [{"pid": pid, **windows_state(pid)} for pid in sorted(occupied | set(survivors))]
    pending = [p["pid"] for p in blockers if p.get("kernel_pending")]
    if pending:
        failures = [f"Arrêt forcé déjà exécuté, mais Windows conserve le processus {', '.join(map(str, pending))} "
                    f"en attente d’entrées/sorties. Le port {port} n’est pas libéré. "
                    "Un redémarrage de Windows peut être nécessaire ; relancer le serveur ne débloque pas cet état."]
    elif occupied and not failures:
        failures = [f"Le port {port} reste occupé (PID {', '.join(map(str, sorted(occupied)))}). " +
                    ("Le processus ne correspond pas au serveur configuré." if not matches else
                     "Windows n’a pas confirmé la fin de l’arrêt forcé.")]
    needs_elevation = os.name == "nt" and not pending and (
        bool(set(denied) & occupied) or any(p.get("access_denied") for p in blockers) or
        any("administrateur" in error for error in failures))
    return {"ok": not remaining and not occupied and not survivors and not failures,
            "stopped": stopped, "remaining": remaining, "survivors": survivors,
            "port_free": not occupied, "listeners": sorted(occupied), "errors": failures,
            "access_denied": denied, "blockers": blockers, "kernel_pending": pending,
            "needs_elevation": needs_elevation, "prepared": prepared}


def execute(payload):
    root = str(payload.get("root") or "")
    port = int(payload.get("port", 5174))
    if not root or not os.path.isabs(root) or not 1 <= port <= 65535:
        raise ValueError("Dossier ou port invalide")
    action = payload.get("operation")
    if action == "inspect":
        matches, denied = discover(root, port)
        for identity in matches:
            identity.update(windows_state(identity['pid']))
        return {"ok": True, "matches": matches, "listeners": sorted(listeners(port)), "access_denied": denied}
    if action == "stop":
        result = stop(root, port)
        if result.get("needs_elevation") and payload.get("allow_elevation") and os.name == "nt":
            return elevated_stop(root, port)
        return result
    raise ValueError("Opération inconnue")


def main():
    try:
        elevated = len(sys.argv) == 4 and sys.argv[1] == "--elevated-request"
        if elevated:
            request, output = Path(sys.argv[2]).resolve(), Path(sys.argv[3]).resolve()
            if request.parent != output.parent or request.stat().st_size > 32768:
                raise ValueError("Requête locale invalide")
            payload = json.loads(request.read_text(encoding="utf-8"))
            if payload.get("operation") != "stop": raise ValueError("Arrêt uniquement")
            payload.pop("allow_elevation", None)
        else:
            payload = json.loads(sys.stdin.readline(32768))
        result = execute(payload)
    except Exception as exc:
        result = {"ok": False, "errors": [str(exc)]}
    if len(sys.argv) == 4 and sys.argv[1] == "--elevated-request":
        # Aucun stdout avec pythonw lancé par ShellExecuteEx.
        Path(sys.argv[3]).write_text(json.dumps(result), encoding="utf-8")
    else:
        print(json.dumps(result, ensure_ascii=True), flush=True)


if __name__ == "__main__":
    main()
