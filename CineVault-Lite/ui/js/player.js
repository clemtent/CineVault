/* player.js — lecteur vidéo plein fenêtre (films, épisodes, bandes-annonces, TV en direct).
   La décision « comment lire » (direct / HLS / compatible) est prise par player-engine.js,
   le même moteur que le site CinéVault ; ici, seulement l'interface. */
"use strict";

const Player = (() => {
  const video = $("#video");
  const root = $("#player");
  let engine = null;
  let cur = null;          // { kind: movie|episode|url|live, item, show, path, sessionId }
  let idleTimer = 0, saveTimer = 0, uiTimer = 0, nextTimer = 0, nextLeft = 0;
  let segments = {}, subs = [], subCues = [], subOn = -1, audioTracks = [], qualities = [];
  let detail = null, nextEp = null, nextDismissed = false, ownFullscreen = false;
  let dragging = false, lastSaved = 0;

  const errText = {
    missing: ["Fichier introuvable", "Le serveur n'a pas accès au disque qui contient ce titre."],
    unreadable: ["Disque indisponible", "Le disque qui contient ce fichier ne répond pas. Réessaie plus tard ou choisis un autre titre."],
    forbidden: ["Accès refusé", "Ta session a peut-être expiré : reconnecte-toi."],
    network: ["Serveur injoignable", "Le serveur CinéVault ne répond pas. La lecture reprendra toute seule à son retour."],
    storage_busy: ["Disque occupé", "Le disque se réveille ou est très sollicité. Réessaie dans un instant."],
    server: ["Erreur de conversion", "Le serveur n'a pas pu convertir ce fichier (ffmpeg)."],
    interrupted: ["Lecture interrompue", "Le flux s'est arrêté avant la fin."],
    live: ["Chaîne indisponible", "Cette chaîne ne diffuse pas pour le moment."],
    clip: ["Vidéo indisponible", "Cette vidéo ne peut pas être lue."],
    format: ["Format non pris en charge", "Essaie le mode compatible : le serveur convertira la vidéo dans un format universel."],
  };

  function ensureEngine() {
    if (engine) return engine;
    engine = CvEngine.create(video, {
      busy(on, info) {
        $("#pbusy").hidden = !on;
        const r = info && info.reason;
        $("#pbusytext").textContent = !on ? "" : (info.slow ? (r === "start" || r === "switch" ? "Préparation de la vidéo par le serveur…" : r === "storage" ? "Réveil du disque…" : r === "offline" ? "Connexion perdue — en attente du réseau…" : "Chargement…") : "");
      },
      state() { paintPlay(); },
      fatal(f) {
        const [t, p] = errText[f.status] || errText.format;
        $("#perrtitle").textContent = t; $("#perrtext").textContent = p;
        $("#pcompat").hidden = !(cur && (cur.kind === "movie" || cur.kind === "episode"));
        $("#perror").hidden = false;
      },
      retrying() { $("#perror").hidden = true; },
      ended() { onEnded(); },
      seeked() { paintTime(); },
    });
    return engine;
  }

  /* ── Ouverture ──────────────────────────────────────────────────────────── */
  function show() {
    if (window.Music) Music.pauseForVideo();
    root.hidden = false;
    $("#perror").hidden = true;
    $("#pnext").hidden = true; $("#pskip").hidden = true; $("#ppanel").hidden = true;
    $("#psubs").innerHTML = "";
    nextDismissed = false; nextEp = null; detail = null; segments = {}; subs = []; subCues = []; subOn = -1;
    audioTracks = []; qualities = [];
    document.body.style.overflow = "hidden";
    poke();
    clearInterval(uiTimer); uiTimer = setInterval(tick, 250);
    if (Lite.pref("autoFullscreen", false)) setFull(true);
    video.volume = Number(Lite.pref("volume", 1));
    video.muted = false;
    paintMute();
  }
  async function resumePos(path, series) {
    try {
      const p = await API.get(`/api/${series ? "series" : "movies"}/progress?path=${encodeURIComponent(path)}`, { timeout: 5000 });
      if (p && !p.finished && p.position > 20 && (!p.duration || p.position < p.duration * 0.95)) return p.position;
    } catch (_) {}
    return 0;
  }
  async function playMovie(m, start) {
    show();
    cur = { kind: "movie", item: m, path: m.file_path, sessionId: API.newSession("lite") };
    $("#ptitle").textContent = m.title || "";
    $("#psub").textContent = m.year ? String(m.year) : "";
    $("#pnextbtn").hidden = true; $("#peps").hidden = true;
    const pos = start === undefined ? await resumePos(m.file_path, false) : start;
    openLib(m.file_path, pos, m.runtime ? m.runtime * 60 : 0);
    loadSide(m.file_path, false);
  }
  async function playEpisode(ep, showInfo, start) {
    show();
    const name = (showInfo && (showInfo.name || showInfo.show_name)) || "";
    cur = { kind: "episode", item: ep, show: showInfo, path: ep.file_path, sessionId: API.newSession("lite") };
    $("#ptitle").textContent = name;
    $("#psub").textContent = `${epCode(ep.season_number, ep.episode_number)}${ep.title ? " · " + ep.title : ""}`;
    $("#pnextbtn").hidden = true; $("#peps").hidden = true;
    const pos = start === undefined ? await resumePos(ep.file_path, true) : start;
    openLib(ep.file_path, pos, ep.duration || (ep.runtime ? ep.runtime * 60 : 0));
    loadSide(ep.file_path, true);
    if (showInfo && showInfo.show_key) {
      API.get(`/api/series/detail?key=${encodeURIComponent(showInfo.show_key)}`).then(d => {
        if (!cur || cur.path !== ep.file_path) return;
        detail = d;
        if (!name && d.name) $("#ptitle").textContent = d.name;
        const eps = sortedEps(d);
        const i = eps.findIndex(e => e.file_path === ep.file_path);
        nextEp = i >= 0 ? eps[i + 1] || null : null;
        $("#pnextbtn").hidden = !nextEp;
        $("#peps").hidden = !eps.length;
      }).catch(() => {});
    }
  }
  function sortedEps(d) {
    return ((d && d.episodes) || []).filter(e => e.file_path && !e.missing)
      .sort((a, b) => (a.season_number - b.season_number) || (a.episode_number - b.episode_number));
  }
  function openLib(path, pos, dur) {
    const e = ensureEngine();
    const quality = Lite.pref("quality", "native");
    API.streamCheck(path, {}, 2500).catch(() => null).then(check => {
      if (!cur || cur.path !== path) return;
      e.openLibrary({ path, start: pos || 0, check: check && !check._unsupported ? check : null, duration: dur, quality, autoplay: true });
    });
    clearInterval(saveTimer);
    saveTimer = setInterval(() => saveProgress(false), 15000);
  }
  function playUrl(url, title, sub) {
    show();
    cur = { kind: "url", path: "", item: { title } };
    $("#ptitle").textContent = title || "";
    $("#psub").textContent = sub || "";
    $("#pnextbtn").hidden = true; $("#peps").hidden = true;
    ensureEngine().openUrl(url, { autoplay: true });
  }
  /* Chaîne CinéVault : programme en cours (repris au bon endroit) puis la suite. */
  function playChannel(ch, queue, offset) {
    const list = (queue || []).filter(m => m && m.file_path);
    if (!list.length) return toast("Cette chaîne est vide pour le moment");
    const go = (i, off) => {
      const m = list[i];
      show();
      cur = { kind: "channel", item: m, path: m.file_path, sessionId: API.newSession("lite"),
        next: () => (i + 1 < list.length ? go(i + 1, 0) : close()) };
      $("#ptitle").textContent = `${ch.emoji || "📺"} ${ch.label || "Chaîne"}`;
      $("#psub").textContent = `${m.title || ""}${m.year ? " (" + m.year + ")" : ""}${list[i + 1] ? " · Ensuite : " + list[i + 1].title : ""}`;
      $("#pnextbtn").hidden = !list[i + 1]; $("#peps").hidden = true;
      openLib(m.file_path, off || 0, m.runtime ? m.runtime * 60 : 0);
      loadSide(m.file_path, false);
    };
    go(0, Math.max(0, Number(offset) || 0));
  }
  /* Clips musicaux : lecture en file, repli HLS par l'identifiant si besoin. */
  function playClips(list, start) {
    const clips = (list || []).filter(c => c && c.id);
    if (!clips.length) return;
    const go = i => {
      const c = clips[i];
      show();
      cur = { kind: "clip", item: c, path: "", next: () => (i + 1 < clips.length ? go(i + 1) : close()) };
      $("#ptitle").textContent = c.title || "";
      $("#psub").textContent = c.artist || "";
      $("#pnextbtn").hidden = !clips[i + 1]; $("#peps").hidden = true;
      ensureEngine().openUrl(API.withTk(`/api/music/video/stream/${encodeURIComponent(c.id)}`), { clipId: c.id, autoplay: true });
    };
    go(Math.max(0, start || 0));
  }
  /* Vidéo YouTube téléchargée sur le serveur : un fichier comme un film. */
  function playYoutube(v, list) {
    const vids = (list || [v]).filter(x => x && x.file_path);
    const go = i => {
      const x = vids[i];
      show();
      cur = { kind: "youtube", item: x, path: x.file_path, next: () => (i + 1 < vids.length ? go(i + 1) : close()) };
      $("#ptitle").textContent = x.title || "";
      $("#psub").textContent = x.channel || "";
      $("#pnextbtn").hidden = !vids[i + 1]; $("#peps").hidden = true;
      openLib(x.file_path, 0, x.duration || 0);
      loadSide(x.file_path, false);
    };
    go(Math.max(0, vids.findIndex(x => x.file_path === v.file_path)));
  }
  function playLive(ch) {
    show();
    cur = { kind: "live", path: "", item: ch };
    $("#ptitle").textContent = ch.name || "";
    $("#psub").textContent = "En direct" + (ch.current_program && ch.current_program.title ? " · " + ch.current_program.title : "");
    $("#pnextbtn").hidden = true; $("#peps").hidden = true;
    ensureEngine().openLive(API.withTk(ch.stream_url || `/api/livetv/stream/${encodeURIComponent(ch.id)}`));
  }

  /* Pistes, sous-titres, segments : chargés en parallèle, sans bloquer la lecture. */
  function loadSide(path, series) {
    const q = `?path=${encodeURIComponent(path)}`;
    API.get("/api/audio-tracks" + q).then(a => { if (cur && cur.path === path) audioTracks = Array.isArray(a) ? a : []; }).catch(() => {});
    API.get("/api/quality-tracks" + q).then(a => { if (cur && cur.path === path) qualities = Array.isArray(a) ? a : []; }).catch(() => {});
    API.get("/api/skip-segments" + q + (series ? "&series=1" : "")).then(s => { if (cur && cur.path === path) segments = s || {}; }).catch(() => {});
    API.get("/api/subtitles" + q).then(list => {
      if (!cur || cur.path !== path) return;
      subs = Array.isArray(list) ? list : [];
      const want = Lite.pref("subLang", "");
      if (want && want !== "off") {
        let i = subs.findIndex(s => norm(s.label || s.name).includes(norm(want)) && !s.forced);
        if (i < 0) i = subs.findIndex(s => norm(s.label || s.name).includes(norm(want)));
        if (i >= 0) selectSub(i, true);
      } else if (!want) {
        const f = subs.findIndex(s => s.forced);   // sous-titres « forcés » (passages en VO)
        if (f >= 0) selectSub(f, true);
      }
    }).catch(() => {});
  }

  /* ── Sous-titres (rendu maison : suit la position ABSOLUE du fichier) ──── */
  function parseVtt(txt) {
    const out = [];
    const ts = s => { const p = s.trim().replace(",", ".").split(":").map(Number); return p.length === 3 ? p[0] * 3600 + p[1] * 60 + p[2] : p[0] * 60 + p[1]; };
    String(txt || "").replace(/\r/g, "").split(/\n\n+/).forEach(b => {
      const lines = b.split("\n");
      const i = lines.findIndex(l => l.includes("-->"));
      if (i < 0) return;
      const [a, z] = lines[i].split("-->");
      const text = lines.slice(i + 1).join("\n").replace(/<[^>]+>/g, "").replace(/\{\\[^}]*\}/g, "").trim();
      if (text) out.push({ s: ts(a), e: ts(z.split(" ").filter(Boolean)[0] || z), text });
    });
    return out;
  }
  async function selectSub(i, auto) {
    subOn = i; subCues = []; $("#psubs").innerHTML = "";
    if (!auto) Lite.setPref("subLang", i < 0 ? "off" : ((subs[i] && (subs[i].label || subs[i].name)) || "").split(/[ ·(]/)[0]);
    if (i < 0 || !subs[i]) return;
    const url = subs[i].url;
    const path = cur && cur.path;
    for (let tries = 0; tries < 200; tries++) {
      let r;
      try { r = await fetch(API.withTk(url), { headers: API.headers(false) }); } catch (_) { return; }
      if (!cur || cur.path !== path || subOn !== i) return;
      const txt = await r.text();
      if (r.status === 202) {   // piste intégrée en cours d'extraction : on affiche ce qui est prêt
        subCues = parseVtt(txt);
        const wait = Math.min(10, Math.max(1, Number(r.headers.get("Retry-After")) || 3));
        await new Promise(res => setTimeout(res, wait * 1000));
        continue;
      }
      if (r.ok) subCues = parseVtt(txt);
      else if (!auto) toast("Sous-titres indisponibles");
      return;
    }
  }
  let lastSubText = "";
  function paintSubs(t) {
    if (subOn < 0 || !subCues.length) { if (lastSubText) { $("#psubs").innerHTML = ""; lastSubText = ""; } return; }
    const now = subCues.filter(c => t >= c.s && t <= c.e).map(c => c.text).join("\n");
    if (now !== lastSubText) {
      lastSubText = now;
      $("#psubs").innerHTML = now ? `<span>${esc(now)}</span>` : "";
    }
  }

  /* ── Boucle d'affichage ─────────────────────────────────────────────────── */
  function tick() {
    if (!engine || root.hidden) return;
    paintTime();
    const t = engine.time();
    paintSubs(t);
    // Passer l'intro / le récapitulatif
    const seg = ["recap", "intro"].map(k => [k, segments[k]]).find(([, s]) => s && t >= s.start && t < s.end - 1);
    const skip = $("#pskip");
    if (seg) { skip.hidden = false; skip.textContent = seg[0] === "recap" ? "Passer le récap" : "Passer l'intro"; skip.dataset.to = seg[1].end; }
    else skip.hidden = true;
    // Épisode suivant (au générique, ou 25 s avant la fin)
    if (cur && cur.kind === "episode" && nextEp && !nextDismissed) {
      const d = engine.duration();
      const cs = segments.credits && segments.credits.start;
      const at = cs && cs > 60 ? cs : (d > 120 ? d - 25 : 0);
      if (at && t >= at && $("#pnext").hidden) showNext();
    }
  }
  function paintTime() {
    if (!engine) return;
    const t = engine.time(), d = engine.duration();
    const live = cur && cur.kind === "live";
    $("#ptime").textContent = live ? "EN DIRECT" : `${fmtTime(t)} / ${fmtTime(d)}`;
    $("#pseek").style.visibility = live ? "hidden" : "visible";
    if (!dragging && d > 0) {
      const p = Math.min(100, t / d * 100);
      $("#pprog").style.width = p + "%"; $("#pknob").style.left = p + "%";
      $("#pbuf").style.width = Math.min(100, engine.bufferedEnd() / d * 100) + "%";
    }
  }
  function paintPlay() {
    const playing = engine && engine.wantsPlay();
    $("#pplay").innerHTML = playing ? ICON.pause : ICON.play;
    if (!playing) saveProgress(false);
  }
  function paintMute() { $("#pmute").innerHTML = video.muted || video.volume === 0 ? ICON.mute : ICON.vol; $("#pvol").value = video.muted ? 0 : video.volume; }

  /* ── Progression ────────────────────────────────────────────────────────── */
  function saveProgress(final, finished) {
    if (!engine || !cur || (cur.kind !== "movie" && cur.kind !== "episode")) return;
    const d = engine.duration();
    let t = engine.time();
    if (finished && d) t = d;
    if (t < 5 || !d) return;
    if (!final && Math.abs(t - lastSaved) < 3) return;
    lastSaved = t;
    API.saveProgress(cur.kind === "episode" ? "series" : "movies", cur.path, t, d, cur.sessionId, engine.wantsPlay() && !final);
  }

  /* ── Fin, épisode suivant ───────────────────────────────────────────────── */
  function onEnded() {
    saveProgress(true, true);
    if (cur && cur.next) { cur.next(); return; }
    if (cur && cur.kind === "episode" && nextEp) { if ($("#pnext").hidden) showNext(true); else if (!nextTimer) goNext(); return; }
    if (cur && cur.kind !== "live") close();
  }
  function showNext(fromEnd) {
    if (!nextEp) return;
    const box = $("#pnext");
    box.hidden = false;
    $("#pnextimg").src = API.img(nextEp.still_path || (detail && detail.backdrop_path), "w300");
    $("#pnexttitle").textContent = `${epCode(nextEp.season_number, nextEp.episode_number)} · ${nextEp.title || ""}`;
    clearInterval(nextTimer); nextTimer = 0;
    if (Lite.pref("autoNext", true)) {
      nextLeft = fromEnd ? 5 : 12;
      const paint = () => { $("#pnextcount").textContent = `Lecture dans ${nextLeft} s`; };
      paint();
      nextTimer = setInterval(() => { nextLeft--; paint(); if (nextLeft <= 0) goNext(); }, 1000);
    } else $("#pnextcount").textContent = "";
  }
  function goNext() {
    clearInterval(nextTimer); nextTimer = 0;
    if (cur && cur.next) return cur.next();
    if (!nextEp || !cur) return;
    saveProgress(true);
    const showInfo = cur.show || (detail && { show_key: detail.show_key, name: detail.name });
    playEpisode(nextEp, showInfo, 0);
  }

  /* ── Panneaux (réglages / épisodes) ─────────────────────────────────────── */
  function panel(html) {
    const p = $("#ppanel");
    if (!p.hidden && p.dataset.kind === html.kind) { p.hidden = true; return; }
    p.dataset.kind = html.kind;
    p.innerHTML = html.body;
    p.hidden = false;
  }
  function openSettings() {
    const info = engine ? engine.info() : {};
    let b = "";
    if (cur && (cur.kind === "movie" || cur.kind === "episode")) {
      if (audioTracks.length > 1) {
        b += "<h4>Audio</h4>" + audioTracks.map(a => `<button class="opt ${((info.audio === null || info.audio === undefined) ? a.default : info.audio === a.index) ? "on" : ""}" data-audio="${a.index}">${esc(a.label || a.lang || ("Piste " + (a.index + 1)))}</button>`).join("");
      }
      b += "<h4>Sous-titres</h4>" + `<button class="opt ${subOn < 0 ? "on" : ""}" data-sub="-1">Désactivés</button>` +
        subs.map((s, i) => `<button class="opt ${subOn === i ? "on" : ""}" data-sub="${i}">${esc(s.label || s.name)}${s.forced && !/forc/i.test(s.label || s.name || "") ? " (forcés)" : ""}</button>`).join("");
      const qs = qualities.length ? qualities : [{ id: "native", label: "Originale" }];
      b += "<h4>Qualité</h4>" + qs.map(q => `<button class="opt ${info.quality === q.id && !info.compat ? "on" : ""}" data-q="${esc(q.id)}">${esc(q.label || q.id)}</button>`).join("") +
        `<button class="opt ${info.compat ? "on" : ""}" data-compat="1">Mode compatible (PC lent / erreur)</button>`;
    }
    if (cur && cur.kind !== "live") b += "<h4>Vitesse</h4>" + [[0.75, "0,75×"], [1, "Normale"], [1.25, "1,25×"], [1.5, "1,5×"], [2, "2×"]].map(([v, l]) => `<button class="opt ${speed === v ? "on" : ""}" data-speed="${v}">${l}</button>`).join("");
    const left = sleepTimer ? Math.max(1, Math.round((sleepAt - Date.now()) / 60000)) : 0;
    b += "<h4>Minuterie</h4>" + [[0, "Désactivée"], [15, "15 min"], [30, "30 min"], [60, "60 min"]].map(([v, l]) => `<button class="opt ${!v && !sleepTimer ? "on" : ""}" data-sleep="${v}">${l}</button>`).join("") +
      (left ? `<div class="muted" style="padding:0 18px 8px;font-size:13px">Arrêt dans ${left} min</div>` : "");
    const size = Lite.pref("subSize", 30);
    b += "<h4>Taille des sous-titres</h4>" + [[24, "Petite"], [30, "Normale"], [38, "Grande"], [48, "Très grande"]].map(([v, l]) => `<button class="opt ${size === v ? "on" : ""}" data-size="${v}">${l}</button>`).join("");
    if (info.mode) b += `<h4>Lecture</h4><div class="muted" style="padding:0 18px 8px;font-size:13px">Mode : ${esc(info.mode)}${info.fellBack && info.fellBack.length ? " (secours)" : ""}</div>`;
    panel({ kind: "settings", body: b });
  }
  function openEpisodes() {
    if (!detail) return;
    const eps = sortedEps(detail);
    const season = cur.item.season_number;
    const list = eps.filter(e => e.season_number === season);
    const body = `<h4>${esc(detail.name || "")} — Saison ${season}</h4>` + list.map(e => `
      <div class="ep ${e.file_path === cur.path ? "current" : ""}" data-ep="${esc(e.file_path)}">
        <div class="ep-n">${e.episode_number}</div>
        <div class="ep-img">${e.still_path ? `<img src="${esc(API.img(e.still_path, "w300"))}" loading="lazy" alt="">` : ""}${e.progress_pct ? `<div class="bar"><i style="width:${e.progress_pct}%"></i></div>` : ""}</div>
        <div><div class="ep-title">${esc(e.title || "Épisode " + e.episode_number)}</div></div>
      </div>`).join("");
    panel({ kind: "eps", body });
    const c = $(".ep.current", $("#ppanel")); if (c) c.scrollIntoView({ block: "center" });
  }
  $("#ppanel").addEventListener("click", e => {
    const b = e.target.closest("button.opt, .ep");
    if (!b || !engine) return;
    if (b.dataset.audio !== undefined) { engine.setAudio(Number(b.dataset.audio)); toast("Changement de piste audio…"); }
    else if (b.dataset.sub !== undefined) selectSub(Number(b.dataset.sub));
    else if (b.dataset.q !== undefined) { Lite.setPref("quality", b.dataset.q); engine.setQuality(b.dataset.q); }
    else if (b.dataset.compat) engine.forceCompat();
    else if (b.dataset.speed) { speed = Number(b.dataset.speed); video.playbackRate = speed; }
    else if (b.dataset.sleep !== undefined) setSleep(Number(b.dataset.sleep));
    else if (b.dataset.size) { Lite.setPref("subSize", Number(b.dataset.size)); applySubSize(); }
    else if (b.dataset.ep) {
      const ep = sortedEps(detail).find(x => x.file_path === b.dataset.ep);
      if (ep) { saveProgress(true); playEpisode(ep, cur.show || { show_key: detail.show_key, name: detail.name }); }
    }
    $("#ppanel").hidden = true;
  });
  /* Vitesse et minuterie : valables pour la séance, oubliées à la fermeture du lecteur. */
  let speed = 1, sleepTimer = 0, sleepAt = 0;
  video.addEventListener("playing", () => { if (video.playbackRate !== speed) video.playbackRate = speed; });
  function setSleep(minutes) {
    clearTimeout(sleepTimer); sleepTimer = 0;
    if (!minutes) return;
    sleepAt = Date.now() + minutes * 60000;
    sleepTimer = setTimeout(() => { sleepTimer = 0; if (!video.paused && engine) engine.toggle(); toast("Minuterie : lecture mise en pause.", 6000); }, minutes * 60000);
    toast("Minuterie réglée.");
  }
  function applySubSize() { root.style.setProperty("--subsize", Lite.pref("subSize", 30) + "px"); }
  applySubSize();

  /* ── Fermeture ──────────────────────────────────────────────────────────── */
  function close() {
    if (root.hidden) return;
    saveProgress(true);
    clearInterval(saveTimer); clearInterval(uiTimer); clearInterval(nextTimer); nextTimer = 0;
    if (engine) engine.stop();
    speed = 1; video.playbackRate = 1; setSleep(0);
    root.hidden = true;
    document.body.style.overflow = Modal.isOpen ? "hidden" : "";
    if (ownFullscreen) setFull(false);
    const was = cur; cur = null;
    if (was && (was.kind === "movie" || was.kind === "episode")) window.dispatchEvent(new CustomEvent("cv:progress-changed", { detail: was }));
  }
  async function setFull(on) {
    const r = await Lite.window(on === undefined ? "toggle" : on ? "fullscreen" : "windowed");
    ownFullscreen = !!(r && r.fullscreen);
  }

  /* ── Contrôles ──────────────────────────────────────────────────────────── */
  function poke() {
    root.classList.remove("idle");
    clearTimeout(idleTimer);
    idleTimer = setTimeout(() => { if ($("#ppanel").hidden && !dragging) root.classList.add("idle"); }, 3000);
  }
  root.addEventListener("mousemove", poke);
  root.addEventListener("click", e => {
    if (e.target === video || e.target === root || e.target.id === "psubs") {
      if (!$("#ppanel").hidden) { $("#ppanel").hidden = true; return; }
      if (engine) engine.toggle();
    }
  });
  video.addEventListener("dblclick", () => setFull());
  $("#pplay").onclick = () => engine && engine.toggle();
  $("#prew").onclick = () => engine && engine.seek(engine.time() - 10);
  $("#pfwd").onclick = () => engine && engine.seek(engine.time() + 10);
  $("#pback").onclick = close;
  $("#pquit").onclick = close;
  $("#pretry").onclick = () => { $("#perror").hidden = true; engine && engine.retry(); };
  $("#pcompat").onclick = () => { $("#perror").hidden = true; engine && engine.forceCompat(); };
  $("#pfull").onclick = () => setFull();
  $("#psettings").onclick = openSettings;
  $("#peps").onclick = openEpisodes;
  $("#pnextbtn").onclick = goNext;
  $("#pnextgo").onclick = goNext;
  $("#pnextno").onclick = () => { clearInterval(nextTimer); nextTimer = 0; nextDismissed = true; $("#pnext").hidden = true; };
  $("#pskip").onclick = e => { if (engine) engine.seek(Number(e.currentTarget.dataset.to) || engine.time()); };
  $("#pmute").onclick = () => { video.muted = !video.muted; paintMute(); };
  $("#pvol").oninput = e => { video.volume = Number(e.target.value); video.muted = video.volume === 0; paintMute(); Lite.setPref("volume", video.volume); };

  // Barre de progression : clic, glisser, aperçu au survol.
  const seekEl = $("#pseek");
  const frac = e => { const r = seekEl.getBoundingClientRect(); return Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)); };
  let tipTimer = 0;
  seekEl.addEventListener("mousedown", e => {
    if (!engine) return;
    dragging = true;
    const move = ev => { const f = frac(ev); $("#pprog").style.width = f * 100 + "%"; $("#pknob").style.left = f * 100 + "%"; };
    const up = ev => { document.removeEventListener("mousemove", move); document.removeEventListener("mouseup", up); dragging = false; engine.seek(frac(ev) * engine.duration()); };
    document.addEventListener("mousemove", move); document.addEventListener("mouseup", up);
    move(e);
  });
  seekEl.addEventListener("mousemove", e => {
    if (!engine || !engine.duration()) return;
    const f = frac(e), t = f * engine.duration();
    const tip = $("#ptip");
    tip.hidden = false; tip.style.left = f * 100 + "%";
    tip.innerHTML = `${tip.querySelector("img") ? tip.querySelector("img").outerHTML : ""}<div>${fmtTime(t)}</div>`;
    clearTimeout(tipTimer);
    if (cur && cur.path) tipTimer = setTimeout(() => {
      const src = API.frameUrl(cur.path, t, 180);
      let img = tip.querySelector("img");
      if (!img) { img = document.createElement("img"); tip.prepend(img); }
      img.src = src;
    }, 350);
  });
  seekEl.addEventListener("mouseleave", () => { $("#ptip").hidden = true; $("#ptip").innerHTML = ""; clearTimeout(tipTimer); });

  document.addEventListener("keydown", e => {
    if (root.hidden || e.target.matches("input,textarea,select")) return;
    const k = e.key;
    if (k === " " || k === "k") { e.preventDefault(); engine && engine.toggle(); }
    else if (k === "ArrowLeft") { e.preventDefault(); engine && engine.seek(engine.time() - 10); }
    else if (k === "ArrowRight") { e.preventDefault(); engine && engine.seek(engine.time() + 10); }
    else if (k === "ArrowUp") { e.preventDefault(); video.volume = Math.min(1, video.volume + 0.1); video.muted = false; paintMute(); }
    else if (k === "ArrowDown") { e.preventDefault(); video.volume = Math.max(0, video.volume - 0.1); paintMute(); }
    else if (k === "f" || k === "F11") { e.preventDefault(); setFull(); }
    else if (k === "m") { video.muted = !video.muted; paintMute(); }
    else if (k === "n" && nextEp) goNext();
    else if (k === "Escape") { if (!$("#ppanel").hidden) $("#ppanel").hidden = true; else if (ownFullscreen) setFull(false); else close(); }
    else return;
    poke();
  });
  window.addEventListener("beforeunload", () => saveProgress(true));

  return { playMovie, playEpisode, playUrl, playLive, playChannel, playClips, playYoutube, close, get open() { return !root.hidden; } };
})();
