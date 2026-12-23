/* jam.js — ÉCOUTE À PLUSIEURS (« Jam »).

   Deux personnes (ou plus), deux appareils, la MÊME musique au même instant : file
   partagée, pause/skip/recherche qui valent pour tout le monde, 
   petit chat. Le serveur (jam.py) détient l'état ; ici on le suit et on lui parle.

   Le son n'est PAS retransmis : chaque appareil lit le même titre depuis sa propre
   connexion. On synchronise seulement « quel titre, à quelle seconde, en lecture ou
   non » — donc aucune bande passante en plus, et ça marche aussi à distance. */
(function () {
  "use strict";
  const $ = id => document.getElementById(id);
  const esc = s => String(s == null ? "" : s).replace(/[&<>"]/g, c =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

  const POLL_MS  = 1000;   // fréquence de synchro (réponse ~40 octets si rien n'a bougé)
  const TICK_MS  = 3000;   // l'hôte annonce sa position réelle
  const DRIFT_S  = 1.5;    // au-delà, on recale l'appareil sur le groupe

  let account = null;
  let generation = 0;
  let pendingInvite = CvInvitations.current("jam");
  let joining = false;
  let copyState = null;

  const Jam = window.Jam = {
    active: false, isHost: false, state: null, v: 0,
    _applying: false, _polling: false, _sayId: 0, _timer: null, _tickTimer: null,
    _pos: 0, _posAt: 0, _playing: false, _open: false,
  };

  const M = () => window.Music;
  const localAudioBlocked = () => window.cinevaultDesktop?.theater?.isCompanion ||
    window.CvTheater?.videoActive?.() ||
    (M()?._theaterSelected === false && typeof Player !== "undefined" && Player.theaterSnapshot?.().active);

  /* ── Horloge partagée ──────────────────────────────────────────────────────
     Le serveur renvoie la position « à l'instant où il répond » : on la fige à la
     réception et on la laisse courir localement. Pas besoin de synchroniser les
     horloges des appareils — c'est le décalage réseau (quelques ms) qui décide. */
  function anchor(posMs, playing) {
    Jam._pos = posMs || 0;
    Jam._posAt = Date.now();
    Jam._playing = !!playing;
  }
  function want() {
    return Jam._playing ? Jam._pos + (Date.now() - Jam._posAt) : Jam._pos;
  }

  /* ── Recalage : on ne touche à l'audio que si l'écart devient audible ────── */
  Jam._sync = function () {
    const m = M(); if (!Jam.active || !m || !m.audio || localAudioBlocked()) return;
    const a = m.audio;
    if (Jam._playing && a.paused && a.src) a.play().catch(() => {});
    if (!Jam._playing && !a.paused) a.pause();
    if (a.readyState < 2 || !isFinite(a.duration) || a.duration <= 0) return;
    const w = want() / 1000;
    if (w >= a.duration - 0.4) return;         // fin de titre : l'hôte enchaîne, on attend
    if (Math.abs(a.currentTime - w) > DRIFT_S) {
      try { a.currentTime = Math.max(0, Math.min(w, a.duration - 0.4)); } catch (_) {}
    }
  };

  /* ── Appliquer l'état reçu au lecteur ───────────────────────────────────── */
  Jam.apply = function (j) {
    if (Jam.state?.code !== j.code) copyState = null;
    Jam.state = j; Jam.active = true; Jam.isHost = !!j.is_host; Jam.v = j.v;
    anchor(j.position_ms, j.playing);
    const m = M();
    Jam._applying = true;                      // ← empêche de renvoyer au serveur ce qu'il vient de dire
    try {
      // Le module musique n'existe qu'une fois l'onglet Musique ouvert (m.audio est
      // créé à ce moment-là). Avant ça on garde l'état sous le coude — il sera appliqué
      // au premier passage dans Musique — sans jamais casser la boucle de synchro.
      if (m && m.audio && !localAudioBlocked()) {
        const previousIndex = m.qi;
        m.queue = j.queue || [];
        m.qi = (j.idx == null ? -1 : j.idx);
        const t = m.queue[m.qi];
        if (t && (!m.track || String(m.track.id) !== String(t.id))) {
          m._load(t, null, 0, previousIndex > m.qi ? -1 : 1);
        }
        if (m._fsOpen && m._fsOpen() && m.fsTab === "queue") m._fsRenderQueue();
      }
    } catch (e) {
      // Un hoquet du lecteur ne doit JAMAIS interrompre la synchro du groupe.
      console.warn("[jam] lecteur:", e);
    } finally { Jam._applying = false; }
    Jam._render();
    Jam._sync();
  };

  /* ── Boucle de synchro ──────────────────────────────────────────────────── */
  Jam._poll = function () {
    if (Jam._polling || joining) return;
    const epoch = generation;
    const code = Jam.state?.code;
    Jam._polling = true;
    API.get("/api/jam/state?v=" + Jam.v).then(r => {
      if (epoch !== generation || joining || code !== Jam.state?.code) return;
      if (!r || !r.ok) return;
      if (r.changed === false) { anchor(r.position_ms, r.playing); Jam._sync(); return; }
      if (r.jam) { Jam.apply(r.jam); return; }
      Jam._ended();                            // l'hôte a fermé / session expirée
    }).catch(() => {}).finally(() => { if (epoch === generation) Jam._polling = false; });
  };

  Jam._tick = function () {
    if (!Jam.active || !Jam.isHost || localAudioBlocked()) return;
    const m = M(), a = m && m.audio;
    if (!a || !a.src) return;
    // `v` = version qu'on a réellement appliquée. Si le serveur a bougé depuis (une
    // pause d'un autre participant, par exemple), notre rapport est périmé et il
    // l'ignorera — sinon on annulerait sa commande sans le savoir.
    API.post("/api/jam/tick", {
      position_ms: Math.round((a.currentTime || 0) * 1000),
      playing: !a.paused, idx: m.qi, v: Jam.v,
    }).catch(() => {});
  };

  function startLoop() {
    stopLoop();
    Jam._timer = setInterval(Jam._poll, POLL_MS);
    Jam._tickTimer = setInterval(Jam._tick, TICK_MS);
  }
  function stopLoop() {
    clearInterval(Jam._timer); clearInterval(Jam._tickTimer);
    Jam._timer = Jam._tickTimer = null;
  }

  Jam._ended = function (quiet) {
    const was = Jam.active;
    Jam.active = false; Jam.isHost = false; Jam.state = null; Jam.v = 0; Jam._sayId = 0;
    copyState = null;
    stopLoop(); Jam._render();
    if (was && !quiet && typeof toast === "function") toast(tr("Jam terminé"), "info");
  };

  /* ── Actions (utilisées par music.js) ───────────────────────────────────── */
  Jam.setQueue = function (queue, idx) {
    return API.post("/api/jam/queue/set", { tracks: queue, idx: idx || 0 })
      .then(r => { if (r && r.jam) Jam.apply(r.jam); }).catch(() => {});
  };
  Jam.add = function (tracks, mode) {
    return API.post("/api/jam/queue/add", { tracks: tracks, mode: mode || "end" })
      .then(r => { if (r && r.jam) Jam.apply(r.jam); return (r && r.added) || 0; })
      .catch(() => 0);
  };
  Jam.remove = function (index) {
    return API.post("/api/jam/queue/remove", { index }).then(r => {
      if (r && r.jam) Jam.apply(r.jam);
    }).catch(() => {});
  };
  Jam.clear = function () {
    return API.post("/api/jam/queue/clear", {}).then(r => {
      if (r && r.jam) Jam.apply(r.jam);
    }).catch(() => {});
  };
  Jam.control = function (action, positionMs) {
    // Retour immédiat pour celui qui appuie (le groupe suit dans la seconde).
    const m = M();
    if (m && m.audio) {
      if (action === "pause") m.audio.pause();
      else if (action === "play") m.audio.play().catch(() => {});
      else if (action === "seek" && isFinite(m.audio.duration)) {
        try { m.audio.currentTime = (positionMs || 0) / 1000; } catch (_) {}
      }
    }
    const body = { action };
    if (positionMs != null) body.position_ms = Math.max(0, Math.round(positionMs));
    return API.post("/api/jam/control", body)
      .then(r => { if (r && r.jam) Jam.apply(r.jam); }).catch(() => {});
  };
  // Cliquer un titre de la file « À suivre » : tout le monde saute dessus.
  Jam.goto = function (idx) {
    return API.post("/api/jam/control", { action: "goto", idx })
      .then(r => { if (r && r.jam) Jam.apply(r.jam); }).catch(() => {});
  };
  Jam.chat = function (text) {
    return API.post("/api/jam/chat", { text }).then(r => { if (r && r.jam) Jam.apply(r.jam); }).catch(() => {});
  };

  /* ── Créer / rejoindre / quitter ────────────────────────────────────────── */
  Jam.create = function () {
    // ⚠️ On note ce qui joue AVANT d'appliquer l'état du Jam (qui arrive avec une file
    // vide et écraserait la file locale) — sinon lancer un Jam coupait la musique.
    const m0 = M();
    const had = (m0 && m0.queue && m0.queue.length && m0.qi >= 0)
      ? { queue: m0.queue.slice(), idx: m0.qi, at: Math.round((m0.audio.currentTime || 0) * 1000) }
      : null;
    return API.post("/api/jam/create", {}).then(r => {
      if (!r || !r.ok) throw new Error("create");
      startLoop(); Jam.apply(r.jam); Jam.open();
      if (typeof toast === "function") toast(tr("Jam lancé — partage le code {code}", { code: r.jam.code }), "ok");
      // La musique en cours devient celle du Jam, à la seconde où on en était.
      if (had) {
        return Jam.setQueue(had.queue, had.idx)
          .then(() => { if (had.at > 1500) Jam.control("seek", had.at); });
      }
    }).catch(() => { if (typeof toast === "function") toast(tr("Impossible de lancer le Jam"), "err"); });
  };
  Jam.join = function (value, fromInvite = false) {
    const code = CvInvitations.from("jam", value);
    if (!code) {
      if (typeof toast === "function") toast(tr("Entre un code Jam ou un lien d’invitation valide."), "error");
      return Promise.resolve(false);
    }
    if (joining || account == null) return Promise.resolve(false);
    const epoch = generation;
    joining = true;
    return API.post("/api/jam/join", { code }).then(r => {
      if (epoch !== generation) return false;
      if (!r || !r.ok || !r.jam) throw new Error("Le Jam n’a pas répondu.");
      const show = !fromInvite || pendingInvite === code;
      if (pendingInvite === code) {
        pendingInvite = "";
        CvInvitations.clear("jam", code);
      }
      startLoop(); Jam.apply(r.jam);
      if (show) {
        if (fromInvite && typeof setView === "function") setView("music");
        Jam.open();
        if (typeof toast === "function") toast(tr("Tu as rejoint le Jam de {name}", { name: hostName(r.jam) }), "ok");
      }
      return true;
    }).catch(error => {
      if (epoch !== generation) return false;
      if (/^404\b/.test(error.message)) {
        if (pendingInvite === code) {
          pendingInvite = "";
          CvInvitations.clear("jam", code);
        }
        if (typeof toast === "function") toast(tr("Ce Jam est introuvable ou terminé."), "error");
      } else if (typeof toast === "function") {
        toast(tr("Impossible de rejoindre le Jam pour le moment."), "error");
      }
      return false;
    }).finally(() => {
      if (epoch !== generation) return;
      joining = false;
      if (pendingInvite && pendingInvite !== code) Jam.boot();
    });
  };
  Jam.leave = function () {
    return API.post("/api/jam/leave", {}).then(() => {
      Jam._ended(true);
      if (typeof toast === "function") toast(tr("Tu as quitté le Jam"), "ok");
    }).catch(() => {});
  };

  /* Avatar d'un participant : sa VRAIE photo de profil si elle existe, sinon son
     initiale sur sa couleur. `cls` permet d'ajuster la taille selon l'endroit. */
  function avatarHtml(m, cls) {
    const initiale = esc((m.name || "?").slice(0, 1).toUpperCase());
    const titre = m.host ? tr("{name} · hôte", { name: esc(m.name) }) : esc(m.name);
    if (m.avatar) {
      return `<span class="${cls}" title="${titre}" data-no-tr><img src="${esc(m.avatar)}" alt="${esc(m.name)}"
        onerror="this.parentNode.textContent='${initiale}';this.parentNode.style.background='${esc(m.color)}'"></span>`;
    }
    return `<span class="${cls}" style="background:${esc(m.color)}" title="${titre}" data-no-tr>${initiale}</span>`;
  }

  function hostName(j) {
    const h = (j.members || []).find(m => m.host);
    return h ? h.name : tr("quelqu'un");
  }

  /* ── Panneau ────────────────────────────────────────────────────────────── */
  const IC = {
    people: `<svg viewBox="0 0 24 24" fill="currentColor" width="18" height="18"><path d="M16 11c1.66 0 3-1.34 3-3s-1.34-3-3-3-3 1.34-3 3 1.34 3 3 3zm-8 0c1.66 0 3-1.34 3-3S9.66 5 8 5 5 6.34 5 8s1.34 3 3 3zm0 2c-2.33 0-7 1.17-7 3.5V19h14v-2.5C15 14.17 10.33 13 8 13zm8 0c-.29 0-.62.02-.97.05 1.16.84 1.97 1.97 1.97 3.45V19h6v-2.5c0-2.33-4.67-3.5-7-3.5z"/></svg>`,
    close: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" width="18" height="18"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>`,
  };

  Jam.open = function () { Jam._open = true; Jam._render(); };
  Jam.close = function () { Jam._open = false; Jam._render(); };
  Jam.toggle = function () { Jam._open ? Jam.close() : Jam.open(); };

  /* Bandeau de présence en PLEIN ÉCRAN : qui écoute avec toi, et qui a mis ce titre.
     C'est le petit détail qui fait qu'on « sent » l'autre personne pendant l'écoute. */
  Jam._renderStrip = function () {
    const strip = $("fs-jam-strip");
    if (!strip) return;
    const j = Jam.state;
    if (!Jam.active || !j) { strip.classList.add("hidden"); strip.innerHTML = ""; return; }
    const m = M();
    const cur = (m && m.queue && m.qi >= 0) ? m.queue[m.qi] : null;
    const avas = (j.members || []).map(p =>
      avatarHtml(p, "fs-jam-ava" + (p.online ? "" : " off"))).join("");
    const txt = (cur && cur.by)
      ? tr("{n} à l'écoute · {name} a mis ce titre", { n: j.listeners, name: `<b data-no-tr>${esc(cur.by)}</b>` })
      : tr("{n} à l'écoute", { n: j.listeners });
    strip.innerHTML = `<span class="fs-jam-avas">${avas}</span>
      <span class="fs-jam-txt">${txt}</span>`;
    strip.classList.remove("hidden");
  };

  function panelEl() {
    let p = $("jam-panel");
    if (!p) {
      p = document.createElement("div");
      p.id = "jam-panel"; p.className = "jam-panel hidden";
      document.body.appendChild(p);
    }
    return p;
  }

  Jam._render = function () {
    const n = Jam.state ? (Jam.state.listeners || 1) : 0;
    // Pastille d'accès (barre du haut de Musique)
    const btn = $("jam-btn");
    if (btn) {
      btn.classList.toggle("on", Jam.active);
      btn.innerHTML = IC.people + `<span>${Jam.active ? "Jam · " + n : "Jam"}</span>`;
    }
    // Mini-lecteur (à côté des Paroles) + plein écran : même bouton, même panneau.
    ["mbar-jam", "fs-jam-btn"].forEach(id => {
      const b = $(id);
      if (!b) return;
      b.classList.toggle("on", Jam.active);
      b.title = Jam.active ? tr("Jam · {n} à l'écoute", { n }) : tr("Écouter à plusieurs");
      const badge = b.querySelector(".mbar-jam-n, .fs-jam-n");
      if (badge) badge.textContent = Jam.active ? n : "";
    });
    Jam._renderStrip();
    const p = panelEl();
    if (!Jam._open) { p.classList.add("hidden"); p.classList.remove("show"); return; }
    p.classList.remove("hidden");
    requestAnimationFrame(() => p.classList.add("show"));
    p.innerHTML = Jam.active ? liveHtml(Jam.state) : startHtml();
    wire(p);
    const log = p.querySelector(".jam-chat-log");
    if (log) log.scrollTop = log.scrollHeight;
  };

  function startHtml() {
    return `
      <div class="jam-head">
        <div class="jam-title">${IC.people}<span>${tr("Écouter à deux")}</span></div>
        <button class="jam-x" data-act="close">${IC.close}</button>
      </div>
      <div class="jam-body">
        <p class="jam-lead">${tr("Lance une session : la personne qui te rejoint entend <b>exactement</b> la même chose, au même moment. Vous pouvez tous les deux ajouter des titres, sauter, mettre en pause.")}</p>
        <button class="jam-cta" data-act="create">${tr("Lancer un Jam")}</button>
        <div class="jam-or"><span>${tr("ou rejoindre")}</span></div>
        <div class="jam-joinrow">
          <input class="jam-code-in" aria-label="${tr("Code ou lien d’invitation")}" maxlength="2048" placeholder="${tr("Code ou lien")}" value="${esc(pendingInvite)}" autocomplete="off" spellcheck="false">
          <button class="jam-go" data-act="join">${tr("Rejoindre")}</button>
        </div>
      </div>`;
  }

  function liveHtml(j) {
    const link = j.invite_url || "";
    const members = (j.members || []).map(m => `
      <div class="jam-mem${m.online ? "" : " off"}">
        ${avatarHtml(m, "jam-ava")}
        <span class="jam-mem-name" data-no-tr>${esc(m.name)}${m.host ? " 👑" : ""}</span>
      </div>`).join("");
    const meUid = ((j.members || []).find(m => m.me) || {}).uid;
    const chat = (j.chat || []).slice(-24).map(c => c.sys
      ? `<div class="jam-msg sys">${esc(c.text)}</div>`
      : `<div class="jam-msg${c.uid === meUid ? " me" : ""}" data-no-tr><b>${esc(c.name)}</b> ${esc(c.text)}</div>`).join("")
      || `<div class="jam-msg sys">${tr("Dites-vous ce que vous en pensez 👋")}</div>`;
    return `
      <div class="jam-head">
        <div class="jam-title">${IC.people}<span>${tr("Jam · {n} à l'écoute", { n: j.listeners })}</span></div>
        <button class="jam-x" data-act="close">${IC.close}</button>
      </div>
      <div class="jam-body">
        <div class="jam-codebox">
          <div class="jam-code">${esc(j.code)}</div>
          <div class="jam-code-actions">
            ${link ? `<button class="jam-mini" data-act="copy-link">${tr("Copier le lien")}</button>` : ""}
            <button class="jam-mini" data-act="copy-code">${tr("Copier le code")}</button>
          </div>
        </div>
        <label class="jam-copy-field" ${copyState ? "" : "hidden"}><span>${esc(copyState?.label)}</span>
          <input readonly value="${esc(copyState?.value)}" aria-label="${tr("Code ou lien à copier")}"></label>
        <p class="jam-copy-status" role="status">${esc(copyState?.message)}</p>
        <div class="jam-mems">${members}</div>
        <div class="jam-chat-log">${chat}</div>
        <div class="jam-chat-row">
          <input class="jam-chat-in" maxlength="280" placeholder="${tr("Écrire à {name}…", { name: esc(otherName(j)) })}">
          <button class="jam-go" data-act="send">${tr("Envoyer")}</button>
        </div>
        <div class="jam-reacts">${["🔥", "❤️", "😂", "🎵", "👏", "🤝"].map(e =>
          `<button class="jam-react" data-emo="${e}">${e}</button>`).join("")}</div>
        <button class="jam-leave" data-act="leave">${tr("Quitter le Jam")}</button>
      </div>`;
  }

  function otherName(j) {
    const o = (j.members || []).find(m => !m.me);
    return o ? o.name : tr("tout le monde");
  }

  async function copy(panel, text, label) {
    if (!text) return;
    const code = Jam.state?.code;
    const field = panel.querySelector(".jam-copy-field");
    field.querySelector("span").textContent = label;
    field.hidden = false;
    const copied = await CvInvitations.copy(field.querySelector("input"), text);
    if (Jam.state?.code !== code) return;
    const message = copied ? tr("{label} copié.", { label }) : tr("Copie le texte sélectionné.");
    copyState = { value: text, label, message };
    panel.querySelector(".jam-copy-status")?.replaceChildren(message);
  }

  function wire(p) {
    p.querySelectorAll("[data-act]").forEach(b => b.addEventListener("click", () => {
      const a = b.dataset.act;
      if (a === "close") Jam.close();
      else if (a === "create") Jam.create();
      else if (a === "join") Jam.join(p.querySelector(".jam-code-in").value);
      else if (a === "leave") Jam.leave();
      else if (a === "copy-code") void copy(p, Jam.state.code, tr("Code d’invitation"));
      else if (a === "copy-link") void copy(p, Jam.state.invite_url, tr("Lien d’invitation"));
      else if (a === "send") sendChat(p);
    }));
    const ci = p.querySelector(".jam-code-in");
    if (ci) {
      ci.addEventListener("keydown", e => { if (e.key === "Enter") Jam.join(ci.value); });
      ci.focus();
    }
    const ch = p.querySelector(".jam-chat-in");
    if (ch) ch.addEventListener("keydown", e => { if (e.key === "Enter") sendChat(p); });
    p.querySelectorAll(".jam-react").forEach(b =>
      b.addEventListener("click", () => Jam.chat(b.dataset.emo)));
  }

  function sendChat(p) {
    const el = p.querySelector(".jam-chat-in");
    const t = (el.value || "").trim();
    if (!t) return;
    el.value = "";
    Jam.chat(t);
  }

  /* ── Démarrage ──────────────────────────────────────────────────────────── */
  Jam.boot = function () {
    // Trois points d'entrée, un seul panneau : barre Musique, mini-lecteur, plein écran.
    ["jam-btn", "mbar-jam", "fs-jam-btn"].forEach(id => {
      const b = $(id);
      if (b && !b._wired) { b._wired = true; b.addEventListener("click", Jam.toggle); }
    });
    Jam._render();                                      // libellé du bouton dès l'ouverture
    if (account == null) return;
    if (pendingInvite) {
      void Jam.join(pendingInvite, true);
      return;
    }
    if (Jam._booted) {
      // Rappelé en ouvrant l'onglet Musique : le lecteur existe enfin, on redemande
      // l'état COMPLET (v=0) pour qu'il se cale sur le groupe.
      if (Jam.active) { Jam.v = 0; Jam._poll(); }
      return;
    }
    Jam._booted = true;
    const epoch = generation;
    // Reprise après un rechargement de page : le serveur sait qu'on est dedans.
    API.get("/api/jam/state?v=0").then(r => {
      if (epoch !== generation || joining || pendingInvite) return;
      if (r && r.jam) { startLoop(); Jam.apply(r.jam); }
    }).catch(() => {});
    // On ne quitte PAS le Jam sur « pagehide » : recharger la page, verrouiller son
    // téléphone ou changer d'onglet ne doit éjecter personne. C'est le serveur qui
    // retire ceux qui sont vraiment partis (plus de 2 min sans donner signe de vie).
  };

  function accountChanged() {
    const next = typeof Auth !== "undefined" ? Auth.user?.id ?? null : null;
    if (next === account) return;
    account = next;
    generation++;
    joining = false;
    Jam._polling = false;
    Jam._booted = false;
    Jam._open = false;
    Jam._ended(true);
    if (account != null) Jam.boot();
  }

  function invitationChanged() {
    const invite = CvInvitations.current("jam");
    if (!invite) return;
    pendingInvite = invite;
    Jam.boot();
  }

  document.addEventListener("cv:auth-changed", accountChanged);
  window.addEventListener("hashchange", invitationChanged);
  window.addEventListener("popstate", invitationChanged);
  window.addEventListener("cv:invitation-open", event => {
    if (event.detail?.kind === "jam") invitationChanged();
    else if (pendingInvite) {
      pendingInvite = "";
      Jam._render();
    }
  });
  window.addEventListener("online", () => { if (pendingInvite) Jam.boot(); });

  // Le lecteur peut recaler à chaque frame audio : c'est le meilleur moment pour vérifier.
  document.addEventListener("DOMContentLoaded", () => {
    const a = $("music-audio");
    if (a) {
      a.addEventListener("canplay", () => Jam._sync());
      a.addEventListener("playing", () => Jam._sync());
    }
    accountChanged();
    Jam.boot();
  });
})();
