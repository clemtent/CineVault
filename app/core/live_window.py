"""Bounded rewind window for simple, unencrypted live HLS media playlists."""

from collections import OrderedDict
import math
from threading import Lock
from time import monotonic
from urllib.parse import urljoin


class LiveWindow:
    seconds = 180
    max_segment = 6 * 1024 * 1024
    max_bytes = 96 * 1024 * 1024

    def __init__(self):
        self.lock = Lock()
        self.playlists = OrderedDict()
        self.segments = OrderedDict()
        self.eligible = OrderedDict()
        self.size = 0

    @staticmethod
    def parse(text, url):
        target = sequence = None
        segments = []
        duration = None
        try:
            for line in map(str.strip, text.splitlines()):
                if line.startswith('#EXT-X-MEDIA-SEQUENCE:'):
                    sequence = int(line.split(':', 1)[1])
                elif line.startswith('#EXT-X-TARGETDURATION:'):
                    target = int(line.split(':', 1)[1])
                elif line.startswith('#EXTINF:'):
                    duration = float(line.split(':', 1)[1].split(',', 1)[0])
                    if not math.isfinite(duration) or not 0 < duration <= 30:
                        return None
                elif line and not line.startswith('#'):
                    if duration is None or len(segments) >= 250:
                        return None
                    segments.append((duration, urljoin(url, line)))
                    duration = None
                elif line.startswith('#EXT-X-') and not line.startswith(('#EXT-X-VERSION:', '#EXT-X-PROGRAM-DATE-TIME:', '#EXT-X-INDEPENDENT-SEGMENTS')):
                    return None
        except (TypeError, ValueError):
            return None
        if sequence is None or sequence < 0 or not target or not segments:
            return None
        return sequence, segments

    def extend(self, cid, url, text):
        parsed = self.parse(text, url)
        if parsed is None:
            return text
        start, source = parsed
        now = monotonic()
        with self.lock:
            self._prune(now)
            key = (cid, url)
            last, history = self.playlists.get(key, (-1, {}))
            if last > start or any(i in history and history[i][1] != uri for i, (_, uri) in enumerate(source, start)):
                history = {}
            for i, (duration, uri) in enumerate(source, start):
                history[i] = (duration, uri)
                segment_key = (cid, uri)
                self.eligible[segment_key] = now
                self.eligible.move_to_end(segment_key)
            total = sum(d for d, _ in source)
            oldest = start
            while oldest - 1 in history and total < self.seconds:
                duration, uri = history[oldest - 1]
                if (cid, uri) not in self.segments:
                    break
                total += duration
                oldest -= 1
            for i in list(history):
                if i < oldest:
                    history.pop(i)
            self.playlists[key] = (start, history)
            self.playlists.move_to_end(key)
            while len(self.playlists) > 24:
                self.playlists.popitem(last=False)
            if oldest == start:
                return text
            # Retain the upstream metadata for current segments, including date-time.
            lines = text.splitlines()
            sequence_line = next(i for i, line in enumerate(lines) if line.strip().startswith('#EXT-X-MEDIA-SEQUENCE:'))
            lines[sequence_line] = f'#EXT-X-MEDIA-SEQUENCE:{oldest}'
            first_segment = next(i for i, line in enumerate(lines) if line.strip().startswith(('#EXTINF:', '#EXT-X-PROGRAM-DATE-TIME:')))
            extra = []
            for i in range(oldest, start):
                duration, uri = history[i]
                extra.extend((f'#EXTINF:{duration:.3f},', uri))
            lines[first_segment:first_segment] = extra
            return '\n'.join(lines)

    def _prune(self, now):
        while self.segments and (self.size > self.max_bytes or next(iter(self.segments.values()))[0] <= now-self.seconds):
            _, (_, _, data) = self.segments.popitem(last=False)
            self.size -= len(data)
        while self.eligible and (len(self.eligible) > 2500 or next(iter(self.eligible.values())) <= now-self.seconds):
            self.eligible.popitem(last=False)

    def can_record(self, cid, uri):
        with self.lock:
            self._prune(monotonic())
            return (cid, uri) in self.eligible

    def get(self, cid, uri):
        with self.lock:
            self._prune(monotonic())
            cached = self.segments.get((cid, uri))
            return cached[1:] if cached else None

    def put(self, cid, uri, mime, data):
        if not 0 < len(data) <= self.max_segment:
            return
        now = monotonic()
        with self.lock:
            key = (cid, uri)
            if key in self.eligible and key not in self.segments:
                self.segments[key] = (now, mime, bytes(data))
                self.size += len(data)
                self._prune(now)
