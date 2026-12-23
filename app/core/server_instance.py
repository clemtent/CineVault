"""Réserve le vrai port avant les imports et les tâches de fond du serveur.

Windows SO_REUSEADDR autorise deux serveurs sur le même port. Un socket exclusif
conservé jusqu'à Waitress empêche ce partage et la course entre test et démarrage.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import sys
import time


def configured_port(argv=None, environ=None):
    args = sys.argv if argv is None else argv
    env = os.environ if environ is None else environ
    port = int(env.get('PORT') or (args[1] if len(args) > 1 else 5174))
    if not 1 <= port <= 65535:
        raise ValueError('Le port doit être compris entre 1 et 65535.')
    return port


def reserve_listener(port, host='0.0.0.0'):
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        listener.set_inheritable(False)
        if os.name == 'nt':
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        else:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind((host, port))
        listener.listen(128)
        return listener
    except BaseException:
        listener.close()
        raise


def startup_listener(script):
    port = None
    try:
        port = configured_port()
        return reserve_listener(port)
    except (OSError, ValueError) as error:
        message = (f'Le port {port} est déjà occupé ou indisponible. Aucun nouveau serveur '
                   'ni travail de fond n’a été lancé.' if port is not None else str(error))
        # pythonw n'a pas de console : conserver un diagnostic local sans secret.
        try:
            folder = Path(script).absolute().parent/'logs'
            folder.mkdir(exist_ok=True)
            target = folder/'server-startup-failure.json'
            temp = target.with_suffix(f'.{os.getpid()}.tmp')
            temp.write_text(json.dumps({'pid': os.getpid(), 'port': port, 'ts': time.time(),
                'error': message, 'errno': getattr(error, 'errno', None)}, ensure_ascii=True), encoding='utf-8')
            os.replace(temp, target)
        except OSError:
            pass
        if sys.stderr is not None:
            print(f'[server] {message}', file=sys.stderr, flush=True)
        raise SystemExit(98) from None


def run_development(app, listener):
    from werkzeug.serving import make_server
    host, port = listener.getsockname()
    server = make_server(host, port, app, threaded=True, fd=listener.fileno())
    try:
        server.serve_forever()
    finally:
        server.server_close()
        listener.close()
