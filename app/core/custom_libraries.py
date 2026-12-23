"""Catalogue des dossiers personnels, indépendant des index TMDB et des fichiers source."""
import hashlib
import os
import re
import stat
import threading
import time
import unicodedata
from pathlib import Path

from flask import jsonify, request, send_file

from app.core import library_sources
from app.core.library_preferences import is_custom_id
from app.core.mixed_library import VIDEO_EXTENSIONS


EXTENSIONS = {
    'photo': {'.jpg', '.jpeg', '.png', '.webp', '.avif', '.gif', '.bmp', '.tif', '.tiff', '.heic', '.heif'},
    'video': VIDEO_EXTENSIONS | {'.webm', '.mts', '.ogv', '.3gp', '.vob'},
    'audio': {'.mp3', '.m4a', '.aac', '.flac', '.wav', '.ogg', '.opus', '.aif', '.aiff', '.wma'},
    'document': {'.pdf', '.txt', '.epub', '.odt', '.docx', '.xlsx', '.ods', '.pptx'},
}
MEDIA_TYPES = {ext: category for category, extensions in EXTENSIONS.items() for ext in extensions}
KINDS = {'photos': {'photo'}, 'videos': {'video'}, 'series': {'video'}, 'movies': {'video'},
         'music': {'audio'}, 'documents': {'document'}, 'mixed': set(EXTENSIONS)}
_SKIP = {'$recycle.bin', 'system volume information', 'recycler', '@eadir'}
_NUMBERS = re.compile(r'(\d+)')


def _sort_key(name):
    key = ''.join(c for c in unicodedata.normalize('NFKD', name.casefold()) if not unicodedata.combining(c))
    return tuple(int(part) if part.isdigit() else part for part in _NUMBERS.split(key))


def _link(path):
    return path.is_symlink() or getattr(path, 'is_junction', lambda: False)()


class Catalog:
    """Un inventaire par bibliothèque. Un changement de sources invalide sa copie en mémoire."""
    def __init__(self, sources=library_sources.paths):
        self.sources = sources
        self._snapshots = {}
        self._locks = {}
        self._lock = threading.Lock()

    def snapshot(self, library, refresh=False):
        library_id = library['id']
        with self._lock:
            scan_lock = self._locks.setdefault(library_id, threading.Lock())
        with scan_lock:
            roots = tuple(self.sources(library_id, []))
            cached = self._snapshots.get(library_id)
            if cached and cached[0] == roots and not refresh and time.monotonic() < cached[1]:
                return cached[2]
            items = {}
            for configured in roots:
                try:
                    root = Path(configured).resolve(strict=True)
                except (OSError, RuntimeError):
                    continue
                if not root.is_dir():
                    continue
                for folder, dirs, names in os.walk(root, followlinks=False):
                    parent = Path(folder)
                    dirs[:] = [d for d in dirs if not d.startswith(('.', '$')) and d.casefold() not in _SKIP
                               and not _link(parent / d)]
                    for name in names:
                        path = parent / name
                        ext = path.suffix.lower()
                        category = MEDIA_TYPES.get(ext)
                        if category not in KINDS[library['kind']] or name.startswith(('.', '~$')):
                            continue
                        try:
                            info = path.stat(follow_symlinks=False)
                        except OSError:
                            continue
                        if not stat.S_ISREG(info.st_mode) or _link(path):
                            continue
                        key = hashlib.sha256(os.fsencode(os.path.normcase(str(path)))).hexdigest()
                        relative = parent.relative_to(root)
                        item = {'id': key, 'name': name, 'title': path.stem, 'category': category,
                                'extension': ext.lstrip('.'), 'folder': relative.as_posix() if relative.parts else '',
                                'size': info.st_size, 'modified': int(info.st_mtime),
                                'url': f'/api/libraries/{library_id}/files/{key}'}
                        items[key] = (item, path, root)
            self._snapshots[library_id] = (roots, time.monotonic() + 45, items)
            return items

    def page(self, library, args):
        offset = max(0, int(args.get('offset', 0)))
        limit = max(1, min(250, int(args.get('limit', 100))))
        order = args.get('sort', 'name')
        category = args.get('category', '')
        if category and category not in EXTENSIONS or order not in {'name', 'date', 'type'}:
            raise ValueError('Filtre inconnu')
        query = args.get('q', '').strip().casefold()
        items = [item for item, _, _ in self.snapshot(library).values()
                 if (not category or item['category'] == category) and
                 (not query or query in (item['folder'] + '/' + item['name']).casefold())]
        def sort_key(item):
            prefix = -item['modified'] if order == 'date' else item['category'] if order == 'type' else ''
            return prefix, _sort_key(item['name']), _sort_key(item['folder']), item['id']
        items.sort(key=sort_key)
        return {'items': items[offset:offset + limit], 'total': len(items), 'offset': offset, 'limit': limit}

    def file(self, library, file_id):
        match = self.snapshot(library).get(file_id)
        if not match:
            return None
        item, path, root = match
        try:
            # Refuse a symlink or junction substituted after the index was built.
            real = path.resolve(strict=True)
            if real != path or not real.is_relative_to(root) or not real.is_file():
                return None
        except (OSError, RuntimeError):
            return None
        return item, real


def register_routes(app, prefs, auth_state, allowed, catalog):
    def access(library_id):
        user, refused = auth_state()
        if refused or not user:
            return None, (jsonify(error='auth'), 401)
        if not is_custom_id(library_id) or not allowed(library_id, user):
            return None, (jsonify(error='library_denied'), 403)
        library = next((row for row in prefs.rows() if row['id'] == library_id and row['enabled']), None)
        if not library:
            return None, (jsonify(error='not_found'), 404)
        return library, None

    @app.get('/api/libraries/<library_id>/items')
    def library_items(library_id):
        library, error = access(library_id)
        if error:
            return error
        try:
            return jsonify(catalog.page(library, request.args)), 200, {'Cache-Control': 'private, no-store'}
        except (TypeError, ValueError):
            return jsonify(error='Paramètres de recherche invalides.'), 400

    @app.get('/api/libraries/<library_id>/files/<file_id>')
    def library_file(library_id, file_id):
        library, error = access(library_id)
        if error:
            return error
        match = catalog.file(library, file_id)
        if not match:
            return jsonify(error='not_found'), 404
        item, path = match
        try:
            response = send_file(path, conditional=True, as_attachment=item['category'] == 'document')
        except OSError:
            return jsonify(error='not_found'), 404
        response.headers['X-Content-Type-Options'] = 'nosniff'
        response.headers['Cache-Control'] = 'private, no-store'
        return response
