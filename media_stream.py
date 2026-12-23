"""Lecture média isolée et bornée ; aucun accès NAS dans la boucle réseau WSGI.

Un enfant lit chaque fichier, avec deux blocs d'avance maximum. Les accès noyau
bloqués restent dans cet enfant ; la requête HTTP garde un délai et s'arrête.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import queue
import sys
import threading
import time

from app.core import hidden_subprocess as subprocess
import media_storage

BLOCK = 64 * 1024
try:
    READ_TIMEOUT = max(1., min(30., float(os.environ.get('CV_STREAM_READ_TIMEOUT', '8'))))
except ValueError:
    READ_TIMEOUT = 8.
_lock = threading.Lock()
_processes = {}
_slots = threading.BoundedSemaphore(24)


class ReadUnavailable(OSError):
    pass


class BoundedPipe:
    """Pompe bornée ; attente interruptible même si read() ne revient jamais."""
    def __init__(self, stream, timeout=READ_TIMEOUT, disconnected=None):
        self.stream, self.timeout = stream, timeout
        self.disconnected = disconnected or (lambda: False)
        self.stopped = threading.Event()
        self.messages = queue.Queue(maxsize=2)
        self.thread = threading.Thread(target=self._pump, name='cv-media-pipe', daemon=True)
        self.thread.start()

    def _put(self, value):
        while not self.stopped.is_set():
            try:
                self.messages.put(value, timeout=.1)
                return
            except queue.Full:
                pass

    def _pump(self):
        try:
            while not self.stopped.is_set():
                block = self.stream.read(BLOCK)
                if not block:
                    self._put(None)
                    return
                self._put(block)
        except (OSError, ValueError) as error:
            self._put(error)

    def next(self):
        deadline = time.monotonic() + self.timeout
        while not self.stopped.is_set():
            if self.disconnected():
                raise ReadUnavailable('Le lecteur a fermé sa connexion.')
            left = deadline-time.monotonic()
            if left <= 0:
                raise ReadUnavailable('Le stockage ou le convertisseur ne fournit plus de données.')
            try:
                block = self.messages.get(timeout=min(.2, left))
            except queue.Empty:
                continue
            if isinstance(block, Exception):
                raise ReadUnavailable(str(block)) from block
            return block or b''
        return b''

    def close(self):
        self.stopped.set()
        if threading.current_thread() is not self.thread:
            self.thread.join(timeout=.3)


def _reap():
    with _lock:
        dead = [p for p, (_, state) in _processes.items() if state != 'active' and p.poll() is not None]
        for process in dead:
            _processes.pop(process)
            _slots.release()
    for process in dead:
        for pipe in (process.stdin, process.stdout):
            if pipe is not None:
                try: pipe.close()
                except (OSError, ValueError): pass


def status():
    _reap()
    with _lock:
        return {'active': len(_processes), 'limit': 24, 'read_timeout': READ_TIMEOUT,
                'pending_stop': sum(state == 'pending' for _, state in _processes.values())}


class MediaFile:
    """Fichier seekable logique ; seul l'enfant ouvre réellement le fichier média."""
    def __init__(self, path, size, disconnected=None):
        self.path, self.size, self.position = str(path), size, 0
        self.end = size
        self.disconnected = disconnected
        self.process = self.reader = None
        self.buffer = b''
        self.closed = False

    def seekable(self): return True
    def tell(self): return self.position

    def seek(self, offset, whence=0):
        position = offset + (self.position if whence == 1 else self.size if whence == 2 else 0)
        if position < 0 or whence not in (0, 1, 2): raise ValueError('Position média invalide')
        if position == self.position: return position
        if self.process is not None:
            self._stop()
        self.position, self.buffer = position, b''
        return position

    def _start(self):
        _reap()
        volume = media_storage._volume(self.path)
        if not _slots.acquire(blocking=False):
            raise ReadUnavailable('Les lecteurs de fichiers sont momentanément occupés.')
        with _lock:
            if any(v == volume and state == 'pending' and p.poll() is None
                   for p, (v, state) in _processes.items()):
                _slots.release()
                raise ReadUnavailable('Ce volume attend encore la fin d’une lecture disque bloquée.')
        process = None
        try:
            process = subprocess.Popen([sys.executable, '-u', str(Path(__file__).absolute()), '--reader'],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
            self.process = process
            with _lock: _processes[process] = (volume, 'active')
            process.stdin.write((json.dumps({'path':self.path, 'start':self.position,
                                            'length':max(0,self.end-self.position)})+'\n').encode())
            process.stdin.close()
            self.reader = BoundedPipe(process.stdout, disconnected=self.disconnected)
        except Exception:
            if process is None: _slots.release()
            else: self._stop()
            raise

    def prime(self):
        """Confirmer les premiers octets avant la réponse HTTP, sans avancer le fichier."""
        if self.closed or self.position >= self.end: return
        if self.process is None: self._start()
        if not self.buffer:
            try:
                self.buffer = self.reader.next()
            except ReadUnavailable:
                self._stop()
                raise
            if not self.buffer:
                if self.position < self.end:
                    self._stop()
                    raise ReadUnavailable('Le fichier média s’est interrompu avant la fin.')
                return b''

    def read(self, size=-1):
        if self.closed or self.position >= self.end or size == 0: return b''
        self.prime()
        count = len(self.buffer) if size < 0 else min(size, len(self.buffer))
        result, self.buffer = self.buffer[:count], self.buffer[count:]
        self.position += len(result)
        return result

    def _stop(self):
        process, reader = self.process, self.reader
        self.process = self.reader = None
        if reader is not None: reader.stopped.set()
        if process is not None:
            with _lock:
                if process in _processes:
                    volume, _ = _processes[process]
                    _processes[process] = (volume, 'closing')
            try:
                if process.poll() is None: process.kill()
                process.wait(timeout=.2)
            except (OSError, subprocess.TimeoutExpired):
                with _lock:
                    if process in _processes:
                        volume, _ = _processes[process]
                        _processes[process] = (volume, 'pending')
        if reader is not None: reader.close()
        _reap()

    def close(self):
        if self.closed: return
        self.closed = True
        self.buffer = b''
        self._stop()


def send_file(path, *, mimetype=None, conditional=True, as_attachment=False,
              download_name=None, max_age=None):
    """Même contrat Flask/Range/HEAD/ETag, sans open/stat réseau dans le parent."""
    from flask import request, send_file as flask_send_file
    info = media_storage.stat(path)
    file = MediaFile(path, info.st_size, request.environ.get('waitress.client_disconnected'))
    # Le wrapper natif Waitress lit les fichiers depuis son thread réseau unique.
    # Le wrapper Werkzeug doit rester dans le worker de cette seule requête.
    request.environ.pop('wsgi.file_wrapper', None)
    etag = hashlib.sha256(f'{path}|{info.st_size}|{info.st_mtime_ns}'.encode()).hexdigest()
    try:
        response = flask_send_file(file, mimetype=mimetype, conditional=False,
            as_attachment=as_attachment, download_name=download_name or Path(path).name,
            etag=etag, last_modified=info.st_mtime, max_age=max_age)
        response.content_length = info.st_size
        response.headers['Accept-Ranges'] = 'bytes'
        if conditional:
            response.make_conditional(request.environ, accept_ranges=True, complete_length=info.st_size)
        if response.status_code == 206:
            file.end = response.content_range.stop
            file.seek(response.content_range.start)
        if request.method == 'GET' and response.status_code in (200,206):
            file.prime()
        response.call_on_close(file.close)
        return response
    except Exception:
        file.close()
        raise


def _worker():
    payload = json.loads(sys.stdin.buffer.readline(32768))
    remaining = int(payload['length'])
    with open(payload['path'], 'rb') as source:
        source.seek(int(payload['start']))
        while remaining > 0:
            block = source.read(min(BLOCK, remaining))
            if not block: break
            sys.stdout.buffer.write(block)
            remaining -= len(block)


if __name__ == '__main__' and '--reader' in sys.argv:
    try: _worker()
    except (OSError, ValueError): sys.exit(1)
