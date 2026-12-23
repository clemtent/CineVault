"""Capacités HTTP séparées : une connexion SSE ne vole pas une place de lecture.

Adaptateur du dispatcher Waitress 3.x, testé avec de vraies connexions. Une tâche
Waitress est un canal : son premier message est reclassé à CHAQUE requête HTTP.
"""
from collections import deque
import threading
import time

from waitress.task import ThreadedTaskDispatcher
from waitress.utilities import Error


EVENTS = {"/api/devices/listen", "/api/admin/logs/stream", "/api/scan/movies", "/api/scan/series"}
STREAMS = ("/api/stream", "/api/hls", "/api/download", "/api/music/stream",
           "/api/trailer-proxy",
           "/api/music/download/",
           "/api/music/video/stream", "/api/music/video/hls", "/api/youtube/stream",
           "/api/yt-stream/", "/api/livetv/stream/", "/api/livetv/p/", "/api/radio/relay/")
WORK = ("/api/admin/", "/api/music/search", "/api/youtube/search", "/api/youtube/resolve",
        "/api/music/import-playlist",
        "/api/youtube-downloads",
        "/api/music/grab/search", "/api/radio/search", "/api/music/yt-search",
        "/api/music/video-search", "/api/youtube/channel-latest", "/api/tmdb/search")
METADATA = {"/api/quality-tracks", "/api/audio-tracks", "/api/duration", "/api/chapters",
            "/api/subtitles", "/api/subtitle", "/api/subtitle/ai", "/api/skip-segments", "/api/frame"}
ARTWORK = ("/static/", "/api/image", "/api/music/cover/", "/api/music/artist-image",
           "/api/music/video/thumb/", "/api/youtube-downloads/thumb", "/api/music/yt-thumb/")


def lane_for(path):
    if path in EVENTS:
        return "events"
    # Les connexions longues ne peuvent retenir ni la décision d'une nouvelle
    # lecture ni les segments courts des lecteurs déjà en cours.
    if path in {"/api/stream/check", "/api/hls"} or path.startswith("/api/music/video/hls/"):
        return "preparation"
    if path == "/api/hls/seg":
        return "segments"
    if path.startswith(STREAMS):
        return "playback"
    if path in METADATA:
        return "metadata"
    if path.startswith(ARTWORK):
        return "artwork"
    if path.startswith(WORK):
        return "work"
    return "interactive"


class CapacityError(Error):
    code = 503
    reason = "Service Unavailable"

    def to_response(self, ident=None):
        status, headers, body = super().to_response(ident)
        return status, headers + [("Retry-After", "2"), ("Cache-Control", "no-store")], body


class _Task:
    def __init__(self, channel, pool, queued):
        self.channel, self.pool, self.queued = channel, pool, queued

    def service(self):
        started = time.monotonic()
        with self.pool.metrics_lock:
            self.pool.waits.append((started - self.queued) * 1000)
            try: path=self.channel.requests[0].path
            except (AttributeError,IndexError): path=''
            self.pool.active_requests[threading.get_ident()]={'path':path,'started':started,'worker':threading.current_thread().name}
        try:
            self.channel.service()
        finally:
            with self.pool.metrics_lock:
                self.pool.completed += 1
                self.pool.durations.append((time.monotonic() - started) * 1000)
                self.pool.active_requests.pop(threading.get_ident(),None)

    def cancel(self):
        self.channel.cancel()


class _Pool(ThreadedTaskDispatcher):
    def __init__(self, name, threads, waiting):
        super().__init__()
        self.name, self.limit = name, waiting
        self.metrics_lock = threading.Lock()
        self.waits, self.durations = deque(maxlen=300), deque(maxlen=300)
        self.completed = self.rejected = 0
        self.active_requests={}
        self.set_thread_count(threads)

    def start_new_thread(self, target, thread_no):
        threading.Thread(target=target, args=(thread_no,),
                         name=f"cv-http-{self.name}-{thread_no}", daemon=True).start()

    def offer(self, channel):
        with self.lock:
            idle = len(self.threads) - self.stop_count - self.active_count
            if len(self.queue) >= self.limit + max(0, idle):
                self.rejected += 1
                return False
            self.queue.append(_Task(channel, self, time.monotonic()))
            self.queue_cv.notify()
            return True

    def snapshot(self):
        with self.lock:
            data = {"name": self.name, "threads": len(self.threads),
                    "active": self.active_count, "waiting": len(self.queue),
                    "limit": self.limit, "rejected": self.rejected}
        with self.metrics_lock:
            durations, waits = sorted(self.durations), sorted(self.waits)
            data.update(completed=self.completed,
                        requests=[{'path':r['path'],'seconds':round(time.monotonic()-r['started'],1),'worker':r['worker']} for r in self.active_requests.values()],
                        p95_ms=round(durations[min(len(durations)-1, int(len(durations)*.95))], 1) if durations else 0,
                        wait_ms=round(waits[-1], 1) if waits else 0)
        return data


class CapacityDispatcher:
    def __init__(self, interactive=16, playback=12, events=32, work=4, metadata=4,
                 artwork=6, preparation=4, segments=8):
        self.pools = {name: _Pool(name, threads, waiting) for name, threads, waiting in
                      (("interactive", interactive, 32), ("playback", playback, 24),
                       ("events", events, 2), ("work", work, 8),
                       ("metadata", metadata, 16), ("artwork", artwork, 64),
                       ("preparation", preparation, 12), ("segments", segments, 16))}
        self.refusals = _Pool("overload", 2, 200)

    def add_task(self, channel):
        try:
            pool = self.pools[lane_for(channel.requests[0].path)]
        except (AttributeError, IndexError):
            pool = self.pools["interactive"]
        if not pool.offer(channel):
            # Le plafond de connexions Waitress borne également cette petite file.
            # Réponse finie, sans attendre la libération d'un flux ou d'un partage.
            channel.requests[0].error = CapacityError("Capacité momentanément occupée. Réessayez dans deux secondes.")
            if not self.refusals.offer(channel):
                channel.close()

    def snapshot(self):
        return [pool.snapshot() for pool in self.pools.values()]

    def shutdown(self, cancel_pending=True, timeout=5):
        for pool in [*self.pools.values(), self.refusals]:
            pool.shutdown(cancel_pending, timeout)

    def set_thread_count(self, count):
        # Waitress n'appelle ceci qu'à la fermeture : les budgets restent séparés.
        if count == 0:
            for pool in [*self.pools.values(), self.refusals]:
                pool.set_thread_count(0)
