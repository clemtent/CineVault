/* Music entity links and an interactive, shared hover card. */
(function () {
  "use strict";
  const esc = value => String(value ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const refs = new Map(), details = new Map(), pending = new Map(), loading = new Map(), cache = new Map();
  const $ = id => document.getElementById(id);
  const music = () => window.Music;
  let batchTimer, openTimer, closeTimer, anchor, card, generation = 0, current, suppressFocus;
  const playIcon = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M8 5v14l11-7z"/></svg>';
  const queueIcon = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M3 6h14M3 12h14M3 18h8M18 15v7M14.5 18.5h7"/></svg>';
  function remember(track) {
    const ref = String(track.id || "") + "|" + encodeURIComponent(track.album_key || track.album || track.artist || "");
    refs.set(ref, track);
    if (refs.size > 3000) refs.delete(refs.keys().next().value);
    return ref;
  }
  function fallbackArtists(track) {
    if (Array.isArray(track.artist_names)) return [...new Set(track.artist_names.filter(Boolean))];
    // Until authoritative credits arrive, retain punctuation inside familiar band names.
    const protectedNames = ["AC/DC","Au/Ra","M/A/R/R/S","Simon & Garfunkel","Earth, Wind & Fire",
      "Florence + The Machine","Mike + The Mechanics","KC & The Sunshine Band","Of Monsters and Men",
      "Belle and Sebastian","Crosby, Stills & Nash","Crosby, Stills, Nash & Young","Years & Years",
      "Peter, Paul and Mary","Tyler, The Creator","Nick Cave & The Bad Seeds"].sort((a,b) => b.length-a.length);
    let text = String(track.artist || "").normalize("NFKC");
    protectedNames.forEach((name, i) => { text = text.replace(new RegExp(name.replace(/[.*+?^${}()|[\]\\]/g,"\\$&"), "gi"), "\ue000" + i + "\ue001"); });
    const parts = text.split(/\s*[,;\u0000]\s*|\s+(?:feat\.?|ft\.?|featuring|with|vs\.?|x|&|\+|\/|et|·)\s+|\/(?!Ra\b)/i);
    return [...new Set(parts.map(name => name.replace(/\ue000(\d+)\ue001/g, (_, i) => protectedNames[+i]).trim()).filter(Boolean))];
  }
  function names(track) { return details.get(String(track.id))?.artists?.length ? details.get(String(track.id)).artists : fallbackArtists(track); }
  function attributes(track, kind, extra = "") { return `data-music-entity="${kind}" data-music-ref="${esc(remember(track))}" ${extra}`; }
  function artistMarkup(track) {
    return `<span class="music-credit-links" data-music-credit="${esc(remember(track))}" data-no-tr>${names(track).map(name =>
      `<button type="button" class="music-entity-link" ${attributes(track,"artist",`data-music-name="${esc(name)}"`)} aria-label="${tr("Voir l’artiste {name}", {name: esc(name)})}">${esc(name)}</button>`).join('<span class="music-credit-separator" aria-hidden="true"> · </span>')}</span>`;
  }
  function albumMarkup(track, label) {
    if (!track.album) return "";
    return `<button type="button" class="music-entity-link music-album-link" ${attributes(track,"album")} data-no-tr aria-label="${tr("Ouvrir l’album {album}", {album: esc(track.album)})}">${esc(label || track.album)}</button>`;
  }
  function titleMarkup(track, passive = true, highlighted) {
    if (!track.album) return highlighted || esc(track.title || "");
    const content = highlighted || esc(track.title || "");
    return passive ? `<span class="music-title-link" ${attributes(track,"album","data-music-passive=\"true\"")} data-no-tr>${content}</span>`
      : `<button type="button" class="music-entity-link music-title-link" ${attributes(track,"album")} data-no-tr aria-label="${tr("Explorer l’album {album}", {album: esc(track.album)})}">${content}</button>`;
  }
  function loadDetails(id) {
    id = String(id || "");
    if (!id) return Promise.resolve(null);
    if (details.has(id)) return Promise.resolve(details.get(id));
    if (loading.has(id)) return loading.get(id);
    let resolve;
    const promise = new Promise(done => { resolve = done; });
    pending.set(id, {promise,resolve});
    loading.set(id,promise);
    if (!batchTimer) batchTimer = setTimeout(flushDetails, 70);
    return promise;
  }
  async function flushDetails() {
    batchTimer = null;
    const batch = [...pending.entries()].slice(0,100);
    batch.forEach(([id]) => pending.delete(id));
    let data = {};
    try { data = await API.musicEntities(batch.map(([id]) => id)); } catch (_) {}
    batch.forEach(([id, waiter]) => { const value = data[id] || null; if (value) details.set(id,value); loading.delete(id); waiter.resolve(value); });
    if (details.size > 3000) details.delete(details.keys().next().value);
    if (pending.size && !batchTimer) batchTimer = setTimeout(flushDetails,70);
  }
  const hydrated = new WeakSet();
  const observer = typeof IntersectionObserver === "function" ? new IntersectionObserver(entries => {
    entries.forEach(entry => { if (entry.isIntersecting) { observer.unobserve(entry.target); hydrate(entry.target); } });
  }, {rootMargin:"100px"}) : null;
  function hydrate(element) {
    const ref = element.dataset.musicCredit || element.dataset.musicRef, track = refs.get(ref);
    if (!track?.id) return;
    loadDetails(track.id).then(info => {
      if (!info || !element.isConnected || element.dataset.musicCredit !== ref) return;
      const anchoredName = element.contains(anchor) ? anchor.dataset.musicName : null;
      const focusedName = element.contains(document.activeElement) ? document.activeElement.dataset.musicName : null;
      element.innerHTML = names(track).map(name => `<button type="button" class="music-entity-link" ${attributes(track,"artist",`data-music-name="${esc(name)}"`)} aria-label="${tr("Voir l’artiste {name}", {name: esc(name)})}">${esc(name)}</button>`).join('<span class="music-credit-separator" aria-hidden="true"> · </span>');
      if (anchoredName) {
        const replacement = [...element.querySelectorAll("[data-music-name]")].find(el => el.dataset.musicName === anchoredName);
        if (replacement) { anchor = replacement; anchor.setAttribute("aria-describedby","music-peek-title"); position(); }
        else close();
      }
      if (focusedName) [...element.querySelectorAll("[data-music-name]")].find(el => el.dataset.musicName === focusedName)?.focus();
    });
  }
  function discover(root) {
    const candidates = root.querySelectorAll?.(".music-credit-links,[data-music-entity=album]") || [];
    candidates.forEach(element => {
      if (hydrated.has(element)) return;
      hydrated.add(element);
      if (observer) observer.observe(element); else hydrate(element);
    });
  }
  function memo(key, action) {
    const hit = cache.get(key);
    if (hit && Date.now()-hit.time < 300000) return hit.promise;
    const promise = Promise.resolve().then(action).catch(error => { cache.delete(key); throw error; });
    cache.set(key,{time:Date.now(),promise});
    if (cache.size > 80) cache.delete(cache.keys().next().value);
    return promise;
  }
  async function albumFor(track) {
    const info = await loadDetails(track.id);
    const available = info?.albums || [];
    const album = available.find(a => a.key === track.album_key) || available.find(a => a.album === track.album)
      || available.find(a => a.key === info?.album_key) || available[0];
    if (album) return album;
    if (track.album_key) return {key:track.album_key,album:track.album,artist:track.artist,cover_id:track.cover_id || (track.has_cover ? track.id : "")};
    const list = await memo("albums:" + names(track)[0], () => API.musicAlbums(names(track)[0]));
    for (const candidate of (list || []).filter(a => a.album?.normalize("NFKC").toLowerCase() === String(track.album).normalize("NFKC").toLowerCase())) {
      const tracks = await memo("album:" + candidate.key, () => API.musicAlbum(candidate.key));
      if (!track.id || tracks.some(t => String(t.id) === String(track.id))) return candidate;
    }
    return null;
  }
  function close(restoreFocus = false) {
    clearTimeout(openTimer); clearTimeout(closeTimer); generation++;
    if (anchor) anchor.removeAttribute("aria-describedby");
    const previous = anchor; anchor = null; current = null;
    if (card) { card.remove(); card = null; }
    if (restoreFocus && previous?.isConnected) { suppressFocus = previous; previous.focus(); }
  }
  function scheduleClose() { clearTimeout(closeTimer); closeTimer = setTimeout(() => { if (!card?.contains(document.activeElement)) close(); },280); }
  function position() {
    if (!card || !anchor?.isConnected) { if (card) close(); return; }
    const a = anchor.getBoundingClientRect(), gap = 10, inset = 12;
    const dock = anchor.closest("#music-bar"), bounds = dock ? dock.getBoundingClientRect() : a;
    const visual = window.visualViewport;
    const width = visual?.width || innerWidth, height = visual?.height || innerHeight;
    const left = visual?.offsetLeft || 0, top = visual?.offsetTop || 0;
    const r = card.getBoundingClientRect();
    const below = height + top - bounds.bottom, above = bounds.top - top;
    card.style.setProperty("--music-peek-available", Math.max(220,Math.max(below,above) - gap - inset) + "px");
    card.classList.toggle("is-compact-space", Math.max(below,above) < 400);
    const measured = card.getBoundingClientRect();
    const y = below >= measured.height + gap || below >= above ? bounds.bottom + gap : bounds.top - measured.height - gap;
    card.style.left = Math.max(left + inset,Math.min(a.left,left + width - r.width - inset)) + "px";
    card.style.top = Math.max(top + inset,Math.min(y,top + height - measured.height - inset)) + "px";
  }
  function art(url, label, round) {
    return `<span class="music-peek-art${round ? " is-artist" : ""}"><span aria-hidden="true">${round ? esc(label.slice(0,1)) : "♪"}</span>${url ? `<img src="${esc(url)}" alt="${esc(label)}" loading="lazy">` : ""}</span>`;
  }
  function render() {
    if (!card || !current) return;
    const s = current, tracks = s.tracks || [], loaded = Array.isArray(s.tracks), prof = s.profile || {};
    const cover = s.kind === "artist" ? API.musicArtistImg(s.name) : (s.album?.cover_id ? API.musicCoverUrl(s.album.cover_id) : "");
    const listeners = +prof.monthly_listeners > 0 ? tr("{n} auditeurs / mois", {n: (+prof.monthly_listeners).toLocaleString(cvI18n.loc("fr-FR"))}) : "";
    const info = s.kind === "artist" ? [prof.genre,listeners,loaded ? trn(tracks.length, "{n} titre dans votre bibliothèque", "{n} titres dans votre bibliothèque") : tr("Dans votre bibliothèque")]
      : [s.album?.artist, s.album?.year, loaded ? trn(tracks.length, "{n} titre", "{n} titres") : ""];
    const list = tracks.map((t,i) => {
      const coverId=t.has_cover?t.id:(t.cover_id || t.id),duration=Math.max(0,Math.round(+t.duration || 0));
      return `<div class="music-peek-track"><button type="button" class="music-peek-track-play" data-peek-play="${i}" aria-label="${tr("Lire {title}", {title: esc(t.title)})}"><span class="music-peek-track-art"><span aria-hidden="true">♪</span><img src="${esc(API.musicCoverUrl(coverId))}" alt="" loading="lazy" decoding="async">${playIcon}</span><span class="music-peek-track-copy"><strong data-no-tr>${esc(t.title || tr("Sans titre"))}</strong><span data-no-tr>${esc(t.album || t.artist || "")}</span></span><small>${Math.floor(duration/60)}:${String(duration%60).padStart(2,"0")}</small></button><button type="button" class="music-peek-icon" data-peek-queue="${i}" title="${tr("Ajouter à la file")}" aria-label="${tr("Ajouter {title} à la file", {title: esc(t.title)})}">${queueIcon}</button><button type="button" class="music-peek-icon" data-peek-playlist="${i}" title="${tr("Ajouter à une playlist")}" aria-label="${tr("Ajouter {title} à une playlist", {title: esc(t.title)})}">＋</button></div>`;
    }).join("");
    const metadata = s.kind === "artist" ? info.filter(Boolean).map(esc).join(" · ")
      : [artistMarkup({artist:s.album?.artist || s.track.artist || ""}),...info.slice(1).filter(Boolean).map(esc)].filter(Boolean).join(" · ");
    card.innerHTML = `<div class="music-peek-head">${art(cover,s.name,s.kind === "artist")}<div class="music-peek-info"><span class="music-peek-kicker">${s.kind === "artist" ? tr("Artiste") : "Album"}</span><h2 id="music-peek-title" data-no-tr>${esc(s.name)}</h2><p>${metadata}</p></div><button type="button" class="music-peek-close music-peek-icon" data-peek-action="close" aria-label="${tr("Fermer l’aperçu")}">×</button></div>
      ${prof.bio ? `<p class="music-peek-bio">${esc(prof.bio)}</p>` : ""}
      <div class="music-peek-actions"><button type="button" class="cv-btn cv-btn--play" data-peek-action="play" ${tracks.length ? "" : "disabled"}>${playIcon}${tr("Tout lire")}</button><button type="button" class="cv-btn cv-btn--secondary" data-peek-action="queue" ${tracks.length ? "" : "disabled"}>${queueIcon}${tr("Ajouter à la file")}</button></div>
      <div class="music-peek-list" aria-label="${tr("Titres de {name}", {name: esc(s.name)})}">${s.error ? `<p class="music-peek-state" role="alert">${tr("Impossible de charger les titres.")}<button type="button" class="music-entity-link" data-peek-action="retry">${tr("Réessayer")}</button></p>` : loaded ? list || `<p class="music-peek-state">${tr("Aucun titre disponible dans votre bibliothèque.")}</p>` : `<p class="music-peek-state" role="status">${tr("Chargement des titres…")}</p>`}</div>
      <button type="button" class="music-peek-more" data-peek-action="open" ${s.kind === "album" && !s.album ? "disabled" : ""}>${s.kind === "artist" ? tr("Voir la fiche artiste") : tr("Ouvrir l’album")}<span aria-hidden="true">↗</span></button>`;
    card.querySelectorAll("img").forEach(img => img.addEventListener("error", () => { img.hidden = true; },{once:true}));
    position();
  }
  async function show(element, focus = false) {
    close(); anchor = element;
    const ref = element.dataset.musicRef, track = refs.get(ref) || music()?.track || {};
    const kind = element.dataset.musicEntity || "album", name = kind === "artist" ? element.dataset.musicName : track.album;
    if (!name) return;
    const serial = ++generation;
    current = {kind,name,track,profile:null,tracks:null};
    card = document.createElement("section"); card.id = "music-peek"; card.className = "music-peek";
    card.setAttribute("role","dialog"); card.setAttribute("aria-modal","false"); card.setAttribute("aria-label",tr("Aperçu de {name}", {name}));
    element.setAttribute("aria-describedby","music-peek-title");
    (document.fullscreenElement || document.body).append(card);
    card.addEventListener("pointerenter", () => clearTimeout(closeTimer));
    card.addEventListener("pointerleave", scheduleClose);
    card.addEventListener("click", event => {
      const button = event.target.closest("button"); if (!button) return;
      const s = current; if (!s) return;
      const rows = s.tracks || [], action = button.dataset.peekAction;
      if (button.hasAttribute("data-peek-play")) music().play(rows,+button.dataset.peekPlay);
      else if (button.hasAttribute("data-peek-queue")) { music()._ctxQueue([rows[+button.dataset.peekQueue]]); music()._fsRenderQueue(); }
      else if (button.hasAttribute("data-peek-playlist")) { const t = rows[+button.dataset.peekPlaylist]; if (music()?._fsOpen()) music().closeFull(); close(); if (t) window.PlaylistPicker?.open(t.id,"music"); }
      else if (action === "play" && rows.length) music().play(rows,0);
      else if (action === "queue" && rows.length) { music()._ctxQueue(rows); music()._fsRenderQueue(); }
      else if (action === "close") close(true);
      else if (action === "open") navigate(s);
      else if (action === "retry") show(anchor,true);
    });
    render(); if (focus) card.querySelector(".music-peek-close").focus();
    try {
      if (kind === "artist") {
        memo("profile:" + name, () => API.musicArtistProfile(name)).then(profile => {
          if (serial !== generation) return;
          current.profile = profile;
          // Updating only the biography avoids taking focus away from playback controls.
          const p = document.createElement("p"); p.className = "music-peek-bio"; p.textContent = profile?.bio || "";
          if (p.textContent) card.querySelector(".music-peek-actions").before(p);
          const meta = card.querySelector(".music-peek-info p");
          // French keeps its original wording here (always « titres »); English gets a real plural.
          meta.textContent = [profile?.genre,+profile?.monthly_listeners > 0 ? tr("{n} auditeurs / mois", {n: (+profile.monthly_listeners).toLocaleString(cvI18n.loc("fr-FR"))}) : "",
            current.tracks ? (cvI18n.isEn ? trn(current.tracks.length, "{n} titre dans votre bibliothèque", "{n} titres dans votre bibliothèque") : tr("{n} titres dans votre bibliothèque", {n: current.tracks.length})) : tr("Dans votre bibliothèque")].filter(Boolean).join(" · ");
          position();
        }).catch(() => {});
        const tracks = await memo("artist:" + name, () => API.musicArtistTracks(name));
        if (serial !== generation) return;
        current.tracks = tracks || [];
      } else {
        const album = await albumFor(track);
        if (serial !== generation) return;
        if (!album) throw new Error("Album unavailable");
        current.album = album;
        const tracks = await memo("album:" + album.key, () => API.musicAlbum(album.key));
        if (serial !== generation) return;
        current.tracks = (tracks || []).map(t => ({...t,album_key:album.key,cover_id:t.cover_id || album.cover_id}));
      }
      const focused = card.contains(document.activeElement) ? document.activeElement.dataset.peekAction : null;
      render(); if (focused) card.querySelector(`[data-peek-action="${focused}"]`)?.focus();
    } catch (_) { if (serial === generation) { current.error = true; render(); } }
  }
  async function navigate(entity) {
    close();
    if (music()?._fsOpen()) music().closeFull();
    if (typeof window.setView === "function" && !$("view-music")?.classList.contains("active")) window.setView("music");
    if (entity.kind === "artist") music()._openArtist(entity.name);
    else { const album = entity.album || await albumFor(entity.track); if (album) music()._openAlbum(album.key,album,false); else music()._toast(tr("Cet album est momentanément indisponible.")); }
  }
  document.addEventListener("pointerover", event => {
    if (event.pointerType === "touch") return;
    const element = event.target.closest("[data-music-entity]");
    if (!element || element.contains(event.relatedTarget)) return;
    if (window.CvTrackPresentation?.isTruncated(element.closest("[data-cv-track-label]"))) return;
    suppressFocus = null;
    clearTimeout(openTimer); clearTimeout(closeTimer);
    if (anchor === element) return;
    openTimer = setTimeout(() => show(element),380);
  });
  document.addEventListener("pointerout", event => {
    const element = event.target.closest("[data-music-entity]");
    if (!element || element.contains(event.relatedTarget)) return;
    clearTimeout(openTimer);
    if (card?.contains(event.relatedTarget)) return;
    scheduleClose();
  });
  document.addEventListener("focusin", event => {
    if (card?.contains(event.target)) { clearTimeout(closeTimer); return; }
    const element = event.target.closest("[data-music-entity]");
    clearTimeout(openTimer);
    if (element === suppressFocus) return;
    suppressFocus = null;
    if (element && !window.CvTrackPresentation?.isTruncated(element.closest("[data-cv-track-label]"))) {
      clearTimeout(closeTimer); if (element !== anchor) openTimer = setTimeout(() => show(element),380);
    }
    else scheduleClose();
  });
  document.addEventListener("click", event => {
    const element = event.target.closest("[data-music-entity]");
    if (element && !element.dataset.musicPassive) {
      event.preventDefault(); event.stopPropagation();
      const track = refs.get(element.dataset.musicRef) || music()?.track || {};
      navigate({kind:element.dataset.musicEntity,name:element.dataset.musicName,track});
    } else if (card && !card.contains(event.target)) close();
  },true);
  document.addEventListener("keydown", event => {
    const element = event.target.closest("[data-music-entity]");
    if (event.key === "Escape" && card) { event.preventDefault(); event.stopImmediatePropagation(); close(card.contains(document.activeElement)); }
    else if (element && ["ArrowDown","F2"].includes(event.key)) { event.preventDefault(); event.stopImmediatePropagation(); show(element,true); }
    else if (element && !element.dataset.musicPassive && ["Enter"," "].includes(event.key)) event.stopPropagation();
  },true);
  document.addEventListener("scroll", event => { if (card && !card.contains(event.target)) close(); },true);
  window.addEventListener("resize",position);
  window.visualViewport?.addEventListener("resize",position);
  document.addEventListener("cv:auth-expired", () => { close(); cache.clear(); details.clear(); });
  const mutation = new MutationObserver(records => records.forEach(record => record.addedNodes.forEach(node => { if (node.nodeType === 1) { discover(node); if (node.matches?.(".music-credit-links")) { if (observer) observer.observe(node); else hydrate(node); } } })));
  for (const id of ["music-content","music-bar","fs-modal"]) { const root = $(id); if (root) { mutation.observe(root,{childList:true,subtree:true}); discover(root); } }
  window.MusicInsights = {artists:artistMarkup,album:albumMarkup,title:titleMarkup,close,names,
    entityAttrs(entity,kind) { return attributes({...entity,album_key:entity.key || entity.album_key},kind,`data-music-passive="true" data-music-name="${esc(entity.name || entity.artist || "")}"`); },
    trackFromEl(element) { return refs.get(element.querySelector("[data-music-ref]")?.dataset.musicRef); },
    current(track) {
      const fullscreenAnchor = !!anchor?.closest("#fs-modal");
      $("mbar-title").innerHTML = titleMarkup(track,false);
      $("mbar-artist").innerHTML = artistMarkup(track);
      $("fs-song-title").innerHTML = titleMarkup(track,false);
      $("fs-song-artist").innerHTML = artistMarkup(track);
      $("fs-song-album").innerHTML = albumMarkup(track);
      const album = $("mbar-album"); if (album) { album.innerHTML = albumMarkup(track); album.hidden = !track.album; }
      const artwork = $("mbar-artwork"); if (artwork) artwork.setAttribute("aria-label",track.title ? tr("Ouvrir le lecteur de {title}", {title: track.title}) : tr("Ouvrir le lecteur de musique"));
      if (anchor && !anchor.isConnected) {
        const replacement = current?.kind === "artist" ? [...$(fullscreenAnchor ? "fs-song-artist" : "mbar-artist").querySelectorAll("[data-music-name]")].find(el => el.dataset.musicName === current.name)
          : current?.name === track.album ? $(fullscreenAnchor ? "fs-song-title" : "mbar-title").querySelector("[data-music-entity]") : null;
        if (replacement) { anchor = replacement; anchor.setAttribute("aria-describedby","music-peek-title"); position(); }
        else close();
      }
    }
  };
})();
