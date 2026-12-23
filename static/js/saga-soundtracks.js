/* Bandes originales locales : index d'albums partagé, pistes intégrales dédoublonnées,
   un seul élément audio, aucune recherche externe et aucun téléchargement implicite. */
(function () {
  "use strict";
  const norm = s => String(s || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/&/g, " and ").replace(/[^a-z0-9]+/g, " ").trim();
  const music = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 18V5l12-2v13M9 8l12-2"/><ellipse cx="5.5" cy="18.5" rx="3.5" ry="2.5"/><ellipse cx="17.5" cy="16.5" rx="3.5" ry="2.5"/></svg>';
  const playIcon = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="m8 5 11 7-11 7z"/></svg>';
  const pauseIcon = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M6 5h4v14H6zm8 0h4v14h-4z"/></svg>';
  const icon = name => '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + ({ search:'<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 4 4"/>', refresh:'<path d="M20 7v5h-5M4 17v-5h5M6 7a7 7 0 0 1 12-1l2 3M4 15l2 3a7 7 0 0 0 12-1"/>', close:'<path d="m6 6 12 12M6 18 18 6"/>', grid:'<rect x="4" y="4" width="6" height="6" rx="1"/><rect x="14" y="4" width="6" height="6" rx="1"/><rect x="4" y="14" width="6" height="6" rx="1"/><rect x="14" y="14" width="6" height="6" rx="1"/>', list:'<path d="M9 6h11M9 12h11M9 18h11M4 6h1M4 12h1M4 18h1"/>', disc:'<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="3"/>', people:'<circle cx="9" cy="8" r="3"/><path d="M3 21v-3a6 6 0 0 1 12 0v3M16 5a3 3 0 0 1 0 6M18 15a5 5 0 0 1 3 5"/>', prev:'<path d="M5 5v14"/><path fill="currentColor" stroke="none" d="m19 5-11 7 11 7z"/>', next:'<path d="M19 5v14"/><path fill="currentColor" stroke="none" d="m5 5 11 7L5 19z"/>', stop:'<rect x="5" y="5" width="14" height="14" rx="1" fill="currentColor" stroke="none"/>', volume:'<path d="m11 4-6 5H2v6h3l6 5zM15 8a6 6 0 0 1 0 8M18 5a10 10 0 0 1 0 14"/>', server:'<rect x="3" y="3" width="18" height="7" rx="2"/><rect x="3" y="14" width="18" height="7" rx="2"/><path d="M7 6.5h.1M7 17.5h.1M17 7h1M17 18h1"/>', check:'<path d="m5 12 4 4L19 6"/>', more:'<circle cx="5" cy="12" r="1"/><circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/>' }[name] || '') + '</svg>';
  const aliases = {
    mcu: ["Marvel", "Avengers", "Iron Man", "Captain America", "Thor", "Black Panther", "Doctor Strange", "Guardians of the Galaxy", "Wakanda Forever", "Shang Chi", "Ant Man", "Black Widow", "The Eternals"],
    starwars: ["Star Wars", "Guerre des étoiles"], wizarding: ["Harry Potter", "Fantastic Beasts", "Animaux fantastiques"],
    middleearth: ["Lord of the Rings", "Seigneur des anneaux", "The Hobbit"], fast: ["Fast and Furious", "Furious 7", "Fast X", "Fast Five", "2 Fast 2 Furious"],
    dceu: ["Man of Steel", "Batman v Superman", "Justice League", "Wonder Woman", "Aquaman", "Suicide Squad", "Shazam", "Black Adam", "Blue Beetle"],
    xmen: ["X Men", "Deadpool", "The Wolverine", "Logan"], jurassic: ["Jurassic Park", "Jurassic World"], mi: ["Mission Impossible"],
    bond: ["James Bond", "No Time to Die", "Skyfall", "Casino Royale", "Quantum of Solace", "Spectre"], alienpredator: ["Alien", "Predator", "Prometheus"],
    pirates: ["Pirates of the Caribbean", "Pirates des Caraïbes"], despicable: ["Despicable Me", "Minions", "Moi moche et méchant"],
    httyd: ["How to Train Your Dragon"], iceage: ["Ice Age", "Âge de glace"], indy: ["Indiana Jones"],
    bttf: ["Back to the Future", "Retour vers le futur"], apes: ["Planet of the Apes", "Planète des singes"],
  };
  let library = null, libraryAt = 0, pendingLibrary = null, libraryVersion = 0;
  const sets = new Map(), albums = new Map();
  let audio = null, queue = [], qi = -1, playingId = "", enteredId = "", generation = 0, panel = null, panelId = "", panelData = null, panelSeq = 0, returnFocus = null;
  let blocked = false, message = "", seeking = false, currentDefinition = null;
  let facetKind = "", facetValue = "", navMode = "all", displayMode = "list", previewId = "";
  const auto = () => { try { return localStorage.getItem("cv_saga_soundtrack_auto") !== "0"; } catch (_) { return true; } };
  const clock = value => { value = Math.max(0, Math.floor(+value || 0)); return Math.floor(value / 60) + ":" + String(value % 60).padStart(2, "0"); };
  const active = () => (window.App?.view || document.body.dataset.cvView) === "sagas";
  const cover = t => t ? API.musicCoverUrl(t.cover_id || t.id) : "";
  function artwork(t, cls = "", eager = false) {
    return `<span class="cv-score-art ${cls}" data-score-art data-score-art-key="${esc(cover(t))}">${music}${t ? `<img src="${esc(cover(t))}" alt="" loading="${eager ? "eager" : "lazy"}" decoding="async">` : ""}</span>`;
  }
  function setArtwork(host, t) {
    const key = cover(t); if (host.dataset.scoreArtKey === key) return;
    host.dataset.scoreArtKey = key; host.classList.remove("is-missing");
    host.innerHTML = music + (t ? `<img src="${esc(key)}" alt="" decoding="async">` : "");
  }
  document.addEventListener("error", e => { if (e.target.matches?.("[data-score-art] > img")) e.target.parentElement.classList.add("is-missing"); }, true);
  function paintPreview(t) {
    if (!panel || !t) return;
    const host = panel.querySelector("[data-score-preview]");
    if (host.dataset.trackId === String(t.id)) return;
    host.dataset.trackId = String(t.id);
    host.innerHTML = `<button type="button" class="cv-saga-score__preview-close" data-score-preview-close aria-label="Revenir aux pistes">${icon("close")}</button>${artwork(t, "cv-saga-score__preview-art", true)}<div class="cv-saga-score__preview-copy"><h3 data-no-tr>${esc(t.title || tr("Bande originale"))}</h3><p data-no-tr>${esc(t.artist || tr("Compositeur non renseigné"))}</p><small data-no-tr>${esc(t.album || tr("Bande originale"))}</small><span class="cv-saga-score__available">${icon("server")}Sur ton serveur<span>${icon("check")}</span></span></div>`;
  }

  async function localLibrary(fresh) {
    if (fresh) { library = null; libraryAt = 0; sets.clear(); albums.clear(); pendingLibrary = null; libraryVersion++; }
    if (library && Date.now() - libraryAt < 60000) return library;
    if (pendingLibrary) return pendingLibrary;
    const version = libraryVersion;
    const request = (async () => {
      const raw = await API.musicAlbums();
      const list = Array.isArray(raw) ? raw : raw?.albums;
      if (!Array.isArray(list)) throw Error("Catalogue musical indisponible");
      const tracks = [], ids = new Set(); let offset = 0;
      // Les morceaux classés « Films » peuvent appartenir à une compilation :
      // les parcourir aussi, sans la limite de 40 résultats de la recherche.
      if (typeof API.musicCatalog === "function") for (;;) {
        const page = await API.musicCatalog({ genre: "Films", limit: 500, offset });
        const part = Array.isArray(page) ? page : page?.tracks || [];
        part.forEach(t => { if (t.id != null && !ids.has(String(t.id))) { ids.add(String(t.id)); tracks.push(t); } });
        const next = +page?.next_offset || offset + part.length;
        if (!page?.has_more || !part.length || next <= offset) break;
        offset = next;
      }
      const value = { albums: list.map(a => ({ ...a, _title: norm(a.album) })), tracks };
      if (version === libraryVersion) { library = value; libraryAt = Date.now(); }
      return value;
    })();
    pendingLibrary = request;
    try { return await request; } finally { if (pendingLibrary === request) pendingLibrary = null; }
  }
  async function definition(u) {
    if (u.entries) return u;
    const key = u.id + "|release", hit = typeof _uvCache !== "undefined" && _uvCache.get(key);
    if (hit && Date.now() - hit.ts < 60000) return hit.data;
    const data = await API.universe(u.id, "release");
    if (typeof _uvCache !== "undefined") _uvCache.set(key, { data, ts: Date.now() });
    return data;
  }
  function termsFor(d) {
    const values = [d.name.replace(/\([^)]*\)/g, ""), ...(aliases[d.id] || []), ...(d.entries || []).map(e => e.title)];
    return [...new Set(values.map(norm).map(t => t.replace(/\b(collection|saga|univers|universe|cinematic)\b/g, "").replace(/\s+/g, " ").trim()).filter(t => t.length >= 4))];
  }
  const matches = (title, terms) => terms.some(term => (" " + norm(title) + " ").includes(" " + term + " "));
  const compilation = album => /\b(best of|very best|greatest|anthology|anthologie|sci fi and fantasy|cinema|movie themes|film music collection)\b/.test(norm(album));
  function soundtrackAlbum(a, terms) {
    if (!matches(a.album, terms)) return false;
    const genre = norm((a.genres || []).join(" ")), name = a._title || norm(a.album);
    const score = /\b(soundtrack|score|ost|bande originale|original motion picture|original music|musique de film|films|bandes originales)\b/;
    if (score.test(genre + " " + name)) return true;
    // Sans métadonnées de genre, un nom exact reste utilisable. Une piste pop
    // contenant seulement « Fast » n'est jamais assimilée à Fast & Furious.
    return !genre && terms.some(t => t === name && (t.length >= 6 || t.includes(" ")));
  }
  async function load(u, fresh = false) {
    if (!fresh && sets.has(u.id) && Date.now() - sets.get(u.id).at < 60000) return sets.get(u.id).value;
    const local = localLibrary(fresh), version = libraryVersion;
    const [d, lib] = await Promise.all([definition(u), local]);
    const terms = termsFor(d), selected = lib.albums.filter(a => soundtrackAlbum(a, terms));
    const all = [], seen = new Set(), failures = [];
    const put = t => { if (t?.id == null || seen.has(String(t.id))) return; seen.add(String(t.id)); all.push(t); };
    let index = 0;
    await Promise.all(Array.from({ length: Math.min(3, selected.length) }, async () => {
      for (;;) {
        const a = selected[index++]; if (!a) return;
        try {
          if (!albums.has(a.key)) {
            const raw = await API.musicAlbum(a.key);
            const tracks = Array.isArray(raw) ? raw : raw?.tracks;
            if (!Array.isArray(tracks)) throw Error("Album indisponible");
            albums.set(a.key, tracks); while (albums.size > 100) albums.delete(albums.keys().next().value);
          }
          albums.get(a.key).filter(t => !compilation(a.album) || matches(t.title, terms)).forEach(t => put({ ...t, album: t.album || a.album, artist: t.artist || a.artist, cover_id: t.cover_id || a.cover_id, album_key: a.key }));
        } catch (_) { failures.push(a.album); }
      }
    }));
    lib.tracks.filter(t => matches(compilation(t.album) ? t.title : [t.title, t.album].filter(Boolean).join(" "), terms)).forEach(put);
    all.sort((a, b) => String(a.album || "").localeCompare(String(b.album || ""), "fr") || (+a.disc_no || 0) - (+b.disc_no || 0) || (+a.track_no || 0) - (+b.track_no || 0) || String(a.title).localeCompare(String(b.title), "fr"));
    const value = { definition: d, tracks: all, failures, albums: selected.length };
    if (version === libraryVersion) sets.set(u.id, { value, at: Date.now() }); while (sets.size > 32) sets.delete(sets.keys().next().value);
    return value;
  }
  function ensureAudio() {
    if (audio) return audio;
    audio = document.createElement("audio"); audio.id = "cv-saga-audio"; audio.preload = "none"; audio.volume = .25; document.body.append(audio);
    ["play", "pause", "timeupdate", "durationchange", "loadedmetadata", "ended"].forEach(event => audio.addEventListener(event, sync));
    audio.addEventListener("ended", () => { if (active() && qi + 1 < queue.length) playAt(qi + 1); });
    audio.addEventListener("error", () => { blocked = false; message = tr("Cette piste est momentanément indisponible. Choisis une autre piste."); sync(); });
    return audio;
  }
  function sync() {
    const t = queue[qi], playing = !!audio && !audio.paused && !audio.ended, time = audio?.currentTime || 0, duration = audio?.duration || +t?.duration || 0;
    document.querySelectorAll("[data-uv-music]").forEach(b => b.classList.toggle("is-playing", b.dataset.uvMusic === playingId && playing));
    document.querySelectorAll(".uv-score-bar").forEach(bar => {
      const same = bar.dataset.scoreSaga === playingId, shown = same && t ? t : bar._cvScoreTracks?.[0];
      bar.classList.toggle("is-playing", same && playing);
      bar.querySelector("[data-score-title]").textContent = shown?.title || bar.dataset.scoreLabel || tr("Bandes-son sur ton serveur");
      bar.querySelector("[data-score-state]").textContent = same && message ? message : shown ? [shown.artist, shown.album].filter(Boolean).join(" · ") : tr("Bibliothèque musicale locale");
      bar.querySelector("[data-score-status]").textContent = same && playing ? "En lecture" : same && t ? "En pause" : "Bande originale";
      setArtwork(bar.querySelector("[data-score-art]"), shown);
      const b = bar.querySelector("[data-score-toggle]"); b.disabled = !shown; b.innerHTML = playing && same ? pauseIcon : playIcon; b.setAttribute("aria-label", playing && same ? "Mettre la bande-son en pause" : "Lire la bande-son");
      bar.querySelector("[data-score-prev]").disabled = !same || qi <= 0;
      bar.querySelector("[data-score-next]").disabled = !same || qi + 1 >= queue.length;
      bar.querySelector("[data-score-bar-time]").textContent = `${clock(same ? time : 0)} / ${clock(same ? duration : shown?.duration)}`;
      const seek = bar.querySelector("[data-score-bar-seek]"); seek.disabled = !same || !Number.isFinite(duration) || duration <= 0;
      if (document.activeElement !== seek) seek.value = same && duration > 0 ? String(time / duration * 1000) : "0";
    });
    if (!panel?.open) return;
    panel.classList.toggle("is-playing", panelId === playingId && playing);
    panel.querySelectorAll("[data-score-track]").forEach(b => { const on = panelId === playingId && b.dataset.scoreTrack === String(t?.id); b.closest(".cv-saga-score__track").classList.toggle("is-current", on); b.setAttribute("aria-pressed", String(on && playing)); });
    const now = panelId === playingId && t ? t : panelData?.tracks.find(track => String(track.id) === previewId) || panelData?.tracks[0];
    panel.querySelector("[data-score-now]").textContent = now?.title || tr("Choisis une piste");
    panel.querySelector("[data-score-now-artist]").textContent = now?.artist || tr("Bandes originales locales");
    panel.querySelector("[data-score-now-album]").textContent = now?.album || "";
    setArtwork(panel.querySelector("[data-score-now-art]"), now);
    paintPreview(panelData?.tracks.find(track => String(track.id) === previewId) || now);
    const incomplete = panelData?.failures.length ? tr("Certains albums ne sont pas joignables. Actualise pour réessayer.") : "";
    panel.querySelector("[data-score-message]").textContent = panelId === playingId ? message || incomplete : incomplete;
    const p = panel.querySelector("[data-score-toggle]"); p.disabled = !now; p.innerHTML = playing && panelId === playingId ? pauseIcon : playIcon;
    p.setAttribute("aria-label", playing && panelId === playingId ? "Mettre en pause" : "Lecture");
    panel.querySelector("[data-score-prev]").disabled = panelId !== playingId || qi <= 0;
    panel.querySelector("[data-score-next]").disabled = panelId !== playingId || qi + 1 >= queue.length;
    panel.querySelector("[data-score-stop]").disabled = panelId !== playingId || !t;
    panel.querySelector("[data-score-elapsed]").textContent = clock(panelId === playingId ? time : 0);
    panel.querySelector("[data-score-time]").textContent = clock(panelId === playingId ? duration : now?.duration);
    const seek = panel.querySelector("[data-score-seek]"); seek.disabled = panelId !== playingId || !Number.isFinite(duration) || duration <= 0;
    if (!seeking) seek.value = panelId === playingId && duration > 0 ? String(time / duration * 1000) : "0";
    panel.style.setProperty("--cv-score-progress", `${panelId === playingId && duration > 0 ? time / duration * 100 : 0}%`);
  }
  function stop(clear = false) {
    if (audio) audio.pause(); blocked = false; message = "";
    if (clear) { queue = []; qi = -1; playingId = ""; if (audio) { audio.removeAttribute("src"); audio.load(); } }
    sync();
  }
  async function playAt(index) {
    const t = queue[index]; if (!t || !active()) return;
    const a = ensureAudio(); qi = index; blocked = false; message = ""; if (panelId === playingId) previewId = String(t.id);
    a.src = API.musicStreamUrl(t.id); sync();
    try { await a.play(); } catch (error) { if (queue[qi] === t && error?.name !== "AbortError") { blocked = true; message = tr("Appuie sur Lecture pour écouter la bande-son."); sync(); } }
  }
  function toggle() {
    if (!audio || !queue[qi]) return;
    if (!audio.paused) { audio.pause(); return; }
    blocked = false; message = ""; audio.play().catch(() => { message = tr("Lecture indisponible pour le moment."); sync(); });
  }
  function start(id, tracks, index) { generation++; stop(true); playingId = id; queue = tracks.slice(); playAt(index); }
  // Une vidéo, une radio ou le lecteur musique prennent immédiatement la main.
  document.addEventListener("play", event => {
    const media = event.target;
    if (media === audio) {
      document.querySelectorAll("audio,video").forEach(other => { if (other !== audio && !other.paused && !other.muted && other.volume > 0) other.pause(); });
      window.stopAllTrailers?.();
    } else if ((media instanceof HTMLMediaElement) && !media.muted && media.volume > 0) { generation++; if (audio && !audio.paused) stop(); }
  }, true);
  function paintFilters() {
    const tracks = panelData?.tracks || [], counts = new Map(), kind = navMode === "albums" ? "album" : "artist";
    tracks.forEach(t => { const value = t[kind] || (kind === "album" ? "Album non renseigné" : "Compositeur non renseigné"); counts.set(value, (counts.get(value) || 0) + 1); });
    panel.querySelectorAll("[data-score-nav]").forEach(b => { const on = b.dataset.scoreNav === navMode; b.classList.toggle("is-selected", on); b.setAttribute("aria-pressed", String(on)); });
    panel.querySelector("[data-score-all-count]").textContent = tracks.length;
    panel.querySelector("[data-score-facets]").innerHTML = [...counts].sort((a,b) => a[0].localeCompare(b[0], "fr")).map(([value,count]) => `<button type="button" data-score-facet="${esc(value)}" data-score-facet-kind="${kind}" class="${facetKind === kind && facetValue === value ? "is-selected" : ""}" aria-pressed="${facetKind === kind && facetValue === value}"><span data-no-tr>${esc(value === "Album non renseigné" || value === "Compositeur non renseigné" ? tr(value) : value)}</span><small>${count}</small></button>`).join("");
  }
  function paintTracks(filter = "") {
    if (!panel) return;
    const tracks = panelData?.tracks || [], q = norm(filter), shown = tracks.filter(t => (!facetKind || (t[facetKind] || (facetKind === "album" ? "Album non renseigné" : "Compositeur non renseigné")) === facetValue) && (!q || norm([t.title, t.artist, t.album].join(" ")).includes(q)));
    panel.querySelector("[data-score-count]").textContent = trn(shown.length, "{n} piste sur ton serveur", "{n} pistes sur ton serveur");
    panel.querySelector("[data-score-tracks]").innerHTML = shown.length ? shown.map(t => `<article class="cv-saga-score__track"><button type="button" class="cv-saga-score__track-main" data-score-track="${esc(String(t.id))}" aria-pressed="false"><span class="cv-saga-score__playing-bars" aria-hidden="true"><i></i><i></i><i></i></span>${artwork(t)}<span class="cv-saga-score__track-copy" data-no-tr><strong>${esc(t.title || tr("Bande originale"))}</strong><span>${esc(t.artist || tr("Compositeur non renseigné"))}</span><small>${esc(t.album || tr("Bande originale"))}</small></span><time>${clock(t.duration)}</time></button><button type="button" class="cv-saga-score__inspect" data-score-inspect="${esc(String(t.id))}" aria-label="${esc(tr("Aperçu : {title}", {title: t.title || tr("Bande originale")}))}">${icon("more")}</button></article>`).join("") : `<div class="cv-saga-score__empty">${music}<h3>${q || facetKind ? "Aucune piste pour ce filtre" : "Aucune bande-son locale trouvée"}</h3><p>${q || facetKind ? "Essaie un autre titre, album ou compositeur." : "Aucun album ni morceau de ta bibliothèque ne correspond aux titres de cette saga. Actualise après un ajout à la bibliothèque."}</p></div>`;
    if (panelData?.failures.length) panel.querySelector("[data-score-message]").textContent = "Certains albums ne sont pas joignables. Actualise pour réessayer.";
    sync();
  }
  async function populate(u, fresh) {
    const token = ++panelSeq; panelData = null;
    panel.querySelector("[data-score-tracks]").innerHTML = '<p class="cv-saga-score__loading" role="status">Recherche des bandes originales de cette saga dans ta bibliothèque…</p>';
    try {
      const data = await load(u, fresh);
      if (!panel?.open || token !== panelSeq) return;
      panelData = data; paintFilters(); paintTracks(panel.querySelector("[data-score-filter]").value);
    } catch (_) { if (panel?.open && token === panelSeq) panel.querySelector("[data-score-tracks]").innerHTML = '<p class="cv-saga-score__loading" role="alert">La bibliothèque musicale ne répond pas. Utilise Actualiser pour réessayer.</p>'; }
  }
  function open(u) {
    if (panel?.open) panel.close();
    returnFocus = document.activeElement; panelId = u.id; facetKind = ""; facetValue = ""; navMode = "all"; displayMode = "list"; previewId = "";
    if (!panel) {
      panel = document.createElement("dialog"); panel.id = "cv-saga-score"; panel.className = "cv-saga-score"; panel.setAttribute("aria-labelledby", "cv-saga-score-title"); document.body.append(panel);
      panel.addEventListener("close", () => { panelSeq++; panelData = null; if (returnFocus?.isConnected) returnFocus.focus({ preventScroll: true }); });
      panel.addEventListener("click", event => {
        const b = event.target.closest("button"); if (!b) return;
        if (b.hasAttribute("data-score-close")) panel.close();
        else if (b.hasAttribute("data-score-refresh")) populate(currentDefinition, true);
        else if (b.hasAttribute("data-score-toggle")) { if (panelId === playingId && queue[qi]) toggle(); else if (panelData?.tracks.length) { const index = panelData.tracks.findIndex(t => String(t.id) === previewId); start(panelId,panelData.tracks,Math.max(0,index)); } }
        else if (b.hasAttribute("data-score-stop")) { stop(); if (audio && Number.isFinite(audio.duration)) audio.currentTime = 0; }
        else if (b.hasAttribute("data-score-prev")) playAt(qi - 1);
        else if (b.hasAttribute("data-score-next")) playAt(qi + 1);
        else if (b.hasAttribute("data-score-nav")) { navMode = b.dataset.scoreNav; facetKind = ""; facetValue = ""; paintFilters(); paintTracks(panel.querySelector("[data-score-filter]").value); }
        else if (b.hasAttribute("data-score-facet")) { const on = facetValue === b.dataset.scoreFacet && facetKind === b.dataset.scoreFacetKind; facetKind = on ? "" : b.dataset.scoreFacetKind; facetValue = on ? "" : b.dataset.scoreFacet; paintFilters(); paintTracks(panel.querySelector("[data-score-filter]").value); }
        else if (b.hasAttribute("data-score-layout")) { displayMode = b.dataset.scoreLayout; panel.classList.toggle("is-grid", displayMode === "grid"); panel.querySelectorAll("[data-score-layout]").forEach(button => { const on = button.dataset.scoreLayout === displayMode; button.classList.toggle("is-selected", on); button.setAttribute("aria-pressed", String(on)); }); }
        else if (b.hasAttribute("data-score-inspect")) { previewId = b.dataset.scoreInspect; paintPreview(panelData?.tracks.find(t => String(t.id) === previewId)); panel.classList.add("is-inspecting"); }
        else if (b.hasAttribute("data-score-preview-close")) { panel.classList.remove("is-inspecting"); [...panel.querySelectorAll("[data-score-inspect]")].find(button => button.dataset.scoreInspect === previewId)?.focus(); }
        else if (b.dataset.scoreTrack && panelData) { const i = panelData.tracks.findIndex(t => String(t.id) === b.dataset.scoreTrack); if (i >= 0) start(panelId, panelData.tracks, i); }
      });
      panel.addEventListener("focusin", event => { const b = event.target.closest("[data-score-track]"); if (b) { previewId = b.dataset.scoreTrack; paintPreview(panelData?.tracks.find(t => String(t.id) === previewId)); } });
      panel.addEventListener("input", event => {
        const e = event.target;
        if (e.hasAttribute("data-score-filter")) paintTracks(e.value);
        else if (e.hasAttribute("data-score-volume")) ensureAudio().volume = +e.value / 100;
        else if (e.hasAttribute("data-score-seek")) { seeking = true; if (Number.isFinite(audio?.duration)) audio.currentTime = audio.duration * +e.value / 1000; }
      });
      panel.addEventListener("change", event => { seeking = false; if (event.target.hasAttribute("data-score-auto")) { try { localStorage.setItem("cv_saga_soundtrack_auto", event.target.checked ? "1" : "0"); } catch (_) {} } });
    }
    currentDefinition = u;
    panel.classList.remove("is-grid","is-inspecting");
    panel.innerHTML = `<header class="cv-saga-score__head"><div>${music}<span><span class="cv-saga-score__eyebrow">BANDES ORIGINALES</span><h2 id="cv-saga-score-title" data-no-tr>${esc(u.name)}</h2></span></div><label class="cv-saga-score__search">${icon("search")}<span class="cv-sr-only">Filtrer les pistes</span><input type="search" data-score-filter placeholder="Un titre, un album, un compositeur…"></label><button type="button" class="cv-saga-score__refresh" data-score-refresh aria-label="Actualiser les bandes originales">${icon("refresh")}</button><button type="button" class="cv-saga-score__close" data-score-close aria-label="Fermer les bandes-son">${icon("close")}</button></header>
      <div class="cv-saga-score__body"><nav class="cv-saga-score__nav" aria-label="Filtres des bandes originales"><div class="cv-saga-score__sections"><button type="button" data-score-nav="all" class="is-selected" aria-pressed="true">${icon("grid")}<span>Tout</span><small data-score-all-count>0</small></button><button type="button" data-score-nav="albums" aria-pressed="false">${icon("disc")}<span>Albums</span></button><button type="button" data-score-nav="composers" aria-pressed="false">${icon("people")}<span>Compositeurs</span></button></div><div class="cv-saga-score__facets" data-score-facets></div></nav>
      <section class="cv-saga-score__results" aria-label="Pistes de la saga"><div class="cv-saga-score__results-head"><p class="cv-saga-score__count" data-score-count role="status"></p><div class="cv-saga-score__layouts" aria-label="Présentation des pistes"><button type="button" data-score-layout="list" class="is-selected" aria-pressed="true" aria-label="Afficher en liste">${icon("list")}</button><button type="button" data-score-layout="grid" aria-pressed="false" aria-label="Afficher en pochettes">${icon("grid")}</button></div></div><div class="cv-saga-score__tracks" data-score-tracks></div></section>
      <aside class="cv-saga-score__preview" data-score-preview aria-label="Aperçu de la bande originale"><div class="cv-saga-score__empty">${music}<p>Sélectionne une piste pour afficher sa pochette.</p></div></aside></div>
      <footer class="cv-saga-score__player"><div class="cv-saga-score__now"><span class="cv-score-art" data-score-art data-score-now-art>${music}</span><span data-no-tr><strong data-score-now>${esc(tr("Choisis une piste"))}</strong><span data-score-now-artist>${esc(tr("Bandes originales locales"))}</span><small data-score-now-album></small></span></div><div class="cv-saga-score__controls"><div class="cv-saga-score__transport"><button type="button" data-score-prev aria-label="Piste précédente">${icon("prev")}</button><button type="button" class="is-primary" data-score-toggle aria-label="Lecture">${playIcon}</button><button type="button" data-score-next aria-label="Piste suivante">${icon("next")}</button><button type="button" data-score-stop aria-label="Arrêter la musique">${icon("stop")}</button><label class="cv-saga-score__volume">${icon("volume")}<input type="range" min="0" max="100" value="${Math.round((audio?.volume ?? .25) * 100)}" data-score-volume aria-label="Volume de la bande-son"></label></div></div><div class="cv-saga-score__preferences"><label class="cv-saga-score__auto"><input type="checkbox" role="switch" data-score-auto ${auto() ? "checked" : ""}><span>Ambiance automatique</span></label><small>Uniquement les pistes présentes dans ta bibliothèque musicale.</small></div><div class="cv-saga-score__seek"><span data-score-elapsed>0:00</span><div class="cv-saga-score__seek-line"><span class="cv-saga-score__wave" aria-hidden="true">${Array.from({length:64},(_,i)=>`<i style="--cv-score-wave-h:${25 + ((i * 29 + 17) % 73)}%"></i>`).join("")}</span><input type="range" min="0" max="1000" value="0" data-score-seek aria-label="Position dans le morceau"></div><span data-score-time>0:00</span></div><p class="cv-saga-score__message" data-score-message role="status"></p></footer>`;
    panel.showModal(); sync(); populate(u, false);
  }
  function mountList(root, list) {
    const byId = new Map(list.map(u => [String(u.id), u]));
    root.querySelectorAll("[data-uv-music]").forEach(button => button.addEventListener("click", event => { event.preventDefault(); event.stopPropagation(); button.focus({ preventScroll: true }); const u = byId.get(button.dataset.uvMusic); if (u) open(u); }));
  }
  function prepare(id) { if (enteredId && enteredId !== id) { generation++; enteredId = ""; stop(true); } }
  async function enter(root, d) {
    let bar = root.querySelector(".uv-score-bar");
    if (!bar) {
      bar = document.createElement("div"); bar.className = "uv-score-bar"; bar.hidden = true; bar.dataset.scoreSaga = d.id; bar.dataset.scoreLabel = tr("Recherche des bandes-son locales…");
      bar.innerHTML = `${artwork(null,"uv-score-bar__art",true)}<span class="uv-score-bar__copy"><small><i aria-hidden="true"></i><span data-score-status>Bande originale</span></small><strong data-score-title data-no-tr></strong><span data-score-state data-no-tr></span></span><span class="uv-score-bar__transport"><button type="button" data-score-prev aria-label="Bande-son précédente">${icon("prev")}</button><button type="button" data-score-toggle aria-label="Lecture">${playIcon}</button><button type="button" data-score-next aria-label="Bande-son suivante">${icon("next")}</button></span><button type="button" data-score-open>${icon("list")}<span>Bandes originales</span></button><span class="uv-score-bar__progress"><input type="range" min="0" max="1000" value="0" data-score-bar-seek aria-label="Position de la bande-son"><time data-score-bar-time>0:00 / 0:00</time></span>`;
      (root.querySelector(".uv-hero__content") || root.querySelector(".uv-hero"))?.append(bar);
      bar.querySelector("[data-score-toggle]").addEventListener("click", () => { if (playingId === d.id && queue[qi]) toggle(); else if (bar._cvScoreTracks?.length) start(d.id,bar._cvScoreTracks,0); }); bar.querySelector("[data-score-open]").addEventListener("click", () => open(d));
      bar.querySelector("[data-score-prev]").addEventListener("click", () => playAt(qi - 1)); bar.querySelector("[data-score-next]").addEventListener("click", () => playAt(qi + 1));
      bar.querySelector("[data-score-bar-seek]").addEventListener("input", e => { if (Number.isFinite(audio?.duration)) audio.currentTime = audio.duration * +e.target.value / 1000; });
    }
    sync();
    if (enteredId === d.id) {
      const cached = sets.get(d.id)?.value;
      if (cached) { bar.hidden = !cached.tracks.length; bar._cvScoreTracks = cached.tracks; bar.dataset.scoreLabel = cached.tracks.length ? tr("{n} pistes de cette saga sur ton serveur", {n: cached.tracks.length}) : tr("Aucune bande-son locale pour cette saga"); sync(); }
      return;
    }
    enteredId = d.id; const token = ++generation;
    if (playingId !== d.id) stop(true);
    try {
      const data = await load(d);
      if (!active() || enteredId !== d.id) return;
      bar.hidden = !data.tracks.length; bar._cvScoreTracks = data.tracks; bar.dataset.scoreLabel = data.tracks.length ? trn(data.tracks.length, "{n} piste de cette saga sur ton serveur", "{n} pistes de cette saga sur ton serveur") : tr("Aucune bande-son locale pour cette saga"); sync();
      if (token !== generation) return;
      if (auto() && data.tracks.length && !(playingId === d.id && queue.length)) { playingId = d.id; queue = data.tracks.slice(); playAt(0); }
    } catch (_) { if (token === generation) { bar.dataset.scoreLabel = tr("Bandes-son momentanément indisponibles"); sync(); } }
  }
  function leave() { generation++; enteredId = ""; stop(true); if (panel?.open) panel.close(); }
  new MutationObserver(() => { if (!active()) leave(); }).observe(document.body, { attributes: true, attributeFilter: ["data-cv-view"] });
  window.CvSagaSoundtracks = Object.freeze({ mountList, enter, prepare, leave, open });
})();
