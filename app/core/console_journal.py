"""Historique borné des changements réellement observés par Régie."""
from collections import OrderedDict, deque
from dataclasses import dataclass
import re
import threading
import time


_PLAYBACK_STATES = {'idle', 'playing', 'paused', 'buffering'}
_ACTIVE_PLAYBACK = {'playing', 'paused'}
_DOWNLOAD_STATES = {
    'queued': ('info', 'Téléchargement mis en file'),
    'running': ('info', 'Téléchargement en cours'),
    'done': ('info', 'Tâche de téléchargement terminée'),
    'cancelled': ('info', 'Téléchargement annulé'),
    'error': ('error', 'Échec du téléchargement'),
}
_TERMINAL_DOWNLOADS = {'done', 'error', 'cancelled'}
_TASK_STATES = {
    'Indexation': ('indexation', 'Indexation démarrée', 'Indexation arrêtée'),
    'Analyse approfondie': ('indexation', 'Analyse approfondie démarrée', 'Analyse approfondie arrêtée'),
    'Identification': ('indexation', 'Identification démarrée', 'Identification arrêtée'),
    'Analyse des génériques': ('tasks', 'Analyse des génériques active', 'Analyse des génériques au repos'),
}
_PRIVATE_TEXT = re.compile(
    r'(?i)(?:[a-z][a-z0-9+.-]*://|\\\\|\b[a-z]:[\\/]|(?<!\S)/[^/\s]+/|\bbearer\s+|'
    r'\b(?:tk|token|password|secret|authorization|api[_-]?key)[\"\']?\s*[:=])'
)


def _label(value):
    if not isinstance(value, str):
        return ''
    # Un titre peut être l'URL de téléchargement ou le chemin de repli d'un client.
    text = ' '.join(value[:240].split())
    return '' if text.startswith('/') or _PRIVATE_TEXT.search(text) else text


@dataclass(frozen=True)
class _Playback:
    state: str
    media: tuple
    title: str
    detail: str
    seen: float


class ActivityJournal:
    def __init__(self, started, capacity=500):
        self._lock = threading.Lock()
        self._rows = deque(maxlen=capacity)
        self._seq = 0
        self._started = started
        self._players = OrderedDict()
        self._downloads = OrderedDict()
        self._tasks = {}
        self._append(started, 'server', 'Journal d’activité initialisé')

    def _append(self, ts, tag, msg, *, level='info', title='', detail=''):
        self._seq += 1
        entry = {'seq': self._seq, 'ts': ts, 'level': level, 'tag': tag,
                 'msg': f'{msg} · {title}' if title else msg, 'origin': 'activity'}
        if detail:
            entry['detail'] = detail
        self._rows.append(entry)

    def record(self, tag, message):
        """Réserve cette méthode aux textes fixes des actions administratives réussies."""
        with self._lock:
            self._append(time.time(), tag, message)

    def since(self, cursor):
        with self._lock:
            return {'items': [entry for entry in self._rows if entry['seq'] > cursor],
                    'last_seq': self._seq}

    def observe(self, ts, devices, downloads, tasks):
        with self._lock:
            self._observe_playback(ts, devices)
            self._observe_downloads(ts, downloads)
            self._observe_tasks(ts, tasks)

    def _observe_playback(self, ts, devices):
        for row in devices:
            key, state, seen = row.get('device'), row.get('state'), row.get('last_seen')
            if not isinstance(key, str) or not key or not isinstance(state, str) or state not in _PLAYBACK_STATES:
                continue
            web = row.get('kind') == 'web'
            key = (web, key)
            threshold = 90 if web else 30
            if not isinstance(seen, (int, float)) or not ts - threshold <= seen <= ts + 5:
                continue
            previous = self._players.get(key)
            if previous and previous.seen > seen:
                continue
            if state == 'idle':
                if previous and previous.state in _ACTIVE_PLAYBACK:
                    self._append(ts, 'playback', 'Lecture arrêtée', title=previous.title, detail=previous.detail)
                current = _Playback('idle', (), '', '', seen)
            else:
                now = row.get('now')
                if not isinstance(now, dict):
                    continue
                title = _label(now.get('title'))
                # Le code sert à distinguer deux épisodes au titre identique et ne quitte pas le serveur.
                code = now.get('code')
                media = (code[:240] if isinstance(code, str) else '', title,
                         _label(now.get('artist')), _label(now.get('kind')))
                detail = ' · '.join(filter(None, (_label(row.get('name')), _label(row.get('username')))))
                current = _Playback(state, media, title, detail, seen)
                if state == 'buffering':
                    if previous and previous.media == media:
                        # La mise en mémoire tampon ne doit pas inventer une pause suivie d'une reprise.
                        current = _Playback(previous.state, media, title, detail, seen)
                else:
                    self._playback_event(ts, current, previous)
            self._players[key] = current
            self._players.move_to_end(key)
        # La disparition d'un appareil ne prouve pas la fin d'une lecture.
        self._players = OrderedDict((key, value) for key, value in self._players.items()
                                    if ts - value.seen <= 180)
        while len(self._players) > 600:
            self._players.popitem(last=False)

    def _playback_event(self, ts, current, previous):
        if current.state == 'playing':
            if not previous or previous.state == 'buffering':
                message = 'Lecture détectée'
            elif previous.state == 'idle' or previous.media != current.media:
                message = 'Lecture démarrée'
            elif previous.state == 'paused':
                message = 'Lecture reprise'
            else:
                return
        elif previous and previous.state == 'playing' and current.media == previous.media:
            message = 'Lecture mise en pause'
        elif not previous or previous.state != 'paused' or previous.media != current.media:
            message = 'Lecture en pause détectée'
        else:
            return
        self._append(ts, 'playback', message, title=current.title, detail=current.detail)

    def _observe_downloads(self, ts, rows):
        for row in rows:
            key, status = row.get('id'), row.get('status')
            if type(key) is not int or not isinstance(status, str) or status not in _DOWNLOAD_STATES:
                continue
            previous = self._downloads.get(key)
            self._downloads[key] = status
            self._downloads.move_to_end(key)
            if status == previous:
                continue
            if status in _TERMINAL_DOWNLOADS and previous is None:
                finished = row.get('finished')
                if not isinstance(finished, (int, float)) or not self._started <= finished <= ts + 5:
                    continue
            level, message = _DOWNLOAD_STATES[status]
            self._append(ts, 'download', message, level=level, title=_label(row.get('title')),
                         detail=_label(row.get('phase')) if status == 'done' else '')
        while len(self._downloads) > 300:
            self._downloads.popitem(last=False)

    def _observe_tasks(self, ts, rows):
        for row in rows:
            name, running = row.get('name'), row.get('running')
            if not isinstance(name, str) or name not in _TASK_STATES or type(running) is not bool:
                continue
            topic, start_message, stop_message = _TASK_STATES[name]
            previous = self._tasks.get(name)
            self._tasks[name] = running
            if running and not previous:
                self._append(ts, topic, start_message)
            elif previous and not running:
                if row.get('error'):
                    self._append(ts, topic, f'Échec · {name}', level='error')
                elif row.get('phase') == 'terminé':
                    self._append(ts, topic, f'{name} terminée')
                else:
                    self._append(ts, topic, stop_message)
