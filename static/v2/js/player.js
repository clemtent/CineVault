// Lecteur plein écran. Fichier lisible tel quel → lecture directe (avance rapide native) ;
// sinon flux préparé par le serveur à partir d'une position (un saut relance le flux).
import { api, streamUrl } from "./api.js";
import { h, icon, fmtTime } from "./ui.js";

export function openPlayer(ctx) {
  const fp = ctx.params.get("path");
  const title = ctx.params.get("title") || "";
  const episode = ctx.params.get("ep") === "1";
  let startAt = Number(ctx.params.get("t")) || 0;

  const video = h("video", { playsinline: true, preload: "auto" });
  const fill = h("div", { class: "fill" }), buf = h("div", { class: "buf" }), knob = h("div", { class: "knob" });
  const tip = h("div", { class: "tip", hidden: true });
  const seek = h("div", { class: "p-seek", role: "slider", tabindex: "0", "aria-label": "Position", "aria-valuemin": "0" },
    h("div", { class: "rail" }), buf, fill, knob, tip);
  const time = h("span", { class: "time" }, "0:00 / 0:00");
  const playBtn = h("button", { class: "p-btn", "aria-label": "Lecture/Pause" }, icon("pause"));
  const muteBtn = h("button", { class: "p-btn", "aria-label": "Son" }, icon("vol"));
  const vol = h("input", { class: "p-vol", type: "range", min: "0", max: "1", step: "0.05", value: String(localStorage.getItem("cv2_vol") ?? 1), "aria-label": "Volume" });
  const center = h("div", { class: "p-center" }, h("div", { class: "spinner" }));
  const closeBtn = h("button", { class: "p-btn", "aria-label": "Fermer le lecteur" }, icon("back"));
  const root = h("div", { class: "player", role: "dialog", "aria-label": `Lecture : ${title}` },
    video,
    h("div", { class: "chrome" },
      h("div", { class: "p-top" }, closeBtn, h("div", {}, h("h2", {}, title))),
      h("div", { class: "p-bottom" }, seek,
        h("div", { class: "p-row" },
          h("button", { class: "p-btn", "aria-label": "Reculer de 10 secondes", onclick: () => jump(-10) }, icon("rew")),
          playBtn,
          h("button", { class: "p-btn", "aria-label": "Avancer de 30 secondes", onclick: () => jump(30) }, icon("fwd")),
          time, h("span", { class: "spacer" }), muteBtn, vol,
          h("button", { class: "p-btn", "aria-label": "Plein écran", onclick: () => toggleFs() }, icon("full"))))),
    center);
  document.body.append(root);

  let direct = false, offset = 0, duration = 0, closed = false, lastSave = 0, idleTimer = 0;
  const now = () => (direct ? video.currentTime : offset + video.currentTime);

  const setSpinner = (on) => { center.replaceChildren(on ? h("div", { class: "spinner" }) : ""); };
  const showError = (msg) => center.replaceChildren(h("div", { class: "p-error" }, h("p", {}, msg),
    h("button", { class: "btn primary", onclick: () => close() }, "Retour")));

  async function load(at) {
    setSpinner(true);
    let check = {};
    try { check = await api.streamCheck(fp, at); } catch { check = {}; }
    if (closed) return;
    if (check.status && check.status !== "ok") {
      showError(check.status === "missing" ? "Ce fichier est introuvable sur le serveur." : "Ce fichier ne peut pas être lu pour le moment.");
      return;
    }
    duration = Number(check.duration) || duration;
    direct = !!check.direct;
    offset = direct ? 0 : (Number.isFinite(Number(check.start)) ? Number(check.start) : at);
    video.src = streamUrl(fp, direct ? 0 : at);
    if (direct && at > 0) video.addEventListener("loadedmetadata", () => { video.currentTime = at; }, { once: true });
    video.volume = Number(vol.value);
    video.play().catch(() => { playBtn.replaceChildren(icon("play")); setSpinner(false); });
    seek.setAttribute("aria-valuemax", String(Math.round(duration)));
  }

  function seekTo(t) {
    t = Math.max(0, Math.min(duration ? duration - 2 : t, t));
    if (direct) { video.currentTime = t; return; }
    // Déjà dans la partie reçue du flux ? On s'y place sans relancer le serveur.
    const local = t - offset;
    for (let i = 0; i < video.buffered.length; i++) {
      if (local >= video.buffered.start(i) && local <= video.buffered.end(i) - 1) { video.currentTime = local; return; }
    }
    save(true);
    load(t);
  }
  const jump = (d) => seekTo(now() + d);

  function render() {
    const t = now();
    const d = duration || (direct ? video.duration : 0) || 0;
    const pct = d ? Math.min(100, (t / d) * 100) : 0;
    fill.style.width = `${pct}%`; knob.style.left = `${pct}%`;
    let end = 0;
    for (let i = 0; i < video.buffered.length; i++) if (video.buffered.start(i) <= video.currentTime + 1) end = Math.max(end, video.buffered.end(i));
    buf.style.width = d ? `${Math.min(100, ((direct ? end : offset + end) / d) * 100)}%` : "0";
    time.textContent = `${fmtTime(t)} / ${fmtTime(d)}`;
    seek.setAttribute("aria-valuenow", String(Math.round(t)));
    seek.setAttribute("aria-valuetext", fmtTime(t));
  }

  function save(force = false) {
    const t = now();
    if (!fp || t < 5 || (!force && Date.now() - lastSave < 10_000)) return;
    lastSave = Date.now();
    api.saveProgress(fp, Math.floor(t), Math.floor(duration || video.duration || 0), { episode, playing: !video.paused }).catch(() => {});
  }

  const posFromEvent = (e) => {
    const r = seek.getBoundingClientRect();
    return Math.max(0, Math.min(1, (e.clientX - r.left) / r.width)) * (duration || 0);
  };
  seek.addEventListener("click", (e) => seekTo(posFromEvent(e)));
  seek.addEventListener("mousemove", (e) => {
    const t = posFromEvent(e), r = seek.getBoundingClientRect();
    tip.hidden = false; tip.textContent = fmtTime(t); tip.style.left = `${e.clientX - r.left}px`;
  });
  seek.addEventListener("mouseleave", () => { tip.hidden = true; });
  seek.addEventListener("keydown", (e) => {
    if (e.key === "ArrowLeft") { jump(-10); e.preventDefault(); }
    if (e.key === "ArrowRight") { jump(10); e.preventDefault(); }
  });

  const togglePlay = () => (video.paused ? video.play().catch(() => {}) : video.pause());
  playBtn.addEventListener("click", togglePlay);
  video.addEventListener("click", togglePlay);
  video.addEventListener("dblclick", () => toggleFs());
  video.addEventListener("play", () => playBtn.replaceChildren(icon("pause")));
  video.addEventListener("pause", () => { playBtn.replaceChildren(icon("play")); save(true); wake(); });
  video.addEventListener("waiting", () => setSpinner(true));
  video.addEventListener("playing", () => setSpinner(false));
  video.addEventListener("timeupdate", () => { render(); save(); });
  video.addEventListener("progress", render);
  video.addEventListener("loadedmetadata", () => { if (direct && !duration) duration = video.duration; render(); });
  video.addEventListener("ended", () => { save(true); close(); });
  video.addEventListener("error", () => { if (!closed && video.getAttribute("src")) showError("La lecture a échoué. Réessaie dans un instant."); });

  const syncMute = () => muteBtn.replaceChildren(icon(video.muted || video.volume === 0 ? "mute" : "vol"));
  vol.addEventListener("input", () => { video.volume = Number(vol.value); video.muted = false; localStorage.setItem("cv2_vol", vol.value); syncMute(); });
  muteBtn.addEventListener("click", () => { video.muted = !video.muted; syncMute(); });

  function toggleFs() {
    if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
    else root.requestFullscreen?.().catch(() => {});
  }
  function wake() {
    root.classList.remove("idle");
    clearTimeout(idleTimer);
    idleTimer = setTimeout(() => { if (!video.paused) root.classList.add("idle"); }, 2800);
  }
  root.addEventListener("mousemove", wake);
  root.addEventListener("touchstart", wake, { passive: true });

  function onKey(e) {
    if (e.target instanceof HTMLInputElement) return;
    const k = e.key;
    if (k === " " || k === "k") { togglePlay(); e.preventDefault(); }
    else if (k === "ArrowLeft" && e.target !== seek) { jump(-10); e.preventDefault(); }
    else if (k === "ArrowRight" && e.target !== seek) { jump(30); e.preventDefault(); }
    else if (k === "f") toggleFs();
    else if (k === "m") { video.muted = !video.muted; syncMute(); }
    else if (k === "Escape" && !document.fullscreenElement) close();
    wake();
  }
  document.addEventListener("keydown", onKey);

  function close() {
    if (closed) return;
    save(true);
    closed = true;
    clearTimeout(idleTimer);
    document.removeEventListener("keydown", onKey);
    video.pause(); video.removeAttribute("src"); video.load();
    if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
    root.remove();
    ctx.onClose();
  }
  closeBtn.addEventListener("click", close);
  window.addEventListener("beforeunload", () => save(true), { once: true });

  syncMute();
  wake();
  load(startAt);
  closeBtn.focus();
  return { close };
}
