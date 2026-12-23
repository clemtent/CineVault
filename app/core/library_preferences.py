"""Presentation and publishing settings for the server's existing media libraries."""

from contextlib import suppress
import json
import os
from pathlib import Path
import tempfile
import threading
import unicodedata
from uuid import uuid4
import re

from app.core.library_access import LIBRARIES


_DEFAULTS = {row['id']: row for row in LIBRARIES}
CUSTOM_KINDS = frozenset({'photos', 'videos', 'movies', 'series', 'music', 'documents', 'mixed'})
_CUSTOM_ID = re.compile(r'lib_[0-9a-f]{32}\Z')


def is_custom_id(value):
    return isinstance(value, str) and bool(_CUSTOM_ID.fullmatch(value))


class LibraryPreferenceError(ValueError):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def _label(value):
    if isinstance(value, str):
        name = value.strip()
        if 1 <= len(name) <= 60 and not any(unicodedata.category(c) in {'Cc', 'Cs', 'Zl', 'Zp'} for c in name):
            return name
    raise LibraryPreferenceError(400, 'Le nom doit contenir de 1 à 60 caractères sur une seule ligne.')


class LibraryPreferences:
    def __init__(self, root):
        self.path = Path(root) / 'cache' / 'library_preferences.json'
        self._lock = threading.RLock()
        self._overrides = None
        self._active = frozenset()

    def _load(self):
        if self._overrides is not None:
            return self._overrides
        try:
            data = json.loads(self.path.read_text(encoding='utf-8'))
        except FileNotFoundError:
            data = {'libraries': {}}
        except (OSError, ValueError):
            raise LibraryPreferenceError(503, 'Les réglages des bibliothèques sont illisibles.') from None
        settings = data.get('libraries') if isinstance(data, dict) else None
        if not isinstance(settings, dict):
            raise LibraryPreferenceError(503, 'Les réglages des bibliothèques sont illisibles.')
        self._set_overrides(settings)
        return settings

    def _set_overrides(self, settings):
        self._overrides = settings
        self._definitions = dict(_DEFAULTS)
        for key, spec in settings.items():
            if is_custom_id(key) and isinstance(spec, dict) and isinstance(spec.get('label'), str) and isinstance(spec.get('kind'), str) and spec['kind'] in CUSTOM_KINDS:
                self._definitions[key] = {'id': key, 'kind': spec['kind'], 'label': spec['label'],
                                          'private': True, 'custom': True}
        self._active = frozenset(key for key, row in self._definitions.items() if self._row(row, settings)['enabled'])

    @staticmethod
    def _row(library, settings):
        row = settings.get(library['id'])
        row = row if isinstance(row, dict) else {}
        present = row.get('present') is not False
        return {
            **library,
            'label': row.get('label') if isinstance(row.get('label'), str) and row['label'] else library['label'],
            'default_label': library['label'],
            'enabled': present and row.get('enabled') is not False,
            'present': present,
        }

    def rows(self):
        with self._lock:
            overrides = self._load()
            return [self._row(library, overrides) for library in self._definitions.values()]

    def active_ids(self):
        with self._lock:
            try:
                self._load()
                return self._active
            except LibraryPreferenceError:
                # An unreadable preference must not expose libraries previously hidden.
                return frozenset()

    def account_labels(self):
        try:
            return [{key: row[key] for key in ('id', 'label', 'private', 'kind', 'custom') if key in row}
                    for row in self.rows() if row['present'] or not row.get('custom')]
        except LibraryPreferenceError:
            return list(LIBRARIES)

    def public(self, allowed):
        return [
            {key: row[key] for key in ('id', 'label', 'private', 'kind', 'custom') if key in row}
            for row in self.rows() if row['enabled'] and row['id'] in allowed
        ]

    def _save(self, overrides):
        temp = None
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', suffix='.tmp',
                                             dir=self.path.parent, delete=False) as output:
                temp = Path(output.name)
                json.dump({'libraries': overrides}, output, ensure_ascii=False, indent=2)
                output.flush()
                os.fsync(output.fileno())
            temp.replace(self.path)
        except OSError:
            if temp is not None:
                with suppress(OSError):
                    temp.unlink(missing_ok=True)
            raise LibraryPreferenceError(503, 'Impossible d’enregistrer les réglages des bibliothèques.') from None
        self._set_overrides(overrides)

    def change(self, action, data):
        library_id = data.get('id') if isinstance(data, dict) else None
        with self._lock:
            overrides = self._load()
            if action == 'add' and library_id is None and isinstance(data, dict):
                kind = data.get('kind')
                if not isinstance(kind, str) or kind not in CUSTOM_KINDS:
                    raise LibraryPreferenceError(400, 'Choisis le contenu de la bibliothèque.')
                label = _label(data.get('label'))
                self._check_label(label, None)
                library_id = 'lib_' + uuid4().hex
                self._save({**overrides, library_id: {'kind': kind, 'label': label, 'enabled': True, 'present': True}})
                return {'ok': True, 'id': library_id, 'libraries': self.rows()}
            if not isinstance(library_id, str) or library_id not in self._definitions:
                raise LibraryPreferenceError(400, 'Cette bibliothèque est inconnue.')
            current = self._row(self._definitions[library_id], overrides)
            values = {key: current[key] for key in ('label', 'enabled', 'present')}
            if current.get('custom'):
                values['kind'] = current['kind']
            if action == 'add':
                if current['present']:
                    raise LibraryPreferenceError(409, 'Ce type de bibliothèque existe déjà.')
                values.update(present=True, enabled=True)
            elif action == 'remove':
                values.update(present=False, enabled=False)
            elif action == 'update':
                if not current['present']:
                    raise LibraryPreferenceError(404, 'Cette bibliothèque a été retirée.')
                if 'enabled' in data:
                    if type(data['enabled']) is not bool:
                        raise LibraryPreferenceError(400, 'L’état de la bibliothèque est invalide.')
                    values['enabled'] = data['enabled']
                elif 'label' not in data:
                    raise LibraryPreferenceError(400, 'Aucune modification demandée.')
            else:
                raise LibraryPreferenceError(400, 'Action inconnue.')
            if action != 'remove' and 'label' in data:
                values['label'] = _label(data['label'])
            if action == 'add' or values['label'] != current['label']:
                self._check_label(values['label'], library_id)
            if any(values[key] != current[key] for key in values):
                self._save({**overrides, library_id: values})
            return {'ok': True, 'libraries': self.rows()}

    def _check_label(self, label, own_id):
        key = unicodedata.normalize('NFC', label).casefold()
        if any(row['id'] != own_id and row['present'] and
               unicodedata.normalize('NFC', row['label']).casefold() == key for row in self.rows()):
            raise LibraryPreferenceError(409, 'Une bibliothèque porte déjà ce nom.')
