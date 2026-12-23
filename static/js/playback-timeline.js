(() => {
  "use strict";
  const video = document.querySelector("#player-overlay video");
  if (!video) return;
  let timeline = [];
  let currentSession = null;
  let lastNetwork = "";
  let started = false;
  let waiting = false;
  let lastRate = 0;
  let lastRateAt = 0;

  function record(kind, position = video.currentTime, value = null) {
    if (!currentSession) return;
    timeline.push({
      kind, at: performance.now(),
      position: Number.isFinite(position) ? Math.round(Math.max(0, position) * 10) / 10 : 0,
      ...(value == null ? {} : { value }),
    });
    if (timeline.length > 21) timeline.splice(1, 1);
  }

  video.addEventListener("playing", () => {
    if (!started) { started = true; record("playing"); }
    else if (waiting) record("buffer-end");
    waiting = false;
  });
  for (const event of ["waiting", "stalled"]) {
    video.addEventListener(event, () => {
      if (waiting || video.paused || video.seeking) return;
      waiting = true;
      record("buffer-empty");
    });
  }
  video.addEventListener("seeking", () => record("seek"));
  video.addEventListener("error", () => record("error", video.currentTime, video.error?.code ?? 0));

  window.CvPlaybackTimeline = {
    begin(session) {
      if (!session || session === currentSession) return;
      currentSession = session;
      timeline = [];
      lastNetwork = "";
      started = false;
      waiting = false;
      lastRate = 0;
      lastRateAt = 0;
      record("start", 0);
    },
    network(mode, bitsPerSecond, position) {
      if (mode && mode !== lastNetwork) {
        lastNetwork = mode;
        record("mode", position, String(mode).slice(0, 28));
      }
      const now = performance.now();
      const rate = Math.round(Number(bitsPerSecond) / 100000) / 10;
      if (rate > 0 && (!lastRate || now - lastRateAt >= 15000 &&
          Math.abs(rate - lastRate) >= lastRate * 0.25)) {
        lastRate = rate;
        lastRateAt = now;
        record("bandwidth", position, rate);
      }
    },
    snapshot() {
      const now = performance.now();
      return timeline.map(({ at, ...event }) => ({ ...event, age_ms: Math.round(now - at) }));
    },
  };
})();
