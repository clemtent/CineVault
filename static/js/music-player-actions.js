/* Actions du titre courant : même compte, même état et sélecteur local au PiP. */
(function () {
  "use strict";
  const source = document.currentScript?.src || new URL("/static/js/music-player-actions.js", location.href).href;
  const cssURL = new URL("../css/music-player-actions.css", source); cssURL.search = new URL(source).search;
  const documents = new Map(), busy = new Map(), favoriteJobs = new Map();
  const heart = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M20.8 4.6a5.5 5.5 0 0 0-7.8 0L12 5.7l-1.1-1.1a5.5 5.5 0 0 0-7.8 7.8L12 21l8.8-8.6a5.5 5.5 0 0 0 0-7.8Z"/></svg>';
  const add = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M4 5h13M4 10h13M4 15h7M17 13v8M13 17h8"/></svg>';
  const ban = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M5.6 5.6l12.8 12.8"/></svg>';
  const fold = value => String(value || "").normalize("NFKD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/œ/g,"oe").replace(/[^a-z0-9]/g, "");
  const playlistName = value => String(value || "").normalize("NFKC").toLocaleLowerCase("fr").replace(/\s+/g," ").trim();
  const favoriteNames = new Set(["coupsdecoeur","pistesaimees","titresaimes","titreslikes","likedsongs"]);
  let music, sessionValue, likesJob = null, scheduled = false;
  const session = () => { try { return localStorage.getItem("cv_token") || ""; } catch (_) { return ""; } };
  const current = () => { const track = music?.track; return track?.id ? {id:String(track.id), title:String(track.title || tr("Ce titre"))} : null; };
  const supported = track => !!track && !track.id.startsWith("local:");
  const sameSession = value => value === session();
  const validPanel = state => state.panel && sameSession(state.panel.session) && current()?.id === state.panel.track.id && state.panel.element.isConnected;
  const resultOK = value => { if (!value || value.ok === false || value.error) throw new Error("Action refusée"); return value; };

  function setLiked(id, on) {
    if (!window.MusicLikes) window.MusicLikes = {ids:new Set(),loaded:true};
    if (!window.MusicLikes.ids) window.MusicLikes.ids = new Set();
    if (music?._setLiked) music._setLiked(id,on);
    else if (on) window.MusicLikes.ids.add(id); else window.MusicLikes.ids.delete(id);
  }
  function isLiked(id) { return !!window.MusicLikes?.loaded && !!window.MusicLikes.ids?.has(id); }
  function button(doc, action, icon, label, className) {
    const element = doc.createElement("button"); element.type = "button"; element.className = "mpa-button " + (className || "");
    element.dataset.mpaAction = action; element.innerHTML = icon; element.title = label; element.setAttribute("aria-label",label);
    if (action === "like") element.setAttribute("aria-pressed","false");
    else { element.setAttribute("aria-haspopup","dialog"); element.setAttribute("aria-expanded","false"); }
    return element;
  }
  function announce(state, message, error = false) {
    if (!state?.doc?.body || state.doc.defaultView?.closed) return;
    clearTimeout(state.noticeTimer);
    if (!state.notice?.isConnected) { state.notice = state.doc.createElement("div"); state.notice.className = "mpa-notice"; state.notice.setAttribute("role","status"); (state.doc.getElementById("pip-root") || state.doc.body).append(state.notice); }
    state.notice.textContent = message; state.notice.dataset.error = String(error); state.notice.hidden = false;
    state.noticeTimer = setTimeout(() => { if (state.notice) state.notice.hidden = true; },6000);
  }
  async function ensureLikes(value) {
    // La synchronisation déjà lancée par la coque ne doit pas écraser ensuite
    // un cœur optimiste avec sa photographie antérieure à l'action.
    if (typeof window._syncMusicLikes === "function") {
      await window._syncMusicLikes();
      if (!sameSession(value)) return;
    }
    if (window.MusicLikes?.loaded) return;
    if (!likesJob || likesJob.session !== value) {
      const promise = API.musicLikedIds().then(ids => {
        if (!sameSession(value)) return;
        if (!Array.isArray(ids)) throw new Error("État indisponible");
        window.MusicLikes ||= {}; window.MusicLikes.ids = new Set(ids.map(String)); window.MusicLikes.loaded = true;
      });
      likesJob = {session:value,promise};
      promise.finally(() => { if (likesJob?.promise === promise) likesJob = null; }).catch(() => {});
    }
    await likesJob.promise;
  }
  async function favoritePlaylist(value, create) {
    const find = async () => {
      if (!sameSession(value)) return null;
      const list = await API.plList("music");
      if (!sameSession(value)) return null;
      if (!Array.isArray(list)) throw new Error("Playlists indisponibles");
      const found = list.find(item => favoriteNames.has(fold(item.name)));
      if (found || !create) return found || null;
      const created = resultOK(await API.plCreate("Coups de cœur","music"));
      if (!created.id) throw new Error("Création impossible");
      return {...created,name:"Coups de cœur"};
    };
    if (!create) return find();
    if (!favoriteJobs.has(value)) {
      // Une création à la fois, également entre deux onglets quand Web Locks existe.
      let hash = 0; for (const letter of value) hash = ((hash << 5) - hash + letter.charCodeAt(0)) | 0;
      const promise = navigator.locks?.request ? navigator.locks.request("cv-music-favorites-" + hash,find) : find();
      favoriteJobs.set(value,promise);
      promise.finally(() => { if (favoriteJobs.get(value) === promise) favoriteJobs.delete(value); }).catch(() => {});
    }
    return favoriteJobs.get(value);
  }
  async function toggleLike(doc = document) {
    const track = current(), value = session(), state = documents.get(doc);
    if (!supported(track)) return;
    const key = value + "\n" + track.id; if (busy.has(key)) return;
    const operation = {}; busy.set(key,operation); sync();
    let was = false, feedbackDone = false, desired = false, updated = false;
    try {
      await ensureLikes(value); if (!sameSession(value)) return;
      was = isLiked(track.id); desired = !was; setLiked(track.id,desired); updated = true; sync();
      resultOK(await API.musicFeedback(track.id,desired ? "like" : "unlike")); feedbackDone = true;
      if (!sameSession(value)) return;
      const playlist = await favoritePlaylist(value,desired);
      if (!sameSession(value)) return;
      if (playlist) resultOK(await (desired ? API.plAdd(playlist.id,track.id) : API.plRemove(playlist.id,track.id)));
      if (!sameSession(value)) return;
      window.dispatchEvent(new CustomEvent("cv:music-playlists-changed"));
      if (current()?.id === track.id) announce(state,desired ? tr("Ajouté à « {name} »",{name:playlist.name}) : tr("Retiré des coups de cœur"));
    } catch (_) {
      if (!sameSession(value)) return;
      let restored = !feedbackDone;
      if (feedbackDone) { try { resultOK(await API.musicFeedback(track.id,was ? "like" : "unlike")); restored = true; } catch (_) {} }
      if (!sameSession(value)) return;
      if (updated) setLiked(track.id,restored ? was : desired);
      if (current()?.id === track.id) announce(state,restored ? tr("Impossible de modifier tes coups de cœur. Réessaie.") : tr("Le cœur est enregistré, mais la playlist n’a pas pu être mise à jour."),true);
    } finally { if (busy.get(key) === operation) busy.delete(key); sync(); }
  }
  function closePicker(state, restore = false) {
    const panel = state?.panel; if (!panel) return;
    state.panel = null; panel.element.remove(); panel.anchor?.setAttribute("aria-expanded","false");
    if (restore && panel.anchor?.isConnected) panel.anchor.focus({preventScroll:true});
  }
  function panelBusy(state, on) { state.panel?.element.querySelectorAll("button,input").forEach(item => { if (!item.matches("[data-mpa-close]")) item.disabled = on; }); }
  async function addToPlaylist(state, playlist, created = false) {
    if (!validPanel(state) || state.panel.busy) return;
    const panel = state.panel; panel.busy = true; panelBusy(state,true); panel.status.textContent = tr("Ajout en cours…");
    try {
      const response = resultOK(await API.plAdd(playlist.id,panel.track.id));
      if (!validPanel(state) || state.panel !== panel) return;
      closePicker(state,true); announce(state,response.already ? tr("Déjà dans « {name} »",{name:playlist.name}) : (created ? tr("Playlist créée et titre ajouté") : tr("Ajouté à « {name} »",{name:playlist.name})));
      window.dispatchEvent(new CustomEvent("cv:music-playlists-changed"));
    } catch (_) { if (validPanel(state) && state.panel === panel) panel.status.textContent = tr("Ajout impossible. Réessaie."); }
    finally { if (state.panel === panel) { panel.busy = false; panelBusy(state,false); } }
  }
  async function loadPlaylists(state) {
    const panel = state.panel; if (!panel) return;
    panel.status.textContent = tr("Chargement de tes playlists…"); panel.list.replaceChildren();
    try {
      const list = await API.plList("music");
      if (!validPanel(state) || state.panel !== panel) return;
      if (!Array.isArray(list)) throw new Error("Liste indisponible");
      for (const playlist of list) {
        const item = state.doc.createElement("button"); item.type = "button"; item.className = "mpa-playlist";
        const name = state.doc.createElement("span"), count = state.doc.createElement("small"); name.setAttribute("data-no-tr",""); name.textContent = playlist.name || "Playlist";
        // French always said « titres »; English gets a real plural.
        const total = +playlist.count || 0, shown = total.toLocaleString(cvI18n.loc("fr-FR")); count.textContent = cvI18n.isEn ? trn(total,"{n} titre","{n} titres",{n:shown}) : tr("{n} titres",{n:shown}); item.append(name,count);
        item.addEventListener("click",() => addToPlaylist(state,playlist)); panel.list.append(item);
      }
      panel.status.textContent = list.length ? tr("Choisis une playlist ou crée-en une.") : tr("Aucune playlist. Crée ta première ci-dessous.");
      if (state.doc.activeElement === panel.close) panel.list.querySelector("button")?.focus({preventScroll:true});
    } catch (_) {
      if (!validPanel(state) || state.panel !== panel) return;
      panel.status.textContent = tr("Impossible de charger tes playlists.");
      const retry = state.doc.createElement("button"); retry.type = "button"; retry.className = "mpa-playlist"; retry.textContent = tr("Réessayer"); retry.onclick = () => loadPlaylists(state); panel.list.append(retry);
    }
  }
  function openPlaylist(doc = document, anchor) {
    const state = documents.get(doc), track = current(); if (!state || !supported(track)) return;
    if (state.panel) { closePicker(state,true); return; }
    const element = doc.createElement("div"); element.className = "mpa-picker";
    element.innerHTML = `<section class="mpa-dialog" role="dialog" aria-modal="true" aria-label="${tr("Ajouter à une playlist")}"><header class="mpa-dialog-head"><h2>${tr("Ajouter à une playlist")}</h2><button type="button" class="mpa-button" data-mpa-close aria-label="${tr("Fermer")}">×</button></header><p class="mpa-track" data-no-tr></p><div class="mpa-list"></div><p class="mpa-status" role="status"></p><form class="mpa-create"><label><span>${tr("Nouvelle playlist")}</span><input type="text" maxlength="80" placeholder="${tr("Nom de la playlist")}" required autocomplete="off"></label><button type="submit">${tr("Créer et ajouter")}</button></form></section>`;
    const panel = {element,anchor,track,session:session(),busy:false,list:element.querySelector(".mpa-list"),status:element.querySelector(".mpa-status"),close:element.querySelector("[data-mpa-close]")};
    state.panel = panel; element.querySelector(".mpa-track").textContent = track.title; anchor?.setAttribute("aria-expanded","true");
    const host = state.pip ? doc.getElementById("pip-root") : doc.fullscreenElement || doc.getElementById("fs-modal")?.matches('.open,.show,[aria-hidden="false"]') && doc.getElementById("fs-modal") || doc.body;
    host.append(element); panel.close.onclick = () => closePicker(state,true); element.onclick = event => { if (event.target === element) closePicker(state,true); };
    element.querySelector("form").addEventListener("submit",async event => {
      event.preventDefault(); if (!validPanel(state) || panel.busy) return;
      const input = element.querySelector("input"), name = input.value.trim(); if (!name) { input.focus(); return; }
      panel.busy = true; panelBusy(state,true); panel.status.textContent = tr("Création en cours…");
      try {
        // Une reprise après erreur d'ajout réutilise la playlist déjà créée.
        let created = panel.created?.name === name ? panel.created : null;
        if (!created) {
          const list = await API.plList("music");
          if (!validPanel(state) || state.panel !== panel) return;
          if (!Array.isArray(list)) throw new Error("Liste indisponible");
          created = list.find(item => playlistName(item.name) === playlistName(name)) || resultOK(await API.plCreate(name,"music"));
        }
        if (!validPanel(state) || state.panel !== panel) return;
        if (!created.id) throw new Error("Création impossible");
        panel.created = {...created,name}; panel.busy = false; await addToPlaylist(state,panel.created,true);
      } catch (_) { if (validPanel(state) && state.panel === panel) panel.status.textContent = tr("Création impossible. Réessaie."); }
      finally { if (state.panel === panel) { panel.busy = false; panelBusy(state,false); } }
    });
    panel.close.focus({preventScroll:true}); loadPlaylists(state);
  }
  function attach(doc, pip = false) {
    if (documents.has(doc)) return documents.get(doc);
    const state = {doc,pip,panel:null}; documents.set(doc,state);
    if (pip) {
      for (const href of [document.querySelector('link[href*="/css/tokens.css"]')?.href || new URL("../css/tokens.css",source).href,cssURL.href]) { const link = doc.createElement("link"); link.rel = "stylesheet"; link.href = href; doc.head.append(link); }
    }
    doc.addEventListener("click",event => {
      const target = event.target.closest?.("[data-mpa-action],#fs-like-btn"); if (!target) return;
      event.preventDefault(); event.stopImmediatePropagation();
      if (target.disabled) return;
      if (target.dataset.mpaAction === "playlist") openPlaylist(doc,target);
      else if (target.dataset.mpaAction === "block") music?.blockTrack?.(music.track);
      else toggleLike(doc);
    },true);
    doc.addEventListener("keydown",event => {
      const panel = state.panel; if (!panel) return;
      if (event.key === "Escape") { event.preventDefault(); event.stopImmediatePropagation(); closePicker(state,true); }
      if (event.key === "Tab") {
        const controls = [...panel.element.querySelectorAll("button:not(:disabled),input:not(:disabled)")], first = controls[0], last = controls[controls.length-1];
        if (event.shiftKey && (doc.activeElement === first || !panel.element.contains(doc.activeElement))) { event.preventDefault(); last?.focus(); }
        else if (!event.shiftKey && (doc.activeElement === last || !panel.element.contains(doc.activeElement))) { event.preventDefault(); first?.focus(); }
        event.stopImmediatePropagation();
      }
    },true);
    return state;
  }
  function mountButtons(state) {
    const doc = state.doc;
    if (state.pip) {
      const host = doc.querySelector(".pip-control-row");
      if (host && !host.querySelector(".mpa-pip-actions")) { const group = doc.createElement("div"); group.className = "mpa-actions mpa-pip-actions"; group.setAttribute("aria-label",tr("Enregistrer ce titre")); group.setAttribute("role","group"); group.append(button(doc,"like",heart,tr("J’aime")),button(doc,"playlist",add,tr("Ajouter à une playlist"))); host.append(group); }
    } else {
      const bar = doc.getElementById("music-bar"), compact = doc.defaultView.matchMedia("(max-width:1199px)").matches;
      const host = compact && bar?.querySelector(".mbar-right") || bar?.querySelector(".mbar-now");
      if (host) {
        let group = bar.querySelector(".mpa-bar-actions");
        if (!group) { group = doc.createElement("div"); group.className = "mpa-actions mpa-bar-actions"; group.setAttribute("role","group"); group.setAttribute("aria-label",tr("Enregistrer ce titre")); group.append(button(doc,"like",heart,tr("J’aime"),"mbar-btn"),button(doc,"playlist",add,tr("Ajouter à une playlist"),"mbar-btn")); }
        const microphone=bar.querySelector('#mbar-lyrics');if(microphone&&microphone.parentElement!==group){microphone.classList.add('mpa-button');group.prepend(microphone);}
        group.setAttribute('aria-label',tr('Actions du morceau'));
        if (group.parentElement !== host) { if (compact) host.prepend(group); else host.append(group); }
      }
      const full = doc.querySelector(".fs-song-actions"); if (full && !full.querySelector('[data-mpa-action="playlist"]')) full.append(button(doc,"playlist",add,tr("Ajouter à une playlist"),"fs-ctrl"));
      if (full && !full.querySelector('[data-mpa-action="block"]')) full.append(button(doc,"block",ban,tr("Ne plus recommander ce titre"),"fs-ctrl"));
      doc.getElementById("fs-like-btn")?.classList.add("mpa-button");
    }
  }
  function sync() {
    if (!music) return;
    const value = session();
    if (sessionValue !== undefined && sessionValue !== value) { likesJob = null; if (window.MusicLikes) { window.MusicLikes.ids = new Set(); window.MusicLikes.loaded = false; } for (const state of documents.values()) closePicker(state); }
    sessionValue = value;
    if (music._pip?.doc && !music._pip.win?.closed) attach(music._pip.doc,true);
    const track = current(), available = supported(track), pending = available && busy.has(value + "\n" + track.id);
    for (const [doc,state] of documents) {
      if (doc.defaultView?.closed || state.pip && (doc !== music._pip?.doc || !music._pip?.win || music._pip.win.closed)) { closePicker(state); documents.delete(doc); clearTimeout(state.noticeTimer); continue; }
      mountButtons(state); if (state.panel && !validPanel(state)) closePicker(state);
      doc.querySelectorAll('[data-mpa-action="like"],#fs-like-btn').forEach(item => { const liked = available && isLiked(track.id); item.disabled = !available || pending; item.setAttribute("aria-pressed",String(liked)); item.classList.toggle("active",liked); item.setAttribute("aria-label",liked ? tr("Retirer des coups de cœur") : tr("J’aime")); item.title = available ? liked ? tr("Retirer des coups de cœur") : tr("J’aime · ajouter aux coups de cœur") : tr("Choisis un titre de ta bibliothèque"); });
      doc.querySelectorAll('[data-mpa-action="block"]').forEach(item => { item.disabled = !available; });
      doc.querySelectorAll('[data-mpa-action="playlist"]').forEach(item => { item.disabled = !available; item.title = available ? tr("Ajouter à une playlist") : tr("Choisis un titre de ta bibliothèque"); });
    }
  }
  function schedule() { if (!scheduled) { scheduled = true; queueMicrotask(() => { scheduled = false; sync(); }); } }
  function install() {
    if (!window.Music) return false; music = window.Music; attach(document);
    for (const name of ["_fsRender","_pipBuild","_pipRender","_setLiked"]) { const original = music[name]; if (typeof original !== "function") continue; music[name] = function (...args) { try { return original.apply(this,args); } finally { schedule(); } }; }
    sync(); window.addEventListener("storage",schedule); window.addEventListener("resize",schedule); window.addEventListener("cv:auth-expired",schedule);
    setInterval(() => { if (music.track || sessionValue !== session()) sync(); },1500);
    return true;
  }
  window.CvMusicPlayerActions = Object.freeze({sync,openPlaylist,toggleLike});
  if (!install()) document.addEventListener("DOMContentLoaded",install,{once:true});
})();
