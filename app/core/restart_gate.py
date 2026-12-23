"""Reserve a brief idle window for the console's existing restart controller."""

from threading import Lock
from time import monotonic

import media_work


class RestartGate:
    def __init__(self):
        self.lock = Lock()
        self.until = 0.0

    def playback(self):
        with self.lock:
            if monotonic() < self.until:
                return False
            media_work.touch_playback()
            return True

    def reserve(self, other_busy):
        with self.lock:
            if monotonic() < self.until or media_work.playback_active() or other_busy():
                return False
            self.until = monotonic() + 30
            return True


gate = RestartGate()
