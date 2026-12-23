/* music.js — lecteur audio (file d'attente, radio continue, paroles synchronisées),
   radios en direct dans la même barre, et pages Musique. */
"use strict";

const Music = (() => {
  const audio = $("#audio");
  let queue = [], idx = -1, original = [];
  let shuffle = false, repeat = "off";      // off | all | one
  let station = null, nowTimer = 0, hls = null;
  let liked = new Set(), likedLoaded = false;
  let lyrics = null, lyricsFor = "", panelMode = "";
  let playedSent = "", sessionId = API.newSession("lite-music");
  let continuing = false;
  let jam = null;           // écoute à plusieurs : le Jam pilote la file (voir extras.js)

  const cover = t => API.musicCover((t && (t.cover_id || (t.has_cover !== 0 && t.id))) || "");
  const mainArtist = a => String(a || "").split(/,|;| feat\.? | ft\.? /i)[0].trim();

  async function loadLiked() {
    if (likedLoaded) return;
    likedLoaded = true;
    try { const ids = await API.get("/api/music/liked-ids"); liked = new Set((ids || []).map(String)); } catch (_) {}
    paintLike();
  }

  /* ── Lecture ────────────────────────────────────────────────────────────── */
  function playList(tracks, start, ctx) {
    const list = (tracks || []).filter(t => t && t.id);
    if (!list.length) return toast("Aucun titre à lire");
    if (jam && !(ctx && ctx.fromJam)) return jam.setQueue(list, start || 0);
    stopRadio(true);
    original = list.slice();
    queue = list.slice();
    idx = Math.max(0, Math.min(start || 0, queue.length - 1));
    if (shuffle) {
      const first = queue[idx];
      const rest = queue.filter((_, i) => i !== idx).sort(() => Math.random() - 0.5);
      queue = [first, ...rest]; idx = 0;
    }
    load(true);
  }
  function load(autoplay) {
    const t = queue[idx];
    if (!t) return;
    showBar();
    audio.src = API.musicStream(t.id);
    if (autoplay) {
      audio.play().catch(() => {});
    }
    paintMeta();
    if (panelMode === "lyrics") loadLyrics();
    if (panelMode === "queue") renderQueue();
    paintTracklists();
    mediaSession(t);
  }
  function next(auto) {
    if (station) return;
    if (jam) return jam.next(auto);
    const t = queue[idx];
    if (t && !auto && audio.currentTime > 5 && audio.duration && audio.currentTime < audio.duration - 10) {
      API.post("/api/music/feedback", { id: t.id, action: "skip", session_id: sessionId }).catch(() => {});
    }
    if (repeat === "one" && auto) { audio.currentTime = 0; audio.play().catch(() => {}); return; }
    if (idx < queue.length - 1) { idx++; load(true); }
    else if (repeat === "all" && queue.length) { idx = 0; load(true); }
    else continueRadio();
  }
  function prev() {
    if (station) return;
    if (jam) return jam.control(audio.currentTime > 4 || idx <= 0 ? "seek" : "prev", 0);
    if (audio.currentTime > 4 || idx <= 0) { audio.currentTime = 0; return; }
    idx--; load(true);
  }
  /* Fin de file : on enchaîne avec des titres similaires (comme la radio du site). */
  async function continueRadio() {
    if (continuing || !Lite.pref("musicAutoplay", true)) return;
    const last = queue[queue.length - 1];
    if (!last) return;
    continuing = true;
    try {
      const exclude = queue.slice(-60).map(t => t.id).join(",");
      const more = await API.get(`/api/music/radio${API.q({ id: last.id, limit: 15, exclude })}`);
      const fresh = (more || []).filter(t => t.id && !queue.some(q => q.id === t.id));
      if (fresh.length) { queue.push(...fresh); idx++; load(true); toast("La suite : titres similaires"); }
    } catch (_) {} finally { continuing = false; }
  }
  /* ── Jam (écoute à plusieurs) : extras.js pilote la file partagée ───────── */
  function setJam(handler) { jam = handler; if (!handler) { queue = queue.slice(); } }
  function jamApply(state) {
    const q = (state.queue || []).filter(t => t && t.id);
    stopRadio(true);
    queue = q; original = q.slice();
    const changed = idx !== state.idx || !audio.src || !String(audio.src).includes(encodeURIComponent((q[state.idx] || {}).id || "-"));
    idx = state.idx;
    if (idx < 0 || !q[idx]) { if (!audio.paused) audio.pause(); paintMeta(); return; }
    if (changed) { showBar(); audio.src = API.musicStream(q[idx].id); paintMeta(); paintTracklists(); mediaSession(q[idx]); if (panelMode === "lyrics") loadLyrics(); }
    const want = Math.max(0, (state.position_ms || 0) / 1000);
    if (Math.abs((audio.currentTime || 0) - want) > 1.5) { try { audio.currentTime = want; } catch (_) {} }
    if (state.playing && audio.paused) audio.play().catch(() => {});
    if (!state.playing && !audio.paused) audio.pause();
    if (panelMode === "queue") renderQueue();
  }
  function jamSync(state) {
    if (!queue[idx]) return;
    const want = Math.max(0, (state.position_ms || 0) / 1000);
    if (Math.abs((audio.currentTime || 0) - want) > 1.5) { try { audio.currentTime = want; } catch (_) {} }
    if (state.playing && audio.paused) audio.play().catch(() => {});
    if (!state.playing && !audio.paused) audio.pause();
  }

  function addNext(t) {
    if (!t || !t.id) return;
    if (jam) return jam.add(t, "next");
    if (station || !queue.length) return playList([t], 0);
    queue.splice(idx + 1, 0, t); toast("Lu ensuite : " + t.title);
    if (panelMode === "queue") renderQueue();
  }
  function addQueue(t) {
    if (!t || !t.id) return;
    if (jam) return jam.add(t, "end");
    if (station || !queue.length) return playList([t], 0);
    queue.push(t); toast("Ajouté à la file");
    if (panelMode === "queue") renderQueue();
  }
  function toggle() {
    if (!audio.src) return;
    if (jam && !station) return jam.control(audio.paused ? "play" : "pause");
    if (audio.paused) audio.play().catch(() => {}); else audio.pause();
  }
  function pauseForVideo() { if (!audio.paused) audio.pause(); }
  function stop() {
    audio.pause(); audio.removeAttribute("src"); audio.load();
    stopRadio(true);
    queue = []; idx = -1;
    $("#musicbar").hidden = true; document.body.classList.remove("has-bar");
    document.title = "CinéVault Lite";
    closePanel();
  }
  function current() { return station ? null : queue[idx] || null; }

  /* ── Radios ─────────────────────────────────────────────────────────────── */
  function playStation(s) {
    stopRadio(true);
    queue = []; idx = -1;
    station = s;
    showBar();
    const relay = API.withTk(s.relay || `/api/radio/relay/${encodeURIComponent(s.id)}`);
    const direct = s.stream && /^https?:/.test(s.stream) ? s.stream : relay;
    let triedRelay = direct === relay;
    const fallback = () => {
      if (triedRelay || !station || station.id !== s.id) return;
      triedRelay = true;
      if (hls) { try { hls.destroy(); } catch (_) {} hls = null; }
      audio.src = relay; audio.play().catch(() => {});
    };
    audio.onerror = fallback;
    if (s.hls && window.Hls && Hls.isSupported()) {
      hls = new Hls({ enableWorker: true });
      hls.on(Hls.Events.ERROR, (_e, d) => { if (d && d.fatal) fallback(); });
      hls.loadSource(direct); hls.attachMedia(audio);
      audio.play().catch(() => {});
    } else {
      audio.src = direct; audio.play().catch(() => {});
    }
    paintMeta();
    pollNow();
    clearInterval(nowTimer); nowTimer = setInterval(pollNow, 20000);
    paintTracklists();
  }
  function stopRadio(silent) {
    clearInterval(nowTimer); nowTimer = 0;
    if (hls) { try { hls.destroy(); } catch (_) {} hls = null; }
    audio.onerror = null;
    if (station && !silent) { audio.pause(); }
    station = null;
  }
  async function pollNow() {
    if (!station) return;
    const id = station.id;
    try {
      const n = await API.get(`/api/radio/now/${encodeURIComponent(id)}`);
      if (!station || station.id !== id || !n || n.ok === false) return;
      station.now = n;
      paintMeta();
    } catch (_) {}
  }

  /* ── Barre ──────────────────────────────────────────────────────────────── */
  function showBar() { $("#musicbar").hidden = false; document.body.classList.add("has-bar"); loadLiked(); }
  function paintMeta() {
    const t = current();
    const live = !!station;
    $("#mbshuffle").style.visibility = $("#mbrepeat").style.visibility = $("#mbprev").style.visibility = $("#mbnext").style.visibility = live ? "hidden" : "visible";
    $("#mbseek").disabled = live;
    $("#mblyrics").hidden = live;
    $("#mblike").hidden = live;
    if (live) {
      const n = station.now || {};
      const song = n.title ? `${n.artist ? n.artist + " — " : ""}${n.title}` : (n.text || n.program || "En direct");
      $("#mbtitle").textContent = station.name;
      $("#mbartist").textContent = song;
      $("#mbcover").src = n.artwork || API.withTk(station.logo || `/api/radio/logo/${encodeURIComponent(station.id)}`);
      $("#mbcur").textContent = "EN DIRECT"; $("#mbdur").textContent = "";
      document.title = station.name + " · CinéVault Lite";
    } else if (t) {
      $("#mbtitle").textContent = t.title || "";
      $("#mbartist").textContent = t.artist || "";
      $("#mbcover").src = cover(t);
      document.title = `${t.title} · ${t.artist || ""}`;
    }
    paintLike(); paintPlay();
  }
  function paintPlay() { $("#mbplay").innerHTML = audio.paused ? ICON.play : ICON.pause; }
  function paintLike() {
    const t = current();
    const on = !!(t && liked.has(String(t.id)));
    $("#mblike").innerHTML = on ? ICON.heart : ICON.heartO;
    $("#mblike").classList.toggle("on", on);
  }
  function paintMute() { $("#mbmute").innerHTML = audio.muted || audio.volume === 0 ? ICON.mute : ICON.vol; }
  function paintTracklists() {
    const t = current();
    $$("tr.t[data-id]").forEach(r => r.classList.toggle("playing", !!t && r.dataset.id === String(t.id)));
    $$(".card.station[data-sid]").forEach(c => c.classList.toggle("playing", !!station && c.dataset.sid === station.id));
  }
  async function toggleLike(t) {
    t = t || current();
    if (!t) return;
    const on = liked.has(String(t.id));
    if (on) liked.delete(String(t.id)); else liked.add(String(t.id));
    paintLike();
    try { await API.post("/api/music/feedback", { id: t.id, action: on ? "unlike" : "like", session_id: sessionId }); }
    catch (_) { toast("Impossible d'enregistrer le « J'aime »"); }
  }

  audio.addEventListener("play", paintPlay);
  audio.addEventListener("pause", paintPlay);
  audio.addEventListener("ended", () => {
    const t = current();
    if (t) API.post("/api/music/feedback", { id: t.id, action: "complete", session_id: sessionId }).catch(() => {});
    next(true);
  });
  audio.addEventListener("timeupdate", () => {
    if (station) return;
    const d = audio.duration || (current() && current().duration) || 0;
    $("#mbcur").textContent = fmtTime(audio.currentTime);
    $("#mbdur").textContent = fmtTime(d);
    if (!seeking && d) $("#mbseek").value = Math.round(audio.currentTime / d * 1000);
    const t = current();
    if (t && playedSent !== t.id && audio.currentTime > 30) {
      playedSent = t.id;
      API.post("/api/music/played", { id: t.id, session_id: sessionId }).catch(() => {});
    }
    if (panelMode === "lyrics") syncLyrics();
  });
  audio.addEventListener("error", () => {
    if (station) return;
    toast("Titre illisible — passage au suivant");
    setTimeout(() => next(true), 800);
  });
  let seeking = false;
  $("#mbseek").addEventListener("input", () => { seeking = true; });
  $("#mbseek").addEventListener("change", e => {
    seeking = false;
    const d = audio.duration || 0;
    if (!d) return;
    const pos = Number(e.target.value) / 1000 * d;
    if (jam) jam.control("seek", Math.round(pos * 1000));
    else audio.currentTime = pos;
  });
  $("#mbplay").onclick = toggle;
  $("#mbnext").onclick = () => next(false);
  $("#mbprev").onclick = prev;
  $("#mblike").onclick = () => toggleLike();
  $("#mbclose").onclick = stop;
  $("#mbshuffle").onclick = () => {
    shuffle = !shuffle; $("#mbshuffle").classList.toggle("on", shuffle);
    if (queue.length > 1) {
      const t = queue[idx];
      if (shuffle) { const rest = queue.filter((_, i) => i !== idx).sort(() => Math.random() - 0.5); queue = [t, ...rest]; idx = 0; }
      else { queue = original.length ? original.slice() : queue; idx = Math.max(0, queue.findIndex(q => q.id === t.id)); }
      if (panelMode === "queue") renderQueue();
    }
  };
  $("#mbrepeat").onclick = () => {
    repeat = repeat === "off" ? "all" : repeat === "all" ? "one" : "off";
    const b = $("#mbrepeat");
    b.classList.toggle("on", repeat !== "off");
    b.title = repeat === "one" ? "Répéter le titre" : repeat === "all" ? "Répéter la file" : "Répéter";
    b.style.position = "relative";
    b.dataset.one = repeat === "one" ? "1" : "";
  };
  audio.volume = Number(Lite.pref("musicVolume", 0.9));
  $("#mbvol").value = audio.volume;
  $("#mbvol").oninput = e => { audio.volume = Number(e.target.value); audio.muted = false; paintMute(); Lite.setPref("musicVolume", audio.volume); };
  $("#mbmute").onclick = () => { audio.muted = !audio.muted; paintMute(); };
  paintMute();
  $("#mbartist").onclick = () => { const t = current(); if (t) location.hash = "#/music/artist?n=" + encodeURIComponent(mainArtist(t.artist)); };
  $("#mbcover").onclick = () => { const t = current(); if (t && t.album_key) location.hash = "#/music/album?k=" + encodeURIComponent(t.album_key); else togglePanel("lyrics"); };

  function mediaSession(t) {
    if (!("mediaSession" in navigator)) return;
    try {
      navigator.mediaSession.metadata = new MediaMetadata({ title: t.title || "", artist: t.artist || "", album: t.album || "", artwork: [{ src: location.origin + cover(t), sizes: "512x512" }] });
      navigator.mediaSession.setActionHandler("previoustrack", prev);
      navigator.mediaSession.setActionHandler("nexttrack", () => next(false));
      navigator.mediaSession.setActionHandler("play", () => audio.play());
      navigator.mediaSession.setActionHandler("pause", () => audio.pause());
    } catch (_) {}
  }

  /* ── Panneau latéral : paroles / file ───────────────────────────────────── */
  function togglePanel(mode) {
    if (panelMode === mode) return closePanel();
    panelMode = mode;
    $("#sidepanel").hidden = false;
    $("#mblyrics").classList.toggle("on", mode === "lyrics");
    $("#mbqueue").classList.toggle("on", mode === "queue");
    if (mode === "lyrics") loadLyrics(); else renderQueue();
  }
  function closePanel() {
    panelMode = "";
    $("#sidepanel").hidden = true;
    $("#mblyrics").classList.remove("on"); $("#mbqueue").classList.remove("on");
  }
  $("#mblyrics").onclick = () => togglePanel("lyrics");
  $("#mbqueue").onclick = () => togglePanel("queue");
  $("#spclose").onclick = closePanel;

  async function loadLyrics() {
    const t = current();
    $("#sptitle").textContent = "Paroles";
    const body = $("#spbody");
    if (!t) { body.innerHTML = '<div class="empty">Rien en lecture.</div>'; return; }
    if (lyricsFor === t.id && lyrics) return renderLyrics();
    lyricsFor = t.id; lyrics = null;
    body.innerHTML = '<div class="loading"><div class="spinner"></div></div>';
    try {
      const d = await API.get(`/api/music/lyrics/${encodeURIComponent(t.id)}`);
      if (lyricsFor !== t.id) return;
      lyrics = d || {};
    } catch (_) { lyrics = {}; }
    renderLyrics();
  }
  function renderLyrics() {
    const body = $("#spbody");
    const lines = (lyrics && Array.isArray(lyrics.lines)) ? lyrics.lines.filter(l => l && l.text) : [];
    if (lines.length && lyrics.synced !== false) {
      body.innerHTML = `<div class="lyrics">${lines.map((l, i) => `<p data-i="${i}" data-t="${l.t}">${esc(l.text)}</p>`).join("")}</div>`;
      $$(".lyrics p", body).forEach(p => { p.onclick = () => { audio.currentTime = Number(p.dataset.t) || 0; }; });
      lastLine = -1; syncLyrics();
    } else if (lyrics && (lyrics.plain || lyrics.lrc)) {
      const txt = lyrics.plain || String(lyrics.lrc).replace(/\[[^\]]*\]/g, "");
      body.innerHTML = `<div class="lyrics plain">${txt.split("\n").map(l => `<p>${esc(l) || "&nbsp;"}</p>`).join("")}</div>`;
    } else body.innerHTML = '<div class="empty">Pas de paroles pour ce titre.</div>';
  }
  let lastLine = -1;
  function syncLyrics() {
    if (!lyrics || !Array.isArray(lyrics.lines)) return;
    const ps = $$(".lyrics p[data-t]");
    if (!ps.length) return;
    const t = audio.currentTime + 0.25;
    let i = -1;
    for (let k = 0; k < ps.length; k++) { if (Number(ps[k].dataset.t) <= t) i = k; else break; }
    if (i === lastLine) return;
    lastLine = i;
    ps.forEach((p, k) => { p.classList.toggle("now", k === i); p.classList.toggle("past", k < i); });
    if (i >= 0) ps[i].scrollIntoView({ block: "center", behavior: "smooth" });
  }
  function renderQueue() {
    $("#sptitle").textContent = "File d'attente";
    const body = $("#spbody");
    if (station) { body.innerHTML = `<div class="empty">Radio en direct : ${esc(station.name)}</div>`; return; }
    const item = (t, i) => `<div class="qitem ${i === idx ? "now" : ""}" data-i="${i}"><img src="${esc(cover(t))}" alt="" loading="lazy"><div><div class="t-name">${esc(t.title)}</div><div class="t-art">${esc(t.artist || "")}</div></div></div>`;
    const cur = queue[idx];
    body.innerHTML = (cur ? `<div class="q-sec">En lecture</div>${item(cur, idx)}` : "") +
      (idx < queue.length - 1 ? `<div class="q-sec">À suivre</div>${queue.slice(idx + 1, idx + 150).map((t, k) => item(t, idx + 1 + k)).join("")}` : '<div class="q-sec">La suite sera choisie automatiquement</div>');
    $$(".qitem", body).forEach(q => { q.onclick = () => { idx = Number(q.dataset.i); load(true); }; });
  }

  /* ── Liste de titres (tableau) ──────────────────────────────────────────── */
  function trackTable(tracks, opts) {
    const o = opts || {};
    const list = (tracks || []).filter(t => t && t.id);
    if (!list.length) return h('<div class="empty">Aucun titre.</div>');
    const tbl = h(`<table class="tracklist"><thead><tr><th>#</th><th>Titre</th>${o.noAlbum ? "" : "<th>Album</th>"}<th style="text-align:right">Durée</th></tr></thead><tbody></tbody></table>`);
    const tb = $("tbody", tbl);
    list.forEach((t, i) => {
      const tr = h(`<table><tr class="t" data-id="${esc(t.id)}">
        <td>${o.numbers ? (t.track_no || i + 1) : i + 1}</td>
        <td><div class="t-main"><img src="${esc(cover(t))}" alt="" loading="lazy" decoding="async"><div style="min-width:0"><div class="t-name">${esc(t.title)}</div><div class="t-art">${esc(t.artist || "")}</div></div></div></td>
        ${o.noAlbum ? "" : `<td class="t-art">${esc(t.album || "")}</td>`}
        <td><span class="t-act"><button class="m-icon" data-a="like" title="J'aime">${liked.has(String(t.id)) ? ICON.heart : ICON.heartO}</button><button class="m-icon" data-a="next" title="Lire ensuite">${ICON.queue}</button><button class="m-icon" data-a="add" title="Ajouter à une playlist">${ICON.plus}</button></span> ${t.duration ? fmtTime(t.duration) : ""}</td>
      </tr></table>`).querySelector("tr");
      tr.addEventListener("click", e => {
        const a = e.target.closest("[data-a]");
        if (a) {
          e.stopPropagation();
          if (a.dataset.a === "like") { toggleLike(t).then(() => { a.innerHTML = liked.has(String(t.id)) ? ICON.heart : ICON.heartO; }); }
          else if (a.dataset.a === "next") addNext(t);
          else if (a.dataset.a === "add") addToPlaylist(t);
          return;
        }
        playList(list, i);
      });
      tb.appendChild(tr);
    });
    setTimeout(paintTracklists, 0);
    return tbl;
  }
  async function addToPlaylist(t) {
    let pls = [];
    try { pls = await API.get("/api/music/playlists?kind=audio"); } catch (_) {}
    const box = h(`<div class="m-body" style="padding:30px"><h3 style="margin-top:0">Ajouter « ${esc(t.title)} » à…</h3><div class="list"></div>
      <div class="row-btns" style="margin-top:16px"><input class="input" id="newpl" placeholder="Nouvelle playlist" style="max-width:300px"><button class="btn btn-gold" id="newplgo">Créer et ajouter</button></div></div>`);
    const list = $(".list", box);
    (pls || []).forEach(p => {
      const b = h(`<button class="li" style="text-align:left"><div class="grow"><div class="t">${esc(p.name)}</div><div class="muted">${p.count || p.items || 0} titres</div></div></button>`);
      b.onclick = async () => { const r = await API.post(`/api/music/playlist/${p.id}/items`, { item_id: t.id }).catch(() => null); toast(r ? "Ajouté à " + p.name : "Échec de l'ajout"); Modal.close(); };
      list.appendChild(b);
    });
    if (!pls.length) list.appendChild(h('<div class="muted">Aucune playlist pour l\'instant.</div>'));
    $("#newplgo", box).onclick = async () => {
      const name = $("#newpl", box).value.trim();
      if (!name) return;
      try {
        const r = await API.post("/api/music/playlists", { name, kind: "audio" });
        if (r && r.id) { await API.post(`/api/music/playlist/${r.id}/items`, { item_id: t.id }); toast("Playlist créée"); }
      } catch (_) { toast("Échec de la création"); }
      Modal.close();
    };
    Modal.open(h(`<div><button class="m-close" data-close>${ICON.close}</button></div>`).appendChild(box).parentNode);
  }

  /* ── Cartes musique ─────────────────────────────────────────────────────── */
  function cardAlbum(a) {
    const el = h(`<div class="cell"><div class="card square" tabindex="0">${imgTag(API.musicCover(a.cover_id), a.album)}</div><div class="card-label" title="${esc(a.album)}">${esc(a.album)}</div><div class="card-label muted" style="margin-top:2px;font-size:12px">${esc(a.artist || a.album_artist || "")}</div></div>`);
    el.querySelector(".card").onclick = () => { location.hash = "#/music/album?k=" + encodeURIComponent(a.key); };
    el.style.width = "clamp(130px, 11.5vw, 190px)";
    return el;
  }
  function cardArtist(a) {
    const el = h(`<div class="cell"><div class="card square round" tabindex="0">${imgTag(API.artistImg(a.name), a.name)}</div><div class="card-label">${esc(a.name)}</div></div>`);
    el.querySelector(".card").onclick = () => { location.hash = "#/music/artist?n=" + encodeURIComponent(a.name); };
    el.style.width = "clamp(130px, 11.5vw, 190px)";
    return el;
  }
  function cardMix(m) {
    const covers = (m.covers && m.covers.length >= 4) ? m.covers.slice(0, 4) : null;
    const inner = covers ? `<div class="mosaic">${covers.map(c => `<img src="${esc(API.musicCover(c))}" alt="" loading="lazy">`).join("")}</div>` : imgTag(API.musicCover(m.cover_id), m.title);
    const el = h(`<div class="cell"><div class="card square" tabindex="0">${inner}</div><div class="card-label">${esc(m.title)}</div><div class="card-label muted" style="margin-top:2px;font-size:12px">${esc(m.subtitle || "")}</div></div>`);
    el.querySelector(".card").onclick = () => { location.hash = `#/music/mix?kind=${encodeURIComponent(m.kind)}&v=${encodeURIComponent(m.value || "")}&t=${encodeURIComponent(m.title)}`; };
    el.style.width = "clamp(130px, 11.5vw, 190px)";
    return el;
  }
  function cardPlaylist(p) {
    const el = h(`<div class="cell"><div class="card square" tabindex="0">${imgTag(p.cover_url ? API.withTk(p.cover_url) : API.musicCover(p.cover_id), p.name)}</div><div class="card-label">${esc(p.name)}</div></div>`);
    el.querySelector(".card").onclick = () => { location.hash = "#/music/playlist?id=" + p.id; };
    el.style.width = "clamp(130px, 11.5vw, 190px)";
    return el;
  }

  function musicTabs(active) {
    const tabs = [["#/music", "Accueil", "home"], ["#/music/library?tab=albums", "Albums", "albums"], ["#/music/library?tab=artists", "Artistes", "artists"], ["#/music/library?tab=playlists", "Playlists", "playlists"], ["#/music/liked", "Titres likés", "liked"], ["#/music/clips", "Clips", "clips"], ["#/music/jam", "Jam", "jam"]];
    return `<div class="tabs">${tabs.map(([href, l, k]) => `<a class="tab ${k === active ? "on" : ""}" href="${href}">${l}</a>`).join("")}</div>`;
  }

  /* ── Pages ──────────────────────────────────────────────────────────────── */
  const pages = {
    async home(view) {
      view.innerHTML = `<div class="page"><div class="page-head"><h1 class="page-title">Musique</h1><input class="input" id="msearch" placeholder="Rechercher un titre, un artiste, un album" style="max-width:420px"></div>${musicTabs("home")}<div id="mres"></div><div id="mhome"><div class="loading"><div class="spinner"></div></div></div></div>`;
      bindSearch(view);
      let d = {};
      try { d = await API.get("/api/music/home"); } catch (_) {}
      const box = $("#mhome", view);
      box.innerHTML = d.greeting ? `<h2 style="margin:0 0 18px">${esc(d.greeting)}${d.name ? ", " + esc(d.name) : ""}</h2>` : "";
      const add = r => { if (r) { r.classList.add("flat-row"); box.appendChild(r); } };
      const recent = (d.recent || []).filter(t => t.id);
      if (recent.length) add(row("Écoutés récemment", recent.slice(0, 20).map(t => trackCard(t, recent))));
      add(row("Tes mixes", (d.mixes || []).map(cardMix)));
      add(row("Mixes du jour", (d.daily_mixes || []).map(cardMix)));
      add(row("Tes playlists", (d.playlists || []).map(cardPlaylist)));
      add(row("Artistes préférés", (d.top_artists || []).map(cardArtist)));
      add(row("Ajoutés récemment", (d.recently_added || []).map(cardAlbum)));
      add(row("À découvrir", (d.discover || []).map(cardAlbum)));
      add(row("Par genre", (d.genre_mixes || []).map(cardMix)));
      add(row("Par décennie", (d.decade_mixes || []).map(cardMix)));
      const most = (d.most_played || []).filter(t => t.id);
      if (most.length) add(row("Les plus écoutés", most.slice(0, 20).map(t => trackCard(t, most))));
      $$(".row", box).forEach(r => { r.querySelector(".row-head").style.padding = "0"; r.querySelector(".row-track").style.padding = "6px 0 14px"; });
      if (!box.querySelector(".row")) box.appendChild(h('<div class="empty">La bibliothèque musicale est vide ou injoignable.</div>'));
    },
    async library(view, params) {
      const tab = params.get("tab") || "albums";
      view.innerHTML = `<div class="page"><div class="page-head"><h1 class="page-title">Musique</h1><input class="input" id="lfilter" placeholder="Filtrer" style="max-width:300px"></div>${musicTabs(tab)}<div id="lgrid"><div class="loading"><div class="spinner"></div></div></div></div>`;
      let items = [];
      try {
        if (tab === "artists") items = await API.get("/api/music/artists");
        else if (tab === "playlists") items = await API.get("/api/music/playlists");
        else items = await API.get("/api/music/albums");
      } catch (_) {}
      items = Array.isArray(items) ? items : [];
      const render = tab === "artists" ? cardArtist : tab === "playlists" ? cardPlaylist : cardAlbum;
      const draw = () => {
        const f = norm($("#lfilter", view).value);
        const list = f ? items.filter(x => norm(x.name || x.album).includes(f) || norm(x.artist).includes(f)) : items;
        const g = lazyGrid($("#lgrid", view), list, x => { const c = render(x); c.style.width = ""; return c; }, 90);
        if (g.classList) g.classList.add("square");
      };
      $("#lfilter", view).oninput = draw;
      draw();
    },
    async album(view, params) {
      const key = params.get("k");
      view.innerHTML = '<div class="page"><div class="loading"><div class="spinner"></div></div></div>';
      let tracks = [];
      try { tracks = await API.get(`/api/music/album?key=${encodeURIComponent(key)}`); } catch (_) {}
      tracks = (tracks || []).sort((a, b) => ((a.disc_no || 1) - (b.disc_no || 1)) || ((a.track_no || 0) - (b.track_no || 0)));
      const t0 = tracks[0] || {};
      const total = tracks.reduce((s, t) => s + (t.duration || 0), 0);
      const page = h(`<div class="page"><div class="collection-head"><img class="cover" src="${esc(cover(t0))}" alt=""><div><small>Album</small><h1>${esc(t0.album || "Album")}</h1><div class="muted"><a href="#/music/artist?n=${encodeURIComponent(mainArtist(t0.artist))}" style="color:#fff;font-weight:700">${esc(mainArtist(t0.artist))}</a>${t0.year ? " · " + esc(t0.year) : ""} · ${tracks.length} titres · ${fmtMin(total / 60)}</div>
        <div class="row-btns" style="margin-top:18px"><button class="btn btn-gold" id="aplay">${ICON.play} Lecture</button><button class="btn" id="ashuf">Aléatoire</button></div></div></div><div id="alist"></div></div>`);
      view.innerHTML = ""; view.appendChild(page);
      $("#alist", page).appendChild(trackTable(tracks, { noAlbum: true, numbers: true }));
      $("#aplay", page).onclick = () => playList(tracks, 0);
      $("#ashuf", page).onclick = () => playList(tracks.slice().sort(() => Math.random() - 0.5), 0);
    },
    async artist(view, params) {
      const name = params.get("n") || "";
      view.innerHTML = '<div class="page"><div class="loading"><div class="spinner"></div></div></div>';
      const [prof, top, albums, mix] = await Promise.all([
        API.get(`/api/music/artist-profile?name=${encodeURIComponent(name)}`).catch(() => ({})),
        API.get(`/api/music/artist-top?name=${encodeURIComponent(name)}`).catch(() => []),
        API.get(`/api/music/albums?artist=${encodeURIComponent(name)}`).catch(() => []),
        API.get(`/api/music/mix?kind=artist&value=${encodeURIComponent(name)}`).catch(() => []),
      ]);
      const tracks = (top && top.length ? top : mix || []).filter(t => t.id);
      const page = h(`<div class="page"><div class="collection-head"><img class="cover round" src="${esc(API.artistImg(name))}" alt=""><div><small>Artiste${prof && prof.genre ? " · " + esc(prof.genre) : ""}</small><h1>${esc(name)}</h1>
        <div class="row-btns" style="margin-top:10px"><button class="btn btn-gold" id="arplay">${ICON.play} Lecture</button><button class="btn" id="arradio">${ICON.radio} Radio de l'artiste</button></div></div></div>
        <h2>Populaires</h2><div id="artop"></div><div id="aralb"></div>${prof && prof.bio ? `<div class="panel" style="margin-top:30px"><h3>À propos</h3><p class="muted" style="margin:0;line-height:1.6">${esc(prof.bio)}</p></div>` : ""}</div>`);
      view.innerHTML = ""; view.appendChild(page);
      $("#artop", page).appendChild(trackTable(tracks.slice(0, 10)));
      const r = row("Albums", (albums || []).map(cardAlbum));
      if (r) { r.querySelector(".row-head").style.padding = "0"; r.querySelector(".row-track").style.padding = "6px 0 14px"; r.style.marginTop = "30px"; $("#aralb", page).appendChild(r); }
      $("#arplay", page).onclick = () => playList(mix && mix.length ? mix : tracks, 0);
      $("#arradio", page).onclick = async () => {
        const list = await API.get(`/api/music/radio${API.q({ artist: name, limit: 40 })}`).catch(() => []);
        playList(list && list.length ? list : mix, 0);
      };
    },
    async mix(view, params) {
      const kind = params.get("kind"), value = params.get("v") || "", title = params.get("t") || "Mix";
      view.innerHTML = '<div class="page"><div class="loading"><div class="spinner"></div></div></div>';
      let tracks = [];
      try { tracks = await API.get(`/api/music/mix${API.q({ kind, value })}`); } catch (_) {}
      collectionPage(view, "Mix", title, tracks, cover(tracks[0]));
    },
    async liked(view) {
      view.innerHTML = `<div class="page">${musicTabs("liked")}<div class="loading"><div class="spinner"></div></div></div>`;
      let tracks = [];
      try { tracks = await API.get("/api/music/liked"); } catch (_) {}
      collectionPage(view, "Playlist", "Titres likés", tracks, "", musicTabs("liked"));
    },
    async playlist(view, params) {
      const id = params.get("id");
      view.innerHTML = '<div class="page"><div class="loading"><div class="spinner"></div></div></div>';
      let d = {};
      try { d = await API.get(`/api/music/playlist/${encodeURIComponent(id)}`); } catch (_) {}
      const tracks = d.items || d.tracks || [];
      collectionPage(view, "Playlist", d.name || "Playlist", tracks, d.cover_url ? API.withTk(d.cover_url) : cover(tracks[0]));
    },
  };
  function collectionPage(view, label, title, tracks, img, pre) {
    tracks = (tracks || []).filter(t => t && t.id);
    const total = tracks.reduce((s, t) => s + (t.duration || 0), 0);
    const page = h(`<div class="page">${pre || ""}<div class="collection-head">${img ? `<img class="cover" src="${esc(img)}" alt="">` : `<div class="cover" style="display:grid;place-items:center;background:linear-gradient(135deg,#C8A030,#F8E880)">${ICON.heart.replace("<svg", '<svg style="width:80px;height:80px;fill:#1A1204"')}</div>`}<div><small>${esc(label)}</small><h1>${esc(title)}</h1><div class="muted">${tracks.length} titres · ${fmtMin(total / 60)}</div>
      <div class="row-btns" style="margin-top:18px"><button class="btn btn-gold" id="cplay">${ICON.play} Lecture</button><button class="btn" id="cshuf">Aléatoire</button></div></div></div><div id="clist"></div></div>`);
    view.innerHTML = ""; view.appendChild(page);
    $("#clist", page).appendChild(trackTable(tracks));
    $("#cplay", page).onclick = () => playList(tracks, 0);
    $("#cshuf", page).onclick = () => playList(tracks.slice().sort(() => Math.random() - 0.5), 0);
  }
  function trackCard(t, list) {
    const el = h(`<div class="cell"><div class="card square" tabindex="0">${imgTag(cover(t), t.title)}</div><div class="card-label">${esc(t.title)}</div><div class="card-label muted" style="margin-top:2px;font-size:12px">${esc(t.artist || "")}</div></div>`);
    el.querySelector(".card").onclick = () => playList(list, list.indexOf(t));
    el.style.width = "clamp(130px, 11.5vw, 190px)";
    return el;
  }
  function bindSearch(view) {
    let timer = 0;
    const input = $("#msearch", view);
    input.oninput = () => {
      clearTimeout(timer);
      const q = input.value.trim();
      const res = $("#mres", view), home = $("#mhome", view);
      if (q.length < 2) { res.innerHTML = ""; home.hidden = false; return; }
      timer = setTimeout(async () => {
        let d = {};
        try { d = await API.get(`/api/music/search?q=${encodeURIComponent(q)}`); } catch (_) {}
        if (input.value.trim() !== q) return;
        home.hidden = true;
        res.innerHTML = "";
        const ar = row("Artistes", (d.artists || []).map(cardArtist));
        const al = row("Albums", (d.albums || []).map(cardAlbum));
        [ar, al].forEach(r => { if (r) { r.querySelector(".row-head").style.padding = "0"; r.querySelector(".row-track").style.padding = "6px 0 14px"; res.appendChild(r); } });
        res.appendChild(h("<h2>Titres</h2>"));
        res.appendChild(trackTable(d.tracks || []));
      }, 280);
    };
  }

  return {
    playList, playStation, addNext, addQueue, toggle, stop, pauseForVideo, trackTable, cardAlbum, cardArtist, pages,
    get station() { return station; }, paintTracklists, musicTabs,
    setJam, jamApply, jamSync, current,
    get audio() { return audio; }, get queue() { return queue; }, get idx() { return idx; },
  };
})();
