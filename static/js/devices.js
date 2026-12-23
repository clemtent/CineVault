/* devices.js — CHOISIR L'APPAREIL sur lequel jouer (façon Spotify Connect).

   Le serveur tient déjà la liste des appareils du foyer (/api/devices) et sait leur
   déposer des commandes (/api/devices/<id>/command, livrées par leur canal SSE) : c'est
   l'app Android qui les reçoit et qui lance la lecture. Ici on ajoute le côté ÉMETTEUR
   au web — un bouton dans le mini-lecteur et un dans le plein écran — plus le bandeau
   « Joue sur … » qui rappelle où le son sort.

   Le canal authentifié traite aussi les transferts vidéo acquittés entre les
   appareils d'un même compte. */
(function () {
  "use strict";
  const $ = id => document.getElementById(id);
  const esc = s => String(s == null ? "" : s).replace(/[&<>"]/g, c =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

  const D = window.Devices = { list: [], target: null, _open: false, _timer: null };
  let account = null, connection = null, reconnect = 0, heartbeat = 0, incoming = null;
  D.deviceId = null;

  const pathFor = ticket => "/api/devices/handoffs/" + encodeURIComponent(ticket);
  const pause = ms => new Promise(resolve => setTimeout(resolve, ms));

  function request(path, data) {
    return fetch(API.BASE + path, {
      method: data ? "POST" : "GET", headers: API._headers(),
      ...(data ? { body: JSON.stringify(data) } : {}),
      signal: AbortSignal.timeout(4000),
    }).then(async response => {
      const json = await response.json();
      if (!response.ok) throw Error(json.error || "device_unavailable");
      return json;
    });
  }

  D.subtitleKey = function (track) {
    if (!track || track.local || track.live) return null;
    if (typeof track.path === "string" && track.path) return "file:" + track.path;
    try {
      const path = new URL(track.url, location.origin), params = path.searchParams;
      if (path.pathname === "/api/subtitle" && /^\d{1,4}$/.test(params.get("stream") || ""))
        return "stream:" + params.get("stream");
      if (path.pathname === "/api/subtitle/ai" && track.ai)
        return "ai:default";
    } catch (_) {}
    return null;
  };

  D.handoff = async function (device, state, stillCurrent, release, restore) {
    const source = D.deviceId;
    if (!source || !device.handoff || !device.is_self || !stillCurrent()) throw Error("device_unavailable");
    let held = false, committed = false;
    let route = null;
    try {
      if (state.playing) { held = true; release(); }
      const {ticket, ttl} = await request("/api/devices/" + encodeURIComponent(device.device) + "/handoff", {source, state});
      route = pathFor(ticket);
      const deadline = Date.now() + ttl * 1000;
      while (Date.now() < deadline && D.deviceId === source && stillCurrent()) {
        const {status} = await request(route);
        if (status === "ready") {
          if (!stillCurrent()) break;
          try { committed = (await request(route, {device: source, stage: "commit"})).status === "committed"; }
          catch (_) { committed = (await request(route).catch(() => ({}))).status === "committed"; }
          if (!committed) throw Error("transfer_cancelled");
          return;
        }
        if (status !== "pending") break;
        await pause(350);
      }
      throw Error("transfer_unavailable");
    } finally {
      if (!committed) {
        if (held) restore();
        if (route) request(route, {device: source, stage: "cancel"}).catch(() => {});
      }
    }
  };

  function clearIncoming(item, abort) {
    if (incoming !== item) return;
    clearTimeout(item.timer);
    incoming = null;
    if (abort) item.player?.cancel();
  }

  D.playerClosed = function () {
    if (!incoming) return;
    const {ticket} = incoming, device = D.deviceId;
    clearIncoming(incoming, false);
    request(pathFor(ticket), {device, stage: "reject"}).catch(() => {});
  };

  async function receive(command, device) {
    if (!command?.ticket || D.deviceId !== device) return;
    if (command.action === "handoff_prepare") {
      const reply = stage => request(pathFor(command.ticket), {device, stage});
      if (incoming || typeof Player === "undefined" || !Player.prepareHandoff) { reply("reject").catch(() => {}); return; }
      const item = incoming = {ticket: command.ticket};
      item.timer = setTimeout(() => clearIncoming(item, true), command.ttl * 1000 + 1000);
      item.player = Player.prepareHandoff(command);
      try {
        if (!item.player || !await item.player.ready || incoming !== item) throw Error("unavailable");
        await reply("ready");
      } catch (_) {
        clearIncoming(item, true);
        reply("reject").catch(() => {});
      }
    } else if (incoming?.ticket === command.ticket) {
      const item = incoming;
      if (command.action === "handoff_commit") {
        clearIncoming(item, false);
        item.player?.commit();
      } else if (command.action === "handoff_cancel") clearIncoming(item, true);
    }
  }

  function sendPresence() {
    if (!D.deviceId) return;
    const now = typeof Player === "undefined" ? null : Player.activity();
    request("/api/devices/heartbeat", {
      device: D.deviceId, name: window.cinevaultDesktop ? "CinéVault · PC" : "CinéVault · Web",
      kind: window.cinevaultDesktop ? "pc" : "web", state: now?.active ? "playing" : now ? "paused" : "idle",
      now: now && now.kind !== "private" ? {...now, playing: now.active} : null,
    }).catch(() => {});
  }

  async function connect(device) {
    const channel = connection = new AbortController();
    const desktop = !!window.cinevaultDesktop;
    const args = new URLSearchParams({device, name: desktop ? "CinéVault · PC" : "CinéVault · Web",
      kind: desktop ? "pc" : "web", handoff: "1"});
    try {
      const response = await fetch(API.BASE + "/api/devices/listen?" + args, {
        headers: API._headers(), signal: channel.signal,
      });
      if (!response.ok || !response.body) throw Error("offline");
      const reader = response.body.getReader(), decoder = new TextDecoder();
      let buffer = "";
      for (;;) {
        const {value, done} = await reader.read();
        if (done || connection !== channel) break;
        buffer += decoder.decode(value, {stream: true});
        let index;
        while ((index = buffer.indexOf("\n\n")) >= 0) {
          const event = buffer.slice(0, index);
          buffer = buffer.slice(index + 2);
          const line = /^data:\s*(.*)$/m.exec(event);
          if (/^event: cmd$/m.test(event) && line) {
            try { receive(JSON.parse(line[1]), device).catch(() => {}); } catch (_) {}
          }
        }
      }
    } catch (_) {
    } finally {
      if (connection === channel && D.deviceId === device) reconnect = setTimeout(() => connect(device), 2500);
    }
  }

  function connectAccount(owner) {
    if (owner === account || window.cinevaultDesktop?.theater?.isCompanion) return;
    account = owner;
    connection?.abort();
    connection = null;
    clearTimeout(reconnect);
    clearInterval(heartbeat);
    if (incoming) clearIncoming(incoming, true);
    D.deviceId = owner == null ? null : "web-" + Date.now().toString(36) + "-" +
      Array.from(crypto.getRandomValues(new Uint32Array(2)), value => value.toString(36)).join("-");
    if (D.deviceId) {
      connect(D.deviceId);
      heartbeat = setInterval(sendPresence, 8000);
    }
  }
  document.addEventListener("cv:auth-changed", event => connectAccount(event.detail?.userId ?? null));

  const ICONS = {
    tv:     `<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M21 3H3a2 2 0 0 0-2 2v11a2 2 0 0 0 2 2h6v2h6v-2h6a2 2 0 0 0 2-2V5a2 2 0 0 0-2-2zm0 13H3V5h18v11z"/></svg>`,
    tablet: `<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M18 0H6a2 2 0 0 0-2 2v20a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V2a2 2 0 0 0-2-2zm-5 22h-2v-1h2v1zm5-3H6V3h12v16z"/></svg>`,
    phone:  `<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M17 1H7a2 2 0 0 0-2 2v18a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V3a2 2 0 0 0-2-2zm-5 21c-.83 0-1.5-.67-1.5-1.5S11.17 19 12 19s1.5.67 1.5 1.5S12.83 22 12 22zm5-4H7V4h10v15z"/></svg>`,
    web:    `<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20zm6.9 6h-2.95a15.7 15.7 0 0 0-1.38-3.56A8.03 8.03 0 0 1 18.9 8zM12 4c.83 1.2 1.48 2.53 1.91 4h-3.82c.43-1.47 1.08-2.8 1.91-4zM4.26 14a7.8 7.8 0 0 1 0-4h3.38a16.6 16.6 0 0 0 0 4H4.26zm.84 2h2.95c.3 1.26.77 2.46 1.38 3.56A8 8 0 0 1 5.1 16zm2.95-8H5.1a8 8 0 0 1 4.33-3.56A15.7 15.7 0 0 0 8.05 8zM12 20c-.83-1.2-1.48-2.53-1.91-4h3.82A12.5 12.5 0 0 1 12 20zm2.34-6H9.66a14.7 14.7 0 0 1 0-4h4.68a14.7 14.7 0 0 1 0 4zm.25 5.56c.61-1.1 1.08-2.3 1.38-3.56h2.95a8 8 0 0 1-4.33 3.56zM16.36 14a16.6 16.6 0 0 0 0-4h3.38a7.8 7.8 0 0 1 0 4h-3.38z"/></svg>`,
    cast:   `<svg viewBox="0 0 24 24" fill="currentColor" width="18" height="18"><path d="M1 18v3h3c0-1.66-1.34-3-3-3zm0-4v2a5 5 0 0 1 5 5h2a7 7 0 0 0-7-7zm0-4v2a9 9 0 0 1 9 9h2A11 11 0 0 0 1 10zM21 3H3a2 2 0 0 0-2 2v3h2V5h18v14h-7v2h7a2 2 0 0 0 2-2V5a2 2 0 0 0-2-2z"/></svg>`,
  };
  const icon = k => ICONS[k] || ICONS.phone;

  /* ── Liste des appareils ─────────────────────────────────────────────────── */
  D.refresh = function () {
    return API.get("/api/devices").then(r => {
      D.list = ((r && r.devices) || []).filter(d => d.device !== D.deviceId && d.kind !== "pc" && d.kind !== "web");
      D._render();
      return D.list;
    }).catch(() => []);
  };

  /* ── Envoyer la lecture sur un appareil ──────────────────────────────────── */
  D.sendCurrent = function (dev) {
    const m = window.Music;
    const t = m && m.track;
    if (!t) { toastie(tr("Rien à envoyer — lance d'abord un titre")); return; }
    const body = {
      action: "play",
      position: Math.round((m.audio && m.audio.currentTime) || 0),
      media: {
        kind: "music",
        id: t.id,
        title: t.title || "",
        subtitle: t.artist || "",
        poster: API.musicCoverUrl(t.has_cover ? t.id : (t.cover_id || t.id)),
      },
    };
    return API.post(`/api/devices/${encodeURIComponent(dev.device)}/command`, body)
      .then(() => {
        D.target = dev;
        // On rend la main à l'autre appareil : le son ne doit pas sortir des deux côtés.
        if (m && m.audio) m.audio.pause();
        D._render();
        toastie(tr("Lecture envoyée sur {name}", { name: dev.name }));
      })
      .catch(() => toastie(tr("{name} n'a pas répondu", { name: dev.name }), "err"));
  };

  /* Reprendre la main ici. */
  D.playHere = function () {
    const wasOn = D.target;
    D.target = null;
    D._render();
    const m = window.Music;
    if (m && m.audio && m.track) m.audio.play().catch(() => {});
    if (wasOn) toastie(tr("Lecture reprise sur cet appareil"));
  };

  function toastie(msg, kind) {
    if (typeof toast === "function") toast(msg, kind || "ok");
  }

  /* ── Panneau ─────────────────────────────────────────────────────────────── */
  D.toggle = function () { D._open ? D.close() : D.open(); };
  D.open = function () {
    D._open = true;
    D.refresh();
    clearInterval(D._timer);
    D._timer = setInterval(D.refresh, 4000);   // un appareil peut s'allumer pendant qu'on regarde
    D._render();
  };
  D.close = function () {
    D._open = false;
    clearInterval(D._timer); D._timer = null;
    D._render();
  };

  function panelEl() {
    let p = $("dev-panel");
    if (!p) {
      p = document.createElement("div");
      p.id = "dev-panel"; p.className = "dev-panel hidden";
      document.body.appendChild(p);
    }
    return p;
  }

  D._render = function () {
    // Les deux boutons (mini-lecteur + plein écran) s'allument quand on joue ailleurs.
    ["mbar-dev", "fs-dev-btn"].forEach(id => {
      const b = $(id);
      if (!b) return;
      b.classList.toggle("on", !!D.target);
      b.title = D.target ? tr("Joue sur {name}", { name: D.target.name }) : tr("Choisir l'appareil");
    });
    // Bandeau « Joue sur … » — masqué quand le son sort d'ici (rien à signaler).
    const strip = $("fs-dev-strip");
    if (strip) {
      if (D.target) {
        strip.innerHTML = `${ICONS.cast}<span>${tr("Joue sur {name}", { name: `<b data-no-tr>${esc(D.target.name)}</b>` })}</span>
          <button class="dev-here" data-act="here">${tr("Écouter ici")}</button>`;
        strip.classList.remove("hidden");
        const h = strip.querySelector("[data-act='here']");
        if (h) h.addEventListener("click", D.playHere);
      } else {
        strip.classList.add("hidden"); strip.innerHTML = "";
      }
    }

    const p = panelEl();
    if (!D._open) { p.classList.add("hidden"); p.classList.remove("show"); return; }
    p.classList.remove("hidden");
    requestAnimationFrame(() => p.classList.add("show"));

    // « Cet appareil » d'abord, puis les autres. Un appareil hors ligne reste visible,
    // grisé : savoir que la TV existe mais dort est une information utile.
    const rows = D.list.map(d => `
      <button class="dev-row${d.online ? "" : " off"}${D.target && D.target.device === d.device ? " on" : ""}"
              data-id="${esc(d.device)}" ${d.online ? "" : "disabled"}>
        <span class="dev-ic">${icon(d.kind)}</span>
        <span class="dev-meta">
          <span class="dev-name" data-no-tr>${esc(d.name)}</span>
          <span class="dev-sub">${d.online ? (d.now ? esc(d.now) : tr("Prêt")) : tr("Hors ligne")}${d.username && d.username !== "?" ? " · " + esc(d.username) : ""}</span>
        </span>
      </button>`).join("");

    p.innerHTML = `
      <div class="dev-head">
        <div class="dev-title">${ICONS.cast}<span>${tr("Lire sur…")}</span></div>
        <button class="dev-x" data-act="close">✕</button>
      </div>
      <div class="dev-body">
        <button class="dev-row${D.target ? "" : " on"}" data-act="here">
          <span class="dev-ic">${ICONS.web}</span>
          <span class="dev-meta">
            <span class="dev-name">${tr("Cet appareil")}</span>
            <span class="dev-sub">${D.target ? tr("En pause") : tr("En lecture ici")}</span>
          </span>
        </button>
        ${rows || `<p class="dev-empty">${tr("Aucun autre appareil connecté.")}<br>${tr("Ouvre CinéVault sur ton téléphone ou ta TV pour le voir apparaître ici.")}</p>`}
      </div>`;

    p.querySelectorAll("[data-act='close']").forEach(b => b.addEventListener("click", D.close));
    p.querySelectorAll("[data-act='here']").forEach(b => b.addEventListener("click", () => { D.playHere(); D.close(); }));
    p.querySelectorAll(".dev-row[data-id]").forEach(b => b.addEventListener("click", () => {
      const dev = D.list.find(x => x.device === b.dataset.id);
      if (dev) { D.sendCurrent(dev); D.close(); }
    }));
  };

  /* ── Démarrage ───────────────────────────────────────────────────────────── */
  D.boot = function () {
    ["mbar-dev", "fs-dev-btn"].forEach(id => {
      const b = $(id);
      if (b && !b._wired) { b._wired = true; b.addEventListener("click", D.toggle); }
    });
    D._render();
  };

  document.addEventListener("DOMContentLoaded", D.boot);
})();
