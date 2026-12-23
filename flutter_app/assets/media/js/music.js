/* music.js — Bibliothèque MUSIQUE de CinéVault (façon Spotify).
   Navigation Albums / Artistes / Titres + recherche, mini-lecteur global persistant
   (file d'attente, aléatoire, répétition) et PAROLES synchronisées (.lrc). */
(function () {
  "use strict";
  const $ = id => document.getElementById(id);
  const esc = s => String(s == null ? "" : s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  const fmt = s => { s = Math.max(0, Math.round(s || 0)); return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0"); };
  const _artists = t => window.MusicInsights ? MusicInsights.artists(t) : esc(t.artist || "");
  const _album = t => window.MusicInsights ? MusicInsights.album(t) : esc(t.album || "");
  const _title = (t, highlighted) => window.MusicInsights ? MusicInsights.title(t,true,highlighted) : (highlighted || esc(t.title));
  const _entityAttrs = (entity,kind) => window.MusicInsights ? MusicInsights.entityAttrs(entity,kind) : "";

  const M = {
    tab: "home", inited: false, loaded: false,
    queue: [], qi: -1, track: null,
    shuffle: false, repeat: 0,      // 0 off · 1 all · 2 one
    lrc: [], lrcIdx: -1, lyricsOpen: false, lyricsStatus: "empty",
    audio: null, _statusTimer: null,
    cat: { sort: "title", order: "asc", genre: "", lrc: false, letter: "", view: "list",
           q: "", tracks: [], total: 0, offset: 0, facets: {}, loading: false, done: false },
  };

  /* ── Initialisation ───────────────────────────────────────── */
  M.init = function () {
    if (!M.inited) { M._wire(); M.inited = true; }
    if (!M.loaded) { M._refreshStatus(); M._show("home"); M.loaded = true; }
    // Jam : au cas où on arrive ici après s'être connecté (le boot au chargement de la
    // page n'avait pas encore de jeton).
    if (window.Jam) Jam.boot();
  };

  M._wire = function () {
    M.audio = $("music-audio");
    // Sous-navigation (tablist) : clic, et ←/→ au clavier (WSEC-07/13)
    const tabs = [...document.querySelectorAll("#view-music .music-tab")];
    tabs.forEach(b => b.addEventListener("click", () => M._show(b.dataset.mtab, true)));
    const tl = document.querySelector("#view-music .music-tabs");
    // Barre de puces plus large que l'écran (téléphone) : fondu du côté où il reste des
    // puces (data-fade = end | start | both, sections.css §6.6) — sinon « Titres » et
    // « Playlists » étaient coupés net, sans indice qu'on peut faire défiler.
    if (tl) {
      let raf = 0;
      const fade = () => {
        raf = 0;
        const max = tl.scrollWidth - tl.clientWidth;
        const l = tl.scrollLeft > 2, r = max > 2 && tl.scrollLeft < max - 2;
        if (l || r) tl.dataset.fade = l && r ? "both" : (r ? "end" : "start");
        else delete tl.dataset.fade;
      };
      const ask = () => { if (!raf) raf = requestAnimationFrame(fade); };
      tl.addEventListener("scroll", ask, { passive: true });
      window.addEventListener("resize", ask);
      // La liste garde sa largeur quand les compteurs arrivent (« Albums 8 755 ») :
      // on observe donc aussi chaque puce, pas seulement le conteneur.
      if (window.ResizeObserver) { const ro = new ResizeObserver(ask); ro.observe(tl); [...tl.children].forEach(c => ro.observe(c)); }
      M._tabsFade = ask;
      ask();
    }
    if (tl) tl.addEventListener("keydown", e => {
      if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(e.key)) return;
      const i = tabs.indexOf(document.activeElement); if (i < 0) return;
      e.preventDefault();
      const ni = e.key === "Home" ? 0 : e.key === "End" ? tabs.length - 1 : (i + (e.key === "ArrowLeft" ? -1 : 1) + tabs.length) % tabs.length;
      const n = tabs[ni];
      n.focus(); n.click();
    });
    const si = $("music-search");
    if (si) {
      let t;
      si.addEventListener("input", () => { clearTimeout(t); t = setTimeout(() => M._search(si.value.trim()), 280); });
    }
    // Mini-lecteur
    $("mbar-play").addEventListener("click", M.toggle);
    $("mbar-prev").addEventListener("click", () => M.prev());
    $("mbar-next").addEventListener("click", () => M.next());
    $("mbar-shuffle").addEventListener("click", () => M._toggleShuffle());
    $("mbar-repeat").addEventListener("click", () => M._cycleRepeat());
    $("mbar-lyrics").addEventListener("click", () => M.openFull("lyrics"));
    $("mbar-pip")?.addEventListener("click", () => M._fsPiP());
    $("mbar-more")?.addEventListener("click", event => { event.stopPropagation(); M._barOptions(event.currentTarget); });
    const mc = $("mbar-artwork") || $("mbar-cover"); if (mc) mc.addEventListener("click", () => M.openFull("cover"));
    M._wireFS();
    const r = $("mbar-range");
    r.addEventListener("input", () => {
      if (!M.audio.duration) return;
      const t = (r.value / 1000) * M.audio.duration;
      M.seek(t);
    });
    const vol = $("mbar-vol");
    const sv = localStorage.getItem("cv_music_vol");
    if (sv != null) { vol.value = sv; M.audio.volume = sv / 100; }
    vol.addEventListener("input", () => { const input=$("fs-vol-input"); input.value=+vol.value/100; input.dispatchEvent(new Event("input")); M._syncVolume(); });
    $("mbar-volume-btn")?.addEventListener("click", () => { $("fs-vol-btn").click(); M._syncVolume(); });
    M.audio.addEventListener("volumechange", M._syncVolume);
    M._syncVolume();
    // Audio events
    M.audio.addEventListener("timeupdate", M._onTime);
    M.audio.addEventListener("loadedmetadata", () => { $("mbar-dur").textContent = fmt(M.audio.duration); M._msPosition(); });
    M.audio.addEventListener("ended", () => { if (M.track && M.track.id) API.musicFeedback(M.track.id, "complete").catch(() => {}); M.next(true); });
    M.audio.addEventListener("play", () => { M._setPlayIcon(true); M._msState("playing"); });
    M.audio.addEventListener("pause", () => { M._setPlayIcon(false); M._msState("paused"); });
    M._mediaSessionSetup();   // contrôles média Windows/OS (façon Spotify)
    M._wireCtx();
  };

  /* ── Contrôles média SYSTÈME (Media Session API) ───────────────────────────
     Affiche la musique dans l'overlay Windows (touches volume/média), l'écran de
     verrouillage, le centre média du navigateur… avec pochette, titre, artiste et
     boutons Lecture/Pause/Précédent/Suivant/Seek — exactement comme Spotify. */
  M._mediaSessionSetup = function () {
    if (!("mediaSession" in navigator)) return;
    const ms = navigator.mediaSession;
    const set = (a, h) => { try { ms.setActionHandler(a, h); } catch (_) {} };
    set("play", () => { M.audio.play().catch(() => {}); });
    set("pause", () => { M.audio.pause(); });
    set("previoustrack", () => M.prev());
    set("nexttrack", () => M.next());
    set("stop", () => { M.audio.pause(); });
    set("seekto", d => { if (d && d.seekTime != null) M.seek(d.seekTime); });
    set("seekbackward", d => M.seek(M.audio.currentTime - ((d && d.seekOffset) || 10)));
    set("seekforward", d => M.seek(M.audio.currentTime + ((d && d.seekOffset) || 10)));
  };
  M._msState = function (s) {
    if ("mediaSession" in navigator) { try { navigator.mediaSession.playbackState = s; } catch (_) {} }
  };
  M._updateMediaSession = function (t) {
    if (!("mediaSession" in navigator) || typeof MediaMetadata === "undefined" || !t) return;
    try {
      const cid = t.has_cover ? t.id : (t.cover_id || t.id);
      const url = location.origin + API.musicCoverUrl(cid);
      navigator.mediaSession.metadata = new MediaMetadata({
        title: t.title || "Musique",
        artist: t.artist || "",
        album: t.album || "",
        artwork: [96, 128, 192, 256, 384, 512].map(s => ({ src: url, sizes: s + "x" + s, type: "image/jpeg" })),
      });
    } catch (_) {}
  };
  M._msPosition = function () {
    if (!("mediaSession" in navigator) || !navigator.mediaSession.setPositionState) return;
    const a = M.audio;
    if (!a || !isFinite(a.duration) || a.duration <= 0) return;
    try {
      navigator.mediaSession.setPositionState({
        duration: a.duration, position: Math.min(a.currentTime || 0, a.duration), playbackRate: a.playbackRate || 1,
      });
    } catch (_) {}
  };

  /* ── Menu CONTEXTUEL façon Plex (clic droit sur titre / album / artiste) ──── */
  M._wireCtx = function () {
    const root = $("music-content");
    if (root) root.addEventListener("contextmenu", e => M._onCtx(e));
    document.addEventListener("click", () => M._closeCtx());
    document.addEventListener("scroll", () => M._closeCtx(), true);
    window.addEventListener("resize",M._closeCtx);
  };
  M._closeCtx = function () { const m = $("music-ctx"); if (m) m.remove(); $("mbar-more")?.setAttribute("aria-expanded","false"); };
  M._barOptions = function (button) {
    if ($("music-ctx") && button.getAttribute("aria-expanded") === "true") { M._closeCtx(); return; }
    M._closeCtx();
    const track=M.track, entries=[];
    entries.push({ic:"☷",label:"Voir la file de lecture",act:()=>M.openFull("queue")});
    entries.push({ic:"▣",label:"Partager sur un écran",act:()=>window.Devices?.open()});
    if (track) {
      entries.push({ic:"＋",label:"Ajouter à une playlist",act:()=>window.PlaylistPicker?.open(track.id,"music")});
      const names=window.MusicInsights ? MusicInsights.names(track) : [track.artist].filter(Boolean);
      names.forEach(name=>entries.push({ic:"↗",label:"Voir "+name,act:()=>{if(typeof setView==="function")setView("music");M._openArtist(name);}}));
      if (track.album_key) entries.push({ic:"◉",label:"Ouvrir l’album",act:()=>{if(typeof setView==="function")setView("music");M._openAlbum(track.album_key,track,false);}});
      entries.push({ic:"♫",label:"Lancer la radio de ce titre",act:()=>API.musicRadio(track.id,[],40).then(rows=>{if(rows?.length)M.play([track,...rows.filter(t=>t.id!==track.id)],0);}).catch(()=>M._toast("La radio est momentanément indisponible."))});
    }
    entries.push({ic:"♧",label:window.Jam?.active ? "Jam · "+(Jam.state?.listeners || 1)+" à l’écoute" : "Jam · écouter à plusieurs",act:()=>window.Jam?.open()});
    const rect=button.getBoundingClientRect();M._showCtx(rect.right-280,rect.top-8,entries);
    button.setAttribute("aria-expanded","true");
    const menu=$("music-ctx");
    if(menu){
      menu.classList.add("music-ctx--bar-options");
      const shapes={"☷":"M4 5h16M4 10h16M4 15h10M17 16v6M14 19h6","▣":"M3 9V4h18v16h-7M3 19h.01M3 14a5 5 0 0 1 5 5M3 10a9 9 0 0 1 9 9","＋":"M12 5v14M5 12h14","↗":"M7 17 17 7M7 7h10v10","◉":"M3 3h18v18H3zM12 7a5 5 0 1 0 0 10 5 5 0 0 0 0-10M12 12h.01","♫":"M9 18V5l11-2v13M9 8l11-2M3 18a3 3 0 1 0 6 0 3 3 0 0 0-6 0M14 16a3 3 0 1 0 6 0 3 3 0 0 0-6 0","♧":"M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2M9 3a4 4 0 1 0 0 8 4 4 0 0 0 0-8M17 4a4 4 0 0 1 0 7M22 21v-2a4 4 0 0 0-3-4"};
      menu.querySelectorAll(".mctx-ic").forEach(icon=>{const path=shapes[icon.textContent];if(path)icon.innerHTML=`<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${path}"/></svg>`;});
      if(track){
        const head=document.createElement("div");head.className="music-menu-track";head.setAttribute("aria-hidden","true");
        head.innerHTML=`<img src="${esc(API.musicCoverUrl(track.has_cover?track.id:(track.cover_id||track.id)))}" alt=""><div><strong>${esc(track.title||"")}</strong><span>${esc(track.artist||"")}</span></div>`;
        menu.prepend(head);
      }
      const items=[...menu.querySelectorAll(".mctx-item")];items[2]?.classList.add("mctx-item--group");items.at(-1)?.classList.add("mctx-item--group");
      const bar=$("music-bar").getBoundingClientRect(),gap=12;
      menu.style.maxHeight=Math.max(120,bar.top-gap*2)+"px";
      menu.style.left=Math.max(gap,Math.min(rect.right-menu.offsetWidth,innerWidth-menu.offsetWidth-gap))+"px";
      menu.style.top="auto";
      menu.style.bottom=(innerHeight-bar.top+gap)+"px";
      menu.querySelector("button")?.focus();
    }
    menu?.addEventListener("keydown",event=>{
      const items=[...menu.querySelectorAll("button")],i=items.indexOf(document.activeElement);
      if(event.key==="Escape"){event.preventDefault();M._closeCtx();button.focus();}
      else if(["ArrowDown","ArrowUp","Home","End"].includes(event.key)){event.preventDefault();items[event.key==="Home"?0:event.key==="End"?items.length-1:(i+(event.key==="ArrowDown"?1:-1)+items.length)%items.length]?.focus();}
      else if(event.key==="Tab")M._closeCtx();
    });
  };
  M._homeListByKey = function (k) {
    const h = M._home || {};
    return { recent: h.recent, most: h.most_played, fav: h.favorites, old: h.forgotten }[k || "recent"] || [];
  };
  M._trackFromEl = function (el) {
    if (el.classList.contains("cat-r") || el.classList.contains("cat-c")) return M.cat.tracks[+el.dataset.i];
    if (el.classList.contains("home-track")) return M._homeListByKey(el.dataset.list)[+el.dataset.i];
    if (el.classList.contains("mtrack")) {
      const tl = el.querySelector(".mtrack-title");
      return { id: el.dataset.id, title: (tl ? tl.textContent : "").replace("paroles", "").trim(), artist: "" };
    }
    return null;
  };
  M._onCtx = function (e) {
    const el = e.target.closest(".mtrack, .cat-r, .cat-c, .home-track, .malbum, .home-album, .home-artist, .martist-card, .home-mix");
    if (!el) return;
    e.preventDefault(); M._closeCtx();
    const items = [];
    const tr = window.MusicInsights?.trackFromEl(el) || M._trackFromEl(el);
    if (tr && tr.id) {
      items.push({ ic: "▶", label: "Lire", act: () => M._ctxPlayTrack(tr) });
      items.push({ ic: "⏭", label: "Ajouter à la file", act: () => M._ctxQueue([tr]) });
      items.push({ ic: "📻", label: "Lancer la radio", act: () => API.musicRadio(tr.id, [], 40).then(t => { if (t && t.length) M.play([tr, ...t.filter(x => x.id !== tr.id)], 0); }) });
      items.push({ ic: "＋", label: "Ajouter à une playlist", act: () => window.PlaylistPicker && PlaylistPicker.open(tr.id, "music") });
      const artists = window.MusicInsights ? MusicInsights.names(tr) : [tr.artist].filter(Boolean);
      artists.forEach(name => items.push({ ic:"👤", label:"Voir " + name, act:() => M._openArtist(name) }));
    } else if (el.dataset.key) {                 // album
      const key = el.dataset.key;
      items.push({ ic: "▶", label: "Lire l'album", act: () => M._openAlbum(key, null, true) });
      items.push({ ic: "⏭", label: "Ajouter à la file", act: () => API.musicAlbum(key).then(t => M._ctxQueue(t || [])) });
      items.push({ ic: "📂", label: "Ouvrir l'album", act: () => M._openAlbum(key, null, false) });
    } else if (el.dataset.name) {                // artiste
      const name = el.dataset.name;
      items.push({ ic: "👤", label: "Voir l'artiste", act: () => M._openArtist(name) });
      items.push({ ic: "▶", label: "Lancer le mix", act: () => API.musicMix("artist", name).then(t => { if (t && t.length) M.play(t, 0); }) });
    } else if (el.classList.contains("home-mix")) {
      const mix = M._mixFromCard(el);
      items.push({ ic: "📂", label: "Ouvrir le mix", act: () => M._openMix(mix) });
      items.push({ ic: "▶", label: "Lire le mix", act: () => M._playMix(mix) });
      items.push({ ic: "⏭", label: "Ajouter à la file", act: () => API.musicMix(mix.kind, mix.value).then(t => M._ctxQueue(t || [])).catch(() => M._toast("Impossible de charger ce mix. Réessaie dans un instant.")) });
    }
    if (!items.length) return;
    M._showCtx(e.clientX, e.clientY, items);
  };
  M._ctxPlayTrack = function (tr) { M.play([tr], 0); };   // radio infinie prend le relais
  M._ctxQueue = function (tracks) {
    if (!tracks || !tracks.length) return;
    const j = M._jam();
    if (j) {   // en Jam : ça part dans la file COMMUNE, avec ton nom à côté
      j.add(tracks, "end").then(n => M._toast && M._toast(
        n ? `${n} titre${n > 1 ? "s" : ""} ajouté${n > 1 ? "s" : ""} au Jam` : "Déjà dans la file"));
      return;
    }
    if (!M.queue.length) { M.play(tracks, 0); return; }
    const have = new Set(M.queue.map(x => x.id));
    let added = 0;
    tracks.forEach(t => { if (t && t.id && !have.has(t.id)) { M.queue.push(t); have.add(t.id); added++; } });
    M._toast && M._toast(`${added} titre${added > 1 ? "s" : ""} ajouté${added > 1 ? "s" : ""} à la file`);
  };
  M._showCtx = function (x, y, items) {
    const m = document.createElement("div");
    m.id = "music-ctx"; m.className = "music-ctx";
    m.setAttribute("role","menu"); m.setAttribute("aria-label","Options de la musique");
    m.innerHTML = items.map((it, i) => `<button class="mctx-item" data-i="${i}"><span class="mctx-ic">${it.ic}</span>${esc(it.label)}</button>`).join("");
    document.body.appendChild(m);
    const w = m.offsetWidth, h = m.offsetHeight;
    m.style.left = Math.max(8,Math.min(x, window.innerWidth - w - 8)) + "px";
    m.style.top = Math.max(8,Math.min(y, window.innerHeight - h - 8)) + "px";
    m.querySelectorAll("button").forEach(button=>button.setAttribute("role","menuitem"));
    m.querySelectorAll(".mctx-item").forEach(b => b.addEventListener("click", ev => {
      ev.stopPropagation(); M._closeCtx(); const it = items[+b.dataset.i]; if (it) it.act();
    }));
  };
  M._toast = function (msg) {
    let t = $("music-toast");
    if (!t) { t = document.createElement("div"); t.id = "music-toast"; t.className = "music-toast"; document.body.appendChild(t); }
    t.textContent = msg; t.classList.add("show");
    clearTimeout(M._toastT); M._toastT = setTimeout(() => t.classList.remove("show"), 2400);
  };

  /* ── Statut (scan en cours) ───────────────────────────────── */
  // Bandeau d'état (§6.17) : message neutre pour la famille, détail technique réservé
  // à l'admin (WSEC-22) ; les chiffres de la bibliothèque vont dans les onglets.
  const _isAdmin = () => !!(window.Auth && Auth.isAdmin);
  const _note = (kind, title, text, tech) => `<div class="cvs-note cvs-note--${kind} music-note" role="${kind === "danger" || kind === "warning" ? "alert" : "status"}">
      <span class="music-note__title">${esc(title)}</span>${text ? ` <span class="music-note__text">${esc(text)}</span>` : ""}
      ${tech && _isAdmin() ? `<details class="cvs-state__tech"><summary>Détail technique</summary><code>${esc(tech)}</code></details>` : ""}</div>`;
  M._refreshStatus = function () {
    API.musicStatus().then(s => {
      const el = $("music-status");
      if (!s || !s.available) { el.innerHTML = _note("warning", "La bibliothèque musicale est momentanément indisponible.", "", "Module musique indisponible (mutagen manquant côté serveur)."); return; }
      if (!s.root_ok) { el.innerHTML = _note("warning", "La bibliothèque musicale est momentanément indisponible.", "Le disque de la musique ne répond pas.", "Racine de la musique introuvable sur le serveur."); return; }
      // Compteurs dans les onglets (plus de ligne grise sous la barre)
      const fr = n => (+n || 0).toLocaleString("fr-FR");
      document.querySelectorAll("#view-music [data-mcount]").forEach(c => {
        const n = s[c.dataset.mcount]; c.textContent = n ? fr(n) : "";
      });
      const summary = $("music-library-summary");
      if (summary) summary.textContent = fr(s.tracks) + " titres · " + fr(s.artists) + " artistes";
      const tl = document.querySelector("#view-music .music-tabs");
      if (tl && s.tracks) tl.title = `${fr(s.tracks)} titres · ${fr(s.artists)} artistes · ${fr(s.albums)} albums`;
      if (s.scanning) {
        const pct = s.total ? Math.round(s.scanned * 100 / s.total) : 0;
        el.innerHTML = `<div class="cvs-note cvs-note--info music-note" role="status"><span class="music-note__title">${esc(s.phase === "vérification des doublons audio" ? "Nettoyage des copies audio" : "Classement de la bibliothèque")}</span> <span class="music-note__text cv-tnum">${fr(s.scanned)} sur ${fr(s.total)} (${pct} %)</span>
          <span class="cvs-meter cvs-meter--accent"><span class="cvs-meter__fill" style="--p:${(pct / 100).toFixed(3)}"></span></span></div>`;
        clearTimeout(M._statusTimer); M._statusTimer = setTimeout(() => M._refreshStatus(), 2500);
      } else {
        // l'enrichissement (pochettes/genre/année) est désormais AUTOMATIQUE toutes les 24h côté serveur
        el.innerHTML = "";
        if (!el.parentElement.querySelector(".art-hero,.pl-page,.music-auto-loading") && ["home", "albums", "artists", "songs"].includes(M.tab)) M._show(M.tab, true);
      }
    }).catch(() => {
      const el = $("music-status");
      if (el) el.innerHTML = _note("warning", "La bibliothèque musicale est momentanément indisponible.", "Réessaie dans un instant.");
    });
  };

  // Enrichissement (admin) : pochettes HD + genre + année (Deezer, + Shazam audio en option).
  // Deux choix EXPLICITES (l'ancien confirm faisait dire « Annuler » à « Deezer seul »).
  M._startEnrich = function () {
    if (!window.CvDialog) return;
    CvDialog.choose({
      title: "Compléter les infos manquantes",
      body: "Pochettes, genre et année via Deezer. La reconnaissance audio (Shazam) retrouve en plus les titres introuvables, dans la limite d'environ 90 par jour.",
      choices: [{ label: "Deezer seul", value: "deezer" }, { label: "Deezer + Shazam", value: "shazam", kind: "accent" }],
    }).then(v => {
      if (!v) return;
      API.musicEnrich(800, v === "shazam").then(() => { M._enrichRunning = true; M._pollEnrich(); });
    });
  };
  M._pollEnrich = function () {
    API.musicEnrichStatus().then(st => {
      const el = $("music-status");
      if (st.running) {
        const pct = st.total ? Math.round(st.done * 100 / st.total) : 0;
        // Bouton « Arrêter » : admin seulement (la route répond 403 aux autres comptes)
        el.innerHTML = `<div class="cvs-note cvs-note--info music-note" role="status"><span class="music-note__title">Complétion des fiches</span>
          <span class="music-note__text cv-tnum">${st.done} sur ${st.total} (${pct} %) · ${st.covers} pochettes, ${st.fixed} titres corrigés${st.shazam ? " · " + st.shazam + " reconnus à l'écoute" : ""}</span>
          ${_isAdmin() ? `<button type="button" class="cv-btn cv-btn--secondary cv-btn--sm music-enrich-btn" id="music-enrich-stop">Arrêter</button>` : ""}</div>`;
        const sb = $("music-enrich-stop"); if (sb) sb.addEventListener("click", () => API.musicEnrichStop().catch(() => {}));
        setTimeout(() => M._pollEnrich(), 1500);
      } else {
        M._enrichRunning = false;
        M._toast(`Terminé : ${st.covers || 0} pochettes ajoutées, ${st.fixed || 0} titres complétés`);
        M._refreshStatus();
        if (!M.q && (M.tab === "home" || M.tab === "albums" || M.tab === "artists")) M._show(M.tab, true);
      }
    });
  };

  /* ── Navigation ───────────────────────────────────────────── */
  // Page musique COURANTE (pour l'historique / bouton retour) + entrée dans une sous-page
  M._curThunk = null;
  M._refreshLibraryView = async function () {
    const c=$("music-content");if(!c)return true;
    if(c._cvLiveRefresh&&await c._cvLiveRefresh())return true;
    const res=$("cat-results"),cat=M.cat,page=M._curThunk,generation=cat?.generation;
    if(!res||M.tab!=="songs")return false;
    if(cat.loading)return true;
    const tracks=[],wanted=Math.max(60,cat.tracks.length);let latest;
    do {
      latest=await API.musicCatalog({q:cat.q,sort:cat.sort,order:cat.order,genre:cat.genre,lrc:cat.lrc,letter:cat.letter,limit:60,offset:tracks.length});
      if(page!==M._curThunk||generation!==cat.generation||res!==$("cat-results"))return true;
      const batch=latest?.tracks||[];tracks.push(...batch);if(!batch.length)break;
    }while(tracks.length<wanted&&tracks.length<(latest.total||0));
    if(JSON.stringify(tracks)===JSON.stringify(cat.tracks))return true;
    const finish=window.CvLiveDom?.capture(c);
    cat.tracks=tracks;cat.offset=tracks.length;cat.total=latest.total||0;cat.facets=latest.facets||cat.facets;cat.done=tracks.length>=cat.total;
    M._catRenderShell();M._catRenderResults(false);M._catRenderMore();finish?.();return true;
  };
  M._navInto = function (thunk) {
    M._libraryCrates?.destroy();M._libraryCrates=null;
    $("view-music")?.classList.add("music-detail-open");
    M._collectionObserver?.disconnect();
    M._catIO?.disconnect();
    if (!window._navApplying && window.navPush) window.navPush(M._curThunk || (() => M._show(M.tab, true)));
    M._curThunk = thunk;
    // Sous-page ouverte depuis des résultats de recherche : le champ du haut se vide, Retour
    // les rétablit (l'onglet « Titres » garde sa requête : c'est le filtre de son catalogue).
    if (M.q && M.tab !== "songs"&&!window.CvLiveDom?.active) { M.q = ""; M._qSeq++; M._sync(""); }
  };

  M._show = function (tab, force) {
    M._libraryCrates?.destroy();M._libraryCrates=null;
    M._dropRecordShelves?.($("music-content"));
    $("view-music")?.classList.remove("music-detail-open");
    M._collectionObserver?.disconnect();
    M._catIO?.disconnect();
    if (tab && tab !== M.tab) { M.tab = tab; }
    if ($("view-music")) $("view-music").dataset.musicTab = M.tab;
    // Retour à un onglet (clic, « Tout voir »…) : la recherche affichée cède la place et le
    // champ du haut se vide (contrat CS1). « Titres » garde la requête comme filtre.
    if (M.q && M.tab !== "songs"&&!window.CvLiveDom?.active) { M.q = ""; M._qSeq++; M._sync(""); }
    M._curThunk = (t => () => M._show(t, true))(M.tab);
    document.querySelectorAll("#view-music .music-tab").forEach(b => {
      const on = b.dataset.mtab === M.tab;
      b.classList.toggle("active", on);
      b.setAttribute("aria-selected", on ? "true" : "false");
      b.tabIndex = on ? 0 : -1;
      if (on && b.parentElement.scrollWidth > b.parentElement.clientWidth) b.scrollIntoView({ block: "nearest", inline: "nearest" });
    });
    if (window._hdrDdSyncMusic) window._hdrDdSyncMusic(M.tab);   // synchronise le menu déroulant du header
    const c = $("music-content");
    if (M.tab === "home")    M._renderHome(c);
    else if (M.tab === "albums")  M._renderAlbums(c);
    else if (M.tab === "artists") M._renderArtists(c);
    else if (M.tab === "playlists") M._renderPlaylists(c);
    else if (M.tab === "songs")  M._renderSongs(c);
  };

  M._renderPlaylists = function (c) {
    M._collectionObserver?.disconnect();
    const view = $("view-music"); if (view&&!window.CvLiveDom?.active) view.scrollTop = 0;
    const page = M._curThunk;
    if(!window.CvLiveDom?.active)c.innerHTML = M._skelRow(8);
    API.plList("music").then(list => {
      if (page !== M._curThunk) return;
      list = list || [];
      let html = `
        <div class="pl-head">
          <div><h2 class="music-h2">Tes playlists</h2>
            <span class="home-shelf-sub">${list.length ? list.length + " playlist" + (list.length > 1 ? "s" : "") + " · clic droit sur un titre pour l'ajouter" : "Crée ta première playlist"}</span></div>
          <div class="pl-new"><label class="cv-field cv-focus-field"><span class="cv-sr-only">Nom de la nouvelle playlist</span><input id="pl-create-name" placeholder="Nom de la nouvelle playlist" maxlength="80"></label>
            <button type="button" class="cv-btn cv-btn--accent" id="pl-create-go">Créer</button></div>
        </div>`;
      html += `<div class="plgrid"></div><div class="music-auto-more"><button type="button" class="cv-btn cv-btn--secondary">Charger la suite</button></div>`;
      c.innerHTML = html;
      M._bindCovers(c);
      const create = () => {
        const n = $("pl-create-name").value.trim(); if (!n) return;
        API.plCreate(n, "music").then(() => { if (page === M._curThunk) M._renderPlaylists(c); });
      };
      $("pl-create-go").addEventListener("click", create);
      $("pl-create-name").addEventListener("keydown", e => { if (e.key === "Enter") create(); });
      const grid = c.querySelector(".plgrid"), more = c.querySelector(".music-auto-more");
      let offset = 0;
      const append = () => {
        if (page !== M._curThunk) return;
        const chunk = document.createElement("div"); chunk.className = "music-collection-batch";
        const batch = list.slice(offset,offset + 12); offset += batch.length;
        chunk.innerHTML = batch.map(M._plHomeCard).join("") + (offset >= list.length ? M._plNewCard("plhome-new-tab") : "");
        grid.appendChild(chunk); M._bindCovers(chunk);
        chunk.querySelectorAll(".plhome").forEach(el => el.addEventListener("click",e => {
          if (e.target.closest(".home-card-play")) API.plGet(el.dataset.id).then(p => M._playPlaylistItems(p)).catch(() => M._toast("Impossible de charger cette playlist."));
          else M._openPlaylist(el.dataset.id);
        }));
        const nt = chunk.querySelector(".plhome-new");
        nt?.addEventListener("click",() => { const input = $("pl-create-name"); input?.focus(); input?.scrollIntoView({block:"center"}); });
        if (offset >= list.length) { more.remove(); M._collectionObserver?.disconnect(); }
      };
      more.querySelector("button").addEventListener("click",append); append();
      if (more.isConnected && window.IntersectionObserver) {
        M._collectionObserver = new IntersectionObserver(items => { if (items.some(item => item.isIntersecting)) append(); },{rootMargin:"180px"});
        M._collectionObserver.observe(more);
      }
    }).catch(() => { if (page === M._curThunk) M._autoError(c,() => M._renderPlaylists(c)); });
  };

  // Même page cinéma et mêmes commandes pour les playlists personnelles et les sélections.
  M._openPlaylist = function (id) {
    M._navInto(() => M._openPlaylist(id));
    const c = $("music-content"), page = M._curThunk;
    M._autoLoading(c,"cette playlist");
    API.plGet(id).then(p => {
      if (page !== M._curThunk) return;
      // Contrat C1 : une playlist musique peut aussi contenir des CLIPS vidéo (kind « clip »).
      // Les titres se lisent dans le lecteur audio, les clips dans le lecteur vidéo (en file).
      const all = p.items || [];
      const tracks = all.filter(t => t.kind !== "clip");
      const clips = all.filter(t => t.kind === "clip");
      const covers = [];
      tracks.forEach(t => { const cid = _tcov(t); if (cid && covers.length < 4 && !covers.includes(cid)) covers.push(cid); });
      const art = M._mosaicN(covers, p.name);
      const total = tracks.reduce((s, t) => s + (+t.duration || 0), 0);
      const durTxt = total >= 3600 ? `${Math.floor(total / 3600)} h ${String(Math.floor(total % 3600 / 60)).padStart(2, "0")} min`
        : `${Math.floor(total / 60)} min`;
      const ic = {
        pen: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="18" height="18"><path d="M12 20h9M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4z"/></svg>`,
        trash: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="18" height="18"><path d="M3 6h18M8 6V4h8v2M6 6l1 14h10l1-14M10 11v6M14 11v6"/></svg>`,
        queue: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="18" height="18"><path d="M3 6h13M3 12h13M3 18h8M18 14v8M14 18h8"/></svg>`,
        clock: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" width="15" height="15"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 3"/></svg>`,
      };
      const rows = all.map((t, i) => {
        const isClip = t.kind === "clip";
        const rid = t.item_id || t.id;
        const cov = isClip
          ? `<span class="plrow-clipthumb"><img loading="lazy" decoding="async" src="${esc(API.mvThumbUrl(t.id))}" alt=""></span>`
          : M._cov(_tcov(t), (t.title || "") + (t.artist || ""));
        return `
        <div class="plrow mtrack music-auto-track${isClip ? " plrow--clip" : ""}" data-i="${i}" data-id="${esc(t.id)}" data-kind="${isClip ? "clip" : "track"}" tabindex="0" role="button" data-cvs-key aria-label="${isClip ? "Regarder le clip" : "Lire"} ${esc(t.title)}${t.artist ? ", " + esc(t.artist) : ""}">
          <span class="plrow-idx"><span class="plrow-no">${i + 1}</span><span class="plrow-playic">${_PLAY_SVG}</span></span>
          <div class="plrow-main">
            <div class="plrow-cov">${cov}</div>
            <div class="plrow-txt">
              <span class="plrow-title">${isClip ? esc(t.title) : _title(t)}${isClip ? ` <span class="plrow-clipbadge">Clip</span>` : (t.has_lrc ? ` <span class="mtrack-lrc">paroles</span>` : "")}</span>
              <span class="plrow-artist">${_artists(t)}</span>
            </div>
          </div>
          <span class="plrow-album">${isClip ? "Clip vidéo" : _album(t)}</span>
          <div class="plrow-tools">
            <button type="button" class="plrow-btn" title="Ajouter à une playlist" aria-label="Ajouter ${esc(t.title)} à une playlist" onclick="event.stopPropagation();window.PlaylistPicker&&PlaylistPicker.open('${esc(isClip ? t.id : t.id)}','${isClip ? "video" : "music"}')">＋</button>
            <button type="button" class="plrow-btn" title="Retirer de la playlist" aria-label="Retirer ${esc(t.title)} de la playlist" onclick="event.stopPropagation();Music._plRemove('${id}','${esc(rid)}')">✕</button>
          </div>
          <span class="plrow-dur">${isClip ? "" : fmt(t.duration)}</span>
        </div>`;
      }).join("");
      const countTxt = `${tracks.length} titre${tracks.length > 1 ? "s" : ""}` + (clips.length ? `<i>·</i>${clips.length} clip${clips.length > 1 ? "s" : ""}` : "");
      c.innerHTML = `
        <div class="pl-page music-auto-page music-auto-page--cinema" style="--h:${M._hueOf(p.name)}">
          ${M._playlistHero({title:p.name,kicker:"PLAYLIST",subtitle:"Ta sélection, à ton rythme",details:`<b>Par toi</b><i>·</i>${countTxt}${total ? `<i>·</i>${durTxt}` : ""}`},art)}
          <div class="music-auto-toolbar"><div class="music-auto-actions">
            <button type="button" class="cv-btn cv-btn--play" id="pl-play-all" ${all.length ? "" : "disabled"}>${_PLAY_SVG}<span>${tracks.length || !clips.length ? "Tout lire" : "Regarder les clips"}</span></button>
            ${clips.length && tracks.length ? `<button type="button" class="cv-btn cv-btn--secondary cv-btn--sm" id="pl-play-clips" title="Regarder les clips à la suite">${clips.length === 1 ? "Regarder le clip" : `Regarder les ${clips.length} clips`}</button>` : ""}
            <button type="button" class="cv-btn cv-btn--secondary${M.shuffle ? " on" : ""}" id="pl-shuffle" ${tracks.length ? "" : "disabled"}>${_ICO.shuffle}<span>Aléatoire</span></button>
            <button type="button" class="cv-btn cv-btn--ghost" id="pl-queue" ${tracks.length ? "" : "disabled"}>${ic.queue}<span>Ajouter à la file</span></button>
            <button type="button" class="pl-iconbtn" id="pl-ren" title="Renommer la playlist" aria-label="Renommer la playlist">${ic.pen}</button>
            <button type="button" class="pl-iconbtn danger" id="pl-del" title="Supprimer la playlist" aria-label="Supprimer la playlist">${ic.trash}</button>
          </div><label class="cv-field music-auto-search"><span class="cv-sr-only">Rechercher dans cette playlist</span><input type="search" placeholder="Rechercher dans cette playlist" aria-label="Rechercher dans cette playlist" autocomplete="off"></label></div>
          <p class="music-auto-count" role="status" aria-live="polite" hidden></p>
          ${all.length ? `
          <div class="pl-listhead">
            <span class="plrow-idx">#</span><span>Titre</span>
            <span class="plrow-album">Album</span><span></span><span class="pl-listhead-dur">${ic.clock}</span>
          </div>
          <div class="pl-list">${rows}</div><p class="music-hint music-auto-no-results" hidden>Aucun titre ne correspond à ta recherche.</p>`
          : `<div class="music-hint">Playlist vide — clic droit sur n'importe quel titre → « Ajouter à une playlist », ou le « ＋ » sur les lignes du catalogue et sur les vignettes des clips.</div>`}
        </div>`;
      M._bindCovers(c);
      M._wirePlaylistHero(c,all[0]);
      M._highlightRow();
      c.querySelector(".music-collection-back").addEventListener("click",M._collectionBack);
      M._wirePlaylistFilter(c,all);
      c.querySelector("h1").focus({preventScroll:true});
      const playClips = i => { if (clips.length && typeof Player !== "undefined" && Player.playClips) Player.playClips(clips, i, p.name); };
      $("pl-play-all").addEventListener("click", () => { if (tracks.length) M.play(tracks, 0); else playClips(0); });
      const pc = $("pl-play-clips");
      if (pc) pc.addEventListener("click", () => playClips(0));
      $("pl-shuffle").addEventListener("click", () => {
        if (!tracks.length) return;
        if (!M.shuffle) M._toggleShuffle();
        $("pl-shuffle").classList.add("on");
        M.play(tracks, Math.floor(Math.random() * tracks.length));
      });
      $("pl-queue").addEventListener("click", () => M._ctxQueue(tracks));
      // Dialogues maison (WSEC-19) : plus de confirm()/prompt() natifs
      $("pl-del").addEventListener("click", () => {
        CvDialog.confirm({ title: "Supprimer cette playlist ?", body: `« ${p.name || "Playlist"} » et sa liste de titres seront supprimées. Les titres restent dans la bibliothèque.`, confirmLabel: "Supprimer", danger: true })
          .then(ok => { if (ok) API.plDelete(id).then(() => { M._toast("Playlist supprimée"); M._show("playlists", true); }); });
      });
      $("pl-ren").addEventListener("click", () => {
        CvDialog.prompt({ title: "Renommer la playlist", value: p.name || "", placeholder: "Nom de la playlist", confirmLabel: "Renommer", maxlength: 80 })
          .then(n => { if (n && n.trim()) API.plRename(id, n.trim()).then(() => M._openPlaylist(id)); });
      });
      c.querySelectorAll(".plrow").forEach(el => el.addEventListener("click", () => {
        const it = all[parseInt(el.dataset.i, 10)];
        if (!it) return;
        if (it.kind === "clip") {
          try { if (M.audio) M.audio.pause(); } catch (_) {}   // le clip remplace la musique
          playClips(clips.indexOf(it));
        } else M.play(tracks, tracks.indexOf(it));
      }));
    }).catch(() => { if (page === M._curThunk) M._autoError(c,() => { window._navApplying = true; try { M._openPlaylist(id); } finally { window._navApplying = false; } }); });
  };
  // « Lire » depuis une carte de playlist : les titres dans le lecteur audio ; une
  // playlist faite UNIQUEMENT de clips se regarde dans le lecteur vidéo.
  M._playPlaylistItems = function (p) {
    const all = (p && p.items) || [];
    const tracks = all.filter(t => t.kind !== "clip");
    if (tracks.length) { M.play(tracks, 0); return; }
    const clips = all.filter(t => t.kind === "clip");
    if (clips.length && typeof Player !== "undefined" && Player.playClips) Player.playClips(clips, 0, p.name);
  };

  M._plRemove = function (id, itemId) {
    API.plRemove(id, itemId).then(() => M._openPlaylist(id));
  };

  /* ── ACCUEIL (façon Spotify) ──────────────────────────────── */
  const _PLAY_SVG = `<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M8 5v14l11-7z"/></svg>`;

  // Pochette de secours : dégradé coloré déterministe (façon Spotify) + note — jamais de carré noir.
  M._gph = function (seed) {
    seed = String(seed || "♪"); let h = 0;
    for (let i = 0; i < seed.length; i++) h = (h * 31 + seed.charCodeAt(i)) % 360;
    return `<div class="ph-grad" style="--h:${h}"><svg viewBox="0 0 24 24" fill="currentColor"><path d="M12 3v10.55A4 4 0 1 0 14 17V7h3.5V3z"/></svg></div>`;
  };
  M._cov = function (id, seed) {
    if (!id) return M._gph(seed);
    return `<img class="mcov" loading="lazy" data-seed="${esc(String(seed || ""))}" src="${API.musicCoverUrl(id)}" alt="">`;
  };
  // Photo d'artiste (vraie photo Deezer/AudioDB…) avec repli pochette album puis dégradé.
  M._artistImg = function (name, coverId) {
    return `<img class="mcov" loading="lazy" data-seed="${esc(name)}" data-fallback="${coverId ? esc(API.musicCoverUrl(coverId)) : ""}" src="${API.musicArtistImg(name)}" alt="">`;
  };
  // Pochette d'album : cover embarquée → pochette Deezer (album-art) → dégradé. Plus de carrés vides.
  M._albumImg = function (coverId, artist, album, seed) {
    seed = seed || ((album || "") + (artist || ""));
    if (coverId) {
      const fb = API.musicAlbumArt(artist, album);
      return `<img class="mcov" loading="lazy" data-seed="${esc(seed)}"${fb ? ` data-fallback="${esc(fb)}"` : ""} src="${API.musicCoverUrl(coverId)}" alt="">`;
    }
    const art = API.musicAlbumArt(artist, album);
    if (art) return `<img class="mcov" loading="lazy" data-seed="${esc(seed)}" src="${esc(art)}" alt="">`;
    return M._gph(seed);
  };
  // Branche le repli (photo → pochette → dégradé) sur toutes les <img.mcov> d'un conteneur.
  M._bindCovers = function (c) {
    c.querySelectorAll("img.mcov").forEach(img => {
      if (img._covBound) return; img._covBound = true;
      img.addEventListener("error", function () {
        const fb = img.dataset.fallback;
        if (fb && !img._triedFb) { img._triedFb = true; img.src = fb; return; }
        const wrap = document.createElement("div"); wrap.innerHTML = M._gph(img.dataset.seed || "");
        if (wrap.firstElementChild) img.replaceWith(wrap.firstElementChild);
      });
    });
  };
  const _tcov = t => (t && t.has_cover) ? t.id : ((t && t.cover_id) || "");

  // teinte déterministe (0-359) à partir d'un nom — pour les bandeaux de mix
  M._hueOf = function (seed) {
    seed = String(seed || "mix"); let h = 0;
    for (let i = 0; i < seed.length; i++) h = (h * 31 + seed.charCodeAt(i)) % 360;
    return h;
  };

  // squelettes de chargement (shimmer) — remplace les « Chargement… » texte
  M._skelRow = (n, circle) => `<div class="mh-row">${Array.from({ length: n || 7 }, () => `
    <div class="skel-card"><div class="skel-cov${circle ? " skel-circle" : ""}"></div><div class="skel-line"></div><div class="skel-line s"></div></div>`).join("")}</div>`;
  M._skelHome = () => `
    <div class="mhome-banner mhome-banner--skel" aria-hidden="true"><div class="cv-skel mhome-skel-card"></div></div>
    <section class="home-shelf"><div class="skel-line skel-title"></div>${M._skelRow(7)}</section>
    <section class="home-shelf"><div class="skel-line skel-title"></div>${M._skelRow(7)}</section>`;
  // Carte activable au clavier (WSEC-07) : une seule tabulation par carte, Entrée/Espace
  // = clic (écouteur délégué d'app.js sur [data-cvs-key]). Le ▶ interne reste à la souris.
  const _key = label => `tabindex="0" role="button" data-cvs-key aria-label="${esc(label)}"`;
  const _playBtn = `<button type="button" class="home-card-play" tabindex="-1" aria-hidden="true">${`<svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M8 5v14l11-7z"/></svg>`}</button>`;

  const _ICO = {
    play: `<svg viewBox="0 0 24 24" fill="currentColor" width="13" height="13"><path d="M8 5v14l11-7z"/></svg>`,
    clock: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="13" height="13"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 3"/></svg>`,
    heart: `<svg viewBox="0 0 24 24" fill="currentColor" width="13" height="13"><path d="M12 21s-7.5-4.9-10-9.2C.4 8.4 2.4 4.5 6 4.5c2.2 0 3.6 1.2 6 3.7 2.4-2.5 3.8-3.7 6-3.7 3.6 0 5.6 3.9 4 7.3C19.5 16.1 12 21 12 21z"/></svg>`,
    shuffle: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="16" height="16"><path d="M16 3h5v5M4 20L21 3M21 16v5h-5M15 15l6 6M4 4l5 5"/></svg>`,
    plus: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" width="34" height="34"><path d="M12 5v14M5 12h14"/></svg>`,
  };

  // mosaïque INTELLIGENTE : dédoublonne, s'adapte à 1/2/3/4 pochettes — jamais de trous
  // (les <img.mcov> en erreur sont remplacées par un dégradé via _bindCovers)
  M._mosaicN = function (covers, seed) {
    const cs = [...new Set((covers || []).filter(Boolean))].slice(0, 4);
    if (!cs.length) return M._gph(seed);
    if (cs.length === 1) return M._cov(cs[0], seed);
    const n = cs.length;
    return `<div class="mixcard-mosaic mixcard-mosaic-${n}">${cs.map((cid, i) => M._cov(cid, String(seed) + i)).join("")}</div>`;
  };
  // idem avec des URLS externes (palmarès Deezer)
  M._mosaicUrls = function (urls, seed) {
    const cs = [...new Set((urls || []).filter(Boolean))].slice(0, 4);
    if (!cs.length) return M._gph(seed);
    const img = (u, i) => `<img class="mcov" loading="lazy" data-seed="${esc(String(seed) + i)}" src="${esc(u)}" alt="">`;
    if (cs.length === 1) return img(cs[0], 0);
    return `<div class="mixcard-mosaic mixcard-mosaic-${cs.length}">${cs.map(img).join("")}</div>`;
  };

  // Collections : mixes personnels immersifs, bacs vinyles pour les autres listes.
  M._collectionArt = function (covers, seed, urls) {
    const cover = (covers || []).find(Boolean);
    return urls && cover ? `<img class="mcov" loading="lazy" decoding="async" data-seed="${esc(seed)}" src="${esc(cover)}" alt="">` : M._cov(cover, seed);
  };
  // Un décor commun à l’accueil et aux collections ; les actions restent hors du bac.
  M._recordBinArt = function (art, backArts, label) {
    const rearArts = [...(backArts || []),art,art].slice(0,2);
    return `<span class="music-record-bin-back"></span><span class="music-record-bin-side music-record-bin-side--left"></span><span class="music-record-bin-side music-record-bin-side--right"></span><span class="music-record-sleeves">${rearArts.map((rear,i) => `<span class="music-record-sleeve music-record-sleeve--${i + 1}">${rear}</span>`).join("")}</span><span class="music-vinyl-record"><span class="music-vinyl-rotor"><span class="music-vinyl-label">${art}</span></span></span><span class="music-collection-sleeve">${art}</span><span class="music-record-bin-front"><span class="music-record-bin-handle"></span><span class="music-record-bin-label">${esc(label)}</span><span class="music-record-bin-rivet"></span><span class="music-record-bin-rivet music-record-bin-rivet--right"></span></span>`;
  };
  M._collectionCard = function (data) {
    const style = data.style === "immersive" ? "immersive" : "vinyl";
    const attrs = Object.entries(data.attrs || {}).map(([key,value]) => `data-${key}="${esc(value)}"`).join(" ");
    const play = data.playable === false ? "" : `<button type="button" class="home-card-play music-collection-play" aria-label="Lire ${esc(data.title)}">${_PLAY_SVG}</button>`;
    return `<article class="home-card music-collection music-collection--${style} ${data.cls || ""}" ${attrs} style="--h:${M._hueOf(data.title)}" title="${esc(data.tooltip || data.title)}">
      ${style === "vinyl" ? '<div class="music-collection-media">' : ""}
      <div class="music-collection-art" aria-hidden="true">
        ${style === "vinyl" ? M._recordBinArt(data.art,data.backArts,data.kicker) : `<div class="music-collection-sleeve">${data.art}</div>`}
      </div>
      ${style === "vinyl" ? play + '</div>' : ""}
      <div class="music-collection-info"><span class="music-collection-kicker">${esc(data.kicker)}</span>
        <span class="music-collection-name">${esc(data.title)}</span>
        <span class="music-collection-sub">${esc(data.subtitle || "")}</span></div>
      <button type="button" class="music-collection-open" aria-label="${esc(data.openLabel || "Ouvrir la playlist " + data.title)}"><span class="cv-sr-only">${esc(data.title)}</span></button>
      ${style === "vinyl" ? "" : play}
    </article>`;
  };
  M._mixInfo = function (m) {
    let kicker = "MIX";
    let label = (m.title || "").replace(/^Mix\s+/i, "") || m.value || "Mix";
    if (m.kind === "daily") {
      kicker = "AUJOURD’HUI";
      label = "Mix du jour";
    } else if (m.kind === "fresh") { label = "Découverte"; }
    else if (m.kind === "weekly") { kicker = "CHAQUE LUNDI"; label = "Découvertes de la semaine"; }
    else if (m.kind === "newforyou") { kicker = "NOUVEAUTÉ"; label = "Nouveautés pour toi"; }
    else if (/^daily\d+$/.test(m.kind || "")) { kicker = "DAILY MIX"; label = m.title || m.value; }
    else if (m.kind === "genre") { kicker = "GENRE"; }
    else if (m.kind === "decade") { kicker = "DÉCENNIE"; label = m.title || ("Années " + m.value); }
    return { ...m, label, kicker };
  };
  M._mixCard = function (m, style) {
    m = M._mixInfo(m);
    style = typeof style === "string" ? style : (/^daily\d+$/.test(m.kind || "") || ["genre","decade"].includes(m.kind) ? "vinyl" : "immersive");
    const covers = (m.covers && m.covers.length ? m.covers : (m.cover_id ? [m.cover_id] : []));
    return M._collectionCard({cls:"home-mix",style,title:m.label,kicker:m.kicker,subtitle:m.subtitle,art:M._collectionArt(covers,m.label),backArts:covers.slice(1,3).map(cover => M._collectionArt([cover],m.label)),
      attrs:{kind:m.kind,value:m.value || "",title:m.title || m.label,subtitle:m.subtitle || "",style,cover:covers[0] || ""}});
  };
  M._mixFromCard = function (el) {
    const lists = ["mixes","daily_mixes","genre_mixes","decade_mixes"].flatMap(key => M._home?.[key] || []);
    const found = lists.find(m => m.kind === el.dataset.kind && String(m.value || "") === el.dataset.value);
    return {...(found || {kind:el.dataset.kind,value:el.dataset.value,title:el.dataset.title,subtitle:el.dataset.subtitle,covers:[el.dataset.cover].filter(Boolean)}),style:el.dataset.style};
  };
  M._playMix = async function (mix, button) {
    if (button?.disabled) return;
    if (button) { button.disabled = true; button.setAttribute("aria-busy","true"); }
    try {
      const tracks = await API.musicMix(mix.kind, mix.value);
      if (Array.isArray(tracks) && tracks.length) M.play(tracks,0);
      else M._toast("Ce mix ne contient pas encore de titres.");
    } catch (_) { M._toast("Impossible de charger ce mix. Réessaie dans un instant."); }
    finally { if (button) { button.disabled = false; button.removeAttribute("aria-busy"); } }
  };
  M._collectionBack = function () {
    if (window.navBack && window._navStack?.length) window.navBack();
    else M._show("home",true);
  };
  M._autoLoading = function (c, label) {
    if(window.CvLiveDom?.active)return;
    M._dropRecordShelves?.(c);
    const view = $("view-music"); if (view) view.scrollTop = 0;
    if(!window.CvLiveDom?.active)c.innerHTML = `<div class="music-auto-loading" aria-busy="true"><button type="button" class="cv-btn cv-btn--ghost cv-btn--sm music-collection-back">← Retour</button><p class="music-hint" role="status">Chargement de ${esc(label)}…</p>${M._skelRow(4)}</div>`;
    c.querySelector(".music-collection-back").addEventListener("click",M._collectionBack);
  };
  M._autoError = function (c, retry) {
    c.innerHTML = `<div class="pl-page music-auto-error"><button type="button" class="cv-btn cv-btn--ghost cv-btn--sm music-collection-back">← Retour</button><p class="music-hint" role="alert">Impossible de charger cette liste. Réessaie dans un instant.</p><button type="button" class="cv-btn cv-btn--secondary music-auto-retry">Réessayer</button></div>`;
    c.querySelector(".music-collection-back").addEventListener("click",M._collectionBack);
    c.querySelector(".music-auto-retry").addEventListener("click",retry);
  };
  M._openMix = async function (mix) {
    mix = M._mixInfo(mix);
    M._navInto(() => M._openMix(mix));
    const c = $("music-content"), page = M._curThunk;
    M._autoLoading(c,mix.label);
    try {
      const tracks = await API.musicMix(mix.kind,mix.value);
      if (page !== M._curThunk) return;
      if (!Array.isArray(tracks)) throw new Error("Invalid mix");
      M._renderAutoPlaylist(c,{title:mix.label,kicker:mix.kicker,subtitle:mix.subtitle,style:mix.style || (/^daily\d+$/.test(mix.kind || "") || ["genre","decade"].includes(mix.kind) ? "vinyl" : "immersive")},tracks);
    } catch (_) { if (page === M._curThunk) M._autoError(c,() => { window._navApplying = true; try { M._openMix(mix); } finally { window._navApplying = false; } }); }
  };
  M._playlistHero = function (meta, art) {
    return `<header class="pl-hero2 music-auto-hero">
      <div class="music-auto-ambient music-auto-ambient--placeholder" aria-hidden="true">${art}</div>
      <button type="button" class="cv-btn cv-btn--ghost cv-btn--sm music-collection-back">← Retour</button>
      <div class="pl-hero2-info"><span class="pl-hero2-kicker">${esc(meta.kicker || "PLAYLIST")}</span><h1 class="pl-hero2-name" tabindex="-1">${esc(meta.title)}</h1>${meta.subtitle ? `<p class="music-auto-description">${esc(meta.subtitle)}</p>` : ""}<div class="pl-hero2-meta">${meta.details || ""}</div></div>
      <div class="music-auto-art" aria-hidden="true"><div class="music-collection-art"><div class="music-collection-sleeve">${art}</div></div></div>
    </header>`;
  };
  M._playlistProfiles = new Map();
  M._wirePlaylistHero = async function (c, track) {
    const ambient = c.querySelector(".music-auto-ambient");
    if (!ambient || !track) return;
    const name = window.MusicInsights?.names(track)?.[0] || track.primary_artist || track.artist;
    if (!name || name === "Inconnu") return;
    ambient.dataset.artist = name;
    const meta = c.querySelector(".pl-hero2-meta");
    if (meta && !c.querySelector(".music-auto-featured")) {
      const featured = document.createElement("div"); featured.className = "music-auto-featured";
      featured.innerHTML = `<span class="music-auto-featured-label">Avec</span>${_artists({artist:name,artist_names:[name]})}`;
      meta.before(featured);
    }
    let quality = 0;
    const show = async (url, rank) => {
      if (!url || !ambient.isConnected) return false;
      const photo = await new Promise(done => {
        const img = new Image(); img.decoding = "async"; img.alt = "";
        img.onload = () => done(img); img.onerror = () => done(null); img.src = url;
      });
      if (!ambient.isConnected || !photo || !photo.naturalWidth || !photo.naturalHeight) return false;
      if (quality > rank) return true;
      quality = rank;
      const backdrop = photo.cloneNode(); backdrop.className = "music-auto-artist-backdrop";
      photo.className = "music-auto-artist-photo";
      ambient.replaceChildren(backdrop,photo);
      ambient.classList.remove("music-auto-ambient--placeholder");
      ambient.classList.add("music-auto-ambient--artist");
      ambient.dataset.framing = photo.naturalWidth / photo.naturalHeight >= 1.65 ? "panorama" : "portrait";
      return true;
    };
    // Keep the real artist photo fully framed; the wide profile image is its fallback.
    const portrait = show(API.musicArtistImg(name),1);
    let profile = {};
    try {
      let hit = M._playlistProfiles.get(name);
      if (!hit || Date.now() - hit.at > 600000) {
        hit = {at:Date.now(),promise:API.musicArtistProfile(name)};
        M._playlistProfiles.set(name,hit);
        if (M._playlistProfiles.size > 80) M._playlistProfiles.delete(M._playlistProfiles.keys().next().value);
      }
      profile = (await hit.promise) || {};
    } catch (_) { M._playlistProfiles.delete(name); }
    if (!ambient.isConnected) return;
    if (await portrait) return;
    if (await show(profile.hero_image,2)) return;
    await show(profile.image,1);
  };
  M._wirePlaylistFilter = function (c, entries) {
    const fold = value => String(value || "").normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLocaleLowerCase("fr-FR");
    c.querySelector(".music-auto-search input")?.addEventListener("input",e => {
      const words = fold(e.target.value).trim().split(/\s+/).filter(Boolean); let count = 0;
      c.querySelectorAll(".music-auto-track").forEach(row => { const t = entries[+row.dataset.i]; row.hidden = !words.every(word => fold([t.title,t.artist,t.album].join(" ")).includes(word)); if (!row.hidden) count++; });
      const label = c.querySelector(".music-auto-count"), unit = entries.some(t => t.kind === "clip") ? "élément" : "titre"; label.hidden = !words.length; label.textContent = `${count} ${unit}${count > 1 ? "s" : ""} sur ${entries.length}`;
      const empty = c.querySelector(".music-auto-no-results"); if (empty) empty.hidden = count > 0;
    });
  };
  // Render the complete returned selection once, and use that same order for every play action.
  M._renderAutoPlaylist = function (c, meta, entries) {
    const chart = !!meta.chart, tracks = entries.filter(t => !chart || t.in_library);
    const total = tracks.reduce((sum,t) => sum + (+t.duration || 0),0);
    const duration = total >= 3600 ? `${Math.floor(total / 3600)} h ${String(Math.floor(total % 3600 / 60)).padStart(2,"0")}` : `${Math.floor(total / 60)} min`;
    const first = entries.find(t => _tcov(t) || t.cover_url);
    const art = chart ? M._chartArt({key:meta.key,name:meta.title}) : first ? (_tcov(first) ? M._cov(_tcov(first),meta.title) : M._collectionArt([first.cover_url],meta.title,true)) : M._gph(meta.title);
    const queueIcon = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M3 6h13M3 12h13M3 18h8M18 14v8M14 18h8"/></svg>`;
    const renderRows = (items,start = 0) => items.map((t,j) => {
      const i = start + j;
      const owned = !chart || !!t.in_library;
      const cov = _tcov(t) ? M._cov(_tcov(t),t.title) : t.cover_url ? M._collectionArt([t.cover_url],t.title,true) : M._gph(t.title);
      return `<div class="plrow mtrack music-auto-track${owned ? "" : " music-auto-track--external"}" data-i="${i}" data-id="${esc(t.id || "")}">
        <button type="button" class="plrow-idx music-auto-row-play" aria-label="${owned ? "Lire" : "Rechercher"} ${esc(t.title)}"><span class="plrow-no">${chart ? esc(t.rank || i + 1) : i + 1}</span><span class="plrow-playic">${_PLAY_SVG}</span></button>
        <div class="plrow-main"><div class="plrow-cov">${cov}</div><div class="plrow-txt"><span class="plrow-title">${_title(t)}${t.has_lrc ? '<span class="mtrack-lrc">paroles</span>' : ""}</span><span class="plrow-artist">${_artists(t)}</span></div></div>
        <span class="plrow-album">${_album(t)}</span><div class="plrow-tools">${owned ? `<button type="button" class="plrow-btn music-auto-row-queue" aria-label="Ajouter ${esc(t.title)} à la file" title="Ajouter à la file">${queueIcon}</button><button type="button" class="plrow-btn music-auto-row-add" aria-label="Ajouter ${esc(t.title)} à une playlist" title="Ajouter à une playlist">＋</button>` : '<span class="music-auto-external-label">À découvrir</span>'}</div><span class="plrow-dur">${+t.duration ? fmt(t.duration) : "—"}</span>
      </div>`;
    }).join("");
    c.innerHTML = `<section class="pl-page music-auto-page music-auto-page--cinema" style="--h:${M._hueOf(meta.title)}">
      ${M._playlistHero({...meta,details:`${meta.total || entries.length} titre${(meta.total || entries.length) > 1 ? "s" : ""}${chart ? `<i>·</i>${tracks.length} dans ta bibliothèque` : meta.total ? "<i>·</i>Historique d’écoute" : "<i>·</i>Sélection automatique"}${total && !meta.total ? `<i>·</i>${duration}` : ""}`},art)}
      <div class="music-auto-toolbar"><div class="music-auto-actions"><button type="button" class="cv-btn cv-btn--play music-auto-play" ${tracks.length ? "" : "disabled"}>${_PLAY_SVG}<span>Tout lire</span></button><button type="button" class="cv-btn cv-btn--secondary music-auto-shuffle" ${tracks.length ? "" : "disabled"}>${_ICO.shuffle}<span>Aléatoire</span></button><button type="button" class="cv-btn cv-btn--ghost music-auto-queue" ${tracks.length ? "" : "disabled"}>${queueIcon}<span>Ajouter à la file</span></button></div>
      <label class="cv-field music-auto-search"><span class="cv-sr-only">Rechercher dans cette playlist</span><input type="search" placeholder="Rechercher dans cette playlist" aria-label="Rechercher dans cette playlist" autocomplete="off"></label></div>
      <p class="music-auto-count" role="status" aria-live="polite">${entries.length} titre${entries.length > 1 ? "s" : ""}</p>
      ${entries.length ? `<div class="pl-listhead"><span>#</span><span>Titre / Artiste</span><span class="plrow-album">Album</span><span></span><span class="pl-listhead-dur">Durée</span></div><div class="pl-list">${renderRows(entries)}</div><p class="music-hint music-auto-no-results" hidden>Aucun titre ne correspond à ta recherche.</p>` : '<p class="music-hint">Cette sélection ne contient pas encore de titres. Reviens après avoir ajouté de la musique à ta bibliothèque.</p>'}
      ${meta.loadMore ? '<div class="music-auto-more"><button type="button" class="cv-btn cv-btn--secondary music-auto-load-more">Charger la suite</button></div>' : ""}
    </section>`;
    M._bindCovers(c); M._wirePlaylistHero(c,entries[0]); M._highlightRow();
    c.querySelector(".music-collection-back").addEventListener("click",M._collectionBack);
    c.querySelector(".music-auto-play").addEventListener("click",() => { if (tracks.length) M.play(tracks,0); });
    c.querySelector(".music-auto-shuffle").addEventListener("click",() => { if (!tracks.length) return; if (!M.shuffle) M._toggleShuffle(); M.play(tracks,Math.floor(Math.random() * tracks.length)); });
    c.querySelector(".music-auto-queue").addEventListener("click",() => M._ctxQueue(tracks));
    const bindRows = root => root.querySelectorAll(".music-auto-track").forEach(row => {
      if (row._autoBound) return; row._autoBound = true;
      const track = entries[+row.dataset.i];
      row.addEventListener("click",e => {
        if (e.target.closest("button:not(.music-auto-row-play)")) return;
        if (!chart || track.in_library) M.play(tracks,tracks.indexOf(track));
        else { const query = `${track.title || ""} ${track.artist || ""}`.trim(); M._sync(query); M._search(query); }
      });
      row.querySelector(".music-auto-row-queue")?.addEventListener("click",e => { e.stopPropagation(); M._ctxQueue([track]); });
      row.querySelector(".music-auto-row-add")?.addEventListener("click",e => { e.stopPropagation(); window.PlaylistPicker?.open(track.id,"music"); });
    });
    const fold = value => String(value || "").normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLocaleLowerCase("fr-FR");
    const applySearch = () => {
      const words = fold(c.querySelector(".music-auto-search input").value).trim().split(/\s+/).filter(Boolean); let count = 0;
      c.querySelectorAll(".music-auto-track").forEach(row => { const t = entries[+row.dataset.i]; row.hidden = !words.every(word => fold([t.title,t.artist,t.album].join(" ")).includes(word)); if (!row.hidden) count++; });
      const complete = meta.total || entries.length;
      c.querySelector(".music-auto-count").textContent = `${count} titre${count > 1 ? "s" : ""}${words.length ? " sur " + entries.length + (meta.loadMore ? " chargés" : "") : (complete > entries.length ? " chargés sur " + complete : "")}`;
      c.querySelector(".music-auto-count").hidden = !words.length && complete === entries.length;
      const empty = c.querySelector(".music-auto-no-results"); if (empty) empty.hidden = count > 0;
    };
    bindRows(c); applySearch();
    if (meta.total) { c.querySelector(".music-auto-play span").textContent = "Lire les titres chargés"; const input = c.querySelector(".music-auto-search input"); input.placeholder = "Rechercher parmi les titres chargés"; input.setAttribute("aria-label","Rechercher parmi les titres chargés"); }
    c.querySelector(".music-auto-search input").addEventListener("input",applySearch);
    if (meta.loadMore) {
      const more = c.querySelector(".music-auto-more"), button = more.querySelector("button"), page = M._curThunk;
      let busy = false, done = false;
      const load = async () => {
        if (busy || done || page !== M._curThunk) return;
        busy = true; button.disabled = true; button.textContent = "Chargement…";
        try {
          const batch = await meta.loadMore();
          if (page !== M._curThunk) return;
          const have = new Set(entries.map(t => t.id)), added = batch.tracks.filter(t => !have.has(t.id));
          const start = entries.length; entries.push(...added); tracks.push(...added);
          c.querySelector(".pl-list").insertAdjacentHTML("beforeend",renderRows(added,start));
          M._bindCovers(c); bindRows(c); M._highlightRow(); applySearch();
          done = !batch.has_more;
          if (done) { more.remove(); observer?.disconnect(); }
        } catch (_) { button.textContent = "Réessayer de charger la suite"; }
        finally { busy = false; if (!done) { button.disabled = false; if (button.textContent === "Chargement…") button.textContent = "Charger la suite"; } }
      };
      button.addEventListener("click",load);
      const observer = window.IntersectionObserver ? new IntersectionObserver(items => { if (items.some(item => item.isIntersecting) && !c.querySelector(".music-auto-search input").value.trim()) load(); },{rootMargin:"180px"}) : null;
      observer?.observe(more);
      M._collectionObserver = observer;
    }
    c.querySelector("h1").focus({preventScroll:true});
  };

  // carte TITRE (étagères accueil) — data-list pour jouer la bonne file
  M._homeTrackCard = (t, i, list, badge) => `
    <div class="home-card home-track" data-list="${list}" data-i="${i}" ${_key("Lire " + (t.title || "") + (t.artist ? ", " + t.artist : ""))}>
      <div class="home-card-cover">${M._cov(_tcov(t), (t.title || "") + (t.artist || ""))}
        ${badge ? `<span class="home-badge">${badge}</span>` : ""}
        ${_playBtn}
      </div>
      <div class="home-card-title">${_title(t)}</div>
      <div class="home-card-sub">${_artists(t)}</div>
    </div>`;

  // tuile « Créer une playlist » (même gabarit que les cartes mix)
  M._plNewCard = id => M._collectionCard({cls:"plhome-new",style:"immersive",title:"Créer une playlist",kicker:"TA COLLECTION",subtitle:"Rassemble tes titres préférés",art:`<span class="music-collection-plus">${_ICO.plus}</span>`,openLabel:"Créer une playlist",playable:false}).replace('<article ',`<article id="${id}" `);

  // Personal playlists use the immersive style, including the library tab.
  M._plHomeCard = function (p) {
    const covers = (p.covers && p.covers.length ? p.covers : (p.cover_id ? [p.cover_id] : []));
    const n = p.count || 0;
    return M._collectionCard({cls:"plhome",style:"immersive",title:p.name || "Playlist",kicker:"PLAYLIST",subtitle:n ? `${n} titre${n > 1 ? "s" : ""} · par toi` : "Ajoute tes premiers titres",art:M._collectionArt(covers,p.name),attrs:{id:p.id},playable:n > 0});
  };

  /* BANDEAU d'accueil UNIQUE (§6.20, WSEC-13) : carte « Mix du jour » (verre peint,
     2fr : kicker or, salutation display, 2 pastilles de chiffres, [Lecture] blanc +
     [Aléatoire], éventail de 3 pochettes). */
  M._heroHtml = function (h) {
    const mix = (h.mixes || [])[0] || {};
    const covers = (mix.covers || []).slice(0, 3);
    const st = h.stats || {};
    const greet = (h.greeting || "Bonjour") + (h.name ? ", " + h.name : "");
    const date = new Date().toLocaleDateString("fr-FR", { weekday: "long", day: "numeric", month: "long" });
    const chips = [];
    if (st.plays) chips.push(`<span class="mhero-chip cv-tnum">${_ICO.play} ${st.plays} écoute${st.plays > 1 ? "s" : ""} cette semaine</span>`);
    if (st.minutes >= 5) {
      const hrs = Math.floor(st.minutes / 60), mn = st.minutes % 60;
      chips.push(`<span class="mhero-chip cv-tnum">${_ICO.clock} ${hrs ? hrs + " h " + String(mn).padStart(2, "0") : mn + " min"} d'écoute</span>`);
    }
    if (!chips.length && st.top_artist) chips.push(`<span class="mhero-chip">${_ICO.heart} ${esc(st.top_artist)}</span>`);
    const bg = covers[0] ? ` style="background-image:url('${API.musicCoverUrl(covers[0])}')"` : "";
    return `
      <div class="mhome-banner">
        <section class="mhero" aria-labelledby="mhero-t">
          <div class="mhero-bg"${bg} aria-hidden="true"></div>
          <div class="mhero-inner">
            <div class="mhero-left">
              <span class="mhero-kicker">Mix du jour · ${esc(date)}</span>
              <h1 class="mhero-title" id="mhero-t">${esc(greet)}</h1>
              <p class="mhero-sub">Ta sélection d'après tes écoutes, renouvelée chaque jour.</p>
              ${chips.length ? `<div class="mhero-chips">${chips.slice(0, 2).join("")}</div>` : ""}
              <div class="mhero-actions">
                <button type="button" class="cv-btn cv-btn--play mhero-play" id="mhero-play">${_PLAY_SVG}<span>Lecture</span></button>
                <button type="button" class="cv-btn cv-btn--secondary mhero-shuffle" id="mhero-shuffle">${_ICO.shuffle}<span>Aléatoire</span></button>
              </div>
            </div>
            ${covers.length ? `<div class="mhero-art" aria-hidden="true">${covers.map((cid, i) =>
              `<div class="mhero-cov mhero-cov-${i}">${M._cov(cid, "hero" + i)}</div>`).join("")}</div>` : ""}
          </div>
        </section>
      </div>`;
  };

  M._renderHome = function (c) {
    M._dropRecordShelves?.(c);
    if(!window.CvLiveDom?.active)c.innerHTML = M._skelHome();
    const tok = M._homeTok = (M._homeTok || 0) + 1;
    API.musicHome().then(h => {
      // Réponse arrivée après un changement d'onglet (Albums…) : on ne l'écrase pas
      // (ou après l'ouverture d'une sous-page : le squelette n'est plus là)
      if (tok !== M._homeTok || M.tab !== "home" || !c.querySelector(".mhome-banner--skel")) return;
      h = h || {}; M._home = h;
      // Bandeau du mix du jour — WSEC-13
      let html = M._heroHtml(h);
      const pill = () => {};   // (ancienne barre de pilules d'ancrage : retirée)

      // Accès rapide : tuiles (récemment écouté + playlists), lecture au survol ET au focus
      const quick = [];
      (h.recent || []).slice(0, 6).forEach((t, i) => quick.push({ type: "track", i, title: t.title, sub: t.artist, cover: _tcov(t) }));
      (h.playlists || []).slice(0, 2).forEach(p => quick.push({ type: "pl", id: p.id, title: p.name, sub: "Playlist", cover: p.cover_id }));
      let quickHtml = "";
      if (quick.length) {
        quickHtml = `<section class="home-quick-wrap" aria-label="Accès rapide"><div class="home-quick" role="list">${quick.slice(0, 8).map((q, k) => `
          <div class="home-qtile" role="listitem" data-qk="${k}" data-type="${q.type}" data-i="${q.i ?? ""}" data-id="${q.id ?? ""}" ${_key((q.type === "pl" ? "Ouvrir la playlist " : "Lire ") + q.title)}>
            <div class="home-qcover">${M._cov(q.cover, q.title)}</div>
            <div class="home-qmeta"><span class="home-qname">${esc(q.title)}</span>${q.sub ? `<span class="home-qsub">${esc(q.sub)}</span>` : ""}</div>
            <span class="home-qplay" aria-hidden="true">${_PLAY_SVG}</span>
          </div>`).join("")}</div></section>`;
      }

      let body = "";
      // Mixes perso (cartes v2 — kicker/nom gérés par _mixCard selon le type)
      if ((h.mixes || []).length) {
        pill("sec-mixes", "Mixes");
        body += M._homeShelf("Tes mix", (h.mixes || []).map(m => M._mixCard(m,"immersive")).join(""),
          { id: "sec-mixes", sub: "D'après tes écoutes · renouvelés chaque jour", all:"collection:mixes" });
      }
      // Daily Mix 1-5 (façon Spotify — un mix par genre préféré, stable 24h)
      if ((h.daily_mixes || []).length) {
        pill("sec-daily", "Daily Mix");
        body += M._homeShelf("Tes Daily Mix", (h.daily_mixes || []).map(m => M._mixCard(m,"vinyl")).join(""),
          { id: "sec-daily", sub: "Un mix par genre · nouveau chaque jour", all:"collection:daily_mixes", records:true });
      }
      // Mix par genre
      if ((h.genre_mixes || []).length) {
        pill("sec-genres", "Genres");
        body += M._homeShelf("Mix par genre", (h.genre_mixes || []).map(m => M._mixCard(m,"vinyl")).join(""),
          { id: "sec-genres", sub: "Tes styles préférés en continu", all:"collection:genre_mixes", records:true });
      }
      // Mix par décennie
      if ((h.decade_mixes || []).length) {
        pill("sec-decades", "Décennies");
        body += M._homeShelf("Voyage dans le temps", (h.decade_mixes || []).map(m => M._mixCard(m,"vinyl")).join(""),
          { id: "sec-decades", sub: "Le meilleur de chaque décennie", all:"collection:decade_mixes", records:true });
      }
      // TOP 50 + PALMARÈS (asynchrones)
      pill("sec-top50", "Top 50");
      body += `<section class="home-shelf" id="home-top50-slot"></section>`;
      pill("sec-charts", "Palmarès");
      body += `<section class="home-shelf" id="home-charts-slot"></section>`;
      // En boucle (les + écoutés du mois)
      if ((h.most_played || []).length) {
        pill("sec-most", "En boucle");
        body += M._homeShelf("En boucle en ce moment", (h.most_played || []).map((t, i) =>
          M._homeTrackCard(t, i, "most", t.plays ? `${t.plays} ${_ICO.play}` : "")).join(""),
          { id: "sec-most", sub: "Tes titres les plus écoutés des 30 derniers jours" });
      }
      // Récemment écouté : seulement au-delà des 6 déjà en accès rapide (plus de doublon)
      if ((h.recent || []).length > 6) body += M._homeShelf("Récemment écouté",
        (h.recent || []).slice(6,15).map((t, i) => M._homeTrackCard(t, i + 6, "recent")).join(""),{id:"sec-recent",all:"recent",sub:"Retrouve tes dernières écoutes"});
      // Coups de cœur (score d'apprentissage)
      if ((h.favorites || []).length) body += M._homeShelf("Tes coups de cœur",
        (h.favorites || []).map((t, i) => M._homeTrackCard(t, i, "fav")).join(""),
        { sub: "Les titres que tu aimes et écoutes en entier" });
      // À redécouvrir (aimés autrefois, oubliés depuis)
      if ((h.forgotten || []).length) body += M._homeShelf("À redécouvrir",
        (h.forgotten || []).map((t, i) => M._homeTrackCard(t, i, "old")).join(""),
        { sub: "Tu les adorais… ça fait longtemps" });
      // Playlists (mosaïques + tuile « créer »)
      if (h.logged_in) {
        pill("sec-playlists", "Playlists");
        const plCards = (h.playlists || []).map(M._plHomeCard).join("") + M._plNewCard("plhome-new");
        body += M._homeShelf("Tes playlists", plCards, { id: "sec-playlists", all: "playlists" });
      }
      // Artistes
      if ((h.top_artists || []).length) {
        pill("sec-artists", "Artistes");
        body += M._homeShelf("Tes artistes", (h.top_artists || []).map(a => `
          <div class="home-artist" data-name="${esc(a.name)}" ${_entityAttrs(a,"artist")} ${_key("Voir l'artiste " + a.name)}>
            <div class="home-artist-circle">${M._artistImg(a.name, a.cover_id)}</div>
            <div class="home-card-title">${esc(a.name)}</div>
            <div class="home-card-sub">Artiste</div>
          </div>`).join(""), { id: "sec-artists", all: "artists" });
      }
      // Albums
      if ((h.recently_added || []).length) {
        pill("sec-albums", "Albums");
        body += M._homeShelf("Ajoutés récemment", (h.recently_added || []).map(M._homeAlbumCard).join(""),
          { id: "sec-albums", all: "albums" });
      }
      if ((h.discover || []).length) body += M._homeShelf("À découvrir",
        (h.discover || []).map(M._homeAlbumCard).join(""), { sub: "Tirés de ta bibliothèque" });

      html += quickHtml + body;
      c.innerHTML = html || `<div class="music-hint">Bibliothèque vide ou scan en cours…</div>`;
      M._bindHome(c, h);
      // Ce qu'on a demandé de ne plus recommander, avec « Rétablir ».
      c.insertAdjacentHTML("beforeend", `<details class="music-excl" style="margin:28px 0 8px"><summary style="cursor:pointer;font-weight:600">Ce qu'on ne te proposera plus</summary><div id="music-excl-body" class="home-shelf-sub" style="margin-top:10px">Chargement…</div></details>`);
      const excl = c.querySelector(".music-excl"); excl.addEventListener("toggle", () => { if (excl.open) M._renderExclusions(); });
      M._loadTop50(c);
      M._loadCharts(c);
    });
  };

  // ── Classements datés : les rangs et variations proviennent de la même source. ──
  M._chartCaption = data => {
    const date=value=>{try{return new Intl.DateTimeFormat('fr-FR',{day:'numeric',month:'short',year:'numeric',timeZone:'UTC'}).format(new Date(value+'T12:00:00Z'));}catch(_){return value;}};
    if(!data.source_date)return 'Actualisation en cours · ancien relevé conservé';
    return `${data.source||'Palmarès'} · ${date(data.source_date)}${data.week?' · semaine du '+date(data.week):''}${data.stale?' · dernière version disponible':''}`;
  };
  M._trendIcon = tr => tr === "up" ? "▲" : tr === "down" ? "▼" : tr === "new" ? "N"
    : tr === "re-entry" ? "↺" : "–";

  M._chartCard = function (e, i) {
    const lib = !!e.in_library;
    const cover = e.cover_id ? M._cov(e.cover_id, e.title + e.artist)
      : (e.cover_url ? `<img class="mcov" loading="lazy" data-seed="${esc(e.title + e.artist)}" src="${esc(e.cover_url)}" alt="">`
        : M._gph(e.title + e.artist));
    const trend = e.trend ? `<span class="chart-trend chart-tr-${esc(e.trend)}">${M._trendIcon(e.trend)}</span>` : "";
    return `
      <div class="home-card home-chart${lib ? "" : " home-chart-ext"}" data-i="${i}" data-id="${esc(e.id || "")}" data-lib="${lib ? 1 : 0}" data-q="${esc((e.title + " " + e.artist).trim())}" ${_key((lib ? "Lire " : "Rechercher ") + e.title + (e.artist ? ", " + e.artist : "") + ", numéro " + e.rank)}>
        <div class="home-card-cover">${cover}
          <span class="chart-rank">${e.rank}</span>${trend}
          ${lib ? _playBtn
        : `<span class="chart-ext" title="Rechercher"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4"><circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3"/></svg></span>`}
        </div>
        <div class="home-card-title">${_title(e)}</div>
        <div class="home-card-sub">${_artists(e)}</div>
      </div>`;
  };

  M._loadTop50 = function (c) {
    const slot = c.querySelector("#home-top50-slot,#sec-top50");
    if (!slot) return;
    const existing=slot.id==='sec-top50';
    slot.id = "sec-top50";
    if(!existing)slot.innerHTML = `<div class="skel-line skel-title"></div>` + M._skelRow(7);
    API.musicTop50().then(d => {
      if(!slot.isConnected)return;
      const es = (d && d.entries) || [];
      if (!es.length) { if(!existing)slot.remove(); return; }
      const revision=JSON.stringify([d.fingerprint,d.source_date,d.week,d.stale,es]);if(slot._cvChartRevision===revision)return;
      const finish=existing?window.CvLiveDom?.capture(c):null;
      M._top50 = es;
      slot.outerHTML = M._homeShelf("Top 50 · Tendances", es.map((e, i) => M._chartCard(e, i)).join(""),
        { id: "sec-top50", sub: M._chartCaption(d), cls: "home-chart-row" });
      const sh = c.querySelector("#sec-top50"); if (!sh) return;
      sh._cvChartRevision=revision;
      M._bindShelfArrows(c);
      M._bindCovers(sh);
      sh.querySelectorAll(".home-chart").forEach(el => el.addEventListener("click", () => {
        if (el.dataset.lib === "1") {
          const owned = es.filter(x => x.in_library).map(x => ({
            id: x.id, title: x.title, artist: x.artist, cover_id: x.cover_id, has_cover: !!x.cover_id }));
          const idx = Math.max(0, owned.findIndex(x => x.id === el.dataset.id));
          if (owned.length) M.play(owned, idx);
        } else {
          M._sync(el.dataset.q);
          M._search(el.dataset.q);
        }
      }));
      finish?.();
    }).catch(() => {if(!existing)slot.remove();});
  };

  // ── PALMARÈS : cartes Monde/pays/genres → chacune ouvre une playlist de ~50 titres ──
  // Original vector artwork identifies each country/genre without reusing artists' covers.
  M._chartArt = function (ch) {
    const key = String(ch.key || "monde").toLowerCase();
    const designs = {
      monde:["MONDE",195],france:["FR",245],usa:["US",15],canada:["CA",355],uk:["UK",265],
      bresil:["BR",150],allemagne:["DE",35],italie:["IT",145],espagne:["ES",30],
      mexique:["MX",165],paysbas:["NL",20],japon:["JP",345],australie:["AU",220],
      pop:["POP",325],hiphop:["RAP",25],dance:["DANCE",205],rock:["ROCK",5],rnb:["R&B",285]
    };
    const [code,hue] = designs[key] || [String(ch.name || key).replace(/^Top\s+/i,"").slice(0,4).toUpperCase(),M._hueOf(key)];
    const genre = ["pop","hiphop","dance","rock","rnb"].includes(key);
    const rect = (x,y,w,h,color) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" class="chart-ink-${color}"/>`;
    const tri = (a,b,c) => rect(0,0,40,120,a)+rect(40,0,40,120,b)+rect(80,0,40,120,c);
    const horizontal = (a,b,c) => rect(0,0,120,40,a)+rect(0,40,120,40,b)+rect(0,80,120,40,c);
    const star = (cx,cy,r) => { const p=Array.from({length:10},(_,i) => { const a=i*Math.PI/5-Math.PI/2, rr=i%2?r*.42:r;return `${cx+Math.cos(a)*rr},${cy+Math.sin(a)*rr}`; }); return `<polygon points="${p.join(" ")}" class="chart-ink-white"/>`; };
    const union = rect(0,0,120,120,"blue")+`<path d="M0 0l120 120M120 0L0 120" class="chart-stroke-white" stroke-width="22"/><path d="M0 0l120 120M120 0L0 120" class="chart-stroke-red" stroke-width="9"/>`+rect(0,45,120,30,"white")+rect(45,0,30,120,"white")+rect(0,51,120,18,"red")+rect(51,0,18,120,"red");
    let flag = "";
    if (key === "france") flag = tri("blue","white","red");
    else if (key === "italie" || key === "mexique") flag = tri("green","white","red")+(key === "mexique" ? '<circle cx="60" cy="62" r="10" class="chart-ink-gold"/>' : "");
    else if (key === "allemagne") flag = horizontal("black","red","gold");
    else if (key === "paysbas") flag = horizontal("red","white","blue");
    else if (key === "espagne") flag = rect(0,0,120,120,"red")+rect(0,30,120,60,"gold");
    else if (key === "japon") flag = rect(0,0,120,120,"white")+'<circle cx="60" cy="60" r="30" class="chart-ink-red"/>';
    else if (key === "uk") flag = union;
    else if (key === "usa") flag = rect(0,0,120,120,"white")+Array.from({length:7},(_,i)=>rect(0,i*18,120,9,"red")).join("")+rect(0,0,60,65,"blue")+[star(16,17,8),star(42,17,8),star(29,43,8)].join("");
    else if (key === "canada") flag = rect(0,0,120,120,"red")+rect(30,0,60,120,"white")+'<path d="M60 23l7 17 8-5-2 19 11-6-4 15 9 4-23 10 2 15H52l2-15-23-10 9-4-4-15 11 6-2-19 8 5z" class="chart-ink-red"/>';
    else if (key === "bresil") flag = rect(0,0,120,120,"green")+'<path d="M60 14l47 46-47 46L13 60z" class="chart-ink-gold"/><circle cx="60" cy="60" r="28" class="chart-ink-blue"/><path d="M34 51q27-2 53 22" class="chart-stroke-white" stroke-width="8"/>';
    else if (key === "australie") flag = rect(0,0,120,120,"blue")+'<path d="M0 0l52 52M52 0L0 52M0 26h52M26 0v52" class="chart-stroke-white" stroke-width="8"/>'+star(80,79,17)+star(87,26,8)+star(37,88,10);
    else if (genre) flag = `<g class="chart-stroke-white" fill="none" stroke-width="7" stroke-linecap="round">${Array.from({length:7},(_,i)=>{const height=24+((i*31+M._hueOf(key))%56);return `<path d="M${24+i*12} ${60-height/2}v${height}"/>`;}).join("")}</g>`;
    else flag = '<g class="chart-stroke-white" fill="none" stroke-width="3"><circle cx="60" cy="60" r="44"/><ellipse cx="60" cy="60" rx="20" ry="44"/><path d="M16 60h88M24 35h72M24 85h72"/></g>';
    return `<div class="music-chart-art${genre ? " music-chart-art--genre" : key === "monde" ? " music-chart-art--world" : ""}" style="--chart-hue:${hue}">
      <svg class="music-chart-orbits" viewBox="0 0 300 340" fill="none" aria-hidden="true"><circle cx="185" cy="155" r="135"/><circle cx="185" cy="155" r="107"/><ellipse cx="185" cy="155" rx="61" ry="135" transform="rotate(-24 185 155)"/><path d="M45 162h279M64 99l236-50M67 224l223 57"/></svg>
      <span class="music-chart-edition">CINÉVAULT · TOP 50</span><span class="music-chart-emblem"><svg viewBox="0 0 120 120" aria-hidden="true">${flag}</svg></span>
      <span class="music-chart-code">${esc(code)}</span><span class="music-chart-spark music-chart-spark--one"></span><span class="music-chart-spark music-chart-spark--two"></span>
    </div>`;
  };
  M._chartTile = ch => {
    const name = (ch.name || "").replace(/^Top\s+/i, "");
    const date=ch.source_date?new Intl.DateTimeFormat('fr-FR',{day:'numeric',month:'short',year:'numeric',timeZone:'UTC'}).format(new Date(ch.source_date+'T12:00:00Z')):'';
    return M._collectionCard({cls:"chart-tile",style:"immersive",title:name || "Monde",kicker:`${ch.count||50} TITRES · ${ch.stale?'ARCHIVE':'PALMARÈS'}`,subtitle:date?date+' · '+ch.source:M._chartCaption(ch),tooltip:M._chartCaption(ch),art:M._chartArt(ch),attrs:{key:ch.key},openLabel:"Ouvrir le palmarès " + name});
  };

  M._loadCharts = function (c) {
    const slot = c.querySelector("#home-charts-slot,#sec-charts");
    if (!slot) return;
    const existing=slot.id==='sec-charts';
    slot.id = "sec-charts";
    if(!existing)slot.innerHTML = `<div class="skel-line skel-title"></div>` + M._skelRow(7);
    API.musicCharts().then(d => {
      if(!slot.isConnected)return;
      const charts = (d && d.charts) || [];
      if (!charts.length) { if(!existing)slot.remove(); return; }
      const revision=JSON.stringify(charts);if(slot._cvChartRevision===revision)return;
      const finish=existing?window.CvLiveDom?.capture(c):null;
      M._charts = charts;
      slot.outerHTML = M._homeShelf("Palmarès du monde", charts.map(M._chartTile).join(""),
        { id: "sec-charts", sub: "Pays & genres · jusqu’à 50 titres · source et date sur chaque palmarès", all:"collection:charts" });
      const sh = c.querySelector("#sec-charts"); if (!sh) return;
      sh._cvChartRevision=revision;
      M._bindShelfArrows(c);
      M._bindCovers(sh);
      sh.querySelectorAll(".chart-tile").forEach(el => {
        const key = el.dataset.key;
        el.addEventListener("click", e => {
          if (e.target.closest(".home-card-play")) M._playChart(key);
          else M._openChart(key);
        });
      });
      finish?.();
    }).catch(() => {if(!existing)slot.remove();});
  };
  M._chartRefreshTimer ||= setInterval(()=>{const c=$("music-content");if(document.hidden||M.tab!=='home'||!c?.querySelector('#sec-top50,#sec-charts'))return;M._loadTop50(c);M._loadCharts(c);},60000);

  // joue directement un palmarès (sans ouvrir la page) — file continue des titres possédés
  M._playChart = function (key) {
    API.musicChart(key).then(d => {
      const owned = ((d && d.entries) || []).filter(x => x.in_library);
      if (owned.length) M.play(owned, 0);
      else M._toast && M._toast("Aucun titre de ce palmarès dans ta bibliothèque");
    }).catch(() => M._toast("Impossible de charger ce palmarès. Réessaie dans un instant."));
  };

  // PAGE PALMARÈS : liste des ~50 titres (playlist auto) + bouton Tout lire (façon Spotify)
  M._openChart = async function (key) {
    M._navInto(() => M._openChart(key));
    const c = $("music-content"), page = M._curThunk;
    M._autoLoading(c,"ce palmarès");
    try {
      const data = await API.musicChart(key);
      if (page !== M._curThunk) return;
      if (!data || !Array.isArray(data.entries)) throw new Error("Invalid chart");
      M._renderAutoPlaylist(c,{title:data.name || "Palmarès",subtitle:M._chartCaption(data),kicker:"PALMARÈS",style:"immersive",chart:true,key},data.entries);
      if(/^https:\/\/(?:kworb\.net|rss\.marketingtools\.apple\.com|itunes\.apple\.com)\//.test(data.source_url||'')){const link=document.createElement('a');link.href=data.source_url;link.target='_blank';link.rel='noopener noreferrer';link.className='mlc-edition-source';link.textContent='Voir la source du classement ↗';c.querySelector('.music-auto-description')?.after(link);}
    } catch (_) { if (page === M._curThunk) M._autoError(c,() => { window._navApplying = true; try { M._openChart(key); } finally { window._navApplying = false; } }); }
  };

  M._homeShelf = (title, inner, opts) => {
    opts = opts || {};
    if (typeof opts === "string") opts = { cls: opts };   // rétro-compat (ancien 3e arg = classe)
    return `
    <section class="home-shelf${opts.records ? " home-shelf--records" : ""}"${opts.id ? ` id="${opts.id}"` : ""}>
      <div class="home-shelf-head">
        <div class="home-shelf-titles"><h2 class="home-shelf-title">${esc(title)}</h2>
          ${opts.sub ? `<span class="home-shelf-sub">${esc(opts.sub)}</span>` : ""}</div>
        <div class="home-shelf-tools">
          ${opts.all ? `<button class="home-shelf-all" data-go="${esc(opts.all)}">Tout afficher</button>` : ""}
          <button type="button" class="hs-arrow" data-dir="-1" title="Précédent" aria-label="Défiler vers la gauche : ${esc(title)}" tabindex="-1"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" width="16" height="16" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg></button>
          <button type="button" class="hs-arrow" data-dir="1" title="Suivant" aria-label="Défiler vers la droite : ${esc(title)}" tabindex="-1"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" width="16" height="16" aria-hidden="true"><path d="M9 5l7 7-7 7"/></svg></button>
        </div>
      </div>
      ${opts.records ? '<div class="music-record-shelf">' : ""}<div class="mh-row ${opts.cls || ""}">${inner}</div>${opts.records ? '</div>' : ""}
    </section>`;
  };

  M._recordShelves = new Map();
  M._dropRecordShelves = function (scope) {
    if(scope&&window.CvLiveDom?.active)return;
    M._recordShelves.forEach((dispose,row) => { if (!row.isConnected || scope?.contains(row)) { dispose(); M._recordShelves.delete(row); } });
  };
  // Flèches et bornes : écouteurs uniquement pendant la vie du rayon, aucun raf au repos.
  M._bindShelfArrows = function (c) {
    M._dropRecordShelves();
    c.querySelectorAll(".home-shelf").forEach(sh => {
      const row = sh.querySelector(".mh-row");
      if (row && sh.classList.contains("home-shelf--records") && !M._recordShelves.has(row)) {
        const buttons = [...sh.querySelectorAll(".hs-arrow")];
        let frame = 0;
        const update = () => {
          frame = 0;
          const max = Math.max(0,row.scrollWidth - row.clientWidth), atStart = row.scrollLeft <= 1, atEnd = row.scrollLeft >= max - 1;
          sh.dataset.recordScroll = max <= 1 ? "none" : atStart ? "start" : atEnd ? "end" : "middle";
          buttons.forEach(button => { button.hidden = max <= 1; button.disabled = +button.dataset.dir < 0 ? atStart : atEnd; });
        };
        const ask = () => { if (!frame) frame = requestAnimationFrame(update); };
        row.addEventListener("scroll",ask,{passive:true});
        const observer = window.ResizeObserver ? new ResizeObserver(ask) : null; observer?.observe(row);
        M._recordShelves.set(row,() => { row.removeEventListener("scroll",ask); if (frame) cancelAnimationFrame(frame); observer?.disconnect(); });
        update();
      }
      sh.querySelectorAll(".hs-arrow").forEach(b => {
        if (b._bound) return; b._bound = true;
        b.addEventListener("click", () => {
          const reduce = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches || document.documentElement.classList.contains("cv-reduce-motion") || document.body.classList.contains("no-animations");
          if (row) row.scrollBy({ left: (+b.dataset.dir) * Math.max(300, row.clientWidth - 160), behavior: reduce ? "auto" : "smooth" });
        });
      });
      sh.querySelectorAll(".home-shelf-all").forEach(b => {
        if (b._bound) return; b._bound = true;
        b.addEventListener("click", () => {
          const go = b.dataset.go;
          if (go === "recent") M._openRecent();
          else if (go.startsWith("collection:")) M._openCollections(go.slice(11));
          else M._show(go,true);
        });
      });
    });
  };

  M._openCollections = async function (group) {
    const titles = {mixes:"Tes mix",daily_mixes:"Tes Daily Mix",genre_mixes:"Mix par genre",decade_mixes:"Voyage dans le temps",charts:"Palmarès du monde"};
    if (!titles[group]) return;
    M._navInto(() => M._openCollections(group));
    const c = $("music-content"), page = M._curThunk;
    M._autoLoading(c,titles[group]);
    try {
      const lists = group === "charts" ? (M._charts || (await API.musicCharts()).charts || []) : (M._home?.[group] || []);
      if (page !== M._curThunk) return;
      c.innerHTML = `<section class="pl-page music-collection-gallery"><button type="button" class="cv-btn cv-btn--ghost cv-btn--sm music-collection-back">← Retour</button><h1 class="music-h2" tabindex="-1">${esc(titles[group])}</h1><p class="home-shelf-sub">${lists.length} sélection${lists.length > 1 ? "s" : ""} · ouvre une carte pour voir ses titres</p><div class="plgrid"></div><div class="music-auto-more"><button type="button" class="cv-btn cv-btn--secondary">Charger la suite</button></div></section>`;
      c.querySelector(".music-collection-back").addEventListener("click",M._collectionBack);
      const grid = c.querySelector(".plgrid"), more = c.querySelector(".music-auto-more");
      let offset = 0;
      const append = () => {
        if (page !== M._curThunk) return;
        const chunk = document.createElement("div"); chunk.className = "music-collection-batch";
        const slice = lists.slice(offset,offset + 12); offset += slice.length;
        chunk.innerHTML = slice.map(item => group === "charts" ? M._chartTile(item) : M._mixCard(item,group === "mixes" ? "immersive" : "vinyl")).join("");
        grid.appendChild(chunk); M._bindHome(chunk,M._home || {}); M._bindCovers(chunk);
        chunk.querySelectorAll(".chart-tile").forEach(el => el.addEventListener("click",e => { if (e.target.closest(".music-collection-play")) M._playChart(el.dataset.key); else M._openChart(el.dataset.key); }));
        if (offset >= lists.length) { more.remove(); M._collectionObserver?.disconnect(); }
      };
      more.querySelector("button").addEventListener("click",append);
      append();
      if (more.isConnected && window.IntersectionObserver) {
        M._collectionObserver = new IntersectionObserver(items => { if (items.some(item => item.isIntersecting)) append(); },{rootMargin:"180px"});
        M._collectionObserver.observe(more);
      }
      c.querySelector("h1").focus({preventScroll:true});
    } catch (_) { if (page === M._curThunk) M._autoError(c,() => { window._navApplying = true; try { M._openCollections(group); } finally { window._navApplying = false; } }); }
  };
  M._openRecent = async function () {
    M._navInto(() => M._openRecent());
    const c = $("music-content"), page = M._curThunk;
    M._autoLoading(c,"Récemment écouté");
    try {
      let batch = await API.musicRecent(0,30);
      if (page !== M._curThunk) return;
      M._renderAutoPlaylist(c,{title:"Récemment écouté",kicker:"TON HISTORIQUE",subtitle:"Du plus récent au plus ancien · la suite se charge au défilement",style:"vinyl",total:batch.total,
        loadMore:batch.has_more ? async () => { batch = await API.musicRecent(batch.next_offset,30,batch.as_of); return batch; } : null},batch.tracks || []);
    } catch (_) { if (page === M._curThunk) M._autoError(c,() => { window._navApplying = true; try { M._openRecent(); } finally { window._navApplying = false; } }); }
  };

  M._homeAlbumCard = a => `
    <div class="home-card home-album" data-key="${esc(a.key)}" ${_entityAttrs(a,"album")} ${_key("Ouvrir l'album " + (a.album || "") + (a.artist ? ", " + a.artist : ""))}>
      <div class="home-card-cover">${M._cov(a.cover_id, (a.album || "") + (a.artist || ""))}
        ${_playBtn}
      </div>
      <div class="home-card-title">${esc(a.album)}</div>
      <div class="home-card-sub">${_artists(a)}${a.year ? " · " + esc(a.year) : ""}</div>
    </div>`;

  M._bindHome = function (c, h) {
    M._bindCovers(c);          // photo artiste → pochette album → dégradé
    M._bindShelfArrows(c);
    // HERO : lecture / aléatoire du mix du jour
    const heroPlay = $("mhero-play"), heroShuf = $("mhero-shuffle");
    const launchDaily = shuffle => {
      if (heroPlay) heroPlay.classList.add("busy");
      API.musicMix("daily", "").then(tr => {
        if (heroPlay) heroPlay.classList.remove("busy");
        if (!tr || !tr.length) return;
        if (shuffle && !M.shuffle) M._toggleShuffle();
        M.play(tr, 0);
      });
    };
    if (heroPlay) heroPlay.addEventListener("click", () => launchDaily(false));
    if (heroShuf) heroShuf.addEventListener("click", () => launchDaily(true));
    // pilules d'ancrage → scroll fluide vers la section
    c.querySelectorAll(".mnav-pill").forEach(b => b.addEventListener("click", () => {
      const sec = $(b.dataset.sec);
      if (sec) sec.scrollIntoView({ behavior: "smooth", block: "start" });
    }));
    // Accès rapide
    c.querySelectorAll(".home-qtile").forEach(el => el.addEventListener("click", () => {
      if (el.dataset.type === "track") { const i = +el.dataset.i; if (h.recent && h.recent[i]) M.play(h.recent, i); }
      else if (el.dataset.type === "pl") M._openPlaylist(el.dataset.id);
    }));
    // The card opens its complete list; only the separate play control starts audio.
    c.querySelectorAll(".home-mix").forEach(el => el.addEventListener("click", e => {
      const mix = M._mixFromCard(el), play = e.target.closest(".music-collection-play");
      if (play) M._playMix(mix,play);
      else M._openMix(mix);
    }));
    // Étagères de titres (récents / en boucle / coups de cœur / à redécouvrir)
    c.querySelectorAll(".home-track").forEach(el => el.addEventListener("click", () => {
      const L = M._homeListByKey(el.dataset.list);
      const i = +el.dataset.i; if (L[i]) M.play(L, i);
    }));
    // Playlists (accueil) : lire au survol du bouton, sinon ouvrir
    c.querySelectorAll(".plhome").forEach(el => el.addEventListener("click", e => {
      if (e.target.closest(".home-card-play")) {
        API.plGet(el.dataset.id).then(p => M._playPlaylistItems(p));
      } else M._openPlaylist(el.dataset.id);
    }));
    const plNew = $("plhome-new");
    if (plNew) plNew.addEventListener("click", () => M._show("playlists", true));
    // Artistes
    c.querySelectorAll(".home-artist").forEach(el => el.addEventListener("click", () => M._openArtist(el.dataset.name)));
    // Albums (ajoutés / découverte)
    const albums = [].concat(h.recently_added || [], h.discover || []);
    c.querySelectorAll(".home-album").forEach(el => {
      const a = albums.find(x => x.key === el.dataset.key);
      el.addEventListener("click", e => M._openAlbum(el.dataset.key, a, !!e.target.closest(".home-card-play")));
    });
  };

  /* ── CATALOGUE (onglet « Titres ») : recherche surlignée + tri + filtres + vues ─ */
  M._renderSongs = function (c) {
    const view = $("view-music"); if (view&&!window.CvLiveDom?.active) view.scrollTop = 0;
    M.cat.q = M.q;          // la recherche du champ du haut filtre le catalogue (contrat CS1)
    c.innerHTML = `
      <div class="cat-toolbar" id="cat-toolbar"></div>
      <div class="cat-az" id="cat-az"></div>
      <div class="cat-count" id="cat-count"></div>
      <div class="cat-results cat-list" id="cat-results"></div>
      <div class="cat-more" id="cat-more"></div>`;
    M._catBuildToolbar();
    M._catReload();
  };

  M._catBuildToolbar = function () {
    const tb = $("cat-toolbar"); if (!tb) return;
    const cat = M.cat;
    const sorts = [["title", "Titre"], ["artist", "Artiste"], ["album", "Album"], ["added", "Récents"], ["duration", "Durée"], ["plays", "Les + écoutés"]];
    tb.innerHTML = `
      <div class="cat-row1">
        <div class="cat-sort">
          <select id="cat-sort-sel" class="cat-select">
            ${sorts.map(([v, l]) => `<option value="${v}"${cat.sort === v ? " selected" : ""}>${l}</option>`).join("")}
          </select>
          <button class="cat-order" id="cat-order" title="Sens du tri">${cat.order === "asc" ? "↑ A-Z" : "↓ Z-A"}</button>
        </div>
        <div class="cat-views">
          <button class="cat-view${cat.view === "list" ? " on" : ""}" data-view="list" title="Liste"><svg viewBox="0 0 24 24" width="17" height="17" fill="currentColor"><path d="M4 6h16v2H4zm0 5h16v2H4zm0 5h16v2H4z"/></svg></button>
          <button class="cat-view${cat.view === "grid" ? " on" : ""}" data-view="grid" title="Grille"><svg viewBox="0 0 24 24" width="17" height="17" fill="currentColor"><path d="M3 3h8v8H3zm10 0h8v8h-8zM3 13h8v8H3zm10 0h8v8h-8z"/></svg></button>
          <button class="cat-view${cat.view === "rank" ? " on" : ""}" data-view="rank" title="Classement"><svg viewBox="0 0 24 24" width="17" height="17" fill="currentColor"><path d="M5 9h3v11H5zM10.5 4h3v16h-3zM16 13h3v7h-3z"/></svg></button>
        </div>
      </div>
      <div class="cat-filters">
        <button class="cat-chip${cat.lrc ? " on" : ""}" id="cat-lrc">🎤 Paroles</button>
        <span class="cat-genres" id="cat-genres"></span>
      </div>`;
    $("cat-sort-sel").addEventListener("change", e => { M.cat.sort = e.target.value; M.cat.letter = ""; if (M.cat.view === "rank" && e.target.value !== "plays") M.cat.view = "list"; M._catReload(); });
    $("cat-order").addEventListener("click", () => { M.cat.order = M.cat.order === "asc" ? "desc" : "asc"; M._catReload(); });
    $("cat-lrc").addEventListener("click", () => { M.cat.lrc = !M.cat.lrc; M._catReload(); });
    tb.querySelectorAll(".cat-view").forEach(b => b.addEventListener("click", () => {
      const v = b.dataset.view; if (v === M.cat.view) return;
      const needReload = v === "rank" && M.cat.sort !== "plays";
      M.cat.view = v;
      if (v === "rank") { M.cat.sort = "plays"; M.cat.order = "desc"; }
      M._catBuildToolbar();
      if (needReload) M._catReload();
      else { M._catRenderShell(); M._catRenderResults(false); M._catRenderMore(); }
    }));
  };

  M._catReload = function () {
    const cat = M.cat;
    M._catIO?.disconnect(); cat.generation = (cat.generation || 0) + 1;
    cat.offset = 0; cat.tracks = []; cat.done = false; cat.loading = false;
    const res = $("cat-results"); if (res) res.innerHTML = `<div class="music-loading">Chargement…</div>`;
    M._catFetch(true);
  };

  M._catFetch = function (first) {
    const cat = M.cat;
    if (cat.loading || (!first && cat.done)) return;
    const generation = cat.generation, page = M._curThunk, results = $("cat-results");
    if (!results) return;
    cat.loading = true;
    const button = $("cat-loadmore"); if (button) { button.disabled = true; button.textContent = "Chargement…"; }
    API.musicCatalog({ q: cat.q, sort: cat.sort, order: cat.order, genre: cat.genre, lrc: cat.lrc, letter: cat.letter, limit: 60, offset: cat.offset })
      .then(r => {
        if (generation !== cat.generation || page !== M._curThunk || results !== $("cat-results")) return;
        r = r || { tracks: [], total: 0, facets: {} };
        const got = r.tracks || [];
        if (cat.offset === 0) { cat.tracks = got; cat.facets = r.facets || {}; cat.total = r.total || 0; M._catRenderShell(); M._catRenderResults(false); }
        else { const have = new Set(cat.tracks.map(t => t.id)); cat.tracks = cat.tracks.concat(got.filter(t => !have.has(t.id))); M._catRenderResults(true); }
        cat.offset += got.length;
        cat.done = !got.length || cat.offset >= cat.total;
        cat.loading = false;
        const count = $("cat-count"); if (count) count.textContent = `${cat.tracks.length.toLocaleString("fr-FR")} sur ${(cat.total || 0).toLocaleString("fr-FR")} titres`;
        M._catRenderMore();
      })
      .catch(() => { if (generation !== cat.generation || page !== M._curThunk || results !== $("cat-results")) return; cat.loading = false; if (!cat.tracks.length) results.innerHTML = '<div class="music-hint">Impossible de charger les titres. Réessaie dans un instant.</div>'; M._catRenderMore(true); });
  };

  M._catRenderShell = function () {
    const cat = M.cat;
    const cnt = $("cat-count");
    if (cnt) cnt.textContent = `${(cat.total || 0).toLocaleString("fr-FR")} titre${cat.total > 1 ? "s" : ""}`;
    const g = $("cat-genres");
    if (g) {
      const list = cat.facets.genres || [];
      g.innerHTML = list.map(x => `<button class="cat-chip${cat.genre === x.name ? " on" : ""}" data-g="${esc(x.name)}">${esc(x.name)}</button>`).join("");
      g.querySelectorAll("[data-g]").forEach(b => b.addEventListener("click", () => {
        M.cat.genre = (M.cat.genre === b.dataset.g) ? "" : b.dataset.g; M.cat.letter = ""; M._catReload();
      }));
    }
    const az = $("cat-az");
    if (az) {
      if (["title", "artist", "album"].includes(cat.sort)) {
        const present = new Set(cat.facets.letters || []);
        const alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".split("").concat(["#"]);
        az.style.display = "";
        az.innerHTML = alpha.map(L => `<button class="cat-letter${cat.letter === L ? " on" : ""}${present.has(L) ? "" : " off"}" data-l="${L}">${L}</button>`).join("");
        az.querySelectorAll("[data-l]").forEach(b => b.addEventListener("click", () => {
          if (b.classList.contains("off")) return;
          M.cat.letter = (M.cat.letter === b.dataset.l) ? "" : b.dataset.l; M._catReload();
        }));
      } else { az.style.display = "none"; az.innerHTML = ""; }
    }
  };

  M._catRenderResults = function (append) {
    const cat = M.cat, res = $("cat-results");
    if (!res) return;
    if (!append) { res.className = "cat-results " + (cat.view === "grid" ? "cat-grid" : "cat-list"); res.innerHTML = ""; }
    if (!cat.tracks.length) { res.innerHTML = `<div class="music-hint">Aucun titre pour ces critères.</div>`; return; }
    const start = append ? res.querySelectorAll("[data-i]").length : 0;
    const html = [];
    for (let i = start; i < cat.tracks.length; i++) html.push(cat.view === "grid" ? M._catCard(cat.tracks[i], i) : M._catRow(cat.tracks[i], i));
    res.insertAdjacentHTML("beforeend", html.join(""));
    res.querySelectorAll("[data-i]").forEach(el => {
      if (el._bound) return; el._bound = true;
      el.addEventListener("click", e => { if (e.target.closest(".cat-add")) return; M.play(M.cat.tracks, +el.dataset.i); });
    });
  };

  M._catRenderMore = function (failed) {
    const more = $("cat-more"); if (!more) return;
    M._catIO?.disconnect();
    if (M.cat.done) { more.innerHTML = M.cat.tracks.length ? `<div class="cat-end">— ${(M.cat.total || 0).toLocaleString("fr-FR")} titres —</div>` : ""; return; }
    more.innerHTML = `<button type="button" class="cat-loadmore" id="cat-loadmore">${failed ? "Réessayer" : "Charger plus"}</button>`;
    $("cat-loadmore").addEventListener("click", () => M._catFetch(false));
    if (!failed && window.IntersectionObserver) {
      M._catIO = new IntersectionObserver(es => { if (es.some(e=>e.isIntersecting) && !M.cat.loading && !M.cat.done) M._catFetch(false); }, { rootMargin: "180px" });
      M._catIO.observe(more);
    }
  };

  M._hl = function (text, q) {
    const safe = esc(String(text == null ? "" : text));
    q = (q || "").trim();
    if (!q) return safe;
    const eq = esc(q).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    try { return safe.replace(new RegExp("(" + eq + ")", "ig"), '<mark class="cat-hl">$1</mark>'); }
    catch (_) { return safe; }
  };

  M._catRow = function (t, i) {
    const cat = M.cat;
    const cov = t.has_cover ? t.id : (t.cover_id || t.id);
    const rank = cat.view === "rank" ? `<span class="cat-rank">${i + 1}</span>` : "";
    const plays = (cat.sort === "plays" && t.plays) ? `<span class="cat-plays">${t.plays} ▶</span>` : "";
    return `<div class="cat-r" data-i="${i}" ${_key("Lire " + (t.title || "") + (t.artist ? ", " + t.artist : ""))}>
      ${rank}
      <div class="cat-r-cov">${cov ? `<img loading="lazy" src="${API.musicCoverUrl(cov)}">` : `<div class="malbum-ph">♪</div>`}</div>
      <div class="cat-r-main">
        <div class="cat-r-title">${_title(t,M._hl(t.title, cat.q))}${t.has_lrc ? ` <span class="mtrack-lrc">paroles</span>` : ""}</div>
        <div class="cat-r-sub">${_artists(t)}${t.album ? ` · ${_album(t)}` : ""}</div>
      </div>
      ${plays}
      <button class="cat-add" title="Ajouter à une playlist" onclick="event.stopPropagation();window.PlaylistPicker&&PlaylistPicker.open('${esc(t.id)}','music')">＋</button>
      <span class="cat-r-dur">${fmt(t.duration)}</span>
    </div>`;
  };

  M._catCard = function (t, i) {
    const cat = M.cat;
    const cov = t.has_cover ? t.id : (t.cover_id || t.id);
    return `<div class="cat-c" data-i="${i}" ${_key("Lire " + (t.title || "") + (t.artist ? ", " + t.artist : ""))}>
      <div class="cat-c-cov">${cov ? `<img loading="lazy" src="${API.musicCoverUrl(cov)}" alt="">` : `<div class="malbum-ph">♪</div>`}
        <button type="button" class="cat-c-play" tabindex="-1" aria-hidden="true">${_PLAY_SVG}</button></div>
      <div class="cat-c-title">${_title(t,M._hl(t.title, cat.q))}</div>
      <div class="cat-c-sub">${_artists(t)}</div>
    </div>`;
  };

  M._renderAlbums = c => M._renderMusicDirectory(c,"albums");
  M._renderMusicDirectory = function (c, kind) {
    const view = $("view-music"); if (view) view.scrollTop = 0;
    const artists = kind === "artists", page = M._curThunk, unit = artists ? "artiste" : "album";
    const state = (M._directoryState ||= {})[kind] ||= {q:"",sort:artists ? "name" : "title"};
    const choices = artists ? [["name","Nom · A à Z"],["name-desc","Nom · Z à A"],["tracks","Nombre de titres"],["albums","Nombre d’albums"]]
      : [["title","Titre · A à Z"],["title-desc","Titre · Z à A"],["artist","Artiste · A à Z"],["year-desc","Année · plus récents"],["year-asc","Année · plus anciens"],["added","Derniers ajouts"]];
    const toolIcon=(path)=>`<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${path}</svg>`;
    const searchIcon=toolIcon('<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 4.5 4.5"/>'),sortIcon=toolIcon('<path d="M4 6h16M4 12h11M4 18h6"/>'),chevron=toolIcon('<path d="m7 10 5 5 5-5"/>');
    c.innerHTML = `<h2 class="music-h2">Tous les ${unit}s <span class="cvs-section-count"></span></h2>
      <div class="music-album-tools"><div class="cv-field music-album-search" role="search" aria-label="Filtrer les ${unit}s">${searchIcon}<input type="search" placeholder="${artists ? "Rechercher un artiste…" : "Rechercher un album ou un artiste…"}" aria-label="Rechercher un ${unit}" autocomplete="off"><button type="button" class="music-album-clear" aria-label="Effacer la recherche" hidden>${toolIcon('<path d="m7 7 10 10M17 7 7 17"/>')}</button></div>
      <div class="music-album-sort"><select class="cat-select" aria-label="Tri des ${unit}s" hidden tabindex="-1" aria-hidden="true">${choices.map(([value,label])=>`<option value="${value}">${label}</option>`).join("")}</select>
        <details class="music-directory-sort"><summary aria-haspopup="listbox" aria-expanded="false">${sortIcon}<span><small>Trier par</small><strong>${esc(choices.find(([value])=>value===state.sort)?.[1]||choices[0][1])}</strong></span>${chevron}</summary>
        <div class="music-directory-sort-options" role="listbox" aria-label="Tri des ${unit}s">${choices.map(([value,label])=>`<button type="button" role="option" data-directory-sort="${value}" aria-selected="${value===state.sort}" tabindex="${value===state.sort?0:-1}">${sortIcon}<span>${label}</span><span class="music-directory-sort-check" aria-hidden="true">✓</span></button>`).join("")}</div></details></div></div>
      <p class="music-album-count" role="status" aria-live="polite"></p><div class="${artists ? "martist-grid" : "music-grid"}"></div><p class="music-hint music-album-empty" hidden>Aucun ${unit} ne correspond à ta recherche.</p><div class="music-directory-footer"><button type="button" class="cv-btn cv-btn--secondary cvs-more music-directory-more">Afficher plus</button></div>`;
    const grid = c.querySelector(artists ? ".martist-grid" : ".music-grid"), footer = c.querySelector(".music-directory-footer"), button = footer.querySelector("button"),
      field = c.querySelector(".music-album-search input"), sort = c.querySelector(".music-album-sort select"), count = c.querySelector(".music-album-count");
    field.value = state.q; sort.value = state.sort;
    const clear=c.querySelector('.music-album-clear'),sortMenu=c.querySelector('.music-directory-sort'),sortTrigger=sortMenu.querySelector('summary'),sortButtons=[...sortMenu.querySelectorAll('[data-directory-sort]')];
    clear.hidden=!field.value;
    const syncSort=()=>{sortTrigger.querySelector('strong').textContent=sort.selectedOptions[0]?.textContent||'';sortButtons.forEach(b=>{const selected=b.dataset.directorySort===sort.value;b.setAttribute('aria-selected',String(selected));b.tabIndex=selected?0:-1;});};
    M._directorySortReposition=()=>{if(!sortMenu.isConnected||!sortMenu.open)return;const r=sortTrigger.getBoundingClientRect(),v=window.visualViewport,top=v?.offsetTop||0,height=v?.height||innerHeight,below=top+height-r.bottom-12,above=r.top-top-12,up=below<250&&above>below;sortMenu.dataset.side=up?'above':'below';sortMenu.style.setProperty('--cv-sort-height',Math.max(96,Math.min(400,up?above:below))+'px');};
    sortMenu.addEventListener('toggle',()=>{sortTrigger.setAttribute('aria-expanded',String(sortMenu.open));M._directorySortReposition?.();});
    sortMenu.addEventListener('click',event=>{const choice=event.target.closest('[data-directory-sort]');if(!choice)return;sort.value=choice.dataset.directorySort;sort.dispatchEvent(new Event('change',{bubbles:true}));sortMenu.open=false;sortTrigger.focus({preventScroll:true});});
    sortMenu.addEventListener('keydown',event=>{
      if(event.key==='Escape'){event.preventDefault();sortMenu.open=false;sortTrigger.focus({preventScroll:true});return;}
      if(!['ArrowDown','ArrowUp','Home','End'].includes(event.key))return;
      event.preventDefault();sortMenu.open=true;let index=sortButtons.indexOf(document.activeElement);
      if(index<0)index=sortButtons.findIndex(b=>b.dataset.directorySort===sort.value);
      else if(event.key==='ArrowDown')index=(index+1)%sortButtons.length;else if(event.key==='ArrowUp')index=(index-1+sortButtons.length)%sortButtons.length;
      if(event.key==='Home')index=0;if(event.key==='End')index=sortButtons.length-1;
      sortButtons[Math.max(0,index)].focus({preventScroll:true});
    });
    if(!M._directorySortOutside){M._directorySortOutside=true;document.addEventListener('pointerdown',event=>document.querySelectorAll('.music-directory-sort[open]').forEach(menu=>{if(!menu.contains(event.target))menu.open=false;}));document.addEventListener('focusin',event=>document.querySelectorAll('.music-directory-sort[open]').forEach(menu=>{if(!menu.contains(event.target))menu.open=false;}));window.addEventListener('resize',()=>M._directorySortReposition?.(),{passive:true});window.visualViewport?.addEventListener('resize',()=>M._directorySortReposition?.(),{passive:true});}
    let formatTabs;
    if(!artists&&window.CvPhysicalEditions){formatTabs=document.createElement("nav");formatTabs.className="mlc-format-tabs";formatTabs.setAttribute("aria-label","Support des albums");formatTabs.innerHTML=[["all","Tous les albums"],["vinyl","Vinyles"],["cd","CD"],["unknown","À identifier"]].map(([key,label])=>`<button type="button" data-album-format="${key}" aria-pressed="${(state.format||"all")===key}">${label}<span></span></button>`).join("");c.querySelector(".music-album-tools").before(formatTabs);}
    const directoryParams=offset=>({q:state.q,sort:state.sort,limit:60,offset,...(!artists&&state.format&&state.format!=="all"?{format:state.format}:{})});
    const updateFormats=data=>formatTabs?.querySelectorAll("[data-album-format]").forEach(b=>{b.setAttribute("aria-pressed",String((state.format||"all")===b.dataset.albumFormat));b.querySelector("span").textContent=data.formats?Number(data.formats[b.dataset.albumFormat]||0).toLocaleString("fr-FR"):"";});
    let generation = 0, busy = false, failed = false, done = false, offset = 0, timer, loaded = [], observer;
    const seen = new Set(), valid = () => page === M._curThunk && grid.isConnected;
    const load = async () => {
      if (!valid() || busy || done) return;
      const request = generation;
      busy = true; failed = false; footer.hidden = false; button.disabled = true; button.textContent = "Chargement…";
      try {
        const data = await API.musicDirectory(kind,directoryParams(offset));
        if (!valid() || request !== generation) return;
        if (!Array.isArray(data?.[kind])) throw new Error("Invalid directory page");
        updateFormats(data);
        const rows = data[kind].filter(row => { const key = artists ? row.name : row.key; if (seen.has(key)) return false; seen.add(key); return true; });
        loaded.push(...rows);
        grid.insertAdjacentHTML("beforeend",rows.map(artists ? M._artistCard : M._albumCard).join(""));
        if (artists) {
          M._bindCovers(grid);
          grid.querySelectorAll(".martist-card").forEach(card => { if (card._artistBound) return; card._artistBound = true; card.addEventListener("click",()=>M._openArtist(card.dataset.name)); });
        } else M._bindAlbumCards(c,loaded);
        const next = +data.next_offset;
        done = !data.has_more || next <= offset; offset = next;
        const total = +data.total || 0;
        c.querySelector(".cvs-section-count").textContent = total.toLocaleString("fr-FR");
        count.textContent = `${loaded.length.toLocaleString("fr-FR")} sur ${total.toLocaleString("fr-FR")} ${unit}${total > 1 ? "s" : ""}${state.q ? " · résultat de la recherche" : ""}`;
        c.querySelector(".music-album-empty").hidden = loaded.length > 0;
        footer.hidden = done; button.textContent = "Afficher plus";
        if (done) observer?.disconnect(); else observer?.observe(footer);
      } catch (_) {
        if (!valid() || request !== generation) return;
        failed = true; observer?.disconnect(); footer.hidden = false;
        count.textContent = "Impossible de charger la suite. Réessaie dans un instant.";
        button.textContent = "Réessayer";
      } finally {
        if (valid() && request === generation) { busy = false; button.disabled = false; }
      }
    };
    const reset = (delay = 0) => {
      clearTimeout(timer); generation++; busy = false; failed = false; done = false; offset = 0; loaded = []; seen.clear();
      observer?.disconnect(); grid.replaceChildren(); c.querySelector(".music-album-empty").hidden = true;
      count.textContent = "Chargement…"; footer.hidden = true;
      if (delay) timer = setTimeout(load,delay); else load();
    };
    c._cvLiveRefresh=async()=>{
      if(!valid())return false;if(busy)return true;
      const request=generation,wanted=Math.max(60,loaded.length),fresh=[];let data,next=0;
      do {
        data=await API.musicDirectory(kind,directoryParams(next));
        if(!valid()||request!==generation)return true;
        if(!Array.isArray(data?.[kind]))throw Error("Catalogue musical indisponible");
        updateFormats(data);
        fresh.push(...data[kind]);const after=+data.next_offset;if(after<=next)break;next=after;
      }while(data.has_more&&fresh.length<wanted);
      if(JSON.stringify(fresh)===JSON.stringify(loaded))return true;
      const finish=window.CvLiveDom?.capture(grid);loaded=fresh;offset=next;done=!data.has_more;seen.clear();loaded.forEach(row=>seen.add(artists?row.name:row.key));
      grid.innerHTML=loaded.map(artists?M._artistCard:M._albumCard).join("");
      if(artists){M._bindCovers(grid);grid.querySelectorAll('.martist-card').forEach(card=>{card._artistBound=true;card.addEventListener('click',()=>M._openArtist(card.dataset.name));});}else M._bindAlbumCards(c,loaded);
      const total=+data.total||0;c.querySelector('.cvs-section-count').textContent=total.toLocaleString('fr-FR');count.textContent=`${loaded.length.toLocaleString('fr-FR')} sur ${total.toLocaleString('fr-FR')} ${unit}${total>1?'s':''}`;c.querySelector('.music-album-empty').hidden=!!loaded.length;footer.hidden=done;button.disabled=false;button.textContent='Afficher plus';finish?.();return true;
    };
    M._physicalDirectoryWatch?.();
    if(!artists){
      let editionTimer;
      const editionsChanged=()=>{clearTimeout(editionTimer);editionTimer=setTimeout(async()=>{
        if(!valid())return;
        if((c.contains(document.activeElement)&&document.activeElement.matches('input,select'))||c.querySelector('.cv-cd-toggle[aria-pressed="true"]')){editionsChanged();return;}
        try{if(state.format&&state.format!=="all")await c._cvLiveRefresh();else{const data=await API.musicDirectory(kind,{...directoryParams(0),limit:1});if(valid())updateFormats(data);}}catch(_){}
      },1200);};
      document.addEventListener("cv:physical-editions",editionsChanged);
      M._physicalDirectoryWatch=()=>{clearTimeout(editionTimer);document.removeEventListener("cv:physical-editions",editionsChanged);};
    }
    field.addEventListener("input",()=>{ state.q = field.value; clear.hidden=!field.value; reset(180); });
    clear.addEventListener('click',()=>{field.value='';field.dispatchEvent(new Event('input',{bubbles:true}));field.focus({preventScroll:true});});
    formatTabs?.addEventListener("click",e=>{const b=e.target.closest("[data-album-format]");if(!b)return;state.format=b.dataset.albumFormat;reset();});
    sort.addEventListener("change",()=>{ state.sort = sort.value; syncSort(); reset(); });
    button.addEventListener("click",load);
    if (window.IntersectionObserver) {
      observer = new IntersectionObserver(items => { if (!failed && items.some(item=>item.isIntersecting)) load(); },{rootMargin:"180px"});
      M._collectionObserver?.disconnect(); M._collectionObserver = observer;
    }
    reset();
  };


  M._albumCard = a => `
    <div class="malbum" data-key="${esc(a.key)}" data-cv-album="${esc(a.key)}" data-cv-track="${esc(a.cover_id||"")}" ${_entityAttrs(a,"album")} ${_key("Ouvrir l'album " + (a.album || "") + (a.artist ? ", " + a.artist : ""))}>
      <div class="malbum-cover">${M._albumImg(a.cover_id, a.artist, a.album, a.key)}
        <button type="button" class="malbum-play" title="Lire l'album" tabindex="-1" aria-hidden="true"><svg viewBox="0 0 24 24" fill="currentColor" width="20" height="20"><path d="M8 5v14l11-7z"/></svg></button>
      </div>
      <div class="malbum-name">${esc(a.album)}</div>
      <div class="malbum-artist">${_artists(a)}${a.year ? " · " + esc(a.year) : ""}</div>
      <div class="malbum-count">${+a.tracks || 0} titre${+a.tracks > 1 ? "s" : ""}</div>
    </div>`;

  M._bindAlbumCards = function (c, list) {
    window.CvVinylAppearance?.rememberAlbums(list);
    M._bindCovers(c);
    c.querySelectorAll(".malbum").forEach(el => {
      if (el._albumBound) return; el._albumBound = true;
      const key = el.dataset.key;
      const a = list.find(x => x.key === key);
      el.addEventListener("click", e => {
        if (e.target.closest(".malbum-play")) { M._openAlbum(key, a, true); }
        else { M._openAlbum(key, a, false); }
      });
    });
  };

  M._renderArtists = function (c) {
    if(!window.CvMusicLibraryCrates)return M._renderMusicDirectory(c,"artists");
    M._libraryCrates?.destroy();
    const state=(M._directoryState ||= {}).artists ||= {q:""};
    if(state.libraryV!==2)Object.assign(state,{libraryV:2,sort:"artist",letter:"",genre:"",page:0,artistKey:"",albumIndex:0,albumIndices:{},pinned:false,detailOpen:false,albumQ:"",albumPage:0});
    state.includeCredits=true;
    $("view-music")?.classList.toggle("music-detail-open",!!state.detailOpen);
    const page=M._curThunk;
    const restore=(saved,list=false)=>{const thunk=()=>{Object.assign(state,saved);M._curThunk=thunk;M._renderArtists(c);};if(list)thunk._cvLibraryCrateList=true;return thunk;};
    M._libraryCrates=CvMusicLibraryCrates.mount(c,{state,cacheKey:String(typeof Auth!=="undefined"&&Auth.user?.id||"guest")+"|artists-credits-v2",loadAlbums:()=>API.musicAlbums(null,true),
      art:a=>M._albumImg(a.cover_id,a.album_artist||a.artist,a.album,a.key),albumCard:M._albumCard,bindCovers:M._bindCovers,
      isCurrent:()=>page===M._curThunk,
      navigate:(before,next)=>{M._curThunk=restore(before,true);M._navInto(restore(next));Object.assign(state,next);M._renderArtists(c);},
      openAlbum:(album,autoplay,saved)=>{M._curThunk=restore(saved);M._openAlbum(album.key,album,autoplay);},
      openArtist:(name,saved)=>{M._curThunk=restore(saved);M._openArtist(name);},
      back:()=>{if(window.navBack&&window._navStack?.at(-1)?._cvLibraryCrateList)window.navBack();else{state.detailOpen=false;M._curThunk=restore(JSON.parse(JSON.stringify(state)),true);M._renderArtists(c);}}
    });
  };

  M._artistCard = a => `
    <div class="martist-card" data-name="${esc(a.name)}" ${_entityAttrs(a,"artist")} ${_key("Voir l'artiste " + a.name)}>
      <div class="martist-circle">${M._artistImg(a.name, a.cover_id)}</div>
      <div class="martist-cname">${esc(a.name)}</div>
      <div class="martist-csub">Artiste · ${a.tracks} titre${a.tracks > 1 ? "s" : ""}</div>
    </div>`;

  M._fmtNum = n => { n = +n || 0; if (n >= 1e6) return (n / 1e6).toFixed(1).replace(/\.0$/, "") + " M"; if (n >= 1e3) return (n / 1e3).toFixed(1).replace(/\.0$/, "") + " k"; return n.toLocaleString("fr-FR"); };

  M._artAlbCard = (a, name) => `
    <div class="art-alb home-album" data-key="${esc(a.key)}" ${_entityAttrs(a,"album")} ${_key("Ouvrir l'album " + (a.album || ""))}>
      <div class="art-alb-cov">${M._albumImg(a.cover_id, a.artist || name, a.album, (a.album || "") + name)}${_playBtn}</div>
      <div class="art-alb-name">${esc(a.album)}</div>
      <div class="art-alb-sub">${a.year ? esc(a.year) : "Album"}</div>
    </div>`;

  M._openArtist = function (name) {
    M._navInto(() => M._openArtist(name));
    const c = $("music-content"),page=M._curThunk;
    if(!window.CvLiveDom?.active)c.innerHTML = `<div class="music-loading">Chargement…</div>`;
    Promise.all([API.musicAlbums(name), API.musicArtistProfile(name).catch(() => null),
                 API.musicArtistTop(name).catch(() => []), API.musicArtistSimilar(name).catch(() => []), API.musicArtistTracks(name)])
      .then(([list, prof, ranked, similar, tracks]) => {
      if(page!==M._curThunk)return;
      list = list || []; prof = prof || {}; tracks = tracks || []; ranked = ranked || []; similar = similar || [];
      const cover0 = (list[0] && list[0].cover_id) || "";
      const heroUrl = prof.hero_image || (prof.image || "");
      const heroStyle = heroUrl ? ` style="background-image:url('${String(heroUrl).replace(/'/g, "%27")}')"` : "";
      const top = (ranked.length ? ranked : tracks).slice(0, 6);
      const popHtml = top.length ? `
        <h3 class="music-h3">Populaires</h3>
        <div class="mtracks art-top">${top.map((t, i) => `
          <div class="mtrack mtrack-rich art-top-row" data-i="${i}">
            <span class="art-top-no">${i + 1}</span>
            <div class="mtrack-cov">${M._cov(t.has_cover ? t.id : (t.cover_id || ""), (t.title || "") + name)}</div>
            <div class="mtrack-main">
              <div class="mtrack-title">${_title(t)}${t.has_lrc ? ` <span class="mtrack-lrc">paroles</span>` : ""}</div>
              <div class="mtrack-artist">${_artists(t)}${t.album ? " · " + _album(t) : ""}</div>
            </div>
            <button class="cat-add" title="Ajouter à une playlist" onclick="event.stopPropagation();window.PlaylistPicker&&PlaylistPicker.open('${esc(t.id)}','music')">＋</button>
            <span class="mtrack-dur">${fmt(t.duration)}</span>
          </div>`).join("")}</div>` : "";
      // Discographie : GRILLE responsive (pas de scroll horizontal, colonnes dynamiques)
      const discoShown = list.slice(0, 12);      // aperçu ; « Tout afficher » ouvre la discographie complète
      const discoHtml = list.length ? `
        <div class="art-disco-head"><h3 class="music-h3">Discographie</h3>
          <div class="art-disco-btns">
            <button class="art-disco-toggle" id="art-disco-toggle">Vue liste</button>
            ${list.length > 12 ? `<button class="art-disco-toggle art-disco-primary" id="art-disco-all">Tout afficher (${list.length})</button>` : `<button class="art-disco-toggle" id="art-disco-all">Tout afficher</button>`}
          </div></div>
        <div class="art-alb-grid" id="art-disco-grid">${discoShown.map(a => M._artAlbCard(a, name)).join("")}</div>` : "";
      // Artistes similaires : grille ronde responsive
      const simHtml = similar.length ? `
        <h3 class="music-h3">Fans aiment aussi</h3>
        <div class="art-sim-grid">${similar.map(s => `
          <div class="art-sim" data-name="${esc(s.name)}" ${_entityAttrs(s,"artist")}>
            <div class="art-sim-cov"><img loading="lazy" src="${esc(s.image)}" onerror="this.style.visibility='hidden'"></div>
            <div class="art-sim-name">${esc(s.name)}</div>
            <div class="art-sim-sub">Artiste</div>
          </div>`).join("")}</div>` : "";
      // À propos : carte glass complète en bas
      const totalPlays = tracks.reduce((s, t) => s + (+t.plays || 0), 0);
      const aboutMeta = [];
      if (prof.monthly_listeners) aboutMeta.push(`<div class="art-about-stat"><b>${M._fmtNum(prof.monthly_listeners)}</b><span>auditeurs / mois</span></div>`);
      if (prof.followers) aboutMeta.push(`<div class="art-about-stat"><b>${M._fmtNum(prof.followers)}</b><span>abonnés Spotify</span></div>`);
      if (prof.genre) aboutMeta.push(`<div class="art-about-stat"><b>${esc(prof.genre)}</b><span>genre</span></div>`);
      aboutMeta.push(`<div class="art-about-stat"><b>${list.length}</b><span>album${list.length > 1 ? "s" : ""}</span></div>`);
      aboutMeta.push(`<div class="art-about-stat"><b>${tracks.length}</b><span>titre${tracks.length > 1 ? "s" : ""}</span></div>`);
      if (totalPlays) aboutMeta.push(`<div class="art-about-stat"><b>${M._fmtNum(totalPlays)}</b><span>écoutes ici</span></div>`);
      const links = [];
      if (prof.external_url) links.push(`<a class="art-link" href="${esc(prof.external_url)}" target="_blank" rel="noopener">Site officiel</a>`);
      if (prof.bio_url) links.push(`<a class="art-link" href="${esc(prof.bio_url)}" target="_blank" rel="noopener">Wikipédia</a>`);
      const bioTxt = prof.bio || `${esc(name)} fait partie de votre bibliothèque avec ${tracks.length} titre${tracks.length > 1 ? "s" : ""} réparti${tracks.length > 1 ? "s" : ""} sur ${list.length} album${list.length > 1 ? "s" : ""}${prof.genre ? ` — ${esc(prof.genre)}` : ""}.`;
      const aboutHtml = `
        <h3 class="music-h3">À propos</h3>
        <div class="art-about">
          <div class="art-about-photo">${M._artistImg(name, cover0)}</div>
          <div class="art-about-body">
            <div class="art-about-stats">${aboutMeta.join("")}</div>
            <p class="art-about-bio">${prof.bio ? esc(prof.bio) : bioTxt}</p>
            ${links.length ? `<div class="art-about-links">${links.join("")}</div>` : ""}
          </div>
        </div>`;
      const subMeta = [];
      if (prof.genre) subMeta.push(`<span class="art-genre">${esc(prof.genre)}</span>`);
      subMeta.push(`<span class="art-albn">${list.length} album${list.length > 1 ? "s" : ""}</span>`);
      const listeners = prof.monthly_listeners ? `${M._fmtNum(prof.monthly_listeners)} auditeurs mensuels`
        : (prof.followers ? `${M._fmtNum(prof.followers)} fans` : "");
      c.innerHTML = `
        <div class="art-hero${heroUrl ? "" : " art-hero-plain"}"${heroStyle}>
          <div class="art-hero-grad"></div>
          <div class="art-hero-content">
            <div class="art-verified"><svg viewBox="0 0 24 24" fill="currentColor"><path d="M12 2l2.4 2.4 3.3-.5.5 3.3L21 12l-2.4 2.4.5 3.3-3.3.5L12 22l-2.4-2.4-3.3.5-.5-3.3L3 12l2.4-2.4-.5-3.3 3.3.5z"/><path d="M10.5 14.6l-2.1-2.1 1.1-1.1 1 1 3-3 1.1 1.1z" fill="#04121c"/></svg> Artiste vérifié</div>
            <h1 class="art-name">${esc(name)}</h1>
            ${listeners ? `<div class="art-listeners">${listeners}</div>` : ""}
          </div>
        </div>
        <div class="art-actions">
          <button class="art-play" title="Lire">${_PLAY_SVG}</button>
          <button class="art-radio" title="Radio à partir de cet artiste"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="17" height="17"><circle cx="12" cy="12" r="2"/><path d="M7.8 16.2a6 6 0 0 1 0-8.4M16.2 7.8a6 6 0 0 1 0 8.4M4.9 19.1a10 10 0 0 1 0-14.2M19.1 4.9a10 10 0 0 1 0 14.2"/></svg> Radio</button>
          <div class="art-submeta">${subMeta.join('<i class="art-dot">·</i>')}</div>
        </div>
        ${popHtml}
        <section class="art-library" aria-label="Tous les titres de cet artiste">
          <div class="art-library-head"><h3 class="music-h3">Tous les titres <span class="cvs-section-count">${tracks.length.toLocaleString("fr-FR")}</span></h3>
            <input type="search" class="cv-field art-library-search" placeholder="Filtrer les titres…" aria-label="Filtrer les titres de cet artiste"></div>
          <div class="mtracks art-library-list"></div>
          <button type="button" class="cv-btn cv-btn--secondary cvs-more art-library-more">Afficher plus</button>
        </section>
        ${discoHtml}
        ${simHtml}
        ${aboutHtml}`;
      M._bindCovers(c);
      M._bindArtistLibrary(c, tracks);
      c.querySelector(".art-play").addEventListener("click", () => { if (tracks.length) M.play(tracks, 0); });
      { const rb = c.querySelector(".art-radio"); if (rb) rb.addEventListener("click", async () => {
          rb.disabled = true;
          try { const tr = await API.musicArtistRadio(name); if (tr && tr.length) { M.play(tr, 0); if (typeof toast === "function") toast("Radio de " + name + " ✨"); } }
          catch (_) {} finally { rb.disabled = false; }
        }); }
      c.querySelectorAll(".art-top-row").forEach(el => el.addEventListener("click", e => { if (e.target.closest(".cat-add")) return; M.play(top, +el.dataset.i); }));
      M._bindArtAlbums(c, list, name);
      c.querySelectorAll(".art-sim").forEach(el => el.addEventListener("click", () => M._openArtist(el.dataset.name)));
      // bascule Grille / Liste pour la discographie
      const tg = $("art-disco-toggle");
      if (tg) tg.addEventListener("click", () => {
        const grid = $("art-disco-grid"); const isList = grid.classList.toggle("art-alb-list");
        tg.textContent = isList ? "Vue grille" : "Vue liste";
        M._bindArtAlbums(c, list, name);
      });
      const allBtn = $("art-disco-all");
      if (allBtn) allBtn.addEventListener("click", () => M._openDiscography(name, list));
    }).catch(() => { c.innerHTML = '<div class="music-hint">Impossible de charger cet artiste. Réessaie dans un instant.</div>'; });
  };

  M._bindArtistLibrary = function (c, tracks) {
    const list = c.querySelector(".art-library-list"), field = c.querySelector(".art-library-search"),
      more = c.querySelector(".art-library-more");
    let filtered = tracks, shown = 0;
    const append = () => {
      const end = Math.min(shown + 60, filtered.length);
      list.insertAdjacentHTML("beforeend", filtered.slice(shown, end).map((t, n) =>
        '<div class="mtrack mtrack-rich art-library-row" data-i="' + (shown + n) + '" ' + _key("Lire " + t.title) + '>' +
          '<div class="mtrack-cov">' + M._cov(t.has_cover ? t.id : "", t.title + t.artist) + '</div>' +
          '<div class="mtrack-main"><div class="mtrack-title">' + _title(t) + '</div>' +
            '<div class="mtrack-artist">' + _artists(t) + (t.album ? " · " + _album(t) : "") + '</div></div>' +
          '<button type="button" class="cat-add" aria-label="Ajouter ' + esc(t.title) + ' à une playlist">＋</button>' +
          '<span class="mtrack-dur">' + fmt(t.duration) + '</span></div>').join(""));
      shown = end; more.hidden = shown >= filtered.length;
      more.textContent = "Afficher plus (" + (filtered.length - shown).toLocaleString("fr-FR") + ")";
      list.querySelectorAll(".art-library-row").forEach(row => {
        if (row._bound) return; row._bound = true;
        row.addEventListener("click", e => {
          const index = +row.dataset.i;
          if (e.target.closest(".cat-add")) { if (window.PlaylistPicker) PlaylistPicker.open(filtered[index].id, "music"); }
          else M.play(filtered, index);
        });
      });
      M._bindCovers(list);
    };
    more.addEventListener("click", append);
    field.addEventListener("input", () => {
      const q = field.value.trim().toLocaleLowerCase();
      filtered = tracks.filter(t => [t.title, t.artist, t.album].some(v => String(v || "").toLocaleLowerCase().includes(q)));
      shown = 0; list.innerHTML = "";
      if (!filtered.length) list.innerHTML = '<p class="music-none">Aucun titre ne correspond.</p>';
      append();
    });
    append();
  };

  // Discographie COMPLÈTE : chaque album (grande pochette + infos) + ses titres en dessous (façon Spotify)
  M._openDiscography = function (name, albums) {
    M._navInto(() => M._openDiscography(name, albums));
    const c = $("music-content");
    if(!window.CvLiveDom?.active)c.innerHTML = `<h2 class="music-h2">${esc(name)} · Discographie</h2><div class="music-loading">Chargement des albums…</div>`;
    Promise.all((albums || []).map(a => API.musicAlbum(a.key).then(tr => ({ a, tracks: tr || [] })).catch(() => ({ a, tracks: [] }))))
      .then(results => {
        const map = {};
        c.innerHTML = `<h2 class="music-h2">${esc(name)} · Discographie</h2>` + results.map(({ a, tracks }) => {
          map[a.key] = tracks;
          return `
          <section class="disco-album">
            <div class="disco-alb-head">
              <div class="disco-alb-cov">${M._albumImg(a.cover_id, a.artist || name, a.album, a.key)}</div>
              <div class="disco-alb-info">
                <div class="disco-alb-kicker">${a.year ? esc(a.year) + " · " : ""}Album · ${tracks.length} titre${tracks.length > 1 ? "s" : ""}</div>
                <h3 class="disco-alb-name">${_album({...a,album_key:a.key})}</h3>
                <button class="disco-alb-play" data-key="${esc(a.key)}">${_PLAY_SVG} Lire</button>
              </div>
            </div>
            <div class="disco-alb-tracks">${tracks.map((t, i) => `
              <div class="mtrack" data-key="${esc(a.key)}" data-i="${i}">
                <span class="mtrack-no">${t.track_no || i + 1}</span>
                <div class="mtrack-cov">${M._cov(t.has_cover ? t.id : (t.cover_id || a.cover_id || ""), t.title || a.album)}</div>
                <div class="mtrack-main"><div class="mtrack-title">${_title({...t,album_key:a.key})}${t.has_lrc ? ` <span class="mtrack-lrc">paroles</span>` : ""}</div><div class="mtrack-artist">${_artists(t)}</div></div>
                <button class="mtrack-add" title="Ajouter à une playlist" onclick="event.stopPropagation();window.PlaylistPicker&&PlaylistPicker.open('${esc(t.id)}','music')">＋</button>
                <span class="mtrack-dur">${fmt(t.duration)}</span>
              </div>`).join("")}</div>
          </section>`;
        }).join("");
        M._bindCovers(c);
        c.querySelectorAll(".disco-alb-play").forEach(b => b.addEventListener("click", () => { const tr = map[b.dataset.key]; if (tr && tr.length) M.play(tr, 0); }));
        c.querySelectorAll(".disco-alb-tracks .mtrack").forEach(el => el.addEventListener("click", () => { const tr = map[el.dataset.key]; if (tr) M.play(tr, +el.dataset.i); }));
      });
  };

  M._bindArtAlbums = function (c, list, name) {
    c.querySelectorAll(".art-alb").forEach(el => {
      if (el._abound) return; el._abound = true;
      const a = list.find(x => x.key === el.dataset.key);
      el.addEventListener("click", e => M._openAlbum(el.dataset.key, a, !!e.target.closest(".home-card-play")));
    });
  };

  M._openAlbum = function (key, a, autoplay) {
    M._navInto(() => M._openAlbum(key, a, false));
    const c = $("music-content"),page=M._curThunk;
    if(!window.CvLiveDom?.active)c.innerHTML = `<div class="music-loading">Chargement…</div>`;
    API.musicAlbum(key).then(tracks => {
      if(page!==M._curThunk)return;
      tracks = tracks || [];
      const cover = a && a.cover_id ? a.cover_id : (tracks.find(t => t.has_cover) || {}).id;
      tracks = tracks.map(t => ({...t, album_key:t.album_key || key, cover_id:t.cover_id || cover}));
      if (a) window.CvVinylAppearance?.rememberAlbums([{...a,key}]);
      const albumName=(a && a.album) || (tracks[0] || {}).album || 'Album';
      const albumArtist=(a && a.artist) || (tracks[0] || {}).artist || '';
      const albumYear=(a && a.year) || (tracks[0] || {}).year || '';
      c.innerHTML = `
        <article class="music-album-panorama" data-track-count="${tracks.length}" data-track-layout="${tracks.length>7?'columns':'rows'}" aria-label="${esc(albumName)}">
        ${cover ? `<img class="music-panorama-backdrop" src="${API.musicCoverUrl(cover)}" alt="" aria-hidden="true">` : ''}
        <div class="malbum-head music-panorama-hero">
          <div class="malbum-head-info">
            <div class="music-panorama-eyebrow">Album${albumYear ? ' · '+esc(albumYear) : ''}</div>
            <h1 class="malbum-head-name">${esc(albumName)}</h1>
            <div class="malbum-head-artist">${_artists({artist:albumArtist})}</div>
            <div class="music-panorama-actions"><button class="malbum-head-play" ${tracks.length ? '' : 'disabled'}>▶ Écouter l’album</button>
            <div class="malbum-head-sub">${tracks.length} titre${tracks.length===1?'':'s'} dans ta bibliothèque</div></div>
            <div class="music-album-edition-tools" role="group" aria-label="Support et visuels de l’album"></div>
          </div>
          <div class="malbum-head-cover malbum music-album-physical" data-cv-album="${esc(key)}" ${cover ? `data-cv-track="${esc(cover)}"` : ''}>
            <div class="music-album-scene"><div class="music-vinyl-record" aria-hidden="true"><span class="music-vinyl-label">${cover ? `<img src="${API.musicCoverUrl(cover)}" alt="">` : ''}</span></div>
            <div class="malbum-cover">${cover ? `<img class="mcov" src="${API.musicCoverUrl(cover)}" alt="Pochette de l’album">` : `<div class="malbum-ph big">♪</div>`}</div></div>
          </div>
        </div>
        <section class="music-panorama-list" aria-label="Titres de l’album">
          <div class="music-panorama-list-heading"><h2>Les titres</h2><span>${tracks.length} titre${tracks.length===1?'':'s'} disponible${tracks.length===1?'':'s'}</span></div>
          <div class="mtracks">${tracks.map((t, i) => M._trackRow(t, i)).join("")}</div>
          ${tracks.length ? '' : '<p class="music-hint">Aucun titre disponible dans cet album.</p>'}
        </section></article>`;
      const view=$('view-music'),image=c.querySelector('.music-panorama-backdrop');
      let backdrop=view.querySelector(':scope > .music-album-page-backdrop');
      if(!backdrop){backdrop=document.createElement('div');backdrop.className='music-album-page-backdrop';backdrop.setAttribute('aria-hidden','true');view.prepend(backdrop);}
      backdrop.replaceChildren(...(image?[image]:[]));backdrop.hidden=!image;
      M._bindCovers(c);
      window.CvVinylAppearance?.refresh();
      c.querySelector(".malbum-head-play").addEventListener("click", () => M.play(tracks, 0));
      c.querySelectorAll(".mtrack").forEach(el => el.addEventListener("click", () => M.play(tracks, parseInt(el.dataset.i, 10))));
      M._highlightRow();
      if (autoplay) M.play(tracks, 0);
    });
  };

  M._trackRow = (t, i) => `
    <div class="mtrack" data-i="${i}" data-id="${esc(t.id)}" ${_key("Lire " + (t.title || ""))}>
      <span class="mtrack-no">${(t.track_no || i + 1)}</span>
      <div class="mtrack-cov">${M._cov(t.has_cover ? t.id : (t.cover_id || ""), t.title || t.album)}</div>
      <div class="mtrack-main"><div class="mtrack-title">${_title(t)}${t.has_lrc ? ` <span class="mtrack-lrc">paroles</span>` : ""}</div><div class="mtrack-artist">${_artists(t)}</div></div>
      <button class="mtrack-add" title="Ajouter à une playlist" onclick="event.stopPropagation();window.PlaylistPicker&&PlaylistPicker.open('${esc(t.id)}','music')">＋</button>
      <span class="mtrack-dur">${fmt(t.duration)}</span>
    </div>`;

  // Ligne de TITRE pour la recherche (pochette + titre + artiste · album)
  M._searchTrackRow = (t, i) => `
    <div class="mtrack mtrack-rich" data-i="${i}" data-id="${esc(t.id)}" ${_key("Lire " + (t.title || "") + (t.artist ? ", " + t.artist : ""))}>
      <div class="mtrack-cov">${M._cov(t.has_cover ? t.id : (t.cover_id || ""), (t.title || "") + (t.artist || ""))}</div>
      <div class="mtrack-main">
        <div class="mtrack-title">${_title(t)}${t.has_lrc ? ` <span class="mtrack-lrc">paroles</span>` : ""}</div>
        <div class="mtrack-artist">${_artists(t)}${t.album ? " · " + _album(t) : ""}</div>
      </div>
      <button class="mtrack-add" title="Ajouter à une playlist" onclick="event.stopPropagation();window.PlaylistPicker&&PlaylistPicker.open('${esc(t.id)}','music')">＋</button>
      <span class="mtrack-dur">${fmt(t.duration)}</span>
    </div>`;

  /* ── Recherche ────────────────────────────────────────────── */
  /* Le champ est celui de la barre du HAUT (contrat CS1, app.js) : sur cette page il cherche
     dans la musique — en place sur ordinateur (CV_SEARCH.music.query → _search), dans le
     panneau de recherche sur téléphone, tablette et TV (find / open, plus bas).
     M.q = requête appliquée à la page ("" si aucune) ; « Titres » en fait son filtre. */
  M.q = "";
  M._qSeq = 0;
  // Le champ du haut suit une recherche lancée par la page (palmarès, Retour…), sans la relancer
  M._sync = q => { if (typeof window.cvSearchSync === "function") window.cvSearchSync("music", q); };
  M._search = function (q) {
    q = String(q || "").trim();
    const seq = ++M._qSeq;
    M.q = (q.length >= 2 || M.tab === "songs") ? q : "";
    if (M.tab === "songs") {
      M.cat.q = q; M.cat.letter = "";
      // sous-page ouverte (artiste…) : retour au catalogue, filtré
      if ($("cat-results")) M._catReload(); else M._show("songs", true);
      return;
    }
    const c = $("music-content");
    if (!q || q.length < 2) { M._show(M.tab, true); return; }
    M._curThunk = (qq => () => { M._sync(qq); M._search(qq); })(q);
    API.musicSearch(q).then(r => {
      if (seq !== M._qSeq) return;       // une frappe plus récente (ou un onglet) a pris la main
      r = r || { tracks: [], artists: [], albums: [] };
      let html = "";
      if (r.artists.length) html += `<h3 class="music-h3">Artistes</h3><div class="martist-list">${r.artists.map(a => `
        <div class="martist" data-name="${esc(a.name)}" ${_entityAttrs(a,"artist")}><div class="martist-av">${M._artistImg(a.name, a.cover_id)}</div>
        <div class="martist-info"><div class="martist-name">${esc(a.name)}</div><div class="martist-sub">${a.tracks} titres</div></div></div>`).join("")}</div>`;
      if (r.albums.length) html += `<h3 class="music-h3">Albums</h3><div class="music-grid">${r.albums.map(M._albumCard).join("")}</div>`;
      if (r.tracks.length) html += `<h3 class="music-h3">Titres</h3><div class="mtracks">${r.tracks.map((t, i) => M._searchTrackRow(t, i)).join("")}</div>`;
      if (!html) html = `<div class="music-hint">Aucun résultat pour « ${esc(q)} ».</div>`;
      c.innerHTML = html;
      M._bindCovers(c);
      c.querySelectorAll(".martist").forEach(el => el.addEventListener("click", () => M._openArtist(el.dataset.name)));
      M._bindAlbumCards(c, r.albums);
      c.querySelectorAll(".mtrack").forEach(el => el.addEventListener("click", () => M.play(r.tracks, parseInt(el.dataset.i, 10))));
    });
  };
  /* Fournisseur de la recherche contextuelle (contrat CS1) : section et puce « Musique » du
     panneau (artistes en cercles, titres en rangées), filtrage en place sur ordinateur. */
  const _found = { tracks: [], byId: new Map() };     // titres du dernier find() : open() les joue en file
  (window.CV_SEARCH = window.CV_SEARCH || {}).music = {
    label: "Musique",
    placeholder: "Rechercher un titre, un artiste, un album…",
    query(q, opts) {
      q = String(q || "").trim();
      clearTimeout(M._qT);
      M._qT = setTimeout(() => {
        const want = (q.length >= 2 || M.tab === "songs") ? q : "";
        if (want !== M.q) M._search(want);
      }, (opts && opts.now) || !q ? 0 : 220);
    },
    value() { return M.q; },
    find(q, n) {
      n = n || 12;
      return API.musicSearch(q).then(r => {
        r = r || {};
        const tracks = (r.tracks || []).slice(0, n);
        if (_found.byId.size > 2000) _found.byId.clear();
        _found.tracks = tracks;
        tracks.forEach(t => _found.byId.set(String(t.id), t));
        return (r.artists || []).slice(0, n > 12 ? 8 : 3).map(a => ({
          id: "a:" + a.name, title: a.name, sub: `${a.tracks || 0} titre${(a.tracks || 0) > 1 ? "s" : ""}`,
          img: API.musicArtistImg ? API.musicArtistImg(a.name) : "", shape: "round",
        })).concat(tracks.map((t, i) => ({
          id: "t:" + t.id, title: t.title || "", sub: [t.artist, t.album].filter(Boolean).join(" · "),
          img: _tcov(t) ? API.musicCoverUrl(_tcov(t)) : "", shape: "square", badge: t.duration ? fmt(t.duration) : "",
          album: t.album || "", artist: t.artist || "", artistName: t.primary_artist || t.album_artist || String(t.artist || '').split(',')[0], rank:i+1,
        })));
      });
    },
    open(id) {
      id = String(id || "");
      if (id.indexOf("a:") === 0) {                  // artiste : sa page, dans la section Musique
        const name = id.slice(2);
        if (window.App && App.view !== "music" && typeof setView === "function") { setView("music"); setTimeout(() => M._openArtist(name), 300); }
        else M._openArtist(name);
        return;
      }
      this.play(id);
    },
    isPlaying(id) { return String(M.track?.id) === String(id).replace(/^t:/, '') && !!M.audio && !M.audio.paused && !M.audio.ended; },
    toggle(id) { if (String(M.track?.id) === String(id).replace(/^t:/, '') && M.audio) M.toggle(); else this.play(id); },
    play(id) {
      if (!M.inited) { M._wire(); M.inited = true; }  // lecteur prêt même sans être passé par la page
      const tid = String(id || '').replace(/^t:/, "");
      if (String(M.track?.id) === tid && M.audio) { if (M.audio.paused) M.toggle(); return; }
      const i = _found.tracks.findIndex(t => String(t.id) === tid);
      if (i >= 0) M.play(_found.tracks, i);
      else { const t = _found.byId.get(tid); if (t) M.play([t], 0); }
    },
  };

  /* ── Lecture ──────────────────────────────────────────────── */
  /* JAM (écoute à plusieurs) : quand une session est active, le lecteur n'est plus
     maître de sa file — c'est le serveur. Toute commande part au Jam, revient à tout
     le monde, et Jam.apply() rappelle _load(). Renvoie null hors session (ou pendant
     que le Jam applique un état, pour ne pas boucler). */
  M._jam = function () {
    return (window.Jam && Jam.active && !Jam._applying) ? window.Jam : null;
  };

  // Every user-facing position control follows the same transport, including Jam.
  M.seek = function (time) {
    const a=M.audio,duration=a?.duration;
    time=Number(time);
    if(!Number.isFinite(duration)||duration<=0||!Number.isFinite(time))return false;
    time=Math.max(0,Math.min(duration,time));
    const jam=M._jam();
    if(jam)return jam.control("seek",Math.round(time*1000));
    a.currentTime=time;
    M._msPosition();
    return true;
  };

  M.play = function (queue, i) {
    const j = M._jam();
    if (j) { j.setQueue(queue, i); return; }   // → tout le monde écoute ça
    M.queue = queue.slice(); M.qi = i; M._load(queue[i]);
  };

  M._load = function (t) {
    if (!t) return;
    M.track = t;
    M.audio.src = API.musicStreamUrl(t.id);
    M.audio.play().catch(() => {});
    $("music-bar").classList.remove("hidden");
    document.body.classList.add("has-music-bar");
    const cov = t.has_cover ? t.id : (M.track.cover_id || t.id);
    $("mbar-cover").src = API.musicCoverUrl(cov);
    $("mbar-title").textContent = t.title || "";
    $("mbar-artist").textContent = t.artist || "";
    M._updateMediaSession(t);   // pochette + titre dans l'overlay média Windows
    M._loadLyrics(t);
    M._highlightRow();
    M._fsRender();
    if (t.id) API.musicPlayed(t.id).catch(() => {});
    M._maybeRadio();          // RADIO INFINIE : pré-charge la suite quand on approche de la fin
  };

  M.toggle = function () {
    const j = M._jam();
    if (j) { j.control(M.audio.paused ? "play" : "pause"); return; }  // pause pour tous
    if (M.audio.paused) M.audio.play(); else M.audio.pause();
  };

  /* ── RADIO INFINIE (continuation) : étend la file avec des titres similaires ── */
  M._maybeRadio = function () {
    if (M._radioOff || M._radioLoading || !M.queue.length || M.qi < 0) return;
    // En Jam, un SEUL appareil prolonge la file (l'hôte) — sinon chacun ajouterait sa
    // propre suite et la file partagée doublerait à chaque tour.
    if (window.Jam && Jam.active && !Jam.isHost) return;
    if (M.queue.length - M.qi > 3) return;       // encore assez de titres devant
    M._extendRadio();
  };
  M._extendRadio = function (cb) {
    const seed = M.track || M.queue[M.qi];
    if (M._radioLoading || !seed || !seed.id) { if (cb) cb(); return; }
    M._radioLoading = true;
    const exclude = M.queue.slice(-40).map(x => x.id);
    API.musicRadio(seed.id, exclude, 12).then(tr => {
      M._radioLoading = false;
      // JAM : la suite ne va pas dans MA file mais dans la file PARTAGÉE (le serveur la
      // renvoie à tout le monde). L'appel est asynchrone → on rappelle cb ensuite.
      if (window.Jam && Jam.active && Jam.isHost && (tr || []).length) {
        Jam.add(tr, "end").then(() => { if (cb) cb(); }).catch(() => { if (cb) cb(); });
        return;
      }
      const have = new Set(M.queue.map(x => x.id));
      (tr || []).forEach(x => { if (x.id && !have.has(x.id)) { x._radio = true; M.queue.push(x); have.add(x.id); } });
      if (M._fsOpen && M._fsOpen() && M.fsTab === "queue") M._fsRenderQueue();
      if (cb) cb();
    }).catch(() => { M._radioLoading = false; if (cb) cb(); });
  };
  // Aléatoire INTELLIGENT = VARIÉTÉ : évite de rejouer un artiste entendu
  // récemment (fini « toujours le même chanteur »), avec du vrai hasard.
  M._smartShuffleNext = function () {
    const recentArts = new Set();
    for (let i = Math.max(0, M.qi - 6); i <= M.qi; i++) {
      const t = M.queue[i]; if (t && t.artist) recentArts.add(t.artist.toLowerCase());
    }
    let best = -1, bs = -Infinity;
    for (let i = 0; i < M.queue.length; i++) {
      if (i === M.qi) continue;
      const c = M.queue[i]; let s = Math.random() * 10;
      if (c.artist && recentArts.has(c.artist.toLowerCase())) s -= 12;   // pénalise l'artiste récent
      if (s > bs) { bs = s; best = i; }
    }
    return best < 0 ? M.qi : best;
  };

  M.next = function (auto) {
    if (M.repeat === 2 && auto) { M.audio.currentTime = 0; M.audio.play(); return; }
    const j = M._jam();
    if (j) {
      // Fin de titre : seul l'hôte enchaîne (et prolonge la file si besoin) — sinon les
      // deux appareils passeraient au suivant et on sauterait un titre sur deux.
      if (auto && !j.isHost) return;
      if (M.qi + 1 >= M.queue.length && !M._radioOff) {
        M._extendRadio(() => j.control("next"));    // la file partagée s'allonge d'abord
      } else {
        j.control("next");
      }
      return;
    }
    if (!M.queue.length) return;
    // apprentissage : skip rapide (manuel, avant 30%) = signal négatif
    if (!auto && M.track && M.track.id && M.audio.duration && M.audio.currentTime < M.audio.duration * 0.3) {
      API.musicFeedback(M.track.id, "skip").catch(() => {});
    }
    let n = M.shuffle ? M._smartShuffleNext() : M.qi + 1;
    if (n >= M.queue.length) {
      if (M.repeat === 1) { n = 0; }
      else if (!M._radioOff) {     // radio : on étend la file puis on avance (ne s'arrête jamais)
        M._extendRadio(() => { if (M.qi + 1 < M.queue.length) { M.qi += 1; M._load(M.queue[M.qi]); } else M.audio.pause(); });
        return;
      } else { M.audio.pause(); return; }
    }
    M.qi = n; M._load(M.queue[n]);
  };

  M.prev = function () {
    const j = M._jam();
    if (j) {
      if (M.audio.currentTime > 3) j.control("seek", 0); else j.control("prev");
      return;
    }
    if (M.audio.currentTime > 3) { M.audio.currentTime = 0; return; }
    if (!M.queue.length) return;
    M.qi = Math.max(0, M.qi - 1); M._load(M.queue[M.qi]);
  };

  M._onTime = function () {
    const a = M.audio;
    if (a.duration) {
      const r = a.currentTime / a.duration;
      const mr = $("mbar-range"); mr.value = r * 1000; mr.style.setProperty("--p", (r * 100) + "%");
      $("mbar-cur").textContent = fmt(a.currentTime);
    }
    M._syncLyrics(a.currentTime);
    M._fsTick();
    if (!M._msLast || (performance.now() - M._msLast) > 900) { M._msLast = performance.now(); M._msPosition(); }
  };

  M._setPlayIcon = function (playing) {
    const fullModal = $("fs-modal");
    if (fullModal) fullModal.dataset.playing = String(playing);
    M._updateFluid?.();
    $("music-bar").classList.toggle("is-playing",playing);
    $("mbar-play").setAttribute("aria-label",playing?"Mettre en pause":"Reprendre la lecture");
    $("mbar-play").title=playing?"Mettre en pause":"Reprendre la lecture";
    $("mbar-play").innerHTML = playing
      ? `<svg viewBox="0 0 24 24" fill="currentColor" width="22" height="22"><path d="M6 5h4v14H6zM14 5h4v14h-4z"/></svg>`
      : `<svg viewBox="0 0 24 24" fill="currentColor" width="22" height="22"><path d="M8 5v14l11-7z"/></svg>`;
    const ip = $("fs-icon-play"), ipa = $("fs-icon-pause");
    if (ip && ipa) { ip.style.display = playing ? "none" : ""; ipa.style.display = playing ? "" : "none"; }
  };

  M._highlightRow = function () {
    document.querySelectorAll(".mtrack").forEach(el =>
      el.classList.toggle("playing", M.track && el.dataset.id === M.track.id));
  };

  /* ── Paroles : synchronisées (.lrc) sinon secours non synchronisé ─────────── */
  M._loadLyrics = function (t) {
    clearTimeout(M._richLyricsTimer); M._richLyricsTimer = null;
    M.lyricAlignment = null; M.lyricPreparationPending = false; M.lyricEstimated=false;
    M.lrc = []; M.lrcIdx = -1; M.lrcSynced = false; M.lyricsStatus = "loading";
    if (M._fsOpen()) M._fsRenderLyrics();
    if (M._pipOpen()) M._pipRenderLyrics();
    $("mlyr-cover").src = API.musicCoverUrl(t.has_cover ? t.id : (t.cover_id || t.id));
    $("mlyr-title").textContent = t.title || "";
    $("mlyr-artist").textContent = t.artist || "";
    $("mbar-lyrics").classList.toggle("has", !!t.has_lrc);   // icône : possède des paroles synchro
    $("mlyr-lines").innerHTML = `<div class="mlyr-none">Recherche des paroles…</div>`;
    const reqId = (M._lyrReq = (M._lyrReq || 0) + 1);
    let signature = '', round = 0;
    const startedAt = Date.now();
    const delays = [1000,1800,3000,5000,8000,12000];
    const retryRichLyrics = (retryAfter = 0) => {
      // Local audio alignment can outlast the small community lookup. Keep the
      // usable lyrics mounted and stop polling as soon as this track changes.
      const remaining = startedAt + 10 * 60 * 1000 - Date.now();
      if (reqId !== M._lyrReq || remaining <= 0 || M._richLyricsTimer) return;
      const retryDelay = Number.isFinite(Number(retryAfter)) ? Math.min(30000, Math.max(0, Number(retryAfter) * 1000)) : 0;
      M._richLyricsTimer = setTimeout(() => {
        M._richLyricsTimer = null;
        if (reqId !== M._lyrReq || Date.now() - startedAt >= 10 * 60 * 1000) return;
        API.musicLyrics(t.id).then(apply).catch(retryRichLyrics);
      }, Math.min(remaining, Math.max(retryDelay, delays[Math.min(round++, delays.length - 1)])));
    };
    const apply = r => {
      if (reqId !== M._lyrReq) return;                       // le titre a changé entre-temps
      r = r || {};
      let lines = Array.isArray(r.lines) ? r.lines : M._parseLrc(r.lrc || "");
      if (!lines.length && r.plain) lines = r.plain.split(/\r?\n/).map(text => ({t:-1,text:(text || '').trim()})).filter(line=>line.text);
      const nextSignature = JSON.stringify([r.synced,lines]);
      if (signature !== nextSignature) {
        signature = nextSignature;
        M.lrc = lines; M.lrcIdx = -1;
        M.lrcSynced = lines.length > 0 && r.synced !== false && lines.every(line => Number.isFinite(line.t) && line.t >= 0);
        M.lyricSource = r.source || ''; M.lyricSyncLevel = r.sync_level || (M.lrcSynced ? 'line' : 'none');
        M.lyricEstimated=r.estimated===true||r.alignment==='estimated';
        if($('mlyr-title'))$('mlyr-title').title=M.lyricEstimated?'Paroles préparées localement · synchronisation estimée':'';
        M.lyricsStatus = lines.length ? 'ready' : 'empty';
        if (!lines.length) $("mlyr-lines").innerHTML = `<div class="mlyr-none">Pas de paroles pour ce titre.</div>`;
        else $("mlyr-lines").innerHTML = lines.map((line,i)=>`<div class="mlyr-line${M.lrcSynced?'':' static'}" data-i="${i}">${esc(line.text)||'♪'}</div>`).join('');
        if (M._fsOpen() && M.fsTab === 'lyrics') M._fsRenderLyrics();
        if (M._pipOpen()) M._pipRenderLyrics();
        M._syncLyrics(M.audio.currentTime);
      }
      M.lyricAlignment = r.alignment_status || null;
      const status = M.lyricAlignment;
      const retryable = status && !status.completed && ['queued','running','deferred','busy','failed','partial'].includes(status.state)
        && Number(status.retry_after) > 0 && Number(status.retry_after) <= 300;
      M.lyricPreparationPending = !!(r.rich_pending || r.alignment_pending || retryable);
      if (M.lyricPreparationPending) retryRichLyrics(status?.retry_after);
    };
    API.musicLyrics(t.id).then(apply).catch(() => {
      if (reqId !== M._lyrReq) return;
      M.lyricsStatus = "error";
      $("mlyr-lines").innerHTML = `<div class="mlyr-none">Impossible de charger les paroles. Réessaie dans un instant.</div>`;
      if (M.fsTab === "lyrics") M._fsRenderLyrics();
      if (M._pipOpen()) M._pipRenderLyrics();
    });
  };

  M._parseLrc = function (txt) {
    if (window.CvLyricsTiming) return window.CvLyricsTiming.parseLrc(txt);
    const out = [];
    txt.split(/\r?\n/).forEach(line => {
      const m = [...line.matchAll(/\[(\d+):(\d+)(?:[.:](\d+))?\]/g)];
      if (!m.length) return;
      const text = line.replace(/\[(\d+):(\d+)(?:[.:](\d+))?\]/g, "").trim();
      m.forEach(x => {
        const t = parseInt(x[1], 10) * 60 + parseInt(x[2], 10) + (x[3] ? parseInt(x[3].padEnd(3, "0").slice(0, 3), 10) / 1000 : 0);
        out.push({ t, text });
      });
    });
    out.sort((a, b) => a.t - b.t);
    return out;
  };

  M._syncLyrics = function (cur) {
    if (!M.lrc.length || !M.lrcSynced) return;
    let idx = -1;
    for (let i = 0; i < M.lrc.length; i++) { if (M.lrc[i].t <= cur + 0.25) idx = i; else break; }
    if (idx === M.lrcIdx) return;
    M.lrcIdx = idx;
    const lines = $("mlyr-lines");
    lines.querySelectorAll(".mlyr-line").forEach(el => el.classList.remove("on"));
    if (idx >= 0) {
      const el = lines.querySelector(`.mlyr-line[data-i="${idx}"]`);
      if (el) { el.classList.add("on"); if (M.lyricsOpen) el.scrollIntoView({ block: "center", behavior: "smooth" }); }
    }
  };

  M.toggleLyrics = function () {
    M.lyricsOpen = !M.lyricsOpen;
    $("music-lyrics").classList.toggle("hidden", !M.lyricsOpen);
    if (M.lyricsOpen) { M.lrcIdx = -2; M._syncLyrics(M.audio.currentTime); }
  };

  /* ── Contrôles partagés (aléatoire / répétition) ──────────────────────────── */
  M._toggleShuffle = function () { M.shuffle = !M.shuffle; M._syncCtrls(); };
  M._cycleRepeat = function () { M.repeat = (M.repeat + 1) % 3; M.audio.loop = (M.repeat === 2); M._syncCtrls(); };
  M._syncCtrls = function () {
    $("mbar-shuffle").classList.toggle("on", M.shuffle);
    $("mbar-shuffle").setAttribute("aria-pressed",String(M.shuffle));
    $("mbar-shuffle").setAttribute("aria-label",M.shuffle?"Désactiver la lecture aléatoire":"Activer la lecture aléatoire");
    const mr = $("mbar-repeat"); mr.classList.toggle("on", M.repeat > 0); mr.classList.toggle("one", M.repeat === 2);
    const repeatLabel=["Répétition désactivée","Répéter la liste de lecture","Répéter ce titre"][M.repeat];
    mr.setAttribute("aria-label",repeatLabel);mr.title=repeatLabel;mr.setAttribute("aria-pressed",String(M.repeat>0));
    const fsh = $("fs-btn-shuffle"); if (fsh) fsh.classList.toggle("active", M.shuffle);
    const fr = $("fs-btn-repeat"); if (fr) { fr.classList.toggle("active", M.repeat > 0); fr.dataset.repeatMode = M.repeat; }
  };

  /* ── MODE PLEIN ÉCRAN (façon Musicly) ─────────────────────────────────────── */
  M.fsTab = "cover"; M._visualTab = "cover"; M._fsScrolled = false;
  M._fsCover = t => API.musicCoverUrl(t && t.has_cover ? t.id : ((t && t.cover_id) || (t && t.id) || ""));

  M._lyricMotionMode = () => window.CvMusicPiPPreference?.getAnimationsEnabled?.() === false || document.documentElement.classList.contains("cv-reduce-motion") || document.body.classList.contains("no-animations")
    ? 'reduced' : window.CvMusicPiPPreference?.getLyricsMotion?.() || 'full';
  M._lyricReduced = () => M._lyricMotionMode() === 'reduced' || (M._lyricMotionMode() === 'auto' && matchMedia("(prefers-reduced-motion: reduce)").matches);
  M._updateFluid = function () {
    const mode = M._lyricMotionMode(), reduced = M._lyricReduced(), respectSystemMotion = mode === 'auto';
    document.documentElement.dataset.musicMotion = reduced ? 'reduced' : mode;
    const fullModal = $("fs-modal"); if (fullModal) { fullModal.dataset.musicMotion = mode; fullModal.dataset.reducedMotion = String(reduced); }
    if (M._pip?.doc) { const pipRoot = M._pip.doc.getElementById('pip-root'); if (pipRoot) pipRoot.dataset.musicMotion = mode; }
    if (M._lastMotionReduced !== reduced || M._lastMotionMode !== mode) {
      M._lastMotionReduced = reduced; M._lastMotionMode = mode;
      M._fsLyricsController?.setReducedMotion(reduced, respectSystemMotion);
      M._pip?.lyricsController?.setReducedMotion(reduced, respectSystemMotion);
      if (M._pip?.doc) {
        M._pip.reducedMotion = reduced;
        M._pip.doc.documentElement.classList.toggle('pip-reduce-motion', reduced);
      }
      M._lyricsMotionSync?.();
    }
    for (const fluid of [M._fsFluid, M._pip?.fluid]) {
      fluid?.setReducedMotion(reduced, respectSystemMotion); fluid?.update();
    }
  };
  M._lyricController = function (container, pip) {
    return window.CvAnimatedLyrics.mount(container, {
      ambient: !pip, compact: !!pip, reducedMotion: M._lyricReduced(), respectSystemMotion: M._lyricMotionMode() === 'auto',
      getTime: () => M.audio?.currentTime || 0,
      getDuration: () => M.audio?.duration,
      getPlaying: () => !!M.audio && !M.audio.paused && !M.audio.ended,
      getLevel: () => window.CvMusicPulse?.sample(M.audio) || 0,
      getVocalLevel: () => window.CvMusicPulse?.sampleVocal?.(M.audio) || 0,
      getPerformance: () => window.CvMusicPulse?.samplePerformance?.(M.audio),
      semanticEffects: () => window.CvMusicPiPPreference?.getWordEffectsEnabled?.() !== false,
      getAnimationsEnabled: () => window.CvMusicPiPPreference?.getAnimationsEnabled?.() !== false,
      onSeek: time => pip ? M._pipSeek(time) : M.seek(time),
    });
  };
  window.addEventListener('cv:music-pip-preference-change', () => {
    const effects = () => window.CvMusicPiPPreference?.getWordEffectsEnabled?.() !== false;
    M._fsLyricsController?.setSemanticEffects?.(effects);
    M._pip?.lyricsController?.setSemanticEffects?.(effects);
    M._updateFluid();
  });
  M._lyricsMotionSync = function () {
    if (!M.audio) return;
    if (!M._lyricAudioWired) {
      M._lyricAudioWired = true;
      M.audio.addEventListener('play', M._lyricsMotionSync);
      M.audio.addEventListener('pause', M._lyricsMotionSync);
      M.audio.addEventListener('ended', M._lyricsMotionSync);
    }
    const fullVisible = !document.hidden && M._fsOpen();
    const pipVisible = M._pipOpen() && !M._pip.doc.hidden;
    const full = fullVisible && M.fsTab === 'lyrics' ? M._fsLyricsController : null;
    const pip = pipVisible && M._pip.tab === 'lyrics' ? M._pip.lyricsController : null;
    const fluidVisible = fullVisible && !!M._fsFluid || pipVisible && !!M._pip.fluid;
    if ((full || pip || fluidVisible) && !M.audio.paused && !M.audio.ended && !M._lyricReduced()) window.CvMusicPulse?.start(M.audio);
    else window.CvMusicPulse?.stop();
    const state = {time: M.audio.currentTime, playing: !M.audio.paused && !M.audio.ended};
    full?.update(state); pip?.update(state);
  };

  M.openFull = function (tab) {
    if (!M.track) return;
    const m = $("fs-modal"); if (!m) return;
    m.classList.add("open"); m.setAttribute("aria-hidden", "false");
    document.body.style.overflow = "hidden";
    M._fsRender();
    M._fsTabSwitch(tab || M._visualTab);
  };
  M.closeFull = function () {
    M._fsSeeking=false;
    if (document.fullscreenElement) { try { document.exitFullscreen(); } catch (_) {} }
    const m = $("fs-modal"); m.classList.remove("open"); m.setAttribute("aria-hidden", "true");
    document.body.style.overflow = "";
    M._fsLyricsController?.destroy(); M._fsLyricsController = null;
    M._fsFluid?.destroy(); M._fsFluid = null;
    M._lyricsMotionSync();
  };
  M._fsOpen = () => $("fs-modal") && $("fs-modal").classList.contains("open");

  M._fsTabSwitch = function (tab) {
    tab = ["lyrics", "queue"].includes(tab) ? tab : "cover";
    if (tab !== "queue") M._visualTab = tab;
    // Sens du slide : onglet « plus à droite » → entre par la DROITE, sinon par la GAUCHE.
    const order = { cover: 0, lyrics: 1, queue: 2 };
    const dir = (order[tab] ?? 0) >= (order[M.fsTab] ?? 0) ? "fs-slide-r" : "fs-slide-l";
    M.fsTab = tab;
    $("fs-modal").dataset.lyricsView = tab === 'lyrics' ? 'spicy' : '';
    if (tab !== 'lyrics') { M._fsLyricsController?.destroy(); M._fsLyricsController = null; }
    const m = $("fs-modal");
    document.querySelectorAll(".fs-tab").forEach(t => t.classList.toggle("active", t.dataset.fstab === tab));
    m.classList.toggle("fs-mode-cover", tab === "cover");
    const ly = $("fs-lyrics-body"), q = $("fs-queue-body"), rs = $("fs-lyrics-resync");
    let target;
    if (tab === "lyrics") {
      ly.style.display = "block"; q.style.display = "none";
      M._fsRenderLyrics(); M._fsScrolled = false;
      M._fsMatchHeights();
      void ly.offsetHeight;            // calcule la mise en page AVANT le slide
      M._fsScrollLyric(true);          // centre la ligne active instantanément (pas de saut pendant le slide)
      target = ly;
    } else if (tab === "queue") {
      ly.style.display = "none"; q.style.display = "block"; rs.classList.remove("show");
      M._fsRenderQueue(); M._fsMatchHeights(); target = q;
    } else { rs.classList.remove("show"); target = document.querySelector(".fs-cover-wrap"); }
    // (re)déclenche l'animation de slide directionnel sur le contenu qui apparaît
    if (target) { target.classList.remove("fs-slide-r", "fs-slide-l"); void target.offsetWidth; target.classList.add(dir); }
    M._lyricsMotionSync();
  };

  // Le panneau droit (paroles/liste) garde la MÊME HAUTEUR que la colonne gauche
  // (pochette + infos + contrôles) → les paroles restent centrées, pas trop haut/bas.
  M._fsMatchHeights = function () {
    const left = document.querySelector(".fs-left"), right = document.querySelector(".fs-right"), body = $("fs-lyrics-body");
    if (!left || !right) return;
    if ($("fs-modal").dataset.lyricsView === 'spicy') {
      right.style.removeProperty('height');
      if (body) { body.style.paddingTop='0'; body.style.paddingBottom='0'; }
      return;
    }
    const h = left.offsetHeight;
    if (h < 120) return;
    right.style.height = h + "px";
    if (body) { const pad = M._fsLyricsController ? 0 : Math.max(50, Math.round(h / 2 - 26)); body.style.paddingTop = pad + "px"; body.style.paddingBottom = pad + "px"; }
  };

  // Shared by the full player and PiP: a shortcut can open PiP before the full view.
  M._coverAccent = function (img) {
        const cv = document.createElement("canvas"); cv.width = 48; cv.height = 48;
        const ctx = cv.getContext("2d"); ctx.drawImage(img, 0, 0, 48, 48);
        const d = ctx.getImageData(0, 0, 48, 48).data;
        let r = 0, g = 0, b = 0, n = 0;
        for (let i = 0; i < d.length; i += 4) {
          const R = d[i], G = d[i + 1], B = d[i + 2], mx = Math.max(R, G, B), mn = Math.min(R, G, B);
          if (mx < 40 || (mx - mn) < 28) continue;      // ignore sombre/gris
          r += R; g += G; b += B; n++;
        }
        if (!n) { for (let i = 0; i < d.length; i += 4) { r += d[i]; g += d[i + 1]; b += d[i + 2]; n++; } }
        r /= n; g /= n; b /= n;
        const mx = Math.max(r, g, b); if (!mx) return "";
        const k = 205 / mx;  // éclaircit en gardant la teinte
        return `rgb(${Math.round(r * k)},${Math.round(g * k)},${Math.round(b * k)})`;
  };
  // Couleur DOMINANTE de la pochette → barre de progression & accents dynamiques.
  M._fsExtractColor = function () {
    const img = $("fs-cover-img"), m = $("fs-modal");
    if (!img || !img.src || img.style.display === "none") { m.style.removeProperty("--fs-accent"); return; }
    const run = () => {
      try {
        const col = M._coverAccent(img); if (!col) return;
        m.style.setProperty("--fs-accent", col);
        document.documentElement.style.setProperty("--music-accent", col);  // pour le mini-bandeau
      } catch (e) { m.style.removeProperty("--fs-accent"); }
    };
    if (img.complete && img.naturalWidth) run();
    else img.onload = run;
  };

  M._fsRender = function () {
    if (!M._fsOpen() && !M.track) return;
    const t = M.track || {};
    const fullModal = $("fs-modal");
    fullModal.dataset.playing = String(!!M.audio && !M.audio.paused);
    fullModal.dataset.ambientVisible = String(!document.hidden);
    fullModal.dataset.reducedMotion = String(M._lyricReduced());
    const ti = $("fs-song-title"); if (!ti) return;
    ti.textContent = t.title || "—";
    $("fs-song-artist").textContent = t.artist || "—";
    $("fs-song-album").textContent = t.album || "";
    if (window.MusicInsights) MusicInsights.current(t);
    const url = M._fsCover(t);
    const img = $("fs-cover-img"), ph = $("fs-cover-ph");
    if (url) { img.src = url; img.style.display = ""; ph.style.display = "none"; }
    else { img.style.display = "none"; ph.style.display = ""; }
    $("fs-bg").style.backgroundImage = url ? `url("${url}")` : "none";
    if (M._fsOpen() && window.CvMusicFluid) {
      if (!M._fsFluid) M._fsFluid = window.CvMusicFluid.mount($("fs-bg"), {
        getPlaying:()=>!!M.audio&&!M.audio.paused, getActive:()=>M._fsOpen(),
        getLevel:()=>window.CvMusicPulse?.sample(M.audio)||0, reducedMotion:M._lyricReduced(), respectSystemMotion:M._lyricMotionMode()==='auto', maxSize:512,
      });
      M._fsFluid.setCover(url); M._updateFluid();
    }
    M._fsExtractColor();
    // Cœur = état SERVEUR du compte (window.MusicLikes, réaligné par app.js sur
    // /api/music/liked-ids — cache-11) ; plus de clé locale partagée entre comptes.
    const liked = !!t.id && M._isLiked(t.id);
    $("fs-like-btn").classList.toggle("active", liked);
    $("fs-vol-fill").style.width = (M.audio.volume * 100) + "%";
    M._fsVolIcon();
    M._syncCtrls();
    if (M.fsTab === "lyrics") M._fsRenderLyrics();
    if (M.fsTab === "queue") M._fsRenderQueue();
  };

  M._fsTick = function () {
    if (!M._fsOpen()) return;
    const reduced = String(M._lyricReduced()), modal = $("fs-modal");
    if (modal.dataset.reducedMotion !== reduced) modal.dataset.reducedMotion = reduced;
    M._updateFluid();
    const a = M.audio;
    if (a.duration) {
      const r = a.currentTime / a.duration;
      if (!M._fsSeeking) {
        $("fs-seek-fill").style.width = (r * 100) + "%";
        $("fs-seek-knob").style.left = (r * 100) + "%";
        $("fs-seek-input").value = r;
        $("fs-t-cur").textContent = fmt(a.currentTime);
      }
      $("fs-t-tot").textContent = fmt(a.duration);
    }
    if (M.fsTab === "lyrics") M._fsSyncLyrics();
  };

  M._fsRenderLyrics = function () {
    const body = $("fs-lyrics-body");
    body.title=M.lyricEstimated?'Paroles préparées localement · synchronisation estimée':'';
    M._fsLyricsController?.destroy(); M._fsLyricsController = null;
    body.classList.remove('has-animated-lyrics'); body.onscroll = null;
    if (!M.lrc || !M.lrc.length) { body.innerHTML = `<p class="fs-empty-msg">${M.lyricsStatus === 'loading' ? 'Recherche des paroles…' : 'Pas de paroles pour ce titre'}</p>`; M._lyricsMotionSync(); return; }
    if (window.CvAnimatedLyrics && M._fsOpen() && M.fsTab === 'lyrics') {
      body.replaceChildren(); body.classList.add('has-animated-lyrics');
      M._fsLyricsController = M._lyricController(body, false);
      M._fsLyricsController.setLyrics(M.lrc, M.lrcSynced);
      M._fsLyricsController.setCover(M._fsCover(M.track));
      $("fs-lyrics-resync").classList.remove('show');
      M._fsMatchHeights(); M._lyricsMotionSync(); return;
    }
    body.innerHTML = M.lrc.map((l, i) => `<div class="fs-lyric-line${M.lrcSynced ? "" : " static"}" data-i="${i}">${esc(l.text) || "♪"}</div>`).join("");
    M._fsActiveLrc = -1;
    if (M.lrcSynced) body.querySelectorAll(".fs-lyric-line").forEach(el => el.addEventListener("click", () => {
      const t = M.lrc[+el.dataset.i]; if (t && M.audio.duration) M.seek(t.t);
    }));
    // onscroll : ignore le défilement AUTOMATIQUE (sinon il se croit « manuel »).
    body.onscroll = () => { if (M._fsAutoScroll) return; M._fsScrolled = true; $("fs-lyrics-resync").classList.add("show"); };
  };
  M._fsSyncLyrics = function () {
    if (M._fsLyricsController) { M._fsLyricsController.update({time:M.audio.currentTime,playing:!M.audio.paused}); return; }
    if (!M.lrc || !M.lrc.length || !M.lrcSynced) return;
    const cur = M.audio.currentTime;
    let idx = -1;
    for (let i = 0; i < M.lrc.length; i++) { if (cur >= M.lrc[i].t) idx = i; else break; }
    if (idx === M._fsActiveLrc) return;
    M._fsActiveLrc = idx;
    $("fs-lyrics-body").querySelectorAll(".fs-lyric-line").forEach(el => el.classList.toggle("active", +el.dataset.i === idx));
    if (!M._fsScrolled) M._fsScrollLyric();
  };
  M._fsScrollLyric = function (instant) {
    if (M._fsLyricsController) { M._fsLyricsController.follow(); return; }
    const body = $("fs-lyrics-body");
    const el = body.querySelector(".fs-lyric-line.active");
    if (!el) return;
    M._fsAutoScroll = true;                              // marque ce scroll comme AUTO
    // On scrolle UNIQUEMENT le corps des paroles (pas scrollIntoView qui remonterait
    // aussi le conteneur parent → tout le layout décalait vers le haut).
    const bRect = body.getBoundingClientRect(), eRect = el.getBoundingClientRect();
    const delta = (eRect.top + eRect.height / 2) - (bRect.top + bRect.height / 2);
    body.scrollTo({ top: body.scrollTop + delta, behavior: instant ? "auto" : "smooth" });
    clearTimeout(M._fsAutoT); M._fsAutoT = setTimeout(() => { M._fsAutoScroll = false; }, 800);
  };

  /* « À SUIVRE » complet : En lecture (grande carte + equalizer)
     (ambiance en cours + compte à rebours du changement), en-tête avec total
     (n titres · durée) + Vider, lignes numérotées avec badge source (Radio)
     et bouton ✕ retirer. */
  M._fsRenderQueue = function () {
    const body = $("fs-queue-body");
    const after = M.queue.map((_, i) => i).filter(i => i > M.qi);
    const totalS = after.reduce((a, i) => a + (M.queue[i].duration || 0), 0);
    const mins = Math.round(totalS / 60);
    let html = `<div class="fs-queue-section">En lecture</div>${M._fsQueueItem(M.qi, true)}`;
    html += `<div class="fs-queue-section fs-queue-head">
      <span>À suivre${after.length ? ` · ${after.length} titre${after.length > 1 ? "s" : ""}${mins ? ` · ${mins} min` : ""}` : ""}</span>
      ${after.length ? `<button class="fs-q-clear" id="fs-q-clear">Vider</button>` : ""}</div>`;
    html += after.length ? after.map(i => M._fsQueueItem(i)).join("")
      : `<p class="fs-empty-msg" style="margin-top:20px">Fin de la file — la radio prendra le relais.</p>`;
    body.innerHTML = html;
    body.querySelectorAll(".fs-queue-item").forEach(el => el.addEventListener("click", () => {
      const j = M._jam();
      if (j) { j.goto(+el.dataset.i); return; }   // en Jam : tout le monde saute sur ce titre
      M.play(M.queue, +el.dataset.i); M._fsRenderQueue();
    }));
    body.querySelectorAll(".fs-q-x").forEach(el => el.addEventListener("click", (ev) => {
      ev.stopPropagation();
      const i = +el.dataset.i;
      const j = M._jam();
      if (j) { j.remove(i); return; }
      M.queue.splice(i, 1); if (i < M.qi) M.qi -= 1;
      M._fsRenderQueue();
    }));
    const cl = $("fs-q-clear");
    if (cl) cl.addEventListener("click", (ev) => {
      ev.stopPropagation();
      const j = M._jam();
      if (j) { j.clear(); return; }              // file partagée → vidée pour tout le monde
      M.queue = M.queue.slice(0, M.qi + 1);
      M._fsRenderQueue();
    });
  };
  M._fsQueueItem = function (i, now) {
    const s = M.queue[i]; if (!s) return "";
    const url = M._fsCover(s);
    // En Jam, on voit QUI a mis quoi (c'est la moitié du plaisir).
    const jamOn = window.Jam && Jam.active;
    const src = (jamOn && s.by) ? `<span class="fs-q-src by">${esc(s.by)}</span>`
      : (s._radio ? `<span class="fs-q-src">Radio</span>` : "");
    return `<div class="fs-queue-item ${i === M.qi ? "playing" : ""}${now ? " fs-q-now" : ""}" data-i="${i}">
      ${now ? "" : `<span class="fs-q-idx">${i - M.qi}</span>`}
      <div class="fs-q-cover">${url ? `<img loading="lazy" src="${url}">` : "♪"}${now ? `<span class="fs-q-eq"><i></i><i></i><i></i></span>` : ""}</div>
      <div class="fs-q-info"><span class="fs-q-title">${_title(s)}</span><span class="fs-q-artist">${_artists(s)}</span></div>
      ${src}
      <span class="fs-q-dur">${s.duration ? fmt(s.duration) : ""}</span>
      ${now ? "" : `<button class="fs-q-x" data-i="${i}" title="Retirer de la file">✕</button>`}</div>`;
  };

  M._fsVolIcon = function () {
    const off = M.audio.muted || M.audio.volume === 0;
    const on = $("fs-vol-icon-on"), o = $("fs-vol-icon-off");
    if (on && o) { on.style.display = off ? "none" : ""; o.style.display = off ? "" : "none"; }
  };
  M._syncVolume = function () {
    if (!M.audio) return;
    const muted=M.audio.muted || M.audio.volume===0,percent=muted?0:Math.round(M.audio.volume*100);
    const range=$("mbar-vol"),button=$("mbar-volume-btn"),label=$("mbar-volume-label");
    if(range){range.value=percent;range.style.setProperty("--p",percent+"%");range.setAttribute("aria-valuetext",percent+" %");}
    if(label)label.textContent=percent+"%";
    if(button){
      button.setAttribute("aria-pressed",String(muted));button.setAttribute("aria-label",muted?"Rétablir le son":"Couper le son");button.title=muted?"Rétablir le son":"Volume : "+percent+" % · couper le son";
      button.innerHTML=`<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="m11 5-5 4H3v6h3l5 4z"/><path d="${muted?"m16 9 6 6m0-6-6 6":"M15 8a6 6 0 0 1 0 8M18 5a10 10 0 0 1 0 14"}"/></svg>`;
    }
    if($("fs-vol-input"))$("fs-vol-input").value=percent/100;
    if($("fs-vol-fill"))$("fs-vol-fill").style.width=percent+"%";
    M._fsVolIcon();
  };

  M._fsBrowserFull = function () {
    const el = $("fs-modal");
    if (!document.fullscreenElement) { (el.requestFullscreen || el.webkitRequestFullscreen || (() => {})).call(el); }
    else { (document.exitFullscreen || (() => {})).call(document); }
  };

  // ── PICTURE-IN-PICTURE complet (mini-lecteur flottant synchronisé) ─────────
  // 3 méthodes enchaînées : Document PiP (fenêtre native) → fenêtre pop-out (HTTP) → canvas.
  M._pip = { win: null, isPopup: false, doc: null, tab: "cover", timer: null, lastId: null, lyricIdx: null, follow: true, cv: null, cvVideo: null, cvRaf: null };
  M._pipAbs = u => (u && u.startsWith("/")) ? (location.origin + u) : u;
  M._pipCover = () => { const t = M.track; if (!t) return ""; return M._pipAbs(API.musicCoverUrl(t.has_cover ? t.id : (t.cover_id || t.id))); };
  M._pipOpen = () => !!(M._pip.win && !M._pip.win.closed);

  M._fsPiP = function () {
    if (M._pip.win && M._pip.win.closed) M._pip.win = null;
    if(!window.CvMusicPiPThemes){if(typeof toast==='function')toast('Recharge l’application pour charger le mini-lecteur.','info');return;}
    // fermer si déjà ouvert
    if (M._pipOpen()) { try { M._pip.win.close(); } catch (_) {} M._pipClosed(); return; }
    if (document.pictureInPictureElement) { document.exitPictureInPicture().catch(() => {}).finally(M._pipState); return; }
    // Windows app: a native floating window also works over the home server's HTTP address.
    if (window.cinevaultDesktop && M._pipPopup()) { M._pipState(); return; }
    // 1) Document PiP (contexte sécurisé)
    if (window.documentPictureInPicture && window.documentPictureInPicture.requestWindow) {
      window.documentPictureInPicture.requestWindow({ width: 380, height: 580 }).then(win => {
        M._pip.win = win; M._pip.isPopup = false; M._pip.doc = win.document;
        M._pipBuild(win); win.addEventListener("pagehide", () => {if(M._pip.win===win)M._pipClosed();}); M._pipState();
      }).catch(() => { if (!M._pipPopup()) M._pipCanvasStart(); else M._pipState(); });
      return;
    }
    // 2) pop-out (marche en HTTP LAN)
    if (M._pipPopup()) { M._pipState(); return; }
    // 3) canvas
    M._pipCanvasStart();
  };

  M._pipPopup = function () {
    const w = 380, h = 580, left = Math.max(0, screen.availWidth - w - 30);
    const win = window.open("", "cvMusicPiP", `width=${w},height=${h},left=${left},top=60,menubar=no,toolbar=no,location=no,status=no,resizable=yes`);
    if (!win) return false;
    M._pip.win = win; M._pip.isPopup = true; M._pip.doc = win.document;
    win.document.open();
    win.document.write('<!DOCTYPE html><html lang="fr"><head><meta charset="utf-8"><title>CinéVault — Mini</title></head><body></body></html>');
    win.document.close();
    M._pipBuild(win);
    const closed=()=>{if(M._pip.win===win)M._pipClosed();};
    win.addEventListener("beforeunload",closed);win.addEventListener("pagehide",closed);
    return true;
  };

  M._pipBuild = function (win) {
    if (window.cinevaultDesktop) win.document.documentElement.classList.add("pip-desktop");
    const doc = win.document;doc.documentElement.lang='fr';
    const st = doc.createElement("style"); st.id='cv-music-pip-styles';st.textContent = M._pipCSS(); doc.head.appendChild(st);
    const layoutSource = document.getElementById('cv-music-lyrics-layout');
    const layoutStyle = doc.createElement('link'); layoutStyle.rel='stylesheet';
    layoutStyle.href=layoutSource?.href || M._pipAbs('/static/css/music-lyrics-view.css?v=20261015fix10');
    doc.head.appendChild(layoutStyle);
    if (window.CvAnimatedLyrics) {
      const lyricsStyle = doc.createElement('style'); lyricsStyle.id='cv-animated-lyrics-styles';
      lyricsStyle.textContent = window.CvAnimatedLyrics.css(); doc.head.appendChild(lyricsStyle);
    }
    const root = doc.createElement("div"); root.style.height = "100%"; root.innerHTML = M._pipHTML(); doc.body.appendChild(root);
    window.CvVinylAppearance?.observe(doc);
    if (window.CvMusicFluid) M._pip.fluid = window.CvMusicFluid.mount(doc.getElementById('pip-bg'), {
      getPlaying:()=>!!M.audio&&!M.audio.paused, getActive:()=>M._pipOpen()&&M._pip.doc===doc,
      getLevel:()=>window.CvMusicPulse?.sample(M.audio)||0, reducedMotion:M._lyricReduced(), respectSystemMotion:M._lyricMotionMode()==='auto', maxSize:384,
    });
    M._pipApplyTheme();M._pipAttach(win);
    doc.addEventListener('visibilitychange', M._lyricsMotionSync);
    M._pipPreferenceUnsubscribe?.();
    M._pipPreferenceUnsubscribe=window.CvMusicPiPPreference?.subscribe(()=>M._pipApplyTheme());
    M._pip.lastId = null;
    M._pip.lyrics = null; M._pip.lyricsStatus = null;
    M._pipSetTab(M._visualTab);
    M._pipRender(); M._pipTick();
    clearInterval(M._pip.timer); M._pip.timer = setInterval(M._pipTick, 250);
  };

  // Preview and actual PiP share one component, including its three theme layouts.
  M._pipHTML = () => window.CvMusicPiPThemes.html();
  M._pipCSS = () => window.CvMusicPiPThemes.css();
  M._pipTheme = () => window.CvMusicPiPThemes.normalize(window.CvMusicPiPPreference?.get());
  M._pipApplyTheme = function () {
    const d=M._pip.doc;if(!d||!window.CvMusicPiPThemes)return;
    M._pip.ringDragging=false;
    d.getElementById('pip-root').dataset.scrubbing='false';
    window.CvMusicPiPThemes.apply(d,M._pipTheme(),window.CvMusicPiPPreference?.getColorMode?.()||'dark',window.CvMusicPiPPreference?.getLyricsMotion?.()||'full');
    d.getElementById('pip-root').dataset.musicMotion=M._lyricMotionMode();
    d.documentElement.classList.toggle('pip-reduce-motion',M._lyricReduced());
    if(M._pip.tab==='lyrics'&&M._pip.follow)M._pip.win.requestAnimationFrame(()=>M._pipSyncLyrics(true));
  };

  M._pipAttach = function (win) {
    const d = win.document, $$ = id => d.getElementById(id);
    $$("pip-tab-cover").onclick = () => M._pipSetTab("cover");
    $$("pip-tab-lyrics").onclick = () => M._pipSetTab("lyrics");
    $$("pip-tab-queue").onclick = () => M._pipSetTab(M._pip.tab === "queue" ? M._pip.returnTab||"cover" : "queue");
    const appearanceButton=$$('pip-appearance-btn'),appearance=$$('pip-appearance-panel');
    const setAppearance=(open,focus=false)=>{
      appearance.hidden=!open;appearanceButton.setAttribute('aria-expanded',String(open));
      if(open){setVolumeOpen(false);appearance.querySelector('[data-pip-theme][aria-pressed="true"]')?.focus({preventScroll:true});}
      else if(focus)appearanceButton.focus({preventScroll:true});
    };
    appearanceButton.onclick=()=>setAppearance(appearance.hidden);
    $$('pip-appearance-close').onclick=()=>setAppearance(false,true);
    appearance.addEventListener('click',e=>{
      const theme=e.target.closest('[data-pip-theme]'),mode=e.target.closest('[data-pip-color-mode]'),motion=e.target.closest('[data-pip-lyrics-motion]');
      if(theme)window.CvMusicPiPPreference?.set(theme.dataset.pipTheme);
      if(mode)window.CvMusicPiPPreference?.setColorMode(mode.dataset.pipColorMode);
      if(motion)window.CvMusicPiPPreference?.setLyricsMotion(motion.dataset.pipLyricsMotion);
      M._pipApplyTheme();
    });
    d.addEventListener('click',e=>{
      const action=e.target.closest('[data-pip-action]')?.dataset.pipAction;
      if(action==='shuffle'){M._toggleShuffle();M._pipTick();}
    });
    $$("pip-queue-list").onclick = e => { const row=e.target.closest("[data-pip-queue]");if(row){const i=+row.dataset.pipQueue;if(M.queue[i])M.play(M.queue,i);M._pipTick();} };
    $$("pip-close").onclick = () => win.close();
    $$("pip-play").onclick = () => M.toggle();
    $$("pip-prev").onclick = () => M.prev();
    $$("pip-next").onclick = () => M.next();
    const seek = $$("pip-seek");
    seek.addEventListener("input", e => { if (Number.isFinite(M.audio.duration) && M.audio.duration > 0) M._pipSeek(e.target.value * M.audio.duration); });
    const ring=$$('pip-vinyl-ring');
    if(ring){
      const point=e=>{
        const r=ring.getBoundingClientRect(),x=e.clientX-r.left-r.width/2,y=e.clientY-r.top-r.height/2;
        return Math.atan2(y,x);
      };
      const paint=()=>{
        M._pip.ringFrame=null;if(!M._pip.ringDragging)return;
        const r=M._pip.ringRatio,duration=M.audio.duration,root=$$('pip-root');
        root.style.setProperty('--pip-progress',String(r));root.style.setProperty('--pip-scrub-angle',M._pip.scrubAngle+'deg');
        seek.value=r;seek.style.setProperty('--p',(r*100)+'%');
        $$('pip-cur').textContent=fmt(r*duration);
        ring.setAttribute('aria-valuenow',String(r*duration));ring.setAttribute('aria-valuetext',fmt(r*duration)+' sur '+fmt(duration));
      };
      const move=e=>{
        const angle=point(e);let delta=angle-M._pip.ringAngle;
        if(delta>Math.PI)delta-=Math.PI*2;else if(delta<-Math.PI)delta+=Math.PI*2;
        M._pip.ringAngle=angle;M._pip.scrubAngle+=delta*180/Math.PI;
        M._pip.ringRatio=Math.max(0,Math.min(1,M._pip.ringRatio+delta/(Math.PI*2)));
        if(!M._pip.ringFrame)M._pip.ringFrame=win.requestAnimationFrame(paint);
      };
      ring.addEventListener('pointerdown',e=>{
        if(e.button!==0||!(M.audio.duration>0))return;
        const r=ring.getBoundingClientRect();
        if(Math.hypot(e.clientX-r.left-r.width/2,e.clientY-r.top-r.height/2)<Math.min(r.width,r.height)*.32)return;
        e.preventDefault();ring.focus({preventScroll:true});
        ring.setPointerCapture?.(e.pointerId);M._pip.ringDragging=true;M._pip.ringAngle=point(e);
        M._pip.ringRatio=Math.max(0,Math.min(1,M.audio.currentTime/M.audio.duration));
        M._pip.scrubAngle=M._pip.scrubAngle||0;$$('pip-root').dataset.scrubbing='true';paint();
      });
      ring.addEventListener('pointermove',e=>{if(M._pip.ringDragging)move(e);});
      ring.addEventListener('pointerup',e=>{if(M._pip.ringDragging){move(e);paint();const target=M._pip.ringRatio*M.audio.duration;M._pip.ringDragging=false;$$('pip-root').dataset.scrubbing='false';M._pipSeek(target);}});
      const cancel=()=>{M._pip.ringDragging=false;$$('pip-root').dataset.scrubbing='false';M._pipTick();};
      ring.addEventListener('pointercancel',cancel);ring.addEventListener('lostpointercapture',cancel);
      ring.addEventListener('keydown',e=>{
        if(!['ArrowLeft','ArrowRight','ArrowDown','ArrowUp','Home','End'].includes(e.key))return;
        e.preventDefault();const duration=M.audio.duration;if(!(duration>0))return;
        const target=e.key==='Home'?0:e.key==='End'?duration:M.audio.currentTime+(['ArrowLeft','ArrowDown'].includes(e.key)?-5:5);
        M._pipSeek(Math.max(0,Math.min(duration,target)));
      });
    }
    $$("pip-volume").addEventListener("input", e => {
      const volume = $("fs-vol-input");
      volume.value = Math.max(0,Math.min(1,+e.target.value)); volume.dispatchEvent(new Event("input"));
      M._pipTick();
    });
    const volumeButton = $$("pip-volume-btn"), volumePopover = $$("pip-volume-popover");
    const setVolumeOpen = (open, restoreFocus = false) => {
      volumePopover.hidden = !open;
      volumeButton.setAttribute("aria-expanded", String(open));
      if (open) $$("pip-volume").focus({preventScroll:true});
      if (restoreFocus) volumeButton.focus({preventScroll:true});
    };
    volumeButton.onclick = () => setVolumeOpen(volumePopover.hidden);
    win.addEventListener("blur", () => setVolumeOpen(false));
    d.addEventListener("pointerdown", e => {
      if (!volumePopover.hidden && !e.target.closest(".pip-volume-row")) setVolumeOpen(false);
      if(!appearance.hidden&&!e.target.closest('#pip-appearance-panel,#pip-appearance-btn'))setAppearance(false);
    });
    d.addEventListener("focusin", e => {
      if (!volumePopover.hidden && !e.target.closest(".pip-volume-row")) setVolumeOpen(false);
    });
    $$("pip-mute").onclick = () => { $("fs-vol-btn").click(); M._pipTick(); };
    const lyrics = $$("pip-lyrics-live");
    const browse = () => {
      if (M._pip.lyricsController) return;
      if (!M.lrcSynced || !M.lrc.length) return;
      M._pip.follow = false; $$("pip-follow").hidden = false;
    };
    lyrics.addEventListener("wheel",browse,{passive:true});
    lyrics.addEventListener("touchstart",browse,{passive:true});
    lyrics.addEventListener("keydown",e => { if (["ArrowDown","ArrowUp","PageDown","PageUp","Home","End"].includes(e.key)) browse(); });
    lyrics.addEventListener("click",e => {
      const line = e.target.closest("button[data-i]");
      if (line && M.lrcSynced && M.lrc[+line.dataset.i]) {
        M._pip.follow = true; $$("pip-follow").hidden = true;
        M._pipSeek(M.lrc[+line.dataset.i].t); M._pipSyncLyrics(true);
      } else if (e.target.closest("[data-pip-retry]") && M.track) M._loadLyrics(M.track);
    });
    $$("pip-follow").onclick = () => { M._pip.follow = true; $$("pip-follow").hidden = true; M._pip.lyricsController?.follow(); M._pipSyncLyrics(true); };
    win.addEventListener("resize",() => { if (M._pip.follow) M._pipSyncLyrics(true); });
    d.addEventListener("keydown",e => {
      if (e.key === "Escape") {
        e.preventDefault();
        if(!appearance.hidden)setAppearance(false,true);
        else if (!volumePopover.hidden) setVolumeOpen(false, true);
        else win.close();
      }
      else if (e.code === "Space" && !e.target.closest("button,input")) { e.preventDefault(); M.toggle(); }
    });
  };

  M._pipSeek = function (time) {
    M.seek(time);
    M._pipTick();
  };

  M._pipSetTab = function (tab) {
    const d = M._pip.doc; if (!d) return;
    const modeHadFocus = !!d.activeElement?.closest('.pip-tabs');
    tab = ["lyrics","queue"].includes(tab) ? tab : "cover";
    if(tab==='queue'&&M._pip.tab!=='queue')M._pip.returnTab=M._pip.tab==='lyrics'?'lyrics':'cover';
    M._pip.ringDragging=false;
    d.getElementById('pip-root').dataset.scrubbing='false';
    M._pip.tab = tab;
    if (tab !== 'queue') M._visualTab = tab;
    if (tab !== 'lyrics') { M._pip.lyricsController?.destroy(); M._pip.lyricsController = null; }
    d.getElementById("pip-root").dataset.tab = tab;
    const volumePopover = d.getElementById("pip-volume-popover");
    if (volumePopover.contains(d.activeElement)) d.getElementById("pip-volume-btn").focus({preventScroll:true});
    volumePopover.hidden = true;
    d.getElementById("pip-volume-btn").setAttribute("aria-expanded", "false");
    d.getElementById("pip-pane-queue").hidden=tab!=="queue";
    d.getElementById("pip-tab-queue").setAttribute("aria-pressed",String(tab==="queue"));
    if(tab==="queue")M._pipRenderQueue(true);
    ["cover","lyrics"].forEach(name => {
      const selected = tab === name, button = d.getElementById("pip-tab-" + name);
      d.getElementById("pip-pane-" + name).hidden = !selected;
      button.classList.toggle("pip-tab--on",selected);
      button.setAttribute("aria-pressed",String(selected)); button.tabIndex = 0;
    });
    if(modeHadFocus){
      const next=d.getElementById(tab==='cover'?'pip-tab-lyrics':'pip-tab-cover');
      (next.hidden?d.getElementById('pip-tab-queue'):next).focus({preventScroll:true});
    }
    if (tab === "lyrics") { M._pip.follow = true; M._pipRenderLyrics(); }
    M._lyricsMotionSync();
  };

  M._pipRender = function () {
    const d = M._pip.doc, t = M.track; if (!d || !t) return;
    d.getElementById("pip-title").textContent = t.title || "—";
    d.getElementById("pip-artist").textContent = t.artist || "—";
    d.getElementById("pip-title").title = t.title || "";
    d.getElementById("pip-artist").title = t.artist || "";
    const url = M._pipCover();
    const cover = d.getElementById("pip-cover"), thumb = d.getElementById("pip-thumb"), empty = d.getElementById("pip-cover-empty");
    d.getElementById('pip-root').style.removeProperty('--pip-cover-accent');
    M._pip.scrubAngle=0;d.getElementById('pip-root').style.removeProperty('--pip-scrub-angle');
    cover.onload = () => {
      cover.hidden = false; thumb.hidden = false; empty.hidden = true;
      try { const accent = M._coverAccent(cover); if (accent) d.getElementById("pip-root").style.setProperty("--pip-cover-accent",accent); } catch (_) {}
    };
    cover.onerror = () => { cover.hidden = true; thumb.hidden = true; empty.hidden = false; d.getElementById("pip-bg").style.backgroundImage = "none"; d.getElementById('pip-root').style.removeProperty('--pip-cover-accent'); };
    thumb.onerror = () => { thumb.hidden = true; };
    cover.hidden = false; thumb.hidden = false; empty.hidden = true;
    cover.src = url; thumb.src = url;
    cover.alt = t.album ? "Pochette de " + t.album : "Pochette du titre";
    d.getElementById("pip-bg").style.backgroundImage = url ? `url("${url}")` : "none";
    M._pip.fluid?.setCover(url); M._updateFluid();
    d.getElementById("pip-lyrics-bg").style.backgroundImage = url ? `url("${url}")` : "none";
    // The displayed artwork supplies progress and ambience; a new track never inherits the previous cover's tint.
    M._pipApplyTheme();
    M._pip.reducedMotion = M._lyricReduced();
    d.documentElement.classList.toggle("pip-reduce-motion",M._pip.reducedMotion);
    M._pip.follow = true; M._pip.lyricIdx = null;
    if (M._pip.tab === "lyrics") M._pipRenderLyrics();
  };

  M._pipTick = function () {
    const d = M._pip.doc; if (!d || !M._pipOpen()) return;
    M._updateFluid();
    if (M.track && M.track.id !== M._pip.lastId) { M._pip.lastId = M.track.id; M._pipRender(); }
    const a = M.audio, seek = d.getElementById("pip-seek");
    const duration = Number.isFinite(a.duration) && a.duration > 0 ? a.duration : 0;
    const current=M._pip.ringDragging?M._pip.ringRatio*duration:a.currentTime;
    const r = duration ? Math.max(0,Math.min(1,current / duration)) : 0;
    seek.disabled = !duration; seek.value = r; seek.style.setProperty("--p", (r * 100) + "%");
    seek.setAttribute("aria-valuetext",fmt(current) + " sur " + fmt(duration));
    d.getElementById("pip-cur").textContent = fmt(current); d.getElementById("pip-tot").textContent = fmt(duration);
    const ring=d.getElementById('pip-vinyl-ring');
    if(ring){ring.setAttribute('aria-valuemax',String(duration));ring.setAttribute('aria-valuenow',String(duration?r*duration:0));ring.setAttribute('aria-valuetext',fmt(current)+' sur '+fmt(duration));ring.setAttribute('aria-disabled',String(!duration));ring.tabIndex=duration?0:-1;}
    const playing = M.audio && !M.audio.paused;
    const root=d.getElementById('pip-root');
    root.style.setProperty('--pip-progress',String(r));root.style.setProperty('--pip-progress-angle',(r*360)+'deg');root.dataset.playing=String(playing);
    if(root.dataset.theme!==M._pipTheme())M._pipApplyTheme();
    d.querySelectorAll('[data-pip-action="shuffle"]').forEach(button=>{button.setAttribute('aria-pressed',String(!!M.shuffle));button.setAttribute('aria-label',(M.shuffle?'Désactiver':'Activer')+' la lecture aléatoire');});
    const playButton=d.getElementById('pip-play');
    if(playButton.dataset.playing!==String(playing)){
      playButton.dataset.playing=String(playing);playButton.setAttribute('aria-label',playing?'Pause':'Lecture');
      playButton.innerHTML=playing
        ? '<svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor"><path d="M6 5h4v14H6zm8 0h4v14h-4z"/></svg>'
        : '<svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor"><path d="M8 5v14l11-7z"/></svg>';
    }
    const volume = d.getElementById("pip-volume"), muted = a.muted || a.volume === 0;
    volume.value = a.muted ? 0 : a.volume; volume.style.setProperty("--p",(volume.value * 100) + "%");
    const volumeSlider=d.getElementById('pip-volume-slider');
    volumeSlider.style.setProperty('--pip-volume',String(volume.value));volumeSlider.style.setProperty('--p',(volume.value*100)+'%');
    volume.setAttribute("aria-valuetext",Math.round(volume.value * 100) + " %");
    d.getElementById("pip-volume-value").textContent = Math.round(volume.value * 100) + " %";
    const volumeButton = d.getElementById("pip-volume-btn");
    volumeButton.setAttribute("aria-label", "Régler le volume, " + Math.round(volume.value * 100) + " %");
    volumeButton.style.opacity = muted ? ".55" : "1";
    d.getElementById("pip-mute").setAttribute("aria-label",muted ? "Rétablir le son" : "Couper le son");
    d.getElementById("pip-mute").setAttribute("aria-pressed",String(muted));
    d.getElementById("pip-mute").style.opacity = muted ? ".5" : "1";
    if (M._pip.lyrics !== M.lrc || M._pip.lyricsStatus !== M.lyricsStatus) M._pipRenderLyrics();
    if (M._pip.tab === "lyrics") M._pipSyncLyrics();
    if (M._pip.tab === "queue") M._pipRenderQueue();
  };

  M._pipRenderQueue = function(force) {
    const d=M._pip.doc;if(!d)return;
    const signature=JSON.stringify([M.qi,M.queue.map(t=>[t.id,t.title,t.artist,t.duration])]);
    if(!force && signature===M._pip.queueSignature)return;M._pip.queueSignature=signature;
    d.getElementById("pip-queue-list").innerHTML=M.queue.length?M.queue.map((t,i)=>`<button type="button" class="pip-queue-track${i===M.qi?' is-current':''}" data-pip-queue="${i}" ${i===M.qi?'aria-current="true"':''}><img src="${esc(M._pipAbs(API.musicCoverUrl(t.has_cover?t.id:(t.cover_id||t.id))))}" alt="" loading="lazy"><span class="pip-queue-copy"><strong>${esc(t.title||"Sans titre")}</strong><small>${esc(t.artist||"")}</small></span><span>${fmt(t.duration||0)}</span></button>`).join(""):'<p class="pip-lyrics-empty">La liste de lecture est vide.</p>';
  };

  M._pipRenderLyrics = function () {
    const d = M._pip.doc; if (!d) return;
    const box = d.getElementById("pip-lyrics-live");
    M._pip.lyricsController?.destroy(); M._pip.lyricsController = null;
    box.classList.remove('has-animated-lyrics');
    M._pip.lyrics = M.lrc; M._pip.lyricsStatus = M.lyricsStatus; M._pip.lyricIdx = null;
    d.getElementById("pip-follow").hidden = M._pip.follow || !M.lrcSynced;
    const status = d.getElementById("pip-lyrics-status"), hasLyrics = !!M.lrc?.length;
    d.getElementById("pip-tab-lyrics").hidden=false;
    status.textContent = hasLyrics ? (M.lyricEstimated ? "Paroles locales · repères estimés" : M.lrcSynced ? M.lrc.some(line=>line.words?.length) ? "Paroles mot par mot" : "Paroles synchronisées par ligne" : "Paroles non synchronisées") : M.lyricsStatus === "loading" ? "Recherche des paroles…" : M.lyricsStatus === "error" ? "Paroles indisponibles" : "Sans paroles";
    box.dataset.mode = hasLyrics ? (M.lrcSynced ? "synced" : "plain") : "empty";
    if (!hasLyrics) {
      const message = M.lyricsStatus === "loading" ? "Recherche des paroles…" : M.lyricsStatus === "error" ? 'Impossible de charger les paroles.<button type="button" data-pip-retry>Réessayer</button>' : "Aucune parole disponible pour ce titre.";
      box.innerHTML = `<div class="pip-lyrics-empty">${message}</div>`; M._lyricsMotionSync(); return;
    }
    if (window.CvAnimatedLyrics && M._pip.tab === 'lyrics') {
      box.replaceChildren(); box.classList.add('has-animated-lyrics');
      M._pip.lyricsController = M._lyricController(box, true);
      M._pip.lyricsController.setLyrics(M.lrc, M.lrcSynced);
      M._pip.lyricsController.setCover(M._pipCover());
      d.getElementById('pip-follow').hidden = true;
      M._lyricsMotionSync(); return;
    }
    box.innerHTML = M.lrc.map((l,i) => M.lrcSynced ? `<button type="button" class="pip-lyric-line" data-i="${i}" title="Écouter à ${fmt(l.t)}">${esc(l.text) || "♪"}</button>` : `<p class="pip-lyric-line">${esc(l.text) || "♪"}</p>`).join("");
    box.scrollTop = 0;
    if (M._pip.tab === "lyrics") M._pipSyncLyrics(true);
  };
  M._pipSyncLyrics = function (force) {
    if (M._pip.lyricsController) { M._pip.lyricsController.update({time:M.audio.currentTime,playing:!M.audio.paused}); return; }
    const d = M._pip.doc; if (!d || !M.lrc || !M.lrc.length || !M.lrcSynced) return;
    const cur = M.audio.currentTime; let idx = -1;
    for (let i = 0; i < M.lrc.length; i++) { if (cur >= M.lrc[i].t) idx = i; else break; }
    if (idx === M._pip.lyricIdx && !force) return;
    M._pip.lyricIdx = idx;
    const box = d.getElementById("pip-lyrics-live");
    box.querySelectorAll(".pip-lyric-line").forEach(el => {
      const on = +el.dataset.i === idx; el.classList.toggle("active",on);
      if (on) el.setAttribute("aria-current","true"); else el.removeAttribute("aria-current");
    });
    const active = box.querySelector(`[data-i="${Math.max(0,idx)}"]`);
    if (active && M._pip.follow) box.scrollTo({top:Math.max(0,active.offsetTop - box.clientHeight / 2 + active.offsetHeight / 2),behavior:force || M._pip.reducedMotion ? "instant" : "smooth"});
  };

  M._pipClosed = function () {
    window.CvVinylAppearance?.release(M._pip.doc);
    M._pip.fluid?.destroy(); M._pip.fluid = null;
    M._pip.lyricsController?.destroy(); M._pip.lyricsController = null;
    if(M._pip.ringFrame&&M._pip.win)M._pip.win.cancelAnimationFrame(M._pip.ringFrame);
    M._pip.ringFrame=null;M._pip.ringDragging=false;
    clearInterval(M._pip.timer); M._pip.timer = null;
    M._pipPreferenceUnsubscribe?.();M._pipPreferenceUnsubscribe=null;
    M._pip.win = null; M._pip.doc = null; M._pip.isPopup = false;
    M._lyricsMotionSync();
    M._pipCanvasStop(); M._pipState();
  };
  M._pipState = function () {
    const on = M._pipOpen() || !!document.pictureInPictureElement;
    $("fs-pip-btn").classList.toggle("active", on);
    $("mbar-pip")?.classList.toggle("on",on);
    $("mbar-pip")?.setAttribute("aria-pressed",String(on));
    $("mbar-pip")?.setAttribute("aria-label",on?"Fermer le mini-lecteur flottant":"Ouvrir le mini-lecteur flottant");
  };

  // 3) Canvas PiP (dernier recours, affichage simple)
  M._pipCanvasStart = async function () {
    try {
      if (!M._pip.cvVideo) {
        M._pip.cv = document.createElement("canvas"); M._pip.cv.width = 480; M._pip.cv.height = 270;
        M._pip.cvVideo = document.createElement("video"); M._pip.cvVideo.muted = true; M._pip.cvVideo.playsInline = true;
        M._pip.cvVideo.srcObject = M._pip.cv.captureStream(30);
        M._pip.cvVideo.addEventListener("leavepictureinpicture", () => { M._pipCanvasStop(); M._pipState(); });
      }
      M._pipCanvasDraw();
      await M._pip.cvVideo.play().catch(() => {});
      await M._pip.cvVideo.requestPictureInPicture();
      M._pipState();
    } catch (e) { if (typeof toast === "function") toast("Mini-lecteur indisponible (autorise les pop-ups).", "error"); M._pipCanvasStop(); }
  };
  M._pipCanvasDraw = function () {
    const ctx = M._pip.cv.getContext("2d"), t = M.track || {};
    // Couleurs lues dans les jetons (fond d'app, accent choisi) : plus de l'ancien cyan en dur (C1)
    if (!M._pip.col) { const cs = getComputedStyle(document.documentElement); M._pip.col = { bg: cs.getPropertyValue("--cv-bg").trim() || "black", ac: cs.getPropertyValue("--cv-accent").trim() || "white" }; }
    ctx.fillStyle = M._pip.col.bg; ctx.fillRect(0, 0, 480, 270);
    const p = M.audio.duration ? M.audio.currentTime / M.audio.duration : 0;
    ctx.fillStyle = M._pip.col.ac; ctx.fillRect(0, 266, 480 * p, 4);
    ctx.fillStyle = "#fff"; ctx.font = "bold 26px Segoe UI,sans-serif"; ctx.fillText((t.title || "—").slice(0, 26), 30, 130);
    ctx.fillStyle = "rgba(255,255,255,.6)"; ctx.font = "18px Segoe UI,sans-serif"; ctx.fillText((t.artist || "").slice(0, 30), 30, 162);
    M._pip.cvRaf = requestAnimationFrame(M._pipCanvasDraw);
  };
  M._pipCanvasStop = function () { if (M._pip.cvRaf) cancelAnimationFrame(M._pip.cvRaf); M._pip.cvRaf = null; };

  /* « J'aime » PAR COMPTE (cache-11) : window.MusicLikes (Set d'ids, rempli par app.js
     depuis /api/music/liked-ids à la connexion et à l'ouverture de la Musique). Repli
     sur les anciennes clés locales seulement si le Set n'est pas encore chargé. */
  M._isLiked = function (id) {
    const L = window.MusicLikes;
    if (L && L.loaded) return L.ids.has(String(id));
    try { return localStorage.getItem("cv_liked_" + id) === "1"; } catch (_) { return false; }
  };
  M._setLiked = function (id, on) {
    const L = window.MusicLikes;
    if (L && L.ids) { if (on) L.ids.add(String(id)); else L.ids.delete(String(id)); }
    // Clé locale gardée alignée (lue par le repli ci-dessus avant le 1er chargement).
    try { if (on) localStorage.setItem("cv_liked_" + id, "1"); else localStorage.removeItem("cv_liked_" + id); } catch (_) {}
  };

  M._wireFS = function () {
    if (M._fsWired) return; M._fsWired = true;
    $("fs-close").addEventListener("click", M.closeFull);
    $("fs-expand-btn").addEventListener("click", M._fsBrowserFull);
    $("fs-pip-btn").addEventListener("click", M._fsPiP);
    document.addEventListener('visibilitychange', () => {
      $("fs-modal").dataset.ambientVisible = String(!document.hidden);
      M._lyricsMotionSync();
    });
    document.querySelectorAll(".fs-tab").forEach(b => b.addEventListener("click", () => M._fsTabSwitch(b.dataset.fstab)));
    $("fs-btn-play").addEventListener("click", M.toggle);
    $("fs-btn-prev").addEventListener("click", () => M.prev());
    $("fs-btn-next").addEventListener("click", () => M.next());
    $("fs-btn-shuffle").addEventListener("click", () => M._toggleShuffle());
    $("fs-btn-repeat").addEventListener("click", () => M._cycleRepeat());
    $("fs-like-btn").addEventListener("click", async () => {
      const t = M.track;
      if (!t || !t.id || String(t.id).startsWith("local:")) return;   // jamais d'id local au serveur
      const id = String(t.id), was = M._isLiked(id);
      // Mise à jour OPTIMISTE du Set partagé, annulée si le serveur refuse.
      M._setLiked(id, !was);
      $("fs-like-btn").classList.toggle("active", !was);
      try {
        await API.musicFeedback(id, was ? "unlike" : "like");        // cœur + apprentissage
      } catch (_) {
        M._setLiked(id, was);
        if (M.track && String(M.track.id) === id) $("fs-like-btn").classList.toggle("active", was);
        if (typeof toast === "function") toast("Impossible de modifier « J'aime »", "error");
      }
    });
    // Seek
    const si = $("fs-seek-input");
    si.addEventListener("input", () => { M._fsSeeking = true; if (M.audio.duration) { $("fs-seek-fill").style.width = (si.value * 100) + "%"; $("fs-seek-knob").style.left = (si.value * 100) + "%"; $("fs-t-cur").textContent = fmt(si.value * M.audio.duration); } });
    si.addEventListener("change", () => { M._fsSeeking=false; M.seek(si.value*M.audio.duration); M._fsTick(); });
    for(const event of ["pointercancel","blur"])si.addEventListener(event,()=>{M._fsSeeking=false;M._fsTick();});
    $("fs-seek-track").addEventListener("click", e => {
      if(e.target===si)return;  // The native range already committed this click.
      const r=e.currentTarget.getBoundingClientRect();if(!r.width)return;
      const ratio=Math.min(1,Math.max(0,(e.clientX-r.left)/r.width));
      M._fsSeeking=false;M.seek(ratio*M.audio.duration);M._fsTick();
    });
    // Volume
    const vi = $("fs-vol-input");
    vi.addEventListener("input", () => { const v = parseFloat(vi.value); M.audio.volume = v; M.audio.muted = v === 0; if (v > 0) M._lastVol = v; $("fs-vol-fill").style.width = (v * 100) + "%"; $("mbar-vol").value = v * 100; localStorage.setItem("cv_music_vol", v * 100); M._fsVolIcon(); });
    $("fs-vol-btn").addEventListener("click", () => { if (M.audio.muted || M.audio.volume === 0) { vi.value = M._lastVol || .8; } else { M._lastVol = M.audio.volume; vi.value = 0; } vi.dispatchEvent(new Event("input")); });
    $("fs-lyrics-resync").addEventListener("click", () => { M._fsScrolled = false; $("fs-lyrics-resync").classList.remove("show"); M._fsScrollLyric(); });
    document.addEventListener("fullscreenchange", () => {
      const on = !!document.fullscreenElement;
      const ei = $("fs-expand-icon"), shi = $("fs-shrink-icon");
      if (ei && shi) { ei.style.display = on ? "none" : ""; shi.style.display = on ? "" : "none"; }
    });
    // Raccourcis clavier (seulement quand le plein écran est ouvert)
    document.addEventListener("keydown", e => {
      if (!M._fsOpen() || ["INPUT", "TEXTAREA"].includes(e.target.tagName)) return;
      if (e.key === "Escape") { if (!document.fullscreenElement) M.closeFull(); }
      else if (e.key === " ") { e.preventDefault(); M.toggle(); }
      else if (e.key === "ArrowRight") { e.preventDefault(); M.next(); }
      else if (e.key === "ArrowLeft") { e.preventDefault(); M.prev(); }
      else if (e.key === "m" || e.key === "M") { $("fs-vol-btn").click(); }
    });
    window.addEventListener("resize", () => { if (M._fsOpen() && M.fsTab !== "cover") M._fsMatchHeights(); });
  };

  // Ferme le mini-lecteur PiP si la page principale se ferme (sinon il reste orphelin).
  window.addEventListener("beforeunload", () => { if (M._pipOpen && M._pipOpen()) { try { M._pip.win.close(); } catch (_) {} } });

  window.Music = M;
})();

/* ── Vidéos musicales (clips) ─────────────────────────────────────────────── */
/* La page Clips (#/clips) vit désormais dans js/clips.js (window.Clips, alias
   window.MusicVideo pour setView). Le sélecteur de playlist ci-dessous reste ici :
   il sert la musique ET les clips. */

/* ── Sélecteur « Ajouter à une playlist » (partagé musique + clips) ───────── */
(function () {
  const $ = id => document.getElementById(id);
  const esc = s => String(s == null ? "" : s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  let item = null, kind = "music", wired = false;
  function close() { $("pl-pick").classList.add("hidden"); }
  // Un CLIP peut aller dans une playlist de clips OU dans une playlist musique (contrat
  // C1 : il y est noté « clip:<id> » et se regarde dans le lecteur vidéo).
  function render() {
    const box = $("pl-pick-list"); box.innerHTML = `<div class="music-loading">…</div>`;
    const wantMusic = kind === "video";
    Promise.all([API.plList(kind), wantMusic ? API.plList("music").catch(() => []) : Promise.resolve([])]).then(([list, mlist]) => {
      const btn = (p, k) => `<button class="pl-pick-item" data-id="${p.id}" data-k="${k}">${esc(p.name)} <span>${p.count}</span></button>`;
      let html = "";
      if (wantMusic && mlist && mlist.length) html += `<div class="pl-pick-group">Playlists de clips</div>`;
      html += (list && list.length) ? list.map(p => btn(p, kind)).join("")
        : `<div class="music-hint pl-pick-empty">Aucune playlist ${wantMusic ? "de clips " : ""}— crée-en une ci-dessous.</div>`;
      if (wantMusic && mlist && mlist.length) {
        html += `<div class="pl-pick-group">Playlists musique</div>` + mlist.map(p => btn(p, "music")).join("");
      }
      box.innerHTML = html;
      box.querySelectorAll(".pl-pick-item").forEach(b => b.addEventListener("click", () => {
        const id = (wantMusic && b.dataset.k === "music") ? "clip:" + item : item;
        API.plAdd(b.dataset.id, id).then(r => {
          if (typeof toast === "function") toast(r && r.already ? "Déjà dans cette playlist" : "Ajouté à la playlist", "ok");
          close();
        }).catch(() => { if (typeof toast === "function") toast("Ajout impossible", "error"); });
      }));
    });
  }
  function open(itemId, k) {
    item = itemId; kind = (k === "video" ? "video" : "music");
    if (!wired) {
      wired = true;
      $("pl-pick-close").addEventListener("click", close);
      $("pl-pick").addEventListener("click", e => { if (e.target.id === "pl-pick") close(); });
      $("pl-pick-create").addEventListener("click", () => {
        const n = $("pl-pick-new").value.trim(); if (!n) return;
        API.plCreate(n, kind).then(r => { if (r && r.id) API.plAdd(r.id, item).then(() => { if (typeof toast === "function") toast("Playlist créée + ajouté", "ok"); close(); }); });
      });
    }
    $("pl-pick-new").value = "";
    $("pl-pick").classList.remove("hidden");
    render();
  }
  window.PlaylistPicker = { open };
})();
