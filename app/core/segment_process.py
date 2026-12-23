"""Conversions courtes : délai global, entrée/sorties bornées et enfants comptés.

communicate(timeout=...) écrit stdin sans délai sur Windows. Un encodeur bloqué
avant de lire son audio peut donc retenir un worker HTTP indéfiniment.
"""
from __future__ import annotations

from dataclasses import dataclass
import threading
import time

from app.core import hidden_subprocess as subprocess

_lock = threading.Lock()
_entries = {}
LIMIT = 12
MAX_OUTPUT = 64 * 1024 * 1024
MAX_ERROR = 128 * 1024


class Unavailable(OSError):
    retry_after = 3


class Cancelled(OSError):
    """Préchargement devenu inutile (le lecteur a sauté ailleurs) : ffmpeg arrêté."""


class InputFailure(OSError):
    """Audio extrait invalide : le repli vers une commande unique reste possible."""


@dataclass
class Result:
    stdout: bytes
    stderr: bytes
    returncode: int


def _reap():
    ready = []
    with _lock:
        for ticket, entry in list(_entries.items()):
            process = entry['process']
            if (entry['finished'] and process is not None and process.poll() is not None
                    and not any(t.is_alive() for t in entry['threads'])):
                ready.append(process)
                del _entries[ticket]
    for process in ready:
        for pipe in (process.stdin, process.stdout, process.stderr):
            if pipe is not None:
                try: pipe.close()
                except (OSError, ValueError): pass


def status():
    _reap()
    with _lock:
        return {'active': len(_entries), 'limit': LIMIT,
                'pending_stop': sum(e['finished'] for e in _entries.values())}


def run(command, *, timeout=45, input_factory=None, volume='', max_output=MAX_OUTPUT, cancel=None):
    """Aucun read, write, join ou wait non borné dans le thread appelant.
    `cancel()` vrai → le convertisseur est arrêté (Cancelled)."""
    _reap()
    ticket = object()
    entry = {'process': None, 'threads': [], 'finished': False, 'volume': volume}
    with _lock:
        if len(_entries) >= LIMIT or any(e['finished'] and e['volume'] == volume for e in _entries.values()):
            raise Unavailable('Un convertisseur attend encore son arrêt. Réessaie dans quelques secondes.')
        _entries[ticket] = entry
    process = None
    cancelled = False
    stopped = threading.Event()
    changed = threading.Event()
    buffers = {'out': bytearray(), 'err': bytearray()}
    failures = []
    deadline = time.monotonic() + timeout

    def fail(message):
        failures.append(message)
        changed.set()

    def capture(pipe, key):
        try:
            while not stopped.is_set():
                block = pipe.read(32768)
                if not block: break
                target = buffers[key]
                if key == 'out' and len(target) + len(block) > max_output:
                    fail(Unavailable('Sortie du convertisseur trop volumineuse.'))
                    break
                target.extend(block)
                if key == 'err' and len(target) > MAX_ERROR:
                    del target[:-MAX_ERROR]
        except (OSError, ValueError) as error:
            if not stopped.is_set(): fail(Unavailable(str(error)))
        finally:
            changed.set()

    def write_input():
        try:
            data = input_factory()
            if stopped.is_set(): return
            remaining = memoryview(data)
            while remaining and not stopped.is_set():
                count = process.stdin.write(remaining[:32768])
                if not count: raise OSError('Le convertisseur ne lit plus son entrée audio.')
                remaining = remaining[count:]
        except Exception as error:
            fail(error if isinstance(error, (Unavailable, Cancelled)) else InputFailure(f'Entrée audio : {error}'))
        finally:
            # Seul le rédacteur ferme stdin : pas de fermeture concurrente d'un write.
            try: process.stdin.close()
            except (OSError, ValueError): pass
            changed.set()

    try:
        process = subprocess.Popen(command, stdin=subprocess.PIPE if input_factory else subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
        entry['process'] = process
        threads = [threading.Thread(target=capture, args=(process.stdout, 'out'), daemon=True, name='cv-segment-out'),
                   threading.Thread(target=capture, args=(process.stderr, 'err'), daemon=True, name='cv-segment-err')]
        if input_factory:
            threads.append(threading.Thread(target=write_input, daemon=True, name='cv-segment-in'))
        entry['threads'] = threads
        for thread in threads: thread.start()
        while True:
            if failures: raise failures[0]
            if cancel is not None and cancel():
                cancelled = True
                raise Cancelled('Préchargement abandonné.')
            if process.poll() is not None and not any(t.is_alive() for t in threads):
                return Result(bytes(buffers['out']), bytes(buffers['err']), process.returncode)
            left = deadline - time.monotonic()
            if left <= 0: raise Unavailable('Le convertisseur a dépassé son délai global.')
            changed.wait(min(.05, left))
            changed.clear()
    finally:
        stopped.set()
        if process is None:
            with _lock: _entries.pop(ticket, None)
        else:
            if process.poll() is None:
                try: process.kill()
                except OSError: pass
            # Arrêt demandé (thread de préchargement) : on attend vraiment la fin, sinon
            # l'entrée « en arrêt » bloquerait le segment réclamé sur le même disque.
            try: process.wait(timeout=1.0 if cancelled else .15)
            except (OSError, subprocess.TimeoutExpired): pass
            for thread in entry['threads']:
                if thread.ident is not None: thread.join(timeout=.1)
            with _lock: entry['finished'] = True
            _reap()
