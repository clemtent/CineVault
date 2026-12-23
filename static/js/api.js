/* api.js — thin wrapper around the Flask REST API */

const API = {
  BASE: "",

  _headers() {
    const h = { "Content-Type": "application/json" };
    const t = localStorage.getItem("cv_token");
    if (t) h["X-Auth-Token"] = t;
    return h;
  },

  async get(path) {
    const r = await fetch(this.BASE + path, { headers: this._headers() });
    if (!r.ok) { if (r.status === 401) await this._check401(r, path); throw new Error(`${r.status} ${r.statusText}`); }
    return r.json();
  },

  async post(path, body) {
    const r = await fetch(this.BASE + path, {
      method: "POST",
      headers: this._headers(),
      body: JSON.stringify(body),
    });
    if (!r.ok) { if (r.status === 401) await this._check401(r, path); throw new Error(`${r.status} ${r.statusText}`); }
    return r.json();
  },

  async patch(path, body) {
    const r = await fetch(this.BASE + path, {
      method: "PATCH",
      headers: this._headers(),
      body: JSON.stringify(body),
    });
    if (!r.ok) { if (r.status === 401) await this._check401(r, path); throw new Error(`${r.status} ${r.statusText}`); }
    return r.json();
  },

  /* ── Session expirée (R14) ────────────────────────────────────
     Un jeton PRÉSENTÉ mais refusé → 401. Le serveur précise {error:"auth_expired"}
     sur les routes de progression ; ailleurs (favoris, médias…) c'est {error:"auth"}
     ou rien : on vérifie alors le jeton via /api/auth/me avant de conclure (un 401
     « compte requis à distance » ne doit pas déconnecter un jeton valide).
     Conclusion : événement `cv:auth-expired` envoyé UNE fois (app.js ramène à
     l'écran de connexion) ; `_authExpiredSent` est remis à zéro à la reconnexion. */
  _authExpiredSent: false,
  _authCheckP: null,
  async _check401(r, path) {
    if (this._authExpiredSent || !this._tk()) return;
    if (/^\/api\/auth\/(login|register|logout|me)\b/.test(String(path || ""))) return;
    let err = "";
    try { const j = await r.clone().json(); err = (j && j.error) || ""; } catch (_) {}
    if (err !== "auth_expired") {
      // Une seule vérification à la fois (plusieurs requêtes peuvent échouer ensemble).
      if (!this._authCheckP) {
        this._authCheckP = fetch(this.BASE + "/api/auth/me", { headers: this._headers() })
          .then(me => me.status === 401).catch(() => false)
          .finally(() => { setTimeout(() => { this._authCheckP = null; }, 5000); });
      }
      if (!(await this._authCheckP)) return;
    }
    if (this._authExpiredSent) return;
    this._authExpiredSent = true;
    try { window.dispatchEvent(new CustomEvent("cv:auth-expired", { detail: { path, error: err || "auth" } })); } catch (_) {}
  },

  imageUrl(tmdbPath, size = "w342") {
    if (!tmdbPath) return null;
    return `/api/image?path=${encodeURIComponent(tmdbPath)}&size=${size}`;
  },

  /* Ce navigateur sait-il décoder du H.265/HEVC ? C'est LA condition de la vraie 4K :
     en H.264 le serveur doit rabaisser à 1080p (la 4K H.264 n'est décodée quasiment
     nulle part), d'où une image « pas vraiment 4K ». Chrome ≥ 107, Edge et Safari
     savent le faire quand le décodage matériel est là ; Firefox non. Testé une fois. */
  _hevcOK: null,
  hevcSupported() {
    if (this._hevcOK !== null) return this._hevcOK;
    let ok = false;
    const types = [
      'video/mp4; codecs="hvc1.1.6.L153.B0"',   // 4K Main
      'video/mp4; codecs="hvc1.2.4.L153.B0"',   // 4K Main10 (10 bits / HDR)
      'video/mp4; codecs="hev1.1.6.L93.B0"',
    ];
    try {
      const v = document.createElement("video");
      ok = types.some(t => v.canPlayType(t) === "probably" || v.canPlayType(t) === "maybe");
    } catch (_) {}
    if (!ok && window.MediaSource && MediaSource.isTypeSupported) {
      try { ok = types.some(t => MediaSource.isTypeSupported(t)); } catch (_) {}
    }
    this._hevcOK = ok;
    return ok;
  },

  /* Et l'AV1 ? Chrome, Edge et Firefox le décodent tous nativement, contrairement au
     HEVC. C'est donc la SEULE façon de recevoir de la vraie 4K dans un navigateur qui
     n'a pas l'extension HEVC de Windows. Le serveur n'encode en AV1 que si son GPU
     sait le faire (RTX 40 et plus), sinon il retombe sur du 1080p H.264. */
  _av1OK: null,
  av1Supported() {
    if (this._av1OK !== null) return this._av1OK;
    let ok = false;
    const types = [
      'video/mp4; codecs="av01.0.08M.08"',   // 4K profil Main
      'video/mp4; codecs="av01.0.08M.10"',   // 10 bits
    ];
    try {
      const v = document.createElement("video");
      ok = types.some(t => v.canPlayType(t) === "probably" || v.canPlayType(t) === "maybe");
    } catch (_) {}
    if (!ok && window.MediaSource && MediaSource.isTypeSupported) {
      try { ok = types.some(t => MediaSource.isTypeSupported(t)); } catch (_) {}
    }
    this._av1OK = ok;
    return ok;
  },

  streamUrl(filePath, startSec = 0, audioIdx = null, quality = "native", compat = false, { copy = false } = {}) {
    let url = `/api/stream?path=${encodeURIComponent(filePath)}`;
    if (startSec > 0) url += `&t=${startSec}`;
    if (audioIdx !== null && audioIdx !== undefined) url += `&audio=${audioIdx}`;
    if (quality && quality !== "native") url += `&quality=${encodeURIComponent(quality)}`;
    if (compat) url += `&compat=1`;   // secours : ré-encode H.264 baseline + AAC (max compatibilité)
    if (copy && !compat) url += `&copy=1`;
    // On DIT au serveur ce qu'on sait lire (0 comme 1) : sans ça il devait deviner, et
    // dans le doute il servait du 1080p H.264 — la 4K n'arrivait jamais au navigateur.
    if (!compat) url += `&hevc=${this.hevcSupported() ? 1 : 0}&av1=${this.av1Supported() ? 1 : 0}`;
    // PLAY-09 : identifiant de CE lecteur (clé de flux « ip~sid|fichier » côté serveur) —
    // deux appareils derrière la même IP ne se coupent plus mutuellement leur ffmpeg.
    url += `&sid=${this._sid()}`;
    // C1 : une balise <video> n'envoie pas l'en-tête X-Auth-Token → jeton dans l'URL.
    return this.withTk(url);
  },
  // Généré UNE fois par page (= une instance de lecteur) : [A-Za-z0-9_-]{16}.
  _sidVal: "",
  _sid() {
    if (this._sidVal) return this._sidVal;
    let s = "";
    try {
      const a = new Uint8Array(12); crypto.getRandomValues(a);
      s = Array.from(a, b => b.toString(16).padStart(2, "0")).join("");
    } catch (_) {
      s = (Date.now().toString(36) + Math.random().toString(36).slice(2) + "00000000").slice(0, 16);
    }
    this._sidVal = "w" + s.replace(/[^A-Za-z0-9_-]/g, "").slice(0, 23);
    return this._sidVal;
  },

  /* Movies */
  movies()                      { return this.get("/api/movies"); },
  movieDetail(fp)               { return this.get(`/api/movies/detail?path=${encodeURIComponent(fp)}`); },
  movieLocation(fp)             { return this.get(`/api/movies/location?path=${encodeURIComponent(fp)}`); },
  seriesLocation(sk)            { return this.get(`/api/series/location?key=${encodeURIComponent(sk)}`); },
  adminLogs(since, level)       { return this.get(`/api/admin/logs?since=${since||0}&limit=500${level?`&level=${level}`:""}`); },
  adminLibraryHealth()          { return this.get(`/api/admin/library-health?_=${Date.now()}`); },
  adminTmdbSearch(q, type)      { return this.get(`/api/admin/tmdb-search?q=${encodeURIComponent(q)}&type=${type||"movie"}`); },
  adminFixMatch(body)           { return this.post("/api/admin/fix-match", body); },
  adminDeepRescan(kinds, dry, checkReadable) { return this.post("/api/admin/deep-rescan", { kinds, dry: !!dry, check_readable: !!checkReadable }); },
  adminDeepRescanStatus()       { return this.get(`/api/admin/deep-rescan-status?_=${Date.now()}`); },
  movieProgress(fp)             { return this.get(`/api/movies/progress?path=${encodeURIComponent(fp)}`); },
  // `extra` (facultatif) : { session_id, playing } — identifie la lecture en cours pour
  // l'arbitrage multi-appareils côté serveur (ignoré par un serveur qui ne le gère pas).
  saveMovieProgress(fp, pos, dur, extra) {
    return this.post("/api/movies/progress?path=" + encodeURIComponent(fp), Object.assign({}, extra || {}, { position: pos, duration: dur }));
  },
  toggleFavorite(fp, fav)       { return this.post("/api/movies/favorite", { file_path: fp, favorite: fav }); },
  setWatchStatus(fp, status)    { return this.post("/api/movies/watch-status", { file_path: fp, status }); },
  resetProgress(fp)             { return this.post("/api/movies/progress/reset", { path: fp }); },

  /* Series */
  series()                      { return this.get("/api/series"); },
  seriesDetail(sk)              { return this.get(`/api/series/detail?key=${encodeURIComponent(sk)}`); },
  seriesCast(tmdbId)            { return this.get(`/api/series/cast?tmdb_id=${tmdbId}`); },
  seriesSimilar(tmdbId)         { return this.get(`/api/series/similar?tmdb_id=${tmdbId}`); },
  rt(title, year, type)         { return this.get(`/api/rt?title=${encodeURIComponent(title)}&year=${year || 0}&type=${type || "movie"}`); },
  trending(win)                 { return this.get(`/api/trending?window=${win || "week"}`); },
  seriesProgress(fp)            { return this.get(`/api/series/progress?path=${encodeURIComponent(fp)}`); },
  /* Sauvegarde de progression qui SURVIT à la fermeture de l'onglet (keepalive : le
     navigateur termine la requête même si la page disparaît). sendBeacon ne conviendrait
     pas — il ne sait pas envoyer l'en-tête d'authentification. */
  saveProgressBeacon(fp, pos, dur, isSeries, extra) {
    const path = (isSeries ? "/api/series/progress?path=" : "/api/movies/progress?path=") + encodeURIComponent(fp);
    try {
      fetch(this.BASE + path, {
        method: "POST", headers: this._headers(), keepalive: true,
        body: JSON.stringify(Object.assign({}, extra || {}, { position: pos, duration: dur })),
      }).catch(() => {});
    } catch (_) {}
  },

  saveSeriesProgress(fp, pos, dur, extra) {
    return this.post("/api/series/progress?path=" + encodeURIComponent(fp), Object.assign({}, extra || {}, { position: pos, duration: dur }));
  },

  /* SSE scan (admin) — EventSource n'envoie pas d'en-tête : jeton dans l'URL (C1). */
  scanMoviesUrl()   { return this.withTk("/api/scan/movies"); },
  scanSeriesUrl()   { return this.withTk("/api/scan/series"); },

  /* Home page */
  home()                        { return this.get("/api/home"); },
  recommendations()             { return this.get("/api/recommendations"); },
  watchActivity(tmdbId, type="movie") { return this.get(`/api/watch-activity?tmdb_id=${tmdbId}&type=${type}`); },
  myCountries()                 { return this.get("/api/me/countries"); },
  spotifySoundtrack(q, series, tmdb) { return this.get(`/api/spotify/soundtrack?q=${encodeURIComponent(q)}${series ? "&series=1" : ""}${+tmdb > 0 ? "&tmdb=" + +tmdb : ""}`); },
  trailer(tmdbId, type="movie", title="") { return this.get(`/api/trailer?tmdb_id=${tmdbId}&type=${encodeURIComponent(type)}&title=${encodeURIComponent(title)}`); },

  /* Player */
  duration(filePath)  { return this.get(`/api/duration?path=${encodeURIComponent(filePath)}`); },
  subtitles(filePath) { return this.get(`/api/subtitles?path=${encodeURIComponent(filePath)}`); },
  subtitleUrl(subPath){ return this.withTk(`/api/subtitle?path=${encodeURIComponent(subPath)}`); },
  audioTracks(filePath) { return this.get(`/api/audio-tracks?path=${encodeURIComponent(filePath)}`); },
  // series=1 → le serveur lance aussi la détection du récap (« Précédemment dans… »).
  skipSegments(filePath, series){ return this.get(`/api/skip-segments?path=${encodeURIComponent(filePath)}${series ? "&series=1" : ""}`); },
  chapters(filePath)    { return this.get(`/api/chapters?path=${encodeURIComponent(filePath)}`); },
  qualityTracks(filePath){ return this.get(`/api/quality-tracks?path=${encodeURIComponent(filePath)}`); },
  inProgress()        { return this.get("/api/in-progress"); },
  // Saisons/épisodes présents sur le serveur vs existants (TMDB) → pastille « 3/5 saisons ».
  seriesMissing(showKey){ return this.get(`/api/series/missing?key=${encodeURIComponent(showKey)}`); },
  nowWatching()       { return this.get("/api/now-watching"); },
  actor(name)          { return this.get(`/api/actor?name=${encodeURIComponent(name)}`); },
  actorDetail(name, id){ return this.get(`/api/actor-detail?name=${encodeURIComponent(name)}${id ? '&id='+encodeURIComponent(id) : ''}`); },
  director(name)       { return this.get(`/api/director?name=${encodeURIComponent(name)}`); },

  /* TV en direct (IPTV) */
  liveTvChannels()     { return this.get("/api/livetv/channels"); },
  liveTvDirectory()    { return this.get("/api/livetv/directory"); },
  liveTvReport(id, hint) { return this.post(`/api/livetv/report/${encodeURIComponent(id)}`, hint || {}); },
  liveTvStreamUrl(id)  { return this.withTk(`/api/livetv/stream/${encodeURIComponent(id)}`); },

  /* Musique (façon Spotify, biblio D:\Musique) */
  musicStatus()        { return this.get("/api/music/status"); },
  musicRescan()        { return this.post("/api/music/rescan", {}); },
  musicEnrich(limit, shazam) { return this.post("/api/music/enrich", { limit, shazam }); },
  musicEnrichStatus()  { return this.get("/api/music/enrich-status"); },
  musicEnrichStop()    { return this.post("/api/music/enrich-stop", {}); },
  musicArtists()       { return this.get("/api/music/artists"); },
  musicDirectory(kind, p = {}) { const qs = new URLSearchParams({...p,limit:p.limit || 60,offset:p.offset || 0}); return this.get(`/api/music/${kind === "artists" ? "artists" : "albums"}?${qs}`); },
  musicAlbums(artist, withCredits = false) { const qs = new URLSearchParams(); if (artist) qs.set("artist",artist); if (withCredits) qs.set("credits","1"); const query = qs.toString(); return this.get(`/api/music/albums${query ? '?'+query : ''}`); },
  musicAlbum(key)      { return this.get(`/api/music/album?key=${encodeURIComponent(key)}`); },
  musicSearch(q)       { return this.get(`/api/music/search?q=${encodeURIComponent(q)}`); },
  musicLyrics(id)      { return this.get(`/api/music/lyrics/${encodeURIComponent(id)}`); },
  musicHome()          { return this.get("/api/music/home"); },
  musicRecent(offset = 0, limit = 30, asOf = "") { return this.get(`/api/music/recent?offset=${offset}&limit=${limit}${asOf ? '&as_of='+encodeURIComponent(asOf) : ''}`); },
  musicTop50()         { return this.get("/api/music/top50"); },
  musicCharts()        { return this.get("/api/music/charts"); },
  musicChart(key)      { return this.get(`/api/music/chart?key=${encodeURIComponent(key)}`); },
  musicArtistProfile(name) { return this.get(`/api/music/artist-profile?name=${encodeURIComponent(name)}`); },
  musicArtistTracks(name) { return this.get("/api/music/artist-tracks?name=" + encodeURIComponent(name)); },
  musicEntities(ids) { return this.post("/api/music/entities", {ids}); },
  musicArtistTop(name) { return this.get(`/api/music/artist-top?name=${encodeURIComponent(name)}`); },
  musicArtistSimilar(name) { return this.get(`/api/music/artist-similar?name=${encodeURIComponent(name)}`); },
  musicArtistImg(name) { return name ? this.withTk(`/api/music/artist-image?name=${encodeURIComponent(name)}`) : ""; },
  musicCatalog(p = {}) {
    const qs = Object.entries(p).filter(([, v]) => v !== "" && v != null && v !== false)
      .map(([k, v]) => `${k}=${encodeURIComponent(v)}`).join("&");
    return this.get(`/api/music/catalog${qs ? "?" + qs : ""}`);
  },
  musicMix(kind, value){ return this.get(`/api/music/mix?kind=${encodeURIComponent(kind)}${value ? '&value='+encodeURIComponent(value) : ''}`); },
  musicRadio(id, exclude, limit, extra) {
    let q = `/api/music/radio?limit=${limit || 12}`;
    if (id) q += `&id=${encodeURIComponent(id)}`;
    if (extra && extra.artist) q += `&artist=${encodeURIComponent(extra.artist)}`;
    if (extra && extra.genre)  q += `&genre=${encodeURIComponent(extra.genre)}`;
    if (extra && extra.mode)   q += `&mode=${encodeURIComponent(extra.mode)}`;
    if (exclude && exclude.length) q += `&exclude=${encodeURIComponent(exclude.join(","))}`;
    return this.get(q);
  },
  musicArtistRadio(artist, mode) { return this.musicRadio("", [], 40, { artist, mode }); },
  musicGenreRadio(genre, mode)   { return this.musicRadio("", [], 40, { genre, mode }); },
  musicPlayed(id, session_id) { return this.post("/api/music/played", { id, session_id }); },
  musicFeedback(id, action, session_id, extra) { return this.post("/api/music/feedback", { id, action, session_id, ...(extra || {}) }); },
  musicBlockTrack(id) { return this.post("/api/music/block-track", { id }); },
  musicUnblockTrack(id) { return this.post("/api/music/unblock-track", { id }); },
  musicBlockedTracks() { return this.get("/api/music/blocked-tracks"); },
  musicBlockArtist(name) { return this.post("/api/music/block-artist", { name }); },
  musicUnblockArtist(name) { return this.post("/api/music/unblock-artist", { name }); },
  musicBlockedArtists() { return this.get("/api/music/blocked-artists"); },
  musicStreamUrl(id)   { return this.withTk(`/api/music/stream/${encodeURIComponent(id)}`); },
  musicCoverUrl(id)    { return id ? this.withTk(`/api/music/cover/${encodeURIComponent(id)}`) : ""; },
  musicAlbumArt(artist, album) { return album ? this.withTk(`/api/music/album-art?artist=${encodeURIComponent(artist || "")}&album=${encodeURIComponent(album)}`) : ""; },
  /* Clips vidéo */
  mvArtists()          { return this.get("/api/music/video-artists"); },
  mvVideos(artist)     { return this.get(`/api/music/videos${artist ? '?artist='+encodeURIComponent(artist) : ''}`); },
  mvSearch(q)          { return this.get(`/api/music/video-search?q=${encodeURIComponent(q)}`); },
  mvStreamUrl(id)      { return this.withTk(`/api/music/video/stream/${encodeURIComponent(id)}`); },
  mvThumbUrl(id)       { return id ? this.withTk(`/api/music/video/thumb/${encodeURIComponent(id)}`) : ""; },
  mvYtSearch(q)        { return this.get(`/api/music/yt-search?q=${encodeURIComponent(q)}`); },
  mvYtDownload(body)   { return this.post("/api/music/yt-download", body); },
  mvDlStatus()         { return this.get("/api/music/dl-status"); },
  /* Playlists */
  plList(kind)         { return this.get(`/api/music/playlists${kind ? '?kind='+kind : ''}`); },
  plCreate(name, kind) { return this.post("/api/music/playlists", { name, kind }); },
  async plImport(body) {
    const response=await fetch(this.BASE+"/api/music/import-playlist",{method:"POST",headers:this._headers(),body:JSON.stringify(body)});
    const data=await response.json();
    if(!response.ok&&!data.error)data.error=tr("Import momentanément indisponible");
    return data;
  },
  plDelete(id)         { return this.del(`/api/music/playlists/${id}`); },
  plRename(id, name)   { return this.post(`/api/music/playlists/${id}/rename`, { name }); },
  plGet(id)            { return this.get(`/api/music/playlist/${id}`); },
  plAdd(id, itemId)    { return this.post(`/api/music/playlist/${id}/items`, { item_id: itemId }); },
  plRemove(id, itemId) { return this.del(`/api/music/playlist/${id}/items/${encodeURIComponent(itemId)}`); },
  /* Demandes de clip */
  mvReqList()          { return this.get("/api/music/requests"); },
  mvReqCreate(query)   { return this.post("/api/music/requests", { query }); },
  mvReqUpdate(id, action){ return this.post(`/api/music/requests/${id}`, { action }); },
  mvReqDelete(id)      { return this.del(`/api/music/requests/${id}`); },

  /* Canal TV */
  channels()           { return this.get("/api/channels"); },
  channelNow(kind, value, genres = "") {
    let q = `/api/channel/now?kind=${encodeURIComponent(kind)}&value=${encodeURIComponent(value)}`;
    if (genres) q += `&genres=${encodeURIComponent(genres)}`;
    return this.get(q);
  },
  channelQueue(kind, value, genres = "", limit = 40) {
    let q = `/api/channel/queue?kind=${encodeURIComponent(kind)}&value=${encodeURIComponent(value)}&limit=${limit}`;
    if (genres) q += `&genres=${encodeURIComponent(genres)}`;
    return this.get(q);
  },

  /* YouTube downloads */
  youtubeDownloads()                      { return this.get("/api/youtube-downloads"); },
  // Téléchargements YouTube « toujours à jour » (ytdl.py) : recherche, file, état
  ytSearch(q)                             { return this.get(`/api/youtube/search?q=${encodeURIComponent(q)}`); },
  ytDownload(body)                        { return this.post("/api/youtube/download", body); },
  ytJobs()                                { return this.get("/api/youtube/jobs"); },
  ytdlpStatus()                           { return this.get("/api/admin/ytdlp"); },
  ytdlpUpdate()                           { return this.post("/api/admin/ytdlp", {}); },
  youtubeThumbUrl(filePath)               { return this.withTk(`/api/youtube-downloads/thumb?path=${encodeURIComponent(filePath)}`); },

  async del(path) {
    const r = await fetch(this.BASE + path, { method: "DELETE", headers: this._headers() });
    if (!r.ok) { if (r.status === 401) await this._check401(r, path); throw new Error(`${r.status} ${r.statusText}`); }
    return r.json();
  },

  /* Demandes de films */
  tmdbSearch(q)        { return this.get(`/api/tmdb/search?q=${encodeURIComponent(q)}`); },
  tmdbDetail(type, id) { return this.get(`/api/tmdb/detail?type=${encodeURIComponent(type)}&id=${encodeURIComponent(id)}`); },
  tmdbSeason(id, s)    { return this.get(`/api/tmdb/season?id=${encodeURIComponent(id)}&season=${encodeURIComponent(s)}`); },
  requests()           { return this.get("/api/requests"); },
  async requestCreate(data) {
    const session = this._tk();
    try {
      const result = await this.post("/api/requests", data);
      if (result.request && session === this._tk()) {
        CvHouseholdRequests.record(result.request);
        document.dispatchEvent(new CustomEvent("cv:request-created", { detail: result.request }));
      }
      return result;
    } catch (error) {
      if (/^409\b/.test(error.message) && session === this._tk()) {
        CvHouseholdRequests.record(data);
        CvHouseholdRequests.refresh(true);
      }
      throw error;
    }
  },
  requestUpdate(id, d) { return this.post(`/api/requests/${id}`, d); },
  requestDelete(id)    { return this.del(`/api/requests/${id}`); },
  suggestions()        { return this.get("/api/suggestions"); },
  suggestionCreate(t)  { return this.post("/api/suggestions", { text: t }); },
  suggestionUpdate(id, s) { return this.post(`/api/suggestions/${id}`, { status: s }); },
  suggestionDelete(id) { return this.del(`/api/suggestions/${id}`); },

  /* Auth */
  async _authSubmit(path, data) {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 15000);
    try {
      const response = await fetch(this.BASE + path, {method:"POST", headers:this._headers(),
        body:JSON.stringify(data), signal:controller.signal});
      const result = await response.json().catch(() => null);
      if (!response.ok) return {ok:false, error:result?.error || (response.status === 401
        ? tr("Identifiant ou mot de passe incorrect.") : tr("Connexion momentanément indisponible. Réessaie."))};
      if (!result || typeof result.ok !== "boolean") return {ok:false,error:tr("Réponse du serveur invalide. Réessaie.")};
      return result;
    } catch (error) {
      return {ok:false,error:controller.signal.aborted ? tr("Le serveur met trop de temps à répondre. Réessaie.")
        : tr("Impossible de joindre le serveur. Vérifie ta connexion et réessaie.")};
    } finally { clearTimeout(timeout); }
  },
  authSignup()         { return this.get("/api/auth/signup"); },
  authRegister(data)   { return this._authSubmit("/api/auth/register", data); },
  authLogin(data)      { return this._authSubmit("/api/auth/login", data); },
  authLogout()         { return this.post("/api/auth/logout", {}); },
  authMe()             { return this.get("/api/auth/me"); },

  /* Users & stats */
  users()              { return this.get("/api/users"); },
  userStats(uid)       { return this.get(`/api/users/${uid}/stats`); },
  myStats()            { return this.get("/api/me/stats"); },
  myRecap(period)      { return this.get(`/api/me/recap/${period}`); },
  myGenreStats()       { return this.get("/api/me/genre-stats"); },
  /* Historique et profils (contrat H1). opts : {limit, before, kind: all|movie|episode} ;
     uid absent / null = le compte connecté. */
  history(uid, opts = {}) {
    const q = Object.entries(opts).filter(([, v]) => v !== "" && v != null && v !== 0)
      .map(([k, v]) => `${k}=${encodeURIComponent(v)}`).join("&");
    return this.get(`${uid == null ? "/api/me" : `/api/users/${encodeURIComponent(uid)}`}/history${q ? "?" + q : ""}`);
  },
  profileFull(uid)     { return this.get(uid == null ? "/api/me/profile-full" : `/api/users/${encodeURIComponent(uid)}/profile-full`); },
  updateProfile(data)  { return this.patch("/api/me/profile", data); },

  /* ── Jeton dans les URL média (contrat C1) ────────────────────
     Une balise <video>/<audio>/<img>, le Cast ou un téléchargement ne peuvent pas
     envoyer l'en-tête X-Auth-Token : le serveur accepte aussi `tk=` (puis le cookie
     cv_token). Sans jeton (non connecté), l'URL reste inchangée. */
  _tk() {
    try { return localStorage.getItem("cv_token") || ""; } catch (_) { return ""; }
  },
  withTk(url) {
    if (!url || typeof url !== "string") return url;
    // Uniquement nos routes (relatives /api/…) : jamais de jeton vers un autre hôte.
    if (!url.startsWith("/api/")) return url;
    if (/[?&]tk=/.test(url)) return url;
    const t = this._tk();
    if (!t) return url;
    return url + (url.includes("?") ? "&" : "?") + "tk=" + encodeURIComponent(t);
  },

  /* ── Sonde de lecture légère (contrat C2) ─────────────────────
     GET /api/stream/check?path=… — SANS ffmpeg, mise en cache 60 s côté serveur.
     Réponse : {ok, status: ok|missing|unreadable|forbidden, direct, container,
     vcodec, acodec, duration, hdr, reason}. Paramètres facultatifs (`opts`) : t,
     audio, quality, compat, copy — mêmes valeurs que streamUrl, pour que le serveur
     annonce le VRAI départ du flux (`start`, équivalent JSON de X-Stream-Start, C3).
     Ne jette PAS sur un code HTTP d'erreur : renvoie le JSON (avec `_http`). Si la
     route n'existe pas (ancien serveur) → {_unsupported: true, _http}. Jette
     seulement si le serveur est injoignable ou si `timeoutMs` est dépassé. */
  async streamCheck(fp, opts = {}, timeoutMs = 0) {
    let q = `/api/stream/check?path=${encodeURIComponent(fp)}`;
    if (opts.t > 0) q += `&t=${opts.t}`;
    if (opts.audio !== null && opts.audio !== undefined) q += `&audio=${opts.audio}`;
    if (opts.quality && opts.quality !== "native") q += `&quality=${encodeURIComponent(opts.quality)}`;
    if (opts.compat) q += `&compat=1`;
    else q += `&hevc=${this.hevcSupported() ? 1 : 0}&av1=${this.av1Supported() ? 1 : 0}`;
    if (opts.copy && !opts.compat) q += `&copy=1`;
    // Reprendre le même titre réutilise une décision récente du même compte.
    // L'endpoint du flux contrôle toujours lui-même l'accès et l'état du fichier.
    const headers = this._headers();
    const key = this.BASE + q + "|" + (headers["X-Auth-Token"] || "");
    const cache = this._streamChecks || (this._streamChecks = new Map());
    const hit = cache.get(key);
    if (!opts.fresh && hit && Date.now() - hit.at < 30000) return { ...hit.data };
    const ctl = (timeoutMs > 0 && window.AbortController) ? new AbortController() : null;
    const timer = ctl ? setTimeout(() => { try { ctl.abort(); } catch (_) {} }, timeoutMs) : null;
    try {
      const trace = opts.cv_session ? `&cv_session=${encodeURIComponent(opts.cv_session)}` : '';
      const r = await fetch(this.BASE + q + trace, { headers, signal: ctl ? ctl.signal : undefined });
      if (r.status === 401) await this._check401(r, q);   // jeton expiré → retour à la connexion
      let data = null;
      try { data = await r.json(); } catch (_) { data = null; }
      if (!data || typeof data !== "object") return { _unsupported: true, _http: r.status };
      data._http = r.status;
      // Mode et départ réels du flux, si le serveur les expose aussi en en-têtes (C3).
      const mode = r.headers.get("X-Stream-Mode"), start = r.headers.get("X-Stream-Start");
      if (mode && data.mode == null) data.mode = mode;
      if (start != null && start !== "" && data.start == null) data.start = Number(start);
      if (r.ok && data.status === "ok" && data.ok === true) {
        cache.delete(key);
        cache.set(key, { at: Date.now(), data: { ...data } });
        while (cache.size > 64) cache.delete(cache.keys().next().value);
      }
      return data;
    } finally {
      if (timer) clearTimeout(timer);
    }
  },

  /* Progression de plusieurs fichiers en une requête (panneau Épisodes du lecteur). */
  progressBatch(paths) { return this.post("/api/movies/progress-batch", { paths }); },

  /* ── Ajouts WL2 (accueil / fiches / vu / favoris) ──────────────
     Toutes ces routes JETTENT sur un code HTTP d'erreur (message « 404 NOT FOUND »,
     « 403 FORBIDDEN »…) : app.js s'en sert pour prévoir un repli quand le serveur
     n'est pas encore à jour (404/405). */
  // Retirer une carte de « Reprendre » pour CE compte (film/YouTube : file_path ;
  // épisode : la série entière via show_key, que le serveur retrouve s'il est vide).
  hideFromResume(fp, showKey = "") {
    return this.post("/api/in-progress/hide", { file_path: fp, show_key: showKey || "" });
  },
  // Marquer vu / non vu toute une série, ou une seule saison (season = numéro).
  // status : "watched" | "unwatched". Route dédiée POST /api/series/watch-status ;
  // serveur qui ne l'a pas (404/405) → lot générique POST /api/watched/batch
  // {show_key, season?, watched} (dossiers jumeaux compris, une seule transaction).
  // Si aucune des deux n'existe, l'erreur 404 remonte : app.js marque alors épisode
  // par épisode.
  async seriesWatchStatus(showKey, status, season = null) {
    const body = { show_key: showKey, status };
    if (season !== null && season !== undefined) body.season = season;
    try {
      return await this.post("/api/series/watch-status", body);
    } catch (e) {
      if (!/^(404|405)\b/.test(String((e && e.message) || ""))) throw e;
      const b2 = { show_key: showKey, watched: status === "watched" };
      if (body.season !== undefined) b2.season = body.season;
      return this.post("/api/watched/batch", b2);
    }
  },
  // Marquage « vu » d'une LISTE de fichiers en un appel (≤ 2 000 chemins, sinon 413).
  watchedBatch(filePaths, watched) {
    return this.post("/api/watched/batch", { file_paths: filePaths || [], watched: !!watched });
  },
  // « Ma liste » pour une série (favoris par compte, contrat C6).
  toggleSeriesFavorite(showKey, fav) {
    return this.post("/api/series/favorite", { show_key: showKey, favorite: !!fav });
  },
  // Favoris du compte, films + séries (C6) → {movies:[…], shows:[…], count}.
  favorites() { return this.get("/api/favorites"); },
  /* Univers / sagas (contrat C7) — films ET séries, curés + collections TMDB.
     universes()              → [{id, name, kind, poster_path, backdrop_path, logo_emoji,
                                  orders, counts:{total, in_library, watched}}]
     universe(id, order)      → {id, name, orders, entries:[{position, tmdb_id, media_type,
                                  title, year, label, in_library, file_path, show_key,
                                  watched, progress, finished, requested…}]}
     universesFor(tmdbId, t)  → [{id, name, position, total}] (« Fait partie de … »). */
  universes() { return this.get("/api/universes"); },
  universe(id, order = "release") {
    return this.get(`/api/universes/${encodeURIComponent(id)}?order=${encodeURIComponent(order || "release")}`);
  },
  universesFor(tmdbId, type = "movie") {
    return this.get(`/api/universes/for?tmdb_id=${encodeURIComponent(tmdbId)}&type=${type === "tv" ? "tv" : "movie"}`);
  },
  // Ids des titres musicaux likés par le compte (état serveur du cœur).
  musicLikedIds() { return this.get("/api/music/liked-ids"); },
  // Purge du cache des réponses TMDB (admin) → {ok, scope, cleared, memory}.
  // scope : "tmdb" (défaut) | "memory" | "all" | "title" (+ type, tmdb_id).
  adminClearCache(scope = "tmdb", extra = null) {
    return this.post("/api/admin/clear-cache", Object.assign({ scope }, extra || {}));
  },
  // Ancienne purge TOTALE (TMDB + RT + Spotify + tendances + BO) — gardée pour compat.
  adminClearApiCache() { return this.post("/api/admin/clear-api-cache", {}); },
};
