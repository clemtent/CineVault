/* app.js - CineVault SPA logic */

/* ── SVG icon constants ─────────────────────────────────────── */
const SVG_MUTE   = '<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><line x1="23" y1="9" x2="17" y2="15"/><line x1="17" y1="9" x2="23" y2="15"/></svg>';
const SVG_UNMUTE = '<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.54 8.46a5 5 0 0 1 0 7.07"/><path d="M19.07 4.93a10 10 0 0 1 0 14.14"/></svg>';
const SVG_MOVIE  = '<svg width="40" height="40" viewBox="0 0 24 24" fill="none" stroke="rgba(255,255,255,0.25)" stroke-width="1.5"><rect x="2" y="3" width="20" height="18" rx="2"/><path d="M7 3v18M17 3v18M2 8h5M2 13h5M2 18h5M17 8h5M17 13h5M17 18h5"/></svg>';
const SVG_TV     = '<svg width="40" height="40" viewBox="0 0 24 24" fill="none" stroke="rgba(255,255,255,0.25)" stroke-width="1.5"><rect x="2" y="7" width="20" height="15" rx="2"/><path d="M17 2l-5 5-5-5"/></svg>';
const SVG_LOCK   = '<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="rgba(255,255,255,0.5)" stroke-width="2"><rect x="3" y="11" width="18" height="11" rx="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/></svg>';

/* ── State ──────────────────────────────────────────────────── */
// (Exposé sur window en bas du bloc : un `const` global n'est PAS une propriété de window,
//  et les appels « window.App.movies » (outils, autres scripts) voyaient undefined — lot W4.)
const App = {
  view:     "home",
  movies:   [],
  series:   [],
  homeData: null,
  filter:   { source: null, genre: null, search: "", showAll: false,
              year: 0, minRating: 0, quality: "", watched: "" },
  scanEs:   null,
  // Progression PAR FICHIER du compte (fp → {position, duration, pct, finished}) :
  // remplie une fois par lot, lue au RENDU de chaque carte (les cartes recréées plus
  // tard — filtres, Ma liste, rangées — gardent donc leur barre).
  progress: new Map(),
  // Promesses de chargement (évite les courses accueil ↔ catalogue, HOME-07).
  moviesReady: null,
  seriesReady: null,
};
window.App = App;

/* ── DOM refs ───────────────────────────────────────────────── */
const $ = id => document.getElementById(id);

const moviesGrid   = $("movies-grid");
const seriesGrid   = $("series-grid");
const favGrid      = $("favorites-grid");
const countBadge   = $("count-badge");
const searchInput  = $("search-input");
const searchClear  = $("search-clear");
const scanBtn      = $("scan-btn");
const scanBar      = $("scan-bar");
const scanMsg      = $("scan-status-msg");
const scanClose    = $("scan-close");
const viewTitle    = $("view-title");
const sourcesList  = $("sources-list");
const genresList   = $("genres-list");
const libLabel     = $("library-section-label");
const genresLabel  = $("genres-section-label");

/* ── Toast ──────────────────────────────────────────────────── */
/* Toast v3 (DESIGN_SYSTEM §6.16) : icône selon le type + texte (2 lignes) + action
   facultative. Signature inchangée ; 3e paramètre facultatif {action, onAction}.
   Un seul à la fois (le nouveau remplace l'ancien) ; 3 s, 5 s avec une action.
   Types acceptés (historiques compris) : success|ok, error|err, warning|warn, info, "". */
let _toastTimer = null;
const _TOAST_ICONS = {
  success: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9.5"/><path d="M8 12.5l2.8 2.8L16.5 9.5"/></svg>',
  info:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><circle cx="12" cy="12" r="9.5"/><path d="M12 11v6M12 7.5v.01"/></svg>',
  warning: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 3l18 18"/><path d="M8.6 8.6A5 5 0 0 0 7 12.5 4 4 0 0 0 7.5 20H17M20.5 17.5A3.5 3.5 0 0 0 18 12.3 6 6 0 0 0 10 6.3"/></svg>',
  error:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><circle cx="12" cy="12" r="9.5"/><path d="M12 7v6M12 16.5v.01"/></svg>',
};
function toast(msg, type = "", opts = null) {
  const el = $("toast");
  if (!el) return;
  const kind = /^(success|ok)$/.test(type) ? "success" : /^(error|err|danger)$/.test(type) ? "error"
             : /^(warning|warn)$/.test(type) ? "warning" : "info";
  // Aucun emoji dans l'interface (§3.10) : ceux des anciens messages sont retirés.
  let text = String(msg == null ? "" : msg);
  try { text = text.replace(/[\p{Extended_Pictographic}️‍]/gu, "").replace(/\s{2,}/g, " ").trim(); } catch (_) {}
  const action = opts && opts.action;
  el.innerHTML = `<span class="cv-toast__icon" aria-hidden="true">${_TOAST_ICONS[kind]}</span>` +
    `<span class="cv-toast__text"></span>` +
    (action ? `<button type="button" class="cv-toast__action"></button>` : "");
  el.querySelector(".cv-toast__text").textContent = text;
  if (action) {
    const b = el.querySelector(".cv-toast__action");
    b.textContent = (action === "Annuler" && window.cvI18n?.isEn) ? "Undo" : action;   // « Annuler » d'un toast = défaire
    b.onclick = () => { _hideToast(); try { opts.onAction && opts.onAction(); } catch (_) {} };
  }
  el.setAttribute("role", kind === "error" ? "alert" : "status");
  el.className = "cv-toast cv-toast--" + kind;
  void el.offsetWidth;                       // relance l'entrée (remplacement en fondu)
  el.classList.add("is-visible");
  clearTimeout(_toastTimer);
  _toastTimer = setTimeout(_hideToast, action ? 5000 : 3000);
}
function _hideToast() {
  clearTimeout(_toastTimer);
  const el = $("toast");
  if (el) el.classList.remove("is-visible");
}
/* Ancien nom encore appelé à plusieurs endroits (réglages, bilan) : sans cet alias,
   chaque appel levait une ReferenceError et l'action échouait en silence. */
function showToast(msg, type = "") { return toast(msg, type); }

/* ── Petits utilitaires partagés (refonte) ─────────────────────── */
// Route absente sur un serveur pas encore mis à jour → 404/405 (message « 404 NOT FOUND »).
function _isMissingRoute(e) { return !!(e && /^(404|405)\b/.test(String(e.message || ""))); }
// Promesse bornée dans le temps : `null` si elle ne répond pas assez vite.
function _withTimeout(p, ms) {
  return Promise.race([Promise.resolve(p).catch(() => null), new Promise(ok => setTimeout(() => ok(null), ms))]);
}
// Règle UNIQUE « terminé » (contrat C4) : on lit `finished` fourni par le serveur ;
// seul un ancien serveur qui ne l'envoie pas nous fait appliquer la même règle (92 %).
const FINISHED_RATIO = 0.92;
function _isFinished(p) {
  if (!p) return false;
  if (typeof p.finished === "boolean") return p.finished;
  const pos = +p.position || 0, dur = +p.duration || 0;
  return dur > 0 && pos >= dur * FINISHED_RATIO;
}
// Position de départ de « Lire / Reprendre » (C4) : 0 si terminé, sinon `resume_at`
// du serveur (déjà nul pour un titre fini), sinon la position brute (ancien serveur).
function _resumeStart(p) {
  if (!p || _isFinished(p)) return 0;
  const r = (p.resume_at ?? p.position);
  return Math.max(0, +r || 0);
}
function _sxex(s, e) {
  return `S${String(s || 0).padStart(2, "0")}E${String(e || 0).padStart(2, "0")}`;
}
/* « Série » fantôme : des FILMS rangés dans un dossier-année (films1\2014\…) indexés à
   tort comme épisodes d'une série « ::2014 » par le scanner. Leurs cartes « épisode
   suivant » lançaient un AUTRE film au hasard, sans image (cartes grises de
   « Reprendre »). Le serveur doit les exclure (DEMANDE transmise) ; le client s'en
   protège en attendant. */
function _isPseudoShow(showKey) {
  const k = String(showKey || "");
  if (!/^::(19|20)\d{2}$/.test(k)) return false;
  // Une VRAIE série au titre-année (« 1923 », préquelle de Yellowstone) est reconnue
  // par TMDB dans le catalogue séries : on ne la masque surtout pas.
  const s = (typeof App !== "undefined" && Array.isArray(App.series)) ? App.series.find(x => x && x.show_key === k) : null;
  return !(s && +s.tmdb_id > 0);
}
// Chemin → film du catalogue (comparaison insensible à la casse, comme le serveur).
let _movieByFpIdx = null, _movieByFpArr = null, _movieByFpLen = -1;
function _invalidateMovieIdx() { _movieByFpIdx = null; }
function _movieByFp(fp) {
  if (!fp) return null;
  if (!_movieByFpIdx || _movieByFpArr !== App.movies || _movieByFpLen !== App.movies.length) {
    _movieByFpIdx = new Map(App.movies.map(m => [String(m.file_path || "").toLowerCase(), m]));
    _movieByFpArr = App.movies; _movieByFpLen = App.movies.length;
  }
  return _movieByFpIdx.get(String(fp).toLowerCase()) || null;
}

/* Styles FONCTIONNELS minimaux des éléments ajoutés par la refonte (badges « vu »,
   actions des cartes Reprendre, repli d'image en erreur, bandeau du bilan).
   Spécificité NULLE (:where) : la moindre règle de l'équipe design les remplace.
   Seule exception : couper le scintillement « chargement » d'une image CASSÉE, qui
   doit battre la règle d'animation de motion.css. */
(function _injectFunctionalCss() {
  if (document.getElementById("cv-functional-css")) return;
  const st = document.createElement("style");
  st.id = "cv-functional-css";
  st.textContent = `
:where(.card-watched){position:absolute;bottom:8px;right:8px;width:20px;height:20px;border-radius:50%;background:#34D399;color:#05261a;font-size:12px;font-weight:800;display:flex;align-items:center;justify-content:center;pointer-events:none}
:where(.row-card-fallback-title,.card-fallback-title){padding:10px;text-align:center;font-size:14px;font-weight:600;line-height:1.25;color:rgba(255,255,255,.72)}
.row-card-placeholder.is-error::after,.card-placeholder.is-error::after{animation:none;display:none}
:where(.ep-watched-badge){position:absolute;top:6px;right:6px;width:20px;height:20px;border-radius:50%;background:#34D399;color:#05261a;font-size:12px;font-weight:800;display:flex;align-items:center;justify-content:center;pointer-events:none}
:where(.ep-card.ep-watched .ep-title){color:var(--text2,#9aa0a6)}
:where(.ep-menu-btn){flex:0 0 auto;align-self:center;width:32px;height:32px;border:0;border-radius:50%;background:transparent;color:inherit;font-size:20px;line-height:1;cursor:pointer;opacity:.75}
`;
  (document.head || document.documentElement).appendChild(st);
})();

/* ── Runtime formatter ──────────────────────────────────────── */
function fmtRuntime(min) {
  if (!min || min <= 0) return "";
  // M\u00eame typographie partout (h\u00e9ros, fiche, billboards, recherche) : \u00ab 2 h 05 \u00bb, \u00ab 58 min \u00bb
  min = Math.round(+min);
  if (min < 60) return `${min}\u00a0min`;
  const h = Math.floor(min / 60);
  const m = min % 60;
  if (window.cvI18n?.isEn) return m > 0 ? `${h}h\u00a0${m}m` : `${h}h`;
  return m > 0 ? `${h}\u00a0h\u00a0${String(m).padStart(2, "0")}` : `${h}\u00a0h`;
}

/* ── Count badge dynamique ───────────────────────────────────── */
function _updateCountBadge() {
  if (!countBadge) return;
  if (App.view === "music" || App.view === "musicvideo") {
    countBadge.textContent = (App._musicCount != null) ? App._musicCount : "…";
    return;
  }
  if (App.view === "series")         countBadge.textContent = App.series.length;
  else if (App.view === "favorites") countBadge.textContent =
    App.movies.filter(m => m.favorite).length + App.series.filter(s => s.favorite).length;
  else                               countBadge.textContent = App.movies.length;
}

// Compteur dynamique du module musique (titres / clips selon la vue)
function _refreshMusicCount() {
  if (typeof API === "undefined" || !API.musicStatus) return;
  API.musicStatus().then(s => {
    s = s || {};
    App._musicCount = (App.view === "musicvideo") ? (s.videos || 0) : (s.tracks || 0);
    if (App.view === "music" || App.view === "musicvideo") _updateCountBadge();
  }).catch(() => {});
}

/* ── Lib-view header ─────────────────────────────────────────── */
let _librarySort = "az";   // tri de la grille biblioth\u00e8que : az | rating | year | random

/* Catalogue v3 (lot W3) : _sortLibrary, _setGridHeader, barre de chips, filtres,
   grilles, Ma liste, billboard du catalogue et Sagas vivent dans js/catalog.js
   (chargé juste après ce fichier, mêmes noms publics). `_librarySort` reste
   déclaré ici : bubbles.js et catalog.js le partagent. */

/* ══════════════════════════════════════════════════════════════
   NAVIGATION
   ══════════════════════════════════════════════════════════════ */
function setView(key, opts) {
  opts = opts || {};
  if (window.CvLibraries && CvLibraries.denied(key)) key = "home";     // bibliothèque retirée à ce compte
  if (key === "admin" && !_isAdminUser()) key = "settings";              // page Administration : admin seulement
  if (document.body.classList.contains("cv-actor-open") && !window._navApplying && _cvLeaveActorSection(() => setView(key, opts))) return;
  // Sur PC, chaque section conserve sa place dans l’historique du navigateur.
  const prev = App.view;
  if (prev !== key) _endOpening();
  if (prev === "youtube" && key !== prev) _stopYtJobs();
  if (!window._navApplying && !opts.noHistory && prev && prev !== key) _cvNavSection(prev, key);
  else if (!window._navApplying && !opts.noHistory) _cvReplaceHash(_cvHashFor(key));
  App.view = key;
  _cvSyncNavState(key);
  // « Administration » a sa propre adresse (#/admin) et son propre titre ; elle réutilise la
  // page des Paramètres en mode « admin » (seules les rubriques d'administration y sont listées).
  const target = $("view-" + (key === "admin" ? "settings" : key));
  _cvsSetPageMode(key === "admin" ? "admin" : "prefs");
  document.querySelectorAll("#views-wrap > .view.active").forEach(s => { if (s !== target) s.classList.remove("active"); });
  if (target) target.classList.add("active");

  const titles = {
    personal:  "Mes bibliothèques",
    home:      "Accueil",
    movies:    "Films",
    series:    "Séries",
    sagas:     "Sagas et univers",
    canaltv:   "Canal TV",
    livetv:    "TV en direct",
    music:     "Musique",
    musicvideo:"Clips",
    favorites: "Ma liste",
    youtube:   "YouTube",
    other:     "Autre",
    radio:     "Radio",
    settings:  "Paramètres",
    admin:     "Administration",
    profile:   "Mon profil",
    community: "Communauté",
    requests:  "Demander un film",
    suggestions: "Boîte à idées",
  };
  const title = window.CvLibraries?.label(key, titles[key]) || key;
  viewTitle.textContent = title;
  try { document.title = key === "home" ? "Cin\u00e9Vault" : `${tr(title)} \u00b7 Cin\u00e9Vault`; } catch (_) {}

  /* Recherche contextuelle (contrat CS1, bloc SEARCH) : la page quittée perd sa
     recherche appliquée, le champ du haut se vide et son placeholder suit la page
     (« Rechercher un clip… », « Rechercher un film… », « Films, séries, musique… »). */
  _soOnViewChange(prev, key);

  /* Badge count dynamique selon la vue */
  _updateCountBadge();

  /* Menu déroulant de section (musique : onglets ; films/séries : genres) */
  _configHeaderDD(key);

  const showLib          = key === "movies";
  const showSeriesGenres = key === "series";
  [libLabel, sourcesList].forEach(el => {
    if (el) el.style.display = showLib ? "" : "none";
  });
  [genresLabel, genresList].forEach(el => {
    if (el) el.style.display = (showLib || showSeriesGenres) ? "" : "none";
  });
  if (showLib          && genresLabel) genresLabel.textContent = "Genres";
  if (showSeriesGenres) buildSeriesGenresSidebar();

  if (key === "series") App.filter.trending = false;
  const didPaintCatalog = _pendingCatalogPaint.get(key)?.();
  if (key === "series" && !didPaintCatalog) {
    if (!App.series.length && (!_activeSeriesLoad || _activeSeriesLoad.user !== Auth.user?.id)) loadSeries();
    else if (App.series.length) renderSeries({ reuse: true });
  }
  if (key === "favorites") renderFavorites();
  if (key === "home") {
    window.CvHome?.refresh();
    // Une nouveauté trouvée par l'auto-scan pendant qu'on était ailleurs → on
    // reconstruit l'accueil MAINTENANT (jamais sous les yeux de l'utilisateur).
    if (!App.homeData || App._homeStale) { App._homeStale = false; App.homeData = null; loadHome(); }
    else { buildInProgressRow($("home-rows"), null, true, true); _renderHomeLive(); }   // rafraîchit "Reprendre la lecture" + Mes chaînes
    resumeHero();
    _startNowWatching();
  } else {
    // Hors de l'accueil : bande-annonce du hero coupée (son compris) et plus aucun
    // sondage « qui regarde quoi » (HOME-03 / HOME-21).
    pauseHero();
    _stopNowWatching();
  }
  if (key === "music") { _syncMusicLikes(); window.CvMusicVisuals.load(); }
  if (key === "youtube")   loadYoutube();
  if (key === "other")     window.CvLibraries?.onView();
  if (key === "personal") window.CvPersonalLibraries?.open();
  if (prev === "personal" && key !== prev) window.CvPersonalLibraries?.leave();
  window.CvYoutubeLibrary?.onView(key);
  // Radio (contrat R2) : page #/radio + rangée « Tes radios » de l'accueil
  try { if (window.Radio) Radio.onView(key); } catch (_) {}
  if (key === "canaltv")   initCanalTvPage();
  if (key === "livetv")    initLiveTvPage();
  if (key === "music" && window.Music) { Music.init(); _refreshMusicCount(); }
  if (key === "musicvideo" && window.MusicVideo) { MusicVideo.init(); _refreshMusicCount(); }
  if (key === "settings" || key === "admin") initSettingsPage();
  if (key === "profile")   initProfilePage();
  if (key === "community") initCommunityPage();
  if (key === "requests")  initRequestsPage();
  if (key === "suggestions") initSuggestionsPage();

  // In-progress rows — refresh each time the view is opened
  if (key === "movies")    buildInProgressRow($("movies-in-progress"),    "movie", false, true);
  if (key === "series")    buildInProgressRow($("series-in-progress"),    "episode", false, true);
  if (key === "favorites") buildInProgressRow($("favorites-in-progress"), "movie", false, true);
}

/* Clics de navigation (rail, barre d'onglets, feuille Plus, logos) : délégués,
   voir _cvBindShell() dans le bloc « COQUE v3 » plus bas. */

/* « Je sais pas quoi regarder » → ouvre un film OU une série au hasard. */
function randomPick() {
  const movies = window.CvLibraries?.denied("movies") ? [] : (App.movies || []).filter(m => m.poster_path || m.backdrop_path);
  const series = window.CvLibraries?.denied("series") ? [] : (App.series || []).filter(s => s.poster_path || s.backdrop_path);
  const pool = [
    ...movies.map(m => ["movie", m]),
    ...series.map(s => ["series", s]),
  ];
  if (!pool.length) { toast?.("Catalogue pas encore chargé", ""); return; }
  const [type, item] = pool[Math.floor(Math.random() * pool.length)];
  if (type === "movie") openMovieDetail(item.file_path);
  else openSeriesDetail(item.show_key);
}
window.randomPick = randomPick;
$("random-btn")?.addEventListener("click", randomPick);

/* ══════════════════════════════ HOME PAGE ═════════════════════ */

/* ── Hero state ── */
let _heroItems        = [];
let _heroIdx          = 0;
let _heroTimer        = null;   // fallback/advance timer
let _heroMuted        = true;
let _heroTrailerTimer = null;   // delay before loading trailer
let _heroTrailerActive = false; // true while YouTube trailer is playing
let _heroVideoEl      = null;   // <video> element for direct stream (yt-dlp)
let _heroPaused       = false;  // hero figé : autre vue, onglet caché, fiche/lecteur ouvert, hors écran
let _heroInView       = true;   // #hero visible à l'écran (IntersectionObserver)
let _heroHold         = false;  // survol / focus dans le billboard → rotation suspendue
let _heroSlideStart   = 0;      // début du décompte de la diapo courante
let _heroRemain       = 0;      // temps restant de la diapo quand la rotation est suspendue
let _heroFront        = 0;      // calque image affiché (0 = #hero-img, 1 = #hero-img-b)
let _heroShown        = null;   // titre actuellement peint (diapo, ou carte suivie sur TV)
const HERO_SLIDE_MS   = 8000;   // --cv-dur-billboard
const HERO_MAX        = 8;      // 6 à 8 titres
let _detailTrailerSession = 0;  // jeton : invalide un chargement de trailer si on a quitté/changé de détail
let _detailMuted = true;        // mute state shared by both detail modals
let _detailVideoEl    = null;   // <video> element for detail direct stream
let _seriesVideoEl    = null;   // <video> element for series direct stream

/* ── YouTube postMessage listener (hero) ── */
window.addEventListener("message", ev => {
  if (!ev.data) return;
  // N'écouter QUE le lecteur YouTube du hero : la carte de survol et les fiches ont
  // leurs propres iframes, dont les « lecture » / « fin » figeaient ou faisaient
  // sauter le carrousel (HOME-04).
  const heroFrame = $("hero-iframe");
  if (!heroFrame || ev.source !== heroFrame.contentWindow) return;
  if (!/^https:\/\/www\.youtube(-nocookie)?\.com$/.test(ev.origin || "")) return;
  if (_heroPaused) return;
  try {
    const d = (typeof ev.data === "string") ? JSON.parse(ev.data) : ev.data;
    let state = null;
    // Format A: {"event":"infoDelivery","info":{"playerState":N}}
    if (d.event === "infoDelivery" && d.info != null && d.info.playerState != null)
      state = d.info.playerState;
    // Format B: {"event":"onStateChange","info":N}
    else if (d.event === "onStateChange" && typeof d.info === "number")
      state = d.info;
    if (state === null) return;

    const hIframeEl = $("hero-iframe");
    if (state === 1) {
      // Vidéo en lecture — forcer la HD ; la rotation attend la FIN de la bande-annonce
      try {
        if (hIframeEl && hIframeEl.contentWindow && hIframeEl.src.includes("youtube")) {
          hIframeEl.contentWindow.postMessage(
            JSON.stringify({ event: "command", func: "setPlaybackQuality", args: ["hd1080"] }),
            "*"
          );
        }
      } catch (_) {}
      _heroTrailerStarted(0);
    } else if (state === 0) {
      _heroTrailerEnded();
    }
  } catch (_) {}
});

let _homeLoadSeq = 0;
async function loadHome(options = {}) {
  const seq = ++_homeLoadSeq;
  const wrap = $("home-rows");
  // Squelettes à la forme exacte (billboard + rangées) pendant le chargement (HOME-18).
  if (wrap && !App.homeData) _homeSkeleton(wrap);
  try {
    const home = API.home();
    const recommendations = API.recommendations().then(rec => rec?.rows || []).catch(() => []);
    const data = await home;
    if (seq !== _homeLoadSeq) return;
    App.homeData = data;
    // L'affiche principale est fournie par /api/home, indépendamment des catalogues.
    if (!options.background) buildHero(_heroPool(data));
    // Les rangées « séries » et « Ma liste » lisent App.series / App.movies : on attend
    // leur chargement (déjà EN COURS, lancé au démarrage) au lieu de relancer un
    // second /api/movies ou de construire l'accueil sans elles (course HOME-07).
    // Plafonné à 6 s : un catalogue lent ne doit pas bloquer l'accueil.
    await _withTimeout(Promise.all([App.moviesReady, App.seriesReady]), 6000);
    if (seq !== _homeLoadSeq) return;
    const staleHero = _heroItems.some(item => _heroIsShow(item)
      ? !App.series.some(show => show.show_key === item.show_key)
      : !_movieByFp(item.file_path));
    if (options.background && (!_heroItems.length || !$("hero")?.querySelector("img[src]") || staleHero)) {
      buildHero(_heroPool(data), _heroItems[_heroIdx]);
    }
    const signature = _homeSignature(data);
    const unchanged = options.background && signature === App._homeSig
      && $("home-rows")?.querySelector(":scope > .cv-row:not(.is-skeleton):not(.ip-row)");
    if (!unchanged) { buildHomeRows(data, recommendations); App._homeSig = signature; }
    _renderHomeLive();
    if (App.view === "series") renderSeries({ reuse: true });
    // « Reprendre » tout en haut (non bloquant ; un squelette paysage tient sa place)
    buildInProgressRow(wrap, null, true);
    if (App.view === "home") _startNowWatching();
    _maybeShowRecapNudge();
  } catch (e) {
    if (seq !== _homeLoadSeq) return;
    if(options.background)throw e;
    _homeError(e);
  }
}

/* Squelettes de l'accueil : billboard (classe is-loading, déjà dans le HTML) +
   « Reprendre » paysage + 2 rangées d'affiches (cols + 1 cartes chacune). */
function _homeSkeleton(wrap) {
  window.CvHome?.detach();
  $("home-resume")?.replaceChildren();
  const hero = $("hero");
  if (hero) { hero.classList.add("is-loading"); hero.classList.remove("is-empty"); }
  _stopHeroMedia();                                    // pas de bande-annonce sous le squelette
  const view = $("view-home"); if (view) view.classList.add("has-billboard");
  const row = (land, extra = "") => {
    const n = land ? 5 : 10;
    return `<section class="cv-row is-skeleton${land ? " cv-row--landscape" : ""}${extra}" aria-hidden="true">
      <div class="cv-row__head"><div class="cv-row__title cv-skel"></div></div>
      <div class="cv-row__viewport"><div class="cv-row__track">${
        Array.from({ length: n }, () => `<div class="cv-skel-card cv-skel"></div>`).join("")}</div></div>
    </section>`;
  };
  wrap.innerHTML = row(true, " ip-row") + row(false) + row(false);
}

/* Erreur : jamais « vide » quand la requête a échoué — un seul état plein écran. */
function _homeError(e) {
  window.CvHome?.detach();
  $("home-resume")?.replaceChildren();
  const wrap = $("home-rows");
  const hero = $("hero");
  if (hero) { hero.classList.remove("is-loading"); hero.classList.add("is-empty"); }
  const view = $("view-home"); if (view) view.classList.remove("has-billboard");
  if (!wrap) return;
  const offline = typeof navigator !== "undefined" && navigator.onLine === false;
  wrap.innerHTML = `<div class="cv-error" role="alert">
      <div class="cv-error__icon" aria-hidden="true"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3 3l18 18"/><path d="M8.6 8.6A5 5 0 0 0 7 12.5 4 4 0 0 0 7.5 20H17M20.5 17.5A3.5 3.5 0 0 0 18 12.3 6 6 0 0 0 10 6.3"/></svg></div>
      <h2 class="cv-error__title">Impossible de charger l'accueil</h2>
      <p class="cv-error__text">${offline ? "Tu es hors ligne. Vérifie ta connexion puis réessaie."
                                           : "Le serveur CinéVault ne répond pas pour l'instant."}</p>
      <button type="button" class="cv-btn cv-btn--secondary" id="home-retry">Réessayer</button>
      ${(typeof _isAdminUser === "function" && _isAdminUser() && e && e.message)
        ? `<p class="cv-error__detail">${esc(String(e.message))}</p>` : ""}
    </div>`;
  const b = $("home-retry");
  if (b) {
    b.onclick = () => { App.homeData = null; loadHome(); };
    if (document.documentElement.classList.contains("tv")) b.focus();
  }
}

/* ── « Qui regarde quoi » (présence live, polling 15 s) ──
   Ne tourne QUE sur l'accueil, onglet visible (HOME-21). */
let _nowWatchingTimer = null;
function _startNowWatching() {
  if (App.view !== "home" || document.hidden) return;
  _pollNowWatching();
  if (!_nowWatchingTimer) _nowWatchingTimer = setInterval(_pollNowWatching, 15000);
}
function _stopNowWatching() {
  if (_nowWatchingTimer) { clearInterval(_nowWatchingTimer); _nowWatchingTimer = null; }
}
async function _pollNowWatching() {
  const bar = $("now-watching-bar");
  if (!bar) return;
  let list = [];
  try { const d = await API.nowWatching(); list = (d && d.watching) || []; } catch (_) { return; }
  if (!list.length) { bar.classList.add("hidden"); bar.innerHTML = ""; bar._cvHtml = ""; return; }
  bar.classList.remove("hidden");
  const next = document.createElement("div");
  next.innerHTML = `<header class="cv-home-panel-head"><div><span class="cv-home-overline">LA SÉANCE CONTINUE</span><h2>En ce moment</h2></div><span class="cv-home-presence-count">${trn(list.length, "{n} en lecture", "{n} en lecture")}</span></header><div class="cv-home-presence-list">` + list.map(w => {
    const mins  = Math.floor((w.position || 0) / 60);
    const img   = w.poster ? `<img src="${API.imageUrl(w.poster, "w185")}" alt="" onerror="this.style.display='none'">` : "";
    const label = _esc(w.label || "");
    const name  = _esc(w.username || "?");
    return `<div class="nw-chip">${img}<div class="nw-info">` +
      `<div class="nw-name"><span class="nw-dot"></span><span class="nw-username">${name}</span> <span class="nw-verb">regarde</span></div>` +
      `<div class="nw-label" title="${label}">${label} · ${mins} min</div></div></div>`;
  }).join("") + "</div>";
  _cvSwapIfChanged(bar, next);
}
/* Remplace le contenu d'un panneau seulement s'il a changé, en gardant les images chargées. */
function _cvSwapIfChanged(box, next) {
  const html = next.innerHTML;
  if (box._cvHtml === html && box.childElementCount) return;
  box._cvHtml = html;
  const write = () => box.replaceChildren(...next.childNodes);
  if (window.CvLiveDom) CvLiveDom.paint(box, write); else write();
}

/* ── Billboard de l'accueil (DESIGN_SYSTEM §6.9) ──
   6 à 8 titres, films ET séries ; rotation 8 s suspendue au survol / focus ; deux
   calques d'image en fondu enchaîné (450 ms) ; bande-annonce muette après 2,5 s sur
   desktop seulement ; affiche portrait en compact ; la diapo suivante est préchargée. */
function _heroIsShow(m) { return !!m && (m.media_type === "tv" || m.type === "episode" || !!m.show_name || (!m.file_path && !!m.show_key)); }
function _heroReduced() {
  return !!((window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches)
    || document.body.classList.contains("no-animations")
    || document.documentElement.classList.contains("cv-reduce-motion"));
}
function _heroCompact() { return window.innerWidth < 600; }
function _heroTrailerAllowed() {
  if (document.documentElement.classList.contains("tv") || _heroReduced()) return false;
  if (navigator.connection && navigator.connection.saveData) return false;
  return !!(window.matchMedia && matchMedia("(min-width: 1024px) and (hover: hover) and (pointer: fine)").matches);
}
function _heroImgUrl(m) {
  if (!m) return null;
  // compact : affiche portrait w780 (cadrage en haut) ; ailleurs backdrop w1280 (§3.10)
  if (_heroCompact()) return API.imageUrl(m.poster_path || m.backdrop_path, "w780");
  return API.imageUrl(m.backdrop_path || m.poster_path, "w1280");
}
/* Tirage du billboard : films à la une du serveur (déjà pondérés) + 2 séries récentes
   bien notées, intercalées ; titres sans image ou disparus exclus. */
function _heroPool(data) {
  const movies = (Array.isArray(data.featured) && data.featured.length ? data.featured : (data.new_movies || []))
    .filter(m => (m.backdrop_path || m.poster_path) && !m.missing);
  const liveShows = (App.series && App.series.length) ? new Set(App.series.map(s => s.show_key)) : null;
  const shows = (Array.isArray(data.new_shows) ? data.new_shows : [])
    .filter(s => s.backdrop_path && s.overview && (!liveShows || liveShows.has(s.show_key)) && !_isPseudoShow(s.show_key))
    .sort((a, b) => (b.vote_average || 0) - (a.vote_average || 0))
    .slice(0, 2).map(s => ({ ...s, media_type: "tv" }));
  const out = movies.slice(0, HERO_MAX - shows.length);
  if (shows[0]) out.splice(Math.min(1, out.length), 0, shows[0]);
  if (shows[1]) out.splice(Math.min(4, out.length), 0, shows[1]);
  return out.slice(0, HERO_MAX);
}

function buildHero(items, keep = null) {
  const hero = $("hero");
  const view = $("view-home");
  _heroItems = (items || []).filter(m => m && (m.backdrop_path || m.poster_path)).slice(0, HERO_MAX);
  if (!hero) return;
  hero.classList.remove("is-loading");
  if (!_heroItems.length) {
    // Aucun titre illustré : billboard masqué, les rangées remontent sous la topbar
    hero.classList.add("is-empty");
    _heroShown = null;
    _heroIdx = 0;
    $("hero-dots")?.replaceChildren();
    if (view) view.classList.remove("has-billboard");
    pauseHero();
    return;
  }
  hero.classList.remove("is-empty");
  if (view) view.classList.add("has-billboard");
  hero.classList.toggle("is-static", _heroItems.length < 2 || _heroReduced());
  delete hero.dataset.ready;

  const n = _heroItems.length;
  const dotsWrap = $("hero-dots");
  dotsWrap.innerHTML = _heroItems.map((m, i) =>
    `<button type="button" class="cv-billboard__dot" data-idx="${i}" tabindex="-1"
       aria-label="${tr("Diapo {i} sur {n} : {title}", { i: i + 1, n, title: esc(m.title || m.name || "") })}"></button>`).join("");
  dotsWrap.querySelectorAll(".cv-billboard__dot").forEach(d =>
    d.addEventListener("click", e => { e.stopPropagation(); setHeroItem(parseInt(d.dataset.idx, 10)); })
  );

  const muteBtn = $("hero-mute-btn");
  _paintHeroMute();
  muteBtn.onclick = toggleHeroSound;

  $("hero-play-btn").onclick = () => {
    const m = _heroShown || _heroItems[_heroIdx]; if (!m) return;
    if (_heroIsShow(m)) _playShowSmart(m.show_key); else playMovie(_movieByFp(m.file_path) || m);
  };
  $("hero-info-btn").onclick = () => {
    const m = _heroShown || _heroItems[_heroIdx]; if (!m) return;
    if (_heroIsShow(m)) openSeriesDetail(m.show_key); else openMovieDetail(m.file_path);
  };
  const listBtn = $("hero-list-btn");
  if (listBtn) listBtn.onclick = () => _heroToggleList();

  // Rotation suspendue tant que la souris ou le focus sont dans le billboard
  if (!hero._cvBound) {
    hero._cvBound = true;
    hero.addEventListener("mouseenter", () => _heroHoldRotation(true));
    hero.addEventListener("mouseleave", () => { if (!hero.contains(document.activeElement)) _heroHoldRotation(false); });
    hero.addEventListener("focusin", () => {
      _heroHoldRotation(true);
      // TV : le focus remonte sur le billboard → il reprend sa taille et SA diapo
      clearTimeout(_heroFollowT);
      hero.classList.remove("is-reduced");
      const cur = _heroItems[_heroIdx];
      if (cur && _heroShown !== cur) _heroPaint(cur, true);
      // TV : billboard entier à l'écran quand il a le focus (jamais coupé en haut)
      if (document.documentElement.classList.contains("tv") && view && view.scrollTop > 0)
        view.scrollTo({ top: 0, behavior: _heroReduced() ? "auto" : "smooth" });
    });
    hero.addEventListener("focusout", e => {
      if (!hero.contains(e.relatedTarget) && !hero.matches(":hover")) _heroHoldRotation(false);
    });
    // Nouvelle mise en page (rotation de l'écran, fenêtre redimensionnée) : l'image
    // passe d'affiche portrait (compact) à backdrop et inversement.
    let wasCompact = _heroCompact();
    window.addEventListener("resize", () => {
      const c = _heroCompact();
      if (c !== wasCompact) { wasCompact = c; if (_heroShown) _heroPaintImage(_heroShown); }
    }, { passive: true });
  }

  _heroPaused = !_heroCanRun();
  const index = keep ? _heroItems.findIndex(item => _heroIsShow(keep)
    ? !!keep.show_key && item.show_key === keep.show_key
    : !!keep.file_path && item.file_path === keep.file_path) : -1;
  setHeroItem(Math.max(0, index));
  // TV : focus initial sur Lecture (DESIGN_SYSTEM §7.5)
  if (document.documentElement.classList.contains("tv") && App.view === "home"
      && (!document.activeElement || document.activeElement === document.body)) {
    try { $("hero-play-btn").focus({ preventScroll: true }); if (view) view.scrollTop = 0; } catch (_) {}
  }
}

/* Série : « Lecture » = épisode à reprendre / suivant (C5), sinon S1 É1 de la première
   saison non spéciale ; repli sur la fiche si la série ne répond pas. */
async function _playShowSmart(showKey) {
  if (!showKey) return;
  const current = _beginOpening("", showKey);
  let d = null;
  try { d = await _withTimeout(API.seriesDetail(showKey), 5000); } catch (_) {}
  const eps = ((d && d.episodes) || []).filter(e => e.file_path)
    .sort((a, b) => (a.season_number - b.season_number) || (a.episode_number - b.episode_number));
  if (!current()) return;
  if (!d || !eps.length) { _endOpening(); openSeriesDetail(showKey); return; }
  d.show_key = d.show_key || showKey;
  const nu = d.next_up && d.next_up.file_path ? d.next_up : null;
  const ep = nu ? (eps.find(e => e.file_path === nu.file_path) || nu)
                : (eps.find(e => (e.season_number || 0) > 0) || eps[0]);
  const fp = ep.file_path;
  const prog = await _withTimeout(API.seriesProgress(fp), 1500);
  if (!current()) return;
  const start = prog ? _resumeStart(prog) : _resumeStart(nu || {});
  const code = _sxex(ep.season_number || ep.season || 1, ep.episode_number || ep.episode || 1);
  const name = `${d.name || d.show_name || ""} — ${code}${(ep.episode_title || ep.title) ? " · " + (ep.episode_title || ep.title) : ""}`;
  Player.open(fp, name, start, _buildEpCtx(d, fp));
}

/* Bascule « Ma liste » du billboard (films : favoris par compte C6 ; séries : route dédiée). */
function _setListBtn(btn, on) {
  if (!btn) return;
  btn.setAttribute("aria-pressed", on ? "true" : "false");
  btn.setAttribute("aria-label", on ? "Retirer de Ma liste" : "Ajouter à Ma liste");
}
function _isFavorite(m) {
  if (!m) return false;
  if (_heroIsShow(m)) { const s = (App.series || []).find(x => x.show_key === m.show_key); return !!(s ? s.favorite : m.favorite); }
  const lm = _movieByFp(m.file_path); return !!(lm ? lm.favorite : m.favorite);
}
async function _toggleFavoriteItem(m, btn) {
  if (!m) return false;
  const on = !_isFavorite(m);
  if (_heroIsShow(m)) {
    const ok = await _toggleSeriesFavorite(m.show_key, on, null);
    if (ok) { m.favorite = on; _setListBtn(btn, on); }
    return ok;
  }
  if (!m.file_path) return false;
  _setListBtn(btn, on);                                   // retour immédiat, annulé en cas d'échec
  try { await API.toggleFavorite(m.file_path, on); }
  catch (_) { _setListBtn(btn, !on); toast("Impossible de modifier Ma liste", "error"); return false; }
  m.favorite = on;
  const lm = _movieByFp(m.file_path); if (lm) lm.favorite = on;
  if (App.view === "favorites") renderFavorites();
  toast(on ? "Ajouté à Ma liste" : "Retiré de Ma liste", "success",
        { action: "Annuler", onAction: () => _toggleFavoriteItem(m, btn) });
  return true;
}
function _heroToggleList() {
  const m = _heroShown || _heroItems[_heroIdx];
  return _toggleFavoriteItem(m, $("hero-list-btn"));
}

/* Rotation : 8 s par diapo, reprise là où elle s'était arrêtée après un survol. */
function _heroNext() {
  const n = Math.min(_heroItems.length, HERO_MAX);
  if (n > 1) setHeroItem((_heroIdx + 1) % n);
}
function _heroSchedule(ms) {
  clearTimeout(_heroTimer); _heroTimer = null;
  _heroRemain = ms; _heroSlideStart = Date.now();
  if (_heroPaused || _heroHold || _heroItems.length < 2 || _heroReduced()) return;
  _heroTimer = setTimeout(_heroNext, ms);
}
function _heroHoldRotation(hold) {
  const hero = $("hero");
  if (hold === _heroHold) return;
  _heroHold = hold;
  if (hero) hero.classList.toggle("is-paused", hold);
  if (_heroTrailerActive) return;                 // bande-annonce : c'est sa fin qui fait avancer
  if (hold) {
    if (_heroTimer) {
      clearTimeout(_heroTimer); _heroTimer = null;
      _heroRemain = Math.max(0, _heroRemain - (Date.now() - _heroSlideStart));
    }
  } else if (!_heroPaused && _heroItems.length > 1 && !_heroReduced()) {
    _heroSlideStart = Date.now();
    clearTimeout(_heroTimer);
    _heroTimer = setTimeout(_heroNext, Math.max(800, _heroRemain));
  }
}
/* Bande-annonce en lecture : la barre active de la pagination suit sa durée. */
function _heroTrailerStarted(durationSec) {
  _heroTrailerActive = true;
  clearTimeout(_heroTimer); _heroTimer = null;
  const hero = $("hero");
  if (!hero) return;
  hero.classList.add("is-trailer");
  hero.classList.remove("is-paused");
  const dot = hero.querySelector('.cv-billboard__dot[aria-current="true"]');
  if (durationSec > 0 && dot) {
    hero.style.setProperty("--cv-billboard-slide-dur", Math.round(durationSec) + "s");
    dot.removeAttribute("aria-current"); void dot.offsetWidth; dot.setAttribute("aria-current", "true");
  } else {
    hero.classList.add("is-static");
  }
  _paintHeroMute();
  // Filet de sécurité : jamais plus de 5 min sur la même diapo
  _heroTimer = setTimeout(() => { if (_heroTrailerActive) _heroTrailerEnded(); }, 300000);
}
function _heroTrailerEnded() {
  if (!_heroTrailerActive) return;
  _heroTrailerActive = false;
  clearTimeout(_heroTimer); _heroTimer = null;
  if (_heroOverlayOpen() || _heroPaused) return;
  // Retour à l'image en fondu, puis diapo suivante
  _stopHeroVideo();
  _heroTimer = setTimeout(_heroNext, 1200);
}

/* ── Hero : pause / reprise (HOME-03) ──
   La bande-annonce du hero ne doit JAMAIS tourner (ni faire de bruit, ni occuper un
   thread serveur + un ffmpeg via /api/trailer-proxy) quand personne ne la regarde :
   autre vue, onglet caché, fiche ou lecteur ouverts, hero sorti de l'écran. */
function _heroOverlayOpen() {
  const open = id => { const el = $(id); return !!(el && !el.classList.contains("hidden")); };
  const so = $("search-overlay");
  return open("detail-overlay") || open("series-overlay") || open("player-overlay") || open("rqd-overlay")
    || !!(so && so.classList.contains("so-visible")) || document.body.classList.contains("cv-modal-open");
}
function _heroCanRun() {
  return App.view === "home" && !document.hidden && _heroInView && !_heroOverlayOpen();
}
/* Coupe la bande-annonce du billboard (vidéo directe ou iframe) et revient à l'image
   en fondu : la vidéo s'efface (opacité), les calques d'image restent en place. */
function _stopHeroVideo() {
  if (_heroVideoEl) { try { _heroVideoEl.pause(); } catch (_) {} _heroVideoEl.remove(); _heroVideoEl = null; }
  const f = $("hero-iframe");
  if (f) {
    f.onload = null;
    if (f._heroFallbackTimer) { clearTimeout(f._heroFallbackTimer); delete f._heroFallbackTimer; }
    // Iframe remplacée par une copie vierge (et non src = "about:blank") : changer le src
    // d'une iframe chargée ajoute une entrée d'historique, et le Retour du navigateur
    // suivant (ex. sur Films, bande-annonce coupée juste après le pushState) renaviguait
    // l'iframe cachée au lieu de revenir à l'Accueil (mesuré : 1er Retour sans effet).
    _cvBlankIframe(f).style.display = "";
  }
  const w = $("hero-video-wrap"); if (w) { w.classList.remove("is-playing"); w.classList.remove("hidden"); }
  const hero = $("hero");
  if (hero) {
    hero.classList.remove("is-trailer");
    hero.style.removeProperty("--cv-billboard-slide-dur");
    hero.classList.toggle("is-static", _heroItems.length < 2 || _heroReduced());
  }
  _paintHeroMute();
}
function _stopHeroMedia() {
  clearTimeout(_heroTimer); _heroTimer = null;
  clearTimeout(_heroTrailerTimer); _heroTrailerTimer = null;
  _heroTrailerActive = false;
  _stopHeroVideo();
}
function pauseHero() {
  _heroPaused = true;
  _stopHeroMedia();
  const hero = $("hero"); if (hero) hero.classList.add("is-paused");
}
function resumeHero() {
  if (!_heroCanRun() || !_heroItems.length) return;
  if (!_heroPaused) return;
  _heroPaused = false;
  setHeroItem(_heroIdx);   // relance la diapo courante (image + bande-annonce + rotation)
}
window.pauseHero = pauseHero;
window.resumeHero = resumeHero;
document.addEventListener("visibilitychange", () => {
  if (document.hidden) { pauseHero(); _stopNowWatching(); }
  else { resumeHero(); _startNowWatching(); _onTabVisibleAgain(); }
});
try {
  const heroEl = $("hero");
  if (heroEl && "IntersectionObserver" in window) {
    // Visible à moins de 50 % → rotation et bande-annonce coupées (§6.9)
    new IntersectionObserver(entries => {
      const e = entries[entries.length - 1];
      _heroInView = !!(e && e.isIntersecting && e.intersectionRatio >= 0.5);
      if (_heroInView) resumeHero(); else pauseHero();
    }, { threshold: [0, 0.5] }).observe(heroEl);
  }
} catch (_) {}

/* Classification réelle d'un film du hero (HOME-05) : fournie par /api/home quand le
   serveur l'envoie, sinon lue une fois dans la fiche (mise en cache ici). */
const _heroCertCache = new Map();
function _fmtCert(c) { return c ? (/^\d+$/.test(String(c)) ? c + "+" : String(c)) : ""; }
function _setHeroAgeBadge(m) {
  const el = $("hero-age-badge");
  if (!el) return;
  const show = c => { el.textContent = _fmtCert(c); el.style.display = c ? "" : "none"; };
  if (m.certification != null) { show(m.certification); return; }
  show("");
  // Épisode suivi au focus (TV) : pas de fiche film à lire (évite des 404 en série)
  if (!m.file_path || m.media_type === "tv" || _heroIsShow(m) || m.show_key || m.season != null) return;
  if (_heroCertCache.has(m.file_path)) { show(_heroCertCache.get(m.file_path)); return; }
  const fp = m.file_path;
  API.movieDetail(fp).then(d => {
    const c = (d && d.certification) || "";
    _heroCertCache.set(fp, c);
    const cur = _heroShown;
    if (cur && cur.file_path === fp) show(c);   // toujours sur la même diapo
  }).catch(() => _heroCertCache.set(fp, ""));
}

/* Durée « 2 h 44 » / « 58 min » ; note « 7,6 » (virgule française). */
function _fmtDurFr(min) {
  min = Math.round(+min || 0);
  if (min <= 0) return "";
  if (min < 60) return `${min} min`;
  const h = Math.floor(min / 60), m = min % 60;
  if (window.cvI18n?.isEn) return m ? `${h}h ${m}m` : `${h}h`;
  return m ? `${h} h ${String(m).padStart(2, "0")}` : `${h} h`;
}
// Durée restante seule (« 42 min », « 1 h 05 ») ; "" sous une minute.
function _fmtRemainDur(sec) {
  sec = Math.max(0, Math.round(+sec || 0));
  if (sec < 60) return "";
  const mins = Math.round(sec / 60);
  return mins >= 60 ? _fmtDurFr(mins) : `${mins} min`;
}
function _fmtRemain(sec) {
  const d = _fmtRemainDur(sec);
  return d ? tr("Reste {d}", { d }) : "";
}
function _fmtNote(v) { return window.cvI18n?.isEn ? (+v).toFixed(1) : (+v).toFixed(1).replace(".", ","); }
/* Synopsis coupé net par le serveur (200 caractères sur un ancien serveur, HOME-19 ;
   ~300 dans la liste /api/movies, d'où « … chargée d » sur le billboard Films) : on
   s'arrête au dernier mot entier + « … » au lieu de finir au milieu d'un mot. */
function _cleanOverview(t) {
  t = String(t || "").trim();
  const n = t.length;
  if (((n >= 190 && n <= 205) || (n >= 285 && n <= 305)) && !/[.!?…»")\]]$/.test(t)) {
    const cut = t.lastIndexOf(" ");
    if (cut > 120) t = t.slice(0, cut).replace(/[\s,;:–-]+$/, "") + "…";
  }
  return t;
}

/* Calques d'image : la nouvelle image se charge sur le calque caché puis passe devant
   en fondu enchaîné (450 ms) ; pas de flash noir entre deux diapos (HOME-14). */
function _heroPaintImage(m) {
  const url = _heroImgUrl(m);
  const imgs = [$("hero-img"), $("hero-img-b")];
  if (!url || !imgs[0] || !imgs[1]) return;
  const cur = imgs[_heroFront], nxt = imgs[1 - _heroFront];
  const poster = _heroCompact() && !!m.poster_path;
  if (cur.dataset.src === url && cur.classList.contains("is-active")) return;
  const show = () => {
    if (nxt.dataset.src !== url) return;
    nxt.style.opacity = "";
    nxt.classList.add("is-active");
    cur.classList.remove("is-active");
    _heroFront = 1 - _heroFront;
  };
  nxt.classList.remove("is-active");
  nxt.style.objectPosition = poster ? "center top" : "";
  nxt.alt = "";
  nxt.dataset.src = url;
  nxt.onload = show;
  nxt.onerror = () => { if (!cur.dataset.src) show(); };
  nxt.src = url;
  if (nxt.complete && nxt.naturalWidth > 0) show();
}

/* Peint un titre dans le billboard (diapo, ou carte suivie au focus sur TV). */
function _heroPaint(m, animate) {
  const hero = $("hero");
  if (!hero || !m) return;
  _heroShown = m;
  _heroPaintImage(m);
  const paint = () => {
    const isShow = _heroIsShow(m);
    const lm = isShow ? null : _movieByFp(m.file_path);
    const cat = isShow ? (App.series || []).find(s => s.show_key === m.show_key) : null;
    // Kicker éditorial OR : type réel (HOME-05) ou rang du Top 10 de la semaine
    const rank = _homeTopRank.get(m.file_path || ("show:" + m.show_key));
    $("hero-badge").textContent = rank && rank <= 3 ? tr("N° {n} cette semaine", { n: rank })
                                : m.__follow ? (isShow ? "Série" : "Film")
                                : tr("À la une · {type}", { type: tr(isShow ? "Série" : "Film") });
    const title = m.title || m.name || "";
    $("hero-title").textContent = title;
    hero.setAttribute("aria-label", tr("À la une : {title}", { title }));
    // Logo TMDB du titre (logo_path, fr > en) à la place du titre texte ; repli texte
    // s'il manque ou ne se charge pas (même logique que les fiches, _cvSetLogo).
    const logo = m.logo_path || (lm && lm.logo_path) || (cat && cat.logo_path) || "";
    if (typeof _cvSetLogo === "function") _cvSetLogo(hero, "hero-logo", logo);
    $("hero-desc").textContent = _cleanOverview(m.overview || (lm && lm.overview) || (cat && cat.overview) || "");
    // Méta en texte : « 2017 · ★ 7,6 · 2 h 44 » + classification + 4K
    // Carte suivie sur TV (épisode, reprise) : année et note complétées depuis le catalogue
    const src = lm || cat || {};
    const fad = m.first_air_date || src.first_air_date;
    const year = m.year || src.year || (fad ? String(fad).slice(0, 4) : "");
    const note = m.vote_average > 0 ? m.vote_average : src.vote_average;
    const parts = [];
    if (year) parts.push(`<span>${esc(String(year))}</span>`);
    if (note > 0) parts.push(`<span class="cv-dot"><span class="cv-star" aria-hidden="true">★</span> ${_fmtNote(note)}</span>`);
    const seasons = m.number_of_seasons || (cat && cat.number_of_seasons);
    const dur = isShow ? (seasons ? trn(seasons, "{n} saison", "{n} saisons") : "")
                       : _fmtDurFr(m.runtime || (lm && lm.runtime));
    if (dur) parts.push(`<span class="cv-dot">${dur}</span>`);
    const q = (lm && lm.quality) || m.quality;
    // NOUVEAU : arrivé il y a moins de 14 jours (added_at, repli cached_at)
    const fresh = _isRecent(m.added_at || m.cached_at ? m : src);
    $("hero-meta").innerHTML = (fresh ? `<span class="cv-badge cv-badge--new">Nouveau</span>` : "")
      + parts.join("")
      + `<span id="hero-age-badge" class="cv-badge cv-badge--rating" style="display:none"></span>`
      + (q === "4K" ? `<span class="cv-badge cv-badge--tech">4K</span>` : "");
    _setHeroAgeBadge(m);
    // Lecture / Reprendre · reste 42 min (C4 : terminé → « Revoir »)
    const p = !isShow && m.file_path ? _getProgress(m.file_path) : null;
    const label = $("hero-play-label");
    if (label) {
      if (p && p.finished) label.textContent = "Revoir";
      else if (p && p.pct >= 2) {
        const rem = _fmtRemainDur((p.duration || 0) - (p.position || 0));
        label.textContent = rem ? tr("Reprendre · reste {d}", { d: rem }) : "Reprendre";
      } else label.textContent = "Lecture";
    }
    _setListBtn($("hero-list-btn"), _isFavorite(m));
    hero.classList.remove("is-switching");
  };
  if (animate && hero.dataset.ready && !_heroReduced()) {
    hero.classList.add("is-switching");
    clearTimeout(hero._paintT);
    hero._paintT = setTimeout(paint, 200);
  } else paint();
  hero.dataset.ready = "1";
}

function setHeroItem(idx) {
  const hero = $("hero");
  const m = _heroItems[idx];
  if (!hero || !m) return;
  const changed = idx !== _heroIdx || _heroShown !== m;
  window.CvHome?.slide(idx, _heroIdx, changed);
  _heroIdx = idx;
  _heroTrailerActive = false;
  clearTimeout(_heroTimer); _heroTimer = null;
  clearTimeout(_heroTrailerTimer); _heroTrailerTimer = null;
  _stopHeroVideo();
  hero.classList.toggle("is-paused", _heroHold || _heroPaused);

  // Pagination : la barre active se remplit sur la durée de la diapo (cv-fill)
  hero.querySelectorAll(".cv-billboard__dot").forEach((d, i) => {
    d.removeAttribute("aria-current");
    if (i === idx) { void d.offsetWidth; d.setAttribute("aria-current", "true"); }
  });

  _heroPaint(m, changed);

  // Diapo suivante préchargée (plus de flash au changement)
  const n = Math.min(_heroItems.length, HERO_MAX);
  const nextM = n > 1 ? _heroItems[(idx + 1) % n] : null;
  const nextUrl = nextM && _heroImgUrl(nextM);
  if (nextUrl) { const pi = new Image(); pi.decoding = "async"; pi.src = nextUrl; }

  // Hero en pause (autre vue, onglet caché, fiche/lecteur ouverts) : on affiche la
  // diapo mais on ne lance NI rotation NI bande-annonce — resumeHero() relancera.
  if (_heroPaused) return;
  _heroSchedule(HERO_SLIDE_MS);
  // Bande-annonce muette après 2,5 s, desktop uniquement (jamais mobile ni TV)
  if (m.tmdb_id && _heroTrailerAllowed()) {
    const snapshotIdx = idx;
    _heroTrailerTimer = setTimeout(() => loadHeroTrailer(m, snapshotIdx), 2500);
  }
}

async function loadHeroTrailer(m, snapshotIdx) {
  if (_heroIdx !== snapshotIdx || _heroPaused) return;
  try {
    const res = await API.trailer(m.tmdb_id, m.media_type === "tv" ? "tv" : "movie", m.title || m.name || "");
    if (!res.key) return;
    if (_heroIdx !== snapshotIdx || _heroPaused) return;

    let heroIframe    = $("hero-iframe");
    const heroVidWrap = $("hero-video-wrap");
    heroIframe._heroSnapshotIdx = snapshotIdx;
    // La vidéo apparaît PAR-DESSUS les images (fondu 450 ms) : les images restent en place
    const _reveal = () => { heroVidWrap.classList.remove("hidden"); heroVidWrap.classList.add("is-playing"); };

    // ── Iframe fallback (YouTube embed) ─────────────────────────
    function _useIframe(key) {
      if (_heroPaused || _heroIdx !== snapshotIdx) return;
      const muted = _heroMuted ? "1" : "0";
      if (heroIframe._heroFallbackTimer) clearTimeout(heroIframe._heroFallbackTimer);
      // Toujours une iframe NEUVE (jamais naviguée) : son 1er chargement remplace
      // l'entrée courante au lieu d'en empiler une (Retour du navigateur intact).
      heroIframe = _cvBlankIframe($("hero-iframe") || heroIframe);
      heroIframe._heroSnapshotIdx = snapshotIdx;
      heroIframe.style.display = "";
      heroIframe.src = [
        `https://www.youtube-nocookie.com/embed/${key}`,
        `?autoplay=1&mute=${muted}&controls=0&loop=0`,
        `&modestbranding=1&rel=0&showinfo=0&enablejsapi=1&iv_load_policy=3`,
        `&hl=${window.cvI18n?.isEn ? "en" : "fr"}&cc_lang_pref=${window.cvI18n?.isEn ? "en" : "fr"}&cc_load_policy=1`,
        `&origin=${encodeURIComponent(location.origin)}`,
      ].join("");
      heroIframe.onload = () => {
        if (_heroIdx !== snapshotIdx) return;
        setTimeout(() => {
          if (_heroIdx !== snapshotIdx) return;
          if (heroIframe._heroFallbackTimer) {
            clearTimeout(heroIframe._heroFallbackTimer);
            delete heroIframe._heroFallbackTimer;
          }
          if (_heroPaused) return;
          _reveal();
          _heroTrailerStarted(0);
          [1500, 3500].forEach(ms => setTimeout(() => {
            try {
              if (heroIframe.contentWindow) {
                heroIframe.contentWindow.postMessage(JSON.stringify({event:"command",func:"setPlaybackQuality",args:["hd1080"]}), "*");
                heroIframe.contentWindow.postMessage(JSON.stringify({event:"command",func:"setPlaybackQualityRange",args:["hd1080","highres"]}), "*");
              }
            } catch(_) {}
          }, ms));
        }, 800);
      };
    }

    // ── Direct video stream via server proxy (yt-dlp + ffmpeg 1080p) ──
    function _useVideo(ytKey) {
      if (_heroVideoEl) { _heroVideoEl.pause(); _heroVideoEl.remove(); _heroVideoEl = null; }
      heroIframe.style.display = "none";
      const vid = document.createElement("video");
      vid.autoplay = true;
      vid.muted = _heroMuted;
      vid.playsInline = true;
      _heroVideoEl = vid;
      heroVidWrap.insertBefore(vid, heroVidWrap.querySelector(".yt-no-ui"));
      vid.addEventListener("canplay", () => {
        if (_heroIdx !== snapshotIdx || _heroPaused) return;
        _reveal();
        const d = isFinite(vid.duration) ? vid.duration - (vid.currentTime || 0) : 0;
        _heroTrailerStarted(d);
      }, { once: true });
      vid.addEventListener("ended", () => {
        if (_heroIdx === snapshotIdx) _heroTrailerEnded();
      }, { once: true });
      vid.addEventListener("error", () => {
        if (_heroVideoEl) { _heroVideoEl.remove(); _heroVideoEl = null; }
        heroIframe.style.display = "";
        _useIframe(ytKey);
      }, { once: true });
      vid.src = `/api/trailer-proxy/${ytKey}`;
    }

    // ── Main: proxy stream (yt-dlp + ffmpeg), fall back to iframe on error ──
    if (_heroIdx !== snapshotIdx || _heroPaused) return;
    _useVideo(res.key);
  } catch (_) {}
}

/* ── Son : bouton visible SEULEMENT quand une bande-annonce joue (§6.9) ── */
function _paintHeroMute() {
  const b = $("hero-mute-btn");
  if (!b) return;
  const w = $("hero-video-wrap");
  const playing = !!(w && w.classList.contains("is-playing"));
  b.classList.toggle("hidden", !playing);
  b.innerHTML = _heroMuted ? SVG_MUTE : SVG_UNMUTE;
  b.setAttribute("aria-pressed", _heroMuted ? "false" : "true");
  b.setAttribute("aria-label", _heroMuted ? "Activer le son" : "Couper le son");
}
function toggleHeroSound() {
  _heroMuted = !_heroMuted;
  _paintHeroMute();
  if (_heroVideoEl) {
    _heroVideoEl.muted = _heroMuted;
    return;
  }
  const iframe = $("hero-iframe");
  if (iframe.contentWindow && iframe.src && iframe.src.includes("youtube")) {
    iframe.contentWindow.postMessage(
      JSON.stringify({ event: "command", func: _heroMuted ? "mute" : "unMute", args: "" }),
      "*"
    );
  }
}

/* ── Rangées de l'accueil (DESIGN_SYSTEM §5.9) ──
   Reprendre → Nouveautés → Nouvelles séries → Ma liste → Parce que
   tu as regardé X (2 max) → Top 10 → Tendances dans ta biblio → Sagas et univers →
   genres (6 max) → À demander (dernier). Une rangée vide n'est JAMAIS rendue ; les
   rangées asynchrones ont leur emplacement réservé (retiré s'il reste vide). */
let _homeTopRank = new Map();          // file_path | "show:<clé>" → rang du Top 10 (badge TOP n)
function _syncWeeklyTop10() {
  App._top10Movies = window.CvWeeklyTop10.items("movie");
  App._top10Shows = window.CvWeeklyTop10.items("show");
  _homeTopRank = new Map();
  App._top10Movies.forEach((m, i) => m.file_path && _homeTopRank.set(m.file_path, i + 1));
  App._top10Shows.forEach((s, i) => s.show_key && _homeTopRank.set("show:" + s.show_key, i + 1));
}
window.addEventListener("cv:weekly-top10-change", _syncWeeklyTop10);
const _NEW_DAYS = 14;
/* Date d'ARRIVÉE en ms : `added_at` (secondes unix, 1re fois que le fichier a été vu —
   contrat serveur) ; repli sur `cached_at` (date de mise en cache TMDB) si absent. */
function _addedMs(it) {
  if (!it) return 0;
  const a = +it.added_at;
  if (a > 0) return a < 1e12 ? a * 1000 : a;
  const t = Date.parse(String(it.cached_at || "").replace(" ", "T"));
  return t > 0 ? t : 0;
}
function _isRecent(it) {
  const t = _addedMs(it);
  return t > 0 && (Date.now() - t) < _NEW_DAYS * 86400000;
}
/* Tailles des ensembles derrière « Tout voir » (carte de fin « Voir les N titres ») :
   films disponibles et reconnus, dédoublonnés par tmdb_id. 0 = catalogue pas encore là. */
function _homeMovieSet(pred) {
  const seen = new Set();
  let n = 0;
  (App.movies || []).forEach(m => {
    if (!m || m.missing || !(m.poster_path || m.backdrop_path) || (pred && !pred(m))) return;
    const k = m.tmdb_id ? "t" + m.tmdb_id : "f" + m.file_path;
    if (seen.has(k)) return;
    seen.add(k); n++;
  });
  return n;
}
function _homeMovieTotal() { return _homeMovieSet(null); }
function _homeGenreTotal(genre) {
  return _homeMovieSet(m => (m.genres || []).some(g => ((g && g.name) || g) === genre));
}
/* Note pondérée (bayésienne) : un 10/10 sur 1 vote ne passe plus devant (HOME-06). */
function _weightedTop(list, m = 200) {
  const rated = (list || []).filter(x => x.vote_average > 0);
  if (!rated.length) return [];
  const C = rated.reduce((s, x) => s + x.vote_average, 0) / rated.length;
  const hasVotes = rated.some(x => x.vote_count != null);
  return rated
    .filter(x => !hasVotes || (x.vote_count || 0) >= 50)
    .map(x => { const v = hasVotes ? (x.vote_count || 0) : m; return [x, (v / (v + m)) * x.vote_average + (m / (v + m)) * C]; })
    .sort((a, b) => b[1] - a[1]).map(p => p[0]);
}
/* Ce qui est réellement affiché : une actualisation en arrière-plan ne
   redessine l'accueil que si ça change (sinon il clignotait sans raison). */
function _homeSignature(data) {
  const pick = it => [it?.file_path || it?.show_key || it?.tmdb_id || "", it?.poster_path || "", it?.title || it?.name || "", it?.favorite ? 1 : 0].join("|");
  return JSON.stringify([data.new_movies, data.new_shows, data.my_list, App.movies, App.series]
    .map(list => Array.isArray(list) ? list.map(pick) : 0));
}
function _homeSlot(wrap, cls, kept) {
  const s = document.createElement("div");
  s.className = "cv-home-slot " + cls;
  s.dataset.slot = cls;
  s.style.display = "contents";
  // Actualisation en arrière-plan : l'ancienne rangée reste là jusqu'à l'arrivée de la nouvelle.
  if (kept?.[cls]) s.append(...kept[cls]);
  wrap.appendChild(s);
  return s;
}
function _fillSlot(slot, ...rows) {
  if (slot.dataset.slot) rows.forEach(row => { row.dataset.homeSlot = slot.dataset.slot; });
  slot.replaceWith(...rows);
}

function buildHomeRows(data, recoRows) {
  const wrap = $("home-rows");
  if (!wrap) return;
  window.CvHome?.detach();
  const retainedResume = window.CvLiveDom?.active ? wrap.querySelector('.ip-row:not(.is-skeleton)') : null;
  const kept = {};
  if (window.CvLiveDom?.active) wrap.querySelectorAll("[data-home-slot]").forEach(row => (kept[row.dataset.homeSlot] ||= []).push(row));
  wrap.innerHTML = "";
  // « Reprendre » arrive juste après (buildInProgressRow) : un squelette paysage tient sa place
  if(retainedResume)wrap.prepend(retainedResume);
  else if(!window.CvLiveDom?.active)wrap.insertAdjacentHTML("afterbegin", `<section class="cv-row cv-row--landscape is-skeleton ip-row" aria-hidden="true">
      <div class="cv-row__head"><div class="cv-row__title cv-skel"></div></div>
      <div class="cv-row__viewport"><div class="cv-row__track">${
        Array.from({ length: 5 }, () => `<div class="cv-skel-card cv-skel"></div>`).join("")}</div></div>
    </section>`);

  // Séries « vivantes » connues du catalogue (filtre déchet + séries mortes) : sert à
  // écarter des rangées serveur les séries que /api/series ne sert plus.
  const liveShows = (App.series && App.series.length) ? new Set(App.series.map(s => s.show_key)) : null;
  const isLive = sk => !liveShows || liveShows.has(sk);

  // Même classement public dans les trois accueils, y compris les titres absents.
  _syncWeeklyTop10();

  const rows = [];
  // Conservés pour le catalogue Séries, sans rangée sur l'accueil général.
  const newEps = (Array.isArray(data.new_episodes) ? data.new_episodes : [])
    .filter(e => e.file_path && isLive(e.show_key) && !_isPseudoShow(e.show_key)
              && (e.still_path || e.backdrop_path || e.poster_path));
  App._homeNewEps = newEps;
  // Nouveautés (films) : badge NOUVEAU sur ce qui a moins de 14 jours
  if (data.new_movies && data.new_movies.length)
    rows.push({ title: "Nouveautés", items: data.new_movies, type: "movie", seeAll: () => _seeAllMovies(),
                opts: { isNew: _isRecent, total: _homeMovieTotal() } });
  // Nouvelles séries : fournies par /api/home (plus de dépendance à l'ordre d'arrivée
  // de /api/series — HOME-07) ; repli sur le catalogue pour un ancien serveur.
  const newShows = (Array.isArray(data.new_shows) && data.new_shows.length
      ? data.new_shows
      : [...(App.series || [])].sort((a, b) => _addedMs(b) - _addedMs(a)))
    .filter(s => s.poster_path && isLive(s.show_key) && !_isPseudoShow(s.show_key)).slice(0, 20);
  if (newShows.length)
    rows.push({ title: "Nouvelles séries", items: newShows, type: "show", seeAll: () => setView("series"),
                opts: { isNew: _isRecent, total: (App.series || []).filter(s => s.poster_path && !_isPseudoShow(s.show_key)).length } });
  // « Ma liste » (favoris PAR COMPTE, films ET séries — contrat C6).
  // Le serveur peut la fournir (`my_list`) ; sinon on la compose depuis le catalogue.
  const myListAll = (Array.isArray(data.my_list) && data.my_list.length
      ? data.my_list.map(it => ({ ...it, __rowType: (it.media_type === "tv" || it.show_key && !it.file_path) ? "show" : "movie" }))
      : [
          ...(App.movies || []).filter(m => m.favorite && m.poster_path).map(m => ({ ...m, __rowType: "movie" })),
          ...(App.series || []).filter(s => s.favorite && s.poster_path).map(s => ({ ...s, __rowType: "show" })),
        ]);
  const myList = myListAll.slice(0, 20);
  if (myList.length)
    rows.push({ title: "Ma liste", items: myList, type: "movie", seeAll: () => setView("favorites"),
                opts: { total: myListAll.length } });
  // « Parce que tu as regardé X » (recommandations perso), 2 rangées au plus
  rows.push({ recommendations: true });
  rows.push({ weeklyTop: "movie" }, { weeklyTop: "show" });
  // « Parcourir par genre » : tuiles paysage (image + nom + nombre de films)
  const tiles = _genreTiles((App.movies || []).filter(m => m.poster_path), _seeAllGenre, 14);
  if (tiles.length >= 4) rows.push({ title: "Parcourir par genre", items: tiles, type: "genre", opts: { landscape: true } });

  // Vitrines : un film puis une série mis en scène en grand entre les rangées
  const spotSeen = new Set();
  const sm = _cvPickSpot(App.movies, false, 7, spotSeen), ss = _cvPickSpot(App.series, true, 13, spotSeen);
  if (sm) rows.splice(Math.min(3, rows.length), 0, { spot: sm, isShow: false, kicker: "Le film du jour" });
  if (ss) rows.splice(Math.min(8, rows.length), 0, { spot: ss, isShow: true, kicker: "La série à dévorer" });

  const firstBatch = rows.length;
  const put = (r, i) => {
    if (r.recommendations) {
      const slot = _homeSlot(wrap, "cv-home-slot--recommendations", kept);
      const seq = _homeLoadSeq;
      Promise.resolve(recoRows).then(list => {
        if (seq !== _homeLoadSeq || !slot.isConnected) return;
        const valid = Array.isArray(list) ? list.filter(rr => Array.isArray(rr?.movies) && rr.movies.length) : [];
        _fillSlot(slot, ...valid.slice(0, 2).map(rr =>
          buildRow(tr("Parce que tu as regardé {title}", { title: rr.seed_title || "" }).trim(), rr.movies, "movie",
            false, "", null, { adaptive: true, immersive: true, sub: "Des titres qui y ressemblent" })));
        window.CvHome?.place();
      }).catch(() => { if (!slot.childElementCount) slot.remove(); });
      return;
    }
    if (r.weeklyTop) { wrap.appendChild(window.CvWeeklyTop10.createRow(r.weeklyTop)); return; }
    if (r.spot || r.epBanner) {
      wrap.appendChild(r.spot ? _cvSpotlight(r.spot, r.isShow, r.kicker) : _cvEpBanner(r.epBanner));
      return;
    }
    const row = buildRow(r.title, r.items, r.type, !!r.top10, "", r.seeAll || null, { ...(r.opts || {}), immersive: true });
    // Entrée : 3 premières rangées seulement, 40 ms de décalage plafonné à 200 ms
    if (i < 3) row.classList.add("cv-rise");
    wrap.appendChild(row);
  };
  rows.forEach(put);

  // Emplacements asynchrones (dans l'ordre) : tendances en biblio, sagas
  _fillHomeTrending(_homeSlot(wrap, "cv-home-slot--trending", kept), _homeSlot(wrap, "cv-home-slot--request", kept));
  _fillHomeUniverses(_homeSlot(wrap, "cv-home-slot--sagas", kept));

  // Genres : `genres` ORDONNÉ par le serveur (tirage du jour par compte, sans doublon) ;
  // ancien serveur (`by_genre` = 15 premiers par ordre ALPHABÉTIQUE) → tirage du jour
  // côté client dans le catalogue, non vus bien notés d'abord, dédoublonné (HOME-06).
  let genreRows = Array.isArray(data.genres) ? data.genres.map(g => [g && g.name, g && g.items]) : null;
  if (!genreRows) {
    const pool = (App.movies || []).filter(m => m.poster_path && !m.missing);
    if (pool.length) {
      const byG = {};
      pool.forEach(m => (m.genres || []).forEach(g => { const n = g.name || g; if (n) (byG[n] = byG[n] || []).push(m); }));
      const names = _dailyShuffle(Object.keys(byG).filter(n => byG[n].length >= 8), 17).slice(0, 6);
      const seen = new Set();
      genreRows = names.map((n, k) => {
        const list = _dailyShuffle(byG[n], 31 + k)
          .sort((a, b) => ((a.watch_status === "watched") - (b.watch_status === "watched")) || ((b.vote_average >= 6) - (a.vote_average >= 6)))
          .filter(m => !seen.has(m.file_path) && seen.add(m.file_path)).slice(0, 20);
        return [n, list];
      });
    } else genreRows = Object.entries(data.by_genre || {});
  }
  genreRows.filter(([g, items]) => g && items && items.length >= 4).slice(0, 6).forEach(([genre, items], k) =>
    put({ title: genre, items, type: "movie", seeAll: () => _seeAllGenre(genre), opts: { total: _homeGenreTotal(genre) } }, firstBatch + k));
  // « À demander » : toujours en dernier (rempli par _fillHomeTrending)
  wrap.appendChild(wrap.querySelector(".cv-home-slot--request"));
  window.CvHome?.place();
}

/* « Voir tout » depuis une section de l'accueil → vue Films filtrée */
function _seeAllGenre(genre) {
  App.filter.genre = genre; App.filter.source = null; App.filter.showAll = false; App.filter.search = "";
  setView("movies"); renderMovies(); _syncMoviesChip(genre);
}
function _seeAllMovies() {
  App.filter.genre = null; App.filter.source = null; App.filter.showAll = true; App.filter.search = "";
  setView("movies"); renderMovies(); _syncMoviesChip(null);
}
// _syncMoviesChip : js/catalog.js (lot W3) — la barre se resynchronise sur App.filter.

/* Rafraîchit "Reprendre la lecture" — appelé après la fermeture du player */
window.refreshInProgress = function () {
  if ($("home-rows")) buildInProgressRow($("home-rows"), null, true);
  if (App.view === "movies")    buildInProgressRow($("movies-in-progress"),    "movie");
  if (App.view === "series")    buildInProgressRow($("series-in-progress"),    "episode");
  if (App.view === "favorites") buildInProgressRow($("favorites-in-progress"), "movie");
  // Au retour du lecteur : état « vu » / progression du titre qu'on vient de regarder
  // remis à jour LOCALEMENT (le serveur l'a marqué vu en fin de lecture — vu-11).
  _syncAfterPlayback();
  // Et le hero reprend s'il n'y a plus rien devant lui.
  setTimeout(resumeHero, 400);
};

/* ── Titre en cours de lecture (pour resynchroniser au retour du lecteur) ──
   Player.open est enveloppé une seule fois : on note ce qu'on lance, on applique le
   réglage « Reprendre automatiquement » (WSEC-01) et on démasque de « Reprendre »
   ce que l'utilisateur relance. Les enchaînements internes du lecteur (épisode
   suivant) ne passent pas par ici : la resynchro relit donc la série entière. */
let _openingSequence = 0, _openingCard = null;
function _endOpening() {
  ++_openingSequence;
  const status = $("opening-film");
  if (status) { status.hidden = true; status.textContent = ""; }
  if (_openingCard) { _openingCard.removeAttribute("data-cv-opening"); _openingCard = null; }
}
function _beginOpening(title, key) {
  _endOpening();
  const sequence = _openingSequence;
  if (key) {
    const id = CSS.escape(String(key));
    _openingCard = document.querySelector('.view.active [data-fp="' + id + '"], .view.active [data-show-key="' + id + '"]');
    _openingCard?.setAttribute("data-cv-opening", "");
  }
  const status = $("opening-film");
  status.textContent = title ? tr("Ouverture de « {title} »…", { title }) : tr("Ouverture du lecteur…");
  status.hidden = false;
  return () => sequence === _openingSequence;
}
App._lastPlayed = null;
App._explicitResume = false;
(function _wrapPlayerOpen() {
  if (typeof Player === "undefined" || !Player || typeof Player.open !== "function" || Player.open._cvWrapped) return;
  const orig = Player.open;
  const wrapped = function (filePath, title = "", startSec = 0, episodeCtx = null, liveUrl = null, directUrl = null) {
    _endOpening();
    const explicit = App._explicitResume; App._explicitResume = false;
    if (filePath && !liveUrl) {
      App._lastPlayed = { fp: filePath, isEp: !!episodeCtx, showKey: (episodeCtx && episodeCtx.showKey) || "", at: Date.now() };
      _localResumeUnhide(filePath, episodeCtx && episodeCtx.showKey);
      // « Reprendre automatiquement » désactivé : on part du début, sauf si l'utilisateur
      // a EXPLICITEMENT choisi de reprendre (carte « Reprendre la lecture »).
      if (_Settings.autoResume === false && startSec > 0 && !explicit) {
        startSec = 0;
        toast("Lecture depuis le début (reprise automatique désactivée)");
      }
    }
    pauseHero();
    return orig.call(this, filePath, title, startSec, episodeCtx, liveUrl, directUrl);
  };
  wrapped._cvWrapped = true;
  Player.open = wrapped;
})();

async function _syncAfterPlayback() {
  const lp = App._lastPlayed;
  if (!lp || !lp.fp) return;
  // Lecture encore en cours (mini-lecteur) : on resynchronisera à la fermeture.
  const po = $("player-overlay");
  if (po && po.classList.contains("visible")) return;
  // Une seule resynchro par lecture (refreshInProgress est aussi appelé après un
  // marquage « vu » ou un retrait : inutile de relire la fiche série à chaque fois).
  App._lastPlayed = null;
  try {
    if (!lp.isEp) {
      const p = await API.movieProgress(lp.fp).catch(() => null);
      if (!p) return;
      _setProgress(lp.fp, p);
      const m = _movieByFp(lp.fp);
      if (m && _isFinished(p) && m.watch_status !== "watched") {
        m.watch_status = "watched";
        _applyCardState(m.file_path);
        if (App.view === "movies" && App.filter.watched) renderMovies();
        // cache-07 : l'accueil (Découvrir, rangées) sera recalculé au prochain passage,
        // et les autres vues (mur de bulles…) sont prévenues.
        App._homeStale = true;
        try { window.dispatchEvent(new CustomEvent("cv:watched", { detail: { file_path: m.file_path, watched: true } })); } catch (_) {}
      } else if (m) {
        _applyCardState(m.file_path);
      }
    } else if (lp.showKey) {
      // Série : le lecteur a pu enchaîner plusieurs épisodes → on relit la fiche.
      const d = await API.seriesDetail(lp.showKey).catch(() => null);
      if (!d) return;
      _applySeriesWatched(lp.showKey, d.episodes || []);
      if (_currentSeries && _currentSeries.show_key === lp.showKey) {
        _currentSeries.episodes = d.episodes || _currentSeries.episodes;
        if (d.next_up) _currentSeries.next_up = d.next_up;
      }
    }
  } catch (_) {}
}

/* Retour sur l'onglet (lecture faite sur un autre appareil entre-temps — R11 web) :
   on relit « Reprendre », au plus une fois toutes les 30 s. */
let _lastVisibleRefresh = 0;
function _onTabVisibleAgain() {
  if (typeof Auth === "undefined" || !Auth.token) return;
  const now = Date.now();
  if (now - _lastVisibleRefresh < 30000) return;
  _lastVisibleRefresh = now;
  if ($("home-rows")) buildInProgressRow($("home-rows"), null, true);
}

/* ── Masquage LOCAL de « Reprendre » (repli, R09) ──
   Utilisé seulement si le serveur n'a pas encore la route de masquage : la carte ne
   revient plus tant qu'on ne relance pas ce titre / cette série. Par compte. */
function _ipHiddenKey() { return "cv_ip_hidden_" + ((typeof Auth !== "undefined" && Auth.user && Auth.user.username) || "_"); }
function _ipHiddenGet() {
  try { return JSON.parse(localStorage.getItem(_ipHiddenKey()) || "{}") || {}; } catch (_) { return {}; }
}
function _ipHiddenSet(o) { try { localStorage.setItem(_ipHiddenKey(), JSON.stringify(o)); } catch (_) {} }
function _localResumeHide(key) {
  const o = _ipHiddenGet();
  o[key] = Date.now();
  // borne : 200 entrées au plus, 180 jours au plus
  const cutoff = Date.now() - 180 * 86400 * 1000;
  const kept = Object.entries(o).filter(([, t]) => t > cutoff).sort((a, b) => b[1] - a[1]).slice(0, 200);
  _ipHiddenSet(Object.fromEntries(kept));
}
function _localResumeUnhide(fp, showKey) {
  const o = _ipHiddenGet();
  let changed = false;
  const kf = "file:" + String(fp || "").toLowerCase();
  if (o[kf]) { delete o[kf]; changed = true; }
  if (showKey && o["show:" + showKey]) { delete o["show:" + showKey]; changed = true; }
  if (changed) _ipHiddenSet(o);
}
function _isLocallyHidden(it) {
  const o = _ipHiddenGet();
  if (!Object.keys(o).length) return false;
  if (it.show_key && o["show:" + it.show_key]) return true;
  return !!o["file:" + String(it.file_path || "").toLowerCase()];
}

/* Nettoie la liste « Reprendre » renvoyée par le serveur :
   - « séries » fantômes faites de films rangés par année (voir _isPseudoShow) :
     une carte « épisode suivant » y lancerait un AUTRE film → écartée ; une reprise
     en cours y est affichée comme le FILM qu'elle est vraiment (titre, image) ;
   - titres masqués localement (repli R09). */
function _cleanInProgress(items) {
  const out = [];
  for (const it of (items || [])) {
    if (!it || !it.file_path) continue;
    if (it.type === "episode") {
      const asMovie = _movieByFp(it.file_path);
      if (asMovie || _isPseudoShow(it.show_key)) {
        if (it.next_episode) continue;
        if (asMovie) {
          out.push({ ...it, type: "movie", title: asMovie.title || it.title, year: asMovie.year || "",
                     tmdb_id: asMovie.tmdb_id || 0, show_key: "", poster_path: asMovie.poster_path || "",
                     backdrop_path: asMovie.backdrop_path || "", still_path: "" });
          continue;
        }
      }
    }
    if (_isLocallyHidden(it)) continue;
    out.push(it);
  }
  return out;
}

/* Lance un élément de « Reprendre » (accueil, profil, panneau rapide) avec sa position
   FRAÎCHE lue au serveur au moment du clic (R11 : la carte peut dater d'avant une
   lecture sur un autre appareil) ; repli sur la position de la carte. */
async function _playInProgressItem(item, fromStart = false) {
  const fp = item && item.file_path;
  if (!fp) { toast("Fichier introuvable", "error"); return; }
  const isEp = item.type === "episode";
  if (window.CvLibraries?.denied(isEp ? "series" : "movies")) return;
  const code = isEp ? _sxex(item.season_number || 1, item.episode_number || 1) : "";
  const name = isEp
    ? `${item.title || ""} — ${code}${item.episode_title ? " · " + item.episode_title : ""}`
    : (item.title || "");
  const current = _beginOpening(name, fp);
  const detailsPending = isEp && item.show_key ? API.seriesDetail(item.show_key).catch(() => null) : Promise.resolve(null);
  const [prog, series] = await Promise.all([
    _withTimeout(isEp ? API.seriesProgress(fp) : API.movieProgress(fp), 900),
    _withTimeout(detailsPending, 900),
  ]);
  // Terminé (C4) → on repart de zéro ; « épisode suivant » → SA propre position (C5).
  // Carte seule (serveur injoignable) : même règle sur les champs de la carte.
  // « Recommencer » (menu ⋯ de la carte) : depuis le début, quelle que soit la position.
  if (!current()) return;
  const pos = fromStart ? 0 : (prog && typeof prog.position === "number") ? _resumeStart(prog) : _resumeStart(item);
  App._explicitResume = true;
  // Même sans réponse détaillée, une reprise d'épisode reste une lecture de série.
  const fallbackSeries = isEp ? { name: item.title, show_key: item.show_key, detailsPending, episodes: [{
    file_path: fp, season_number: item.season_number, episode_number: item.episode_number,
    title: item.episode_title,
  }] } : null;
  Player.open(fp, name, pos, series || fallbackSeries ? _buildEpCtx(series || fallbackSeries, fp) : null);
}

/* Retire une carte de « Reprendre » (films ET séries — R09). Le serveur masque la
   série (ou le fichier) pour CE compte jusqu'à une vraie reprise ; sur un serveur pas
   encore à jour, repli = remise à zéro + masquage local. */
async function _hideFromResume(fp, showKey, card) {
  if (card) {
    const row = card.closest(".ip-row");
    // Le focus passe à la carte voisine, jamais au <body> (§7.1)
    const siblings = row ? [...row.querySelectorAll(".cv-card, .row-card")] : [];
    const index = siblings.indexOf(card), sib = siblings[index + 1] || siblings[index - 1];
    const immersive = !!card.closest("#home-resume");
    const hadFocus = card.contains(document.activeElement);
    card.remove();
    if (row && !row.querySelector(".cv-card, .row-card")) row.remove();
    if (immersive) window.CvHome?.place();
    if (hadFocus && sib) { const l = sib.querySelector(".cv-card__link"); if (l) { l.tabIndex = 0; l.focus(); } }
  }
  try {
    await API.hideFromResume(fp, showKey || "");
  } catch (e) {
    // Repli SEULEMENT si le serveur n'a pas encore la route (404/405) : sur une simple
    // panne réseau / erreur serveur, on n'efface surtout pas la position enregistrée.
    if (!_isMissingRoute(e)) {
      toast("Impossible de retirer ce titre pour l'instant", "error");
      if (window.refreshInProgress) window.refreshInProgress();   // la carte revient
      return;
    }
    try { await API.resetProgress(fp); } catch (_) {}
    _localResumeHide(showKey ? "show:" + showKey : "file:" + String(fp).toLowerCase());
  }
  if (window.refreshInProgress) window.refreshInProgress();
  toast("Retiré de « Reprendre »");
}

/* ── "Reprendre la lecture" row ── */
// A quick series of section visits needs one account-scoped server snapshot.
let _navigationResume = null;
document.addEventListener("cv:auth-changed", () => { _navigationResume = null; });
function _resumeForRow(navigation, account) {
  const cached = _navigationResume;
  if (navigation && cached && cached.account === account && performance.now() < cached.expires) return cached.promise;
  const entry = { account, expires: Infinity };
  entry.promise = API.inProgress().then(items => {
    entry.expires = performance.now() + 3000;
    return items;
  }, error => {
    if (_navigationResume === entry) _navigationResume = null;
    throw error;
  });
  _navigationResume = entry;
  return entry.promise;
}

async function buildInProgressRow(container, typeFilter = null, prepend = false, navigation = false) {
  if (!container) return;
  // Jeton : si deux rafraîchissements se croisent, seul le PLUS RÉCENT dessine
  // (sinon la rangée « Reprendre » apparaissait en double).
  const seq = container._ipSeq = (container._ipSeq || 0) + 1;
  const account = Auth.user?.id;
  try {
    const [items] = await Promise.all([
      _resumeForRow(navigation, account),
      // le nettoyage a besoin du catalogue films (déjà en cours de chargement)
      _withTimeout(App.moviesReady, 5000),
    ]);
    if (seq !== container._ipSeq || account !== Auth.user?.id) return;
    const cleaned = _cleanInProgress(items);
    const filtered = typeFilter ? cleaned.filter(i => i.type === typeFilter) : cleaned;
    // On retire les anciennes lignes APRÈS le fetch → évite les doublons
    // si deux rafraîchissements tournent en même temps (ex. pendant un scan).
    // Le focus clavier reste sur la même carte après un rafraîchissement
    const destination = container.id === "home-rows" ? (window.CvHome?.resumeTarget() || container) : container;
    const old = destination.querySelector(":scope > .ip-row");
    const signature=JSON.stringify(filtered);
    if (old?._cvLiveSignature === signature) {
      if (destination !== container) container.querySelector(".ip-row.is-skeleton")?.remove();
      return;
    }
    const finishLive=window.CvLiveDom?.capture(destination);
    const focusId = old && old.contains(document.activeElement) && document.activeElement.dataset
      ? document.activeElement.dataset.focusId : null;
    container.querySelectorAll(".ip-row").forEach(el => el.remove());
    if (destination !== container) destination.querySelectorAll(".ip-row").forEach(el => el.remove());
    if (!filtered.length) { if (container.id === "home-rows") window.CvHome?.place(); return; }
    // Cartes paysage 16:9 : titre de l'épisode + temps restant + « Épisode suivant » + ⋯
    const row = buildRow("Reprendre", filtered, "inprogress", false, "", null, { landscape: true });
    row.classList.add("ip-row");
    row._cvLiveSignature=signature;
    if (destination !== container) destination.appendChild(row);
    else if (prepend) {
      // La carte « Ton bilan est prêt » garde la tête de l'accueil
      const nudge = container.querySelector(":scope > .recap-nudge");
      if (nudge) nudge.after(row); else container.prepend(row);
    } else container.appendChild(row);
    if (container.id === "home-rows") window.CvHome?.place();
    finishLive?.();
    if (focusId) {
      let el = null;
      try { el = row.querySelector(`[data-focus-id="${CSS.escape(focusId)}"]`); } catch (_) {}
      if (el) { row.querySelectorAll(".cv-card__link").forEach(l => l.tabIndex = -1); el.tabIndex = 0; el.focus({ preventScroll: true }); }
    }
  } catch (_) {
    // Échec réseau : on retire le squelette (jamais un faux « vide » qui clignote)
    if (seq === container._ipSeq) container.querySelectorAll(".ip-row.is-skeleton").forEach(el => el.remove());
  }
}

/* ══════════════════════ RANGÉES ET CARTES v3 (§6.2-6.7) ══════════════════════
   Rangée : section.cv-row[role=region][data-nav-row] > .cv-row__head (titre + Tout
   voir) > .cv-row__viewport (flèches souris + piste plein cadre, scroll-snap, 30 % de
   la carte suivante visible). Une seule tabulation par rangée (roving tabindex).
   Signature historique conservée ; 7e paramètre `opts` : {landscape, isNew(item), count}. */
let _cvRowSeq = 0;
const _SVG_CHEV_L = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 18l-6-6 6-6"/></svg>';
const _SVG_CHEV_R = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 6l6 6-6 6"/></svg>';
function buildRow(title, items, type, top10 = false, iconSvg = "", seeAll = null, opts = {}) {
  opts = opts || {};
  const rid = ++_cvRowSeq;
  // Style Netflix : films et séries en vignettes PAYSAGE titrées (sauf Top 10 à gros
  // chiffres, qui garde ses affiches) — réglage Apparence › Cartes des rangées.
  const immersive = !!opts.immersive && !top10 && !document.documentElement.classList.contains("tv") && (type === "movie" || type === "show");
  const box = !immersive && opts.box !== false && !top10 && (type === "movie" || type === "show") && _cvBoxRows();
  const landscape = !!(opts.landscape || box || type === "episode" || type === "inprogress" || type === "saga" || type === "genre");
  const row = document.createElement("section");
  row.className = "cv-row" + (landscape ? " cv-row--landscape" : "") + (top10 ? " cv-row--top10" : "") + (immersive ? " cv-row--immersive" : "");
  if(opts.adaptive) row.classList.add("cv-row--adaptive");
  row.setAttribute("role", "region");
  row.setAttribute("aria-labelledby", `row-${rid}-t`);
  row.dataset.navRow = String(rid);
  const sub = opts.sub != null ? opts.sub : _cvRowSub(title);
  row.innerHTML = `
    <div class="cv-row__head">
      <h2 class="cv-row__title" id="row-${rid}-t">${esc(title === "Reprendre" && window.cvI18n?.isEn ? "Continue watching" : title)}</h2>
      ${opts.count != null ? `<span class="cv-row__count">${esc(String(opts.count))}</span>` : ""}
      ${seeAll ? `<a class="cv-row__more" href="#" data-focus-id="row-${rid}-more">Tout voir<span aria-hidden="true">&nbsp;›</span></a>` : ""}
    </div>
    ${sub ? `<p class="cv-row__sub">${esc(sub)}</p>` : ""}
    <div class="cv-row__viewport">
      <button type="button" class="cv-row__arrow--prev is-hidden" tabindex="-1" aria-hidden="true">${_SVG_CHEV_L}</button>
      <div class="cv-row__track"></div>
      <button type="button" class="cv-row__arrow--next" tabindex="-1" aria-hidden="true">${_SVG_CHEV_R}</button>
    </div>`;
  const track = row.querySelector(".cv-row__track");
  if (top10) _ensureTop10Defs();
  const frag = document.createDocumentFragment();
  items.forEach((item, idx) => {
    // Rangée mixte (Ma liste : films + séries) : chaque élément peut porter son type.
    const card = makeRowCard(item, item.__rowType || type, top10, { ...opts, immersive, rank: idx + 1, box });
    const link = card.querySelector(".cv-card__link");
    if (link) link.dataset.navCol = String(idx);
    frag.appendChild(card);
  });
  // TV : « Tout voir » devient la dernière carte de la rangée (§6.7). Ailleurs, la carte
  // de fin « Voir les N titres » n'apparaît que s'il reste VRAIMENT plus à voir
  // (opts.total = taille de l'ensemble derrière « Tout voir »).
  const total = Math.max(0, Math.floor(+opts.total || 0));
  const more = total > items.length ? total : 0;
  if (seeAll && (more || document.documentElement.classList.contains("tv"))) {
    const mc = _makeMoreCard(seeAll, landscape, more);
    const ml = mc.querySelector(".cv-card__link");
    if (ml) ml.dataset.navCol = String(items.length);
    frag.appendChild(mc);
  }
  track.appendChild(frag);
  const first = track.querySelector(".cv-card__link");
  if (first) first.tabIndex = 0;
  if (seeAll) row.querySelector(".cv-row__more").addEventListener("click", e => { e.preventDefault(); seeAll(); });
  _bindRowArrows(row, track);
  return row;
}

function _cvEpisodePanoramaRow(items) {
  let row;
  const expand = () => {
    const expanded = row.classList.toggle("is-expanded");
    const more = row.querySelector(".cv-row__more");
    more.setAttribute("aria-expanded", String(expanded));
    more.innerHTML = expanded ? 'Réduire<span aria-hidden="true">&nbsp;⌃</span>' : 'Tout voir<span aria-hidden="true">&nbsp;›</span>';
    const track = row.querySelector(".cv-row__track");
    track.scrollLeft = 0;
    track.dispatchEvent(new Event("scroll"));
  };
  row = buildRow("Nouveaux épisodes",items,"episode",false,"",items.length>1?expand:null,
    {landscape:true,episodePanorama:true,sub:"Les dernières arrivées de tes séries"});
  row.classList.add("cv-row--episode-panorama");
  row.classList.toggle("is-single",items.length===1);
  row.dataset.episodeShelf="new";
  const track = row.querySelector(".cv-row__track");
  track.id = row.querySelector(".cv-row__title").id + "-episodes";
  const more = row.querySelector(".cv-row__more");
  if(more){more.setAttribute("aria-expanded","false");more.setAttribute("aria-controls",track.id);}
  for(const dir of ["prev","next"]){
    const arrow = row.querySelector(".cv-row__arrow--"+dir);
    arrow.removeAttribute("aria-hidden");arrow.tabIndex=0;
    arrow.setAttribute("aria-label",dir==="prev"?"Épisodes précédents":"Épisodes suivants");
    row.querySelector(".cv-row__head").append(arrow);
  }
  return row;
}

// Re-evaluate the panorama arrows when the window changes from a full row to a carousel.
(function(){
  let frame=0;
  window.addEventListener('resize',()=>{
    if(frame)return;
    frame=requestAnimationFrame(()=>{frame=0;document.querySelectorAll('.cv-row--episode-panorama .cv-row__track').forEach(t=>t.dispatchEvent(new Event('scroll')));});
  },{passive:true});
})();

/* Flèches : défilement d'une « page » (largeur visible − 2 gouttières), masquées en butée */
function _bindRowArrows(row, track) {
  const prev = row.querySelector(".cv-row__arrow--prev");
  const next = row.querySelector(".cv-row__arrow--next");
  if (!prev || !next) return;
  const step = dir => {
    const pad = parseFloat(getComputedStyle(track).paddingLeft) || 0;
    track.scrollBy({ left: dir * Math.max(160, track.clientWidth - 2 * pad), behavior: _heroReduced() ? "auto" : "smooth" });
  };
  prev.addEventListener("click", () => step(-1));
  next.addEventListener("click", () => step(1));
  let raf = 0;
  // Lecture (mesures) séparée de l'écriture (classes) : voir _cvRowArrowIO.
  const read = () => ({ left: track.scrollLeft, max: track.scrollWidth - track.clientWidth });
  const write = ({ left, max }) => {
    prev.classList.toggle("is-hidden", left <= 4);
    next.classList.toggle("is-hidden", max <= 4 || left >= max - 4);
    if(row.classList.contains('cv-row--episode-panorama')){
      prev.disabled=left<=4;
      next.disabled=max<=4||left>=max-4;
    }
  };
  const upd = () => { raf = 0; write(read()); };
  track.addEventListener("scroll", () => { if (!raf) raf = requestAnimationFrame(upd); }, { passive: true });
  if (_cvRowArrowIO) { _cvRowArrowFns.set(row, { read, write }); _cvRowArrowIO.observe(row); }
  else { setTimeout(upd, 120); setTimeout(upd, 900); }
}
/* Fluidité : avant, chaque rangée mesurait sa piste dans ses propres minuteries
   (2 × ~50 rangées), chaque mesure forçant une mise en page complète, et réveillait
   les rangées hors écran (content-visibility). Maintenant : seulement quand la rangée
   approche de l'écran, toutes les mesures d'abord puis toutes les écritures. */
const _cvRowArrowFns = new WeakMap();
let _cvRowArrowPending = new Set(), _cvRowArrowFrame = 0;
const _cvRowArrowIO = "IntersectionObserver" in window
  ? new IntersectionObserver(entries => {
      for (const e of entries) if (e.isIntersecting) _cvRowArrowPending.add(e.target);
      if (!_cvRowArrowPending.size || _cvRowArrowFrame) return;
      _cvRowArrowFrame = requestAnimationFrame(() => {
        _cvRowArrowFrame = 0;
        const rows = [..._cvRowArrowPending].filter(r => r.isConnected && _cvRowArrowFns.has(r));
        _cvRowArrowPending = new Set();
        const sizes = rows.map(r => _cvRowArrowFns.get(r).read());
        rows.forEach((r, i) => _cvRowArrowFns.get(r).write(sizes[i]));
      });
    }, { rootMargin: "200px 0px" })
  : null;
/* ══════════ Style « Netflix » : aides communes ══════════ */
function _cvNxOn() { return document.documentElement.classList.contains("cv-nx"); }
/* Vignettes paysage titrées dans les rangées : desktop (≥ 1024) hors TV, sauf si
   l'utilisateur a choisi « Affiches » (Apparence › Cartes des rangées). */
function _cvBoxRows() {
  return (typeof _Settings === "undefined" || _Settings.cardStyle !== "poster")
    && window.matchMedia("(min-width: 1024px)").matches
    && !document.documentElement.classList.contains("tv");
}
/* Menus du haut (menu « Plus » du menu horizontal, menu du profil) : fermés à chaque
   navigation. */
function _cvCloseTopMenus() {
  const m = $("cv-topnav-menu"), b = $("cv-topnav-more");
  if (m && !m.hidden) { m.hidden = true; if (b) b.setAttribute("aria-expanded", "false"); }
  const q = $("user-quick-panel");
  if (q) q.classList.add("hidden");
  $("user-avatar-btn")?.setAttribute("aria-expanded","false");
}
(function _cvBindTopnav() {
  const btn = $("cv-topnav-more"), menu = $("cv-topnav-menu");
  if (!btn || !menu) return;
  let hoverT = 0;
  const items = () => [...menu.querySelectorAll('[role="menuitem"]')].filter(a => a.offsetParent !== null);
  const open = (focusFirst) => {
    $("user-quick-panel")?.classList.add("hidden");$("user-avatar-btn")?.setAttribute("aria-expanded","false");
    menu.hidden = false; btn.setAttribute("aria-expanded", "true");
    if (focusFirst) { const f = items()[0]; if (f) f.focus(); }
  };
  const close = (refocus) => {
    if (menu.hidden) return;
    menu.hidden = true; btn.setAttribute("aria-expanded", "false");
    if (refocus) btn.focus();
  };
  btn.addEventListener("click", e => { e.stopPropagation(); menu.hidden ? open(e.detail === 0) : close(false); });
  btn.addEventListener("keydown", e => { if (e.key === "ArrowDown") { e.preventDefault(); open(true); } });
  // Survol (souris) : s'ouvre après 120 ms, se ferme en sortant de « Plus »
  const wrap = btn.parentElement;
  wrap.addEventListener("pointerenter", e => { if (e.pointerType !== "mouse") return; clearTimeout(hoverT); hoverT = setTimeout(() => open(false), 120); });
  wrap.addEventListener("pointerleave", e => { if (e.pointerType !== "mouse") return; clearTimeout(hoverT); hoverT = setTimeout(() => close(false), 180); });
  menu.addEventListener("keydown", e => {
    const list = items(); const i = list.indexOf(document.activeElement);
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      const n = list[(i + (e.key === "ArrowDown" ? 1 : -1) + list.length) % list.length]; if (n) n.focus();
    } else if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); close(true); }
    else if (e.key === "Tab") close(false);
  });
  document.addEventListener("click", e => { if (!menu.hidden && !wrap.contains(e.target)) close(false); });
})();

/* Logos chargés avant le survol, par lots pour les cartes visibles ou proches.
   Les réponses vides du serveur sont provisoires : ne pas garder leur cache HTTP
   pendant la recherche en fond. Les nouvelles tentatives sont groupées et bornées. */
const _cvLogo = { mem: new Map(), ts: new Map(), wait: new Map(), inflight: new Map(), timer: 0, down: false, busy: false, retried: new Map(), retryTimers: new Map(), observer: null, saveT: 0 };
const _CV_LOGO_RETRY_MS = [800,1600,3000,5000,8000,13000,21000,34000];
(function _cvLogoLoad() {
  try {
    const o = JSON.parse(localStorage.getItem("cv_logos_v1") || "{}") || {};
    const now = Date.now();
    Object.entries(o).forEach(([k, v]) => {
      if (Array.isArray(v) && v[0] && now - (+v[1] || 0) < 7 * 86400000) { _cvLogo.mem.set(k, v[0]); _cvLogo.ts.set(k, +v[1]); }
    });
  } catch (_) {}
})();
function _cvLogoSave() {
  clearTimeout(_cvLogo.saveT);
  _cvLogo.saveT = setTimeout(() => {
    try {
      const o = {};
      [..._cvLogo.mem.entries()].slice(-2500).forEach(([k, v]) => { o[k] = [v, _cvLogo.ts.get(k) || Date.now()]; });
      localStorage.setItem("cv_logos_v1", JSON.stringify(o));
    } catch (_) {}
  }, 1500);
}
function _cvLogoApply(card, path) {
  const im = card.querySelector(".cv-card__title-logo,.cv-card__boxlogo");
  if (!im || !path) return;
  const src = API.imageUrl(path, im.classList.contains("cv-card__title-logo") ? "w500" : "w300");
  if (im.getAttribute("src") === src && im.complete && im.naturalWidth) { card.classList.add("has-logo"); return; }
  if (card.isConnected) { const r=card.getBoundingClientRect(); if(r.bottom>-500&&r.top<innerHeight+500)im.loading="eager"; }
  im.onload = () => {if(card.contains(im) && im.getAttribute("src")===src)card.classList.add("has-logo");};
  im.onerror = () => {if(card.contains(im) && im.getAttribute("src")===src){im.removeAttribute("src");card.classList.remove("has-logo");}};
  im.src = src;
}
function _cvLogoRemember(key, path) {
  if(!/^(movie|tv):\d+$/.test(key || "") || !path) return;
  _cvLogo.mem.set(key,path);_cvLogo.ts.set(key,Date.now());_cvLogoSave();
  clearTimeout(_cvLogo.retryTimers.get(key));_cvLogo.retryTimers.delete(key);_cvLogo.retried.delete(key);
  document.querySelectorAll('[data-logo-key="'+key+'"]').forEach(card=>_cvLogoApply(card,path));
}
function _cvLogoFor(card, key, knownPath = "") {
  card.dataset.logoKey=key;
  if(knownPath)_cvLogoRemember(key,knownPath);
  if (_cvLogo.mem.has(key)) { _cvLogoApply(card, _cvLogo.mem.get(key)); return; }
  if (_cvLogo.down) return;
  if (typeof IntersectionObserver === "undefined") { _cvLogoQueue(card,key); return; }
  if (!_cvLogo.observer) _cvLogo.observer = new IntersectionObserver(entries=>{
    entries.forEach(entry=>{
      if(!entry.target.isConnected){_cvLogo.observer.unobserve(entry.target);return;}
      if(!entry.isIntersecting)return;
      _cvLogo.observer.unobserve(entry.target);
      _cvLogoQueue(entry.target,entry.target.dataset.logoKey);
    });
  },{rootMargin:"500px 0px"});
  _cvLogo.observer.observe(card);
}
function _cvLogoQueue(card,key) {
  if(_cvLogo.mem.has(key)){_cvLogoApply(card,_cvLogo.mem.get(key));return;}
  if(_cvLogo.down)return;
  const queue=_cvLogo.inflight.has(key)?_cvLogo.inflight:_cvLogo.wait;
  if(!queue.has(key))queue.set(key,new Set());
  queue.get(key).add(card);
  if(!_cvLogo.busy&&!_cvLogo.timer)_cvLogo.timer=setTimeout(_cvLogoFlush,60);
}
async function _cvLogoFlush() {
  _cvLogo.timer = 0;
  if(_cvLogo.busy||_cvLogo.down)return;
  const keys = [..._cvLogo.wait.keys()];
  const mv = keys.filter(k => k.startsWith("movie:")).slice(0, 80);
  const tv = keys.filter(k => k.startsWith("tv:")).slice(0, 80);
  const batch = [...mv, ...tv];
  if (!batch.length) return;
  _cvLogo.busy=true;
  batch.forEach(k=>{_cvLogo.inflight.set(k,_cvLogo.wait.get(k));_cvLogo.wait.delete(k);});
  let data = null;
  try {
    const q = `movie=${mv.map(k => k.slice(6)).join(",")}&tv=${tv.map(k => k.slice(3)).join(",")}`;
    const r = await fetch("/api/logos?" + q, { headers: API._headers(), cache: "no-store" });
    if (r.status === 404) { _cvLogo.down = true; _cvLogo.wait.clear(); }
    if (r.ok) data = await r.json();
  } catch (_) {}
  batch.forEach(k => {
    const cards = _cvLogo.inflight.get(k) || new Set();
    _cvLogo.inflight.delete(k);
    const i = k.indexOf(":"), p = _cvLogo.mem.get(k) || (data?.[k.slice(0,i)] || {})[k.slice(i+1)];
    if(p){_cvLogoRemember(k,p);cards.forEach(c=>_cvLogoApply(c,p));return;}
    const attempt=_cvLogo.retried.get(k)||0;
    if(!_cvLogo.down&&attempt<_CV_LOGO_RETRY_MS.length&&[...cards].some(c=>c.isConnected)){
      _cvLogo.retried.set(k,attempt+1);
      clearTimeout(_cvLogo.retryTimers.get(k));
      _cvLogo.retryTimers.set(k,setTimeout(()=>{
        _cvLogo.retryTimers.delete(k);
        cards.forEach(c=>{if(c.isConnected)_cvLogoFor(c,k);});
      },_CV_LOGO_RETRY_MS[attempt]));
    }
  });
  _cvLogo.busy=false;
  if (_cvLogo.wait.size && !_cvLogo.timer) _cvLogo.timer = setTimeout(_cvLogoFlush, 60);
  _cvLogoSave();
}

/* ══════════ Vitrines (« Le film du jour », « La série à dévorer ») ══════════
   Un titre mis en scène en grand ENTRE les rangées (image plein cadre, logo officiel,
   méta, synopsis, Lecture / Ma liste / Plus d'infos, affiche en relief) : casse la
   monotonie des rangées d'affiches, comme les pages « à la une » des grands services.
   Choix : bien noté, avec image et synopsis, pas encore vu, jamais le titre du
   billboard ni deux fois le même sur une page ; tirage stable sur la journée. */
function _cvPickSpot(pool, isShow, salt, seen) {
  const key = x => isShow ? "s:" + x.show_key : "m:" + (x.tmdb_id || x.file_path);
  const hero = new Set((_heroItems || []).filter(Boolean).map(h => h.show_key && !h.file_path ? "s:" + h.show_key : "m:" + (h.tmdb_id || h.file_path)));
  const ok = (pool || []).filter(x => x && x.backdrop_path && x.overview && (x.vote_average || 0) >= 6.8 && !x.missing
    && !(isShow && _isPseudoShow(x.show_key)) && !seen.has(key(x)) && !hero.has(key(x)));
  const fresh = ok.filter(x => isShow ? !(+x.watched_count) : x.watch_status !== "watched");
  const pick = _dailyShuffle(fresh.length >= 3 ? fresh : ok, salt)[0] || null;
  if (pick) seen.add(key(pick));
  return pick;
}
function _cvSpotlight(it, isShow, kicker) {
  const el = document.createElement("section");
  el.className = "cv-spot cv-rise";
  const title = isShow ? (it.name || "") : (it.title || it.title_guess || "");
  el.setAttribute("aria-label", tr("{kicker} : {title}", { kicker: tr(kicker), title }));
  el.dataset.backdrop = it.backdrop_path || "";
  const year = isShow ? String(it.first_air_date || "").slice(0, 4) : String(it.year || "");
  const meta = [];
  if (year) meta.push(esc(year));
  if (!isShow && it.runtime) meta.push(esc(_fmtDurFr(it.runtime)));
  if (isShow && it.number_of_seasons) meta.push(trn(it.number_of_seasons, "{n} saison", "{n} saisons"));
  const g = (it.genres || []).slice(0, 3).map(x => esc(_cvGenreName((x && x.name) || x))).filter(Boolean).join(", ");
  if (g) meta.push(g);
  if (+it.vote_average > 0) meta.push(`<span class="cv-spot__star" aria-hidden="true">★</span> ${_fmtNote(it.vote_average)}`);
  const p = !isShow ? _getProgress(it.file_path) : null;
  const resume = p && !p.finished && p.pct >= 2;
  const fav = _isFavorite(isShow ? { ...it, media_type: "tv", file_path: "" } : it);
  el.innerHTML = `
    <div class="cv-spot__media" aria-hidden="true">
      <img class="cv-spot__img" src="${API.imageUrl(it.backdrop_path, "w1280")}" alt="" loading="lazy" decoding="async">
      <div class="cv-spot__scrim"></div>
    </div>
    <div class="cv-spot__body">
      <p class="cv-spot__kicker">${esc(kicker)}</p>
      <img class="cv-spot__logo" alt="" decoding="async" hidden>
      <h2 class="cv-spot__title">${esc(title)}</h2>
      <p class="cv-spot__meta cv-tnum">${meta.join('<span class="cv-spot__dot" aria-hidden="true">·</span>')}</p>
      ${it.overview ? `<p class="cv-spot__ov">${esc(it.overview)}</p>` : ""}
      <div class="cv-spot__actions">
        <button type="button" class="cv-btn cv-btn--play cv-btn--lg" data-spot="play">${_SVG_PLAY}<span class="cv-btn__label">${resume ? "Reprendre" : "Lecture"}</span></button>
        <button type="button" class="cv-iconbtn" data-spot="list" aria-pressed="${fav}" aria-label="${fav ? "Retirer de Ma liste" : "Ajouter à Ma liste"}" title="Ma liste">
          <svg class="cv-ic-off" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>
          <svg class="cv-ic-on" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7"/></svg>
        </button>
        <button type="button" class="cv-btn cv-btn--secondary" data-spot="info"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="12" cy="12" r="9.5"/><path d="M12 11v6M12 7.5v.01"/></svg><span class="cv-btn__label">Plus d'infos</span></button>
      </div>
    </div>
    ${it.poster_path ? `<img class="cv-spot__poster" src="${API.imageUrl(it.poster_path, "w500")}" alt="" loading="lazy" decoding="async">` : ""}`;
  const openIt = () => { if (isShow) openSeriesDetail(it.show_key); else openMovieDetail(it.file_path); };
  el.addEventListener("click", async e => {
    const b = e.target.closest("[data-spot]");
    if (!b) { if (!e.target.closest("button, a")) openIt(); return; }
    e.stopPropagation();
    const a = b.dataset.spot;
    if (a === "play") { if (isShow) _playShowSmart(it.show_key); else playMovie(_movieByFp(it.file_path) || it); }
    else if (a === "info") openIt();
    else if (a === "list") await _toggleFavoriteItem(isShow ? Object.assign(it, { media_type: "tv" }) : (_movieByFp(it.file_path) || it), b);
  });
  // Logo officiel et classification (fiche, mise en cache — même source que le billboard)
  if (typeof _bbExtra === "function") _bbExtra(it, isShow).then(x => {
    if (!x || !el.isConnected) return;
    if (x.logo) {
      const lg = el.querySelector(".cv-spot__logo");
      lg.onload = () => { lg.hidden = false; el.classList.add("has-logo"); };
      lg.src = API.imageUrl(x.logo, "w500");
    }
    if (x.cert) el.querySelector(".cv-spot__meta").insertAdjacentHTML("beforeend",
      `<span class="cv-spot__cert">${esc(/^\d+$/.test(x.cert) ? x.cert + "+" : x.cert)}</span>`);
  });
  const img = el.querySelector(".cv-spot__img");
  if (img) { const ok = () => img.classList.add("is-loaded"); if (img.complete && img.naturalWidth) ok(); else img.addEventListener("load", ok); }
  return el;
}
/* Bandeau « Nouvel épisode » (1 ou 2 épisodes) : image de l'épisode, série, numéro et
   titre, Lecture — au lieu d'une rangée avec une seule vignette perdue. */
function _cvEpBanner(eps) {
  const sec = document.createElement("section");
  sec.className = "cv-row cv-epbanners" + (eps.length > 1 ? " is-duo" : "");
  sec.setAttribute("aria-label", "Nouveaux épisodes");
  sec.innerHTML = `<div class="cv-row__head"><h2 class="cv-row__title">Nouveaux épisodes</h2></div>
    <p class="cv-row__sub">Sortis depuis ton dernier passage</p><div class="cv-epbanners__grid"></div>`;
  const grid = sec.querySelector(".cv-epbanners__grid");
  eps.slice(0, 2).forEach(ep => {
    const ser = (App.series || []).find(s => s.show_key === ep.show_key);
    const pic = ep.still_path || ep.backdrop_path || (ser && ser.backdrop_path) || ep.poster_path || "";
    const code = tr("S{s} · É{e}", { s: ep.season_number || 1, e: ep.episode_number || 1 });
    const a = document.createElement("article");
    a.className = "cv-epb";
    a.innerHTML = `
      <div class="cv-epb__media">${pic ? `<img src="${API.imageUrl(pic, "w780")}" alt="" loading="lazy" decoding="async">` : ""}
        <span class="cv-epb__play" aria-hidden="true">${_SVG_PLAY}</span></div>
      <div class="cv-epb__body">
        <p class="cv-epb__kicker">Nouvel épisode</p>
        <h3 class="cv-epb__show">${esc(ep.show_name || (ser && ser.name) || "")}</h3>
        <p class="cv-epb__ep"><b>${esc(code)}</b>${ep.episode_title ? " — " + esc(ep.episode_title) : ""}</p>
        <div class="cv-epb__actions">
          <button type="button" class="cv-btn cv-btn--play" data-epb="play">${_SVG_PLAY}<span class="cv-btn__label">Lecture</span></button>
          <button type="button" class="cv-btn cv-btn--secondary" data-epb="info"><span class="cv-btn__label">Fiche de la série</span></button>
        </div>
      </div>`;
    a.dataset.backdrop = (ser && ser.backdrop_path) || ep.backdrop_path || ep.still_path || "";
    a.addEventListener("click", e => {
      const b = e.target.closest("[data-epb]");
      if (b && b.dataset.epb === "info") { e.stopPropagation(); openSeriesDetail(ep.show_key); return; }
      _openCard(ep, "episode", { fp: ep.file_path });
    });
    grid.appendChild(a);
  });
  return sec;
}
/* Nom de genre TMDB (servi en français) : traduit en anglais s'il est connu. */
function _cvGenreName(g) { return g && window.cvI18n?.isEn ? tr(String(g)) : g; }
/* Sous-titre éditorial d'une rangée (voix « guide » des grands services). */
const _CV_ROW_SUBS = {
  "Nouveautés": "Arrivés récemment sur le serveur",
  "Nouvelles séries": "Les dernières séries ajoutées",
  "Top 10 de la semaine": "Tendances TMDB de la semaine · disponibles ou à demander",
  "Top 10 des films": "Tendances TMDB de la semaine · disponibles ou à demander",
  "Top 10 des séries": "Tendances TMDB de la semaine · disponibles ou à demander",
  "Parcourir par genre": "Tout le catalogue, rangé par envie",
  "Tendances dans ta biblio": "Ce que le monde regarde en ce moment, et que tu as déjà",
  "Sagas et univers": "Dans l'ordre, du premier au dernier — les sagas entamées d'abord",
  "À demander": "Populaires en ce moment, pas encore sur le serveur",
  "Récemment ajoutés": "Arrivés sur le serveur ces derniers jours",
  "Récemment ajoutées": "Arrivées sur le serveur ces derniers jours",
  "À découvrir ce soir": "Bien notés, jamais vus — renouvelé chaque jour",
  "Sorties récentes": "Sortis ces deux dernières années",
  "En 4K": "La meilleure image de ta vidéothèque",
  "Moins de 1 h 30": "Pour un soir de semaine",
  "Les grands classiques": "D'avant 1985, et toujours au sommet",
  "À revoir sans modération": "Tes grands films, déjà vus",
  "Presque terminées": "Plus que quelques épisodes",
  "Tes prochaines séries": "Très bien notées, pas encore commencées",
  "À binge-watcher": "Trois saisons et plus, pour les longues soirées",
  "Mini-séries": "Une saison, vite vue",
  "Séries cultes": "D'avant 2005, toujours aussi fortes",
  "Nouveautés de ces dernières années": "Sorties ces trois dernières années",
};
function _cvRowSub(title) {
  const t = String(title || "");
  if (_CV_ROW_SUBS[t]) return _CV_ROW_SUBS[t];
  if (/^Parce que tu as regardé/.test(t)) return "Des titres qui y ressemblent";
  if (/^Les années \d/.test(t)) return "Une décennie à l'honneur";
  return "";
}

/* Carte « Voir tout » (dernière carte des rangées sur TV) */
function _makeMoreCard(seeAll, landscape, total = 0) {
  const c = document.createElement("div");
  c.className = "cv-card cv-card--more" + (landscape ? " cv-card--landscape" : "");
  const lbl = total > 0 ? tr("Voir les {n} titres", { n: total.toLocaleString(cvI18n.loc("fr-FR")) }) : tr("Voir tout");
  c.innerHTML = `<a class="cv-card__link" href="#" tabindex="-1" aria-label="${esc(lbl)}">
      <div class="cv-card__art">${_SVG_CHEV_R}<span>${esc(lbl)}</span></div></a>`;
  c.addEventListener("click", e => { e.preventDefault(); seeAll(); });
  return c;
}
/* Dégradé or des chiffres du Top 10 (une seule définition pour toute la page) */
function _ensureTop10Defs() {
  if ($("cv-top10-defs")) return;
  const d = document.createElement("div");
  d.id = "cv-top10-defs";
  d.setAttribute("aria-hidden", "true");
  d.style.cssText = "position:absolute;width:0;height:0;overflow:hidden";
  d.innerHTML = `<svg width="0" height="0" focusable="false"><defs><linearGradient id="cv-top10-grad" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" style="stop-color:var(--cv-gold-hi)"/><stop offset="1" style="stop-color:var(--cv-gold)"/></linearGradient>
      <linearGradient id="cv-rank-fill" x1="0" y1="0" x2="0" y2="1"><stop offset=".12" style="stop-color:var(--cv-gold-hi)"/><stop offset=".62" style="stop-color:var(--cv-gold)"/><stop offset="1" style="stop-color:var(--cv-gold-deep)" stop-opacity=".35"/></linearGradient></defs></svg>`;
  document.body.appendChild(d);
}
function _cvRankNumeral(rank, glass) {
  const shape = glass
    ? `x="88" y="212" text-anchor="end" font-size="270" textLength="${rank >= 10 ? 104 : rank === 1 ? 50 : 78}" lengthAdjust="spacingAndGlyphs"`
    : `x="${rank >= 10 ? 104 : 94}" y="236" text-anchor="end" font-size="300" textLength="${rank >= 10 ? 118 : 86}" lengthAdjust="spacingAndGlyphs"`;
  return `<svg class="cv-card__numeral${glass ? ' cv-rank-glass' : ''}" viewBox="${glass ? '0 0 100 218' : '0 0 100 242'}" preserveAspectRatio="xMinYMax meet" aria-hidden="true"><text ${shape}>${rank}</text></svg>`;
}
/* Roving tabindex : la carte focalisée devient la seule tabulable de sa rangée */
function _rovingSet(link) {
  const track = link.closest(".cv-row__track");
  if (!track) return;
  track.querySelectorAll(".cv-card__link").forEach(l => { if (l !== link) l.tabIndex = -1; });
  link.tabIndex = 0;
  const card = link.closest(".cv-card");
  track.querySelectorAll(".cv-card[data-nav-last]").forEach(c => { if (c !== card) delete c.dataset.navLast; });
  if (card) card.dataset.navLast = "1";
}
function _focusCard(link) {
  if (!link) return;
  _rovingSet(link);
  link.focus({ preventScroll: true });
  const track = link.closest(".cv-row__track");
  const card = link.closest(".cv-card");
  const smooth = _heroReduced() ? "auto" : "smooth";
  if (track && card && track.closest("#home-resume")) {
    card.scrollIntoView({block:"nearest",inline:"nearest",behavior:smooth});
    return;
  }
  if (track && card) {
    const pad = parseFloat(getComputedStyle(track).paddingLeft) || 0;
    const x = card.getBoundingClientRect().left - track.getBoundingClientRect().left + track.scrollLeft - pad;
    const vw = track.clientWidth - 2 * pad, w = card.getBoundingClientRect().width;
    if (document.documentElement.classList.contains("tv")) track.scrollTo({ left: Math.max(0, x), behavior: smooth }); // tenue à la gouttière (§7.4)
    else if (x < track.scrollLeft) track.scrollTo({ left: x, behavior: smooth });
    else if (x + w > track.scrollLeft + vw) track.scrollTo({ left: x + w - vw, behavior: smooth });
  }
  const row = link.closest(".cv-row");
  if (!row) return;
  if (_tvAnchorRow(row)) return;
  const r = row.getBoundingClientRect();
  if (r.top < 0 || r.bottom > window.innerHeight) row.scrollIntoView({ block: "nearest", behavior: smooth });
}
/* TV : la rangée focalisée s'ancre juste SOUS le billboard réduit (§7.4). */
function _tvAnchorRow(row) {
  const hero = $("hero");
  if (!document.documentElement.classList.contains("tv") || !hero || !row.closest("#view-home")
      || hero.classList.contains("is-empty")) return false;
  const v = $("view-home");
  const delta = row.getBoundingClientRect().top - window.innerHeight * 0.36;
  if (v && Math.abs(delta) > 2) v.scrollBy({ top: delta, behavior: _heroReduced() ? "auto" : "smooth" });
  return true;
}

/* Clavier / D-pad dans les rangées : ←/→, Début/Fin, ↑/↓ vers la rangée voisine (carte
   la plus proche en X). Phase de capture : passe avant la navigation spatiale générique. */
window.addEventListener("keydown", e => {
  if (e.altKey || e.ctrlKey || e.metaKey) return;
  const link = e.target && e.target.closest ? e.target.closest(".cv-card__link") : null;
  const track = link && link.closest(".cv-row__track");
  const resume = link && link.closest(".cv-resume-immersive");
  if (resume && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
    const main = resume.querySelector(".cv-resume-main .cv-card__link");
    const next = link === main && e.key === "ArrowDown" ? resume.querySelector(".cv-row__track .cv-card__link")
      : link !== main && e.key === "ArrowUp" ? main : null;
    if (next) { e.preventDefault(); e.stopPropagation(); _focusCard(next); return; }
  }
  if (!track) return;
  const links = [...track.querySelectorAll(":scope > .cv-card > .cv-card__link")];
  const i = links.indexOf(link);
  let target = null;
  if(track.closest(".cv-row--episode-panorama.is-expanded")&&(e.key==="ArrowDown"||e.key==="ArrowUp")){
    const columns=getComputedStyle(track).gridTemplateColumns.split(/\s+/).length;
    const next=links[i+(e.key==="ArrowDown"?columns:-columns)];
    if(next){e.preventDefault();e.stopPropagation();_focusCard(next);return;}
  }
  if (track.closest("#home-resume") && !resume && (e.key === "ArrowDown" || e.key === "ArrowUp")
      && links[i + (e.key === "ArrowDown" ? 1 : -1)]) target = links[i + (e.key === "ArrowDown" ? 1 : -1)];
  else if (e.key === "ArrowRight") target = links[i + 1] || null;
  else if (e.key === "ArrowLeft") target = links[i - 1] || null;
  else if (e.key === "Home") target = links[0];
  else if (e.key === "End") target = links[links.length - 1];
  else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    const dir = e.key === "ArrowDown" ? 1 : -1;
    const scope = link.closest(".view") || document;
    const rows = [...scope.querySelectorAll(".cv-row")].filter(r => r.querySelector(".cv-card__link") && r.offsetParent !== null);
    const cur = link.closest(".cv-row");
    const trow = rows[rows.indexOf(cur) + dir];
    if (trow) {
      const cx = link.getBoundingClientRect().left;
      let bd = Infinity;
      trow.querySelectorAll(".cv-card__link").forEach(l => {
        const d = Math.abs(l.getBoundingClientRect().left - cx);
        if (d < bd) { bd = d; target = l; }
      });
    } else if (dir < 0 && cur && cur.closest("#view-home")) {
      // ↑ depuis la 1re rangée : retour au CTA du billboard (qui reprend sa taille)
      const play = $("hero-play-btn"), hero = $("hero");
      if (!play || !hero || hero.classList.contains("is-empty")) return;
      e.preventDefault(); e.stopPropagation();
      hero.classList.remove("is-reduced");
      play.focus({ preventScroll: true });
      const v = $("view-home"); if (v) v.scrollTo({ top: 0, behavior: _heroReduced() ? "auto" : "smooth" });
      return;
    } else return;                                   // dernière rangée : défilement normal
  } else return;
  e.preventDefault();
  e.stopPropagation();
  if (target) _focusCard(target);
}, true);

/* TV : le billboard se réduit (58 → 36 %) et SUIT la carte focalisée (debounce 250 ms) */
let _heroFollowT = null;
(function _bindHomeFollow() {
  const rowsEl = $("home-rows");
  if (!rowsEl) return;
  rowsEl.addEventListener("focusin", e => {
    const card = e.target.closest && e.target.closest(".cv-card");
    if (card && e.target.classList.contains("cv-card__link")) _rovingSet(e.target);
    if (!document.documentElement.classList.contains("tv")) return;
    const hero = $("hero");
    if (!card || !hero || hero.classList.contains("is-empty")) return;
    hero.classList.add("is-reduced");
    _heroHoldRotation(true);
    _stopHeroMedia();
    const row = card.closest(".cv-row");
    if (row) requestAnimationFrame(() => _tvAnchorRow(row));
    clearTimeout(_heroFollowT);
    _heroFollowT = setTimeout(() => {
      const it = card._cvItem;
      if (it && (it.backdrop_path || it.poster_path || it.still_path) && card.contains(document.activeElement))
        _heroPaint({ ...it, __follow: true, title: it.title || it.show_name || it.name, backdrop_path: it.backdrop_path || it.still_path }, true);
    }, 250);
  });
})();

/* Petits gabarits des cartes v3 */
const _SVG_CHECK = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7"/></svg>';
const _SVG_PLAY  = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M7 4.5v15a1 1 0 0 0 1.5.86l12.5-7.5a1 1 0 0 0 0-1.72L8.5 3.64A1 1 0 0 0 7 4.5z"/></svg>';
const _SVG_PLUS  = '<svg class="cv-ic-off" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>';
const _SVG_MORE  = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><circle cx="5" cy="12" r="2"/><circle cx="12" cy="12" r="2"/><circle cx="19" cy="12" r="2"/></svg>';
const _SVG_CLOSE = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg>';
const _SVG_CLOUD_OFF = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 3l18 18"/><path d="M8.6 8.6A5 5 0 0 0 7 12.5 4 4 0 0 0 7.5 20H17M20.5 17.5A3.5 3.5 0 0 0 18 12.3 6 6 0 0 0 10 6.3"/></svg>';
const _SVG_REQ   = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 8v8M8 12h8"/></svg>';
const _WATCHED_DISC = `<span class="cv-card__watched cv-watched" aria-hidden="true">${_SVG_CHECK}</span>`;
/* Image absente : dégradé 2 teintes tiré du titre + titre centré + « C » or (§6.2) */
function _cardFallbackHtml(title) {
  let h = 0;
  for (const ch of String(title || "")) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  const h1 = h % 360, h2 = (h1 + 40) % 360;
  return `<div class="cv-card__fallback" style="--cv-fb-h1:${h1};--cv-fb-h2:${h2};--cv-fb-c1:hsl(${h1} 35% 18%);--cv-fb-c2:hsl(${h2} 35% 26%)"><span>${esc(title || "Sans titre")}</span></div>`;
}
function _badgeHtml(slot, kind, label, icon = "") {
  return `<span class="cv-card__badge-${slot} cv-badge cv-badge--${kind}">${icon}${esc(label)}</span>`;
}
/* Teinte d'une tuile de genre : palette fixe pour les genres connus (Horreur rouge,
   Comédie jaune, Science-Fiction bleu…), sinon dérivée du nom. */
const _GENRE_HUES = {
  "action": 8, "aventure": 28, "action & adventure": 14, "animation": 188, "comédie": 44, "crime": 352,
  "documentaire": 158, "drame": 266, "familial": 96, "fantastique": 286, "histoire": 22, "horreur": 0,
  "musique": 318, "mystère": 232, "romance": 336, "science-fiction": 202, "science-fiction & fantastique": 206,
  "thriller": 214, "guerre": 64, "war & politics": 64, "western": 30, "téléfilm": 178, "kids": 110,
  "reality": 300, "soap": 330, "talk": 170, "news": 192,
};
function _genreHue(name) {
  const k = String(name || "").toLowerCase();
  if (k in _GENRE_HUES) return _GENRE_HUES[k];
  let h = 0; for (const ch of k) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  return h % 360;
}
/* Tuiles « Parcourir par genre » : un genre = une image (titre bien noté du genre,
   tirage stable du jour) + nom + nombre de titres. `go(nom)` ouvre le genre. */
function _genreTiles(list, go, max = 16) {
  const byG = {};
  (list || []).forEach(x => {
    if (!x || x.missing) return;
    (x.genres || []).forEach(g => { const n = (g && g.name) || g; if (n) (byG[n] = byG[n] || []).push(x); });
  });
  const used = new Set();
  return Object.entries(byG).filter(([, a]) => a.length >= 4)
    .sort((a, b) => b[1].length - a[1].length).slice(0, max)
    .map(([name, arr], i) => {
      const pool = arr.filter(x => x.backdrop_path && !used.has(x.backdrop_path))
        .sort((a, b) => (b.vote_average || 0) - (a.vote_average || 0)).slice(0, 8);
      const rep = pool.length ? _dailyShuffle(pool, 11 + i)[0] : arr[0];
      if (rep && rep.backdrop_path) used.add(rep.backdrop_path);
      return { name, count: arr.length, backdrop_path: rep && rep.backdrop_path, poster_path: rep && rep.poster_path, go };
    });
}
/* Carte de rangée v3 (affiche 2:3, paysage 16:9, Top 10, saga, demande). L'état se lit
   SANS survol (§6.2) : 1 badge au repos (A), disque VU (C), barre « en cours » (D) ;
   4K (B) au survol / focus seulement. Les data-* (fp, showKey, type) restent ceux
   qu'utilisent le menu contextuel et la mise à jour d'état (_applyCardState). */
function makeRowCard(item, type, top10 = false, opts = {}) {
  opts = opts || {};
  const card = document.createElement("div");
  const immersive = !!opts.immersive && !top10 && !document.documentElement.classList.contains("tv") && (type === "movie" || type === "show");
  const box = !immersive && !!opts.box && (type === "movie" || type === "show");
  opts = { ...opts, box };
  const landscape = box || type === "episode" || type === "inprogress" || type === "saga" || type === "genre";
  card.className = "cv-card" + (landscape ? " cv-card--landscape" : "") + (box ? " cv-card--boxart" : "") + (top10 && !landscape ? " cv-card--top10" : "")
    + (type === "saga" || type === "genre" ? " cv-card--saga" : "") + (type === "genre" ? " cv-card--genre" : "") + (immersive ? " cv-card--immersive" : "");
  if(type==="episode"&&opts.episodePanorama)card.classList.add("cv-card--episode-panorama");
  card.dataset.type = type;
  card._cvItem = item;
  const c = _cardData(item, type, { ...opts, inTop10: !!top10 });
  if(top10 && !document.documentElement.classList.contains("tv")){
    card.classList.add("cv-card--rank-glass");
    card.dataset.rank=String(opts.rank);
    c.aria=tr("Numéro {n} du Top 10, {title}", { n: opts.rank, title: c.aria || c.title });
  }
  if (c.fp) card.dataset.fp = c.fp;
  if (c.showKey) card.dataset.showKey = c.showKey;
  if (type === "inprogress") card.dataset.pos = item.position || 0;
  if (c.unavailable) card.classList.add("is-unavailable");
  _fillCard(card, item, type, top10, opts, c);
  return card;
}

/* Données d'affichage d'une carte selon son type (images candidates, titre, méta,
   badges, état « vu » / « en cours », libellé parlé). */
function _cardData(item, type, opts) {
  const c = { imgs: [], srcset: "", title: "", metaL: "", metaR: "", fp: null, showKey: null,
              badgeA: "", badgeB: "", watched: false, pct: 0, aria: "", unavailable: false, quick: false };
  const img = (p, s) => p ? API.imageUrl(p, s) : null;
  if (type === "movie") {
    const lm = _movieByFp(item.file_path);
    c.fp = item.file_path || null;
    c.title = item.title || (lm && (lm.title || lm.title_guess)) || item.title_guess || "";
    const mb = item.backdrop_path || (lm && lm.backdrop_path) || "";
    c.imgs = opts.box
      ? [img(mb, "w780"), img(item.poster_path || (lm && lm.poster_path), "w342")].filter(Boolean)
      : [img(item.poster_path || (lm && lm.poster_path), "w342"), img(item.backdrop_path, "w780")].filter(Boolean);
    if (opts.box) { if (mb) c.srcset = `${img(mb, "w780")} 1x, ${img(mb, "w1280")} 2x`; }
    else if (item.poster_path) c.srcset = `${img(item.poster_path, "w342")} 1x, ${img(item.poster_path, "w500")} 2x`;
    const mt = item.tmdb_id || (lm && lm.tmdb_id);
    if (mt) c.logoKey = "movie:" + mt;
    c.logoPath = item.logo_path || (lm && lm.logo_path) || "";
    const year = item.year || (lm && lm.year) || "";
    const rt = item.runtime || (lm && lm.runtime);
    c.metaL = [year, rt ? _fmtDurFr(rt) : tr("Film")].filter(Boolean).join(" · ");
    const va = +(item.vote_average || (lm && lm.vote_average) || 0);
    if (va > 0) c.rating = "★ " + _fmtNote(va);
    c.watched = _isMovieWatched(lm || item);
    c.pct = c.watched ? 0 : _progressPctFor(c.fp);
    const p = c.pct ? _getProgress(c.fp) : null;
    if (p) c.metaR = _fmtRemain((p.duration || 0) - (p.position || 0));
    c.unavailable = !!((lm && lm.missing) || item.missing);
    const rank = _homeTopRank.get(c.fp);
    if (c.unavailable) c.badgeA = _badgeHtml("a", "unavailable", "Indisponible", _SVG_CLOUD_OFF);
    else if (opts.isNew && opts.isNew(item)) c.badgeA = _badgeHtml("a", "new", "Nouveau");
    else if (rank && !opts.inTop10) c.badgeA = _badgeHtml("a", "top", `Top ${rank}`);
    if (((lm && lm.quality) || item.quality) === "4K") c.badgeB = _badgeHtml("b", "tech", "4K");
    c.quick = !!c.fp && !c.unavailable;
    c.aria = [c.title, year, tr("film"), c.pct ? (c.metaR ? tr("en cours, {left}", { left: c.metaR }) : tr("en cours")) : "", c.watched ? tr("vu") : "",
              c.unavailable ? tr("indisponible") : ""].filter(Boolean).join(", ");
  } else if (type === "show") {
    const cat = (App.series || []).find(s => s.show_key === item.show_key);
    c.showKey = item.show_key || null;
    c.title = item.name || (cat && cat.name) || "";
    const sb = item.backdrop_path || (cat && cat.backdrop_path) || "";
    c.imgs = opts.box
      ? [img(sb, "w780"), img(item.poster_path || (cat && cat.poster_path), "w342")].filter(Boolean)
      : [img(item.poster_path || (cat && cat.poster_path), "w342"), img(item.backdrop_path, "w780")].filter(Boolean);
    if (opts.box) { if (sb) c.srcset = `${img(sb, "w780")} 1x, ${img(sb, "w1280")} 2x`; }
    else if (item.poster_path) c.srcset = `${img(item.poster_path, "w342")} 1x, ${img(item.poster_path, "w500")} 2x`;
    const st = item.tmdb_id || (cat && cat.tmdb_id);
    if (st) c.logoKey = "tv:" + st;
    c.logoPath = item.logo_path || (cat && cat.logo_path) || "";
    const n = item.number_of_seasons || (cat && cat.number_of_seasons);
    const year = (item.first_air_date || (cat && cat.first_air_date) || "").slice(0, 4);
    c.metaL = [year, n ? trn(n, "{n} saison", "{n} saisons") : tr("Série")].filter(Boolean).join(" · ");
    const sva = +(item.vote_average || (cat && cat.vote_average) || 0);
    if (sva > 0) c.rating = "★ " + _fmtNote(sva);
    c.watched = !!(cat ? cat.watched : item.watched);
    const rank = _homeTopRank.get("show:" + c.showKey);
    if (opts.isNew && opts.isNew(item)) c.badgeA = _badgeHtml("a", "new", "Nouveau");
    else if (rank && !opts.inTop10) c.badgeA = _badgeHtml("a", "top", `Top ${rank}`);
    c.quick = !!c.showKey;
    c.aria = [c.title, year, tr("série"), c.watched ? tr("vue") : ""].filter(Boolean).join(", ");
  } else if (type === "episode" || type === "inprogress") {
    const isEp = type === "episode" || item.type === "episode";
    const ser = item.show_key ? (App.series || []).find(s => s.show_key === item.show_key) : null;
    c.fp = item.file_path || null;
    c.showKey = item.show_key || null;
    c.imgs = (item.type === "youtube" ? [API.youtubeThumbUrl(item.file_path)]
      : (isEp ? [item.still_path, item.backdrop_path, ser && ser.backdrop_path, item.poster_path, ser && ser.poster_path]
              : [item.backdrop_path, item.poster_path]).filter(Boolean).map(p => img(p, "w780")));
    c.imgs = [...new Set(c.imgs.filter(Boolean))];
    c.title = (type === "episode" ? item.show_name : item.title) || item.title || "";
    const s = item.season_number, e = item.episode_number;
    const code = isEp && s != null ? tr("S{s} · É{e}", { s: s || 1, e: e || 1 }) : "";
    const epTitle = item.episode_title || "";
    c.metaL = isEp ? [code, epTitle].filter(Boolean).join(" · ")
            : (item.type === "youtube" ? "YouTube" : [item.year, tr("Film")].filter(Boolean).join(" · "));
    if (type === "episode") c.badgeA = _badgeHtml("a", "new-ep", "Nouvel ép.");
    else if (item.next_episode) c.badgeA = _badgeHtml("a", "new-ep", "Épisode suivant");
    else {
      c.pct = Math.round(item.pct || 0);
      c.metaR = _fmtRemain((item.duration || 0) - (item.position || 0));
    }
    if(type==="episode"&&opts.episodePanorama){
      c.title=item.show_name||ser?.name||item.title||"";
      c.badgeA="";c.episodeCode=code;c.episodeTitle=epTitle;
      const runtime=+item.runtime||(+item.duration>0?Math.round(item.duration/60):0);
      c.episodeMeta=[epTitle,runtime>0?_fmtDurFr(runtime):""].filter(Boolean).join(" · ");
      const tmdb=ser?.tmdb_id||item.tmdb_id;
      if(tmdb)c.logoKey="tv:"+tmdb;
      c.logoPath=item.logo_path||ser?.logo_path||"";
    }
    c.aria = [c.title, c.metaL, item.next_episode ? tr("épisode suivant") : "", c.metaR].filter(Boolean).join(", ");
  } else if (type === "saga") {
    c.title = item.name || "";
    c.imgs = [img(item.backdrop_path, "w780"), img(item.poster_path, "w500")].filter(Boolean);
    const k = item.counts || {};
    c.metaL = k.total ? `${k.in_library || 0}/${k.total}` : "";
    c.aria = [c.title, "saga", k.total ? tr("{n} titres sur {total} dans ta bibliothèque", { n: k.in_library || 0, total: k.total }) : ""].filter(Boolean).join(", ");
  } else if (type === "genre") {
    c.title = _cvGenreName(item.name || "");
    c.imgs = [img(item.backdrop_path, "w780"), img(item.poster_path, "w500")].filter(Boolean);
    c.metaL = item.count ? trn(item.count, "{n} titre", "{n} titres") : "";
    c.aria = [c.title, "genre", c.metaL].filter(Boolean).join(", ");
  } else if (type === "request") {
    c.title = item.title || item.name || "";
    c.imgs = [img(item.poster_path, "w342")].filter(Boolean);
    c.metaL = [item.year, tr(item.media_type === "tv" ? "Série" : "Film")].filter(Boolean).join(" · ");
    c.badgeA = `<span class="cv-card__badge-a cv-badge cv-badge--request">${_SVG_REQ}${CvHouseholdRequests.label(item.tmdb_id, item.media_type)}</span>`;
    c.aria = [c.title, item.year, tr(CvHouseholdRequests.status(item.tmdb_id, item.media_type) ? "déjà demandé" : "absent de ta bibliothèque, demander")].filter(Boolean).join(", ");
  }
  return c;
}

/* Balisage + comportements d'une carte v3 */
function _fillCard(card, item, type, top10, opts, c) {
  const landscape = card.classList.contains("cv-card--landscape");
  const immersive = card.classList.contains("cv-card--immersive");
  const episodePanorama = card.classList.contains("cv-card--episode-panorama");
  const rankGlass = card.classList.contains("cv-card--rank-glass");
  card.classList.toggle("has-immersive-controls",immersive && c.quick);
  const src = c.imgs[0] || null;
  const fallbacks = c.imgs.slice(1);
  const k = item.counts || {};
  const artInner = (src
      ? `<img class="cv-card__img" src="${src}"${c.srcset ? ` srcset="${c.srcset}"` : ""} alt="" loading="lazy" decoding="async">`
      : _cardFallbackHtml(c.title))
    + c.badgeA + c.badgeB
    + (c.watched ? _WATCHED_DISC : "")
    + (c.pct > 0 ? `<span class="cv-card__progress cv-progress cv-progress--on-image" style="--p:${(Math.min(100, c.pct) / 100).toFixed(3)}"><i></i></span>` : "")
    + (type === "inprogress" || type === "episode" ? `<span class="cv-card__playdisc" aria-hidden="true">${_SVG_PLAY}</span>` : "")
    + (type === "saga" ? `<span class="cv-card__overlay"><span class="cv-card__overlay-title">${esc(c.title)}</span>${
        k.total ? `<span class="cv-badge cv-badge--tech">${k.in_library || 0}/${k.total}</span>` : ""}</span>${
        k.watched > 0 && k.in_library > 0 ? `<span class="cv-card__progress cv-progress cv-progress--on-image" title="${trn(k.watched, "{n} vu sur {total}", "{n} vus sur {total}", { total: k.in_library })}" style="--p:${Math.min(1, k.watched / k.in_library).toFixed(3)}"><i></i></span>` : ""}` : "")
    + (type === "genre" ? `<span class="cv-card__overlay"><span class="cv-card__overlay-title">${esc(c.title)}</span>${
        c.metaL ? `<span class="cv-card__overlay-sub">${esc(c.metaL)}</span>` : ""}</span>` : "")
    + (card.classList.contains("cv-card--boxart")
        ? `<span class="cv-card__boxtitle"><img class="cv-card__boxlogo" alt="" decoding="async"><span class="cv-card__boxtitle-t">${esc(c.title)}</span></span>` : "");
  const numeral = top10 && !landscape && opts.rank
    ? _cvRankNumeral(opts.rank, rankGlass) : "";
  const fid = "card-" + (c.fp || (c.showKey ? "show:" + c.showKey : "") || (item.id ? "saga:" + item.id : "") || ("tmdb:" + (item.tmdb_id || c.title)));
  let actions = "";
  if (immersive && c.quick) {
    const fav = _isFavorite(type === "show" ? { ...item, media_type: "tv" } : item);
    const label = c.pct ? "Reprendre" : c.watched ? "Revoir" : "Regarder";
    actions = `<div class="cv-card__actions">
      <button type="button" class="cv-card__qbtn cv-card__qbtn--play cv-card__immersive-play" data-act="play" aria-label="${esc(tr(label) + ' ' + c.title)}">${_SVG_PLAY}<span>${label}</span></button>
      <div class="cv-card__qbtns">
        <button type="button" class="cv-card__qbtn" data-act="list" aria-pressed="${fav}" aria-label="${tr("Ma liste : {title}", { title: esc(c.title) })}" title="Ma liste">${_SVG_PLUS}<span class="cv-ic-on">${_SVG_CHECK}</span></button>
        <button type="button" class="cv-card__qbtn" data-act="info" aria-label="${tr("Informations sur {title}", { title: esc(c.title) })}" title="Plus d’infos"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 11v6M12 7v1"/></svg></button>
      </div></div>`;
  } else if (type === "inprogress" && item.type !== "youtube") {
    actions = `<div class="cv-card__actions">
        <button type="button" class="cv-card__qbtn" data-act="remove" tabindex="-1" aria-label="Retirer de « Reprendre »" title="Retirer de « Reprendre »">${_SVG_CLOSE}</button>
        <button type="button" class="cv-card__qbtn" data-act="menu" tabindex="-1" aria-haspopup="menu" aria-label="Plus d'actions" title="Plus d'actions">${_SVG_MORE}</button>
      </div>`;
  } else if (!rankGlass && c.quick && (type === "movie" || type === "show")) {
    const fav = _isFavorite(type === "show" ? { ...item, media_type: "tv" } : item);
    actions = `<div class="cv-card__actions">
        <div class="cv-card__qtitle">${esc(c.title)}</div>
        <div class="cv-card__qbtns">
          <button type="button" class="cv-card__qbtn cv-card__qbtn--play" data-act="play" tabindex="-1" aria-label="Lecture" title="Lecture">${_SVG_PLAY}</button>
          <button type="button" class="cv-card__qbtn" data-act="list" tabindex="-1" aria-pressed="${fav}" aria-label="Ma liste" title="Ma liste">${_SVG_PLUS}<span class="cv-ic-on">${_SVG_CHECK}</span></button>
          ${type === "movie" ? `<button type="button" class="cv-card__qbtn cv-card__qbtn--watched" data-act="watched" tabindex="-1" aria-pressed="${c.watched}" aria-label="Vu" title="Vu">${_SVG_CHECK}</button>` : ""}
        </div>
      </div>`;
  }
  if(episodePanorama)card.innerHTML=`<a class="cv-card__link" href="#" tabindex="-1" data-focus-id="${esc(fid)}" aria-label="${esc(c.aria || c.title)}">
    <div class="cv-card__art${src?" is-loading":""}">${artInner}
      <span class="cv-panorama__pills">${c.episodeCode?`<span>${esc(c.episodeCode)}</span>`:""}<span class="cv-panorama__new">Nouvel épisode</span></span>
      <span class="cv-panorama__caption"><span class="cv-panorama__brand"><img class="cv-card__title-logo cv-pv__logo" alt="" loading="lazy" decoding="async"><span class="cv-card__title cv-pv__title">${esc(c.title)}</span></span>
      ${c.episodeMeta?`<span class="cv-panorama__meta">${esc(c.episodeMeta)}</span>`:""}</span>
    </div></a>`;
  else card.innerHTML = `${numeral}<a class="cv-card__link" href="#" tabindex="-1" data-focus-id="${esc(fid)}" aria-label="${esc(c.aria || c.title)}">
      <div class="cv-card__art${src ? " is-loading" : ""}">${artInner}</div>
      ${immersive ? '<div class="cv-card__caption"><div class="cv-card__title-brand"><img class="cv-card__title-logo cv-pv__logo" alt="" loading="lazy" decoding="async">' : ''}<div class="cv-card__title${immersive ? ' cv-pv__title' : ''}">${esc(c.title)}</div>${immersive ? '</div>' : ''}
      <div class="cv-card__meta"><span>${esc(c.metaL)}</span>${c.metaR ? `<span class="cv-remaining">${esc(c.metaR)}</span>`
        : (c.rating ? `<span class="cv-card__rating">${esc(c.rating)}</span>` : "")}</div>${immersive ? '</div>' : ''}
    </a>${actions}`;

  if (type === "genre") card.style.setProperty("--g-h", String(_genreHue(item.name || c.title)));
  if ((immersive || episodePanorama || card.classList.contains("cv-card--boxart")) && c.logoKey) _cvLogoFor(card, c.logoKey, c.logoPath);
  else if((immersive || episodePanorama) && c.logoPath) _cvLogoApply(card,c.logoPath);

  // Image : reflet tant qu'elle n'est pas décodée ; échec → 1 nouvelle tentative
  // (1,5 s, anti-cache), puis les images de repli, puis le repli titré (HOME-10).
  const imgEl = card.querySelector(".cv-card__img");
  if (imgEl) {
    const art = card.querySelector(".cv-card__art");
    _cvShimmerWatch(art);
    const done = () => { imgEl.classList.add("is-loaded"); art.classList.remove("is-loading"); _cvShimmerIO?.unobserve(art); };
    imgEl.addEventListener("load", done);
    let retried = false;
    const queue = [...fallbacks];
    imgEl.addEventListener("error", () => {
      imgEl.removeAttribute("srcset");
      if (!retried && imgEl.src && !imgEl.src.startsWith("data:")) {
        retried = true;
        const again = imgEl.src + (imgEl.src.includes("?") ? "&" : "?") + "r=1";
        setTimeout(() => { imgEl.src = again; }, 1500);
        return;
      }
      const next = queue.shift();
      if (next) { imgEl.src = next; return; }
      art.classList.remove("is-loading");
      _cvShimmerIO?.unobserve(art);
      imgEl.insertAdjacentHTML("afterend", _cardFallbackHtml(c.title));
      imgEl.remove();
    });
    if (imgEl.complete && imgEl.naturalWidth > 0) done();
  }
  _bindCard(card, item, type, c);
}

/* Fluidité : le reflet de chargement repeint la carte à chaque image. Les affiches
   « lazy » hors de l'écran (bout des rangées) ne se chargent pas : leur reflet
   tournait pour rien (~180 sur l'accueil). Il ne joue donc que près de l'écran. */
const _cvShimmerIO = "IntersectionObserver" in window
  ? new IntersectionObserver(entries => {
      for (const e of entries) e.target.classList.toggle("is-near", e.isIntersecting);
    }, { rootMargin: "120px" })
  : null;
function _cvShimmerWatch(art) {
  if (!_cvShimmerIO || !art?.classList.contains("is-loading")) return;
  art.dataset.cvShimmer = "1";
  _cvShimmerIO.observe(art);
}

function _bindCard(card, item, type, c) {
  const link = card.querySelector(".cv-card__link");
  if (link) link.addEventListener("focus", () => _rovingSet(link));
  card.addEventListener("click", e => {
    if (e.target.closest(".cv-card__actions")) return;
    e.preventDefault();
    _openCard(item, type, c);
  });
  const acts = card.querySelector(".cv-card__actions");
  if (acts) acts.addEventListener("click", e => {
    const b = e.target.closest("[data-act]");
    if (!b) return;
    e.preventDefault();
    e.stopPropagation();
    _cardAction(b.dataset.act, b, card, item, type, c);
  });
}

/* Ouverture d'une carte : fiche (film, série), lecture (épisode, reprise), univers
   (fourni par le lot catalogue : window.openUniverse), fiche TMDB (à demander). */
function _openCard(item, type, c) {
  if (type === "movie") { if (c.fp) openMovieDetail(c.fp); else if (item.tmdb_id) openRqDetail(item.tmdb_id, "movie"); }
  else if (type === "show") openSeriesDetail(c.showKey);
  else if (type === "inprogress") _playInProgressItem(item);
  else if (type === "saga") { if (typeof window.openUniverse === "function") window.openUniverse(item.id); }
  else if (type === "genre") { if (typeof item.go === "function") item.go(item.name); }
  else if (type === "request") openRqDetail(item.tmdb_id, item.media_type === "tv" ? "tv" : "movie");
  else if (type === "episode") {
    const fp = c.fp;
    if (!fp) { toast("Fichier introuvable", "error"); return; }
    const title = `${item.show_name || ""} — ${item.episode_title || ""}`;
    const current = _beginOpening(title, fp);
    const detailsPending = item.show_key ? API.seriesDetail(item.show_key).catch(() => null) : Promise.resolve(null);
    Promise.all([
      _withTimeout(API.seriesProgress(fp), 900),
      _withTimeout(detailsPending, 900),
    ]).then(([prog, series]) => {
      if (!current()) return;
      const ctx = _buildEpCtx(series || { name: item.show_name, show_key: item.show_key, detailsPending,
        episodes: [{ ...item, file_path: fp, title: item.episode_title || item.title }] }, fp);
      Player.open(fp, title, _resumeStart(prog), ctx);
    });
  }
}

/* Actions rapides (survol desktop) et ⋯ / ✕ des cartes « Reprendre ». */
async function _cardAction(act, btn, card, item, type, c) {
  if (act === "info") {
    _openCard(item,type,c);
  } else if (act === "play") {
    if (type === "show") _playShowSmart(c.showKey);
    else playMovie(_movieByFp(c.fp) || item);
  } else if (act === "list") {
    await _toggleFavoriteItem(type === "show" ? Object.assign(item, { media_type: "tv" }) : item, btn);
  } else if (act === "watched") {
    const lm = _movieByFp(c.fp);
    const was = _isMovieWatched(lm || item);
    btn.setAttribute("aria-pressed", String(!was));
    try { await _setMovieWatched(c.fp, !was); }
    catch (_) { btn.setAttribute("aria-pressed", String(was)); toast("Impossible de modifier l'état « vu »", "error"); return; }
    if (!lm) item.watch_status = was ? "unwatched" : "watched";
    toast(was ? "Marqué non vu" : "Marqué comme vu", "success",
          { action: "Annuler", onAction: () => _cardAction("watched", btn, card, item, type, c) });
  } else if (act === "remove") {
    _hideFromResume(c.fp, item.show_key || "", card);
  } else if (act === "menu") {
    const r = btn.getBoundingClientRect();
    const items = _resumeCtxItems(c.fp, card);
    items.splice(1, 0, { ic: "↺", label: "Recommencer", act: () => _playInProgressItem(item, true) });
    _showAppCtx(Math.max(8, r.right - 220), r.bottom + 6, items, btn);
  }
}


/* ══════════════════════════════ HOVER CARD ════════════════════ */

/* Build episode context for Player.open() from a series detail object */
function _buildEpCtx(seriesData, currentFilePath) {
  const allEps = (seriesData.episodes || [])
    .filter(ep => ep.file_path)
    .sort((a, b) => {
      if (a.season_number !== b.season_number) return a.season_number - b.season_number;
      return a.episode_number - b.episode_number;
    });
  const idx = allEps.findIndex(ep => ep.file_path === currentFilePath);
  return {
    seriesName: seriesData.name || seriesData.show_name || "",
    showKey: seriesData.show_key || "",
    backdrop_path: seriesData.backdrop_path || "",
    poster_path: seriesData.poster_path || "",
    episodes: allEps,
    currentIndex: idx >= 0 ? idx : 0,
    detailsPending: seriesData.detailsPending || null,
  };
}
/* (Carte de survol #hover-card et son aperçu YouTube hc-iframe supprimés : plus aucun
   appelant depuis la refonte des cartes v3 — le survol des cartes vit en CSS.) */

/* ══════════════════════════════ MOVIES ════════════════════════ */
const _catalogLoadSeq = { movies: 0, series: 0 };

function _catalogLoadFailed(key, error, retry) {
  const notice = $(key + "-load-error");
  if (!notice) return;
  notice.hidden = false;
  if (!App[key].length) $(key + "-empty")?.classList.add("hidden");
  cvsStateInto(notice, { kind: "error", title: tr(key === "movies" ? "Impossible de charger les films" : "Impossible de charger les séries"),
    text: App[key].length ? "La dernière liste chargée reste disponible." : "Vérifie la connexion au serveur.",
    action: "Réessayer", admin: String(error?.message || "") }, () => {
      const button = notice.querySelector("button");
      if (button) button.disabled = true;
      retry();
    });
}

function _clearCatalogLoadError(key) {
  const notice = $(key + "-load-error");
  if (!notice || notice.hidden) return false;
  notice.hidden = true;
  notice.replaceChildren();
  return true;
}

// Build the visible catalogue first. Inactive catalogues warm up between input
// events. A visit claims pending work immediately, with the current filters.
const _pendingCatalogPaint = new Map();
function _scheduleCatalogPaint(key, items, paint) {
  const userId = Auth.user?.id;
  const run = () => {
    if (_pendingCatalogPaint.get(key) !== run) return false;
    _pendingCatalogPaint.delete(key);
    if (App[key] !== items || Auth.user?.id !== userId) return false;
    paint();
    return true;
  };
  _pendingCatalogPaint.set(key, run);
  const warm = () => {
    // Both catalogues share the filter controls. A filter in the active view
    // must not decide the contents of an offscreen view.
    const f = App.filter;
    if (!f.search && !f.source && !f.genre && !f.showAll && !f.trending && !_catAdvCount(key === "movies" ? "movie" : "show")) run();
  };
  if (App.view === key) run();
  else if (window.requestIdleCallback) window.requestIdleCallback(warm);
  else setTimeout(warm, 32);
}

function loadMovies(options = {}) {
  const seq = ++_catalogLoadSeq.movies;
  const user = Auth.user?.id;
  const current = () => seq === _catalogLoadSeq.movies && user === Auth.user?.id;
  const p = (async () => {
    try {
      const fresh = await API.movies();
      if (!current()) return;
      if (!Array.isArray(fresh)) throw new Error(tr("Réponse de catalogue invalide"));
      const recovered = _clearCatalogLoadError("movies");
      for (const movie of fresh) {
        if (movie?.overview) movie.overview = _cleanOverview(movie.overview);
      }
      if (options.background && !recovered && JSON.stringify(fresh) === JSON.stringify(App.movies)) return true;
      App.movies = fresh;
      _invalidateMovieIdx();
      window.CvWeeklyTop10.refreshLibrary();
      _scheduleCatalogPaint("movies", fresh, () => {
        buildMoviesFilterBar();
        renderMovies();
        buildSidebarFilters();
      });
      _updateCountBadge();
      loadAllProgress();
    } catch (e) {
      if (!current()) return;
      if (!options.background || !App.movies.length) _catalogLoadFailed("movies", e, loadMovies);
      if (options.background) throw e;
    }
  })();
  App.moviesReady = p;
  return p;
}

/* ── Progression & « vu » sur les cartes (CAT-04 / vu-14) ───────────────────── */
function _setProgress(fp, p) {
  if (!fp || !p) return;
  const pos = +p.position || 0, dur = +p.duration || 0;
  App.progress.set(String(fp).toLowerCase(), {
    position: pos, duration: dur,
    pct: dur > 0 ? Math.min(100, pos / dur * 100) : 0,
    finished: _isFinished(p),
  });
}
function _getProgress(fp) { return fp ? App.progress.get(String(fp).toLowerCase()) || null : null; }
// % à afficher sur une carte : seulement un titre ENTAMÉ et pas terminé (sinon 0 = pas de barre).
function _progressPctFor(fp) {
  const p = _getProgress(fp);
  if (!p || p.finished || p.pct < 2) return 0;
  return Math.round(p.pct);
}
function _isMovieWatched(m) { return !!m && m.watch_status === "watched"; }

/* Remet à jour, SANS re-rendu, toutes les cartes affichées d'un film (grilles,
   rangées, Ma liste) : barre de progression + badge « vu ». */
function _applyCardState(fp) {
  if (!fp) return;
  const m = _movieByFp(fp);
  const pct = _progressPctFor(fp);
  const watched = _isMovieWatched(m);
  let sel;
  try { sel = `[data-fp="${CSS.escape(fp)}"]`; } catch (_) { return; }
  document.querySelectorAll(`.card${sel}, .row-card${sel}, .cv-card${sel}`).forEach(card => {
    if (card.dataset.type === "inprogress") return;       // géré par la rangée « Reprendre »
    if (card.classList.contains("cv-card")) { _cvCardState(card, pct, watched); return; }   // cartes v3
    const isRow = card.classList.contains("row-card");
    const barCls = isRow ? "row-card-progress" : "card-progress";
    let bar = card.querySelector("." + barCls);
    if (pct > 0) {
      if (!bar) {
        bar = document.createElement("div"); bar.className = barCls;
        bar.innerHTML = `<div class="${barCls}-fill"></div>`;
        card.appendChild(bar);
      }
      bar.firstElementChild.style.width = pct + "%";
    } else if (bar) bar.remove();
    const wCls = isRow ? "row-card-watched" : "card-watched";
    let badge = card.querySelector("." + wCls);
    if (watched && !badge) {
      badge = document.createElement("div"); badge.className = wCls;
      badge.title = "Vu"; badge.setAttribute("aria-label", "Vu"); badge.textContent = "✓";
      card.appendChild(badge);
    } else if (!watched && badge) badge.remove();
  });
  // Mur de bulles (Bibliothèque) : même mise à jour sur place.
  if (window.BubbleWall && typeof BubbleWall.refresh === "function") BubbleWall.refresh((m && m.file_path) || fp);
}
/* État « vu » / « en cours » d'une carte v3 mis à jour SUR PLACE (disque C, barre D). */
function _cvCardState(card, pct, watched) {
  const art = card.querySelector(".cv-card__art");
  if (!art) return;
  let bar = art.querySelector(".cv-card__progress");
  if (pct > 0 && !watched) {
    if (!bar) {
      bar = document.createElement("span");
      bar.className = "cv-card__progress cv-progress cv-progress--on-image";
      bar.innerHTML = "<i></i>";
      art.appendChild(bar);
    }
    bar.style.setProperty("--p", (Math.min(100, pct) / 100).toFixed(3));
  } else if (bar) bar.remove();
  const disc = art.querySelector(".cv-card__watched");
  if (watched && !disc) art.insertAdjacentHTML("beforeend", _WATCHED_DISC);
  else if (!watched && disc) disc.remove();
  const wb = card.querySelector('[data-act="watched"]');
  if (wb) wb.setAttribute("aria-pressed", watched ? "true" : "false");
}

/* Progression du compte pour TOUS les films, en une passe. Envoyé par paquets de 500
   (plafond d'un ancien serveur) : les films au-delà du 500e ont enfin leur barre. */
async function loadAllProgress() {
  try {
    const paths = App.movies.map(m => m.file_path).filter(Boolean);
    const results = {};
    for (let i = 0; i < paths.length; i += 500) {
      const r = await API.post("/api/movies/progress-batch", { paths: paths.slice(i, i + 500) }).catch(() => null);
      if (r && typeof r === "object") Object.assign(results, r);
    }
    Object.entries(results).forEach(([fp, p]) => _setProgress(fp, p));
    Object.keys(results).forEach(fp => _applyCardState(fp));
  } catch (_) {}
}

/* advFiltersActive, filteredMovies, renderMovies, _dailyShuffle, buildBillboard,
   _placeBillboard : js/catalog.js (lot W3). */

/* ── Accueil du catalogue FILMS : billboard + rangées variées ──────────────────
   Rythme « grand service » : affiches, Top 10 à gros chiffres, puis une rangée
   paysage (sagas, genres) toutes les 3-4 rangées pour casser la monotonie.
   Chaque titre n'apparaît qu'UNE fois sur la page (dédoublonnage `take`). */
function buildMoviesRows(wrap) {
  wrap.innerHTML = "";
  const all = App.movies.filter(m => m.poster_path && !m.missing);
  if (!all.length) { wrap.appendChild(window.CvWeeklyTop10.createRow("movie")); return; }
  _placeBillboard("movies", all, "movie", true);

  const seen = new Set();
  const key = m => m.tmdb_id ? "t" + m.tmdb_id : "f" + m.file_path;
  // n premiers titres PAS encore montrés sur la page (seuls ceux-là sont marqués « vus »)
  const take = (arr, n = 20) => {
    const out = [];
    for (const m of arr) { if (out.length >= n) break; const k = key(m); if (!seen.has(k)) { seen.add(k); out.push(m); } }
    return out;
  };
  const byRating = (a, b) => (b.vote_average || 0) - (a.vote_average || 0);
  const unwatched = m => m.watch_status !== "watched";
  const nowY = new Date().getFullYear();
  const goGenre = g => {
    App.filter.genre = g; App.filter.showAll = false;
    renderMovies();
    const v = $("view-movies"); if (v) v.scrollTop = 0;
  };
  const seeAllGenre = g => () => goGenre(g);

  // « Récemment ajoutés » D'ABORD : c'est la 1re rangée, elle montre les VRAIES
  // dernières arrivées (avant, le Top 10 servi en premier « volait » une nouveauté
  // bien notée, absente alors de la rangée).
  const recent   = take([...all].sort((a, b) => _addedMs(b) - _addedMs(a)));
  // Les tendances conservent leur rang, même sans fichier dans la bibliothèque.
  window.CvWeeklyTop10.items("movie").forEach(m => seen.add(key(m)));
  const discover = take(_dailyShuffle(all.filter(m => unwatched(m) && (m.vote_average || 0) >= 6.8), 3));
  const fresh    = take([...all].filter(m => (m.year || 0) >= nowY - 2).sort((a, b) => (b.year || 0) - (a.year || 0) || byRating(a, b)));
  const in4k     = take(_dailyShuffle(all.filter(m => m.quality === "4K" || (+m.height || 0) >= 1600), 9));
  const short    = take(_dailyShuffle(all.filter(m => unwatched(m) && m.runtime >= 60 && m.runtime <= 95 && (m.vote_average || 0) >= 6.2), 13));
  const classics = take(_dailyShuffle(all.filter(m => m.year && m.year < 1985 && (m.vote_average || 0) >= 7), 21));
  const rewatch  = take(_dailyShuffle(all.filter(m => !unwatched(m) && (m.vote_average || 0) >= 7.2), 29));
  // Décennies : 2 par jour parmi celles qui ont de quoi remplir une rangée
  const decades = [[1980, "Les années 80"], [1990, "Les années 90"], [2000, "Les années 2000"], [2010, "Les années 2010"]]
    .filter(([d]) => all.filter(m => m.year >= d && m.year < d + 10).length >= 10);
  const decadeRows = _dailyShuffle(decades, 5).slice(0, 2).map(([d, label]) =>
    ({ title: label, items: take(_dailyShuffle(all.filter(m => m.year >= d && m.year < d + 10 && (m.vote_average || 0) >= 6), d)) }));

  const genreMap = {};
  all.forEach(m => (m.genres || []).forEach(g => { const gn = g.name || g; if (gn) (genreMap[gn] = genreMap[gn] || []).push(m); }));
  const genreRows = _dailyShuffle(Object.entries(genreMap).filter(([, a]) => a.length >= 8), 17).slice(0, 7)
    .map(([g, items]) => ({ title: g, items: take(_dailyShuffle(items.filter(m => (m.vote_average || 0) >= 5.5), g.length)), seeAll: seeAllGenre(g), total: items.length }));

  const P = [];
  const add = (r, min = 5) => { if (r && r.items && r.items.length >= min) P.push(r); };
  add({ title: "Récemment ajoutés", items: recent, seeAll: () => _seeAllMovies(), total: all.length, opts: { isNew: _isRecent } }, 3);
  P.push({ weeklyTop: "movie" });
  const spotSeen = new Set();
  const sp1 = _cvPickSpot(all, false, 23, spotSeen), sp2 = _cvPickSpot(all, false, 41, spotSeen);
  if (sp1) P.push({ spot: sp1, kicker: "À voir ce soir" });
  P.push({ slot: "sagas" });
  add({ title: "À découvrir ce soir", items: discover });
  add({ title: "Parcourir par genre", items: _genreTiles(all, goGenre), type: "genre" }, 4);
  add({ title: "Sorties récentes", items: fresh });
  add(decadeRows[0]);
  genreRows.slice(0, 2).forEach(r => add(r, 4));
  if (sp2) P.push({ spot: sp2, kicker: "Pépite de ta vidéothèque" });
  add({ title: "En 4K", items: in4k }, 6);
  add({ title: "Moins de 1 h 30", items: short }, 6);
  genreRows.slice(2, 4).forEach(r => add(r, 4));
  add(decadeRows[1]);
  add({ title: "Les grands classiques", items: classics }, 6);
  genreRows.slice(4).forEach(r => add(r, 4));
  add({ title: "À revoir sans modération", items: rewatch }, 6);

  P.forEach((r, i) => {
    if (r.slot === "sagas") { _fillHomeUniverses(_homeSlot(wrap, "cv-home-slot--sagas"), { title: "Sagas et univers" }); return; }
    if (r.weeklyTop) { wrap.appendChild(window.CvWeeklyTop10.createRow(r.weeklyTop)); return; }
    if (r.spot) { wrap.appendChild(_cvSpotlight(r.spot, false, r.kicker)); return; }
    const row = buildRow(r.title, r.items, r.type || "movie", !!r.top10, "", r.seeAll || null, { ...(r.opts || {}), immersive: true, total: r.total || 0 });
    if (i < 3) row.classList.add("cv-rise");
    wrap.appendChild(row);
  });
}

// buildMoviesFilterBar : js/catalog.js (lot W3, barre de chips §6.6).

/* ── TENDANCES : carte partagée (page Tendances + rangées de l'accueil) ──────── */
function _trendCardHtml(it, type) {
  return `
    <div class="trend-card" data-type="${type}" data-tmdb="${it.tmdb_id}" ${it.in_library ? `data-lib="1" data-ref="${esc(type === "movie" ? it.file_path : it.show_key)}"` : ""}>
      <span class="trend-rank${it.rank <= 3 ? " trend-rank-top" : ""}">${it.rank}</span>
      <div class="trend-poster">${it.poster_path ? `<img loading="lazy" src="${API.imageUrl(it.poster_path, "w342")}" alt="">` : `<div class="row-card-placeholder">${type === "movie" ? SVG_MOVIE : SVG_TV}</div>`}
        ${it.in_library ? `<span class="trend-chip-own">✓ Dans ta biblio</span>` : `<span class="trend-chip-ask">${CvHouseholdRequests.label(it.tmdb_id, type)}</span>`}
      </div>
      <div class="trend-name">${esc(it.title)}</div>
      <div class="trend-meta">${it.vote_average ? `★ ${it.vote_average}` : ""}${it.year ? `${it.vote_average ? " · " : ""}${esc(it.year)}` : ""}</div>
    </div>`;
}
function _bindTrendCards(scope) {
  scope.querySelectorAll(".trend-card").forEach(el => {
    if (el._tbound) return; el._tbound = true;
    el.addEventListener("click", () => {
      if (el.dataset.lib === "1") {
        if (el.dataset.type === "movie") openMovieDetail(el.dataset.ref);
        else openSeriesDetail(el.dataset.ref);
      } else {
        openRqDetail(el.dataset.tmdb, el.dataset.type === "movie" ? "movie" : "tv");
      }
    });
  });
}
// ouvre la page Tendances de la vue Films (chip synchronisée)
function _goTrending() {
  App.filter.trending = true; App.filter.genre = null; App.filter.showAll = false; App.filter.search = "";
  setView("movies"); renderMovies();
  const bar = $("movies-filter-bar");
  if (bar) {
    bar.querySelectorAll(".genre-chip").forEach(b => b.classList.remove("active"));
    const t = bar.querySelector(".trend-chip"); if (t) t.classList.add("active");
  }
}

/* Rangées de l'ACCUEIL tirées des tendances TMDB (asynchrones) : « Tendances dans ta
   biblio » (titres possédés, classés) à sa place, et « À demander » (absents) tout en
   BAS de page — le catalogue réel n'est plus repoussé sous la ligne de flottaison (HOME-13). */
async function _fillHomeTrending(slotLib, slotReq) {
  let d = null;
  try { d = await API.trending("week"); } catch (_) {}
  const drop = () => { if (slotLib) slotLib.remove(); if (slotReq) slotReq.remove(); };
  if (!slotLib || !slotLib.isConnected) return;
  if (!d) { [slotLib, slotReq].forEach(s => { if (s && !s.childElementCount) s.remove(); }); return; }
  if ((!(d.movies || []).length && !(d.shows || []).length)) { drop(); return; }
  const all = [
    ...(d.movies || []).map(it => ({ ...it, media_type: "movie" })),
    ...(d.shows || []).map(it => ({ ...it, media_type: "tv" })),
  ].sort((a, b) => (a.rank || 99) - (b.rank || 99));
  const own = all.filter(it => it.in_library && (it.file_path || it.show_key)).slice(0, 20).map(it =>
    it.media_type === "tv" ? { ...it, name: it.title || it.name, __rowType: "show" } : { ...it, __rowType: "movie" });
  const ask = all.filter(it => !it.in_library && it.poster_path).slice(0, 20).map(it => ({ ...it, __rowType: "request" }));
  if (own.length >= 3) _fillSlot(slotLib, buildRow("Tendances dans ta biblio", own, "movie", false, "", _goTrending, {immersive:true}));
  else slotLib.remove();
  if (slotReq && slotReq.isConnected) {
    if (ask.length >= 3) _fillSlot(slotReq, buildRow("À demander", ask, "request", false, "", _goTrending));
    else slotReq.remove();
  }
}

/* Rangée « Sagas et univers » (contrat C7) : backdrop + nom + « 12/34 » possédés.
   Ouvre la vue univers du lot catalogue (window.openUniverse) ; sans elle, rien. */
let _uvListCache = null, _uvListAt = 0;
async function _fillHomeUniverses(slot, opts = {}) {
  let list = null;
  // une seule lecture par minute (accueil + Films la demandent coup sur coup)
  if (_uvListCache && Date.now() - _uvListAt < 60000) list = _uvListCache;
  else { try { list = await API.universes(); _uvListCache = list; _uvListAt = Date.now(); } catch (_) {} }
  if (!slot || !slot.isConnected) return;
  // Sagas ENTAMÉES d'abord (« poursuis ta saga » : barre des titres vus), puis les
  // plus fournies dans la bibliothèque.
  const k = u => u.counts || {};
  const started = u => (k(u).watched || 0) > 0 && (k(u).watched || 0) < (k(u).in_library || 0);
  const items = (Array.isArray(list) ? list : [])
    .filter(u => u && u.id && (u.backdrop_path || u.poster_path) && (k(u).in_library || 0) >= 2)
    .sort((a, b) => (started(b) - started(a)) || ((k(b).in_library || 0) - (k(a).in_library || 0)))
    .slice(0, 20);
  if (items.length < 2) { slot.remove(); return; }
  const seeAll = () => { if (typeof setView === "function") setView("sagas"); };
  _fillSlot(slot, buildRow(opts.title || "Sagas et univers", items, "saga", false, "", seeAll, { landscape: true, total: (list || []).length }));
}


/* ── PAGE TENDANCES : ce que le monde regarde (TMDB trending, films + séries) ── */
let _trendLoadSeq = 0;
async function renderTrendingPage() {
  const seq = ++_trendLoadSeq;
  const rowsWrap = $("movies-rows"), gridWrap = $("movies-grid");
  _placeBillboard("movies", [], "movie", false);
  gridWrap.classList.add("hidden"); gridWrap.innerHTML = "";
  $("movies-empty").classList.add("hidden");
  const hdr = $("movies-lib-header"); if (hdr) hdr.classList.add("hidden");
  rowsWrap.innerHTML = `<div class="trend-loading"><div class="rq-spin"></div></div>`;
  const win = App.filter.trendWindow || "week";
  let d;
  try { d = await API.trending(win); } catch (_) { d = null; }
  if (seq !== _trendLoadSeq || !App.filter.trending) return;
  if (!Array.isArray(d?.movies) || !Array.isArray(d?.shows)) {
    cvsStateInto(rowsWrap, { kind: "error", title: "Tendances indisponibles",
      text: "Impossible de charger les tendances pour cette période.", action: "Réessayer" }, renderTrendingPage);
    return;
  }
  const IC_FIRE = `<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M8.5 14.5A2.5 2.5 0 0 0 11 12c0-1.38-.5-2-1-3 1.072-2.143 2.224-3.095 3.5-3.5 0 0-.5 2 1 3.5s3 2.5 3 5a5.5 5.5 0 1 1-11 0c0-1.5.5-2.5 1-3.5 0 1.5 1 2 1 2z"/></svg>`;
  rowsWrap.innerHTML = `
    <div class="trend-head">
      <div class="trend-titles">
        <h2 class="trend-title">${IC_FIRE} Tendances</h2>
        <span class="trend-sub">Ce que le monde regarde en ce moment · clique sur un titre absent pour le demander</span>
      </div>
      <div class="trend-toggle">
        <button class="trend-win${win === "day" ? " on" : ""}" data-w="day">Aujourd'hui</button>
        <button class="trend-win${win === "week" ? " on" : ""}" data-w="week">Cette semaine</button>
      </div>
    </div>
    ${d.movies.length ? `<h3 class="trend-h3">Films du moment</h3><div class="trend-grid">${d.movies.map(m => _trendCardHtml(m, "movie")).join("")}</div>` : ""}
    ${d.shows.length ? `<h3 class="trend-h3">Séries du moment</h3><div class="trend-grid">${d.shows.map(s => _trendCardHtml(s, "tv")).join("")}</div>` : ""}`;
  rowsWrap.querySelectorAll(".trend-win").forEach(b => b.addEventListener("click", () => {
    App.filter.trendWindow = b.dataset.w; renderTrendingPage();
  }));
  if (!d.movies.length && !d.shows.length) {
    rowsWrap.insertAdjacentHTML("beforeend", cvsState({ title: "Aucune tendance pour cette période" }));
  }
  _bindTrendCards(rowsWrap);
}


/* ── Canal TV : LISTE de chaînes façon guide TV (avec « en cours ») ──────────── */
/* Canal TV (WSEC-16, §6.21) : ligne = vignette 16:9 + barre de progression du
   programme, chaîne en surtitre, PROGRAMME en titre, « 18:54 – 21:28 · reste 42 min »,
   « Ensuite : … ». « Mélange total » en tête, plus grand. En bas, UNE étagère de
   12 chaînes en direct + « Tout voir » (au lieu de tout le catalogue IPTV). */
let _canalChans = [], _canalLoadedAt = 0, _canalTick = null;
const _hhmm = d => window.cvI18n?.isEn
  ? d.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" })
  : `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
// Horaire du programme en cours, recalculé à partir de l'instant de chargement.
function _canalTiming(np) {
  const runtime = (+np.runtime || 0) * 60;
  const offset = (+np.offset || 0) + (Date.now() - _canalLoadedAt) / 1000;
  const start = new Date(Date.now() - offset * 1000);
  const end = runtime ? new Date(start.getTime() + runtime * 1000) : null;
  const left = runtime ? Math.max(0, Math.round((runtime - offset) / 60)) : 0;
  return { start, end, left, p: runtime ? Math.max(0, Math.min(1, offset / runtime)) : 0 };
}
function _canalMeta(np) {
  if (!np || !np.title) return "";
  const t = _canalTiming(np);
  return t.end ? tr("{start} – {end} · reste {left}", { start: _hhmm(t.start), end: _hhmm(t.end), left: _fmtDurFr(t.left) || tr("moins d'une minute") })
               : tr("Depuis {time}", { time: _hhmm(t.start) });
}
function _canalRowHtml(c, hero) {
  const np = c.now_playing || {};
  const img = np.backdrop_path ? API.imageUrl(np.backdrop_path, hero ? "w780" : "w300")
            : (np.poster_path ? API.imageUrl(np.poster_path, "w342") : "");
  const t = _canalTiming(np);
  const gens = (np.genres || []).slice(0, 2).map(_cvGenreName).join(", ");
  const title = np.title || tr("Programme en préparation");
  return `<button type="button" class="canaltv-row${hero ? " canaltv-row-hero" : ""}" data-kind="${esc(c.kind)}" data-value="${esc(c.value || "")}"
      aria-label="${tr("{channel} : {title}, {meta}", { channel: esc(c.label), title: esc(title), meta: esc(_canalMeta(np)) })}">
    <span class="canaltv-thumb">
      ${img ? `<img src="${img}" alt="" loading="lazy" decoding="async" onerror="this.remove()">` : `<span class="canaltv-thumb-ph" style="--h:${cvsHue(c.label)}">${esc(c.label)}</span>`}
      <span class="canaltv-progress" aria-hidden="true"><span class="canaltv-progress__fill" style="--p:${t.p.toFixed(3)}"></span></span>
    </span>
    <span class="canaltv-text">
      <span class="canaltv-kicker"><span class="cvs-live-dot" aria-hidden="true"></span>${esc(c.label)}</span>
      <span class="canaltv-title">${esc(title)}</span>
      <span class="canaltv-meta cv-tnum" data-canal-meta>${esc(_canalMeta(np))}${gens ? ` · ${esc(gens)}` : ""}</span>
      ${c.next_title ? `<span class="canaltv-next">${tr("Ensuite : {title}", { title: esc(c.next_title) })}</span>` : ""}
      ${hero ? `<span class="cv-btn cv-btn--play canaltv-cta">${_CVS_IC.play}<span>Regarder la chaîne</span></span>` : ""}
    </span>
    ${hero ? "" : `<span class="canaltv-play" aria-hidden="true">${_CVS_IC.play}</span>`}
  </button>`;
}
// Met à jour horaires et barres sans re-rendre (toutes les 60 s tant que la page est ouverte)
function _canalRefreshTimes() {
  if (App.view !== "canaltv") { clearInterval(_canalTick); _canalTick = null; return; }
  document.querySelectorAll("#canaltv-grid .canaltv-row").forEach((row, i) => {
    const c = _canalChans[i]; if (!c) return;
    const np = c.now_playing || {};
    const f = row.querySelector(".canaltv-progress__fill"); if (f) f.style.setProperty("--p", _canalTiming(np).p.toFixed(3));
    const m = row.querySelector("[data-canal-meta]"); if (m) { const g = (np.genres || []).slice(0, 2).map(_cvGenreName).join(", "); m.textContent = _canalMeta(np) + (g ? " · " + g : ""); }
  });
}

/* ── Guide TV (EPG, §6.21) — 2e onglet du Canal TV ─────────────────────────────
   Grille chaînes × heures : colonne des chaînes figée à gauche, règle horaire figée
   en haut, ligne MAINTENANT (accent), programmes en blocs (en cours : surface-3 +
   barre accent). Positions en MINUTES posées en variables CSS (--s début, --d durée)
   → la largeur réelle vient des jetons (--cvs-epg-ppm), TV comprise. Clavier et
   D-pad : ←/→ programme voisin, ↑/↓ chaîne voisine (programme à la même heure),
   Entrée = zapper (en cours) ou ouvrir la fiche (passé, à venir).
   Données : GET /api/tv-guide (lecture seule) ; rafraîchie toutes les 60 s. */
let _canalMode = "list", _guideData = null, _guideT0 = 0, _guideTick = null;
function _canalBindModes() {
  const tabs = document.querySelectorAll("#view-canaltv [data-canal-mode]");
  tabs.forEach(b => {
    if (b._cvsBound) return; b._cvsBound = true;
    b.addEventListener("click", () => { if (_canalMode !== b.dataset.canalMode) { _canalMode = b.dataset.canalMode; initCanalTvPage(); } });
  });
  tabs.forEach(b => { const on = b.dataset.canalMode === _canalMode; b.classList.toggle("active", on); b.setAttribute("aria-selected", on ? "true" : "false"); });
  const grid = $("canaltv-grid"), guide = $("canaltv-guide"), now = $("canaltv-now-btn");
  if (grid) grid.hidden = _canalMode !== "list";
  if (guide) guide.hidden = _canalMode !== "guide";
  if (now) {
    now.hidden = _canalMode !== "guide";
    if (!now._cvsBound) { now._cvsBound = true; now.addEventListener("click", () => _guideScrollToNow(true)); }
  }
}
function _guideMin(epoch) { return (epoch - _guideT0) / 60; }
function _guideScrollToNow(focus, box) {
  box = box || document.querySelector("#canaltv-guide .cvs-epg"); if (!box) return;
  const nowEl = box.querySelector(".cvs-epg__now"); if (!nowEl) return;
  const chanW = box.querySelector(".cvs-epg__chan")?.offsetWidth || 0;
  // l'heure actuelle à ~1/4 de la zone visible (on voit un peu du passé, beaucoup de la suite)
  box.scrollLeft = Math.max(0, nowEl.offsetLeft - chanW - (box.clientWidth - chanW) * 0.25);
  if (focus) { const cur = box.querySelector(".cvs-epg__prog.is-now"); if (cur) cur.focus({ preventScroll: true }); }
}
/* Grille EPG (Canal TV et TV en direct) : un seul arrêt de tabulation, ←/→ programme
   voisin, ↑/↓ chaîne voisine à la même heure ; le bloc focalisé reste visible. */
function _epgBindNav(box) {
  // Programmes : un seul arrêt de tabulation (roving), les flèches font le reste
  const all = [...box.querySelectorAll(".cvs-epg__prog")];
  all.forEach(b => b.tabIndex = -1);
  const first = box.querySelector(".cvs-epg__prog.is-now") || all[0];
  if (first) first.tabIndex = 0;
  box.addEventListener("focusin", e => {
    const p = e.target.closest(".cvs-epg__prog"); if (!p) return;
    all.forEach(b => { if (b !== p) b.tabIndex = -1; }); p.tabIndex = 0;
  });
  box.addEventListener("keydown", e => {
    const p = e.target.closest && e.target.closest(".cvs-epg__prog"); if (!p) return;
    const row = p.parentElement, sibs = [...row.children];
    const i = sibs.indexOf(p);
    let to = null;
    if (e.key === "ArrowRight") to = sibs[i + 1];
    else if (e.key === "ArrowLeft") { to = sibs[i - 1]; if (!to) return; }   // 1er programme : ← laisse la main (rail TV)
    else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      const rows = [...box.querySelectorAll(".cvs-epg__row")];
      const r = rows[rows.indexOf(row.parentElement) + (e.key === "ArrowDown" ? 1 : -1)];
      if (!r) return;                                                         // bord : navigation normale
      // programme de la chaîne voisine qui couvre le même instant (centre du bloc focalisé)
      const mid = p.getBoundingClientRect().left + Math.min(p.getBoundingClientRect().width / 2, box.clientWidth / 4);
      const cands = [...r.querySelectorAll(".cvs-epg__prog")];
      to = cands.find(b => { const q = b.getBoundingClientRect(); return q.left <= mid && mid < q.right; })
        || cands.reduce((best, b) => { const q = b.getBoundingClientRect(), dd = Math.abs(q.left - mid); return !best || dd < best.dd ? { b, dd } : best; }, null)?.b;
    } else return;
    if (!to) return;
    e.preventDefault(); e.stopPropagation();
    to.focus({ preventScroll: true });
    // garder le bloc visible : horizontalement sous la colonne figée, verticalement sous la règle
    const chanW = box.querySelector(".cvs-epg__chan").offsetWidth, rulerH = box.querySelector(".cvs-epg__ruler").offsetHeight;
    const br = box.getBoundingClientRect(), tr = to.getBoundingClientRect();
    if (tr.left < br.left + chanW) box.scrollLeft -= (br.left + chanW - tr.left) + 16;
    else if (tr.left > br.right - 64) box.scrollLeft += tr.left - (br.left + chanW) - 16;
    if (tr.top < br.top + rulerH) box.scrollTop -= (br.top + rulerH - tr.top) + 8;
    else if (tr.bottom > br.bottom) box.scrollTop += tr.bottom - br.bottom + 8;
    if (typeof to.scrollIntoView === "function" && (tr.bottom > innerHeight || tr.top < 0)) to.scrollIntoView({ block: "nearest" });
  });
}
async function _renderTvGuide() {
  const wrap = $("canaltv-guide"); if (!wrap) return;
  if (!_guideData) wrap.innerHTML = cvsSkeleton("rows", 6);
  let d;
  try { d = await API.get("/api/tv-guide?back=1800&fwd=14400"); }
  catch (e) {
    if (_canalMode !== "guide") return;
    cvsStateInto(wrap, { kind: "error", title: "Guide TV indisponible", text: "Les programmes n'ont pas pu être chargés.", action: "Réessayer", admin: String(e && e.message || e) }, _renderTvGuide);
    return;
  }
  if (_canalMode !== "guide" || App.view !== "canaltv") return;
  const chans = (d && d.channels || []).filter(c => (c.programs || []).length);
  if (!chans.length) { cvsStateInto(wrap, { icon: "tv", title: "Aucun programme pour l'instant", text: "Le guide se remplit dès que la bibliothèque contient des films." }); return; }
  _guideData = chans;
  const now = +d.now || Math.floor(Date.now() / 1000);
  // Fenêtre : de la demi-heure pleine qui précède « maintenant − 30 min » à + 4 h
  _guideT0 = Math.floor((now - 1800) / 1800) * 1800;
  const t1 = now + 14400, span = Math.ceil((t1 - _guideT0) / 60);
  const hhmm = s => _hhmm(new Date(s * 1000));
  const ticks = [];
  for (let t = _guideT0; t < t1; t += 1800) ticks.push(`<span class="cvs-epg__tick cv-tnum" style="--s:${_guideMin(t)}">${hhmm(t)}</span>`);
  const rows = chans.map((c, ri) => {
    const progs = c.programs.filter(p => p.end > _guideT0 && p.start < t1).map((p, pi) => {
      const s = Math.max(_guideMin(p.start), 0), e = Math.min(_guideMin(p.end), span);
      const isNow = p.start <= now && now < p.end, past = p.end <= now;
      const left = isNow ? Math.max(0, Math.round((p.end - now) / 60)) : 0;
      const when = `${hhmm(p.start)} – ${hhmm(p.end)}`;
      const label = `${c.label}, ${p.title}, ${when}${isNow ? tr(", en cours, reste {left}", { left: _fmtDurFr(left) || tr("moins d'une minute") }) : ""}`;
      return `<button type="button" class="cvs-epg__prog${isNow ? " is-now" : ""}${past ? " is-past" : ""}" role="gridcell"
          style="--s:${s.toFixed(2)};--d:${(e - s).toFixed(2)}${isNow ? `;--p:${((now - p.start) / Math.max(1, p.end - p.start)).toFixed(3)}` : ""}"
          data-r="${ri}" data-i="${pi}" aria-label="${esc(label)}" title="${esc(p.title)} · ${when}">
        <span class="cvs-epg__ptitle" data-no-tr>${esc(p.title)}</span>
        <span class="cvs-epg__ptime cv-tnum">${isNow ? tr("reste {left}", { left: esc(_fmtDurFr(left) || "1 min") }) : when}</span>
      </button>`;
    }).join("");
    return `<div class="cvs-epg__row" role="row">
      <div class="cvs-epg__chan" role="rowheader"><span class="cvs-epg__chan-name">${esc(c.label)}</span></div>
      <div class="cvs-epg__track">${progs}</div>
    </div>`;
  }).join("");
  wrap.innerHTML = `<div class="cvs-epg" role="grid" aria-label="${tr("Guide des programmes, {n} chaînes", { n: chans.length })}" style="--cvs-epg-span:${span}">
    <div class="cvs-epg__inner">
      <div class="cvs-epg__ruler" role="row">
        <div class="cvs-epg__corner" role="columnheader">Aujourd'hui</div>
        <div class="cvs-epg__times" aria-hidden="true">${ticks.join("")}<span class="cvs-epg__now-tag" style="--s:${_guideMin(now).toFixed(2)}">Maintenant</span></div>
      </div>
      ${rows}
      <div class="cvs-epg__now" style="--s:${_guideMin(now).toFixed(2)}" aria-hidden="true"></div>
    </div>
  </div>`;
  const box = wrap.querySelector(".cvs-epg");
  _epgBindNav(box);
  box.addEventListener("click", e => {
    const p = e.target.closest(".cvs-epg__prog"); if (!p) return;
    const c = chans[+p.dataset.r]; const prog = c && c.programs.filter(x => x.end > _guideT0 && x.start < t1)[+p.dataset.i];
    if (!c || !prog) return;
    const nowS = Date.now() / 1000;
    if (prog.start <= nowS && nowS < prog.end) _launchChannelWeb(c);          // en cours : on zappe
    else if (prog.file_path) openMovieDetail(prog.file_path);                  // passé / à venir : la fiche
  });
  _guideScrollToNow(false);
  // Rafraîchissement : la ligne MAINTENANT avance, la grille est rechargée toutes les 10 min
  clearInterval(_guideTick);
  let ticksDone = 0;
  _guideTick = setInterval(() => {
    if (App.view !== "canaltv" || _canalMode !== "guide") { clearInterval(_guideTick); _guideTick = null; return; }
    if (++ticksDone >= 10) { clearInterval(_guideTick); _guideTick = null; _renderTvGuide(); return; }
    const s = _guideMin(Date.now() / 1000).toFixed(2);
    box.querySelectorAll(".cvs-epg__now, .cvs-epg__now-tag").forEach(n => n.style.setProperty("--s", s));
  }, 60000);
}

async function initCanalTvPage() {
  const grid = document.getElementById("canaltv-grid");
  if (!grid) return;
  _canalBindModes();
  if (_canalMode === "guide") { clearInterval(_canalTick); _canalTick = null; _renderTvGuide(); return; }
  grid.innerHTML = cvsSkeleton("rows", 5);
  let chans = [];
  try { const d = await API.channels(); chans = d.channels || []; }
  catch (e) {
    cvsStateInto(grid, { kind: "error", title: "Canal TV indisponible", text: "Les chaînes n'ont pas pu être chargées.", action: "Réessayer", admin: String(e && e.message || e) }, initCanalTvPage);
    return;
  }
  if (!chans.length) { cvsStateInto(grid, { icon: "tv", title: "Aucune chaîne pour l'instant", text: "Les chaînes apparaissent dès que la bibliothèque contient des films." }); return; }
  // « Mélange total » (kind all) en tête, en grand
  chans.sort((a, b) => (b.kind === "all") - (a.kind === "all"));
  _canalChans = chans; _canalLoadedAt = Date.now();
  grid.innerHTML = `<div class="canaltv-list" role="list">${chans.map((c, i) => _canalRowHtml(c, i === 0 && c.kind === "all")).join("")}</div>`;
  grid.querySelectorAll(".canaltv-row").forEach((row, i) => row.addEventListener("click", () => _launchChannelWeb(chans[i])));
  clearInterval(_canalTick); _canalTick = setInterval(_canalRefreshTimes, 60000);
  _appendLiveTvSection(grid);   // en bas : une étagère de chaînes en direct
}

// Étagère « TV en direct » au bas de Canal TV : 12 chaînes (favorites d'abord) + « Tout voir ».
async function _appendLiveTvSection(grid) {
  let chans = [];
  try { [chans] = await Promise.all([_liveLoad(), _loadLiveFavs().catch(() => {})]); } catch (e) { return; }
  if (App.view !== "canaltv") return;
  const previous = grid.querySelector(".canaltv-live"); if (previous) previous.remove();
  _liveEnsurePolling();
  if (!chans || !chans.length) return;
  const favs = _liveFavs();
  const ordered = CvLiveTvDirectory.sort(chans);
  const pick = [...ordered.filter(c => favs.has(String(c.id))), ...ordered.filter(c => !favs.has(String(c.id)))].slice(0, 12);
  const sec = document.createElement("section");
  sec.className = "cvs-shelf canaltv-live";
  sec.setAttribute("aria-labelledby", "canaltv-live-h");
  sec.innerHTML = `<div class="cvs-section-head">
      <h2 class="cvs-section-title" id="canaltv-live-h">TV en direct<span class="cvs-live-tag"><span class="cvs-live-dot" aria-hidden="true"></span>En direct</span></h2>
      <button type="button" class="cvs-more-link" id="canaltv-liveall">${tr("Tout voir ({n})", { n: chans.length })}${_CVS_IC.chevron}</button>
    </div>
    <div class="livetv-grid livetv-grid--row" role="list"></div>`;
  const row = sec.querySelector(".livetv-grid");
  pick.forEach(ch => row.appendChild(_liveRowEl(ch)));
  sec.querySelector("#canaltv-liveall").addEventListener("click", () => setView("livetv"));
  grid.appendChild(sec);
}

async function _launchChannelWeb(c) {
  // « Live » : programme EN COURS (calculé sur l'horloge) + position dans le film.
  let q = [], offset = 0;
  try { const d = await API.channelNow(c.kind, c.value || ""); q = d.queue || []; offset = d.offset || 0; }
  catch (e) { q = []; }
  if (!q.length) { toast("Aucun film jouable pour cette chaîne pour l'instant.", "error"); return; }
  // Contexte « playlist » : le lecteur enchaîne tout seul, comme pour les épisodes.
  const eps = q.map((m, i) => ({
    file_path: m.file_path, title: m.title,
    season_number: 0, episode_number: i,
    still_path: m.backdrop_path, overview: m.overview, runtime: m.runtime,
  }));
  const ctx = { seriesName: c.label, episodes: eps, currentIndex: 0, isChannel: true };
  Player.open(eps[0].file_path, eps[0].title, offset, ctx);   // rejoint à la position « live »
}

/* ── TV en direct (IPTV / HLS via hls.js) ───────────────────────────────────── */
/* TV en direct (WSEC-15, §6.21) : tuiles pleines (aucun flou, aucun point qui
   clignote), « EN DIRECT » une seule fois par groupe, filtres pays en chips,
   recherche par le champ du haut (contrat CS1), section « Mes chaînes » (étoile,
   mémorisée sur cet appareil) et rendu progressif par lots de 60 (IntersectionObserver). */
let _liveChannels = [];
let _liveOfficial = [], _liveRequested = [], _liveSummary = {}, _liveLegacy = false, _liveRefreshError = false;
let _liveRequestedOpen = false;
let _livePlaying = null, _livePoll = 0, _livePolledAt = 0, _liveReportRefresh = 0;
let _liveFilter = "Tous";
let _liveQuery = "";
let _liveObs = null;
const _LIVE_BATCH = 60;
let liveFavorites = null;
function _liveFavState() {
  const account = Auth.user?.id;
  if (liveFavorites && liveFavorites.account === account) return liveFavorites;
  let cached = [];
  if (account != null) {
    try { cached = JSON.parse(localStorage.getItem("cv_live_favs:user:" + account) || "[]"); } catch (_) {}
  }
  return liveFavorites = {account, ids:new Set(Array.isArray(cached) ? cached : []), pending:new Set(), loading:null, revision:0};
}
function _liveFavs() { return _liveFavState().ids; }
function _cacheLiveFavs(state) {
  try { localStorage.setItem("cv_live_favs:user:" + state.account, JSON.stringify([...state.ids])); } catch (_) {}
}
function _loadLiveFavs() {
  const state = _liveFavState();
  if (state.account == null || state.pending.size) return Promise.resolve();
  if (!state.loading) {
    const revision = state.revision;
    state.loading = API.get("/api/me/live-favorites?account=" + encodeURIComponent(state.account)).then(data => {
      if (_liveFavState() !== state || state.revision !== revision || !Array.isArray(data.channels)) return;
      state.ids = new Set(data.channels.map(String));
      _cacheLiveFavs(state);
    }).finally(() => { state.loading = null; });
  }
  return state.loading;
}
async function _liveToggleFav(id) {
  const state = _liveFavState();
  if (state.account == null) throw Error("Connexion requise");
  id = String(id);
  if (state.pending.has(id)) return null;
  if (state.loading) await state.loading;
  if (_liveFavState() !== state || state.pending.has(id)) return null;
  state.pending.add(id);
  state.revision++;
  const wanted = !state.ids.has(id);
  try {
    await API.post("/api/me/live-favorites", {account:state.account, channel:id, favorite:wanted});
    if (_liveFavState() !== state) return null;
    if (wanted) state.ids.add(id); else state.ids.delete(id);
    _cacheLiveFavs(state);
    return wanted;
  } finally { state.pending.delete(id); state.revision++; }
}

function _offerLiveFavoritesImport() {
  const box = $("livetv-old-favorites"), state = _liveFavState();
  const key = "cv_live_favs:import:" + state.account;
  let channels;
  box.hidden = true;
  try {
    channels = JSON.parse(localStorage.getItem("cv_live_favs") || "[]");
    if (state.account == null || localStorage.getItem(key) || !Array.isArray(channels) || !channels.length) return;
  } catch (_) { return; }
  box.hidden = false;
  const hide = () => { localStorage.setItem(key, "1"); box.hidden = true; };
  box.querySelector("[data-hide]").onclick = hide;
  const button = box.querySelector("[data-import]");
  button.onclick = async () => {
    button.disabled = true;
    try {
      const data = await API.post("/api/me/live-favorites", {account:state.account, import_channels:channels.map(String)});
      if (state !== _liveFavState()) return;
      state.revision++;
      for (const id of data.channels) state.ids.add(id);
      _cacheLiveFavs(state); hide(); _renderLiveList();
      toast("Les chaînes de ce PC ont été ajoutées à ton profil.", "success");
    } catch (_) { if (state === _liveFavState()) toast("Import impossible. Réessaie.", "error"); }
    finally { button.disabled = false; }
  };
}
async function initLiveTvPage() {
  _offerLiveFavoritesImport();
  const list = document.getElementById("livetv-list");
  if (!list) return;
  _liveAccept(CvLiveTvDirectory.get());
  _liveBindRefresh();
  if (!_liveChannels.length && !_liveOfficial.length && !_liveRequested.length) list.innerHTML = cvsSkeleton("tiles", 12);
  try { await Promise.all([_liveLoad(true), _loadLiveFavs().catch(() => {})]); _liveRefreshError = false; }
  catch (e) {
    _liveRefreshError = true;
    if (!_liveChannels.length && !_liveOfficial.length && !_liveRequested.length) {
      cvsStateInto(list, { kind: "error", title: "TV en direct indisponible", text: "La liste des chaînes n'a pas pu être chargée.", action: "Réessayer", admin: String(e && e.message || e) }, initLiveTvPage);
      return;
    }
  }
  _liveRenderPage();
  _liveEnsurePolling();
}
function _liveEnsurePolling() {
  if (_livePoll) return;
  _livePolledAt = Date.now();
  if (!_livePoll) _livePoll = setInterval(() => {
    if (document.hidden || (App.view !== "livetv" && App.view !== "canaltv")) return;
    if (!_liveSummary.checking && !_liveSummary.refreshing && Date.now() - _livePolledAt < 60000) return;
    _livePolledAt = Date.now();
    _liveLoad(true).then(() => {
      _liveRefreshError = false;
      if (App.view === "livetv") _liveRenderPage();
      else { const grid = $("canaltv-grid"); if (grid) _appendLiveTvSection(grid); }
    }).catch(() => { _liveRefreshError = true; if (App.view === "livetv") _liveRenderStatus(); });
  }, 10000);
}

function _liveRenderPage() {
  _liveRenderStatus(); _renderLiveFilters(); _renderLiveList();
}
function _liveRenderStatus() {
  const sub = $("livetv-sub");
  if (sub) {
    const n = _liveChannels.length, g = new Set(_liveChannels.map(CvLiveTvDirectory.country)).size;
    sub.textContent = n ? tr("{n} chaînes en direct · {g} pays ou catégories", { n: n.toLocaleString(cvI18n.loc("fr-FR")), g })
      : tr("Vos chaînes et leurs lecteurs officiels.");
    if (_liveRequested.length) sub.textContent += tr(" · {n} noms de ta liste recensés", { n: _liveRequested.length });
  }
  const status = $("livetv-status"); if (!status) return;
  const checking = Number(_liveSummary.checking) || 0, hidden = Number(_liveSummary.unavailable) || 0;
  let checked = _liveSummary.last_checked, when = "";
  if (checked) {
    const value = typeof checked === "number" ? checked * (checked < 1e12 ? 1000 : 1) : checked;
    const date = new Date(value);
    if (!Number.isNaN(date.getTime())) when = date.toLocaleTimeString(cvI18n.loc("fr-CA"), { hour: cvI18n.isEn ? "numeric" : "2-digit", minute: "2-digit" });
  }
  status.classList.toggle("is-warning", _liveLegacy || _liveRefreshError);
  status.textContent = _liveRefreshError ? tr("Actualisation indisponible. La dernière liste reste affichée.")
    : _liveLegacy ? tr("Vérification automatique disponible après la mise à jour du serveur. Les échecs de lecture sont masqués temporairement sur cet appareil.")
    : [tr(checking || _liveSummary.refreshing ? "Vérification des directs en cours…" : "Les directs indisponibles sont masqués automatiquement."),
      hidden ? trn(hidden, "{n} indisponible", "{n} indisponibles") : "", when ? tr("Vérifié à {time}", { time: when }) : ""].filter(Boolean).join(" · ");
}
function _liveBindRefresh() {
  const button = $("livetv-refresh"); if (!button || button._liveBound) return;
  button._liveBound = true;
  button.addEventListener("click", async () => {
    if (button.disabled) return; button.disabled = true; button.setAttribute("aria-busy", "true");
    try { const [catalog] = await Promise.all([CvLiveTvDirectory.refreshCatalog(), _loadLiveFavs()]); _liveAccept(catalog); _liveRefreshError = false; }
    catch (_) { _liveRefreshError = true; }
    finally { button.disabled = false; button.removeAttribute("aria-busy"); _liveRenderPage(); }
  });
}

function _liveGroups() {
  const count = {};
  const chans = _liveChannels.filter(c => _liveLangOk(c));
  chans.forEach(c => { const g = CvLiveTvDirectory.country(c); count[g] = (count[g] || 0) + 1; });
  const other = [..._liveOfficialAvailable(), ..._liveOtherRequested()].filter(c => _liveLangOk(c));
  other.forEach(c => { const g = CvLiveTvDirectory.country(c); count[g] = (count[g] || 0) + 1; });
  return [["Tous", chans.length + other.length], ...Object.keys(count).sort(CvLiveTvDirectory.compareCountries).map(g => [g, count[g]])];
}
function _liveOfficialAvailable() { return _liveOfficial.filter(ch => ch.access !== "subscription"); }
function _liveOtherRequested() { return _liveRequested.filter(ch => ch.availability === "listed"); }

/* Langue des chaînes (champ `language` du serveur, code ISO 639-3) — mémorisée. */
const _LIVE_LANGS = { fra: "Français", eng: "English", spa: "Español", deu: "Deutsch", ita: "Italiano", nld: "Nederlands", por: "Português" };
// Interface en anglais : noms des langues en anglais (le code ISO reste la valeur).
const _LIVE_LANGS_EN = { fra: "French", eng: "English", spa: "Spanish", deu: "German", ita: "Italian", nld: "Dutch", por: "Portuguese" };
let _liveLang = (() => { try { return localStorage.getItem("cv_live_lang") || "*"; } catch (_) { return "*"; } })();
function _liveLangOf(c) {
  if (c.language) return c.language;
  // chaînes « officielles » / demandées : pas de code -> nom à la française ou pays
  if (/[éèêàçùô]|^(ICI|Noovo|TVA|Télé|Canal|Unis|Savoir|Z\b|RDS|LCN)/.test(c.name || "")) return "fra";
  return { France: "fra", Belgique: "fra", Luxembourg: "fra", USA: "eng", "Royaume-Uni": "eng", Canada: "eng" }[CvLiveTvDirectory.country(c)] || "";
}
function _liveLangOk(c, lang = _liveLang) {
  if (lang === "*") return true;
  const l = _liveLangOf(c);
  return lang === "?" ? !_liveMainLangs().includes(l) : l === lang;
}
function _liveMainLangs() {
  const n = {};
  _liveChannels.forEach(c => { n[c.language] = (n[c.language] || 0) + 1; });
  return ["fra", "eng", ...Object.keys(_LIVE_LANGS).filter(l => l !== "fra" && l !== "eng" && (n[l] || 0) >= 5)];
}

function _renderLiveFilters() {
  const bar = document.getElementById("livetv-filters");
  if (!bar) return;
  if (_liveFilter !== "Tous" && !_liveGroups().some(([group]) => group === _liveFilter)) _liveFilter = "Tous";
  const langs = ["*", ..._liveMainLangs(), "?"].map(l => [l, _liveChannels.filter(c => _liveLangOk(c, l)).length]).filter(([l, n]) => l === "*" || n);
  bar.innerHTML = `<span class="livetv-langs" role="group" aria-label="Langue des chaînes">${langs.map(([l, n]) =>
      _cvsChip(l, l === "*" ? "Toutes les langues" : (l === "?" ? "Autres langues" : (window.cvI18n?.isEn ? _LIVE_LANGS_EN : _LIVE_LANGS)[l] || l), n, l === _liveLang, "data-lang")).join("")}</span>` +
    `<span class="livetv-filters__sep" aria-hidden="true"></span>` +
    _liveGroups().map(([g, n]) => _cvsChip(g, g, n, g === _liveFilter, "data-g")).join("");
  bar.querySelectorAll(".cv-chip[data-g]").forEach(chip => chip.addEventListener("click", () => {
    _liveFilter = chip.dataset.g; _renderLiveFilters(); _renderLiveList();
  }));
  bar.querySelectorAll(".cv-chip[data-lang]").forEach(chip => chip.addEventListener("click", () => {
    _liveLang = chip.dataset.lang;
    try { localStorage.setItem("cv_live_lang", _liveLang); } catch (_) {}
    _renderLiveFilters(); _renderLiveList();
  }));
}

// « En cours / Ensuite » d'une chaîne (guide des programmes ; absent = on garde le pays).
function _liveClock(sec) {
  return new Date(sec * 1000).toLocaleTimeString(cvI18n.loc("fr-CA"), { hour: cvI18n.isEn ? "numeric" : "2-digit", minute: "2-digit" });
}
function _liveNowHtml(ch) {
  const cp = ch.current_program, nx = ch.next_program;
  if (!cp || !cp.title) return `<span class="livetv-tile__country">${esc(ch.group || ch.country || "En direct")}</span>`;
  const t = Date.now() / 1000, p = Math.min(1, Math.max(0, (t - cp.start) / Math.max(1, cp.end - cp.start)));
  const tail = nx && nx.title ? tr("Ensuite {time} · {title}", { time: _liveClock(nx.start), title: esc(nx.title) }) : tr("Jusqu’à {time}", { time: _liveClock(cp.end) });
  return `<span class="livetv-now" title="${esc(cp.title)}" data-no-tr>${esc(cp.title)}</span>
    <span class="livetv-now__bar" aria-hidden="true"><i style="--p:${p.toFixed(3)}"></i></span>
    <span class="livetv-tile__country livetv-tile__next">${tail}</span>`;
}

// no-referrer : imgur (≈ 60 % des logos) refuse les images quand la page d'origine est indiquée.
function _liveLogoHtml(ch) {
  return `<span class="livetv-logo">${ch.logo ? `<img src="${esc(ch.logo)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onerror="this.nextElementSibling.hidden=false;this.remove()"><span class="livetv-logo-ph" hidden>${esc(cvsInitials(ch.name))}</span>` : `<span class="livetv-logo-ph">${esc(cvsInitials(ch.name))}</span>`}</span>`;
}

// Image de l'émission en cours (16:9) avec le logo de la chaîne en pastille ; sans image
// (ou image cassée) = le logo seul, comme avant.
function _liveArtHtml(ch, cls) {
  const img = ch.current_program && ch.current_program.image;
  if (!img) return _liveLogoHtml(ch);
  return `<span class="livetv-art${cls ? " " + cls : ""}">
      <img class="livetv-art__img" src="${esc(img)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onerror="this.closest('.livetv-art').classList.add('is-broken');this.remove()">
      ${_liveLogoHtml(ch)}
    </span>`;
}

// Étoile « Mes chaînes » (favori PAR COMPTE, enregistré sur le serveur) — même bouton partout.
function _liveFavBtn(ch) {
  const b = document.createElement("button");
  b.type = "button";
  const paint = on => {
    const label = on ? "Retirer de Mes chaînes" : "Ajouter à Mes chaînes";
    b.className = "livetv-fav" + (on ? " is-on" : "");
    b.setAttribute("aria-pressed", String(on));
    b.setAttribute("aria-label", tr("{label} : {name}", { label: tr(label), name: ch.name })); b.title = label;
    b.innerHTML = on ? _CVS_IC.starOn : _CVS_IC.star;
  };
  paint(_liveFavs().has(String(ch.id)));
  b.addEventListener("click", async e => {
    e.stopPropagation();
    b.disabled = true;
    let on;
    try { on = await _liveToggleFav(ch.id); }
    catch (_) { toast("Impossible d’enregistrer cette chaîne. Réessaie.", "error"); return; }
    finally { b.disabled = false; }
    if (on == null) return;
    toast(tr(on ? "{name} ajoutée à Mes chaînes" : "{name} retirée de Mes chaînes", { name: ch.name }), "success");
    if (App.view === "livetv") _renderLiveList(true);
    else paint(on);
    _renderHomeLive();
  });
  return b;
}

function _liveRowEl(ch) {
  const tile = document.createElement("div");
  tile.className = "livetv-row livetv-tile" + (ch.current_program && ch.current_program.title ? " has-now" : "");
  tile.dataset.liveId = String(ch.id);
  tile.setAttribute("role", "listitem");
  tile.innerHTML =
    `<button type="button" class="livetv-tile__main" aria-label="${tr("Regarder {name} en direct", { name: esc(ch.name) })}">
       ${_liveArtHtml(ch)}
       <span class="livetv-tile__text"><span class="livetv-name" data-no-tr>${esc(ch.name)}</span>${_liveNowHtml(ch)}</span>
     </button>`;
  tile.querySelector(".livetv-tile__main").addEventListener("click", () => _playLive(ch));
  tile.appendChild(_liveFavBtn(ch));
  return tile;
}

// « En ce moment » : une émission par ligne (titre en grand, résumé, temps restant, la suite).
function _liveLeft(sec) {
  const m = Math.max(1, Math.round(sec / 60));
  if (m >= 60 && window.cvI18n?.isEn) return `${Math.floor(m / 60)}h ${m % 60}m`;
  return m >= 60 ? `${Math.floor(m / 60)} h ${String(m % 60).padStart(2, "0")}` : `${m} min`;
}
function _liveNowRowEl(ch) {
  const cp = ch.current_program, nx = ch.next_program;
  const t = Date.now() / 1000, p = Math.min(1, Math.max(0, (t - cp.start) / Math.max(1, cp.end - cp.start)));
  const row = document.createElement("div");
  row.className = "livetv-nowrow";
  row.dataset.liveId = String(ch.id);
  row.setAttribute("role", "listitem");
  row.innerHTML =
    `<button type="button" class="livetv-nowrow__main" aria-label="${tr("Regarder {name} : {title}", { name: esc(ch.name), title: esc(cp.title) })}">
       ${_liveArtHtml(ch, "livetv-art--lg")}
       <span class="livetv-nowrow__body">
         <span class="livetv-nowrow__chan" data-no-tr>${esc(ch.name)}<span class="cv-tnum"> · ${_liveClock(cp.start)} – ${_liveClock(cp.end)}</span></span>
         <span class="livetv-nowrow__title" data-no-tr>${(() => { const r = _recFor(ch.id, cp); return r && _recActive(r) ? `<span class="livetv-rec-dot" aria-label="${tr("En cours d’enregistrement")}"></span>` : ""; })()}${esc(cp.title)}</span>
         ${cp.description ? `<span class="livetv-nowrow__desc">${esc(cp.description)}</span>` : ""}
         <span class="livetv-nowrow__foot"><span class="livetv-now__bar" aria-hidden="true"><i style="--p:${p.toFixed(3)}"></i></span><span class="cv-tnum">${tr("reste {left}", { left: _liveLeft(cp.end - t) })}</span></span>
         ${nx && nx.title ? `<span class="livetv-nowrow__next">Ensuite <span class="cv-tnum">${_liveClock(nx.start)}</span> · ${esc(nx.title)}</span>` : ""}
       </span>
     </button>`;
  row.querySelector(".livetv-nowrow__main").addEventListener("click", () => _playLive(ch));
  row.appendChild(_liveFavBtn(ch));
  // Fiche de l'émission : regarder, enregistrer, toujours enregistrer.
  const more = document.createElement("button");
  more.type = "button"; more.className = "livetv-recbtn";
  const rr = _recFor(ch.id, cp);
  if (rr && (rr.status === "scheduled" || _recActive(rr))) more.classList.add("is-on");
  more.setAttribute("aria-label", tr("Enregistrer ou plus d’options : {title}", { title: cp.title })); more.title = "Enregistrer…";
  more.innerHTML = `<span class="livetv-recbtn__dot" aria-hidden="true"></span>`;
  more.addEventListener("click", e => { e.stopPropagation(); _recSheet(ch, cp); });
  row.appendChild(more);
  return row;
}

// Un groupe = en-tête (nom, nombre, « En direct » une seule fois) + grille remplie par lots.
function _liveGroupEl(title, chans, fav, known, rowFn) {
  rowFn = rowFn || _liveRowEl;
  const sec = document.createElement("section");
  sec.className = "livetv-group" + (fav ? " livetv-group--fav" : "") + (known ? " livetv-group--known" : "");
  const hid = "livetv-g-" + cvsHue(title + chans.length);
  sec.setAttribute("aria-labelledby", hid);
  sec.innerHTML = `<div class="cvs-section-head livetv-grouphead">
      <h2 class="cvs-section-title" id="${hid}">${esc(title)}<span class="cvs-section-count cv-tnum">${chans.length}</span></h2>
      ${fav ? "" : `<span class="cvs-live-tag"><span class="cvs-live-dot" aria-hidden="true"></span>En direct</span>`}
    </div>
    ${known ? `<p class="livetv-section-note">Les chaînes connues en tête, puis les directs classés par pays.</p>` : ""}
    <div class="${rowFn === _liveNowRowEl ? "livetv-nowlist" : "livetv-grid"}" role="list"></div>`;
  const grid = sec.querySelector("[role=list]");
  let i = 0;
  const more = () => {
    const end = Math.min(chans.length, i + _LIVE_BATCH);
    const frag = document.createDocumentFragment();
    for (; i < end; i++) frag.appendChild(rowFn(chans[i]));
    grid.appendChild(frag);
    return i < chans.length;
  };
  if (more()) {
    const sentinel = document.createElement("div");
    sentinel.className = "livetv-sentinel";
    sec.appendChild(sentinel);
    if (_liveObs) _liveObs.observe(sentinel);
    sentinel._more = () => { if (!more()) { if (_liveObs) _liveObs.unobserve(sentinel); sentinel.remove(); } };
  }
  return sec;
}

/* Trois façons de parcourir : « Chaînes » (tuiles), « En ce moment » (une émission par
   ligne) et « Guide TV » (grille chaînes × heures). Pays et recherche s'appliquent aux trois. */
let _liveMode = "list";
function _liveBindModes() {
  const tabs = document.querySelectorAll("#view-livetv [data-live-mode]");
  tabs.forEach(b => {
    if (b._cvsBound) return; b._cvsBound = true;
    b.addEventListener("click", () => { if (_liveMode !== b.dataset.liveMode) { _liveMode = b.dataset.liveMode; _renderLiveList(); } });
  });
  tabs.forEach(b => { const on = b.dataset.liveMode === _liveMode; b.classList.toggle("active", on); b.setAttribute("aria-selected", on ? "true" : "false"); });
  const list = $("livetv-list"), guide = $("livetv-guide"), recs = $("livetv-recs"), now = $("livetv-now-btn"), filters = $("livetv-filters");
  if (list) list.hidden = _liveMode === "guide" || _liveMode === "rec";
  if (guide) guide.hidden = _liveMode !== "guide";
  if (recs) recs.hidden = _liveMode !== "rec";
  if (filters) filters.hidden = _liveMode === "rec";
  if (now) {
    now.hidden = _liveMode !== "guide";
    if (!now._cvsBound) {
      now._cvsBound = true;
      now.addEventListener("click", () => {
        if (_lg.start) { _lg.start = 0; _renderLiveGuide(true).then(() => _guideScrollToNow(true, document.querySelector("#livetv-guide .cvs-epg"))); }
        else _guideScrollToNow(true, document.querySelector("#livetv-guide .cvs-epg"));
      });
    }
  }
}
function _liveMatching() {
  const match = _liveMatcher(_liveQuery);
  return c => (_liveFilter === "Tous" || CvLiveTvDirectory.country(c) === _liveFilter) && _liveLangOk(c) && match(c);
}
// Ordre commun : Mes chaînes, puis les chaînes connues, puis le reste (ordre du catalogue).
function _liveOrdered(chans) {
  const favs = _liveFavs(), sorted = CvLiveTvDirectory.sort(chans);
  return [...sorted.filter(c => favs.has(String(c.id))),
    ...sorted.filter(c => !favs.has(String(c.id)) && CvLiveTvDirectory.rank(c) < 1000),
    ...sorted.filter(c => !favs.has(String(c.id)) && CvLiveTvDirectory.rank(c) >= 1000)];
}
function _renderLiveList(force) {
  _liveBindModes();
  if (_liveMode === "guide") { _renderLiveGuide(force); return; }
  if (_liveMode === "rec") { _renderLiveRecs(force); return; }
  _renderLiveChannels();
}

function _renderLiveChannels() {
  const list = document.getElementById("livetv-list");
  if (!list) return;
  if (_liveObs) _liveObs.disconnect();
  _liveObs = ("IntersectionObserver" in window) ? new IntersectionObserver(entries => {
    entries.forEach(en => { if (en.isIntersecting && en.target._more) en.target._more(); });
  }, { root: document.getElementById("view-livetv"), rootMargin: "600px 0px" }) : null;
  const matches = _liveMatching();
  const chans = CvLiveTvDirectory.sort(_liveChannels.filter(matches));
  if (_liveMode === "now") {
    _renderLiveNow(list, chans);
    if (!_rec.data) _recLoad().then(() => { if (_liveMode === "now" && App.view === "livetv") _renderLiveChannels(); }).catch(() => {});
    return;
  }
  const official = _liveOfficialAvailable().filter(matches);
  const requested = _liveOtherRequested().filter(matches);
  list.innerHTML = "";
  if (!chans.length && !official.length && !requested.length) {
    cvsStateInto(list, _liveQuery
      ? { icon: "search", title: "Aucune chaîne trouvée", text: tr("Aucune chaîne ne correspond à « {q} ».", { q: _liveQuery }) }
      : { icon: "live", title: "Aucun direct disponible pour le moment", text: _liveSummary.checking || _liveSummary.refreshing ? "Les flux sont en cours de vérification. Cette liste se met à jour automatiquement." : "Les chaînes indisponibles sont retirées de la liste. Réessayez plus tard ou changez de pays." });
    return;
  }
  // Each direct appears once: favourites, well-known channels, then country groups.
  const favs = _liveFavs();
  const mine = chans.filter(c => favs.has(String(c.id)));
  if (mine.length) list.appendChild(_liveGroupEl("Mes chaînes", mine, true));
  const used = new Set(mine.map(c => String(c.id)));
  const known = chans.filter(c => !used.has(String(c.id)) && CvLiveTvDirectory.rank(c) < 1000);
  if (known.length) {
    list.appendChild(_liveGroupEl("Chaînes connues", known, false, true));
    known.forEach(c => used.add(String(c.id)));
  }
  if (official.length) list.appendChild(_liveOfficialEl(official));
  const byGroup = {};
  chans.filter(c => !used.has(String(c.id))).forEach(c => { const g = CvLiveTvDirectory.country(c); (byGroup[g] = byGroup[g] || []).push(c); });
  Object.keys(byGroup).sort(CvLiveTvDirectory.compareCountries).forEach(g => list.appendChild(_liveGroupEl(g, byGroup[g], false)));
  if (requested.length) list.appendChild(_liveRequestedEl(requested));
  // Lot suivant sans attendre le défilement si l'écran n'est pas rempli
  if (!_liveObs) list.querySelectorAll(".livetv-sentinel").forEach(s => { while (s.isConnected && s._more) s._more(); });
}

function _renderLiveNow(list, chans) {
  const t = Date.now() / 1000;
  const on = chans.filter(c => c.current_program && c.current_program.title && c.current_program.end > t);
  list.innerHTML = "";
  if (!on.length) {
    cvsStateInto(list, _liveQuery
      ? { icon: "search", title: "Aucune émission trouvée", text: tr("Aucune chaîne avec un programme connu ne correspond à « {q} ».", { q: _liveQuery }) }
      : { icon: "live", title: "Programmes en cours de chargement", text: "Le guide des émissions se télécharge en arrière-plan. Reviens dans une minute." });
    return;
  }
  const note = document.createElement("p");
  note.className = "livetv-section-note livetv-now-note";
  note.textContent = tr("Ce qui joue maintenant sur {n} chaînes. Les autres n’ont pas encore de guide des émissions.", { n: on.length.toLocaleString(cvI18n.loc("fr-FR")) });
  list.appendChild(note);
  const favs = _liveFavs();
  const mine = on.filter(c => favs.has(String(c.id)));
  if (mine.length) list.appendChild(_liveGroupEl("Mes chaînes", mine, true, false, _liveNowRowEl));
  const rest = on.filter(c => !favs.has(String(c.id)));
  const known = rest.filter(c => CvLiveTvDirectory.rank(c) < 1000);
  if (known.length) list.appendChild(_liveGroupEl("Chaînes connues", known, false, false, _liveNowRowEl));
  const byGroup = {};
  rest.filter(c => CvLiveTvDirectory.rank(c) >= 1000).forEach(c => { const g = CvLiveTvDirectory.country(c); (byGroup[g] = byGroup[g] || []).push(c); });
  Object.keys(byGroup).sort(CvLiveTvDirectory.compareCountries).forEach(g => list.appendChild(_liveGroupEl(g, byGroup[g], false, false, _liveNowRowEl)));
  if (!_liveObs) list.querySelectorAll(".livetv-sentinel").forEach(s => { while (s.isConnected && s._more) s._more(); });
}

/* Guide TV de la TV en direct : même grille que le Canal TV (classes cvs-epg, D-pad
   compris). Seules les chaînes dont le guide est connu y figurent ; 150 lignes à la fois. */
const _LIVE_GUIDE_ROWS = 150;
let _lg = { key: "", at: 0, limit: _LIVE_GUIDE_ROWS, seq: 0, tick: 0, start: 0 };
const _LIVE_GUIDE_SPAN = 5 * 3600;          // largeur de la grille
const _LIVE_GUIDE_AHEAD = 72 * 3600;        // le serveur garde ~3 jours
function _liveDayLabel(sec) {
  const d = new Date(sec * 1000), n = new Date();
  const diff = Math.round((new Date(d.getFullYear(), d.getMonth(), d.getDate()) - new Date(n.getFullYear(), n.getMonth(), n.getDate())) / 864e5);
  if (diff === 0) return tr("Aujourd’hui");
  if (diff === 1) return tr("Demain");
  if (diff === -1) return tr("Hier");
  if (window.cvI18n?.isEn) return d.toLocaleDateString("en-US", { weekday: "long", month: "short", day: "numeric" });
  const s = d.toLocaleDateString(cvI18n.loc("fr-CA"), { weekday: "long", day: "numeric" });
  return s.charAt(0).toUpperCase() + s.slice(1);
}
function _liveAt(dayOffset, hour) {
  const n = new Date();
  return Math.floor(new Date(n.getFullYear(), n.getMonth(), n.getDate() + dayOffset, hour).getTime() / 1000);
}
// Barre « Quand » du guide : ◀ 3 h · Maintenant · Ce soir · Demain matin · Demain soir · J+2 soir · 3 h ▶
function _liveGuideWhenHtml(t0, nowStart) {
  const n = new Date();
  const opts = [["now", "Maintenant"]];
  if (n.getHours() < 22) opts.push([_liveAt(0, 20), "Ce soir"]);
  opts.push([_liveAt(1, 8), "Demain matin"], [_liveAt(1, 20), "Demain soir"], [_liveAt(2, 20), window.cvI18n?.isEn
    ? tr("{day} soir", { day: new Date(_liveAt(2, 20) * 1000).toLocaleDateString("en-US", { weekday: "long" }) })
    : `${_liveDayLabel(_liveAt(2, 20)).split(" ")[0]} soir`]);
  const sel = v => (v === "now" ? !_lg.start : _lg.start === Math.floor((v - 1800) / 1800) * 1800);
  return `<div class="livetv-guide__when" role="toolbar" aria-label="Choisir le moment">
      <button type="button" class="cv-btn cv-btn--ghost cv-btn--sm" data-shift="-3" ${t0 <= nowStart ? "disabled" : ""} aria-label="3 heures plus tôt">◀ 3 h</button>
      <span class="livetv-guide__day">${esc(_liveDayLabel(t0 + 1800))}</span>
      ${opts.map(([v, label]) => `<button type="button" class="cv-chip${sel(v) ? " is-on" : ""}" data-when="${v}" aria-pressed="${sel(v)}"><span>${esc(label)}</span></button>`).join("")}
      <button type="button" class="cv-btn cv-btn--ghost cv-btn--sm" data-shift="3" aria-label="3 heures plus tard">3 h ▶</button>
    </div>`;
}
async function _renderLiveGuide(force) {
  const wrap = $("livetv-guide"); if (!wrap) return;
  const cands = _liveOrdered(_liveChannels.filter(_liveMatching()))
    .filter(c => (c.current_program && c.current_program.title) || (c.next_program && c.next_program.title));
  const key = `${_liveFilter}|${_liveLang}|${_liveQuery}|${_lg.limit}|${_lg.start}|${[..._liveFavs()].join(",")}|${_rec.rev}`;
  if (!force && key === _lg.key && Date.now() - _lg.at < 300000 && wrap.querySelector(".cvs-epg")) return;
  const seq = ++_lg.seq;
  if (!cands.length) {
    _lg.key = key; _lg.at = Date.now();
    cvsStateInto(wrap, _liveQuery
      ? { icon: "search", title: "Aucune chaîne trouvée", text: `Aucune chaîne avec un guide ne correspond à « ${_liveQuery} ».` }
      : { icon: "live", title: "Guide en cours de chargement", text: "Les programmes se téléchargent en arrière-plan. Reviens dans une minute." });
    return;
  }
  if (!wrap.querySelector(".cvs-epg")) wrap.innerHTML = cvsSkeleton("rows", 6);
  try { await _recLoad(); } catch (_) {}            // points rouges des émissions enregistrées
  if (seq !== _lg.seq) return;
  const shown = cands.slice(0, _lg.limit);
  const now = Math.floor(Date.now() / 1000);
  const nowStart = Math.floor((now - 1800) / 1800) * 1800;
  const t0 = _lg.start || nowStart, t1 = t0 + _LIVE_GUIDE_SPAN;
  const programs = {};
  try {
    for (let i = 0; i < shown.length; i += 100) {
      const ids = shown.slice(i, i + 100).map(c => String(c.id)).join(",");
      const d = await API.get(`/api/livetv/guide?start=${t0}&hours=${_LIVE_GUIDE_SPAN / 3600}&ids=${encodeURIComponent(ids)}`);
      Object.assign(programs, (d && d.programs) || {});
      if (seq !== _lg.seq) return;
    }
  } catch (e) {
    if (seq !== _lg.seq || _liveMode !== "guide") return;
    cvsStateInto(wrap, { kind: "error", title: "Guide indisponible", text: "Les émissions n’ont pas pu être chargées.", action: "Réessayer", admin: String(e && e.message || e) }, () => _renderLiveGuide(true));
    return;
  }
  if (seq !== _lg.seq || _liveMode !== "guide" || App.view !== "livetv") return;
  const rowsData = shown.map(c => ({ c, progs: (programs[String(c.id)] || []).filter(p => p.end > t0 && p.start < t1) })).filter(r => r.progs.length);
  _lg.key = key; _lg.at = Date.now();
  const span = Math.ceil((t1 - t0) / 60), min = s => (s - t0) / 60;
  const ticks = [];
  for (let t = t0; t < t1; t += 1800) ticks.push(`<span class="cvs-epg__tick cv-tnum" style="--s:${min(t)}">${_liveClock(t)}</span>`);
  const favs = _liveFavs();
  const rows = rowsData.map(({ c, progs }, ri) => {
    const blocks = progs.map((p, pi) => {
      const s = Math.max(min(p.start), 0), e = Math.min(min(p.end), span);
      const isNow = p.start <= now && now < p.end, past = p.end <= now;
      const when = `${_liveClock(p.start)} – ${_liveClock(p.end)}`;
      const rec = _recFor(c.id, p), recOn = rec && (rec.status === "scheduled" || _recActive(rec));
      const label = `${c.name}, ${p.title}, ${when}${isNow ? tr(", en cours, reste {left}", { left: _liveLeft(p.end - now) }) : ""}${recOn ? tr(rec.status === "scheduled" ? ", enregistrement prévu" : ", en cours d’enregistrement") : ""}`;
      // vignette de l'émission quand la case est assez large (≥ 40 min à l'écran)
      const pic = p.image && e - s >= 40
        ? `<img class="livetv-guide__pimg" src="${esc(p.image)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onerror="this.remove()">` : "";
      return `<button type="button" class="cvs-epg__prog${isNow ? " is-now" : ""}${past ? " is-past" : ""}${pic ? " has-pic" : ""}${recOn ? " is-rec" : ""}" role="gridcell"
          style="--s:${s.toFixed(2)};--d:${(e - s).toFixed(2)}${isNow ? `;--p:${((now - p.start) / Math.max(1, p.end - p.start)).toFixed(3)}` : ""}"
          data-r="${ri}" data-i="${pi}" aria-label="${esc(label)}" title="${esc(p.title)} · ${when}${p.description ? "\n" + esc(p.description) : ""}">
        <span class="cvs-epg__ptitle" data-no-tr>${recOn ? `<span class="livetv-rec-dot" aria-hidden="true"></span>` : ""}${esc(p.title)}</span>
        <span class="cvs-epg__ptime cv-tnum">${isNow ? tr("reste {left}", { left: _liveLeft(p.end - now) }) : when}</span>${pic}
      </button>`;
    }).join("");
    return `<div class="cvs-epg__row" role="row">
      <div class="cvs-epg__chan livetv-guide__chan" role="rowheader">
        <button type="button" class="livetv-guide__zap" data-r="${ri}" aria-label="${tr("Regarder {name} en direct", { name: esc(c.name) })}" title="${tr("Regarder {name}", { name: esc(c.name) })}">
          ${_liveLogoHtml(c)}<span class="cvs-epg__chan-name" data-no-tr>${favs.has(String(c.id)) ? `<span class="livetv-guide__star" aria-label="${tr("Mes chaînes")}">★</span> ` : ""}${esc(c.name)}</span>
        </button>
      </div>
      <div class="cvs-epg__track">${blocks}</div>
    </div>`;
  }).join("");
  const more = cands.length > shown.length
    ? `<div class="livetv-guide__more"><button type="button" class="cv-btn cv-btn--secondary cv-btn--sm" data-more>${tr("Afficher {n} chaînes de plus ({m} restantes)", { n: Math.min(_LIVE_GUIDE_ROWS, cands.length - shown.length), m: cands.length - shown.length })}</button></div>` : "";
  const sameWindow = _lg.shownStart === t0;
  const keepLeft = sameWindow ? wrap.querySelector(".cvs-epg")?.scrollLeft : null;
  _lg.shownStart = t0;
  const nowIn = now >= t0 && now < t1;
  const empty = rowsData.length ? "" : `<p class="livetv-section-note">Aucune émission connue sur cette plage pour ces chaînes.</p>`;
  wrap.innerHTML = _liveGuideWhenHtml(t0, nowStart) + empty + `<div class="cvs-epg" role="grid" aria-label="${tr("Guide des émissions, {n} chaînes", { n: rowsData.length })}" style="--cvs-epg-span:${span}">
    <div class="cvs-epg__inner">
      <div class="cvs-epg__ruler" role="row">
        <div class="cvs-epg__corner" role="columnheader">${esc(_liveDayLabel(t0 + 1800))}</div>
        <div class="cvs-epg__times" aria-hidden="true">${ticks.join("")}${nowIn ? `<span class="cvs-epg__now-tag" style="--s:${min(now).toFixed(2)}">Maintenant</span>` : ""}</div>
      </div>
      ${rows}
      ${nowIn ? `<div class="cvs-epg__now" style="--s:${min(now).toFixed(2)}" aria-hidden="true"></div>` : ""}
    </div>
  </div>${more}`;
  const box = wrap.querySelector(".cvs-epg");
  _epgBindNav(box);
  wrap.querySelectorAll(".livetv-guide__when [data-when]").forEach(b => b.addEventListener("click", () => {
    const v = b.dataset.when;
    _lg.start = v === "now" ? 0 : Math.max(nowStart, Math.floor((+v - 1800) / 1800) * 1800);
    _renderLiveGuide(true);
  }));
  wrap.querySelectorAll(".livetv-guide__when [data-shift]").forEach(b => b.addEventListener("click", () => {
    const next = t0 + (+b.dataset.shift) * 3600;
    _lg.start = next <= nowStart ? 0 : Math.min(next, nowStart + _LIVE_GUIDE_AHEAD - _LIVE_GUIDE_SPAN);
    _renderLiveGuide(true);
  }));
  box.addEventListener("click", e => {
    const zap = e.target.closest(".livetv-guide__zap");
    if (zap) { const r = rowsData[+zap.dataset.r]; if (r) _playLive(r.c); return; }
    const b = e.target.closest(".cvs-epg__prog"); if (!b) return;
    const r = rowsData[+b.dataset.r], p = r && r.progs[+b.dataset.i]; if (!p) return;
    _recSheet(r.c, p);                     // regarder / enregistrer / toujours enregistrer / annuler
  });
  wrap.querySelector("[data-more]")?.addEventListener("click", () => { _lg.limit += _LIVE_GUIDE_ROWS; _renderLiveGuide(true); });
  if (keepLeft != null) box.scrollLeft = keepLeft; else if (nowIn) _guideScrollToNow(false, box); else box.scrollLeft = 0;
  // La ligne MAINTENANT avance chaque minute ; la grille se recharge toutes les 10 min.
  clearInterval(_lg.tick);
  let n = 0;
  _lg.tick = setInterval(() => {
    if (App.view !== "livetv" || _liveMode !== "guide" || !box.isConnected) { clearInterval(_lg.tick); return; }
    if (++n >= 10) { clearInterval(_lg.tick); _renderLiveGuide(true); return; }
    const s = min(Date.now() / 1000).toFixed(2);
    box.querySelectorAll(".cvs-epg__now, .cvs-epg__now-tag").forEach(el => el.style.setProperty("--s", s));
  }, 60000);
}

/* Accueil : « Mes chaînes » — toutes les chaînes en favori (aucune limite), avec ce qui
   joue maintenant. Masqué tant qu'aucune chaîne n'est en favori. */
let _homeLiveTick = 0;
async function _renderHomeLive() {
  const box = $("home-livetv"); if (!box) return;
  if (window.CvLibraries && CvLibraries.denied("livetv")) { box.hidden = true; box.innerHTML = ""; return; }
  _renderHomeRecs();
  try { await _loadLiveFavs(); } catch (_) {}
  const favs = _liveFavs();
  if (!favs.size) { box.hidden = true; box.innerHTML = ""; return; }
  let chans = [];
  try { chans = await _liveLoad(); } catch (_) { return; }
  const mine = CvLiveTvDirectory.sort(chans.filter(c => favs.has(String(c.id))));
  if (!mine.length) { box.hidden = true; box.innerHTML = ""; return; }
  box.hidden = false;
  const next = document.createElement("div");
  next.innerHTML = `<div class="cvs-section-head">
      <h2 class="cvs-section-title" id="home-livetv-h">Mes chaînes<span class="cvs-live-tag"><span class="cvs-live-dot" aria-hidden="true"></span>En direct</span></h2>
      <button type="button" class="cvs-more-link" data-guide>Guide TV${_CVS_IC.chevron}</button>
    </div>
    <div class="livetv-grid livetv-grid--row" role="list"></div>`;
  const row = next.querySelector(".livetv-grid");
  mine.forEach(ch => row.appendChild(_liveRowEl(ch)));
  next.querySelector("[data-guide]").addEventListener("click", () => { _liveMode = "guide"; setView("livetv"); });
  _cvSwapIfChanged(box, next);
  if (!_homeLiveTick) _homeLiveTick = setInterval(() => {
    if (App.view === "home" && !document.hidden && !$("home-livetv")?.hidden) _renderHomeLive();
  }, 60000);
}

function _liveOfficialEl(channels) {
  const section = document.createElement("section"); section.className = "livetv-group livetv-official";
  section.setAttribute("aria-labelledby", "livetv-official-h");
  section.innerHTML = `<div class="cvs-section-head livetv-grouphead"><h2 class="cvs-section-title" id="livetv-official-h">Sur les plateformes officielles</h2></div>
    <p class="livetv-section-note">Les lecteurs des diffuseurs s’ouvrent dans CinéVault. Un compte gratuit ou une présence dans le pays peut être nécessaire ; les accès à vérifier restent indiqués.</p><div class="livetv-official__grid" role="list"></div>`;
  const grid = section.querySelector(".livetv-official__grid");
  channels.forEach(ch => {
    const url = CvLiveTvDirectory.safeUrl(ch.official_url); if (!url) return;
    const card = document.createElement("div"); card.className = "livetv-official__item"; card.setAttribute("role", "listitem");
    const panel = document.createElement("div"); panel.className = "livetv-official__link";
    panel.innerHTML = `<span class="livetv-official__top"><span class="livetv-logo">${ch.logo ? `<img src="${esc(ch.logo)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onerror="this.nextElementSibling.hidden=false;this.remove()"><span class="livetv-logo-ph" hidden>${esc(cvsInitials(ch.name))}</span>` : `<span class="livetv-logo-ph">${esc(cvsInitials(ch.name))}</span>`}</span><span class="livetv-official__external" aria-hidden="true">↗</span></span>
      <span class="livetv-name" data-no-tr>${esc(ch.name)}</span><span class="livetv-tile__country">${esc(CvLiveTvDirectory.country(ch))}</span>
      <span class="livetv-official__access">${esc(ch.access_label || "Selon la plateforme")}</span><div class="cv-official-card-actions"></div>`;
    const actions = panel.querySelector(".cv-official-card-actions");
    if (window.CvOfficialTvPlayer?.canOpen(ch)) {
      const play = document.createElement("button"); play.type = "button"; play.className = "cv-official-card-play";
      play.textContent = "▷ Ouvrir ici"; play.setAttribute("aria-label", tr("Ouvrir le lecteur officiel de {name}", { name: ch.name }));
      play.addEventListener("click", () => CvOfficialTvPlayer.open(ch, play)); actions.appendChild(play);
    } else {
      const info = document.createElement("button"); info.type = "button"; info.className = "livetv-official__info";
      info.textContent = "Accès à vérifier";
      info.addEventListener("click", () => _liveExplainOfficial(ch)); actions.appendChild(info);
    }
    card.appendChild(panel); grid.appendChild(card);
  });
  return section;
}

function _liveExplainOfficial(ch) {
  toast(tr("{name} : {access}. Le lecteur officiel n’est pas disponible dans cette version de l’application.", { name: ch.name, access: ch.access_label || tr("accès à vérifier") }));
}
function _liveRequestedNotice(ch) {
  const detail = tr(ch.section === "subscription" ? "Un abonnement auprès du diffuseur ou d’un fournisseur TV est nécessaire. Aucun abonnement TV n’est connecté."
    : ch.section === "archive" ? "Aucun direct actuel n’est proposé sous ce nom."
    : ch.status === "free_direct" ? "Ce direct est masqué tant que sa disponibilité n’est pas confirmée."
    : "Aucun direct gratuit n’a été confirmé pour ce service.");
  return tr("{name} : {label}. {detail}", { name: ch.name, label: ch.label, detail });
}
function _liveRequestedEl(channels) {
  const details = document.createElement("details"); details.className = "livetv-requested";
  details.open = !!_liveQuery || _liveRequestedOpen;
  details.innerHTML = `<summary><span>Autres chaînes de ta liste</span><span class="cvs-section-count cv-tnum">${channels.length}</span></summary>
    <p class="livetv-section-note">Sans abonnement TV, les chaînes payantes restent indiquées ici. Les anciennes marques ne sont pas proposées en direct.</p>`;
  details.addEventListener("toggle", () => { if (details.isConnected && !_liveQuery) _liveRequestedOpen = details.open; });
  [["subscription", "Abonnement nécessaire"], ["archive", "Anciennes ou indisponibles"], ["verify", "Accès à vérifier"]].forEach(([key, title]) => {
    const rows = channels.filter(ch => ch.section === key); if (!rows.length) return;
    const group = document.createElement("section"); group.className = "livetv-requested__group";
    group.innerHTML = `<h3>${esc(title)}<span class="cvs-section-count cv-tnum">${rows.length}</span></h3>
      <ul>${rows.map(ch => `<li><span class="livetv-requested__name" data-no-tr>${esc(ch.name)}</span><span class="livetv-requested__state">${esc(ch.label)}</span></li>`).join("")}</ul>`;
    details.appendChild(group);
  });
  return details;
}

function _playLive(ch) {
  // Utilise le LECTEUR CUSTOM (comme films/séries), en mode live HLS.
  const url = API.liveTvStreamUrl(ch.id); _livePlaying = { id: ch.id, url };
  Player.open(null, tr("{name} — En direct", { name: ch.name }), 0, null, url);
}

/* ══ Enregistrements TV (magnétoscope du serveur) ══════════════════════════════
   GET/POST /api/livetv/recordings, DELETE …/recordings/<id> et …/rules/<id>,
   POST …/<id>/progress. Les refus (limites, espace) arrivent en 409 avec un
   message en français, affiché tel quel. */
const _rec = { data: null, at: 0, loading: null, rev: 0, poll: 0, watch: null };
function _recAccept(d) {
  if (d && Array.isArray(d.recordings)) { _rec.data = d; _rec.at = Date.now(); _rec.rev++; }
  return _rec.data;
}
function _recLoad(force) {
  if (!force && _rec.data && Date.now() - _rec.at < 20000) return Promise.resolve(_rec.data);
  if (!_rec.loading) _rec.loading = API.get("/api/livetv/recordings").then(_recAccept).finally(() => { _rec.loading = null; });
  return _rec.loading;
}
async function _recFetch(method, path, body) {
  const r = await fetch(API.BASE + path, { method, headers: API._headers(), body: body ? JSON.stringify(body) : undefined });
  let j = null;
  try { j = await r.json(); } catch (_) {}
  if (!r.ok || (j && j.ok === false)) throw new Error((j && j.error) || tr(r.status === 401 ? "Connecte-toi pour enregistrer." : "Le serveur n’a pas pu faire ça. Réessaie."));
  _recAccept(j);
  return j || {};
}
function _recAfterChange() {
  if (App.view === "livetv") {
    if (_liveMode === "rec") _renderLiveRecs();
    else if (_liveMode === "guide") _renderLiveGuide(true);
    else _renderLiveList();
  }
  _renderHomeRecs();
}
const _recActive = r => r.status === "recording" || r.status === "processing";
// Un enregistrement correspond-il à cette émission (même chaîne, même créneau) ?
function _recFor(cid, p) {
  const list = _rec.data?.recordings; if (!list || !p) return null;
  cid = String(cid);
  const rank = { recording: 0, processing: 1, scheduled: 2, done: 3 };
  return list.filter(r => r.cid === cid && r.status in rank && r.start < p.end && r.end > p.start
    && (Math.abs(r.start - p.start) <= 600 || r.title === p.title))
    .sort((a, b) => rank[a.status] - rank[b.status])[0] || null;
}
function _recRuleFor(cid, title) {
  const t = String(title || "").trim().toLowerCase();
  return (_rec.data?.rules || []).find(x => x.cid === String(cid) && String(x.title || "").trim().toLowerCase() === t) || null;
}
function _recBytes(n) {
  n = Number(n) || 0;
  if (window.cvI18n?.isEn) {
    if (n >= 1e12) return (n / 1e12).toLocaleString("en-US", { maximumFractionDigits: 1 }) + " TB";
    if (n >= 1e9) return (n / 1e9).toLocaleString("en-US", { maximumFractionDigits: 1 }) + " GB";
    if (n >= 1e6) return Math.round(n / 1e6).toLocaleString("en-US") + " MB";
    return Math.max(1, Math.round(n / 1e3)).toLocaleString("en-US") + " kB";
  }
  if (n >= 1e12) return (n / 1e12).toLocaleString(cvI18n.loc("fr-FR"), { maximumFractionDigits: 1 }) + " To";
  if (n >= 1e9) return (n / 1e9).toLocaleString(cvI18n.loc("fr-FR"), { maximumFractionDigits: 1 }) + " Go";
  if (n >= 1e6) return Math.round(n / 1e6).toLocaleString(cvI18n.loc("fr-FR")) + " Mo";
  return Math.max(1, Math.round(n / 1e3)).toLocaleString(cvI18n.loc("fr-FR")) + " ko";
}
function _recDur(sec) {
  const m = Math.max(1, Math.round(sec / 60));
  if (m >= 60 && window.cvI18n?.isEn) return `${Math.floor(m / 60)}h${m % 60 ? " " + (m % 60) + "m" : ""}`;
  return m >= 60 ? `${Math.floor(m / 60)} h${m % 60 ? " " + String(m % 60).padStart(2, "0") : ""}` : `${m} min`;
}
function _recPos(sec) {
  sec = Math.max(0, Math.floor(sec || 0));
  const h = Math.floor(sec / 3600), m = Math.floor(sec % 3600 / 60), s = sec % 60;
  return h ? `${h}:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}` : `${m}:${String(s).padStart(2, "0")}`;
}
function _recWhen(r) { const k = t => _liveClock(t).replace(/ /g, "\u00a0"); return `${_liveDayLabel(r.start)} · ${k(r.start)}\u00a0– ${k(r.end)}`; }
function _recThumb(r, cls) {
  const logo = r.logo ? `<img src="${esc(r.logo)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onerror="this.nextElementSibling.hidden=false;this.remove()"><span class="livetv-logo-ph" hidden>${esc(cvsInitials(r.channel || "TV"))}</span>`
    : `<span class="livetv-logo-ph">${esc(cvsInitials(r.channel || "TV"))}</span>`;
  return `<span class="livetv-art ${cls || ""}${r.image ? "" : " is-broken"}">
      ${r.image ? `<img class="livetv-art__img" src="${esc(r.image)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onerror="this.closest('.livetv-art').classList.add('is-broken');this.remove()">` : ""}
      <span class="livetv-logo">${logo}</span>
    </span>`;
}

/* Lecture d'un enregistrement : lecteur habituel (mp4, ou HLS pendant la capture),
   reprise à la position gardée, position renvoyée au serveur toutes les 15 s. */
function _recPlay(r, fromStart) {
  if (!r || !r.play) { toast("Cet enregistrement n’est pas encore lisible.", "error"); return; }
  const len = Math.max(0, r.end - r.start);
  const pos = !fromStart && r.position > 15 && (!len || r.position < Math.max(len - 60, len * 0.9)) ? r.position : 0;
  Player.open(null, `${r.title} — ${r.channel}`, pos, null, null, API.withTk(r.play));
  const snap0 = Player.theaterSnapshot?.();
  clearInterval(_rec.watch?.timer);
  const w = _rec.watch = { id: r.id, session: snap0?.session, last: pos, sent: pos, timer: 0 };
  const send = p => {
    if (!(p >= 0) || Math.abs(p - w.sent) < 5) return;
    w.sent = p;
    const it = _rec.data?.recordings?.find(x => x.id === w.id); if (it) it.position = p;
    API.post(`/api/livetv/recordings/${encodeURIComponent(w.id)}/progress`, { position: Math.round(p) }).catch(() => {});
  };
  w.timer = setInterval(() => {
    const s = Player.theaterSnapshot?.();
    if (!s || !s.active || (w.session != null && s.session !== w.session)) {
      clearInterval(w.timer); if (_rec.watch === w) _rec.watch = null;
      send(w.last); _renderHomeRecs(); if (App.view === "livetv" && _liveMode === "rec") _renderLiveRecs();
      return;
    }
    if (w.session == null) w.session = s.session;
    if (s.position > 0) w.last = s.position;
    if (s.duration > 0 && s.position > s.duration - 20) w.last = 0;   // vu jusqu'au bout : on repart du début
    if (Date.now() % 15000 < 1000 || Math.abs(w.last - w.sent) > 60) send(w.last);
  }, 1000);
}

/* Fiche d'une émission (Guide TV, En ce moment) : regarder, enregistrer, toujours
   enregistrer, annuler. Clavier/télécommande : focus piégé, Échap ferme. */
function _recSheet(ch, p) {
  if (!ch || !p) return;
  const prev = document.activeElement;
  const veil = document.createElement("div");
  veil.className = "cv-veil cvs-dialog-veil livetv-recsheet-veil";
  document.body.appendChild(veil);
  document.body.classList.add("cv-modal-open");
  let done = false;
  const close = () => {
    if (done) return; done = true;
    document.removeEventListener("keydown", onKey, true);
    veil.remove();
    if (!document.querySelector(".cvs-dialog-veil")) document.body.classList.remove("cv-modal-open");
    try { if (prev && prev.isConnected && prev.focus) prev.focus({ preventScroll: true }); } catch (_) {}
  };
  function onKey(e) {
    const layers = document.querySelectorAll(".cvs-dialog-veil");
    if (layers[layers.length - 1] !== veil) return;
    if (e.key === "Escape" || e.key === "BrowserBack" || e.key === "GoBack") { e.preventDefault(); e.stopPropagation(); close(); return; }
    const f = [...veil.querySelectorAll("button:not([disabled])")];
    if (!f.length) return;
    if (e.key === "Tab") {
      const i = f.indexOf(document.activeElement);
      e.preventDefault(); f[(i + (e.shiftKey ? -1 : 1) + f.length) % f.length].focus();
    } else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      const i = f.indexOf(document.activeElement);
      e.preventDefault(); e.stopPropagation();
      f[Math.max(0, Math.min(f.length - 1, i + (e.key === "ArrowDown" ? 1 : -1)))].focus();
    }
  }
  document.addEventListener("keydown", onKey, true);
  veil.addEventListener("mousedown", e => { if (e.target === veil) close(); });

  const paint = (busy, focusAct) => {
    const t = Date.now() / 1000, isNow = p.start <= t && t < p.end, past = p.end <= t;
    const d = _rec.data, ok = !!(d && d.available !== false);
    const rec = _recFor(ch.id, p), rule = _recRuleFor(ch.id, p.title);
    const state = rec ? (rec.status === "recording" ? `<span class="livetv-recbadge is-live"><span class="livetv-rec-dot" aria-hidden="true"></span>Enregistrement en cours</span>`
      : rec.status === "scheduled" ? `<span class="livetv-recbadge"><span class="livetv-rec-dot" aria-hidden="true"></span>Enregistrement prévu</span>`
      : rec.status === "done" ? `<span class="livetv-recbadge is-done">Enregistré</span>` : "") : "";
    const acts = [];
    if (isNow) acts.push(["watch", "Regarder", "accent"]);
    if (ok && !past) {
      if (rec && (rec.status === "scheduled" || rec.status === "recording"))
        acts.push(["cancel", rec.status === "recording" ? "Arrêter l’enregistrement" : "Annuler l’enregistrement", "secondary"]);
      else if (!rec) acts.push(["record", isNow ? "Enregistrer la suite" : (window.cvI18n?.isEn ? "Record" : "Enregistrer"), isNow ? "secondary" : "accent"]);   // « Enregistrer » (TV) = Record, pas Save
      acts.push(rule ? ["unseries", "Ne plus enregistrer cette émission", "ghost"] : ["series", "Toujours enregistrer cette émission", "secondary"]);
    }
    if (rec && rec.status === "done") acts.push(["play", "Lire l’enregistrement", "secondary"]);
    acts.push(["close", "Fermer", "ghost"]);
    const note = !d ? "" : !ok ? `<p class="livetv-recsheet__note">L’enregistrement n’est pas disponible sur ce serveur.</p>`
      : rule ? `<p class="livetv-recsheet__note">${tr("Chaque diffusion de « {title} » sur {channel} est enregistrée automatiquement.", { title: esc(rule.title), channel: esc(ch.name) })}</p>`
      : isNow && !rec ? `<p class="livetv-recsheet__note">« Enregistrer la suite » commence maintenant et s’arrête à la fin de l’émission.</p>` : "";
    const again = !!veil.firstElementChild;
    veil.innerHTML = `<div class="cv-dialog livetv-recsheet${again ? " is-again" : ""}" role="dialog" aria-modal="true" aria-labelledby="lrs-t" aria-describedby="lrs-w"${busy ? ' aria-busy="true"' : ""}>
        ${p.image ? `<div class="livetv-recsheet__pic"><img src="${esc(p.image)}" alt="" decoding="async" referrerpolicy="no-referrer" onerror="this.parentNode.remove()"></div>` : ""}
        <div class="livetv-recsheet__chan">${_liveLogoHtml(ch)}<span data-no-tr>${esc(ch.name)}</span>${state}</div>
        <h2 class="cv-dialog__title livetv-recsheet__title" id="lrs-t" data-no-tr>${esc(p.title)}</h2>
        <p class="livetv-recsheet__when cv-tnum" id="lrs-w">${esc(_liveDayLabel(p.start))} · ${_liveClock(p.start)} – ${_liveClock(p.end)} · ${_recDur(p.end - p.start)}${isNow ? tr(" · reste {left}", { left: _liveLeft(p.end - t) }) : past ? tr(" · terminé") : ""}</p>
        ${p.description ? `<p class="cv-dialog__body livetv-recsheet__desc">${esc(p.description)}</p>` : ""}
        ${note}
        <div class="livetv-recsheet__actions">${acts.map(([k, label, kind]) =>
          `<button type="button" class="cv-btn cv-btn--${kind}" data-act="${k}"${busy ? " disabled" : ""}>${esc(label)}</button>`).join("")}</div>
      </div>`;
    const target = (focusAct && veil.querySelector(`[data-act="${focusAct}"]`)) || veil.querySelector(".livetv-recsheet__actions button");
    requestAnimationFrame(() => target?.focus({ preventScroll: true }));
  };
  const run = async act => {
    if (act === "close") { close(); return; }
    if (act === "watch") { close(); _playLive(ch); return; }
    const rec = _recFor(ch.id, p), rule = _recRuleFor(ch.id, p.title);
    if (act === "play") { close(); _recPlay(rec); return; }
    paint(true);
    try {
      if (act === "record") {
        await _recFetch("POST", "/api/livetv/recordings", { channel: String(ch.id), start: p.start, end: p.end, title: p.title, description: p.description || "", image: p.image || "" });
        toast(tr("« {title} » sera enregistré.", { title: p.title }), "success");
      } else if (act === "series") {
        await _recFetch("POST", "/api/livetv/recordings", { channel: String(ch.id), title: p.title, series: true, start: p.start, end: p.end, description: p.description || "", image: p.image || "" });
        toast(tr("Chaque diffusion de « {title} » sera enregistrée.", { title: p.title }), "success");
      } else if (act === "cancel" && rec) {
        const live = rec.status === "recording";
        await _recFetch("DELETE", `/api/livetv/recordings/${encodeURIComponent(rec.id)}`);
        toast(live ? "Enregistrement arrêté. Ce qui a été capté est gardé." : "Enregistrement annulé.", "success");
      } else if (act === "unseries" && rule) {
        await _recFetch("DELETE", `/api/livetv/recordings/rules/${encodeURIComponent(rule.id)}`);
        toast(tr("« {title} » n’est plus suivie.", { title: rule.title }), "success");
      }
    } catch (e) {
      toast(String(e && e.message || e), "error");
    }
    if (done) return;
    paint(false, act === "record" ? "cancel" : act === "cancel" ? "record" : act === "series" ? "unseries" : act === "unseries" ? "series" : "");
    _recAfterChange();
  };
  veil.addEventListener("click", e => { const b = e.target.closest("[data-act]"); if (b && !b.disabled) run(b.dataset.act); });
  paint(!_rec.data);
  if (!_rec.data || Date.now() - _rec.at > 20000) _recLoad(true).then(() => { if (!done) paint(false); }).catch(() => { if (!done) paint(false); });
}

/* Onglet « Enregistrements » : en cours, à venir, émissions suivies, terminés. */
function _recCardEl(r) {
  const el = document.createElement("div");
  el.className = "livetv-reccard" + (r.status === "failed" ? " is-failed" : "");
  el.setAttribute("role", "listitem");
  const len = Math.max(1, r.end - r.start), p = Math.min(1, Math.max(0, (r.position || 0) / len));
  const meta = [r.channel, `${_liveDayLabel(r.start)} ${_liveClock(r.start)}`, _recDur(len), r.size ? _recBytes(r.size) : ""].filter(Boolean).join(" · ");
  el.innerHTML = `<button type="button" class="livetv-reccard__main" ${r.play ? "" : "disabled"} aria-label="${esc(r.status === "failed" ? tr("{title}, échec", { title: r.title }) : tr("Lire {title}, {meta}", { title: r.title, meta }))}">
      ${_recThumb(r, "livetv-reccard__art")}
      ${r.play ? `<span class="livetv-reccard__play" aria-hidden="true">${_CVS_IC.play}</span>` : ""}
      ${p > 0.01 ? `<span class="livetv-reccard__bar" aria-hidden="true"><i style="width:${(p * 100).toFixed(1)}%"></i></span>` : ""}
      <span class="livetv-reccard__body">
        <span class="livetv-reccard__title" data-no-tr>${esc(r.title)}</span>
        <span class="livetv-reccard__meta cv-tnum">${esc(meta)}</span>
        ${r.status === "failed" ? `<span class="livetv-reccard__err">${tr("Échec : {error}", { error: esc(r.error || tr("enregistrement impossible")) })}</span>` : p > 0.01 ? `<span class="livetv-reccard__meta">${tr("Reprendre à {time}", { time: _recPos(r.position) })}</span>` : ""}
      </span>
    </button>
    <button type="button" class="livetv-reccard__del" aria-label="${tr("Supprimer {title}", { title: esc(r.title) })}" title="Supprimer">${_CVS_IC.trash}</button>`;
  el.querySelector(".livetv-reccard__main").addEventListener("click", () => _recPlay(r));
  el.querySelector(".livetv-reccard__del").addEventListener("click", async () => {
    if (!(await CvDialog.confirm({ title: "Supprimer cet enregistrement ?", body: tr("« {title} » ({channel}) sera effacé du disque. Ça ne peut pas être annulé.", { title: r.title, channel: r.channel }), confirmLabel: "Supprimer", cancelLabel: "Garder", danger: true }))) return;
    try { await _recFetch("DELETE", `/api/livetv/recordings/${encodeURIComponent(r.id)}`); toast("Enregistrement supprimé.", "success"); }
    catch (e) { toast(String(e && e.message || e), "error"); }
    _recAfterChange();
  });
  return el;
}
function _recLineEl(r, kind) {
  const el = document.createElement("div");
  el.className = "livetv-recline" + (kind === "live" ? " is-live" : "");
  el.setAttribute("role", "listitem");
  const t = Date.now() / 1000, p = Math.min(1, Math.max(0, (t - r.start) / Math.max(1, r.end - r.start)));
  el.innerHTML = `${_recThumb(r)}
    <div class="livetv-recline__body">
      <span class="livetv-recline__when cv-tnum">${kind === "live" ? `<span class="livetv-rec-dot" aria-hidden="true"></span>${tr(r.status === "processing" ? "Finalisation…" : "En cours")} · ` : ""}${esc(r.channel)} · ${esc(_recWhen(r))}</span>
      <span class="livetv-recline__title" data-no-tr>${esc(r.title)}${r.rule ? ` <span class="livetv-recline__tag">${tr("Série")}</span>` : ""}</span>
      ${kind === "live" ? `<span class="livetv-now__bar" aria-hidden="true"><i style="--p:${p.toFixed(3)}"></i></span>` : ""}
    </div>
    <div class="livetv-recline__acts"></div>`;
  const acts = el.querySelector(".livetv-recline__acts");
  const add = (label, kindBtn, fn) => {
    const b = document.createElement("button"); b.type = "button"; b.className = `cv-btn cv-btn--${kindBtn} cv-btn--sm`;
    b.textContent = label; b.addEventListener("click", fn); acts.appendChild(b);
  };
  if (kind === "live" && r.play) add("Regarder depuis le début", "accent", () => _recPlay(r, true));
  add(kind === "live" ? "Arrêter" : "Annuler", "ghost", async () => {
    if (kind === "live" && !(await CvDialog.confirm({ title: "Arrêter l’enregistrement ?", body: tr("Ce qui a déjà été enregistré de « {title} » est gardé.", { title: r.title }), confirmLabel: "Arrêter", cancelLabel: "Continuer", danger: true }))) return;
    try { await _recFetch("DELETE", `/api/livetv/recordings/${encodeURIComponent(r.id)}`); toast(kind === "live" ? "Enregistrement arrêté." : "Enregistrement annulé.", "success"); }
    catch (e) { toast(String(e && e.message || e), "error"); }
    _recAfterChange();
  });
  return el;
}
function _recRuleEl(rule) {
  const el = document.createElement("div");
  el.className = "livetv-recline livetv-recline--rule"; el.setAttribute("role", "listitem");
  const next = (_rec.data?.recordings || []).filter(r => r.rule === rule.id && r.status === "scheduled").sort((a, b) => a.start - b.start)[0];
  el.innerHTML = `${_recThumb({ logo: rule.logo, channel: rule.channel, image: next?.image || "" })}
    <div class="livetv-recline__body">
      <span class="livetv-recline__when">${esc(rule.channel)} · ${tr("toutes les diffusions")}</span>
      <span class="livetv-recline__title" data-no-tr>${esc(rule.title)}</span>
      <span class="livetv-recline__when cv-tnum">${next ? tr("Prochaine : {when}", { when: esc(_recWhen(next)) }) : "Aucune diffusion trouvée dans le guide pour l’instant"}</span>
    </div>
    <div class="livetv-recline__acts"><button type="button" class="cv-btn cv-btn--ghost cv-btn--sm">Ne plus suivre</button></div>`;
  el.querySelector("button").addEventListener("click", async () => {
    if (!(await CvDialog.confirm({ title: "Ne plus suivre cette émission ?", body: tr("Les prochaines diffusions de « {title} » ne seront plus enregistrées. Celles déjà enregistrées restent.", { title: rule.title }), confirmLabel: "Ne plus suivre", cancelLabel: "Garder", danger: true }))) return;
    try { await _recFetch("DELETE", `/api/livetv/recordings/rules/${encodeURIComponent(rule.id)}`); toast(`« ${rule.title} » n’est plus suivie.`, "success"); }
    catch (e) { toast(String(e && e.message || e), "error"); }
    _recAfterChange();
  });
  return el;
}
function _recSection(title, count, cls) {
  const sec = document.createElement("section");
  sec.className = "livetv-group livetv-recsec" + (cls ? " " + cls : "");
  const id = "livetv-rs-" + cvsHue(title);
  sec.setAttribute("aria-labelledby", id);
  sec.innerHTML = `<div class="cvs-section-head livetv-grouphead"><h2 class="cvs-section-title" id="${id}">${esc(title)}<span class="cvs-section-count cv-tnum">${count}</span></h2></div>
    <div class="${cls === "livetv-recsec--done" ? "livetv-recgrid" : "livetv-reclist"}" role="list"></div>`;
  return [sec, sec.lastElementChild];
}
async function _renderLiveRecs(force) {
  const box = $("livetv-recs"); if (!box) return;
  if (!_rec.data) box.innerHTML = cvsSkeleton("rows", 4);
  let d;
  try { d = await _recLoad(force); }
  catch (e) {
    if (_liveMode !== "rec") return;
    cvsStateInto(box, { kind: "error", title: "Enregistrements indisponibles", text: "La liste n’a pas pu être chargée.", action: "Réessayer", admin: String(e && e.message || e) }, () => _renderLiveRecs(true));
    return;
  }
  if (_liveMode !== "rec" || App.view !== "livetv") return;
  const keepFocus = box.contains(document.activeElement) ? document.activeElement.getAttribute("aria-label") || document.activeElement.textContent : null;
  const list = d.recordings || [], rules = d.rules || [], L = d.limits || {};
  const live = list.filter(_recActive).sort((a, b) => a.start - b.start);
  const soon = list.filter(r => r.status === "scheduled").sort((a, b) => a.start - b.start);
  const done = list.filter(r => r.status === "done" || r.status === "failed").sort((a, b) => b.start - a.start);
  box.innerHTML = "";
  // Jauge : espace utilisé / limite, enregistrements prévus / maximum.
  const used = Number(L.used_bytes) || 0, quota = Number(L.quota_bytes) || 0, free = Number(L.free_bytes);
  const pct = quota ? Math.min(1, used / quota) : 0;
  const head = document.createElement("div");
  head.className = "livetv-recstats";
  head.innerHTML = `<div class="livetv-recstats__gauge">
      <div class="livetv-recstats__row"><span>Espace utilisé</span><span class="cv-tnum">${quota ? tr("{used} sur {total}", { used: _recBytes(used), total: _recBytes(quota) }) : _recBytes(used)}</span></div>
      <div class="livetv-recstats__bar${pct > .9 ? " is-full" : ""}" role="meter" aria-label="Espace utilisé par les enregistrements" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${Math.round(pct * 100)}"><i style="width:${(pct * 100).toFixed(1)}%"></i></div>
      ${free >= 0 ? `<span class="livetv-recstats__sub cv-tnum">${tr("{size} libres sur le disque du serveur", { size: _recBytes(free) })}</span>` : ""}
    </div>
    <div class="livetv-recstats__nums">
      <span><b class="cv-tnum">${L.scheduled ?? soon.length}</b> / <span class="cv-tnum">${L.max_per_user ?? "—"}</span> prévus</span>
      <span><b class="cv-tnum">${rules.length}</b> / <span class="cv-tnum">${L.max_rules_per_user ?? "—"}</span> émissions suivies</span>
      ${L.max_hours ? `<span>${tr("{n} h max par émission", { n: L.max_hours })}</span>` : ""}
    </div>`;
  box.appendChild(head);
  if (d.available === false) {
    const n = document.createElement("p"); n.className = "livetv-section-note";
    n.textContent = "L’enregistrement n’est pas disponible sur ce serveur pour le moment."; box.appendChild(n);
  }
  if (!list.length && !rules.length) {
    const empty = document.createElement("div");
    cvsStateInto(empty, { icon: "live", title: "Aucun enregistrement", text: "Dans le Guide TV, choisis une émission puis « Enregistrer ». Le serveur l’enregistre même si tu ne regardes pas.", action: "Ouvrir le Guide TV" },
      () => { _liveMode = "guide"; _renderLiveList(); });
    box.appendChild(empty);
  }
  if (live.length) { const [s, l] = _recSection("En cours", live.length, "livetv-recsec--live"); live.forEach(r => l.appendChild(_recLineEl(r, "live"))); box.appendChild(s); }
  if (soon.length) { const [s, l] = _recSection("À venir", soon.length); soon.forEach(r => l.appendChild(_recLineEl(r, "soon"))); box.appendChild(s); }
  if (rules.length) { const [s, l] = _recSection("Émissions suivies", rules.length); rules.forEach(x => l.appendChild(_recRuleEl(x))); box.appendChild(s); }
  if (done.length) { const [s, l] = _recSection("Terminés", done.length, "livetv-recsec--done"); done.forEach(r => l.appendChild(_recCardEl(r))); box.appendChild(s); }
  if (keepFocus) {
    window.cvI18n?.translateTree(box);       // anglais : libellés traduits avant la comparaison
    const again = [...box.querySelectorAll("button")].find(b => (b.getAttribute("aria-label") || b.textContent) === keepFocus);
    if (again) again.focus({ preventScroll: true });
  }
  // Rafraîchi tant que l'onglet est ouvert (toutes les 15 s s'il y a un enregistrement en cours).
  clearTimeout(_rec.poll);
  _rec.poll = setTimeout(() => {
    if (App.view === "livetv" && _liveMode === "rec" && !document.hidden && !document.querySelector(".cvs-dialog-veil")) _renderLiveRecs(true);
  }, live.length || soon.some(r => r.start - Date.now() / 1000 < 120) ? 15000 : 60000);
}

/* Accueil : « Mes enregistrements » (terminés), à côté de « Mes chaînes ». */
async function _renderHomeRecs() {
  const box = $("home-recs"); if (!box) return;
  const hide = () => { box.hidden = true; box.innerHTML = ""; };
  if (window.CvLibraries && CvLibraries.denied("livetv")) { hide(); return; }
  let d;
  try { d = await _recLoad(); } catch (_) { hide(); return; }
  const done = (d?.recordings || []).filter(r => r.status === "done" && r.play).sort((a, b) => b.start - a.start).slice(0, 12);
  const live = (d?.recordings || []).filter(r => r.status === "recording");
  if (!done.length) { hide(); return; }
  box.hidden = false;
  const next = document.createElement("div");
  next.innerHTML = `<div class="cvs-section-head">
      <h2 class="cvs-section-title" id="home-recs-h">Mes enregistrements${live.length ? `<span class="cvs-live-tag"><span class="livetv-rec-dot" aria-hidden="true"></span>${tr("{n} en cours", { n: live.length })}</span>` : ""}</h2>
      <button type="button" class="cvs-more-link" data-recs>Tout voir${_CVS_IC.chevron}</button>
    </div>
    <div class="livetv-recgrid livetv-recgrid--row" role="list"></div>`;
  const row = next.querySelector(".livetv-recgrid");
  done.forEach(r => row.appendChild(_recCardEl(r)));
  next.querySelector("[data-recs]").addEventListener("click", () => { _liveMode = "rec"; setView("livetv"); });
  _cvSwapIfChanged(box, next);
}

/* Recherche contextuelle (contrat CS1, bloc SEARCH) : le champ du haut cherche les chaînes
   — en place sur ordinateur (la liste se filtre, pays choisi compris), dans le panneau
   de recherche ailleurs (et section « TV en direct » de la recherche « Tout »). */
let _liveQT = 0;
function _liveAccept(data) {
  _liveChannels = data.channels || []; _liveOfficial = data.official || []; _liveRequested = data.requested || [];
  _liveSummary = data.summary || {}; _liveLegacy = !!data.legacy;
}
function _liveLoad(force) {
  return CvLiveTvDirectory.load(force).then(data => { _liveAccept(data); return _liveChannels; });
}
window.addEventListener("cv:livetv-change", () => {
  _liveAccept(CvLiveTvDirectory.get());
  if (App.view === "livetv") _liveRenderPage();
  else if (App.view === "canaltv") {
    const visible = new Set(_liveChannels.map(ch => String(ch.id)));
    document.querySelectorAll(".canaltv-live .livetv-tile").forEach(tile => { if (!visible.has(tile.dataset.liveId)) tile.remove(); });
    const shelf = document.querySelector(".canaltv-live"); if (shelf && !shelf.querySelector(".livetv-tile")) shelf.remove();
  }
});
window.addEventListener("cv:livetv-fatal", event => {
  const detail = event.detail || {}, playing = _livePlaying;
  if (!playing || detail.url !== playing.url) return;
  CvLiveTvDirectory.report(playing.id, detail).then(reported => {
    if (!reported) return;
    clearTimeout(_liveReportRefresh);
    _liveReportRefresh = setTimeout(() => _liveLoad(true).catch(() => {}), 5000);
  });
});
document.addEventListener("visibilitychange", () => {
  if (!document.hidden && App.view === "livetv") _liveLoad().then(_liveRenderPage).catch(() => {});
});
// Chaque mot doit toucher le nom de la chaîne ou son pays (« tf1 », « france 2 », « canada »)
function _liveMatcher(q) {
  const toks = _norm(String(q || "").trim()).split(/\s+/).filter(Boolean);
  return c => !toks.length || toks.every(t => _norm([c.name, c.group || c.country,
    ...(c.aliases || []), ...(c.requested_names || [])].filter(Boolean).join(" ")).includes(t));
}
(window.CV_SEARCH = window.CV_SEARCH || {}).livetv = {
  label: "TV en direct",
  placeholder: "Rechercher une chaîne…",
  query(q, opts) {
    q = String(q || "").trim();
    clearTimeout(_liveQT);
    _liveQT = setTimeout(() => {
      if (q === _liveQuery) return;
      _liveQuery = q;
      if (_liveChannels.length || _liveOfficial.length || _liveRequested.length) _renderLiveList();
    }, (opts && opts.now) || !q ? 0 : 160);
  },
  value() { return _liveQuery; },
  find(q, n) {
    // Nom qui COMMENCE par la recherche d'abord, Mes chaînes avant les autres, puis l'ordre de la liste
    const nq = _norm(String(q || "").trim()), favs = _liveFavs(), match = _liveMatcher(q);
    const rank = c => { const nm = _norm(c.name || ""); return (nm.startsWith(nq) ? 0 : nm.includes(nq) ? 2 : 4) + (favs.has(String(c.id)) ? 0 : 1); };
    return _liveLoad().then(list => [...list, ..._liveOfficialAvailable().map(c => ({ ...c, _official: true })),
      ..._liveOtherRequested().map(c => ({ ...c, _requested: true }))].filter(match).map((c, i) => ({ c, i, r: rank(c) }))
      .sort((a, b) => a.r - b.r || a.i - b.i).slice(0, n || 12)
      .map(({ c }) => ({ id: (c._requested ? "requested:" : c._official ? "official:" : "") + String(c.id), title: c.name || "", sub: c._requested ? c.label
        : c._official ? `${c.access_label || tr("Accès à vérifier")} · ${tr(window.CvOfficialTvPlayer?.canOpen(c) ? "Lecteur officiel" : "Lecteur à vérifier")}` : c.group || c.country || "", img: c.logo || "", shape: "square" })));
  },
  open(id) {
    if (String(id).startsWith("requested:")) {
      const ch = _liveRequested.find(c => String(c.id) === String(id).slice(10));
      if (ch) {
        _liveQuery = ch.name; _liveFilter = "Tous"; _liveRequestedOpen = true;
        setView("livetv"); _renderLiveList(); toast(_liveRequestedNotice(ch));
      }
      return;
    }
    if (String(id).startsWith("official:")) {
      const ch = _liveOfficial.find(c => String(c.id) === String(id).slice(9));
      if (ch && window.CvOfficialTvPlayer?.canOpen(ch)) { CvOfficialTvPlayer.open(ch); return; }
      if (ch) _liveExplainOfficial(ch);
      return;
    }
    const ch = _liveChannels.find(c => String(c.id) === String(id)); if (ch) _playLive(ch);
  },
};

/* « Ma liste » = favoris PAR COMPTE, films ET séries (contrat C6 — FAV-01).
   renderFavorites (en-tête, onglets Tout · Films · Séries, grille) : js/catalog.js (lot W3). */
let _favFetchSeq = 0;
async function _refreshFavoritesFromServer() {
  const seq = ++_favFetchSeq;
  let r = null;
  try { r = await API.favorites(); } catch (_) { return; }   // ancien serveur : le catalogue suffit
  if (seq !== _favFetchSeq || App.view !== "favorites" || !r || typeof r !== "object") return;
  // Objets du catalogue quand ils existent (même référence → état « vu », barre…).
  const movies = (r.movies || []).filter(m => m && m.file_path).map(fm => {
    const m = _movieByFp(fm.file_path); if (m) m.favorite = true; return m || { ...fm, favorite: true };
  });
  const shows = (r.shows || []).filter(s => s && s.show_key).map(fs => {
    const s = (App.series || []).find(x => x.show_key === fs.show_key); if (s) s.favorite = true;
    return s || { ...fs, favorite: true };
  });
  renderFavorites({ movies, shows });
}

/* Bascule « Ma liste » d'une SÉRIE pour le compte (FAV-01). Mise à jour optimiste,
   annulée si le serveur refuse ; message clair si le serveur n'a pas encore la route. */
async function _toggleSeriesFavorite(showKey, wanted, btn) {
  const s = (App.series || []).find(x => x.show_key === showKey);
  const before = s ? !!s.favorite : !wanted;
  if (s) s.favorite = wanted;
  if (btn) btn.classList.toggle("active", wanted);
  try {
    await API.toggleSeriesFavorite(showKey, wanted);
    toast(wanted ? "Ajouté à Ma liste" : "Retiré de Ma liste");
    if (_currentSeries && _currentSeries.show_key === showKey) _currentSeries.favorite = wanted;
    if (App.view === "favorites") renderFavorites();
    return true;
  } catch (e) {
    if (s) s.favorite = before;
    if (btn) btn.classList.toggle("active", before);
    toast(_isMissingRoute(e)
      ? "Ma liste pour les séries nécessite la mise à jour du serveur"
      : "Impossible de modifier Ma liste", "error");
    return false;
  }
}

/* ══════════════════════════════ YOUTUBE DOWNLOADS ════════════════ */
let _ytVideos   = [];
let _ytLoaded   = false;
let _ytSearch   = "";      // recherche appliquée (champ du haut, contrat CS1 : CV_SEARCH.youtube)

/* YouTube (WSEC-21/22) : une étagère par chaîne (avatar à initiale, nom, compteur),
   cartes 16:9 au titre NETTOYÉ (date « 20260412 - » retirée, capitales ramenées en
   casse normale), « Publiée le… » ou « Ajoutée le… », barre de progression si la
   vidéo est entamée ; aucun chemin disque ni taille de fichier montrés. */
function _ytClean(v) {
  let t = String(v.title || v.filename || "").replace(/_/g, " ").replace(/\s+/g, " ").trim();
  let published = null;
  const m = t.match(/^(\d{4})(\d{2})(\d{2})\s*[-–_]\s*/);
  if (m) { const d = new Date(+m[1], +m[2] - 1, +m[3]); if (!isNaN(d)) published = d; t = t.slice(m[0].length); }
  t = t.replace(/\s*\[[A-Za-z0-9_-]{11}\]$/, "");                 // identifiant YouTube en fin de nom
  // Horodatage de téléchargement collé en FIN de nom (« … 2026-05-23 10 06 ») :
  // il sert de date de publication s'il n'y en a pas d'autre, et sort du titre.
  // L'heure est gardée pour la méta : plusieurs vidéos d'un même jour portent souvent le
  // même titre (parties d'un live) et ne se distinguent que par elle.
  const e = t.match(/\s*[-–_]?\s*(\d{4})-(\d{2})-(\d{2})(?:[ T_](\d{2})[ :.h_-]?(\d{2})(?:[ :._-]?\d{2})?)?$/);
  let hasTime = false;
  if (e && e.index > 0) {
    if (!published) {
      const d = new Date(+e[1], +e[2] - 1, +e[3], +(e[4] || 0), +(e[5] || 0));
      if (!isNaN(d)) { published = d; hasTime = e[4] != null; }
    }
    t = t.slice(0, e.index).trim();
  }
  const letters = t.replace(/[^A-Za-zÀ-ÖØ-öø-ÿ]/g, "");
  if (letters.length > 6 && letters === letters.toUpperCase()) t = t.charAt(0) + t.slice(1).toLowerCase();
  if(v.published_at){published=new Date(v.published_at*1000);hasTime=false;}
  return { title: t || v.title || "", published, hasTime };
}
function _ytMeta(v, c) {
  const fmt = d => d.toLocaleDateString(cvI18n.loc("fr-FR"), { day: "numeric", month: "long", year: "numeric" });
  if (c.published) return c.hasTime ? tr("Publiée le {date} à {time}", { date: fmt(c.published), time: _hhmm(c.published) }) : tr("Publiée le {date}", { date: fmt(c.published) });
  return v.modified ? tr("Ajoutée le {date}", { date: fmt(new Date(v.modified * 1000)) }) : "";
}

/* ── Ajouter des vidéos YouTube (ytdl.py, contrat Y1) ─────────────────────────
   « + Ajouter des vidéos » : un lien collé part tout de suite ; un texte → résultats avec
   SÉLECTION MULTIPLE (« Télécharger la sélection ») ; mode « Dernières d'une chaîne » :
   nom, @pseudo ou lien → les N dernières vidéos publiées. File partagée avec les clips :
   3 téléchargements en parallèle, les autres attendent et partent dès qu'une place se
   libère ; qualité maximale ; « Annuler » sur chaque tâche. La file se rafraîchit toute
   seule tant qu'un téléchargement tourne ; une vidéo terminée apparaît aussitôt. */
let _ytJobsTimer = 0, _ytJobsSeq = 0, _ytRetryDelay = 2500;
function _stopYtJobs() {
  clearTimeout(_ytJobsTimer);
  ++_ytJobsSeq;
  _ytRetryDelay = 2500;
}
document.addEventListener("cv:auth-changed", () => {
  _stopYtJobs();
  _ytJobsDone.clear();
  _ytJobsPrimed = false;
  $("yt-queue-list").replaceChildren();
  $("yt-queue").hidden = true;
  $("yt-queue-connection").hidden = true;
  if (App.view === "youtube" && Auth.user) _ytJobsPoll(true);
  if (App.view === "livetv") initLiveTvPage();
});
window.addEventListener("online", () => { if (App.view === "youtube") _ytJobsPoll(true); });
let _ytJobsDone = new Set();
let _ytJobsPrimed = false;   // 1er passage : les tâches déjà finies ne relancent rien
let _ytDlMode = "video";     // video | channel
let _ytResults = [];
let _ytPicked = new Set();
function _ytFmtDur(s) {
  s = +s || 0; if (!s) return "";
  const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), ss = String(s % 60).padStart(2, "0");
  return h ? `${h}:${String(m).padStart(2, "0")}:${ss}` : `${m}:${ss}`;
}
function _ytFmtViews(n) {
  n = +n || 0; if (!n) return "";
  if (window.cvI18n?.isEn) {
    if (n >= 1e9) return (n / 1e9).toFixed(1) + "B views";
    if (n >= 1e6) return (n / 1e6).toFixed(1) + "M views";
    if (n >= 1e3) return Math.round(n / 1e3) + "K views";
    return n === 1 ? "1 view" : n + " views";
  }
  if (n >= 1e9) return (n / 1e9).toFixed(1).replace(".", ",") + " Md de vues";
  if (n >= 1e6) return (n / 1e6).toFixed(1).replace(".", ",") + " M de vues";
  if (n >= 1e3) return Math.round(n / 1e3) + " k vues";
  return n + " vues";
}
async function _ytJson(path, body) {
  // Réponse JSON même en erreur (le message du serveur est affiché tel quel)
  const r = await fetch(path, body === undefined ? { headers: API._headers() }
    : { method: "POST", headers: API._headers(), body: JSON.stringify(body) });
  let j = null; try { j = await r.json(); } catch (_) {}
  if (!r.ok || !j || j.ok === false) throw new Error((j && j.error) || tr("Erreur {status}", { status: r.status }));
  return j;
}
function _ytSetMode(mode) {
  _ytDlMode = mode === "channel" ? "channel" : "video";
  document.querySelectorAll("[data-yt-mode]").forEach(b => {
    const on = b.dataset.ytMode === _ytDlMode;
    b.classList.toggle("active", on); b.setAttribute("aria-selected", String(on));
  });
  const inp = $("yt-dl-input"), cnt = document.querySelector(".yt-dl__count"), go = $("yt-dl-go");
  if (inp) {
    inp.placeholder = _ytDlMode === "channel" ? "Nom de la chaîne, @pseudo ou lien" : "Lien YouTube ou recherche";
    inp.setAttribute("aria-label", inp.placeholder);
  }
  if (cnt) cnt.hidden = _ytDlMode !== "channel";
  if (go) go.textContent = _ytDlMode === "channel" ? "Télécharger" : "Chercher";
  const out = $("yt-dl-results"); if (out) out.innerHTML = "";
}
function _ytDlBind() {
  const open = $("yt-dl-open"), box = $("yt-dl"), form = $("yt-dl-form");
  if (!open || open._ytBound) return;
  open._ytBound = true;
  open.addEventListener("click", () => {
    const show = box.hidden;
    box.hidden = !show;
    open.setAttribute("aria-expanded", String(show));
    if (show) { const i = $("yt-dl-input"); if (i) i.focus(); }
  });
  document.querySelectorAll("[data-yt-mode]").forEach(b => b.addEventListener("click", () => {
    _ytSetMode(b.dataset.ytMode);
    const i = $("yt-dl-input"); if (i) i.focus();
  }));
  form.addEventListener("submit", e => { e.preventDefault(); _ytDlMode === "channel" ? _ytDlChannel() : _ytDlSearch(); });
}
async function _ytDlChannel() {
  const inp = $("yt-dl-input"), out = $("yt-dl-results"), sel = $("yt-dl-count");
  const q = (inp && inp.value || "").trim();
  if (q.length < 2 || !out) return;
  const count = +(sel && sel.value) || 1;
  out.innerHTML = `<p class="yt-dl__note" role="status">${tr("Recherche de la chaîne « {q} »…", { q: esc(q) })}</p>`;
  try {
    const r = await _ytJson("/api/youtube/channel-latest", { channel: q, count, follow: true });
    const n = (r.jobs || []).length;
    out.innerHTML = `<p class="yt-dl__note" role="status"><b>${esc((r.channel && r.channel.name) || q)}</b>` +
      `${trn(n, " : {n} vidéo ajoutée à la file.", " : {n} vidéos ajoutées à la file.")}</p>`;
    if (typeof toast === "function") toast(trn(n, "{n} vidéo de {channel} en téléchargement", "{n} vidéos de {channel} en téléchargement", { channel: (r.channel && r.channel.name) || q }), "ok");
    inp.value = "";
  } catch (e) {
    out.innerHTML = "";
    cvsStateInto(out, { kind: "error", title: "Chaîne introuvable", text: String(e.message || e) });
  }
  _ytJobsPoll(true);
}
async function _ytDlSearch() {
  const inp = $("yt-dl-input"), out = $("yt-dl-results");
  const q = (inp && inp.value || "").trim();
  if (q.length < 2 || !out) return;
  // Lien de VIDÉO : pas de recherche, on télécharge ; lien de CHAÎNE : ses dernières vidéos
  if (/^https?:\/\/(www\.|m\.|music\.)?(youtube\.com|youtu\.be)\//i.test(q)) {
    if (/youtube\.com\/(@|channel\/|c\/|user\/)/i.test(q) && !/[?&]v=/.test(q)) { _ytSetMode("channel"); $("yt-dl-input").value = q; _ytDlChannel(); return; }
    _ytDlStart([{ url: q }]); inp.value = ""; return;
  }
  out.innerHTML = cvsSkeleton("rows", 4);
  _ytResults = []; _ytPicked = new Set();
  try { _ytResults = (await _ytJson(`/api/youtube/search?q=${encodeURIComponent(q)}`)).results || []; }
  catch (e) { cvsStateInto(out, { kind: "error", title: "Recherche impossible", text: String(e.message || e) }); return; }
  if (!_ytResults.length) { cvsStateInto(out, { icon: "search", title: "Aucun résultat", text: tr("Rien sur YouTube pour « {q} ».", { q }) }); return; }
  const dl = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 4v11M7 10l5 5 5-5M5 20h14"/></svg>`;
  out.innerHTML = `<div class="yt-dl__bulk">
      <span class="yt-dl__bulk-txt" id="yt-dl-picked">Coche plusieurs vidéos pour les télécharger d'un coup.</span>
      <button type="button" class="cv-btn cv-btn--accent cv-btn--sm" id="yt-dl-bulk" disabled>${dl}<span>Télécharger la sélection</span></button>
    </div>
    <div class="yt-dl__list" role="list">${_ytResults.map((r, i) => `
    <div class="yt-dl__item" role="listitem">
      <label class="yt-dl__pick" title="Sélectionner">
        <input type="checkbox" data-yt-pick="${i}" ${r.live ? "disabled" : ""} aria-label="${tr("Sélectionner {title}", { title: esc(r.title) })}">
      </label>
      <span class="yt-dl__thumb"><img src="${esc(r.thumb)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer">
        ${r.duration ? `<span class="yt-dl__dur cv-tnum">${_ytFmtDur(r.duration)}</span>` : ""}${r.live ? `<span class="yt-dl__dur yt-dl__dur--live">En direct</span>` : ""}</span>
      <span class="yt-dl__info">
        <span class="yt-dl__title" data-no-tr>${esc(r.title)}</span>
        <span class="yt-dl__meta">${esc([r.channel, _ytFmtViews(r.views)].filter(Boolean).join(" · "))}</span>
      </span>
      <button type="button" class="cv-btn cv-btn--secondary cv-btn--sm" data-yt-dl="${i}" ${r.live ? "disabled" : ""}>${dl}<span>Télécharger</span></button>
    </div>`).join("")}</div>`;
  const bulk = $("yt-dl-bulk"), txt = $("yt-dl-picked");
  const refresh = () => {
    const n = _ytPicked.size;
    bulk.disabled = !n;
    bulk.querySelector("span").textContent = n ? tr("Télécharger la sélection ({n})", { n }) : "Télécharger la sélection";
    txt.textContent = n ? trn(n, "{n} vidéo sélectionnée", "{n} vidéos sélectionnées") : "Coche plusieurs vidéos pour les télécharger d'un coup.";
  };
  out.querySelectorAll("[data-yt-pick]").forEach(c => c.addEventListener("change", () => {
    const i = +c.dataset.ytPick; c.checked ? _ytPicked.add(i) : _ytPicked.delete(i); refresh();
  }));
  out.querySelectorAll("[data-yt-dl]").forEach(b => b.addEventListener("click", () => {
    const r = _ytResults[+b.dataset.ytDl];
    b.disabled = true;
    b.querySelector("span").textContent = "Ajoutée";
    _ytDlStart([{ url: r.url, title: r.title, channel: r.channel }]);
  }));
  bulk.addEventListener("click", () => {
    const items = [..._ytPicked].map(i => _ytResults[i]).filter(Boolean);
    out.querySelectorAll("[data-yt-pick]").forEach(c => { if (c.checked) { c.checked = false; c.disabled = true; } });
    items.forEach(r => { const b = out.querySelector(`[data-yt-dl="${_ytResults.indexOf(r)}"]`); if (b) { b.disabled = true; b.querySelector("span").textContent = "Ajoutée"; } });
    _ytPicked = new Set(); refresh();
    _ytDlStart(items.map(r => ({ url: r.url, title: r.title, channel: r.channel })));
  });
}
async function _ytDlStart(list) {
  let ok = 0, last = "";
  for (const body of list) {
    try { await _ytJson("/api/youtube/download", body); ok++; }
    catch (e) { last = String(e.message || e); }
  }
  if (typeof toast === "function") {
    if (ok) toast(ok > 1 ? tr("{n} vidéos ajoutées à la file (3 téléchargées en même temps)", { n: ok }) : "Vidéo ajoutée à la file de téléchargement", "ok");
    if (last) toast(last, "error");
  }
  _ytJobsPoll(true);
  return {ok,last};
}
async function _ytJobCancel(id) {
  try { await _ytJson(`/api/youtube/jobs/${id}/cancel`, {}); if (typeof toast === "function") toast("Téléchargement annulé", "ok"); }
  catch (e) { if (typeof toast === "function") toast(String(e.message || e), "error"); }
  _ytJobsPoll(true);
}
async function _ytJobsPoll(now) {
  clearTimeout(_ytJobsTimer);
  if (App.view !== "youtube" && !now) return;
  let jobs = [], par = 3;
  const seq = ++_ytJobsSeq, account = Auth.user?.id;
  const current = () => seq === _ytJobsSeq && account === Auth.user?.id && App.view === "youtube";
  const connection = $("yt-queue-connection");
  try {
    const r = await _ytJson("/api/youtube/jobs");
    if (!current()) return;
    jobs = r.jobs || []; par = r.parallel || 3;
    connection.hidden = true;
    _ytRetryDelay = 2500;
  } catch (error) {
    if (!current() || /(?:401|403)/.test(String(error))) return;
    $("yt-queue").hidden = false;
    connection.hidden = false;
    connection.querySelector("button").onclick = () => _ytJobsPoll(true);
    _ytJobsTimer = setTimeout(() => _ytJobsPoll(), _ytRetryDelay);
    _ytRetryDelay = Math.min(30000, _ytRetryDelay * 2);
    return;
  }
  const box = $("yt-queue"), list = $("yt-queue-list");
  if (!box || !list) return;
  // Ce qui tourne ou attend + les terminés des 30 dernières minutes
  const recent = Date.now() / 1000 - 1800;
  const shown = jobs.filter(j => j.status === "queued" || j.status === "running" || (j.finished || 0) > recent).slice(0, 14);
  box.hidden = !shown.length;
  const running = jobs.filter(j => j.status === "running").length, queued = jobs.filter(j => j.status === "queued").length;
  const head = $("yt-queue-h");
  if (head) head.textContent = running || queued
    ? tr("Téléchargements · {n} en cours", { n: running }) + (queued ? tr(" · {n} en attente", { n: queued }) : "") + tr(" ({n} à la fois)", { n: par })
    : "Téléchargements";
  const ST = { queued: "En file", running: "En cours", done: "Terminé", error: "Échec", cancelled: "Annulé" };
  list.innerHTML = shown.map(j => {
    const pct = j.status === "done" ? 100 : (+j.pct || 0);
    const what = tr(j.kind === "clip" ? "Clip" : "Vidéo");
    const sub = j.status === "error" ? (j.error || tr("échec"))
      : j.status === "cancelled" ? tr("annulé")
      : j.status === "queued" ? (j.position > 1 ? tr("{n} avant elle", { n: j.position - 1 }) : tr("prochaine à partir"))
      : j.status === "done" ? [what, j.channel, j.quality].filter(Boolean).join(" · ")
      : [j.channel, `${j.phase || ""}${pct ? " · " + pct + (window.cvI18n?.isEn ? "%" : " %") : ""}`].filter(Boolean).join(" · ");
    const canCancel = j.status === "queued" || j.status === "running";
    return `<div class="yt-queue__item is-${esc(j.status)}" role="listitem">
      <span class="yt-queue__state cv-badge">${esc(ST[j.status] || j.status)}</span>
      <span class="yt-queue__txt"><span class="yt-queue__title" data-no-tr>${esc(j.title || j.url || "")}</span>
        <span class="yt-queue__sub">${esc(sub)}</span></span>
      ${canCancel ? `<button type="button" class="cv-btn cv-btn--ghost cv-btn--sm yt-queue__cancel" data-yt-cancel="${j.id}" aria-label="${tr("Annuler {title}", { title: esc(j.title || "") })}">Annuler</button>` : ""}
      <span class="yt-queue__bar" aria-hidden="true"><span style="--p:${(pct / 100).toFixed(3)}"></span></span>
    </div>`;
  }).join("");
  list.querySelectorAll("[data-yt-cancel]").forEach(b => b.addEventListener("click", () => { b.disabled = true; _ytJobCancel(+b.dataset.ytCancel); }));
  // Vidéo terminée depuis le dernier passage → la page se met à jour d'elle-même
  const fresh = jobs.filter(j => j.status === "done" && j.kind === "video" && !_ytJobsDone.has(j.id));
  jobs.filter(j => j.status === "done").forEach(j => _ytJobsDone.add(j.id));
  if (fresh.length && _ytLoaded && _ytJobsPrimed) { _ytLoaded = false; loadYoutube(); }
  _ytJobsPrimed = true;
  if (jobs.some(j => j.status === "queued" || j.status === "running")) _ytJobsTimer = setTimeout(() => _ytJobsPoll(), 2500);
}

async function loadYoutube() {
  const grid  = $("yt-grid");
  if (!grid) return;
  window.CvYoutubeLibrary?.mount({account:Auth.user?.id,request:_ytJson,card:makeYtCard,title:v=>_ytC(v).title,download:_ytDlStart,poll:()=>_ytJobsPoll(true),reload:loadYoutube,query:q=>{_ytSearch=q;renderYoutube();}});
  _ytDlBind();
  _ytJobsPoll(true);
  if (!_ytLoaded) grid.innerHTML = cvsSkeleton("wide", 8);
  try {
    _ytVideos = await API.youtubeDownloads() || [];
    _ytLoaded = true;
  } catch (e) {
    cvsStateInto(grid, { kind: "error", title: "Vidéos indisponibles", text: "La liste des vidéos n'a pas pu être chargée.", action: "Réessayer", admin: String(e && e.message || e) }, loadYoutube);
    return;
  }
  renderYoutube();
  // Progression du compte (barre « entamée ») : un seul lot, sans bloquer l'affichage
  const paths = _ytVideos.map(v => v.file_path).filter(Boolean);
  if (paths.length && API.post) {
    API.post("/api/movies/progress-batch", { paths: paths.slice(0, 500) }).then(r => {
      if (!r || typeof r !== "object" || r.blocked) return;
      Object.entries(r).forEach(([fp, p]) => _setProgress(fp, p));
      document.querySelectorAll("#yt-grid .yt-card").forEach(card => {
        const pct = _progressPctFor(card.dataset.fp);
        const bar = card.querySelector(".yt-progress");
        if (bar) { bar.hidden = !pct; bar.firstElementChild.style.setProperty("--p", (pct / 100).toFixed(3)); }
      });
    }).catch(() => {});
  }
}

function renderYoutube() {
  if(window.CvYoutubeLibrary){CvYoutubeLibrary.render(_ytVideos,_ytSearch);return;}
  const grid  = $("yt-grid");
  const count = $("yt-count");
  if (!grid) return;

  const q = _ytSearch;
  const filtered = q ? _ytMatch(q) : _ytVideos;

  const nCh = new Set(_ytVideos.map(v => v.channel || "")).size;
  if (count) count.textContent = _ytVideos.length
    ? trn(_ytVideos.length, "{n} vidéo téléchargée", "{n} vidéos téléchargées", { n: _ytVideos.length.toLocaleString(cvI18n.loc("fr-FR")) }) + " · " + trn(nCh, "{n} chaîne", "{n} chaînes")
    : "Les vidéos téléchargées, rangées par chaîne.";

  if (!filtered.length) {
    cvsStateInto(grid, q
      ? { icon: "search", title: "Aucune vidéo trouvée", text: tr("Aucun titre ni chaîne ne correspond à « {q} ».", { q }) }
      : { icon: "video", title: "Aucune vidéo téléchargée pour l'instant", text: "Les vidéos YouTube enregistrées sur le serveur apparaîtront ici." });
    return;
  }
  grid.innerHTML = "";

  // Une étagère par chaîne (la plus fournie d'abord, « Autres » en dernier)
  const groups = {};
  filtered.forEach(v => { const ch = v.channel || "Autres"; (groups[ch] = groups[ch] || []).push(v); });
  const keys = Object.keys(groups).sort((a, b) => (a === "Autres") - (b === "Autres") || groups[b].length - groups[a].length || a.localeCompare(b, "fr"));
  keys.forEach(ch => {
    const list = groups[ch].slice().sort((a, b) => (b.modified || 0) - (a.modified || 0));
    const section = document.createElement("section");
    section.className = "yt-channel-section cvs-shelf";
    const hid = "yt-ch-" + cvsHue(ch);
    section.setAttribute("aria-labelledby", hid);
    section.innerHTML = `<div class="yt-channel-header cvs-section-head">
        <span class="cvs-avatar cvs-avatar--sm yt-channel-icon" style="--h:${cvsHue(ch)}" aria-hidden="true">${esc(cvsInitials(ch))}</span>
        <h2 class="cvs-section-title yt-channel-name" id="${hid}" data-no-tr>${esc(ch === "Autres" ? tr("Autres") : ch)}<span class="cvs-section-count cv-tnum">${list.length}</span></h2>
      </div>`;
    const row = document.createElement("div");
    row.className = "yt-channel-row cvs-track";
    row.setAttribute("role", "list");
    list.forEach(v => row.appendChild(makeYtCard(v)));
    section.appendChild(row);
    grid.appendChild(section);
  });
}

function makeYtCard(v) {
  const c = _ytClean(v);
  const card = document.createElement("div");
  card.className = "yt-card";
  card.dataset.fp = v.file_path;
  card.setAttribute("role", "listitem");
  const pct = _progressPctFor(v.file_path);
  card.innerHTML = `
    <button type="button" class="yt-card-btn" aria-label="${tr("Lire {title}", { title: esc(c.title) })}">
      <span class="yt-thumb-wrap">
        <img class="yt-thumb loading" src="${API.youtubeThumbUrl(v.file_path)}" alt="" loading="lazy" decoding="async" />
        <span class="yt-play-btn" aria-hidden="true">${_CVS_IC.play}</span>
        ${v.duration?`<span class="ytx-duration">${_ytFmtDur(v.duration)}</span>`:""}
        <span class="yt-progress"${pct ? "" : " hidden"}><span class="yt-progress__fill" style="--p:${(pct / 100).toFixed(3)}"></span></span>
      </span>
      <span class="yt-card-body">
        <span class="yt-card-title" title="${esc(c.title)}" data-no-tr>${esc(c.title)}</span>
        <span class="yt-card-meta">${esc(_ytMeta(v, c))}</span>
      </span>
    </button>`;
  const img = card.querySelector(".yt-thumb");
  if (img) {
    img.addEventListener("load",  () => img.classList.replace("loading", "loaded"));
    img.addEventListener("error", () => {
      const ph = document.createElement("span");
      ph.className = "yt-thumb-placeholder";
      ph.style.setProperty("--h", cvsHue(v.channel || c.title));
      ph.innerHTML = `<span>${esc(c.title)}</span>`;
      img.replaceWith(ph);
    });
  }
  card.querySelector(".yt-card-btn").addEventListener("click", () => Player.open(v.file_path, c.title, _resumeStart(_getProgress(v.file_path))));
  return card;
}

/* Recherche contextuelle (contrat CS1, bloc SEARCH) : le champ du haut cherche les vidéos
   (titre ou chaîne) — en place sur ordinateur, dans le panneau de recherche ailleurs (et
   section « Vidéos » de la recherche « Tout »). */
let _ytQT = 0, _ytFindP = null, _ytFindAt = 0;
function _ytC(v) { return v._cvClean || (v._cvClean = _ytClean(v)); }   // titre nettoyé, calculé une fois
// Chaque mot doit toucher le titre ou la chaîne ; titre, puis chaîne qui COMMENCENT par la recherche d'abord
function _ytMatch(q) {
  const nq = _norm(String(q || "").trim()), toks = nq.split(/\s+/).filter(Boolean);
  if (!toks.length) return _ytVideos.slice();
  const rank = v => { const t = _norm(_ytC(v).title), ch = _norm(v.channel || ""); return t.startsWith(nq) ? 0 : ch.startsWith(nq) ? 1 : t.includes(nq) ? 2 : 3; };
  return _ytVideos
    .filter(v => { const h = _norm(_ytC(v).title + " " + (v.title || "") + " " + (v.channel || "")); return toks.every(t => h.includes(t)); })
    .map(v => ({ v, r: rank(v) })).sort((a, b) => a.r - b.r || (b.v.modified || 0) - (a.v.modified || 0)).map(x => x.v);
}
(window.CV_SEARCH = window.CV_SEARCH || {}).youtube = {
  label: "Vidéos",
  placeholder: "Rechercher une vidéo, une chaîne…",
  query(q, opts) {
    q = String(q || "").trim();
    clearTimeout(_ytQT);
    _ytQT = setTimeout(() => {
      if (q === _ytSearch) return;
      _ytSearch = q;
      if (_ytLoaded) renderYoutube();
    }, (opts && opts.now) || !q ? 0 : 140);
  },
  value() { return _ytSearch; },
  find(q, n) {
    // Liste de la page si elle est chargée, sinon chargée ici (gardée 1 min)
    const ready = _ytLoaded || Date.now() - _ytFindAt < 60000 ? Promise.resolve()
      : (_ytFindP || (_ytFindP = API.youtubeDownloads()
        .then(l => { if (!_ytLoaded) { _ytVideos = l || []; _ytFindAt = Date.now(); } })
        .finally(() => { _ytFindP = null; })));
    return ready.then(() => _ytMatch(q).slice(0, n || 12).map(v => {
      const c = _ytC(v);
      return { id: v.file_path, title: c.title, sub: [v.channel, _ytMeta(v, c)].filter(Boolean).join(" · "), img: API.youtubeThumbUrl(v.file_path), shape: "wide" };
    }));
  },
  open(id) {
    const v = _ytVideos.find(x => x.file_path === id);
    Player.open(id, v ? _ytC(v).title : "", _resumeStart(_getProgress(id)));
  },
};

/* ══════════════════════════════ MOVIE CARD ════════════════════
   makeMovieCard / makeSeriesCard (carte affiche de grille .cv-card--grid, §6.2) :
   js/catalog.js (lot W3). */

/* ══════════════════════════════ MOVIE DETAIL ═══════════════════ */
const _LANG_NAMES = { en:"Anglais", fr:"Français", es:"Espagnol", de:"Allemand", it:"Italien", ja:"Japonais", ko:"Coréen", zh:"Chinois", ru:"Russe", pt:"Portugais", hi:"Hindi", ar:"Arabe", nl:"Néerlandais", sv:"Suédois", da:"Danois", no:"Norvégien", fi:"Finnois", pl:"Polonais", tr:"Turc", cs:"Tchèque", el:"Grec", he:"Hébreu", th:"Thaï" };
function _langName(code){ if(!code) return ""; return _LANG_NAMES[String(code).toLowerCase()] || String(code).toUpperCase(); }
/* Interface en anglais : nom de langue français (valeur interne, comparée par le code :
   « Français »…) → nom anglais, à l'AFFICHAGE seulement. */
const _LANG_EN = { "Anglais":"English", "Français":"French", "Espagnol":"Spanish", "Allemand":"German", "Italien":"Italian", "Japonais":"Japanese",
  "Coréen":"Korean", "Chinois":"Chinese", "Russe":"Russian", "Portugais":"Portuguese", "Hindi":"Hindi", "Arabe":"Arabic", "Néerlandais":"Dutch",
  "Suédois":"Swedish", "Danois":"Danish", "Norvégien":"Norwegian", "Finnois":"Finnish", "Polonais":"Polish", "Turc":"Turkish", "Tchèque":"Czech",
  "Grec":"Greek", "Hébreu":"Hebrew", "Thaï":"Thai", "Vietnamien":"Vietnamese", "Persan":"Persian", "Hongrois":"Hungarian", "Roumain":"Romanian",
  "Indonésien":"Indonesian", "Malais":"Malay" };
function _langLabel(n){ return window.cvI18n?.isEn ? (_LANG_EN[n] || n) : n; }
function _fmtVotes(n){ n=+n||0;
  if(window.cvI18n?.isEn) return n>=1000 ? (n/1000).toFixed(1)+"K ratings" : (n===1 ? "1 rating" : n+" ratings");
  if(n>=1000) return (n/1000).toFixed(1).replace(".",",")+" k avis"; return n+" avis"; }
function _qualityFromName(name){
  const s=(name||"").toLowerCase();
  let q="";
  if(/2160p|\b4k\b|uhd/.test(s)) q="4K";
  else if(/1080p/.test(s)) q="HD 1080p";
  else if(/720p/.test(s)) q="HD 720p";
  else if(/hdlight|\bhd\b/.test(s)) q="HD";
  else if(/480p|dvdrip|\bsd\b/.test(s)) q="SD";
  let a="";
  if(/7\.1/.test(s)) a="7.1";
  else if(/5\.1|ac3|e-?ac3|dts|truehd|atmos/.test(s)) a="5.1";
  else if(/2\.0|aac|stereo/.test(s)) a="2.0";
  return {q,a};
}

function _fmtMoney(n){ n=+n||0; if(!n) return "";
  if(window.cvI18n?.isEn){ if(n>=1e9) return "$"+(n/1e9).toFixed(2)+"B"; if(n>=1e6) return "$"+(n/1e6).toFixed(1)+"M"; if(n>=1e3) return "$"+Math.round(n/1e3)+"K"; return "$"+n; } if(n>=1e9) return (n/1e9).toFixed(2).replace(".",",")+" Md $"; if(n>=1e6) return (n/1e6).toFixed(1).replace(".",",")+" M $"; if(n>=1e3) return Math.round(n/1e3)+" k $"; return n+" $"; }

/* ── Mon activité (visionnages d'un titre) ── */
function _fmtWatchDate(ts){
  const d=new Date((+ts||0)*1000);
  if(window.cvI18n?.isEn) return tr("{date} à {time}", { date: d.toLocaleDateString("en-US",{month:"short",day:"numeric",year:"numeric"}), time: d.toLocaleTimeString("en-US",{hour:"numeric",minute:"2-digit"}) });
  const mois=["janv.","févr.","mars","avr.","mai","juin","juil.","août","sept.","oct.","nov.","déc."];
  const h=String(d.getHours()).padStart(2,"0"), m=String(d.getMinutes()).padStart(2,"0");
  return `${d.getDate()} ${mois[d.getMonth()]} ${d.getFullYear()} à ${h}:${m}`;
}
/* (l'ancienne carte « Mon activité » est remplacée par la ligne d'état personnelle
   de la fiche v3 : _cvMovieState / _cvSeriesStatus — l'historique reste showActivityHistory) */
/* ── Lien direct bande originale (Spotify / Apple Music / YouTube Music) ── */
function _ostUrl(service, title, composer){
  const base = composer ? `${title} ${composer}` : `${title} ${window.cvI18n?.isEn ? "soundtrack" : "bande originale"}`;
  const q = encodeURIComponent(base);
  if (service === "apple")   return `https://music.apple.com/search?term=${q}`;
  if (service === "ytmusic") return `https://music.youtube.com/search?q=${q}`;
  return `https://open.spotify.com/search/${q}`;
}
function openSoundtrack(title, composer, series, tmdb){
  const saved = localStorage.getItem("cv_music_service") || "spotify";
  const ICspotify=`<svg viewBox="0 0 24 24" width="22" height="22"><circle cx="12" cy="12" r="12" fill="#1DB954"/><path d="M17.4 10.8c-2.9-1.72-7.7-1.88-10.46-1.04a.86.86 0 1 1-.5-1.64c3.17-.96 8.47-.77 11.8 1.2a.85.85 0 0 1-.84 1.48zm-.1 2.55a.71.71 0 0 1-.98.24c-2.42-1.49-6.1-1.92-8.96-1.05a.71.71 0 1 1-.41-1.36c3.26-.99 7.32-.51 10.1 1.19a.71.71 0 0 1 .25.98zm-1.1 2.45a.57.57 0 0 1-.78.19c-2.11-1.29-4.77-1.58-7.9-.86a.57.57 0 1 1-.25-1.11c3.42-.78 6.36-.45 8.73 1.01.27.16.35.51.2.77z" fill="#fff"/></svg>`;
  const ICapple=`<svg viewBox="0 0 24 24" width="22" height="22"><defs><linearGradient id="amg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FB5C74"/><stop offset="1" stop-color="#FA233B"/></linearGradient></defs><rect width="24" height="24" rx="6" fill="url(#amg)"/><path d="M16 6.4l-6.2 1.3v6.55a2.05 2.05 0 1 0 1.2 1.86V9.7l4.8-1v3.05a2.05 2.05 0 1 0 1.2 1.86V6.4z" fill="#fff"/></svg>`;
  const ICytm=`<svg viewBox="0 0 24 24" width="22" height="22"><circle cx="12" cy="12" r="12" fill="#FF0000"/><polygon points="10,8 16,12 10,16" fill="#fff"/></svg>`;
  const svcs = [["spotify",ICspotify+" Spotify"],["apple",ICapple+" Apple Music"],["ytmusic",ICytm+" YouTube Music"]];
  const old = $("ost-modal"); if (old) old.remove();
  const ov = document.createElement("div");
  ov.id = "ost-modal"; ov.className = "am-overlay";
  ov.innerHTML = `<div class="am-sheet" style="max-width:380px"><div class="am-head"><span>Écouter la bande originale</span><button class="am-close" aria-label="Fermer">&times;</button></div><div class="am-list">${svcs.map(([k,l])=>`<button class="ost-svc" data-svc="${k}">${l}${k===saved?'<span class="ost-star">★</span>':''}</button>`).join("")}</div></div>`;
  document.body.appendChild(ov);
  const close = () => ov.remove();
  ov.addEventListener("click", e => { if (e.target === ov) close(); });
  ov.querySelector(".am-close").addEventListener("click", close);
  ov.querySelectorAll(".ost-svc").forEach(b => b.addEventListener("click", () => {
    const k = b.dataset.svc;
    localStorage.setItem("cv_music_service", k);
    const fallback = _ostUrl(k, title, composer || "");
    if (k === "spotify") {
      // Ouvre la fenêtre tout de suite (anti-popup-blocker) puis route vers l'album réel.
      const w = window.open("about:blank", "_blank");
      API.spotifySoundtrack(title, series, tmdb).then(r => {
        const a = r && r.album;
        const url = a?.url?.includes("open.spotify.com") ? a.url
          : a?.name ? `https://open.spotify.com/search/${encodeURIComponent(a.name)}` : fallback;
        if (w) w.location = url; else window.open(url, "_blank");
      }).catch(() => { if (w) w.location = fallback; });
    } else {
      window.open(fallback, "_blank");
    }
    close();
  }));
}

/* ── Cinéma mondial → globe 3D réaliste (three-globe) ── */
async function openWorldMap(){
  const old=$("globe-modal"); if(old) old.remove();
  let d={countries:[],total:0,films:0};
  try { d=await API.myCountries(); } catch(_){}
  if (window.openWorldGlobe) { window.openWorldGlobe(d.countries||[], d.films||0); return; }
  // Repli (si le globe ne charge pas) : ancienne liste passeport.
  const explored=d.countries||[];
  const codes=new Set(explored.map(c=>c.code));
  const MAJOR={US:"États-Unis",FR:"France",GB:"Royaume-Uni",JP:"Japon",KR:"Corée du Sud",IN:"Inde",DE:"Allemagne",IT:"Italie",ES:"Espagne",CN:"Chine",CA:"Canada",AU:"Australie",BR:"Brésil",MX:"Mexique",RU:"Russie",SE:"Suède",DK:"Danemark",BE:"Belgique",NL:"Pays-Bas",AR:"Argentine",HK:"Hong Kong",IR:"Iran",NO:"Norvège",PL:"Pologne"};
  const flag=c=>c.length!==2?"🏳️":c.toUpperCase().split('').map(ch=>String.fromCodePoint(0x1F1E6+ch.charCodeAt(0)-65)).join('');
  const chip=(code,name,count,on)=>`<div class="wm-chip${on?' on':''}"><span class="wm-flag">${flag(code)}</span>${esc(name)}${on&&count?`<span class="wm-cnt">${count}</span>`:''}</div>`;
  const toDisc=Object.entries(MAJOR).filter(([k])=>!codes.has(k));
  const body=`<div class="wm-hero"><div class="wm-globe">🌍</div><div class="wm-num">${explored.length}</div><div class="wm-lbl">pays explorés</div><div class="wm-sub">${trn(d.films||0, "{n} film à travers le monde", "{n} films à travers le monde")}</div></div>`
    +(explored.length?`<div class="wm-sec">Tes pays</div><div class="wm-grid">${explored.map(c=>chip(c.code,c.name,c.count,true)).join("")}</div>`:`<p class="am-empty">Termine des films pour colorer ta carte — chaque pays d'origine débloque un drapeau.</p>`)
    +(toDisc.length?`<div class="wm-sec">À découvrir</div><div class="wm-grid">${toDisc.map(([k,v])=>chip(k,v,0,false)).join("")}</div>`:'');
  const ov=document.createElement("div"); ov.id="worldmap-modal"; ov.className="am-overlay";
  ov.innerHTML=`<div class="am-sheet" style="max-width:580px"><div class="am-head"><span>🌍 Cinéma mondial</span><button class="am-close" aria-label="Fermer">&times;</button></div><div class="am-list">${body}</div></div>`;
  document.body.appendChild(ov);
  const close=()=>ov.remove();
  ov.addEventListener("click",e=>{if(e.target===ov)close();});
  ov.querySelector(".am-close").addEventListener("click",close);
}

/* ── Rétrospective de l'année (« Wrapped ») : le bilan en récit de js/profile.js ── */
function openWrapped() { return showRecap("year"); }

function showActivityHistory(watches,isTv){
  const old=$("activity-modal"); if(old) old.remove();
  const rows=(watches||[]).map(w=>{
    const isEp=(w.season||0)!==0||(w.episode||0)!==0;
    const code=isEp?`S${String(w.season).padStart(2,"0")}E${String(w.episode).padStart(2,"0")}`:"";
    return `<div class="am-row"><svg class="am-check" viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="#34D399" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"><path d="M20 6L9 17l-5-5"/></svg><span class="am-date">${_fmtWatchDate(w.watched_at)}</span>${code?`<span class="am-code">${code}</span>`:""}</div>`;
  }).join("");
  const ov=document.createElement("div");
  ov.id="activity-modal"; ov.className="am-overlay";
  ov.innerHTML=`<div class="am-sheet"><div class="am-head"><span>${isTv?"Épisodes vus":"Mes visionnages"}</span><button class="am-close" aria-label="Fermer">&times;</button></div><div class="am-list">${rows||'<div class="am-empty">Aucun visionnage</div>'}</div></div>`;
  document.body.appendChild(ov);
  const close=()=>ov.remove();
  ov.addEventListener("click",e=>{ if(e.target===ov) close(); });
  ov.querySelector(".am-close").addEventListener("click",close);
}
function _fmtDate(iso){ if(!iso||iso.length<10) return ""; const p=iso.split("-");
  if(window.cvI18n?.isEn){ const d=new Date(+p[0], parseInt(p[1],10)-1, parseInt(p[2],10)); return isNaN(d) ? iso : d.toLocaleDateString("en-US",{month:"long",day:"numeric",year:"numeric"}); } const mois=["janvier","février","mars","avril","mai","juin","juillet","août","septembre","octobre","novembre","décembre"]; const mi=parseInt(p[1],10)-1; if(mi<0||mi>11) return iso; return parseInt(p[2],10)+" "+mois[mi]+" "+p[0]; }
function _crewBy(crew, jobs){ if(!Array.isArray(crew)) return []; const seen=new Set(); const out=[]; for(const c of crew){ if(jobs.includes(c.job)){ const nm=c.name; if(nm&&!seen.has(nm)){ seen.add(nm); out.push(nm); } } } return out; }

/* ── Rotten Tomatoes : cartes de score (% critiques / % public) + citations ── */
function _rtCards(rt) {
  const cards = [];
  const cls = v => v >= 60 ? "rt-fresh" : "rt-rotten";
  if (rt.critics != null) cards.push(`<a class="dx-rate dx-rate-rt ${cls(rt.critics)}" href="${esc(rt.url || "#")}" target="_blank" rel="noopener">
    <div class="dx-rate-src">Rotten Tomatoes${rt.critics_certified ? ` <span class="rt-cert" title="Certified Fresh">✓</span>` : ""}</div>
    <div class="dx-rate-val">${rt.critics}<small>%</small></div>
    <div class="dx-rate-sub">${esc(rt.critics_label || "Critiques")}</div></a>`);
  if (rt.audience != null) cards.push(`<div class="dx-rate dx-rate-pop ${cls(rt.audience)}">
    <div class="dx-rate-src">Note du public</div>
    <div class="dx-rate-val">${rt.audience}<small>%</small></div>
    <div class="dx-rate-sub">${esc(rt.audience_label || "Spectateurs")}</div></div>`);
  return cards.join("");
}
function _rtQuote(r) {
  const s = r.sentiment === "POSITIVE" ? "rtq-pos" : (r.sentiment === "NEGATIVE" ? "rtq-neg" : "");
  return `<div class="rtq ${s}">
    <p class="rtq-quote">« ${esc(r.quote)} »</p>
    <div class="rtq-by">${esc(r.critic || "Critique")}${r.publication ? ` — <b>${esc(r.publication)}</b>` : ""}</div>
  </div>`;
}
// chips compactes (fiche « Demander ») : TMDB + RT critiques + RT public
function _rtChips(rt, tmdbVote) {
  const chips = [];
  if (tmdbVote > 0) chips.push(`<span class="rqd-score"><b>${parseFloat(tmdbVote).toFixed(1)}</b><i>TMDB</i></span>`);
  if (rt && rt.found && rt.critics != null) chips.push(`<span class="rqd-score ${rt.critics >= 60 ? "ok" : "ko"}"><b>${rt.critics}%</b><i>Critiques</i></span>`);
  if (rt && rt.found && rt.audience != null) chips.push(`<span class="rqd-score ${rt.audience >= 60 ? "ok" : "ko"}"><b>${rt.audience}%</b><i>Public</i></span>`);
  return chips.join("");
}

/* ── Langues RÉELLES du fichier dans la carte d'infos (DET-04) ──
   Pistes audio (ffprobe côté serveur) + sous-titres (fichiers voisins, pistes
   intégrées, Whisper). Chargées après l'affichage ; ligne masquée si l'info manque. */
const _LANG3 = { fre:"Français", fra:"Français", eng:"Anglais", spa:"Espagnol", ger:"Allemand", deu:"Allemand",
  ita:"Italien", jpn:"Japonais", kor:"Coréen", chi:"Chinois", zho:"Chinois", rus:"Russe", por:"Portugais",
  hin:"Hindi", ara:"Arabe", dut:"Néerlandais", nld:"Néerlandais", swe:"Suédois", dan:"Danois", nor:"Norvégien",
  fin:"Finnois", pol:"Polonais", tur:"Turc", cze:"Tchèque", ces:"Tchèque", gre:"Grec", ell:"Grec", heb:"Hébreu", tha:"Thaï" };
// Nom de langue canonique (FR) à partir d'un libellé de piste : « Français French »,
// « English (SDH) », « fre »… → « Français », « Anglais ». Sinon le libellé nettoyé.
const _LANG_WORDS = { "français":"Français", francais:"Français", french:"Français", fre:"Français", fra:"Français", vf:"Français", vff:"Français", vfq:"Français",
  anglais:"Anglais", english:"Anglais", eng:"Anglais", espagnol:"Espagnol", spanish:"Espagnol", spa:"Espagnol", castellano:"Espagnol",
  allemand:"Allemand", german:"Allemand", deutsch:"Allemand", ger:"Allemand", italien:"Italien", italian:"Italien", ita:"Italien",
  japonais:"Japonais", japanese:"Japonais", jpn:"Japonais", "coréen":"Coréen", korean:"Coréen", kor:"Coréen", chinois:"Chinois", chinese:"Chinois",
  russe:"Russe", russian:"Russe", portugais:"Portugais", portuguese:"Portugais", "néerlandais":"Néerlandais", dutch:"Néerlandais", arabe:"Arabe", arabic:"Arabe" };
// Noms de langue écrits dans leur propre alphabet (libellés de sous-titres) → français
const _LANG_NATIVE = { "ภาษาไทย": "Thaï", "tiếng việt": "Vietnamien", "فارسی": "Persan", "العربية": "Arabe", "עברית": "Hébreu",
  "한국어": "Coréen", "日本語": "Japonais", "中文": "Chinois", "русский": "Russe", "ελληνικά": "Grec", "magyar": "Hongrois",
  "română": "Roumain", "polski": "Polonais", "türkçe": "Turc", "čeština": "Tchèque", "bahasa indonesia": "Indonésien", "bahasa melayu": "Malais" };
let _langDisplay = null;
function _canonLang(label) {
  const clean = String(label || "").replace(/\s*\(.*?\)\s*/g, " ").trim();
  const low = clean.toLowerCase();
  if (_LANG_NATIVE[low]) return _LANG_NATIVE[low];
  for (const tok of low.split(/[^a-zà-ÿ]+/i)) { if (_LANG_WORDS[tok]) return _LANG_WORDS[tok]; if (_LANG3[tok]) return _LANG3[tok]; }
  // Code brut (« per », « vie », « hu ») → nom français via Intl (fiche v3 : plus de codes affichés)
  if (/^[a-z]{2,3}$/.test(low)) {
    try {
      _langDisplay = _langDisplay || new Intl.DisplayNames([window.cvI18n?.isEn ? "en" : "fr"], { type: "language" });
      const n = _langDisplay.of(low);
      if (n && n.toLowerCase() !== low) return n.charAt(0).toUpperCase() + n.slice(1);
    } catch (_) {}
  }
  return clean;
}
function _uniqueLabels(list, max = 6) {
  const out = [], seen = new Set();
  for (const l of list) {
    const k = String(l || "").trim(); if (!k) continue;
    const n = k.toLowerCase(); if (seen.has(n)) continue;
    seen.add(n); out.push(k);
  }
  return out.length > max ? out.slice(0, max).join(", ") + ` +${out.length - max}` : out.join(", ");
}
function _fillDetailTracks(fp) {
  const card = $("detail-info-card");
  if (!card || !fp) return;
  card.dataset.fp = fp;
  const addRow = (k, v) => {
    if (!v || card.dataset.fp !== fp) return;            // une autre fiche s'est ouverte
    // Les pistes réelles se rangent AVANT la ligne « Fichier » (lecture logique).
    const html = _cvFactHtml(k, esc(v));
    const fileRow = card.querySelector('[data-fact="Fichier"]');
    if (fileRow) fileRow.insertAdjacentHTML("beforebegin", html); else card.insertAdjacentHTML("beforeend", html);
  };
  Promise.all([
    _withTimeout(API.audioTracks(fp), 15000),
    _withTimeout(API.subtitles(fp), 15000),
  ]).then(([aud, subs]) => {
    if (card.dataset.fp !== fp) return;
    const audLangs = (Array.isArray(aud) ? aud : []).map(t => {
      const code = String(t.lang || "").toLowerCase();
      return _LANG3[code] || _langName(code.length === 2 ? code : "") || _canonLang(String(t.label || "").split(" · ")[0]);
    }).filter(x => x && x !== "UND" && !/^(audio|piste|track)\b/i.test(x));   // « Audio : Audio » n'apprend rien
    // « Français (Whisper SDH) », « English (forcé) »… → langue seule, sans doublon
    const subLangs = (Array.isArray(subs) ? subs : []).map(s => _canonLang(s.label || s.name || "")).filter(Boolean);
    if (audLangs.length) addRow("Audio", _uniqueLabels(audLangs.map(_langLabel)));
    if (subLangs.length) addRow("Sous-titres", _uniqueLabels(subLangs.map(_langLabel)));
    // Langues RÉELLES en pastilles dans la ligne de méta : VF si une piste française,
    // VOSTFR si pas de VF mais des sous-titres français (DESIGN_SYSTEM §6.5 « tech »).
    const hasVF = audLangs.includes("Français"), hasSTFR = subLangs.includes("Français");
    const meta = $("detail-meta");
    if (meta && meta.dataset.fp === fp) {
      if (hasVF) meta.insertAdjacentHTML("beforeend", `<span class="cv-badge cv-badge--tech">VF</span>`);
      if (hasSTFR && (!hasVF || audLangs.length > 1)) meta.insertAdjacentHTML("beforeend", `<span class="cv-badge cv-badge--tech">VOSTFR</span>`);
    }
  });
}

/* ── « Vu / non vu » d'un film (menu contextuel, fiche, carte Reprendre — vu-06) ── */
async function _setMovieWatched(fp, watched) {
  const ns = watched ? "watched" : "unwatched";
  await API.setWatchStatus(fp, ns);
  if (watched) { try { await API.resetProgress(fp); } catch (_) {} }   // vu → retiré de « Reprendre »
  const m = _movieByFp(fp);
  if (m) m.watch_status = ns;
  if (watched) App.progress.delete(String(fp).toLowerCase());
  _applyCardState(fp);
  if (App.view === "movies" && App.filter.watched) renderMovies();
  if (window.refreshInProgress) window.refreshInProgress();
}
function _bindMovieWatchedBtn(fp, m) {
  const btn = $("detail-watched-btn");
  if (!btn) return;
  const lm = _movieByFp(fp);
  let watched = lm ? _isMovieWatched(lm) : m.watch_status === "watched";
  const paint = () => {
    btn.classList.toggle("active", watched);
    btn.setAttribute("aria-pressed", watched ? "true" : "false");
    btn.title = watched ? "Vu — marquer comme non vu" : "Marquer comme vu";
  };
  paint();
  btn.onclick = async () => {
    const nv = !watched;
    watched = nv; paint();
    try {
      await _setMovieWatched(fp, nv);
      toast(nv ? "Marqué comme vu" : "Marqué non vu");
      // La ligne d'état et le CTA (« Revoir ») suivent tout de suite (fiche v3).
      if (m) m.watch_status = nv ? "watched" : "unwatched";
      if (_movieDetailFp === fp) _cvMovieState(m, fp, _movieDetailSeq);
    }
    catch (_) { watched = !nv; paint(); toast("Impossible de modifier l'état « vu »", "error"); }
  };
}

/* ══════════════ FICHES v3 (lot W4) — socle commun film / série / personne ══════════════
   DESIGN_SYSTEM §6.10-6.12, D9. Couche : modale sur desktop (≥ 1024), page plein écran
   ailleurs (la mise en page est 100 % CSS, detail.css). Accessibilité (A11Y-01) :
   role=dialog dans le HTML, Échap ferme la couche la plus haute, focus piégé, focus
   rendu au déclencheur, `inert` sur la coque. Route #/film/:tmdb et #/serie/:clé
   posée sur l'entrée navPush : Retour du navigateur = fermer. */
const _CV_IC = {
  play:    '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M7 4.6v14.8a1 1 0 0 0 1.5.86l12.3-7.4a1 1 0 0 0 0-1.72L8.5 3.74A1 1 0 0 0 7 4.6z"/></svg>',
  replay:  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/></svg>',
  restart: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 5v14"/><path d="M19 5.5v13a.8.8 0 0 1-1.2.7L9.5 12.7a.8.8 0 0 1 0-1.4l8.3-6.5a.8.8 0 0 1 1.2.7z"/></svg>',
  chevL:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="15 18 9 12 15 6"/></svg>',
  chevR:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="9 18 15 12 9 6"/></svg>',
  chevD:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="6 9 12 15 18 9"/></svg>',
  x:       '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>',
  check:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg>',
  plus:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" aria-hidden="true"><line x1="12" y1="6" x2="12" y2="18"/><line x1="6" y1="12" x2="18" y2="12"/></svg>',
  more:    '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><circle cx="5" cy="12" r="1.9"/><circle cx="12" cy="12" r="1.9"/><circle cx="19" cy="12" r="1.9"/></svg>',
  star:    '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12 2.8l2.8 5.9 6.4.8-4.7 4.4 1.2 6.4L12 17.2l-5.7 3.1 1.2-6.4L2.8 9.5l6.4-.8z"/></svg>',
  cloudOff:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 3l18 18"/><path d="M8.5 6.2A6 6 0 0 1 17.7 10h.3a4 4 0 0 1 2.5 7.1"/><path d="M17 19H7a5 5 0 0 1-1.5-9.8"/></svg>',
  layers:  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3l9 5-9 5-9-5 9-5z"/><path d="M3 13l9 5 9-5"/></svg>',
  tv:      '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2.5" y="6.5" width="19" height="13" rx="2"/><path d="M8 2.5l4 4 4-4"/></svg>',
};

/* ── Formats (temps restant, jamais de pourcentage seul — §6.3) ── */
function _cvDur(secs) {
  const m = Math.max(1, Math.round((+secs || 0) / 60));
  if (m < 60) return m + " min";
  const h = Math.floor(m / 60), r = m % 60;
  if (window.cvI18n?.isEn) return r ? `${h}h ${r}m` : `${h}h`;
  return r ? `${h} h ${String(r).padStart(2, "0")}` : `${h} h`;
}
function _cvRuntime(min) { min = +min || 0; return min > 0 ? _cvDur(min * 60) : ""; }
function _cvNum(v, d = 1) { return window.cvI18n?.isEn ? (+v || 0).toFixed(d) : (+v || 0).toFixed(d).replace(".", ","); }
function _cvSE(s, e) {
  if (window.cvI18n?.isEn) return (+s ? `S${+s}` : "Specials") + ` · E${+e || 0}`;
  return (+s ? `S${+s}` : "Hors-série") + ` · É${+e || 0}`;
}
const _CV_MOIS = ["janv.", "févr.", "mars", "avr.", "mai", "juin", "juil.", "août", "sept.", "oct.", "nov.", "déc."];
function _cvDateShort(iso) {            // « 12 févr. 2017 »
  const p = String(iso || "").split("-"); if (p.length < 3) return "";
  const mi = parseInt(p[1], 10) - 1; if (mi < 0 || mi > 11) return "";
  if (window.cvI18n?.isEn) return new Date(+p[0], mi, parseInt(p[2], 10)).toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" });
  return `${parseInt(p[2], 10)} ${_CV_MOIS[mi]} ${p[0]}`;
}
function _cvDateTs(ts) {                // horodatage epoch (s) → « 12 mars 2026 »
  const d = new Date((+ts || 0) * 1000); if (!+ts || isNaN(d)) return "";
  if (window.cvI18n?.isEn) return d.toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric" });
  const mois = ["janvier","février","mars","avril","mai","juin","juillet","août","septembre","octobre","novembre","décembre"];
  return `${d.getDate()} ${mois[d.getMonth()]} ${d.getFullYear()}`;
}
/* Vide une iframe de bande-annonce SANS créer d'entrée d'historique. Changer le `src`
   d'une iframe déjà chargée (about:blank → "" par exemple) ajoute une entrée à
   l'historique de la PAGE : le Retour suivant (Échap → history.back) renaviguait
   l'iframe cachée au lieu de fermer la fiche (mesuré : 1er Échap sans effet). Déjà
   vide → rien ; sinon l'iframe est remplacée par une copie vierge (même id). */
function _cvBlankIframe(f) {
  if (!f) return f;
  const cur = f.getAttribute("src");
  if (!cur || cur === "about:blank") return f;
  const n = f.cloneNode(false);
  n.removeAttribute("src");
  n._wrapId = f._wrapId; n._imgId = f._imgId;
  f.replaceWith(n);
  return n;
}
/* Même piège avec la bande-annonce YouTube du billboard : pauseHero() remet son src à
   about:blank juste APRÈS le pushState de la fiche → l'entrée de l'iframe passait devant
   celle de la fiche et le 1er Échap / Retour ne fermait rien. On la vide sans navigation
   AVANT d'empiler la route (le billboard la recharge dans une iframe neuve ensuite). */
function _cvQuietHeroIframe() {
  const f = $("hero-iframe");
  if (!f || !f.getAttribute("src") || f.getAttribute("src") === "about:blank") return;
  f.onload = null;
  if (f._heroFallbackTimer) { clearTimeout(f._heroFallbackTimer); delete f._heroFallbackTimer; }
  _cvBlankIframe(f);
}
function _cvHue(s) { let h = 0; for (const c of String(s || "")) h = (h * 31 + c.charCodeAt(0)) >>> 0; return h % 360; }
function _cvInitials(name) {
  return String(name || "?").split(/\s+/).filter(Boolean).slice(0, 2).map(w => w[0]).join("").toUpperCase() || "?";
}
function _cvHeroSize() { return window.innerWidth < 600 ? "w780" : (document.documentElement.classList.contains("tv") ? "original" : "w1280"); }
function _cvReducedMotion() {
  return document.body.classList.contains("no-animations") || document.documentElement.classList.contains("cv-reduce-motion")
      || (window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches);
}
// Bande-annonce muette en fond : desktop à pointeur fin seulement (jamais mobile, TV,
// PerfMode ni mouvement réduit — §6.9 / §8.3). Ailleurs : au tap, en plein écran.
function _cvCanAutoTrailer() {
  const h = document.documentElement;
  return !!(window.matchMedia && matchMedia("(hover: hover) and (pointer: fine) and (min-width: 1024px)").matches)
      && !h.classList.contains("tv") && !h.classList.contains("perf") && !_cvReducedMotion();
}

/* ── Libellé du CTA blanc : icône + libellé + complément (« · reste 42 min ») ── */
function _cvSetCta(btn, icon, label, sub = "") {
  if (!btn) return;
  btn.innerHTML = `${_CV_IC[icon] || _CV_IC.play}<span class="cv-detail__cta-label">${esc(label)}</span>${sub ? `<span class="cv-detail__cta-sub cv-tnum">· ${esc(sub)}</span>` : ""}`;
  btn.setAttribute("aria-label", sub ? `${label}, ${sub}` : label);   // libellé déjà passé par tr() chez l'appelant
  btn.removeAttribute("aria-disabled");
}
function _cvFactHtml(k, vHtml) {
  return `<div class="cv-detail__fact" data-fact="${esc(k)}"><dt>${esc(k)}</dt><dd>${vHtml}</dd></div>`;
}
function _cvFactsHtml(rows) { return rows.filter(r => r && r[1]).map(r => _cvFactHtml(r[0], r[2] ? r[1] : esc(r[1]))).join(""); }

/* ── Couches : pile des fiches ouvertes, inert, focus rendu, piège Tab, Échap ── */
const _cvLayers = [];
/* Retour d'une fiche ouverte depuis la RECHERCHE (§6.13, §6.15) : le panneau de
   recherche est fermé quand la fiche s'ouvre, le déclencheur n'existe donc plus.
   _soOpenItem note la requête ; si l'utilisateur REFERME la fiche (✕, Échap, Retour,
   fond), la recherche se rouvre avec sa requête et le focus revient sur le résultat
   (clavier / TV). Une fermeture pour lancer la lecture, suivre un genre, une saga…
   ne rouvre rien. */
let _cvSearchOrigin = null;
let _cvUserDismiss = false;     // posé par les fermetures voulues par l'utilisateur
function _cvNoteSearchOrigin(q, scope, key) {
  _cvSearchOrigin = q ? { q: String(q), scope: scope || "all", key: String(key || ""), at: Date.now() } : null;
}
function _cvDismissDetail(kind) {
  _cvUserDismiss = true;
  // La fiche cesse TOUT DE SUITE d'être une couche modale pour tv-nav.js : sinon, sur
  // la touche Retour de la télécommande, son filet (« couche toujours là 60 ms après
  // Échap → history.back() ») reculait une 2e fois pendant le fondu et refermait la
  // recherche qu'on venait de rouvrir (ou la section d'origine).
  const ov = $(kind === "tv" ? "series-overlay" : "detail-overlay");
  if (ov && ov.hasAttribute("aria-modal")) ov.setAttribute("aria-modal", "false");
  if (kind === "tv") closeSeriesDetail(); else closeMovieDetail();
}
function _cvReturnToSearch(from) {
  if (!from || !from.q || typeof _openSearch !== "function" || !searchOverlay) return false;
  if (_cvLayers.length || _cvHigherLayerOpen() || (typeof _soIsOpen === "function" && _soIsOpen())) return false;
  const po = $("player-overlay");
  if (po && !po.classList.contains("hidden")) return false;
  [searchInput, soInput].forEach(i => { if (i) i.value = from.q; });
  _openSearch({ scope: from.scope });
  if (!_cvKeyboardIntent()) return true;          // souris / doigt : pas de focus (ni clavier virtuel)
  let tries = 0;
  const focusIt = () => {
    let el = null;
    if (from.key) { try { el = searchOverlay.querySelector(`[data-sr][data-key="${CSS.escape(from.key)}"]:not([data-act])`); } catch (_) {} }
    if (el && el.offsetParent !== null) { try { el.focus({ preventScroll: true }); el.scrollIntoView({ block: "nearest" }); } catch (_) {} return; }
    if (++tries < 6) { setTimeout(focusIt, 120); return; }     // résultats encore en calcul
    const f = _soField(); if (f) { try { f.focus({ preventScroll: true }); } catch (_) {} }
  };
  requestAnimationFrame(focusIt);
  return true;
}
function _cvLayerOpen(ov) {
  const i = _cvLayers.indexOf(ov);
  if (i >= 0) _cvLayers.splice(i, 1);
  const ae = document.activeElement;
  if (i < 0 && ae && ae !== document.body && !ov.contains(ae)) ov._cvOpener = ae;
  if (i < 0) {
    const so = _cvSearchOrigin;
    ov._cvSearchFrom = (so && Date.now() - so.at < 4000 && !_cvLayers.length) ? so : null;
  }
  _cvSearchOrigin = null;
  _cvUserDismiss = false;
  if (ov.hasAttribute("aria-modal")) ov.setAttribute("aria-modal", "true");   // cf. _cvLayerClose
  _cvLayers.push(ov);
  _cvLayers.forEach((l, k) => l.classList.toggle("cv-detail-layer--top", k === _cvLayers.length - 1));
  _cvSetInert(true);
  _cvSyncPageChrome();
}
function _cvLayerClose(ov) {
  const i = _cvLayers.indexOf(ov);
  if (i < 0) return;
  _cvLayers.splice(i, 1);
  // plus une couche modale pendant son fondu de sortie (tv-nav.js : filet du Retour)
  if (ov.hasAttribute("aria-modal")) ov.setAttribute("aria-modal", "false");
  _cvLayers.forEach((l, k) => l.classList.toggle("cv-detail-layer--top", k === _cvLayers.length - 1));
  if (!_cvLayers.length) _cvSetInert(false);
  _cvSyncPageChrome();
  const op = ov._cvOpener; ov._cvOpener = null;
  const from = ov._cvSearchFrom; ov._cvSearchFrom = null;
  const dismissed = _cvUserDismiss; _cvUserDismiss = false;
  // Focus rendu à la carte d'origine (§7.6), jamais au <body> ; fiche ouverte depuis
  // la recherche et refermée par l'utilisateur → la recherche revient, avec sa requête.
  setTimeout(() => {
    if (from && dismissed && _cvReturnToSearch(from)) return;
    if (op && op.isConnected && typeof op.focus === "function" && !op.closest("[inert]")) { try { op.focus({ preventScroll: true }); } catch (_) {} }
    else if (_cvLayers.length) _cvFocusInitial(_cvLayers[_cvLayers.length - 1]);
  }, 0);
}
function _cvSetInert(on) {
  document.querySelectorAll("#main, #sidebar, nav.cv-tabbar").forEach(el => {
    if (on) el.setAttribute("inert", ""); else el.removeAttribute("inert");
  });
  document.body.classList.toggle("cv-modal-open", on);
}
function _cvFocusables(root) {
  return [...root.querySelectorAll('a[href], button:not([disabled]), select:not([disabled]), input:not([disabled]), textarea, summary, [tabindex]:not([tabindex="-1"])')]
    .filter(el => !el.closest("[hidden], .hidden, [inert]") && el.getClientRects().length > 0);
}
// Focus initial = CTA (Reprendre / Lecture / Revoir), sinon le premier actionnable.
function _cvFocusInitial(ov) {
  if (_cvHigherLayerOpen()) return;
  const cta = ov.querySelector(".cv-detail__cta .cv-btn--play");
  const el = (cta && cta.getClientRects().length) ? cta : _cvFocusables(ov)[0];
  if (el) { try { el.focus({ preventScroll: true }); } catch (_) {} }
}
// Une couche PLUS HAUTE que les fiches est-elle ouverte (elle gère sa propre touche) ?
function _cvHigherLayerOpen() {
  const vis = id => { const el = $(id); return !!(el && !el.classList.contains("hidden")); };
  if (_soIsOpen() || _cvMoreIsOpen()) return true;
  const profilePanel = $("user-quick-panel");
  if (profilePanel && !profilePanel.classList.contains("hidden")) return true;
  if (vis("trailer-fs") || vis("actor-overlay") || vis("rqd-overlay")) return true;
  const po = $("player-overlay");
  if (po && !po.classList.contains("hidden") && !po.classList.contains("minimized")) return true;
  return !!($("activity-modal") || $("ost-modal") || document.querySelector(".cv-detail-sheet, dialog.cv-video-social[open]"));
}
document.addEventListener("keydown", e => {
  if (!_cvLayers.length) return;
  const top = _cvLayers[_cvLayers.length - 1];
  // Le focus peut être sorti du titre devenu invisible : réveiller la fiche
  // avant de calculer les cibles de Tab, même si l'événement vient du body.
  if (!_cvHigherLayerOpen()) _cvCinemaWake(top.id === "series-overlay" ? "tv" : "movie", e);
  if (e.key === "Escape") {
    if ($("app-ctx")) { _closeAppCtx(); e.preventDefault(); return; }
    if (_cvHigherLayerOpen() || e.defaultPrevented) return;
    e.preventDefault();
    // TV : Retour depuis les onglets (héros réduit) remonte d'abord au CTA (§6.10)
    const tm = top.querySelector(".cv-detail");
    if (tm && tm.classList.contains("is-tv-down")) { _cvTvUp(tm); return; }
    _cvDismissDetail(top.id === "series-overlay" ? "tv" : "movie");
  } else if (e.key === "Tab") {
    if (_cvHigherLayerOpen()) return;
    if (_soIsOpen() || _cvMoreIsOpen() || !$("user-quick-panel")?.classList.contains("hidden")) return;
    const f = _cvFocusables(top);
    if (!f.length) return;
    const first = f[0], last = f[f.length - 1];
    if (!top.contains(document.activeElement)) { e.preventDefault(); first.focus(); }
    else if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
    else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
  }
});

/* ── TV 10-foot (§6.10, §6.11) ────────────────────────────────────────────────
   En haut : héros plein cadre, colonne gauche, focus sur le CTA ; le corps de la
   fiche n'est pas affiché. ↓ depuis la dernière ligne (actions) : le héros se réduit
   à 35 % (300 ms), les onglets « Épisodes · Similaires · Détails » apparaissent et
   seul le panneau choisi est rendu (les rangées défilent, la page ne saute pas).
   ↑ ou Retour depuis les onglets : retour au héros, focus sur le CTA. ←/→ sur les
   onglets changent de panneau ; dans la rangée d'épisodes, ←/→ vont d'épisode en
   épisode (le ⋯ reste atteignable par ↑). Écoute en CAPTURE sur window, enregistrée
   avant tv-nav.js : ce qui est traité ici ne lui parvient pas. */
const _CV_TVTABS = { episodes: "Épisodes", similar: "Similaires", details: "Détails" };
function _cvIsTv() { return document.documentElement.classList.contains("tv"); }
function _cvTvTabsEl(modal) { return modal ? modal.querySelector(".cv-detail__tvtabs") : null; }
function _cvTvSections(modal, key) {
  return [...modal.querySelectorAll(".cv-detail__body > [data-tvtab]")].filter(s => s.dataset.tvtab === key);
}
function _cvTvAvailable(modal) {
  return ["episodes", "similar", "details"].filter(k => _cvTvSections(modal, k).some(s =>
    !s.classList.contains("hidden") && !s.hidden && (k !== "episodes" || !!s.querySelector(".cv-episode, .cv-episodes__empty"))));
}
function _cvTvRenderTabs(modal, want) {
  const tabs = _cvTvTabsEl(modal);
  if (!tabs) return;
  const keys = _cvTvAvailable(modal);
  const active = keys.includes(want) ? want : (keys.includes(modal.dataset.tvtab) ? modal.dataset.tvtab : keys[0] || "details");
  const had = tabs.contains(document.activeElement);
  tabs.innerHTML = keys.map(k => `<button type="button" role="tab" class="cv-seg__item cv-detail__tvtab" data-tvtab-btn="${k}"
      aria-selected="${k === active}" tabindex="${k === active ? 0 : -1}">${esc(_CV_TVTABS[k])}</button>`).join("");
  modal.dataset.tvtab = active;
  if (had) { const b = tabs.querySelector('[aria-selected="true"]'); if (b) b.focus({ preventScroll: true }); }
  if (!tabs._cvBound) {
    tabs._cvBound = true;
    tabs.addEventListener("click", e => {
      const b = e.target.closest("[data-tvtab-btn]");
      if (b) _cvTvSelect(modal, b.dataset.tvtabBtn, true);
    });
  }
}
// Une section arrive après coup (similaires, saga) : onglets mis à jour si visibles
function _cvTvRefresh(modal) { if (modal && modal.classList.contains("is-tv-down")) _cvTvRenderTabs(modal, modal.dataset.tvtab); }
function _cvTvSelect(modal, key, focusTab) {
  modal.dataset.tvtab = key;
  _cvTvTabsEl(modal).querySelectorAll("[data-tvtab-btn]").forEach(b => {
    const on = b.dataset.tvtabBtn === key;
    b.setAttribute("aria-selected", on ? "true" : "false");
    b.tabIndex = on ? 0 : -1;
    if (on && focusTab) b.focus({ preventScroll: true });
  });
  const ov = modal.parentElement; if (ov) ov.scrollTop = 0;
  requestAnimationFrame(() => {
    _cvTvSections(modal, key).forEach(s => s.querySelectorAll(".cv-detail__rail").forEach(r => { if (r._cvRailUpd) r._cvRailUpd(); }));
    if (key === "episodes") _cvTvPlaceEpisodes(modal);
  });
}
// Rangée d'épisodes positionnée sur l'épisode à reprendre / à suivre (masquée en haut,
// elle n'avait pas de géométrie quand showSeason l'a remplie).
function _cvTvPlaceEpisodes(modal) {
  const list = modal.querySelector(".cv-episodes");
  if (!list || list.contains(document.activeElement)) return;
  const last = modal._cvTvLastEp;
  const li = (last && last.isConnected && list.contains(last) && last.closest(".cv-episode"))
    || list.querySelector(".cv-episode.is-cta") || list.querySelector(".cv-episode");
  if (li) list.scrollLeft = Math.max(0, li.offsetLeft - list.offsetLeft - parseFloat(getComputedStyle(list).paddingLeft || "0"));
}
// Carte tenue à la gouttière (comme les rangées Netflix TV), défilement HORIZONTAL seul
function _cvTvShowEp(list, li, smooth) {
  if (!list || !li) return;
  const left = Math.max(0, li.offsetLeft - list.offsetLeft - parseFloat(getComputedStyle(list).paddingLeft || "0"));
  try { list.scrollTo({ left, behavior: smooth && !_cvReducedMotion() ? "smooth" : "auto" }); } catch (_) { list.scrollLeft = left; }
}
// Épisode à focaliser en entrant dans la rangée : le dernier visité, sinon celui du CTA
function _cvTvEpisodeTarget(modal) {
  const list = modal.querySelector(".cv-episodes");
  if (!list) return null;
  const last = modal._cvTvLastEp;
  if (last && last.isConnected && list.contains(last)) return last;
  return list.querySelector(".cv-episode.is-cta .cv-episode__main") || list.querySelector(".cv-episode__main, .cv-episodes__empty button");
}
function _cvTvFirstInPanel(modal) {
  const key = modal.dataset.tvtab;
  if (key === "episodes") { const m = _cvTvEpisodeTarget(modal); if (m) return m; }
  const last = modal._cvTvLast && modal._cvTvLast[key];
  if (last && last.isConnected && modal.contains(last) && last.getClientRects().length && !last.closest("[hidden], .hidden")) return last;
  const items = _cvTvSections(modal, key).flatMap(s => _cvFocusables(s));
  // Détails : la distribution d'abord (le « Plus » du synopsis reste à ↑)
  return (key === "details" && modal.querySelector('[data-tvtab="details"] .cv-detail__person')) || items[0] || null;
}
function _cvTvDown(modal, key, opts = {}) {
  const ov = modal.parentElement;
  const tabs = _cvTvTabsEl(modal);
  if (!tabs) return;
  if (!modal._cvTvLast) modal._cvTvLast = {};
  if (!modal._cvTvWatch) {
    modal._cvTvWatch = true;
    // mémorise le dernier élément focalisé de chaque panneau (retour ↓ depuis les onglets)
    modal.addEventListener("focusin", e => {
      const s = e.target.closest && e.target.closest(".cv-detail__body > [data-tvtab]");
      if (s && modal.classList.contains("is-tv-down")) modal._cvTvLast[s.dataset.tvtab] = e.target;
      if (e.target.classList && e.target.classList.contains("cv-episode__main")) modal._cvTvLastEp = e.target;
    });
  }
  _cvTvRenderTabs(modal, key || modal._cvTvKey || (modal.dataset.kind === "tv" ? "episodes" : "similar"));
  tabs.hidden = false;
  modal.classList.add("is-tv-down");
  if (ov) ov.scrollTop = 0;
  requestAnimationFrame(() => {
    if (modal.dataset.tvtab === "episodes") _cvTvPlaceEpisodes(modal);
    _cvTvSections(modal, modal.dataset.tvtab).forEach(s => s.querySelectorAll(".cv-detail__rail").forEach(r => { if (r._cvRailUpd) r._cvRailUpd(); }));
    if (opts.noFocus) return;
    const el = _cvTvFirstInPanel(modal) || tabs.querySelector('[aria-selected="true"]');
    // Pas de scrollIntoView vertical : le héros est encore en train de se réduire (300 ms),
    // la page défilait de ~370 px pour rien. La rangée est déjà placée horizontalement.
    if (el) { try { el.focus({ preventScroll: true }); } catch (_) {} }
  });
}
function _cvTvUp(modal, opts = {}) {
  if (!modal.classList.contains("is-tv-down")) return;
  modal._cvTvKey = modal.dataset.tvtab;
  modal.classList.remove("is-tv-down");
  const tabs = _cvTvTabsEl(modal); if (tabs) tabs.hidden = true;
  const ov = modal.parentElement;
  if (ov) { ov.scrollTop = 0; if (!opts.noFocus) _cvFocusInitial(ov); }
}
function _cvTvReset(modal) {
  if (!modal) return;
  modal.classList.remove("is-tv-down");
  delete modal.dataset.tvtab;
  modal._cvTvKey = null; modal._cvTvLast = {}; modal._cvTvLastEp = null;
  const tabs = _cvTvTabsEl(modal); if (tabs) { tabs.hidden = true; tabs.innerHTML = ""; }
}
window.addEventListener("keydown", e => {
  if (!_cvIsTv() || !_cvLayers.length || e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey) return;
  // Touche Retour de la télécommande (Retour arrière, GoBack, 461 webOS, 10009 Tizen)
  // depuis les onglets : remonte au héros. Sans ça, tv-nav.js envoyait Échap (qui
  // remontait bien) puis, la fiche étant toujours ouverte, reculait l'historique 60 ms
  // plus tard → la fiche entière se fermait.
  const _bt = e.target;
  const _isBack = e.key === "BrowserBack" || e.key === "GoBack" || e.keyCode === 461 || e.keyCode === 10009
    || (e.key === "Backspace" && !(_bt && (/^(INPUT|TEXTAREA|SELECT)$/.test(_bt.tagName) || _bt.isContentEditable)));
  if (_isBack) {
    const tm = _cvLayers[_cvLayers.length - 1].querySelector(".cv-detail");
    if (tm && tm.classList.contains("is-tv-down") && !_cvHigherLayerOpen() && !$("app-ctx")) {
      e.preventDefault(); e.stopPropagation();
      _cvTvUp(tm);
    }
    return;
  }
  const dir = { ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right" }[e.key];
  if (!dir || _cvHigherLayerOpen() || $("app-ctx") || !window.cvNav) return;
  const ov = _cvLayers[_cvLayers.length - 1];
  const modal = ov.querySelector(".cv-detail");
  const t = document.activeElement;
  if (!modal || !t || !ov.contains(t) || modal.classList.contains("is-loading") || modal.classList.contains("is-error")) return;
  if (/^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName)) return;
  const take = () => { e.preventDefault(); e.stopPropagation(); };
  if (!modal.classList.contains("is-tv-down")) {
    const tb = modal.querySelector(".cv-detail__titleblock");
    if (dir !== "down" || !tb || !tb.contains(t)) return;
    if (cvNav.pick(t, "down", _cvFocusables(tb))) return;          // encore une ligne dessous : tv-nav
    take(); _cvTvDown(modal); return;
  }
  const tabs = _cvTvTabsEl(modal);
  if (tabs && tabs.contains(t)) {
    take();
    if (dir === "up") { _cvTvUp(modal); return; }
    if (dir === "down") {
      const el = _cvTvFirstInPanel(modal);
      if (el) {
        el.focus({ preventScroll: true });
        if (el.classList.contains("cv-episode__main")) _cvTvShowEp(el.closest(".cv-episodes"), el.closest(".cv-episode"), false);
        else el.scrollIntoView({ block: "nearest", inline: "nearest" });
      }
      return;
    }
    const all = [...tabs.querySelectorAll("[data-tvtab-btn]")];
    const n = all[all.indexOf(t) + (dir === "right" ? 1 : -1)];
    if (n) _cvTvSelect(modal, n.dataset.tvtabBtn, true);
    return;
  }
  // Rangée d'épisodes : ←/→ d'épisode en épisode (carte focalisée tenue à la gouttière),
  // ↑ = ⋯ de la carte puis la saison active, ↓ depuis ⋯ = retour à la carte.
  const list = t.closest(".cv-episodes");
  const seasonTab = () => modal.querySelector('#season-tabs [aria-selected="true"], #season-select');
  const spoilerButton = () => modal.querySelector("#series-spoilers-btn:not([hidden])");
  if (list && t.classList.contains("cv-episode__main")) {
    if (dir === "left" || dir === "right") {
      take();
      const mains = [...list.querySelectorAll(".cv-episode__main")];
      const n = mains[mains.indexOf(t) + (dir === "right" ? 1 : -1)];
      if (n) { n.focus({ preventScroll: true }); _cvTvShowEp(list, n.closest(".cv-episode"), true); }
      return;
    }
    if (dir === "up") {
      take();
      const menu = t.parentElement && t.parentElement.querySelector(".cv-episode__menu");
      const el = menu || seasonTab();
      if (el) el.focus({ preventScroll: true });
      return;
    }
  }
  if (list && t.classList.contains("cv-episode__menu")) {
    take();
    const li = t.closest(".cv-episode");
    if (dir === "up") { const el = seasonTab(); if (el) el.focus({ preventScroll: true }); return; }
    const lis = [...list.querySelectorAll(".cv-episode")];
    const target = dir === "down" ? li : lis[lis.indexOf(li) + (dir === "right" ? 1 : -1)];
    const m = target && target.querySelector(".cv-episode__main");
    if (m) { m.focus({ preventScroll: true }); _cvTvShowEp(list, target, true); }
    return;
  }
  if (t.closest("#season-tabs") && (dir === "up" || dir === "down")) {
    take();
    if (dir === "up") {
      const b = spoilerButton() || tabs?.querySelector('[aria-selected="true"]');
      if (b) b.focus({ preventScroll: true });
      ov.scrollTop = 0;
      return;
    }
    const el = _cvTvEpisodeTarget(modal);
    if (el) { el.focus({ preventScroll: true }); _cvTvShowEp(el.closest(".cv-episodes"), el.closest(".cv-episode"), false); }
    return;
  }
  if (t === spoilerButton() && (dir === "up" || dir === "down")) {
    take();
    const b = dir === "up" ? tabs?.querySelector('[aria-selected="true"]') : seasonTab();
    if (b) b.focus({ preventScroll: true });
    return;
  }
  if (dir === "up") {
    const panel = _cvTvSections(modal, modal.dataset.tvtab).flatMap(s => _cvFocusables(s));
    if (panel.includes(t) && !cvNav.pick(t, "up", panel)) {
      take();
      const b = tabs && tabs.querySelector('[aria-selected="true"]');
      if (b) { b.focus({ preventScroll: true }); ov.scrollTop = 0; }
    }
  }
}, true);
// Molette (TV pilotée à la souris) : ↓ ouvre les onglets, ↑ en haut revient au héros
["detail-overlay", "series-overlay"].forEach(id => {
  const ov = $(id);
  if (ov) ov.addEventListener("wheel", e => {
    if (!_cvIsTv()) return;
    const modal = ov.querySelector(".cv-detail");
    if (!modal || modal.classList.contains("is-loading")) return;
    if (e.deltaY > 0 && !modal.classList.contains("is-tv-down")) _cvTvDown(modal, null, { noFocus: true });
    else if (e.deltaY < 0 && modal.classList.contains("is-tv-down") && ov.scrollTop <= 0) _cvTvUp(modal, { noFocus: true });
  }, { passive: true });
});

/* ── Route #/film/:tmdb, #/serie/:clé (lien partageable ; Retour = fermer) ── */
function _cvRouteSet(hash) {
  try { if (hash && location.hash !== hash) history.replaceState(history.state, "", hash); } catch (_) {}
}
function _cvRouteClear() {
  try {
    if (/^#\/(film|serie)\//.test(location.hash) && !_cvLayers.length)   // retour à l'URL de la vue (routeur W1)
      history.replaceState(history.state, "", typeof _cvHashFor === "function" ? _cvHashFor(App.view || "home") : location.pathname + location.search);
  } catch (_) {}
}
// Ouverture depuis une URL (#/film/157336, #/serie/%3A%3A13%20Reasons%20Why) — aussi
// exposée pour la coque (lot W1) : window.cvOpenDetailRoute(location.hash).
window.cvOpenDetailRoute = function (hash) {
  const mt = /^#\/(film|serie)\/(.+)$/.exec(hash || "");
  if (!mt) return false;
  if (mt[1] === "serie") {
    const key = window.CvInvitations?.resolveSeriesRoute?.(mt[2], App.series);
    if (key === "") {
      toast("Cette série n’est pas accessible dans ta bibliothèque.");
      return false;
    }
    if (key) {
      openSeriesDetail(key, undefined, hash);
      return true;
    }
  }
  let id = mt[2]; try { id = decodeURIComponent(id); } catch (_) {}
  if (mt[1] === "serie") { openSeriesDetail(id); return true; }
  let tries = 0;
  const go = async () => {
    try { if (App.moviesReady) await App.moviesReady; } catch (_) {}
    const mv = (App.movies || []).find(x => String(x.tmdb_id) === String(id));
    if (mv) openMovieDetail(mv.file_path);
    else if (++tries < 40 && !(App.movies || []).length) setTimeout(go, 500);
    else toast("Ce film n'est pas dans ta bibliothèque");
  };
  go();
  return true;
};
// (Ouverture au démarrage depuis l'URL : routeur de la coque, _cvRouteInitial → cvOpenDetailRoute.)

let _sharedMovieRequest = 0;
async function _openSharedMovie() {
  const ref = window.CvInvitations?.currentFilm();
  const account = Auth.user?.id;
  if (!ref || account == null) return;
  const request = ++_sharedMovieRequest;
  const current = () => request === _sharedMovieRequest && Auth.user?.id === account && CvInvitations.currentFilm() === ref;
  // Le signal de connexion précède le lancement du chargement du catalogue.
  await new Promise(resolve => setTimeout(resolve, 0));
  try { await App.moviesReady; } catch (_) {}
  if (!current()) return;
  let movie;
  if (ref.startsWith("p")) {
    try {
      const result = await API.get(`/api/movies/share/${ref}`);
      movie = App.movies.find(item => item.file_path === result?.file_path);
    } catch (error) {
      if (!current()) return;
      if (!/^404\b/.test(error.message || "")) {
        toast("La fiche du film n’a pas pu être chargée.", "error");
        return;
      }
    }
  } else {
    movie = App.movies.find(item => String(item.tmdb_id) === ref);
  }
  if (!current()) return;
  CvInvitations.clearFilm(ref);
  if (movie?.file_path) openMovieDetail(movie.file_path);
  else toast("Ce film n’est pas accessible dans ta bibliothèque.");
}
document.addEventListener("cv:auth-changed", _openSharedMovie);
window.addEventListener("popstate", _openSharedMovie);
window.addEventListener("online", _openSharedMovie);
window.addEventListener("cv:invitation-open", event => {
  if (event.detail?.kind === "film") void _openSharedMovie();
});

/* ── Rangées de la fiche (distribution, saga, similaires) : flèches + clavier ── */
function _cvRail(track) {
  const rail = track && track.parentElement;
  if (!rail) return;
  if (!rail._cvRail) {
    rail._cvRail = true;
    const mk = dir => {
      const b = document.createElement("button");
      b.type = "button"; b.tabIndex = -1; b.setAttribute("aria-hidden", "true");
      b.className = `cv-detail__arrow cv-detail__arrow--${dir}`;
      b.innerHTML = dir === "prev" ? _CV_IC.chevL : _CV_IC.chevR;
      b.addEventListener("click", ev => {
        ev.stopPropagation();
        const step = Math.max(160, track.clientWidth * .85);
        track.scrollBy({ left: dir === "prev" ? -step : step, behavior: _cvReducedMotion() ? "auto" : "smooth" });
      });
      rail.appendChild(b);
      return b;
    };
    const prev = mk("prev"), next = mk("next");
    rail._cvRailUpd = () => {
      prev.classList.toggle("is-off", track.scrollLeft <= 4);
      next.classList.toggle("is-off", track.scrollLeft + track.clientWidth >= track.scrollWidth - 4);
    };
    track.addEventListener("scroll", rail._cvRailUpd, { passive: true });
    // ←/→ déplacent le focus d'une carte à l'autre (le clavier ne fait pas défiler la page)
    track.addEventListener("keydown", ev => {
      // déjà traité (tv-nav.js a déplacé le focus en capture) : sinon on sautait 2 cartes
      if (ev.defaultPrevented || (ev.key !== "ArrowRight" && ev.key !== "ArrowLeft")) return;
      const items = [...track.children].filter(c => c.matches("button, a"));
      const i = items.indexOf(document.activeElement);
      if (i < 0) return;
      const n = items[i + (ev.key === "ArrowRight" ? 1 : -1)];
      if (n) { ev.preventDefault(); n.focus(); n.scrollIntoView({ block: "nearest", inline: "nearest", behavior: _cvReducedMotion() ? "auto" : "smooth" }); }
    });
  }
  track.scrollLeft = 0;
  requestAnimationFrame(() => rail._cvRailUpd && rail._cvRailUpd());
}

/* ── Cartes de la fiche : titre (similaires, saga, filmographie) et personne ── */
function _cvTitleCard({ title, year, poster, owned, tmdbId, kind = "movie", attrs = "", sub = "", artOverlay = "" }) {
  const t = title || "";
  const meta = owned ? esc(sub || (year ? String(year) : "")) : CvHouseholdRequests.label(tmdbId, kind, "À demander");
  const art = poster
    ? `<img src="${poster}" alt="" loading="lazy" decoding="async" onerror="this.remove()" />`
    : "";
  return `<button type="button" class="cv-detail__card${owned ? "" : " is-request"}" ${attrs}
      aria-label="${esc(t)}${year ? ", " + esc(String(year)) : ""}${owned ? "" : tr(", absent de la bibliothèque, à demander")}">
    <span class="cv-detail__card-art" style="--h:${_cvHue(t)}"><span class="cv-detail__card-fallback" aria-hidden="true" data-no-tr>${esc(t)}</span>${art}${artOverlay}${owned ? "" : `<span class="cv-detail__req" aria-hidden="true">${_CV_IC.plus}</span>`}</span>
    <span class="cv-detail__card-title" data-no-tr>${esc(t)}</span>
    ${meta ? `<span class="cv-detail__card-meta">${meta}</span>` : ""}
  </button>`;
}
function _cvPersonCard(a) {
  const name = a.name || "";
  return `<button type="button" class="cv-detail__person" data-actor-name="${esc(name)}" data-actor-id="${esc(String(a.id || ""))}" data-character="${esc(a.character || "")}" data-profile="${esc(a.profile_path || "")}"
      aria-label="${esc(name)}${a.character ? ", " + esc(a.character) : ""}">
    <span class="cv-detail__person-photo" style="--h:${_cvHue(name)}"><span aria-hidden="true">${esc(_cvInitials(name))}</span>${a.profile_path ? `<img src="${API.imageUrl(a.profile_path, "w185")}" alt="" loading="lazy" decoding="async" onerror="this.remove()" />` : ""}</span>
    <span class="cv-detail__person-name" data-no-tr>${esc(name)}</span>
    ${a.character ? `<span class="cv-detail__person-role" data-no-tr>${esc(a.character)}</span>` : ""}
  </button>`;
}
function _cvFillCast(trackId, sectionId, cast) {
  const track = $(trackId), sec = $(sectionId);
  if (!track || !sec) return;
  const list = (cast || []).slice(0, 20);
  if (!list.length) { sec.classList.add("hidden"); return; }
  track.innerHTML = list.map(_cvPersonCard).join("");
  track.querySelectorAll(".cv-detail__person").forEach(b => b.addEventListener("click", () =>
    openActorPage(b.dataset.actorName, b.dataset.actorId, b.dataset.character, b.dataset.profile)));
  sec.classList.remove("hidden");
  _cvRail(track);
}

/* ── Notes : 3 tuiles max (TMDB, Rotten Tomatoes, public) — DET-09 ── */
function _cvNoteTile(src, val, unit, sub, mod = "", href = "") {
  const tag = href ? "a" : "div";
  return `<${tag} class="cv-detail__note${mod ? " cv-detail__note--" + mod : ""}"${href ? ` href="${esc(href)}" target="_blank" rel="noopener"` : ""}>
    <span class="cv-detail__note-src">${esc(src)}</span>
    <span class="cv-detail__note-val cv-tnum">${val}${unit ? `<small>${esc(unit)}</small>` : ""}</span>
    ${sub ? `<span class="cv-detail__note-sub">${esc(sub)}</span>` : ""}
  </${tag}>`;
}
function _cvRtTiles(rt) {
  const out = [];
  if (rt.critics != null) out.push(_cvNoteTile("Rotten Tomatoes" + (rt.critics_certified ? " ✓" : ""), rt.critics, "%", rt.critics_label || "Critiques", rt.critics >= 60 ? "fresh" : "rotten", rt.url || ""));
  if (rt.audience != null) out.push(_cvNoteTile("Public", rt.audience, "%", rt.audience_label || "Spectateurs", rt.audience >= 60 ? "fresh" : "rotten"));
  return out.join("");
}

/* ── « Fait partie de <univers> (n° 7 sur 34) » — contrat C7, page univers = lot W3 ── */
async function _cvFillUniverse(elId, tmdbId, type, alive) {
  const el = $(elId);
  if (!el) return;
  el.hidden = true; el.innerHTML = "";
  if (!(+tmdbId > 0) || !API.universesFor) return;
  let list = null;
  try { list = await API.universesFor(tmdbId, type); } catch (_) { return; }
  if (!alive() || !Array.isArray(list) || !list.length) return;
  el.innerHTML = list.slice(0, 3).map(u => `
    <button type="button" class="cv-detail__universe-item" data-universe="${esc(String(u.id))}">
      <span class="cv-detail__universe-ic" aria-hidden="true">${_CV_IC.layers}</span>
      <span class="cv-detail__universe-txt">
        <span class="cv-detail__universe-k">Fait partie de</span>
        <span class="cv-detail__universe-name">${esc(u.name || "")}</span>
        ${u.position && u.total ? `<span class="cv-detail__universe-pos cv-tnum">${tr("n° {n} sur {total}", { n: u.position, total: u.total })}</span>` : ""}
      </span>
      <span class="cv-detail__universe-chev" aria-hidden="true">${_CV_IC.chevR}</span>
    </button>`).join("");
  el.querySelectorAll("[data-universe]").forEach(b => b.addEventListener("click", () => {
    if (typeof window.openUniverse === "function") window.openUniverse(b.dataset.universe);
    else toast("La page des univers arrive bientôt");
  }));
  el.hidden = false;
}

/* ── Synopsis : 4 lignes + « Plus » qui ouvre une FEUILLE (jamais de dépliage en place) ── */
function _cvSynopsis(pId, btnId, title, text) {
  const p = $(pId), b = $(btnId);
  if (!p) return;
  p.textContent = text || "";
  p.hidden = !text;
  if (!b) return;
  b.classList.add("hidden");
  requestAnimationFrame(() => {
    if (text && p.scrollHeight > p.clientHeight + 4) {
      b.classList.remove("hidden");
      b.onclick = () => _cvTextSheet(title, text);
    }
  });
}
function _cvCloseSheet() {
  const s = document.querySelector(".cv-detail-sheet");
  if (s) { if (typeof s._cvClose === "function") s._cvClose(); else s.remove(); }
}
function _cvTextSheet(title, text) {
  _cvCloseSheet();
  const opener = document.activeElement;
  const ov = document.createElement("div");
  ov.className = "cv-detail-sheet";
  ov.setAttribute("role", "dialog"); ov.setAttribute("aria-modal", "true"); ov.setAttribute("aria-labelledby", "cv-sheet-title");
  ov.innerHTML = `<div class="cv-detail-sheet__panel">
      <div class="cv-detail-sheet__head"><h2 class="cv-detail-sheet__title" id="cv-sheet-title">${esc(title || "")}</h2>
        <button type="button" class="cv-detail-sheet__close" aria-label="Fermer">${_CV_IC.x}</button></div>
      <div class="cv-detail-sheet__body"><p>${esc(text || "")}</p></div>
    </div>`;
  document.body.appendChild(ov);
  const closeBtn = ov.querySelector(".cv-detail-sheet__close");
  const onKey = e => {
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); close(); }
    else if (e.key === "Tab") { e.preventDefault(); closeBtn.focus(); }
  };
  const close = () => {
    document.removeEventListener("keydown", onKey, true);
    ov.classList.remove("is-open");
    setTimeout(() => ov.remove(), 220);
    if (opener && opener.isConnected && opener.focus) { try { opener.focus({ preventScroll: true }); } catch (_) {} }
  };
  document.addEventListener("keydown", onKey, true);
  ov.addEventListener("click", e => { if (e.target === ov) close(); });
  closeBtn.onclick = close;
  ov._cvClose = close;
  requestAnimationFrame(() => { ov.classList.add("is-open"); closeBtn.focus({ preventScroll: true }); });
}

/* ── Chargement / erreur (DET-08) : squelette, puis « Impossible de charger cette fiche » ── */
function _cvDetailError(modal, errId, retry, close) {
  modal.classList.remove("is-loading");
  modal.classList.add("is-error");
  const el = $(errId);
  if (!el) return;
  el.innerHTML = `<span class="cv-detail__error-ic" aria-hidden="true">${_CV_IC.cloudOff}</span>
    <p class="cv-detail__error-title">Impossible de charger cette fiche</p>
    <p class="cv-detail__error-text">Le serveur n'a pas répondu. Vérifie la connexion puis réessaie.</p>
    <div class="cv-detail__error-actions">
      <button type="button" class="cv-btn cv-btn--secondary" data-act="retry">Réessayer</button>
      <button type="button" class="cv-btn cv-btn--ghost" data-act="close">Fermer</button>
    </div>`;
  el.hidden = false;
  el.querySelector('[data-act="retry"]').onclick = retry;
  el.querySelector('[data-act="close"]').onclick = close;
  requestAnimationFrame(() => { try { el.querySelector('[data-act="retry"]').focus({ preventScroll: true }); } catch (_) {} });
}

/* ── Chrome de page : barre ← + titre en fondu, mode cinéma (souris) — une seule fois ── */
function _cvBindChrome(ov, kind) {
  if (ov._cvChrome) return;
  ov._cvChrome = true;
  const modal = ov.querySelector(".cv-detail");
  const bar = ov.querySelector(".cv-detail__bar");
  const hero = ov.querySelector(".cv-detail__hero");
  let raf = 0;
  ov.addEventListener("scroll", () => {
    if (raf) return;
    raf = requestAnimationFrame(() => {
      raf = 0;
      const h = (hero && hero.offsetHeight) || 300;
      const t = Math.max(0, Math.min(1, (ov.scrollTop / h - .6) / .4));   // 0 → 1 entre 60 et 100 % du héros
      if (bar) bar.style.setProperty("--cv-bar-t", t.toFixed(3));
      _cvCinemaWake(kind);
    });
  }, { passive: true });
  const back = ov.querySelector(".cv-detail__back");
  if (back) back.addEventListener("click", () => _cvDismissDetail(kind));
  // Mode cinéma : le héros laisse place à la vidéo après une courte inactivité.
  if (modal) ["mousemove", "focusin", "keydown", "wheel", "touchstart"].forEach(ev =>
    modal.addEventListener(ev, event => _cvCinemaWake(kind, event), { passive: true }));
}

/* ══════════════════════════════ FICHE FILM ══════════════════════════════ */
let _movieDetailSeq = 0;      // jeton : une réponse d'une fiche précédente est ignorée
let _movieDetailFp = null;

function _cvMovieArtwork(movie, known) {
  const modal = $("detail-modal"), img = $("detail-header-img");
  const backdrop = movie?.backdrop_path || known?.backdrop_path;
  const poster = movie?.poster_path || known?.poster_path;
  const fallback = poster ? API.imageUrl(poster, "w780") : "";
  const primary = backdrop ? API.imageUrl(backdrop, _cvHeroSize()) : fallback;
  const paint = src => {
    if (src) { img.src = src; modal.style.setProperty("--cv-movie-art", `url(${JSON.stringify(src)})`); }
    else { img.removeAttribute("src"); modal.style.removeProperty("--cv-movie-art"); }
  };
  img.onerror = () => {
    if (fallback && img.getAttribute("src") !== fallback) { modal.classList.add("is-poster-hero"); paint(fallback); }
    else paint("");
  };
  modal.classList.toggle("is-poster-hero", !backdrop);
  if (img.getAttribute("src") !== primary) paint(primary);
}

function _cvMovieRailMore(sectionId, trackId, buttonId) {
  const section = $(sectionId), track = $(trackId), button = $(buttonId);
  section.classList.remove("is-expanded");
  button.hidden = track.children.length <= 4;
  button.setAttribute("aria-expanded", "false");
  button.innerHTML = 'Voir tout <span aria-hidden="true">›</span>';
  button.onclick = () => {
    const expanded = section.classList.toggle("is-expanded");
    button.setAttribute("aria-expanded", String(expanded));
    button.innerHTML = expanded ? 'Réduire <span aria-hidden="true">⌃</span>' : 'Voir tout <span aria-hidden="true">›</span>';
    if (!expanded) { track.scrollLeft = 0; if (track.parentElement._cvRailUpd) track.parentElement._cvRailUpd(); }
  };
}

async function openMovieDetail(fp, returnTo){
  if (window.CvLibraries?.denied("movies")) return;
  if (document.body.classList.contains("cv-actor-open") && typeof returnTo !== "function" && !window._navApplying) return _cvOpenActorTitle("movie", fp, document.activeElement);
  _cvQuietHeroIframe();   // avant pauseHero et navPush : aucune entrée d'historique fantôme
  pauseHero();   // la bande-annonce de la fiche remplace celle du hero (HOME-03)
  // Ouverture par le code (route, similaires…) : la bande-annonce plein écran
  // éventuellement ouverte se ferme, sans voler le focus du CTA de la nouvelle fiche.
  _closeTrailerFs({ noFocus: true });
  const overlay = $("detail-overlay"), modal = $("detail-modal");
  _cvTvReset(modal);
  const wasHidden = overlay.classList.contains("hidden");
  const known0 = _movieByFp(fp);
  if ((wasHidden || typeof returnTo === "function") && window.navPush) {
    // Entrée d'historique portant la route (#/film/:tmdb) ; aucune entrée quand la
    // coque rejoue elle-même l'URL (Avancer, lien collé : _navApplying).
    const n0 = window._navStack ? window._navStack.length : 0;
    window.navPush(() => { closeMovieDetail(); if (typeof returnTo === "function") returnTo(); }, (known0 && +known0.tmdb_id > 0) ? { hash: "#/film/" + (+known0.tmdb_id) } : undefined);
    _movieDetailNav = !window._navStack || window._navStack.length > n0;
  }
  const seq = ++_movieDetailSeq;
  _movieDetailFp = fp;
  overlay.classList.remove("hidden");
  _cvLayerOpen(overlay);
  requestAnimationFrame(() => { if (seq === _movieDetailSeq) overlay.classList.add("visible"); });
  overlay.scrollTop = 0;
  _cvBindChrome(overlay, "movie");
  _cvCinemaReset("movie");

  // Bande-annonce de la fiche précédente : coupée net
  _detailTrailerKey = null;
  const hImg = $("detail-header-img"), hVid = $("detail-header-video-wrap"), hIframe = $("detail-header-iframe");
  hIframe.onload = null;
  if (hIframe._fallbackTimer) { clearTimeout(hIframe._fallbackTimer); delete hIframe._fallbackTimer; }
  if (hIframe._endTimer) { clearTimeout(hIframe._endTimer); delete hIframe._endTimer; }
  _cvBlankIframe(hIframe); hVid.classList.add("hidden"); hImg.style.opacity = "1";
  if (_detailVideoEl) { try { _detailVideoEl.pause(); } catch (_) {} _detailVideoEl.remove(); _detailVideoEl = null; }
  const muteBtn = $("detail-mute-btn"); _detailMuted = true; muteBtn.innerHTML = SVG_MUTE; muteBtn.onclick = toggleDetailSound;
  muteBtn.classList.add("hidden"); muteBtn.setAttribute("aria-label", "Activer le son");

  // Remise à zéro + squelette. Ce que la carte du catalogue sait déjà (titre, image)
  // s'affiche TOUT DE SUITE (§6.10 États).
  modal.classList.add("is-loading"); modal.classList.remove("is-error", "is-poster-hero", "is-cinema");
  ["detail-orig-title", "detail-tagline"].forEach(id => { const el = $(id); el.textContent = ""; el.hidden = true; });
  $("detail-overview").textContent = "";
  _cvHeroText("detail-lead", ""); _cvHeroCredits("detail-credits", []);
  ["detail-meta", "detail-genres", "detail-info-card", "detail-external", "detail-tech", "detail-ratings", "detail-rating-quote", "detail-rt-reviews", "detail-collection", "detail-similar", "detail-cast"].forEach(id => { const el = $(id); if (el) el.innerHTML = ""; });
  ["detail-cast-section", "detail-ratings-section", "detail-rt-section", "detail-collection-section", "detail-similar-section", "detail-tech-section", "detail-overview-toggle"].forEach(id => $(id).classList.add("hidden"));
  ["detail-status", "detail-unavail", "detail-error", "detail-universe", "detail-trailer-btn", "detail-genres", "detail-rt-more", "detail-rating-quote"].forEach(id => { const el = $(id); el.hidden = true; });
  $("detail-rt-section").classList.remove("is-expanded");
  $("detail-rt-more").setAttribute("aria-expanded", "false");
  $("detail-info-card").classList.remove("is-expanded");
  $("detail-info-more").hidden = true;
  $("detail-info-more").setAttribute("aria-expanded", "false");
  $("detail-restart-btn").hidden = true;
  $("detail-offline-btn")?.classList.add("hidden");
  $("detail-editions")?.remove();
  _cvSetCta($("detail-play-btn"), "play", tr("Lecture"));
  $("detail-play-btn").onclick = null;
  const known = _movieByFp(fp);
  const knownTitle = known ? (known.title || known.title_guess || "") : "";
  $("detail-title").textContent = knownTitle;
  $("detail-bar-title").textContent = knownTitle;
  _cvSetLogo(modal, "detail-logo", known && known.logo_path);
  _cvMovieArtwork(known);
  if (known && +known.tmdb_id > 0) _cvRouteSet("#/film/" + (+known.tmdb_id));
  requestAnimationFrame(() => _cvFocusInitial(overlay));

  let m;
  try { m = await API.movieDetail(fp); }
  catch (e) {
    if (seq !== _movieDetailSeq) return;
    console.warn("Fiche film :", e);
    _cvDetailError(modal, "detail-error", () => openMovieDetail(fp), closeMovieDetail);
    return;
  }
  if (seq !== _movieDetailSeq) return;   // une autre fiche s'est ouverte entre-temps
  modal.classList.remove("is-loading");
  _renderMovieDetail(m, fp, seq);
  requestAnimationFrame(() => { if (!overlay.contains(document.activeElement) || document.activeElement === $("detail-play-btn")) _cvFocusInitial(overlay); });
}

/* Libellé de définition : mesurée par le serveur (video_height), sinon le nom du fichier. */
function _cvMovieQuality(m, lm, fp) {
  const qa = _qualityFromName(m.filename || m.file_path || fp);
  const real = (m.quality || "") || (lm && lm.quality) || "";
  const h = +m.video_height || +(lm && lm.video_height) || 0;
  const is4k = real === "4K" || h >= 2000 || qa.q === "4K";
  const res = h >= 2000 ? "2160p" : h >= 1000 ? "1080p" : h >= 700 ? "720p" : h > 0 ? `${h}p` : (qa.q || real || "");
  const name = String(m.filename || fp || "").toLowerCase();
  const hdr = /\b(hdr10\+?|hdr|dolby.?vision|\bdv\b)/.test(name) ? (/dolby.?vision|\bdv\b/.test(name) ? "DV" : "HDR") : "";
  return { is4k, res, hdr, audio: qa.a, codec: String(m.video_codec || "").toUpperCase() };
}

/* Résumé court et crédits posés sur l'image de la fiche : l'essentiel sans défiler. */
function _cvHeroText(id, text) { const el = $(id); if (el) { el.textContent = text; el.hidden = !text; } }
function _cvHeroCredits(id, groups) {
  const el = $(id);
  if (!el) return;
  // Une étiquette + les noms ; « linked » : chaque nom ouvre sa page
  el.innerHTML = groups.map(([phrase, names, linked]) => {
    const list = (names || []).filter(Boolean);
    if (!list.length) return "";
    const [label, after = ""] = tr(phrase).split("{noms}");
    const values = list.map(n => linked ? `<button type="button" class="cvx-name" data-name="${esc(n)}">${esc(n)}</button>` : esc(n)).join(", ");
    return `<span class="cvx-credit"><small>${esc(label.trim())}</small> <b data-no-tr>${values}</b>${esc(after)}</span>`;
  }).join("");
  el.hidden = !el.innerHTML;
  el.onclick = e => { const b = e.target.closest(".cvx-name"); if (b) openActorPage(b.dataset.name, "", "", ""); };
}

/* « Plus » : seuls Lecture, Ma liste, Vu et Bande-annonce restent en vue ; le reste vit dans un
   menu. Les boutons d'origine restent dans la page avec leurs actions : le menu les « clique ».
   La TV garde tous ses boutons. */
const _CV_MORE = {
  movie: [["detail-restart-btn", "Depuis le début"], ["detail-video-list-btn", "Ajouter à une liste"], ["detail-video-queue-btn", "Ajouter à ma file"],
          ["detail-offline-btn"], ["detail-share-btn", "Partager"], ["detail-ost-btn", "Musique du film"]],
  tv: [["series-video-list-btn", "Ajouter à une liste"], ["series-follow-calendar"], ["series-share-btn", "Partager"], ["series-ost-btn", "Musique de la série"]],
};
const _CV_IC_BELL = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9a6 6 0 0 1 12 0c0 6 2 7 2 7H4s2-1 2-7"/><path d="M10 20a2.2 2.2 0 0 0 4 0"/></svg>';
function _cvBindMore(kind, buttonId) {
  const trigger = $(buttonId);
  if (!trigger) return;
  trigger.onclick = event => {
    event.stopPropagation();   // sinon le clic « à l'extérieur » referme le menu aussitôt
    const items = [];
    for (const [id, label] of _CV_MORE[kind]) {
      let el = $(id);
      if (el && el.tagName !== "BUTTON") el = el.querySelector("button");
      if (!el || el.hidden || el.disabled || el.classList.contains("hidden")) continue;
      items.push({ label: label ? tr(label) : el.textContent.trim(), svg: el.querySelector("svg")?.outerHTML || _CV_IC_BELL, act: () => el.click() });
    }
    const r = trigger.getBoundingClientRect();
    _showAppCtx(r.left, r.bottom + 8, items, trigger);
    // Pas la place dessous : le menu s'ouvre AU-DESSUS du bouton, sans le couvrir.
    const menu = $("app-ctx");
    if (menu && r.bottom + 8 + menu.offsetHeight > window.innerHeight - 8 && r.top - 8 - menu.offsetHeight > 8)
      menu.style.top = (r.top - 8 - menu.offsetHeight) + "px";
  };
}
/* Résumé sur l'image : « Lire la suite » seulement quand il est coupé. */
function _cvLeadMore(leadId) {
  const lead = $(leadId), more = $(leadId + "-more");
  if (!lead || !more) return;
  lead.classList.remove("is-open");
  more.hidden = true;
  more.textContent = tr("Lire la suite");
  more.onclick = () => { more.textContent = tr(lead.classList.toggle("is-open") ? "Réduire" : "Lire la suite"); };
  setTimeout(() => { if (!lead.classList.contains("is-open")) more.hidden = lead.hidden || lead.scrollHeight <= lead.clientHeight + 2; }, 350);
}

function _renderMovieDetail(m, fp, seq) {
  const alive = () => seq === _movieDetailSeq;
  const modal = $("detail-modal"), overlay = $("detail-overlay");
  const lm = _movieByFp(fp);
  const title = m.title || m.title_guess || "?";
  $("detail-title").textContent = title;
  $("detail-bar-title").textContent = title;
  // Logo (fr, sinon en) : sous le logo, la petite ligne donne le titre FRANÇAIS quand il
  // diffère de l'original (un logo anglais ne le montrerait nulle part) ; sans logo,
  // elle reste le titre original.
  const _frDiff = !!(m.title && m.original_title && m.title !== m.original_title);
  _cvSetLogo(modal, "detail-logo", m.logo_path || (lm && lm.logo_path) || "", on => {
    if (!alive()) return;
    const el = $("detail-orig-title");
    const txt = _frDiff ? (on ? m.title : m.original_title) : "";
    el.textContent = txt; el.hidden = !txt;
  });
  if (+m.tmdb_id > 0) _cvRouteSet("#/film/" + (+m.tmdb_id));

  // Héros : backdrop (affiche seulement s'il n'y en a aucun — §6.10)
  _cvMovieArtwork(m, lm);

  const ot = (m.original_title && m.original_title !== m.title) ? m.original_title : "";
  const otEl = $("detail-orig-title");
  const otTxt = modal.classList.contains("has-logo") ? (_frDiff ? m.title : "") : ot;   // cf. logo ci-dessus
  otEl.textContent = otTxt; otEl.hidden = !otTxt;

  // UNE ligne de méta : 2011 · 1 h 57 · [12+] · ★ 6,5 + badges tech (4K, HDR, 5.1, VF…)
  const q = _cvMovieQuality(m, lm, fp);
  const cert = m.certification ? (/^\d+$/.test(m.certification) ? m.certification + "+" : m.certification) : "";
  const parts = [];
  if (m.year) parts.push(`<span>${esc(String(m.year))}</span>`);
  if (+m.runtime > 0) parts.push(`<span class="cv-tnum">${esc(_cvRuntime(m.runtime))}</span>`);
  if (cert) parts.push(`<span class="cv-badge cv-badge--rating" title="Classification">${esc(cert)}</span>`);
  if (+m.vote_average > 0) parts.push(`<span class="cv-detail__rating">${_CV_IC.star}${_cvNum(m.vote_average)}</span>`);
  const badges = [];
  if (q.is4k) badges.push("4K");
  if (q.hdr) badges.push(q.hdr);
  if (q.audio && q.audio !== "2.0") badges.push(q.audio);
  const meta = $("detail-meta");
  meta.dataset.fp = fp;
  meta.innerHTML = parts.join('<span class="cv-detail__dot" aria-hidden="true">·</span>')
    + badges.map(b => `<span class="cv-badge cv-badge--tech">${esc(b)}</span>`).join("");

  // Synopsis (+ accroche)
  const tg = $("detail-tagline"); tg.textContent = m.tagline || ""; tg.hidden = !m.tagline;
  _cvSynopsis("detail-overview", "detail-overview-toggle", title, m.overview || "");

  // Faits : <dl> sans carte ; chaque information n'apparaît qu'une fois (DET-04)
  const genreNames = (Array.isArray(m.genres) ? m.genres : []).map(g => g.name || g).filter(Boolean);
  const directors = [...new Set(_crewBy(m.crew, ["Director"]).concat(m.director ? [m.director] : []))].filter(Boolean);
  const writers = _crewBy(m.crew, ["Screenplay", "Writer", "Story"]);
  const composers = _crewBy(m.crew, ["Original Music Composer", "Music"]);
  const companies = (Array.isArray(m.production_companies) ? m.production_companies : []).slice(0, 3).join(", ");
  // Pays : le serveur les donne en français (noms, ou objets {name}) — affichés tels quels
  const country = [...new Set((Array.isArray(m.production_countries) ? m.production_countries : [])
    .map(c => (c && typeof c === "object") ? (window.cvI18n?.isEn ? (c.name || c.name_fr || "") : (c.name_fr || c.name || "")) : String(c || "")).filter(Boolean))].slice(0, 4).join(", ");
  const genreHtml = genreNames.map(g => `<button type="button" class="cv-detail__genre" data-genre="${esc(g)}">${esc(g)}</button>`).join("");
  _cvHeroText("detail-lead", m.overview || "");
  _cvLeadMore("detail-lead");
  _cvBindMore("movie", "detail-more-btn");
  _cvHeroCredits("detail-credits", [["Réalisé par {noms}", directors.slice(0, 2)], ["Avec {noms}", (Array.isArray(m.cast) ? m.cast : []).slice(0, 3).map(c => c.name), true]]);
  const genres = $("detail-genres");
  genres.innerHTML = genreHtml; genres.hidden = !genreHtml;
  genres.querySelectorAll("[data-genre]").forEach(b => b.addEventListener("click", () => openGenre(b.dataset.genre)));
  const fileTxt = [q.res, q.hdr, q.codec].filter(Boolean).join(" · ");
  const facts = $("detail-info-card");
  facts.innerHTML = _cvFactsHtml([
    ["Réalisation", directors.slice(0, 3).join(", ")],
    ["Scénario", (writers.length ? writers : (m.writer ? [m.writer] : [])).slice(0, 3).join(", ")],
    ["Musique", (composers.length ? composers : (m.composer ? [m.composer] : [])).slice(0, 2).join(", ")],
    ["Sortie", _fmtDate(m.release_date) || (m.year ? String(m.year) : "")],
    ["Langue originale", _langLabel(_langName(m.original_language))],
    ["Studio", companies],
    ["Pays", country],
    ["Budget", _fmtMoney(m.budget)],
    ["Recettes", _fmtMoney(m.revenue)],
    ["Fichier", fileTxt],
  ]);
  const infoMore = $("detail-info-more");
  // La colonne utilise sa hauteur naturelle, y compris les pistes reçues ensuite.
  facts.classList.add("is-expanded");
  infoMore.hidden = true;
  infoMore.setAttribute("aria-expanded", "true");
  infoMore.onclick = null;
  _fillDetailTracks(fp);   // Audio / Sous-titres RÉELS (et pastilles VF / VOSTFR)

  // Informations techniques (admin, repliable) : emplacement, nom du fichier, poids
  const techRows = [["Nom du fichier", m.filename || ""], ["Statut TMDB", m.status === "Released" ? tr("Sorti") : (m.status || "")], ["Votes TMDB", m.vote_count ? _fmtVotes(m.vote_count) : ""]];
  if (_isAdminUser()) {
    $("detail-tech").innerHTML = _cvFactsHtml(techRows);
    $("detail-tech-section").classList.remove("hidden");
  }
  if (m.file_path) API.movieLocation(m.file_path).then(loc => {
    if (!alive() || !loc) return;
    _cvMovieEditions(m, loc.versions, facts, fp);
    if (loc.size) {
      const f = facts.querySelector('[data-fact="Fichier"] dd');
      if (f) f.textContent = [fileTxt, loc.size].filter(Boolean).join(" · ");
      else facts.insertAdjacentHTML("beforeend", _cvFactHtml("Fichier", esc(loc.size)));
    }
    if (_isAdminUser() && loc.disk) {
      const where = (loc.folder ? `${loc.disk} · ${loc.folder}` : loc.disk) + (loc.copies > 1 ? ` (${loc.copies} copies)` : "");
      $("detail-tech").insertAdjacentHTML("afterbegin", _cvFactHtml("Emplacement", esc(where)));
    }
  }).catch(() => {});

  // Actions : Ma liste (par compte, C6), Vu, bande-annonce, partage, bande originale
  const favBtn = $("detail-fav-btn");
  m.user_favorite = lm ? !!lm.favorite : (m.favorite != null ? !!m.favorite : (m.user_favorite === true || m.user_favorite === "True" || m.user_favorite === 1));
  const paintFav = () => {
    favBtn.setAttribute("aria-pressed", m.user_favorite ? "true" : "false");
    favBtn.classList.toggle("active", !!m.user_favorite);
    favBtn.title = m.user_favorite ? "Retirer de Ma liste" : "Ajouter à Ma liste";
  };
  paintFav();
  favBtn.onclick = async () => {
    const nv = !m.user_favorite; m.user_favorite = nv; paintFav();
    try { await API.toggleFavorite(fp, nv); }
    catch (_) { m.user_favorite = !nv; paintFav(); toast("Impossible de modifier Ma liste", "error"); return; }
    const l2 = _movieByFp(fp); if (l2) l2.favorite = nv;
    if (App.view === "favorites") renderFavorites();
    toast(nv ? "Ajouté à Ma liste" : "Retiré de Ma liste");
  };
  _bindMovieWatchedBtn(fp, m);
  const movieListBtn = $("detail-video-list-btn");
  if (movieListBtn) movieListBtn.onclick = () => window.CvVideoLists?.add("movie", fp, m.title || m.title_guess || "Film", movieListBtn);
  let queueBtn = $("detail-video-queue-btn");
  if (!queueBtn && movieListBtn && window.CvVideoQueue) {
    queueBtn = document.createElement("button"); queueBtn.type = "button"; queueBtn.id = "detail-video-queue-btn";
    queueBtn.className = "cv-detail__action";
    queueBtn.title = "Ajouter à la file vidéo"; queueBtn.setAttribute("aria-label", queueBtn.title);
    queueBtn.innerHTML = `<span class="cv-iconbtn cv-iconbtn--lg" aria-hidden="true">${CvVideoQueue.icon.replace("<svg ", '<svg width="22" height="22" ')}</span>`
      + '<span class="cv-detail__action-label">Ma file</span>';
    movieListBtn.after(queueBtn);
  }
  if (queueBtn) {
    queueBtn.hidden = !fp || +m.missing === 1;
    queueBtn.onclick = () => window.CvVideoQueue?.add({ kind: "movie", path: fp, title: m.title || m.title_guess });
  }
  const offlineBtn = $("detail-offline-btn");
  if (offlineBtn) {
    offlineBtn.classList.toggle("hidden", !window.CvDesktopOffline || !fp || +m.missing === 1);
    offlineBtn.onclick = () => window.CvDesktopOffline?.movie(m, fp);
  }
  $("detail-share-btn").onclick = event => void CvInvitations.shareMovie({ ...m, file_path: fp }, event.currentTarget);
  $("detail-ost-btn").onclick = () => openSoundtrack(m.title || m.name || "", m.composer || "", false, m.tmdb_id);
  $("detail-trailer-btn").onclick = openTrailerFs;

  // Ligne d'état personnelle + CTA (Lecture / Reprendre · reste 42 min / Revoir — C4)
  _cvMovieState(m, fp, seq);
  _cvMovieAvailability(m, fp, seq);

  // Distribution
  _cvFillCast("detail-cast", "detail-cast-section", Array.isArray(m.cast) ? m.cast : []);
  _cvMovieRailMore("detail-cast-section", "detail-cast", "detail-cast-more");
  // Fait partie de … (C7)
  _cvFillUniverse("detail-universe", m.tmdb_id, "movie", alive);

  // Notes : TMDB + Rotten Tomatoes ; IMDb en simple lien (pas de fausse tuile, DET-09)
  const notes = $("detail-ratings");
  notes.dataset.fp = fp;
  const tiles = [];
  if (+m.vote_average > 0) tiles.push(_cvNoteTile("TMDB", _cvNum(m.vote_average), "/10", m.vote_count ? _fmtVotes(m.vote_count) : "Note moyenne", "tmdb"));
  const imdbLink = m.imdb_id ? `<a class="cv-detail__link" href="https://www.imdb.com/title/${esc(m.imdb_id)}" target="_blank" rel="noopener">Voir sur IMDb ${_CV_IC.chevR}</a>` : "";
  notes.innerHTML = tiles.join("");
  $("detail-external").innerHTML = imdbLink;
  if (tiles.length) $("detail-ratings-section").classList.remove("hidden");
  API.rt(m.title || m.title_guess || "", m.year || 0, "movie").then(rt => {
    if (!rt || !rt.found || !alive() || notes.dataset.fp !== fp) return;
    const t = _cvRtTiles(rt);
    if (t) { const link = notes.querySelector(".cv-detail__link"); if (link) link.insertAdjacentHTML("beforebegin", t); else notes.insertAdjacentHTML("beforeend", t); $("detail-ratings-section").classList.remove("hidden"); }
    const pressLabel = [...notes.querySelectorAll(".cv-detail__note-src")].find(el => el.textContent.startsWith("Rotten Tomatoes"));
    if (pressLabel) { pressLabel.title = pressLabel.textContent; pressLabel.textContent = tr("Presse") + (rt.critics_certified ? " ✓" : ""); }
    if (Array.isArray(rt.reviews) && rt.reviews.length) {
      $("detail-rt-reviews").innerHTML = rt.reviews.slice(0, 6).map(_rtQuote).join("");
      $("detail-rt-section").classList.remove("hidden");
      const quote = $("detail-rating-quote");
      quote.innerHTML = _rtQuote(rt.reviews[rt.reviews.length > 1 ? 1 : 0]); quote.hidden = false;
      $("detail-ratings-section").classList.remove("hidden");
      const more = $("detail-rt-more"), count = Math.min(rt.reviews.length, 6);
      more.hidden = count <= 2;
      more.textContent = tr("Voir les {n} avis", { n: count });
      more.onclick = () => {
        const expanded = $("detail-rt-section").classList.toggle("is-expanded");
        more.setAttribute("aria-expanded", String(expanded));
        more.textContent = expanded ? tr("Réduire les avis") : tr("Voir les {n} avis", { n: count });
      };
    }
  }).catch(() => {});

  // Saga (bannière + rangée, ordre de la collection)
  if (m.collection && m.collection.name) {
    const cp = m.collection.backdrop_path || m.collection.poster_path;
    $("detail-collection-title").textContent = m.collection.name;
    // Le serveur ne renvoie que les AUTRES films : on replace celui-ci à sa date, pour que
    // la rangée et le compte (« 3 sur 4 ») parlent de la saga complète.
    const others = (Array.isArray(m.collection_movies) ? m.collection_movies : []).filter(s => String(s.tmdb_id) !== String(m.tmdb_id));
    const self = { tmdb_id: m.tmdb_id, title: m.title, year: m.year, poster_path: m.poster_path, in_library: true, file_path: fp, current: true };
    const films = others.length ? [...others, self].sort((x, y) => (+x.year || 9999) - (+y.year || 9999)) : [];
    const owned = films.filter(s => s.in_library && s.file_path).length;
    const cards = films.map(s => _cvTitleCard({
      tmdbId: s.tmdb_id, title: s.title, year: s.year, owned: !!(s.in_library && s.file_path),
      sub: s.current ? tr("Ce film") : "",
      poster: s.poster_path ? API.imageUrl(s.poster_path, "w342") : "",
      attrs: s.current ? 'aria-current="true"'
        : (s.in_library && s.file_path) ? `data-fp="${esc(s.file_path)}"` : (s.tmdb_id ? `data-tmdb="${esc(String(s.tmdb_id))}"` : ""),
    })).join("");
    $("detail-collection").innerHTML = `
      <div class="cv-detail__saga-banner">${cp ? `<img src="${API.imageUrl(cp, "w1280")}" alt="" loading="lazy" decoding="async" onerror="this.remove()" />` : ""}
        <div class="cv-detail__saga-txt"><span class="cv-detail__saga-k">Saga</span><span class="cv-detail__saga-name" data-no-tr>${esc(m.collection.name)}</span>
        ${films.length ? `<span class="cv-detail__saga-count cv-tnum">${tr("{n} sur {total} dans ta bibliothèque", { n: owned, total: films.length })}</span>` : ""}</div></div>
      ${cards ? `<div class="cv-detail__rail"><div class="cv-detail__track cv-no-scrollbar" id="detail-saga-track">${cards}</div></div>` : ""}`;
    _cvBindTitleCards($("detail-collection"), "movie");
    if (cards) _cvRail($("detail-saga-track"));
    $("detail-collection-section").classList.remove("hidden");
    _cvTvRefresh(modal);
  }

  // Titres similaires : GET /api/movies/similar (biblio d'abord, puis recommandations
  // TMDB) ; repli sur m.similar d'un serveur qui n'a pas la route. Absents « À demander »
  // sans rien poser sur l'affiche (SIM-01).
  if (+m.tmdb_id > 0 || (Array.isArray(m.similar) && m.similar.length)) {
    _cvFetchSimilar(m.tmdb_id, "movie").then(list => {
      if (!alive()) return;
      if (!(list && list.length && _cvFillSimilar("detail-similar", "detail-similar-section", list, "movie", m.tmdb_id)))
        _cvFillSimilar("detail-similar", "detail-similar-section", m.similar || [], "movie", m.tmdb_id);
    });
  }

  // Bande-annonce : la clé est TOUJOURS cherchée (bouton « Bande-annonce ») ; la
  // lecture muette en fond seulement sur desktop à la souris (DET-01, DET-03).
  if (+m.tmdb_id > 0) {
    const _sess = ++_detailTrailerSession;
    setTimeout(() => { if (_sess !== _detailTrailerSession || !alive()) return; loadDetailTrailer(m.tmdb_id, "movie", "detail-header-iframe", "detail-header-video-wrap", "detail-header-img", m.title || "", _sess); }, 600);
  }
}

function _cvBindTitleCards(root, kind) {
  if (!root) return;
  root.querySelectorAll(".cv-detail__card[data-fp]").forEach(el => el.addEventListener("click", () => openMovieDetail(el.dataset.fp)));
  root.querySelectorAll(".cv-detail__card[data-sk]").forEach(el => el.addEventListener("click", () => openSeriesDetail(el.dataset.sk)));
  // data-kind (similaires mêlant films et séries) l'emporte sur le type de la fiche
  root.querySelectorAll(".cv-detail__card[data-tmdb]").forEach(el => el.addEventListener("click", () =>
    openRqDetail(el.dataset.tmdb, (el.dataset.kind || kind) === "tv" ? "tv" : "movie")));
}

/* ── Titres similaires (contrat : GET /api/movies/similar?tmdb_id=&type=movie|tv →
   {results:[{tmdb_id, media_type, title, year, poster_path, backdrop_path, in_library,
   file_path?, show_key?}]}, biblio d'abord puis TMDB). Route absente (404) : on le
   retient et on reste sur les anciennes données (m.similar, /api/series/similar). ── */
let _cvSimilarRoute = true;
async function _cvFetchSimilar(tmdbId, type) {
  if (!_cvSimilarRoute || !(+tmdbId > 0)) return null;
  try {
    const r = await Promise.race([
      API.get(`/api/movies/similar?tmdb_id=${+tmdbId}&type=${type === "tv" ? "tv" : "movie"}`),
      new Promise((_, no) => setTimeout(() => no(new Error("timeout")), 8000)),
    ]);
    return (r && Array.isArray(r.results)) ? r.results : null;
  } catch (e) {
    if (_isMissingRoute(e)) _cvSimilarRoute = false;
    return null;
  }
}
function _cvFillSimilar(trackId, sectionId, items, kind, selfTmdb) {
  const track = $(trackId), sec = $(sectionId);
  if (!track || !sec) return false;
  const seen = new Set();
  const norm = (Array.isArray(items) ? items : []).filter(s => {
    if (!s || !(s.title || s.name)) return false;
    const id = String(s.tmdb_id || "");
    if (id && id === String(selfTmdb || "")) return false;          // jamais le titre lui-même
    const k = (s.media_type || kind) + ":" + (id || s.file_path || s.show_key || s.title || s.name);
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  }).map(s => {
    const media = (s.media_type === "tv" || s.media_type === "movie") ? s.media_type : kind;
    const owned = !!(s.in_library && (media === "tv" ? s.show_key : s.file_path));
    return { s, media, owned };
  });
  const list = norm.filter(x => x.owned).concat(norm.filter(x => !x.owned)).slice(0, 30);   // possédés d'abord
  if (!list.length) return false;
  track.innerHTML = list.map(({ s, media, owned }) => _cvTitleCard({
    tmdbId: s.tmdb_id, kind: media,
    title: s.title || s.name,
    year: s.year || String(s.release_date || s.first_air_date || "").slice(0, 4),
    owned,
    poster: s.poster_path ? API.imageUrl(s.poster_path, "w342") : "",
    attrs: owned ? (media === "tv" ? `data-sk="${esc(s.show_key)}"` : `data-fp="${esc(s.file_path)}"`)
                 : (s.tmdb_id ? `data-tmdb="${esc(String(s.tmdb_id))}" data-kind="${media}"` : ""),
  })).join("");
  _cvBindTitleCards(track, kind);
  sec.classList.remove("hidden");
  _cvRail(track);
  _cvTvRefresh(track.closest(".cv-detail"));
  if (trackId === "detail-similar") _cvMovieRailMore(sectionId, trackId, "detail-similar-more");
  if (trackId === "series-similar") _cvMovieRailMore(sectionId, trackId, "series-similar-more");
  return true;
}

/* Logo TMDB du titre (logo_path, fr > en ; §6.10) à la place du titre texte, qui reste
   pour les lecteurs d'écran ; repli sur le texte s'il manque ou ne se charge pas.
   onState(true|false) (facultatif) : appelé quand le logo s'affiche ou retombe au texte. */
function _cvSetLogo(modal, imgId, logoPath, onState) {
  const img = $(imgId);
  if (!img || !modal) return;
  const cb = on => { if (typeof onState === "function") { try { onState(on); } catch (_) {} } };
  img.onload = img.onerror = null;
  modal.classList.remove("has-logo");
  img.hidden = true;
  if (!logoPath) { img.removeAttribute("src"); cb(false); return; }
  const src = API.imageUrl(logoPath, "w500");
  img.onload = () => { if (img.getAttribute("src") === src) { img.hidden = false; modal.classList.add("has-logo"); cb(true); } };
  img.onerror = () => { img.hidden = true; modal.classList.remove("has-logo"); cb(false); };
  img.alt = "";
  if (img.getAttribute("src") === src && img.complete && img.naturalWidth) img.onload();
  else img.src = src;
}

function _cvMovieEditions(movie, versions, facts, currentPath) {
  if (!Array.isArray(versions) || !versions.length) return;
  const section = document.createElement("section");
  section.id = "detail-editions";
  section.className = "cv-film-editions";
  section.setAttribute("aria-labelledby", "detail-editions-title");
  const labels = new Intl.DisplayNames([window.cvI18n?.isEn ? "en" : "fr"], {type: "language"});
  function trackLabel(track) {
    if (track.vfq) return window.cvI18n?.isEn ? "Quebec French" : "VFQ";
    if (track.french) return _langLabel("Français");
    if (!track.lang || track.lang === "und") return track.title || tr("Langue non renseignée");
    try { return labels.of(track.lang) || track.lang; } catch (_) { return track.lang; }
  }
  const joinTracks = (tracks, audio) => [...new Set((tracks || []).map(track => {
    const details = [trackLabel(track)];
    if (audio && track.original) details.push(tr("VO"));
    if (audio && track.channels) details.push(tr(({1: "mono", 2: "stéréo", 6: "5.1", 8: "7.1"})[track.channels] || "") || tr("{n} canaux", { n: track.channels }));
    if (!audio && track.forced) details.push(tr("forcés"));
    return details.join(" · ");
  }))].join(" / ");
  section.innerHTML = `<h3 id="detail-editions-title">${tr("Versions disponibles")}</h3><ul>${versions.map((version, i) => {
    const signal = [version.quality, version.hdr, version.codec?.toUpperCase()].filter(Boolean).join(" · ");
    const size = [version.width && version.height ? `${version.width} × ${version.height}` : "", version.size].filter(Boolean).join(" · ");
    const audio = joinTracks(version.audio, true);
    const subs = joinTracks(version.subtitles, false);
    return `<li><div class="cv-film-editions__details">
      <strong>${esc(signal || `Version ${i + 1}`)}</strong>
      ${size ? `<span>${esc(size)}</span>` : ""}
      ${audio ? `<span>Audio · ${esc(audio)}</span>` : ""}
      ${subs ? `<span>${tr("Sous-titres intégrés")} · ${esc(subs)}</span>` : ""}
      ${version.metadata_status === "unavailable" ? `<span>${tr("Pistes indisponibles")}</span>` : ""}
      </div><button type="button" class="cat-btn cat-btn--secondary cat-btn--sm" data-edition="${i}" aria-label="${tr("Lire la version {n}", { n: i + 1 })}${signal ? " · " + esc(signal) : ""}" title="${esc(version.filename || "")}" data-no-tr>${version.file_path === currentPath ? tr("Lire") : tr("Lire cette version")}</button></li>`;
  }).join("")}</ul>`;
  section.querySelectorAll("[data-edition]").forEach(button => button.addEventListener("click", () => {
    const version = versions[Number(button.dataset.edition)];
    if (!version?.file_path) return;
    closeMovieDetail();
    playMovie({...movie, file_path: version.file_path}, true);
  }));
  facts.insertAdjacentElement("afterend", section);
}

/* État personnel d'un film (remplace « Mon activité ») + CTA — C4 :
   en cours → barre + « Reste 42 min · vu à 63 % » et [Reprendre · reste 42 min] [Depuis le début] ;
   vu → badge VU + « Vu le 12 mars 2026 · 2 fois » (historique au clic) et [Revoir]. */
async function _cvMovieState(m, fp, seq) {
  const btn = $("detail-play-btn"), rs = $("detail-restart-btn"), st = $("detail-status");
  if (!btn || !m) return;
  const title = m.title || m.title_guess || "";
  const unavailable = () => btn.getAttribute("data-unavailable");
  const play = explicit => {
    if (unavailable()) { toast(unavailable(), "error"); return; }
    closeMovieDetail(); playMovie(m, explicit);
  };
  let prog = null;
  try { prog = await API.movieProgress(fp); } catch (_) {}
  if (seq !== _movieDetailSeq) return;
  if (prog) _setProgress(fp, prog);
  const start = _resumeStart(prog), dur = +(prog && prog.duration) || 0;
  st.classList.remove("is-progress", "is-watched");
  if (prog && start > 8 && dur > 60) {
    const left = Math.max(0, dur - start), pct = Math.round(start / dur * 100);
    _cvSetCta(btn, "play", tr("Reprendre"), tr("reste {left}", { left: _cvDur(left) }));
    btn.onclick = () => play(true);
    _cvSetCta(rs, "restart", tr("Depuis le début"));
    rs.hidden = false;
    rs.onclick = () => {
      if (unavailable()) { toast(unavailable(), "error"); return; }
      closeMovieDetail(); Player.open(m.file_path, title, 0);
    };
    st.innerHTML = `<span class="cv-progress cv-detail__status-bar" style="--p:${(start / dur).toFixed(3)}"><i></i></span>
      <span class="cv-detail__status-text cv-tnum">${esc(tr("Reste {left} · vu à {pct} %", { left: _cvDur(left), pct }))}</span>`;
    st.classList.add("is-progress"); st.hidden = false;
    if (unavailable()) btn.setAttribute("aria-disabled", "true");
    return;
  }
  rs.hidden = true;
  const seen = _isMovieWatched(_movieByFp(fp)) || m.watch_status === "watched" || _isFinished(prog);
  if (seen) _cvSetCta(btn, "replay", tr("Revoir")); else _cvSetCta(btn, "play", tr("Lecture"));
  btn.onclick = () => play(false);
  if (unavailable()) btn.setAttribute("aria-disabled", "true");
  if (!seen) { st.hidden = true; st.innerHTML = ""; return; }
  // Vu : date et nombre de visionnages (watch-activity), historique au clic
  st.innerHTML = `<span class="cv-badge cv-badge--watched">Vu</span>`;
  st.classList.add("is-watched"); st.hidden = false;
  let act = null;
  if (+m.tmdb_id > 0) { try { act = await API.watchActivity(m.tmdb_id, "movie"); } catch (_) {} }
  if (seq !== _movieDetailSeq) return;
  const watches = (act && Array.isArray(act.watches)) ? act.watches : [];
  const plays = (act && typeof act.plays === "number") ? act.plays : ((act && act.count) || 0);
  const last = watches.length ? _cvDateTs(watches[0].watched_at) : "";
  let txt = (act && act.manual_only) ? (last ? tr("Marqué comme vu le {date}", { date: last }) : tr("Marqué comme vu")) : (last ? tr("Vu le {date}", { date: last }) : "");
  if (plays > 1) txt += txt ? tr(" · {n} fois", { n: plays }) : tr("Vu {n} fois", { n: plays });
  const txtHtml = txt ? `<span class="cv-detail__status-text">${esc(txt)}</span>` : "";
  st.innerHTML = watches.length
    ? `<button type="button" class="cv-detail__status-btn"><span class="cv-badge cv-badge--watched">Vu</span>${txtHtml}${_CV_IC.chevR}</button>`
    : `<span class="cv-badge cv-badge--watched">Vu</span>${txtHtml}`;
  const sb = st.querySelector(".cv-detail__status-btn");
  if (sb) { sb.setAttribute("aria-label", tr("{what}, voir l'historique", { what: txt || tr("Vu") })); sb.onclick = () => showActivityHistory(watches, false); }
}

/* Fichier illisible (C2) : bandeau « Indisponible » + CTA qui dit pourquoi (§6.10 États). */
function _cvMovieAvailability(m, fp, seq) {
  const btn = $("detail-play-btn");
  const el = $("detail-unavail");
  const current = () => seq === _movieDetailSeq;
  const show = (reason, storage) => {
    if (!current()) return;
    const fallback = reason || tr("Le fichier de ce film est indisponible.");
    el.innerHTML = _CV_IC.cloudOff + '<span><b>Indisponible</b> · <span data-message></span></span>';
    const message = el.querySelector("[data-message]");
    const describe = description => {
      message.textContent = description || fallback;
      btn.setAttribute("data-unavailable", tr("Indisponible") + " · " + message.textContent);
    };
    describe("");
    el.hidden = false;
    btn.setAttribute("aria-disabled", "true");
    if (storage) {
      let checking = false;
      window.CvStorageWatch.mount(message.parentElement, fp, {current, describe, async available() {
        if (checking) return;
        checking = true;
        try {
          const result = await API.streamCheck(fp, {fresh:true}, 6000);
          if (current() && message.isConnected && result?.ok) {
            btn.removeAttribute("data-unavailable");
            btn.removeAttribute("aria-disabled");
            el.hidden = true;
            el.replaceChildren();
          }
        } catch (_) {} finally { checking = false; }
      }});
    }
  };
  btn.removeAttribute("data-unavailable");
  if (+m.missing === 1) { show("", true); return; }
  if (!API.streamCheck) return;
  API.streamCheck(fp, {}, 6000).then(r => {
    if (r && !r._unsupported && (r.status === "missing" || r.status === "unreadable"))
      show(r.storage_failure ? "" : r.reason, r.storage_failure || r.status === "missing");
  }).catch(() => {});
}

let _movieDetailNav = false;
function closeMovieDetail() {
  // Retour du navigateur / de la télécommande sur la fiche = fermeture VOULUE
  if (_movieDetailNav && window._navApplying) _cvUserDismiss = true;
  // fermé directement (X / fond / Échap) → on consomme l'entrée d'historique (le back navigateur reste cohérent)
  if (_movieDetailNav && !window._navApplying) { _movieDetailNav = false; history.back(); return; }
  _movieDetailNav = false;
  _movieDetailSeq++;
  _movieDetailFp = null;
  _detailTrailerSession++;   // invalide tout chargement de trailer en cours
  _cvCinemaReset("movie");
  _closeTrailerFs();
  _cvCloseSheet();
  const hIframe = $("detail-header-iframe");
  if (hIframe) {
    hIframe.onload = null;
    if (hIframe._fallbackTimer) { clearTimeout(hIframe._fallbackTimer); delete hIframe._fallbackTimer; }
    if (hIframe._endTimer)      { clearTimeout(hIframe._endTimer);      delete hIframe._endTimer;      }
    _cvBlankIframe(hIframe).style.display = "";
  }
  if (_detailVideoEl) { _detailVideoEl.pause(); _detailVideoEl.remove(); _detailVideoEl = null; }
  $("detail-header-video-wrap").classList.add("hidden");
  $("detail-header-img").style.opacity = "1";
  $("detail-mute-btn").classList.add("hidden");
  const overlay = $("detail-overlay");
  overlay.classList.remove("visible");
  _cvLayerClose(overlay);
  _cvRouteClear();
  setTimeout(() => { if (!overlay.classList.contains("visible")) overlay.classList.add("hidden"); }, 250);
  setTimeout(resumeHero, 320);   // plus rien devant le hero → sa bande-annonce reprend
}

/* Recadrage local des seules bandes-annonces : quelques petites images du début,
   jamais de transcodage ni d'analyse serveur. Les bandes doivent être sombres,
   symétriques et stables sur trois images dont le centre est éclairé. */
function _cvFitDetailTrailer(video, wrap, current) {
  if (!wrap) return;
  let crop = { l: 0, r: 0, t: 0, b: 0 }, samples = [], tries = 0, timer = null, stopped = false;
  const canvas = document.createElement("canvas"), ctx = canvas.getContext("2d", { willReadFrequently: true });
  const events = new AbortController();
  const fit = () => {
    if (!current()) { stop(); return; }
    const w = wrap.clientWidth, h = wrap.clientHeight, vw = video.videoWidth, vh = video.videoHeight;
    if (!w || !h || !vw || !vh) return;
    const scale = Math.max(w / (vw * (1 - crop.l - crop.r)), h / (vh * (1 - crop.t - crop.b)));
    const sw = vw * scale, sh = vh * scale;
    video.style.setProperty("--cv-trailer-w", `${sw}px`);
    video.style.setProperty("--cv-trailer-h", `${sh}px`);
    video.style.setProperty("--cv-trailer-x", `${w / 2 - sw * (1 + crop.l - crop.r) / 2}px`);
    video.style.setProperty("--cv-trailer-y", `${h / 2 - sh * (1 + crop.t - crop.b) / 2}px`);
  };
  const resize = new ResizeObserver(fit);
  const removal = new MutationObserver(() => { if (!current()) stop(); });
  function stop() {
    if (stopped) return;
    stopped = true; clearTimeout(timer); resize.disconnect(); removal.disconnect(); events.abort();
    canvas.width = canvas.height = 0;
  }
  const sample = () => {
    if (stopped) return;
    if (!current()) { stop(); return; }
    if (video.paused || video.ended) return;
    fit();
    if (!ctx || ++tries > 12) return;
    if (video.readyState >= 2) {
      const w = 160, h = Math.max(64, Math.min(144, Math.round(w * video.videoHeight / video.videoWidth)));
      canvas.width = w; canvas.height = h;
      try {
        ctx.drawImage(video, 0, 0, w, h);
        const data = ctx.getImageData(0, 0, w, h).data;
        const light = (x, y) => Math.max(data[(y * w + x) * 4], data[(y * w + x) * 4 + 1], data[(y * w + x) * 4 + 2]);
        let bright = 0, total = 0;
        for (let y = Math.floor(h * .3); y < h * .7; y += 2) for (let x = Math.floor(w * .3); x < w * .7; x += 2) { total++; if (light(x, y) > 45) bright++; }
        // Fondu au noir ou scène très sombre : ne pas confondre avec une bande.
        if (bright > total * .25) {
          const black = (axis, pos) => {
            let dark = 0, count = 0;
            const size = axis === "y" ? w : h;
            for (let i = 0; i < size; i++) { count++; if (light(axis === "y" ? i : pos, axis === "y" ? pos : i) <= 24) dark++; }
            return dark >= count * .97;
          };
          const edge = (axis, end) => {
            const size = axis === "y" ? h : w, limit = Math.floor(size * .18);
            let n = 0; while (n < limit && black(axis, end ? size - 1 - n : n)) n++;
            return n === limit ? 0 : n / size;
          };
          const c = { l: edge("x", false), r: edge("x", true), t: edge("y", false), b: edge("y", true) };
          if (!c.l || !c.r || Math.abs(c.l - c.r) > .025) c.l = c.r = 0;
          if (!c.t || !c.b || Math.abs(c.t - c.b) > .025) c.t = c.b = 0;
          samples.push(c); samples = samples.slice(-3);
          if (samples.length === 3) {
            const stable = Object.keys(c).every(k => Math.max(...samples.map(s => s[k])) - Math.min(...samples.map(s => s[k])) <= .02);
            if (stable && Object.values(c).some(n => n > 0)) {
              crop = Object.fromEntries(Object.keys(c).map(k => { const n = Math.min(...samples.map(s => s[k])); return [k, n > 0 ? Math.min(.18, n + .006) : 0]; }));
              fit();
              // Cadrage confirmé : plus de lecture des pixels pour ce trailer.
              tries = 12;
            }
          }
        } else samples = [];
      } catch (_) { tries = 12; } // Source non lisible par canvas : conserver « cover ».
    }
    if (tries < 12) timer = setTimeout(sample, 350);
  };
  resize.observe(wrap); removal.observe(wrap, { childList: true });
  video.addEventListener("playing", () => { clearTimeout(timer); fit(); if (tries < 12) timer = setTimeout(sample, 200); }, { signal: events.signal });
  video.addEventListener("pause", () => clearTimeout(timer), { signal: events.signal });
  ["ended", "error"].forEach(event => video.addEventListener(event, stop, { signal: events.signal }));
}

/* ── Helpers: src injection + retry pour les iframes de détail ── */
function _setDetailVideoSrc(iframe, ytKey) {
  const wrap = iframe._wrapId ? $(iframe._wrapId) : null;
  const img  = iframe._imgId  ? $(iframe._imgId)  : null;
  // Remove any existing direct video
  if (wrap) { const old = wrap.querySelector("video"); if (old) { old.pause(); old.remove(); } }
  iframe = _cvBlankIframe(iframe);   // (plus de src = "" : entrée d'historique fantôme)
  iframe.style.display = "none";
  const vid = document.createElement("video");
  vid.autoplay = true;
  vid.muted = _detailMuted;
  vid.playsInline = true;
  // Track for cleanup and mute toggle
  if (iframe.id === "detail-header-iframe") _detailVideoEl = vid;
  else if (iframe.id === "series-header-iframe") _seriesVideoEl = vid;
  if (wrap) wrap.insertBefore(vid, wrap.querySelector(".yt-no-ui"));
  const kind = iframe.id === "series-header-iframe" ? "tv" : "movie";
  const muteBtn = $(kind === "tv" ? "series-mute-btn" : "detail-mute-btn");
  const current = () => vid.isConnected && (kind === "tv" ? _seriesVideoEl : _detailVideoEl) === vid;
  // Attendre la lecture réelle : canplay peut arriver malgré un autoplay bloqué.
  vid.addEventListener("playing", () => {
    if (!current()) return;
    if (wrap && wrap.classList.contains("hidden")) {
      wrap.classList.remove("hidden");
      if (img) { img.style.transition = "opacity 1.2s"; img.style.opacity = "0"; }
      // Le bouton son n'existe que quand une vidéo joue (DET-06)
      if (muteBtn) muteBtn.classList.remove("hidden");
    }
    _cvCinemaArm(kind);
  });
  ["pause", "waiting"].forEach(event => vid.addEventListener(event, () => {
    if (current()) _cvCinemaReset(kind, true);
  }));
  vid.addEventListener("ended", () => {
    if (!current()) return;
    if (wrap) wrap.classList.add("hidden");
    if (img) { img.style.transition = "opacity 0.8s"; img.style.opacity = "1"; }
    if (muteBtn) muteBtn.classList.add("hidden");
    _cvCinemaReset(kind);
    if (iframe.id === "detail-header-iframe") _detailVideoEl = null;
    else if (iframe.id === "series-header-iframe") _seriesVideoEl = null;
  }, { once: true });
  vid.addEventListener("error", () => {
    if (!current()) return;
    if (vid.parentNode) vid.remove();
    iframe.style.display = "";
    if (iframe.id === "detail-header-iframe") _detailVideoEl = null;
    else if (iframe.id === "series-header-iframe") _seriesVideoEl = null;
    // Proxy en échec : on garde le backdrop FIXE plutôt qu'un lecteur YouTube en
    // fond (titre, logo, « Plus de vidéos » visibles sous le texte — DET-03). La
    // bande-annonce reste disponible en plein écran (bouton « Bande-annonce »).
    _skipDetailTrailerKey(iframe);
  }, { once: true });
  _cvFitDetailTrailer(vid, wrap, current);
  vid.src = `/api/trailer-proxy/${ytKey}`;
}

function _setDetailIframeSrc(iframe, key) {
  const wrap = iframe._wrapId ? $(iframe._wrapId) : null;
  const img  = iframe._imgId  ? $(iframe._imgId)  : null;
  const muted = _detailMuted ? "1" : "0";
  if (iframe._fallbackTimer) { clearTimeout(iframe._fallbackTimer); delete iframe._fallbackTimer; }
  iframe.src = [
    `https://www.youtube-nocookie.com/embed/${key}`,
    `?autoplay=1&mute=${muted}&controls=0&loop=0`,
    `&modestbranding=1&rel=0&showinfo=0&enablejsapi=1&iv_load_policy=3`,
    window.cvI18n?.isEn ? `&hl=en&cc_lang_pref=en&cc_load_policy=0&fs=0&disablekb=1` : `&hl=fr&cc_lang_pref=fr&cc_load_policy=0&fs=0&disablekb=1`,
    `&origin=${encodeURIComponent(location.origin)}`,
  ].join("");
  iframe.onload = () => {
    if (wrap && wrap.classList.contains("hidden")) {
      setTimeout(() => {
        wrap.classList.remove("hidden");
        // Fondu de la bannière quand la vidéo apparaît
        if (img) { img.style.transition = "opacity 1.2s"; img.style.opacity = "0"; }
        _cvCinemaArm(iframe.id === "series-header-iframe" ? "tv" : "movie");
        // Injecter la qualité HD
        [800, 2500].forEach(ms => setTimeout(() => {
          try {
            if (iframe.contentWindow) {
              iframe.contentWindow.postMessage(JSON.stringify({event:"command",func:"setPlaybackQuality",args:["hd1080"]}), "*");
              iframe.contentWindow.postMessage(JSON.stringify({event:"command",func:"setPlaybackQualityRange",args:["hd1080","highres"]}), "*");
            }
          } catch(_) {}
        }, ms));
      }, 600);
    }
  };
}

function _skipDetailTrailerKey(iframe) {
  if (iframe._fallbackTimer) { clearTimeout(iframe._fallbackTimer); delete iframe._fallbackTimer; }
  if (iframe._endTimer)      { clearTimeout(iframe._endTimer);      delete iframe._endTimer;      }
  const wrap = iframe._wrapId ? $(iframe._wrapId) : null;
  const img  = iframe._imgId  ? $(iframe._imgId)  : null;
  iframe.onload = null;
  if (wrap) wrap.classList.add("hidden");
  if (img)  { img.style.transition = "opacity 0.6s"; img.style.opacity = "1"; }
  const kind = iframe.id === "series-header-iframe" ? "tv" : "movie";
  const mb = $(kind === "tv" ? "series-mute-btn" : "detail-mute-btn"); if (mb) mb.classList.add("hidden");
  _cvCinemaReset(kind);
  _cvBlankIframe(iframe);
}

async function loadDetailTrailer(tmdbId, type, iframeId, wrapId, imgId, title="", sess=null) {
  try {
    const res = await API.trailer(tmdbId, type, title);
    // Garde anti-course : si on a quitté/changé de détail pendant le chargement, ne pas lancer le trailer
    if (sess !== null && sess !== _detailTrailerSession) return;
    const isTv = iframeId === "series-header-iframe";
    const ov = $(isTv ? "series-overlay" : "detail-overlay");
    if (!ov || ov.classList.contains("hidden")) return;
    if (isTv) _seriesTrailerKey = (res && res.key) ? res.key : null;
    else _detailTrailerKey = (res && res.key) ? res.key : null;
    if (!res || !res.key) return;
    // Bouton « Bande-annonce » : affiché seulement s'il y en a une (§6.10 Actions)
    const tb = $(isTv ? "series-trailer-btn" : "detail-trailer-btn"); if (tb) tb.hidden = false;
    // Lecture muette en fond : desktop à la souris seulement ; ailleurs, au tap (DET-01)
    if (!_cvCanAutoTrailer()) return;
    const po = $("player-overlay");
    if (po && !po.classList.contains("hidden")) return;       // le lecteur est ouvert par-dessus
    const iframe = $(iframeId);
    const wrap   = $(wrapId);
    if (!iframe || !wrap) return;
    iframe._wrapId = wrapId;
    iframe._imgId  = imgId;
    _setDetailVideoSrc(iframe, res.key);
  } catch (_) {}
}

function toggleDetailSound() {
  _detailMuted = !_detailMuted;
  if (_detailFadeTimer) { clearInterval(_detailFadeTimer); _detailFadeTimer = null; }
  _cvPaintMute("movie");
  if (_detailVideoEl) { _detailVideoEl.muted = _detailMuted; if (!_detailMuted) { try { _detailVideoEl.volume = 1; } catch (_) {} } return; }
  const iframe = $("detail-header-iframe");
  if (iframe && iframe.src && iframe.src.includes("youtube")) {
    iframe.contentWindow.postMessage(
      JSON.stringify({ event: "command", func: _detailMuted ? "mute" : "unMute", args: "" }),
      "*"
    );
  }
}

function toggleSeriesSound() {
  _detailMuted = !_detailMuted;
  if (_detailFadeTimer) { clearInterval(_detailFadeTimer); _detailFadeTimer = null; }
  _cvPaintMute("tv");
  if (_seriesVideoEl) { _seriesVideoEl.muted = _detailMuted; if (!_detailMuted) { try { _seriesVideoEl.volume = 1; } catch (_) {} } return; }
  const iframe = $("series-header-iframe");
  if (iframe && iframe.src && iframe.src.includes("youtube")) {
    iframe.contentWindow.postMessage(
      JSON.stringify({ event: "command", func: _detailMuted ? "mute" : "unMute", args: "" }),
      "*"
    );
  }
}
$("detail-close").addEventListener("click", () => _cvDismissDetail("movie"));
$("detail-overlay").addEventListener("click", e => {
  if (e.target === $("detail-overlay")) _cvDismissDetail("movie");
});
/* Bouton son : icône + libellé accessible selon l'état (partagé film / série) */
function _cvPaintMute(kind) {
  const b = $(kind === "tv" ? "series-mute-btn" : "detail-mute-btn");
  if (!b) return;
  b.innerHTML = _detailMuted ? SVG_MUTE : SVG_UNMUTE;
  b.setAttribute("aria-label", tr(_detailMuted ? "Activer le son" : "Couper le son"));
  b.setAttribute("aria-pressed", _detailMuted ? "false" : "true");
}
// YouTube end event + error detection (embed bloqué 101/150)
/* ══════════════ COUPER TOUTES LES BANDES-ANNONCES ═══════════════════════════
   Trois endroits jouent une bande-annonce en fond : la bannière de l'accueil, la
   fiche film et la fiche série (plus l'aperçu au survol). Le lecteur s'ouvre PAR
   DESSUS ces écrans sans les fermer — quand on lançait un film depuis la bannière,
   ou un épisode depuis la fiche série, la bande-annonce continuait donc de tourner
   derrière : deux sons en même temps. On coupe tout, d'un seul appel, au moment où
   le lecteur démarre (voir Player.open dans player.js). */
window.stopAllTrailers = function () {
  // Invalide les chargements de bande-annonce EN COURS : sans ça, une requête déjà
  // partie relançait une vidéo une seconde après l'ouverture du lecteur.
  _detailTrailerSession++;
  // Le hero aussi : sans ça son minuteur de rotation relançait une bande-annonce
  // (et un ffmpeg serveur) pendant la lecture (HOME-03).
  pauseHero();

  const stopIframe = (id, wrapId, imgId) => {
    const f = $(id);
    if (f) {
      f.onload = null;
      if (f._fallbackTimer) { clearTimeout(f._fallbackTimer); delete f._fallbackTimer; }
      if (f._endTimer)      { clearTimeout(f._endTimer);      delete f._endTimer;      }
      if (f._heroFallbackTimer) { clearTimeout(f._heroFallbackTimer); delete f._heroFallbackTimer; }
      // Copie vierge (ni src = "" qui rechargeait CinéVault dans l'iframe, ni
      // about:blank qui empilait une entrée d'historique mangeant le Retour suivant) :
      // l'iframe retirée emporte le lecteur YouTube, donc le son.
      _cvBlankIframe(f);
    }
    const w = wrapId && $(wrapId); if (w) w.classList.add("hidden");
    const i = imgId && $(imgId);   if (i) i.style.opacity = "1";
  };

  // Bannière d'accueil · fiche film · fiche série · aperçu au survol
  stopIframe("hero-iframe",          "hero-video-wrap",          "hero-img");
  stopIframe("detail-header-iframe", "detail-header-video-wrap", "detail-header-img");
  stopIframe("series-header-iframe", "series-header-video-wrap", "series-header-img");
  // Fiches : plus de vidéo → plus de bouton son ni de mode cinéma (lot W4)
  ["detail-mute-btn", "series-mute-btn"].forEach(id => { const b = $(id); if (b) b.classList.add("hidden"); });
  if (typeof _cvCinemaReset === "function") { _cvCinemaReset("movie"); _cvCinemaReset("tv"); }

  // Les bandes-annonces servies en flux direct sont des <video> : on les arrête aussi.
  for (const el of [_heroVideoEl, _detailVideoEl, _seriesVideoEl]) {
    if (el) { try { el.pause(); } catch (_) {} el.remove(); }
  }
  _heroVideoEl = null; _detailVideoEl = null; _seriesVideoEl = null;
};

window.addEventListener("message", evDetail => {
  if (!evDetail.data) return;
  try {
    const dd = (typeof evDetail.data === "string") ? JSON.parse(evDetail.data) : evDetail.data;

    // Identifier quelle iframe a envoyé le message
    const dIframe = $("detail-header-iframe");
    const sIframe = $("series-header-iframe");
    const hIframe = $("hero-iframe");
    const fromDetail = dIframe && evDetail.source === dIframe.contentWindow;
    const fromSeries = sIframe && evDetail.source === sIframe.contentWindow;
    const fromHero   = hIframe && evDetail.source === hIframe.contentWindow;

    // Détection erreur YouTube (embed désactivé = 101 ou 150)
    const errCode = dd.event === "onError" ? dd.info
      : (dd.event === "infoDelivery" && dd.info && dd.info.error) ? dd.info.error : null;
    if (errCode === 101 || errCode === 150) {
      if (fromDetail) _skipDetailTrailerKey(dIframe);
      if (fromSeries) _skipDetailTrailerKey(sIframe);
      if (fromHero && hIframe.src && hIframe.src.includes("youtube")) {
        hIframe.onload = null;
        if (hIframe._heroFallbackTimer) { clearTimeout(hIframe._heroFallbackTimer); delete hIframe._heroFallbackTimer; }
        _cvBlankIframe(hIframe);   // (src = "" rechargeait la page dans l'iframe + entrée d'historique)
        $("hero-video-wrap").classList.add("hidden");
        $("hero-img").style.opacity = "1";
      }
      return;
    }

    // Lire playerState depuis les deux formats YouTube possibles
    let st = null;
    if (dd.event === "infoDelivery" && dd.info != null && dd.info.playerState != null)
      st = dd.info.playerState;
    else if (dd.event === "onStateChange" && typeof dd.info === "number")
      st = dd.info;
    if (st === null) return;

    // ── Lecture (1) — uniquement si c'est le detail ou series iframe ──
    if (st === 1 && (fromDetail || fromSeries)) {
      // Forcer qualité HD maximale
      try {
        evDetail.source.postMessage(
          JSON.stringify({ event: "command", func: "setPlaybackQuality", args: ["hd1080"] }),
          "*"
        );
      } catch (_) {}
      const activeIframe = fromDetail ? dIframe : sIframe;
      const activeImg    = activeIframe._imgId ? $(activeIframe._imgId) : null;
      if (activeIframe._fallbackTimer) { clearTimeout(activeIframe._fallbackTimer); delete activeIframe._fallbackTimer; }
      if (activeIframe._endTimer)      { clearTimeout(activeIframe._endTimer);      delete activeIframe._endTimer;      }
      // Fondu de la bannière : la bande annonce est en lecture
      if (activeImg) { activeImg.style.transition = "opacity 1.2s"; activeImg.style.opacity = "0"; }
    }

    // ── Terminé (0) — uniquement depuis le bon iframe, jamais depuis hero ──
    if (st === 0 && fromDetail && !$("detail-overlay").classList.contains("hidden")) {
      const frame = dIframe;
      const wrap  = frame._wrapId ? $(frame._wrapId) : null;
      const img   = frame._imgId  ? $(frame._imgId)  : null;
      if (frame && !frame._endTimer) {
        frame._endTimer = setTimeout(() => {
          delete frame._endTimer;
          frame.onload = null;
          if (frame._fallbackTimer) { clearTimeout(frame._fallbackTimer); delete frame._fallbackTimer; }
          if (wrap) wrap.classList.add("hidden");
          if (img)  { img.style.transition = "opacity 0.8s"; img.style.opacity = "1"; }
          _cvBlankIframe(frame);
        }, 800);
      }
    }
    if (st === 0 && fromSeries && !$("series-overlay").classList.contains("hidden")) {
      const frame = sIframe;
      const wrap  = frame._wrapId ? $(frame._wrapId) : null;
      const img   = frame._imgId  ? $(frame._imgId)  : null;
      if (frame && !frame._endTimer) {
        frame._endTimer = setTimeout(() => {
          delete frame._endTimer;
          frame.onload = null;
          if (frame._fallbackTimer) { clearTimeout(frame._fallbackTimer); delete frame._fallbackTimer; }
          if (wrap) wrap.classList.add("hidden");
          if (img)  { img.style.transition = "opacity 0.8s"; img.style.opacity = "1"; }
          _cvBlankIframe(frame);
        }, 800);
      }
    }
  } catch (_) {}
});

/* ══════════════════════════════ SERIES ════════════════════════ */
let _activeSeriesLoad = null;
function loadSeries(options = {}) {
  const p = _loadSeriesInner(options);
  const pending = _activeSeriesLoad = { user: Auth.user?.id };
  const clear = () => { if (_activeSeriesLoad === pending) _activeSeriesLoad = null; };
  p.then(clear, clear);
  App.seriesReady = p;
  return p;
}
async function _loadSeriesInner(options = {}) {
  const seq = ++_catalogLoadSeq.series;
  const user = Auth.user?.id;
  const current = () => seq === _catalogLoadSeq.series && user === Auth.user?.id;
  try {
    const fresh = await API.series();
    if (!current()) return;
    if (!Array.isArray(fresh)) throw new Error(tr("Réponse de catalogue invalide"));
    const recovered = _clearCatalogLoadError("series");
    if (options.background && !recovered && JSON.stringify(fresh) === JSON.stringify(App.series)) return true;
    App.series = fresh;
    window.CvWeeklyTop10.refreshLibrary();
    _scheduleCatalogPaint("series", fresh, () => {
      buildSeriesFilterBar();
      renderSeries();
    });
    if (App.view === "series") _configHeaderDD("series");   // genres prêts → remplit le menu
  } catch (e) {
    if (!current()) return;
    if (!options.background || !App.series.length) _catalogLoadFailed("series", e, loadSeries);
    if (options.background) throw e;
  }
}

/* « Série vue » = tous ses épisodes (avec fichier) vus — même règle que le serveur
   (/api/series). Recalculée localement après un marquage ou une lecture (vu-11). */
function _applySeriesWatched(showKey, episodes) {
  const eps = (episodes || []).filter(e => e.file_path);
  if (!showKey || !eps.length) return;
  const all = eps.every(e => e.watch_status === "watched");
  const s = (App.series || []).find(x => x.show_key === showKey);
  if (s && !!s.watched !== all) {
    s.watched = all;
    try {
      const k = CSS.escape(showKey);
      document.querySelectorAll(`.card[data-show-key="${k}"], .row-card[data-show-key="${k}"], .cv-card[data-show-key="${k}"]`).forEach(card => {
        if (card.dataset.type === "inprogress") return;
        if (card.classList.contains("cv-card")) { _cvCardState(card, 0, all); return; }   // cartes v3
        const cls = card.classList.contains("row-card") ? "row-card-watched" : "card-watched";
        let b = card.querySelector("." + cls);
        if (all && !b) { b = document.createElement("div"); b.className = cls; b.title = "Vu"; b.textContent = "✓"; card.appendChild(b); }
        else if (!all && b) b.remove();
      });
    } catch (_) {}
    if (window.BubbleWall && typeof BubbleWall.refresh === "function") BubbleWall.refresh(showKey);
  }
}

// renderSeries : js/catalog.js (lot W3) — accueil (billboard + rangées) OU grille filtrée.

/* ── Accueil du catalogue SÉRIES : même rythme que les films ────────────────── */
function buildSeriesRows(wrap) {
  wrap.innerHTML = "";
  const all = (App.series || []).filter(s => s.poster_path && !_isPseudoShow(s.show_key));
  if (!all.length) { wrap.appendChild(window.CvWeeklyTop10.createRow("show")); return; }
  _placeBillboard("series", all, "show", true);

  const seen = new Set();
  const take = (arr, n = 20) => {
    const out = [];
    for (const x of arr) { if (out.length >= n) break; if (!seen.has(x.show_key)) { seen.add(x.show_key); out.push(x); } }
    return out;
  };
  const byRating = (a, b) => (b.vote_average || 0) - (a.vote_average || 0);
  const year = s => +String(s.first_air_date || "").slice(0, 4) || 0;
  const nS = s => +s.number_of_seasons || 0;
  const wc = s => +s.watched_count || 0, ec = s => +s.episode_count || 0;
  const goGenre = g => {
    App.filter.genre = g; App.filter.showAll = false;
    renderSeries();
    const v = $("view-series"); if (v) v.scrollTop = 0;
  };

  // « Récemment ajoutées » D'ABORD (voir buildMoviesRows) ; le Top 10 reste un vrai
  // classement, il peut recroiser cette rangée.
  const recent   = take([...all].sort((a, b) => _addedMs(b) - _addedMs(a)));
  window.CvWeeklyTop10.items("show").forEach(s => { if (s.show_key) seen.add(s.show_key); });
  // Les données /api/home alimentent cette rangée uniquement dans Séries.
  const episodeShows=new Set();
  const newEps = (App.homeData?.new_episodes || App._homeNewEps || []).filter(e => e.file_path&&all.some(s => s.show_key===e.show_key)&&!episodeShows.has(e.show_key)&&episodeShows.add(e.show_key));
  const almost   = take(all.filter(s => ec(s) > 0 && wc(s) > 0 && wc(s) / ec(s) >= .5 && wc(s) < ec(s)).sort((a, b) => wc(b) / ec(b) - wc(a) / ec(a)));
  const next     = take(_dailyShuffle(all.filter(s => wc(s) === 0 && (s.vote_average || 0) >= 7.4), 4));
  const binge    = take(_dailyShuffle(all.filter(s => nS(s) >= 3), 5));
  const minis    = take(_dailyShuffle(all.filter(s => nS(s) === 1 && ec(s) > 0 && ec(s) <= 12), 6));
  const cult     = take(_dailyShuffle(all.filter(s => year(s) && year(s) < 2005 && (s.vote_average || 0) >= 7), 7));
  const fresh    = take([...all].filter(s => year(s) >= new Date().getFullYear() - 3).sort((a, b) => year(b) - year(a) || byRating(a, b)));

  const genreMap = {};
  all.forEach(s => (s.genres || []).forEach(g => { const gn = g.name || g; if (gn) (genreMap[gn] = genreMap[gn] || []).push(s); }));
  const genreRows = _dailyShuffle(Object.entries(genreMap).filter(([, a]) => a.length >= 5), 19).slice(0, 6)
    .map(([g, items]) => ({ title: g, items: take(_dailyShuffle(items, g.length)), seeAll: () => goGenre(g), total: items.length }));

  const P = [];
  const add = (r, min = 4) => { if (r && r.items && r.items.length >= min) P.push(r); };
  add({ title: "Récemment ajoutées", items: recent, seeAll: () => { App.filter.showAll = true; renderSeries(); }, total: all.length, opts: { isNew: _isRecent } }, 3);
  P.push({ weeklyTop: "show" });
  if(newEps.length)P.push({episodePanorama:newEps});
  const spotSeen = new Set();
  const sp1 = _cvPickSpot(all, true, 29, spotSeen), sp2 = _cvPickSpot(all, true, 53, spotSeen);
  if (sp1) P.push({ spot: sp1, kicker: "La série à dévorer" });
  add({ title: "Presque terminées", items: almost }, 3);
  add({ title: "Parcourir par genre", items: _genreTiles(all, goGenre), type: "genre" }, 4);
  add({ title: "Tes prochaines séries", items: next });
  add({ title: "À binge-watcher", items: binge });
  genreRows.slice(0, 2).forEach(r => add(r));
  if (sp2) P.push({ spot: sp2, kicker: "À découvrir" });
  add({ title: "Mini-séries", items: minis });
  add({ title: "Nouveautés de ces dernières années", items: fresh });
  genreRows.slice(2, 4).forEach(r => add(r));
  add({ title: "Séries cultes", items: cult });
  genreRows.slice(4).forEach(r => add(r));

  P.forEach((r, i) => {
    if(r.episodePanorama){wrap.appendChild(_cvEpisodePanoramaRow(r.episodePanorama));return;}
    if (r.weeklyTop) { wrap.appendChild(window.CvWeeklyTop10.createRow(r.weeklyTop)); return; }
    if (r.spot) { wrap.appendChild(_cvSpotlight(r.spot, true, r.kicker)); return; }
    const row = buildRow(r.title, r.items, r.type || "show", !!r.top10, "", r.seeAll || null, { ...(r.opts || {}), immersive: true, total: r.total || 0 });
    if (i < 3) row.classList.add("cv-rise");
    wrap.appendChild(row);
  });
}

// buildSeriesFilterBar, makeSeriesCard : js/catalog.js (lot W3).

/* ══════════════════════════════ SERIES DETAIL ══════════════════ */
let _currentSeries = null;


/* Saisons RÉELLEMENT sur le serveur (« 3/5 saisons ») : ligne des faits, affinée quand
   /api/series/missing répond (on vérifie qu'on est toujours sur la même série). */
async function _fillSeasonsPill(showKey) {
  let m;
  try { m = await API.seriesMissing(showKey); } catch (_) { return; }
  if (!_currentSeries || _currentSeries.show_key !== showKey) return;
  const seasons = (m && m.seasons) || [];
  if (!seasons.length) return;
  const owned = seasons.filter(s => (s.present || 0) > 0).length;
  const total = seasons.length;
  const complete = owned >= total && seasons.every(s => (s.present || 0) >= (s.total || 0));
  const detail = seasons.map(s => {
    const p = s.present || 0, t = s.total || 0;
    return p === 0 ? tr("S{s} : absente", { s: s.season }) : tr("S{s} : {p}/{t}", { s: s.season, p, t });
  }).join(" · ");
  const facts = $("series-info-card");
  if (!facts) return;
  const html = `<span class="${complete ? "cv-detail__ok" : "cv-detail__warn"}">${trn(total, "{owned}/{n} saison", "{owned}/{n} saisons", { owned })}${tr(complete ? " · complète" : " · incomplète")}</span>
    <span class="cv-detail__fact-sub">${esc(detail)}</span>`;
  const row = facts.querySelector('[data-fact="Sur le serveur"]');
  if (row) row.querySelector("dd").innerHTML = html;
  else facts.insertAdjacentHTML("beforeend", _cvFactHtml("Sur le serveur", html));
}

/* ══════════════════════════════ FICHE SÉRIE (v3, lot W4) ══════════════════════════════
   §6.11 : CTA unique (Reprendre S2 · É4 · reste 18 min / Épisode suivant / Lecture /
   Revoir), carte « À suivre », compteur « 12/49 vus », saisons en sélection unique
   blanche (défaut = saison de l'épisode à lancer, jamais S0 d'abord), lignes
   d'épisode à hauteur fixe, « Marquer vus jusqu'ici », pas de défilement imbriqué ;
   la fiche RESTE ouverte sous le lecteur et, au retour, rend le focus à l'épisode lu. */
let _seriesDetailSeq = 0;
let _seriesReturn = null;          // épisode lancé depuis la fiche (retour du lecteur)
const _seriesShown = {};           // saison → nombre d'épisodes affichés (« Afficher les N suivants »)

async function openSeriesDetail(showKey, returnTo, routeHash = "#/serie/" + encodeURIComponent(showKey)) {
  if (window.CvLibraries?.denied("series")) return;
  if (document.body.classList.contains("cv-actor-open") && typeof returnTo !== "function" && !window._navApplying) return _cvOpenActorTitle("tv", showKey, document.activeElement);
  _cvQuietHeroIframe();   // cf. openMovieDetail
  pauseHero();
  _closeTrailerFs({ noFocus: true });   // bande-annonce plein écran fermée (ouverture par le code)
  const overlay = $("series-overlay"), modal = $("series-modal");
  _cvTvReset(modal);
  const wasHidden = overlay.classList.contains("hidden");
  if ((wasHidden || typeof returnTo === "function") && window.navPush) {
    const n0 = window._navStack ? window._navStack.length : 0;
    window.navPush(() => { closeSeriesDetail(); if (typeof returnTo === "function") returnTo(); }, { hash: routeHash });
    _seriesDetailNav = !window._navStack || window._navStack.length > n0;
  }
  const seq = ++_seriesDetailSeq;
  _currentSeries = null;
  overlay.classList.remove("hidden");
  _cvLayerOpen(overlay);
  requestAnimationFrame(() => { if (seq === _seriesDetailSeq) overlay.classList.add("visible"); });
  overlay.scrollTop = 0;
  _cvBindChrome(overlay, "tv");
  _cvCinemaReset("tv");
  _cvWatchPlayerClose();
  _cvRouteSet(routeHash);

  const hImg    = $("series-header-img");
  const hVid    = $("series-header-video-wrap");
  const hIframe = $("series-header-iframe");
  hIframe.onload = null;
  _cvBlankIframe(hIframe);
  hVid.classList.add("hidden");
  hImg.style.opacity = "1";
  if (_seriesVideoEl) { try { _seriesVideoEl.pause(); } catch (_) {} _seriesVideoEl.remove(); _seriesVideoEl = null; }

  const muteBtn = $("series-mute-btn");
  _detailMuted = true;
  _seriesTrailerKey = null;
  muteBtn.innerHTML = SVG_MUTE;
  muteBtn.onclick = toggleSeriesSound;
  muteBtn.classList.add("hidden");

  // Remise à zéro + squelette ; ce que le catalogue sait déjà s'affiche tout de suite
  modal.classList.add("is-loading"); modal.classList.remove("is-error", "is-poster-hero", "is-cinema");
  ["series-meta", "season-tabs", "episodes-list", "series-info-card", "series-ratings", "series-rt-reviews", "series-similar", "series-cast"].forEach(id => { const el = $(id); if (el) el.innerHTML = ""; });
  $("series-overview").textContent = "";
  ["series-intro", "series-genres", "series-credits"].forEach(id => { $(id).textContent = ""; $(id).hidden = true; });
  ["series-cast-section", "series-similar-section", "series-overview-toggle", "series-ratings-section", "series-rt-section"].forEach(id => { const el = $(id); if (el) el.classList.add("hidden"); });
  ["series-status", "series-upnext", "series-error", "series-universe", "series-trailer-btn", "season-watch-btn", "series-spoilers-btn", "episodes-more", "series-rating-quote", "series-info-more", "series-cast-more", "series-similar-more", "series-rt-more"].forEach(id => { const el = $(id); if (el) el.hidden = true; });
  $("series-info-card").classList.remove("is-expanded");
  $("series-rt-section").classList.remove("is-expanded");
  _cvSetCta($("series-play-btn"), "play", tr("Lecture"));
  $("series-play-btn").onclick = null;
  const known = (App.series || []).find(x => x.show_key === showKey);
  const knownTitle = known ? (known.name || known.show_name || "") : "";
  $("series-title").textContent = knownTitle;
  $("series-bar-title").textContent = knownTitle;
  _cvSetLogo(modal, "series-logo", known && known.logo_path);
  hImg.src = known ? (known.backdrop_path ? API.imageUrl(known.backdrop_path, _cvHeroSize()) : (known.poster_path ? API.imageUrl(known.poster_path, "w780") : "")) : "";
  requestAnimationFrame(() => _cvFocusInitial(overlay));

  let d;
  try { d = await API.seriesDetail(showKey); }
  catch (e) {
    if (seq !== _seriesDetailSeq) return;
    console.warn("Fiche série :", e);
    _cvDetailError(modal, "series-error", () => openSeriesDetail(showKey), closeSeriesDetail);
    return;
  }
  if (seq !== _seriesDetailSeq) return;
  d.show_key = d.show_key || showKey;
  _currentSeries = d;
  modal.classList.remove("is-loading");
  // Focus initial sur le CTA une fois visible (pendant le squelette il est masqué et
  // le focus restait sur <body> : Tab et D-pad partaient de nulle part — A11Y-01)
  requestAnimationFrame(() => { if (seq === _seriesDetailSeq && (!overlay.contains(document.activeElement) || document.activeElement === $("series-play-btn"))) _cvFocusInitial(overlay); });
  await _renderSeriesDetail(d, showKey, seq);
}

async function _renderSeriesDetail(d, showKey, seq) {
  const alive = () => seq === _seriesDetailSeq && _currentSeries === d;
  const modal = $("series-modal");
  const name = d.name || d.show_name || "?";
  const calendarHost = $('series-follow-calendar');
  if (calendarHost) window.CvCalendar?.mountFollow(calendarHost, showKey);
  $("series-title").textContent = name;
  $("series-bar-title").textContent = name;
  const known = (App.series || []).find(x => x.show_key === showKey);
  _cvSetLogo(modal, "series-logo", d.logo_path || (known && known.logo_path) || "");

  const hImg = $("series-header-img");
  const big = d.backdrop_path ? API.imageUrl(d.backdrop_path, _cvHeroSize()) : (d.poster_path ? API.imageUrl(d.poster_path, "w780") : "");
  if (big) modal.style.setProperty("--cv-movie-art", `url(${JSON.stringify(big)})`);
  else modal.style.removeProperty("--cv-movie-art");
  if (big && hImg.getAttribute("src") !== big) hImg.src = big;
  modal.classList.toggle("is-poster-hero", !d.backdrop_path);

  // Méta : 2017 · 4 saisons · 49 épisodes · ★ 7,5
  const withFile = (d.episodes || []).filter(e => e.file_path);
  const nSeasons = +d.number_of_seasons || (d.seasons || []).filter(s => +s > 0).length;
  const parts = [];
  if (d.first_air_date) parts.push(`<span>${esc(d.first_air_date.slice(0, 4))}</span>`);
  if (nSeasons) parts.push(`<span>${trn(nSeasons, "{n} saison", "{n} saisons")}</span>`);
  if (withFile.length) parts.push(`<span class="cv-tnum">${trn(withFile.length, "{n} épisode", "{n} épisodes")}</span>`);
  if (+d.vote_average > 0) parts.push(`<span class="cv-detail__rating">${_CV_IC.star}${_cvNum(d.vote_average)}</span>`);
  const has4k = withFile.some(e => +e.video_height >= 2000);
  $("series-meta").innerHTML = parts.join('<span class="cv-detail__dot" aria-hidden="true">·</span>')
    + (has4k ? `<span class="cv-badge cv-badge--tech">4K</span>` : "");

  _cvSynopsis("series-overview", "series-overview-toggle", name, d.overview || "");
  $("series-intro").textContent = d.overview || "";
  $("series-intro").hidden = !d.overview;
  _cvLeadMore("series-intro");
  _cvBindMore("tv", "series-more-btn");

  // Faits
  const genreNames = (Array.isArray(d.genres) ? d.genres : []).map(g => g.name || g).filter(Boolean);
  $("series-genres").innerHTML = genreNames.map(g => `<span class="cvx-chip">${esc(_cvGenreName(g))}</span>`).join("");
  $("series-genres").hidden = !genreNames.length;
  const crs = (Array.isArray(d.creators) ? d.creators : []).map(c => (typeof c === "string" ? c : (c && c.name) || "")).filter(Boolean);
  const creatorHtml = crs.slice(0, 3).map(c => `<button type="button" class="cv-detail__genre cv-detail__creator" data-creator="${esc(c)}">${esc(c)}</button>`).join("");
  d._cvCreators = crs.slice(0, 2);
  _cvHeroCredits("series-credits", [["Créé par {noms}", d._cvCreators]]);
  const facts = $("series-info-card");
  facts.innerHTML = _cvFactsHtml([
    ["Création", creatorHtml, true],
    ["Genres", genreNames.map(_cvGenreName).join(", ")],
    ["Première diffusion", _fmtDate(d.first_air_date) || (d.first_air_date || "").slice(0, 4)],
    ["Épisodes disponibles", withFile.length ? String(withFile.length) : ""],
  ]);
  // « Créé par X » ouvre la page personne (même écran qu'un acteur — §6.12)
  facts.querySelectorAll(".cv-detail__creator").forEach(b => b.addEventListener("click", () => {
    const c = (d.creators || []).find(x => (typeof x === "string" ? x : x && x.name) === b.dataset.creator);
    openActorPage(b.dataset.creator, "", "Création", (c && c.profile_path) || "");
  }));
  _fillSeasonsPill(showKey);
  if (showKey) API.seriesLocation(showKey).then(loc => {
    if (!alive() || !loc) return;
    const rows = [];
    if (loc.size) rows.push(["Poids total", window.cvI18n?.isEn ? String(loc.size).replace(/\bTo\b/, "TB").replace(/\bGo\b/, "GB").replace(/\bMo\b/, "MB").replace(",", ".") : loc.size]);
    if (_isAdminUser() && loc.disks && loc.disks.length) rows.push(["Emplacement", loc.disks.join(", ") + (loc.folder ? " · " + loc.folder : "")]);
    facts.insertAdjacentHTML("beforeend", _cvFactsHtml(rows));
    $("series-info-more").hidden = facts.children.length <= 7;
  }).catch(() => {});

  const infoMore = $("series-info-more");
  infoMore.hidden = facts.children.length <= 7;
  infoMore.textContent = "Toutes les informations";
  infoMore.setAttribute("aria-expanded", "false");
  infoMore.onclick = () => {
    const expanded = facts.classList.toggle("is-expanded");
    infoMore.setAttribute("aria-expanded", String(expanded));
    infoMore.textContent = expanded ? "Réduire les informations" : "Toutes les informations";
  };

  // Actions
  $("series-share-btn").onclick = event => void CvInvitations.shareSeries(d, event.currentTarget, App.series);
  $("series-ost-btn").onclick = () => openSoundtrack(name, "", true, d.tmdb_id);
  $("series-trailer-btn").onclick = openSeriesTrailerFs;
  _bindSeriesActions(d);
  const seriesListBtn = $("series-video-list-btn");
  if (seriesListBtn) seriesListBtn.onclick = () => window.CvVideoLists?.add("show", showKey, name, seriesListBtn);

  // Bande-annonce (clé toujours cherchée ; lecture de fond sur desktop seulement)
  if (+d.tmdb_id > 0) {
    const _sess = ++_detailTrailerSession;
    setTimeout(() => {
      if (_sess !== _detailTrailerSession || !alive()) return;
      loadDetailTrailer(d.tmdb_id, "tv", "series-header-iframe", "series-header-video-wrap", "series-header-img", name, _sess);
    }, 600);
  }

  // Notes : TMDB + Rotten Tomatoes (+ avis de presse)
  const notes = $("series-ratings");
  notes.dataset.sk = showKey;
  if (+d.vote_average > 0) {
    notes.innerHTML = _cvNoteTile("TMDB", _cvNum(d.vote_average), "/10", "Note moyenne", "tmdb");
    $("series-ratings-section").classList.remove("hidden");
  }
  const rtYear = d.first_air_date ? parseInt(d.first_air_date.slice(0, 4), 10) : 0;
  API.rt(name, rtYear, "tv").then(rt => {
    if (!rt || !rt.found || !alive() || notes.dataset.sk !== showKey) return;
    const t = _cvRtTiles(rt);
    if (t) { notes.insertAdjacentHTML("beforeend", t); $("series-ratings-section").classList.remove("hidden"); }
    if (Array.isArray(rt.reviews) && rt.reviews.length) {
      $("series-rt-reviews").innerHTML = rt.reviews.slice(0, 6).map(_rtQuote).join("");
      $("series-rt-section").classList.remove("hidden");
      const quote = $("series-rating-quote");
      quote.innerHTML = _rtQuote(rt.reviews[rt.reviews.length > 1 ? 1 : 0]); quote.hidden = false;
      $("series-ratings-section").classList.remove("hidden");
      const more = $("series-rt-more"), count = Math.min(rt.reviews.length, 6);
      more.hidden = count <= 2;
      more.textContent = tr("Voir les {n} avis", { n: count });
      more.setAttribute("aria-expanded", "false");
      more.onclick = () => {
        const expanded = $("series-rt-section").classList.toggle("is-expanded");
        more.setAttribute("aria-expanded", String(expanded));
        more.textContent = expanded ? tr("Réduire les avis") : tr("Voir les {n} avis", { n: count });
      };
    }
  }).catch(() => {});

  // Distribution, univers, séries similaires (possédées d'abord)
  if (+d.tmdb_id > 0) {
    API.seriesCast(d.tmdb_id).then(r => {
      if (!alive()) return;
      _cvFillCast("series-cast", "series-cast-section", (r && r.cast) || []);
      _cvHeroCredits("series-credits", [["Créé par {noms}", d._cvCreators], ["Avec {noms}", ((r && r.cast) || []).slice(0, 3).map(c => c.name), true]]);
      _cvMovieRailMore("series-cast-section", "series-cast", "series-cast-more");
    }).catch(() => {});
    _cvFillUniverse("series-universe", d.tmdb_id, "tv", alive);
    // GET /api/movies/similar?type=tv (biblio d'abord), repli /api/series/similar
    _cvFetchSimilar(d.tmdb_id, "tv").then(async list => {
      if (!alive()) return;
      if (list && list.length && _cvFillSimilar("series-similar", "series-similar-section", list, "tv", d.tmdb_id)) return;
      let r = null;
      try { r = await API.seriesSimilar(d.tmdb_id); } catch (_) {}
      if (alive()) _cvFillSimilar("series-similar", "series-similar-section", (r && r.similar) || [], "tv", d.tmdb_id);
    }).catch(() => {});
  }

  // Épisodes : saison de l'épisode que « Lecture » propose (next_up du serveur), tout de
  // suite ; puis la reprise en cours (in-progress) affine le CTA et la saison.
  Object.keys(_seriesShown).forEach(k => delete _seriesShown[k]);
  const first = _seriesPlayTarget(d, null);
  d._cvNextFp = first.ep ? first.ep.file_path : null;
  _cvRenderSeriesCta(d, first);
  _cvSeriesStatus(d);
  const seasons = _cvSeasonList(d);
  const startSeason = first.ep && seasons.includes(first.ep.season_number) ? first.ep.season_number : (seasons.find(s => s > 0) ?? seasons[0]);
  if (seasons.length) showSeason(startSeason);

  // Progression de TOUS les épisodes du compte en UNE requête (vu-14 / SER-01)
  await _loadSeriesProgress(d);
  if (!alive()) return;
  const tgt = await _cvSeriesPlayState(d, seq);
  if (!alive()) return;
  const cur = _cvCurrentSeason();
  const want = (tgt && tgt.ep && tgt.resuming) ? tgt.ep.season_number : cur;
  if (seasons.length) showSeason(want != null ? want : startSeason);
  _cvSeriesStatus(d);
}

/* Saisons triées, hors-séries (0) EN DERNIER (SER-03) */
function _cvSeasonList(d) {
  const set = new Set((d.seasons || []).map(Number));
  (d.episodes || []).forEach(e => set.add(+e.season_number || 0));
  return [...set].filter(n => !isNaN(n)).sort((a, b) => ((a === 0) - (b === 0)) || (a - b));
}
function _cvCurrentSeason() {
  const t = document.querySelector('#season-tabs [aria-selected="true"]');
  if (t) return +t.dataset.season;
  const s = $("season-select"); return s ? +s.value : null;
}

async function _cvRefreshSeriesCatalog() {
  const d=_currentSeries,overlay=$("series-overlay"),seq=_seriesDetailSeq;
  if(!d||!overlay||overlay.classList.contains("hidden"))return;
  const active=_cvCurrentSeason(),scroll=overlay.scrollTop;
  const fresh=await API.seriesDetail(d.show_key).catch(()=>null);
  if(!fresh||seq!==_seriesDetailSeq||d!==_currentSeries)return;
  const before=JSON.stringify([d.episodes,d.next_up]);
  d.episodes=fresh.episodes||[];d.seasons=fresh.seasons||d.seasons;d.next_up=fresh.next_up||null;
  await _loadSeriesProgress(d);
  if(seq!==_seriesDetailSeq||d!==_currentSeries)return;
  if(before===JSON.stringify([d.episodes,d.next_up]))return;
  const finishLive=window.CvLiveDom?.capture($('episodes-list'));
  const target = _seriesPlayTarget(d, null);
  d._cvNextFp = target.ep?.file_path || null;
  _cvRenderSeriesCta(d, target);
  _bindSeriesActions(d);_cvSeriesStatus(d);
  const seasons=_cvSeasonList(d);showSeason(seasons.includes(active)?active:seasons[0]||0);
  finishLive?.();
  overlay.scrollTop=scroll;
}

/* Reprise en cours (in-progress) > next_up du serveur > suite logique (C5) */
async function _cvSeriesPlayState(d, seq) {
  const request = d._cvPlayStateRequest = Symbol();
  let ip = null, nx = null;
  try {
    const all = (await API.inProgress()).filter(x => x.type === "episode" && x.show_key === d.show_key);
    ip = all.find(x => !x.next_episode) || null;
    nx = all.find(x => x.next_episode) || null;   // « épisode suivant » d'un serveur sans next_up
  } catch (_) {}
  if (seq !== _seriesDetailSeq || _currentSeries !== d || d._cvPlayStateRequest !== request) return null;
  const tgt = _seriesPlayTarget(d, ip, nx);
  d._cvNextFp = tgt.ep ? tgt.ep.file_path : null;
  _cvRenderSeriesCta(d, tgt);
  return tgt;
}

function _cvRenderSeriesCta(d, tgt) {
  const btn = $("series-play-btn"), up = $("series-upnext");
  const ep = tgt && tgt.ep;
  if (!ep || !ep.file_path) {
    _cvSetCta(btn, "play", tr("Lecture"));
    btn.onclick = () => toast(tr("Aucun épisode lisible pour cette série"), "error");
    up.hidden = true;
    return;
  }
  const se = _cvSE(ep.season_number, ep.episode_number);
  const anySeen = (d.episodes || []).some(e => e.file_path && e.watch_status === "watched");
  const resuming = tgt.resuming && tgt.pos > 8;
  const left = resuming && tgt.dur > 60 ? Math.max(0, tgt.dur - tgt.pos) : 0;
  if (resuming) _cvSetCta(btn, "play", tr("Reprendre {se}", { se }), left ? tr("reste {left}", { left: _cvDur(left) }) : "");
  else if (tgt.rewatch) _cvSetCta(btn, "replay", tr("Revoir {se}", { se }));
  else if (anySeen) _cvSetCta(btn, "play", tr("Épisode suivant {se}", { se }));
  else _cvSetCta(btn, "play", tr("Lecture {se}", { se }));
  btn.onclick = () => _cvPlayEpisode(d, ep, { resume: resuming });
  // Carte « À suivre » : vignette + « S2 · É5 · Titre » + durée ; toucher = lecture
  const thumb = ep.still_path ? API.imageUrl(ep.still_path, "w300") : (d.backdrop_path ? API.imageUrl(d.backdrop_path, "w300") : "");
  const dur = +ep.runtime > 0 ? _cvRuntime(ep.runtime) : "";
  up.innerHTML = `<span class="cv-detail__upnext-thumb">${thumb ? `<img src="${thumb}" alt="" loading="lazy" decoding="async" onerror="this.remove()" />` : ""}
      <span class="cv-detail__upnext-play" aria-hidden="true">${_CV_IC.play}</span>
      ${resuming && tgt.dur > 0 ? `<span class="cv-progress cv-progress--on-image cv-detail__upnext-bar" style="--p:${(tgt.pos / tgt.dur).toFixed(3)}"><i></i></span>` : ""}</span>
    <span class="cv-detail__upnext-txt">
      <span class="cv-detail__upnext-k">${tr(resuming ? "En cours" : (tgt.rewatch ? "Depuis le début" : "À suivre"))}</span>
      <span class="cv-detail__upnext-title" data-no-tr>${esc(se)}${ep.title ? " · " + esc(ep.title) : ""}</span>
      <span class="cv-detail__upnext-meta cv-tnum">${resuming && left ? esc(tr("Reste {left}", { left: _cvDur(left) })) : esc(dur)}</span>
    </span>`;
  up.setAttribute("aria-label", `${tr(resuming ? "Reprendre" : "Lire")} ${se}${ep.title ? ", " + ep.title : ""}`);
  up.onclick = () => _cvPlayEpisode(d, ep, { resume: resuming });
  up.hidden = false;
}

/* Compteur « 12/49 vus » + mini-barre (ligne d'état personnelle de la série) */
function _cvSeriesStatus(d) {
  const st = $("series-status");
  if (!st) return;
  const eps = (d.episodes || []).filter(e => e.file_path && (+e.season_number || 0) > 0);
  const list = eps.length ? eps : (d.episodes || []).filter(e => e.file_path);
  const seen = list.filter(e => e.watch_status === "watched").length;
  if (!list.length || !seen) { st.hidden = true; st.innerHTML = ""; return; }
  const all = seen >= list.length;
  st.classList.toggle("is-watched", all);
  st.innerHTML = `${all ? `<span class="cv-badge cv-badge--watched">Vu</span>` : `<span class="cv-progress cv-detail__status-mini" style="--p:${(seen / list.length).toFixed(3)}"><i></i></span>`}
    <span class="cv-detail__status-text cv-tnum">${all ? tr("Série vue · {seen}/{n} épisodes", { seen, n: list.length }) : tr("{seen}/{n} vus", { seen, n: list.length })}</span>`;
  st.hidden = false;
  // Historique des épisodes vus (même feuille que l'ancienne carte « Mon activité »)
  if (+d.tmdb_id > 0) API.watchActivity(d.tmdb_id, "tv").then(act => {
    const watches = (act && Array.isArray(act.watches)) ? act.watches : [];
    if (!watches.length || _currentSeries !== d || st.hidden || st.querySelector(".cv-detail__status-btn")) return;
    const last = _cvDateTs(watches[0].watched_at);
    const b = document.createElement("button");
    b.type = "button"; b.className = "cv-detail__status-btn";
    b.setAttribute("aria-label", tr("Voir l'historique des épisodes vus"));
    b.innerHTML = `${last ? `<span class="cv-detail__status-text">${esc(tr("· dernier le {date}", { date: last }))}</span>` : ""}${_CV_IC.chevR}`;
    b.onclick = () => showActivityHistory(watches, true);
    st.appendChild(b);
  }).catch(() => {});
}

/* Lecture d'un épisode depuis la fiche : la fiche reste ouverte SOUS le lecteur ;
   au retour, la liste revient sur l'épisode lu (§6.11, §7.5). */
function _cvPlayEpisode(d, ep, opts = {}) {
  if (!ep || !ep.file_path) { toast(tr("Fichier introuvable"), "error"); return; }
  const label = `${d.name || d.show_name || ""} — ${_sxex(ep.season_number, ep.episode_number)} — ${ep.title || ""}`;
  _seriesReturn = { showKey: d.show_key, fp: ep.file_path, season: ep.season_number };
  _cvWatchPlayerClose();
  if (opts.fromStart) { Player.open(ep.file_path, label, 0, _buildEpCtx(d, ep.file_path)); return; }
  // Position propre de l'épisode (C5) ; terminé → depuis le début (C4).
  const current = _beginOpening(label, ep.file_path);
  _withTimeout(API.seriesProgress(ep.file_path), 1500).then(p => {
    if (!current()) return;
    const src = p || (typeof ep.position === "number" ? ep : null);
    if (opts.resume) App._explicitResume = true;
    Player.open(ep.file_path, label, _resumeStart(src), _buildEpCtx(d, ep.file_path));
  });
}
let _cvPlayerObs = null;
function _cvWatchPlayerClose() {
  if (_cvPlayerObs || !window.MutationObserver) return;
  const po = $("player-overlay");
  if (!po) return;
  let wasOpen = !po.classList.contains("hidden");
  _cvPlayerObs = new MutationObserver(() => {
    const open = !po.classList.contains("hidden");
    if (open) { wasOpen = true; return; }
    if (wasOpen) { wasOpen = false; _cvAfterPlayer(); }
  });
  _cvPlayerObs.observe(po, { attributes: true, attributeFilter: ["class"] });
}
async function _cvAfterPlayer() {
  const r = _seriesReturn; _seriesReturn = null;
  const ov = $("series-overlay");
  if (!r || !_currentSeries || _currentSeries.show_key !== r.showKey || ov.classList.contains("hidden")) return;
  const d = _currentSeries, seq = _seriesDetailSeq;
  await new Promise(ok => setTimeout(ok, 900));   // laisse la dernière sauvegarde de position se faire
  let fresh = null;
  try { fresh = await API.seriesDetail(r.showKey); } catch (_) {}
  if (seq !== _seriesDetailSeq || _currentSeries !== d) return;
  if (fresh) { d.episodes = fresh.episodes || d.episodes; d.next_up = fresh.next_up || null; }
  await _loadSeriesProgress(d);
  if (seq !== _seriesDetailSeq || _currentSeries !== d) return;
  _applySeriesWatched(d.show_key, d.episodes || []);
  _bindSeriesActions(d);
  _cvSeriesStatus(d);
  const tgt = await _cvSeriesPlayState(d, seq);
  if (seq !== _seriesDetailSeq || _currentSeries !== d) return;
  // Le lecteur a pu enchaîner : l'épisode en cours de reprise est le dernier lu.
  const low = String(r.fp).toLowerCase();
  const played = (tgt && tgt.resuming && tgt.ep) ? tgt.ep
    : (d.episodes || []).find(e => String(e.file_path || "").toLowerCase() === low);
  showSeason(played ? played.season_number : r.season, { focusFp: played ? played.file_path : r.fp });
}

/* ── Fiche série : progression, « Lire », vu / favori (vu-06, vu-14, vu-16, FAV-01) ── */

// Progression de chaque épisode pour le compte : lue dans la fiche si le serveur la
// fournit (ep.position / ep.duration), sinon UN seul appel progress-batch pour toute
// la série (au lieu d'un GET par épisode à chaque changement d'onglet).
async function _loadSeriesProgress(d) {
  const eps = (d.episodes || []).filter(e => e.file_path);
  if (!eps.length) return;
  if (eps.some(e => typeof e.position === "number" && typeof e.duration === "number")) {
    eps.forEach(e => { if (typeof e.position === "number") _setProgress(e.file_path, e); });
    return;
  }
  const paths = eps.map(e => e.file_path);
  const res = {};
  for (let i = 0; i < paths.length; i += 500) {
    const r = await _withTimeout(API.post("/api/movies/progress-batch", { paths: paths.slice(i, i + 500) }), 4000);
    if (r && typeof r === "object") Object.assign(res, r);
  }
  eps.forEach(e => {
    const p = res[e.file_path];
    if (p) {
      e.position = p.position || 0; e.duration = p.duration || 0;
      if (p.resume_at != null) e.resume_at = p.resume_at;   // point de reprise du serveur (C4)
      if (typeof p.finished === "boolean") e.finished = p.finished;
      _setProgress(e.file_path, p);
    }
  });
}

/* Épisode à lancer par « Lire » (contrat C5) :
   1. reprise en cours (entrée /api/in-progress de la série, retrouvée par chemin puis
      par numéro S/E si le fichier a été renommé) ;
   2. `next_up` calculé par le serveur ;
   3. sinon : premier épisode NON VU situé APRÈS le dernier vu (jamais de retour sur un
      trou ancien) ; tout vu → « Revoir » depuis le début ; rien de vu → le premier
      épisode disponible (sans exiger un E01) ;
   saison 0 (hors-séries) exclue, sauf si la série n'a que ça. */
function _seriesPlayTarget(d, ip, nx = null) {
  const all = (d.episodes || []).filter(e => e.file_path)
    .sort((a, b) => (a.season_number - b.season_number) || (a.episode_number - b.episode_number));
  const regular = all.filter(e => (e.season_number || 0) >= 1);
  const playable = regular.length ? regular : all;
  const none = { ep: null, pos: 0, dur: 0, resuming: false, rewatch: false };
  if (!playable.length) return none;
  if (ip && ip.file_path) {
    const low = String(ip.file_path).toLowerCase();
    const e = all.find(x => String(x.file_path).toLowerCase() === low)
           || all.find(x => x.season_number === ip.season_number && x.episode_number === ip.episode_number);
    if (e) { const p0 = _resumeStart(ip);
             return { ep: e, pos: p0, dur: ip.duration || 0, resuming: p0 > 8, rewatch: false }; }
  }
  // next_up du serveur (C5) ; à défaut, la carte « épisode suivant » de /api/in-progress
  const nu = d.next_up || (nx && nx.file_path
    ? { file_path: nx.file_path, season: nx.season_number, episode: nx.episode_number, position: 0 } : null);
  if (nu && (nu.file_path || nu.season != null)) {
    const low = String(nu.file_path || "").toLowerCase();
    const e = all.find(x => low && String(x.file_path).toLowerCase() === low)
           || all.find(x => x.season_number === nu.season && x.episode_number === nu.episode);
    if (e) {
      const pos = _resumeStart(nu);          // resume_at du serveur, sinon la position
      return { ep: e, pos, dur: e.duration || 0, resuming: pos > 8, rewatch: false };
    }
  }
  const seen = e => e.watch_status === "watched";
  let last = -1;
  playable.forEach((e, i) => { if (seen(e)) last = i; });
  if (last < 0) return { ...none, ep: playable[0] };
  for (let i = last + 1; i < playable.length; i++) if (!seen(playable[i])) return { ...none, ep: playable[i] };
  const firstUnseen = playable.find(e => !seen(e));
  if (firstUnseen) return { ...none, ep: firstUnseen };
  return { ...none, ep: playable[0], rewatch: true };
}

// Marque une liste d'épisodes vus / non vus pour le compte. Route serveur par lot si
// elle existe (show_key + saison éventuelle), sinon repli épisode par épisode.
async function _setEpisodesWatched(d, eps, watched, season = null) {
  const ns = watched ? "watched" : "unwatched";
  const targets = eps.filter(e => e.file_path);
  if (!targets.length) return;
  let batched = false;
  if (d.show_key && targets.length > 1) {
    try {
      const r = await API.seriesWatchStatus(d.show_key, ns, season);
      // count = 0 : le serveur n'a trouvé AUCUN épisode pour cette série/saison
      // (show_key ou numéro de saison qui ne correspondent pas, épisodes « disparus »…).
      // Rien n'a été écrit → repli épisode par épisode, sinon l'écran afficherait « vu »
      // sans que le compte le soit.
      batched = !(r && r.ok && Number(r.count) === 0);
    }
    catch (e) { if (!_isMissingRoute(e)) throw e; }
  }
  if (!batched) {
    // 6 requêtes à la fois au plus : on ne sature pas waitress (partagé avec le streaming)
    for (let i = 0; i < targets.length; i += 6) {
      await Promise.all(targets.slice(i, i + 6).map(e => API.setWatchStatus(e.file_path, ns)));
    }
  }
  if (watched) {
    // vu → plus de reprise au milieu pour ces épisodes (seulement ceux entamés)
    const started = targets.filter(e => (e.position || 0) > 0 && !e.finished);
    for (let i = 0; i < started.length; i += 6) {
      await Promise.all(started.slice(i, i + 6).map(e => API.resetProgress(e.file_path).catch(() => null)));
    }
    started.forEach(e => { e.position = 0; App.progress.delete(String(e.file_path).toLowerCase()); });
  }
  targets.forEach(e => { e.watch_status = ns; });
  d.next_up = null;  // le prochain épisode est recalculé après un changement de statut
  _applySeriesWatched(d.show_key, d.episodes || []);
  if (window.refreshInProgress) window.refreshInProgress();
}

function _bindSeriesActions(d) {
  const favBtn = $("series-fav-btn");
  if (favBtn) {
    const s = (App.series || []).find(x => x.show_key === d.show_key);
    const fav = s ? !!s.favorite : !!(d.favorite || d.user_favorite);
    favBtn.classList.toggle("active", fav);
    favBtn.setAttribute("aria-pressed", fav ? "true" : "false");
    favBtn.onclick = async () => {
      const cur = favBtn.classList.contains("active");
      const ok = await _toggleSeriesFavorite(d.show_key, !cur, favBtn);
      favBtn.setAttribute("aria-pressed", favBtn.classList.contains("active") ? "true" : "false");
      return ok;
    };
  }
  const wBtn = $("series-watched-btn");
  if (wBtn) {
    const paint = () => {
      const eps = (d.episodes || []).filter(e => e.file_path);
      const all = eps.length > 0 && eps.every(e => e.watch_status === "watched");
      wBtn.classList.toggle("active", all);
      wBtn.setAttribute("aria-pressed", all ? "true" : "false");
      wBtn.title = all ? "Série vue — marquer comme non vue" : "Marquer toute la série comme vue";
      return all;
    };
    paint();
    wBtn.onclick = async () => {
      const all = paint();
      wBtn.disabled = true;
      try {
        await _setEpisodesWatched(d, d.episodes || [], !all);
        toast(!all ? "Série marquée comme vue" : "Série marquée non vue");
      } catch (_) { toast("Impossible de modifier l'état « vu »", "error"); }
      wBtn.disabled = false;
      paint();
      if (_currentSeries === d) _cvSeriesRefresh(d);
    };
  }
}

/* Après un marquage vu / non vu : liste, compteur, CTA et bascule « Vu » à jour. */
function _cvSeriesRefresh(d, focusFp = null) {
  if (_currentSeries !== d) return;
  _bindSeriesActions(d);
  _cvSeriesStatus(d);
  const first = _seriesPlayTarget(d, null);
  const immediate = first.ep?.file_path || null;
  d._cvNextFp = immediate;
  _cvRenderSeriesCta(d, first);
  _cvSeriesPlayState(d, _seriesDetailSeq).then(target => {
    if (!target || _currentSeries !== d || d._cvNextFp === immediate) return;
    const season = _cvCurrentSeason();
    if (season == null) return;
    const fp = document.activeElement?.closest("#episodes-list .cv-episode")?.dataset.fp;
    showSeason(season, { focusFp: fp });
  });
  const cur = _cvCurrentSeason();
  showSeason(cur != null ? cur : (first.ep ? first.ep.season_number : 1), focusFp ? { focusFp } : {});
}

/* Onglets de saisons : sélection unique BLANCHE (.cv-seg), « Saison 2 » + « 8/10 »,
   coche verte si vue, point cyan si entamée ; au-delà de 8 saisons (4 sur téléphone)
   une liste déroulante. Hors-série (0) en dernier. Roving tabindex + ←/→. */
function _cvRenderSeasonTabs(d, active) {
  const tabs = $("season-tabs");
  if (!tabs) return;
  const seasons = _cvSeasonList(d);
  const stat = sn => {
    const eps = (d.episodes || []).filter(e => (+e.season_number || 0) === sn && e.file_path);
    const seen = eps.filter(e => e.watch_status === "watched").length;
    const prog = eps.some(e => e.watch_status !== "watched" && _progressPctFor(e.file_path) > 0);
    return { total: eps.length, seen, all: eps.length > 0 && seen === eps.length, prog: prog || (seen > 0 && seen < eps.length) };
  };
  const label = sn => sn === 0 ? tr("Hors-série") : tr("Saison {n}", { n: sn });
  const limit = (window.matchMedia && matchMedia("(max-width: 599px)").matches) ? 4 : 8;
  if (seasons.length > limit) {
    tabs.setAttribute("role", "presentation");
    tabs.innerHTML = `<label class="cv-season-select"><span class="cv-sr-only">Saison</span>
      <select id="season-select">${seasons.map(sn => { const s = stat(sn);
        return `<option value="${sn}"${sn === active ? " selected" : ""}>${esc(label(sn))}${s.total ? ` · ${s.seen}/${s.total}${s.all ? " ✓" : ""}` : ""}</option>`; }).join("")}</select>
      <span class="cv-season-select__chev" aria-hidden="true">${_CV_IC.chevD}</span></label>`;
    $("season-select").onchange = e => showSeason(+e.target.value);
    return;
  }
  tabs.setAttribute("role", "tablist");
  tabs.innerHTML = seasons.map(sn => {
    const s = stat(sn), sel = sn === active;
    const mark = s.all ? `<span class="cv-season-tabs__done" aria-hidden="true">${_CV_IC.check}</span>`
      : (s.prog ? `<span class="cv-season-tabs__dot" aria-hidden="true"></span>` : "");
    return `<button type="button" role="tab" class="season-tab cv-seg__item" data-season="${sn}" aria-selected="${sel}" tabindex="${sel ? 0 : -1}"
        aria-controls="episodes-panel" aria-label="${esc(label(sn))}${s.total ? tr(", {seen} sur {total} vus", { seen: s.seen, total: s.total }) : ""}${s.all ? tr(", saison vue") : ""}">
      ${mark}<span>${esc(label(sn))}</span>${s.total ? `<span class="cv-season-tabs__count cv-tnum">${s.seen}/${s.total}</span>` : ""}</button>`;
  }).join("");
  tabs.querySelectorAll(".season-tab").forEach(b => {
    b.addEventListener("click", () => showSeason(+b.dataset.season, { focusTab: true }));
    b.addEventListener("keydown", e => {
      const all = [...tabs.querySelectorAll(".season-tab")];
      const i = all.indexOf(b);
      let n = null;
      if (e.key === "ArrowRight") n = all[i + 1]; else if (e.key === "ArrowLeft") n = all[i - 1];
      else if (e.key === "Home") n = all[0]; else if (e.key === "End") n = all[all.length - 1];
      if (n) { e.preventDefault(); showSeason(+n.dataset.season, { focusTab: true }); }
    });
  });
  // Onglet actif rendu visible HORIZONTALEMENT seulement : scrollIntoView faisait aussi
  // défiler la fiche verticalement (TV : ouverte 545 px plus bas, titre coupé en haut).
  const act = tabs.querySelector('[aria-selected="true"]');
  if (act) {
    const l = act.getBoundingClientRect().left - tabs.getBoundingClientRect().left + tabs.scrollLeft, r = l + act.offsetWidth;
    if (l < tabs.scrollLeft) tabs.scrollLeft = l;
    else if (r > tabs.scrollLeft + tabs.clientWidth) tabs.scrollLeft = r - tabs.clientWidth;
  }
}

/* Liste des épisodes d'une saison (§6.11) : lignes à hauteur fixe, états vu / en cours
   / à suivre / indisponible, menu ⋯ (Lire, Recommencer, Vu, Vus jusqu'ici), 4 rangées
   puis « Afficher les N suivants » (pas de défilement imbriqué — SER-01). */
function showSeason(seasonNum, opts = {}) {
  if (!_currentSeries) return;
  const d = _currentSeries;
  seasonNum = +seasonNum || 0;
  _cvRenderSeasonTabs(d, seasonNum);
  if (opts.focusTab) { const t = document.querySelector(`#season-tabs [data-season="${seasonNum}"]`); if (t) t.focus({ preventScroll: true }); }
  const eps = (d.episodes || [])
    .filter(e => (+e.season_number || 0) === seasonNum)
    .sort((a, b) => a.episode_number - b.episode_number);
  const list = $("episodes-list");
  const more = $("episodes-more");
  const boundary = _cvSeriesSpoilerBoundary(d);
  const spoilers = $("series-spoilers-btn");
  if (spoilers) {
    spoilers.hidden = !(d.episodes || []).some(ep => _cvEpisodeIsSpoiler(ep, boundary));
    spoilers.textContent = d._cvRevealSpoilers ? "Masquer les spoilers" : "Afficher les spoilers";
    spoilers.onclick = () => {
      d._cvRevealSpoilers = !d._cvRevealSpoilers;
      showSeason(seasonNum);
    };
  }
  // « Marquer la saison vue » (fantôme, à droite du titre) — vu-06
  const sb = $("season-watch-btn");
  const withFile = eps.filter(e => e.file_path);
  if (sb) {
    if (withFile.length) {
      const allSeen = withFile.every(e => e.watch_status === "watched");
      sb.innerHTML = `${allSeen ? _CV_IC.replay : _CV_IC.check}<span>${tr(allSeen ? "Marquer la saison non vue" : "Marquer la saison vue")}</span>`;
      sb.hidden = false;
      sb.onclick = async () => {
        sb.setAttribute("aria-busy", "true");
        try {
          await _setEpisodesWatched(d, withFile, !allSeen, seasonNum);
          toast(!allSeen ? "Saison marquée comme vue" : "Saison marquée non vue");
        } catch (_) { toast("Impossible de modifier l'état « vu »", "error"); }
        sb.removeAttribute("aria-busy");
        _cvSeriesRefresh(d);
      };
    } else sb.hidden = true;
  }
  // Hauteur réservée pendant le fondu enchaîné (pas de saut de page)
  if (list.offsetHeight) list.style.minHeight = list.offsetHeight + "px";
  const focusIdx = opts.focusFp ? eps.findIndex(e => String(e.file_path || "").toLowerCase() === String(opts.focusFp).toLowerCase()) : -1;
  // TV : les épisodes forment une RANGÉE horizontale (§6.11, D14) → tout est rendu d'un coup
  const isTv = document.documentElement.classList.contains("tv");
  const shown = Math.max(_seriesShown[seasonNum] || (isTv ? eps.length : 4), focusIdx + 1);
  _seriesShown[seasonNum] = shown;
  list.innerHTML = eps.slice(0, shown).map(ep => _cvEpisodeHtml(d, ep, boundary)).join("");
  list.classList.remove("is-swapping"); void list.offsetWidth; list.classList.add("is-swapping");
  requestAnimationFrame(() => { list.style.minHeight = ""; });
  list.querySelectorAll(".cv-episode").forEach(li => _cvBindEpisode(d, li, seasonNum));
  if (!eps.length) {
    list.innerHTML = `<li class="cv-episodes__empty">
        <span class="cv-episodes__empty-ic" aria-hidden="true">${_CV_IC.tv}</span>
        <span class="cv-episodes__empty-title">Aucun épisode sur le serveur pour cette saison</span>
        <button type="button" class="cv-btn cv-btn--accent cv-btn--sm" data-act="ask">${CvHouseholdRequests.label(d.tmdb_id, "tv", "Demander la saison", seasonNum, 0, true)}</button></li>`;
    const ask = list.querySelector('[data-act="ask"]');
    CvHouseholdRequests.paint(list);
    if (ask) ask.onclick = () => (+d.tmdb_id > 0 ? openRqDetail(d.tmdb_id, "tv") : toast("Série inconnue de TMDB", "error"));
  }
  const rest = eps.length - shown;
  if (more) {
    more.hidden = rest <= 0;
    if (rest > 0) {
      more.innerHTML = `${_CV_IC.chevD}<span>${trn(rest, "Afficher les {n} épisode suivant", "Afficher les {n} épisodes suivants")}</span>`;
      more.onclick = () => {
        const first = list.children.length;
        _seriesShown[seasonNum] = eps.length;
        showSeason(seasonNum);
        const li = $("episodes-list").children[first];
        const b = li && li.querySelector(".cv-episode__main");
        if (b) b.focus({ preventScroll: true });
      };
    }
  }
  // TV : la rangée s'ouvre POSITIONNÉE sur l'épisode à reprendre / à suivre (§6.11)
  if (isTv && focusIdx < 0 && d._cvNextFp) requestAnimationFrame(() => {
    const low = String(d._cvNextFp).toLowerCase();
    const li = [...list.children].find(x => String(x.dataset.fp || "").toLowerCase() === low);
    if (li) list.scrollLeft = Math.max(0, li.offsetLeft - list.offsetLeft - parseFloat(getComputedStyle(list).paddingLeft || "0"));
  });
  // Retour du lecteur : l'épisode lu est remis à l'écran et reprend le focus (§7.5)
  if (focusIdx >= 0) requestAnimationFrame(() => {
    const li = list.children[focusIdx];
    if (!li) return;
    // TV : le corps n'existe qu'avec les onglets ; on y descend (panneau Épisodes)
    const sm = $("series-modal");
    if (isTv && sm && !sm.classList.contains("is-tv-down")) { _cvTvDown(sm, "episodes", { noFocus: true }); sm.dataset.tvtab = "episodes"; }
    // TV : carte tenue à la gouttière, sans faire défiler la page ; ailleurs, centrée
    if (isTv) _cvTvShowEp(list, li, false);
    else li.scrollIntoView({ block: "center", behavior: _cvReducedMotion() ? "auto" : "smooth" });
    const b = li.querySelector(".cv-episode__main");
    if (b) { try { b.focus({ preventScroll: true }); } catch (_) {} }
    li.classList.add("is-flash");
    setTimeout(() => li.classList.remove("is-flash"), 1600);
  });
}

function _cvSeriesSpoilerBoundary(d) {
  const next = String(d._cvNextFp || "").toLowerCase();
  return next ? (d.episodes || []).find(ep => String(ep.file_path || "").toLowerCase() === next) : null;
}

function _cvEpisodeIsSpoiler(ep, boundary) {
  if (ep.watch_status === "watched" || (ep.watch_status == null && ep.watched === true)) return false;
  if (!boundary) return true;
  const season = +ep.season_number || 0;
  const nextSeason = +boundary.season_number || 0;
  if ((season === 0) !== (nextSeason === 0)) return true;
  return season > nextSeason || (season === nextSeason && +ep.episode_number > +boundary.episode_number);
}

function _cvEpisodeHtml(d, ep, boundary) {
  const n = +ep.episode_number || 0, sn = +ep.season_number || 0;
  const watched = ep.watch_status === "watched";
  const unavailable = !ep.file_path || +ep.missing === 1;
  const pct = (watched || unavailable) ? 0 : _progressPctFor(ep.file_path);
  const next = !watched && !pct && ep.file_path && d._cvNextFp && String(d._cvNextFp).toLowerCase() === String(ep.file_path).toLowerCase();
  const masked = !d._cvRevealSpoilers && _cvEpisodeIsSpoiler(ep, boundary);
  const title = masked ? tr("Détails masqués") : ep.title || tr("Épisode {n}", { n });
  const artwork = masked ? (d.backdrop_path || d.poster_path) : (ep.still_path || d.backdrop_path || d.poster_path);
  const thumb = artwork ? API.imageUrl(artwork, "w500") : "";
  const meta = [];
  if (+ep.runtime > 0) meta.push(`<span class="cv-tnum">${esc(_cvRuntime(ep.runtime))}</span>`);
  if (ep.air_date) meta.push(`<span>${esc(_cvDateShort(ep.air_date))}</span>`);
  if (pct > 0) {
    // « Reste » compté depuis le point de REPRISE (resume_at, C4), pas la position brute
    const p = _getProgress(ep.file_path);
    const dur = +(ep.duration || (p && p.duration)) || 0;
    const from = _resumeStart(ep.resume_at != null ? ep : (p || ep));
    const left = dur ? Math.max(0, dur - from) : 0;
    meta.push(`<span class="cv-episode__left cv-tnum">${left ? esc(tr("Reste {left}", { left: _cvDur(left) })) : tr("En cours")}</span>`);
  }
  if (unavailable) meta.push(`<span class="cv-episode__unavail">${_CV_IC.cloudOff}${tr("Fichier indisponible")}</span>`);
  const state = watched ? " is-watched" : pct > 0 ? " is-progress" : next ? " is-next" : "";
  const stateTxt = tr(watched ? ", vu" : pct > 0 ? ", en cours" : next ? ", à suivre" : "");
  // Épisode que propose le CTA (reprise ou suite) : TV = infos visibles tant que rien n'a le focus
  const cta = ep.file_path && d._cvNextFp && String(d._cvNextFp).toLowerCase() === String(ep.file_path).toLowerCase();
  return `<li class="cv-episode ep-card${state}${cta ? " is-cta" : ""}${unavailable ? " is-unavailable" : ""}" data-fp="${esc(ep.file_path || "")}" data-ep="${n}">
    <button type="button" class="cv-episode__main"${unavailable ? ' aria-disabled="true"' : ""}
      aria-label="${sn ? tr("Saison {s}, ", { s: sn }) : ""}${tr("épisode {n}", { n })}, ${esc(title)}${+ep.runtime > 0 ? ", " + esc(_cvRuntime(ep.runtime)) : ""}${stateTxt}${unavailable ? tr(", fichier indisponible") : ""}">
      <span class="cv-episode__thumb${masked ? " is-veiled" : ""}">
        <span class="cv-episode__ph" aria-hidden="true">${_CV_IC.tv}</span>
        ${thumb ? `<img src="${thumb}"${!ep.still_path ? ' class="is-fallback"' : ""} alt="" loading="lazy" decoding="async" onerror="this.remove()" />` : ""}
        <span class="cv-badge cv-badge--tech cv-episode__num" aria-hidden="true">${window.cvI18n?.isEn ? "E" : "É"}${n}</span>
        ${next ? `<span class="cv-badge cv-badge--new-ep cv-episode__next" aria-hidden="true">À suivre</span>` : ""}
        <span class="cv-episode__play" aria-hidden="true">${_CV_IC.play}</span>
        ${pct > 0 ? `<span class="cv-progress cv-progress--on-image cv-episode__bar" style="--p:${(pct / 100).toFixed(3)}" aria-hidden="true"><i></i></span>` : ""}
        ${watched ? `<span class="cv-watched cv-episode__watched" aria-hidden="true">${_CV_IC.check}</span>` : ""}
      </span>
      <span class="cv-episode__body">
        <span class="cv-episode__head"><span class="cv-episode__title" data-no-tr><span class="cv-episode__title-index">${n}. </span>${esc(title)}</span>
        <span class="cv-episode__meta">${meta.join('<span class="cv-detail__dot" aria-hidden="true">·</span>')}</span></span>
        ${!masked && ep.overview ? `<span class="cv-episode__synopsis">${esc(ep.overview)}</span>` : ""}
      </span>
    </button>
    ${ep.file_path ? `<button type="button" class="cv-episode__menu ep-menu-btn" aria-haspopup="menu" aria-label="${tr("Plus d'actions pour l'épisode {n}", { n })}" title="${tr("Plus d'actions")}">${_CV_IC.more}</button>` : ""}
  </li>`;
}

function _cvBindEpisode(d, li, seasonNum) {
  const fp = li.dataset.fp;
  const ep = (d.episodes || []).find(e => (e.file_path || "") === fp && String(e.episode_number) === li.dataset.ep && (+e.season_number || 0) === seasonNum)
          || (d.episodes || []).find(e => (+e.season_number || 0) === seasonNum && String(e.episode_number) === li.dataset.ep);
  if (!ep) return;
  const main = li.querySelector(".cv-episode__main");
  main.addEventListener("click", () => {
    if (!ep.file_path || +ep.missing === 1) { toast("Fichier indisponible · le disque qui contient cet épisode ne répond pas", "error"); return; }
    _cvPlayEpisode(d, ep, { resume: _progressPctFor(ep.file_path) > 0 });
  });
  const menu = li.querySelector(".cv-episode__menu");
  if (!menu) return;
  const openMenu = () => {
    const watched = ep.watch_status === "watched";
    const inProg = _progressPctFor(ep.file_path) > 0;
    const r = menu.getBoundingClientRect();
    _showAppCtx(r.left - 160, r.bottom + 4, [
      { ic: "▶", label: inProg ? "Reprendre" : "Lire", act: () => _cvPlayEpisode(d, ep, { resume: inProg }) },
      ...(window.CvVideoQueue && +ep.missing !== 1 ? [{ ic: "＋", label: "Ajouter à la file vidéo", act: () => CvVideoQueue.add({
        kind: "episode", path: ep.file_path, title: ep.title, showKey: d.show_key, series: d.name || d.show_name, season: ep.season_number, episode: ep.episode_number }) }] : []),
      ...(inProg ? [{ ic: "↺", label: "Recommencer", act: () => _cvPlayEpisode(d, ep, { fromStart: true }) }] : []),
      ...(window.CvDesktopOffline && +ep.missing !== 1 ? [{ ic: "↓", label: window.CvDesktopOffline.label,
        act: () => window.CvDesktopOffline.episode(d, ep) }] : []),
      { ic: watched ? "↺" : "✓", label: watched ? "Marquer comme non vu" : "Marquer comme vu", act: async () => {
          try { await _setEpisodesWatched(d, [ep], !watched); toast(watched ? "Marqué non vu" : "Marqué comme vu"); }
          catch (_) { toast("Impossible de modifier l'état « vu »", "error"); }
          _cvSeriesRefresh(d, ep.file_path);
        } },
      { ic: "✓", label: "Marquer vus jusqu'ici", act: async () => {
          // Tous les épisodes AVANT celui-ci dans l'ordre de la série (hors-séries à part)
          const upto = (d.episodes || []).filter(e => e.file_path && (
            sn0(e) === 0 ? (seasonNum === 0 && e.episode_number <= ep.episode_number)
              : (seasonNum !== 0 && (sn0(e) < seasonNum || (sn0(e) === seasonNum && e.episode_number <= ep.episode_number)))));
          try { await _setEpisodesWatched(d, upto, true); toast(trn(upto.length, "{n} épisode marqué comme vu", "{n} épisodes marqués comme vus")); }
          catch (_) { toast("Impossible de modifier l'état « vu »", "error"); }
          _cvSeriesRefresh(d, ep.file_path);
        } },
    ]);
    const first = document.querySelector("#app-ctx .ctx-item");
    if (first) first.focus({ preventScroll: true });
  };
  const sn0 = e => +e.season_number || 0;
  menu.addEventListener("click", ev => { ev.stopPropagation(); openMenu(); });
  // Maj+F10 / touche Menu sur la ligne ouvre le même menu (§7.4)
  main.addEventListener("keydown", ev => {
    if (ev.key === "ContextMenu" || (ev.shiftKey && ev.key === "F10")) { ev.preventDefault(); openMenu(); }
  });
}

let _seriesDetailNav = false;
function closeSeriesDetail() {
  if (_seriesDetailNav && window._navApplying) _cvUserDismiss = true;   // Retour = fermeture voulue
  if (_seriesDetailNav && !window._navApplying) { _seriesDetailNav = false; history.back(); return; }
  _seriesDetailNav = false;
  _seriesDetailSeq++;
  _seriesReturn = null;
  _detailTrailerSession++;   // invalide tout chargement de trailer en cours
  _cvCinemaReset("tv");
  _closeTrailerFs();
  _cvCloseSheet();
  const hIframe = $("series-header-iframe");
  if (hIframe) {
    hIframe.onload = null;
    if (hIframe._fallbackTimer) { clearTimeout(hIframe._fallbackTimer); delete hIframe._fallbackTimer; }
    if (hIframe._endTimer)      { clearTimeout(hIframe._endTimer);      delete hIframe._endTimer;      }
    _cvBlankIframe(hIframe).style.display = "";
  }
  if (_seriesVideoEl) { _seriesVideoEl.pause(); _seriesVideoEl.remove(); _seriesVideoEl = null; }
  $("series-header-video-wrap").classList.add("hidden");
  $("series-header-img").style.opacity = "1";
  $("series-mute-btn").classList.add("hidden");
  const overlay = $("series-overlay");
  overlay.classList.remove("visible");
  _cvLayerClose(overlay);
  _cvRouteClear();
  setTimeout(() => { if (!overlay.classList.contains("visible")) overlay.classList.add("hidden"); }, 250);
  setTimeout(resumeHero, 320);
}
$("series-close").addEventListener("click", () => _cvDismissDetail("tv"));
$("series-overlay").addEventListener("click", e => {
  if (e.target === $("series-overlay")) _cvDismissDetail("tv");
});

/* ══════════════════════════════ PLAY MOVIE ════════════════════ */
async function playMovie(m, explicitResume = false) {
  if (!m.file_path) { toast("Fichier introuvable", "error"); return; }
  const current = _beginOpening(m.title || m.title_guess, m.file_path);
  try {
    const prog = await _withTimeout(API.movieProgress(m.file_path), 900) || _getProgress(m.file_path);
    if (!current()) return;
    if (prog) _setProgress(m.file_path, prog);
    // Terminé (C4) → « Revoir » depuis le début, jamais à 2 min de la fin.
    App._explicitResume = explicitResume;
    Player.open(m.file_path, m.title || m.title_guess || "", _resumeStart(prog));
  } catch (_) {
    if (current()) Player.open(m.file_path, m.title || "");
  }
}

/* ══════════════════════════════ SEARCH (Netflix-style) ════════ */
/* Recherche v3 (lot W1, DESIGN_SYSTEM §6.13) : panneau OPAQUE sous la topbar (desktop)
   ou plein écran avec son propre champ (téléphone, tablette, TV). Tout le catalogue,
   insensible aux accents, par titre seulement (plus de bruit « synopsis », WC-18) ;
   chips Tout · Films · Séries · Acteurs · Musique · Clips · Radio · TV en direct ·
   Vidéos ; récentes + tendances quand le champ est vide ; meilleur résultat + grilles
   d'affiches avec VU / EN COURS ; titres de ta bibliothèque trouvés via un acteur (TMDB).
   Clavier : ↓ depuis le champ → 1er résultat, flèches entre les résultats, Entrée ouvre,
   Échap vide puis ferme (WC-03). Le retour du navigateur ferme la recherche.

   Recherche CONTEXTUELLE (contrat CS1) : UN seul champ, qui suit la page. Une section
   qui sait chercher dans ses propres contenus s'enregistre comme « fournisseur »,
   quel que soit l'ordre de chargement des scripts :
     (window.CV_SEARCH = window.CV_SEARCH || {})["<clé App.view>"] = {
       label: "Clips",                                  // puce du panneau + titre de section
       placeholder: "Rechercher un clip, un artiste…",  // texte du champ sur cette page
       query(q, opts) {},  // ORDINATEUR : filtre la page EN PLACE ; q = "" → état d'avant ; opts.now = Entrée
       value() {},         // requête appliquée à la page ("" si aucune)
       find(q, n) {},      // → Promise<[{id, title, sub, img, shape: "wide"|"square"|"round", badge?}]>
       open(id) {},        // action sur un résultat du panneau (lecture, ouverture…)
       empty: { label, run(q) },  // facultatif : bouton quand rien n'est trouvé
     };
   Ordinateur (≥ 1024, hors TV) : page fournisseur → la saisie filtre la page en place
   (pas de panneau) ; Films / Séries → panneau sur leur puce ; ailleurs → « Tout ».
   Téléphone, tablette, TV : le panneau s'ouvre sur la puce de la page. Une page qui
   change elle-même sa recherche (onglet…) appelle window.cvSearchSync(vue, q) : le
   texte du champ suit, sans relancer de recherche. */
const searchOverlay = $("search-overlay");
const soResults     = $("so-results");
const soStatus      = $("so-status");
const soInput       = $("so-input");
const soClearBtn    = $("so-clear-btn");
const soCloseBtn    = $("so-close-btn");
const soChips       = searchOverlay ? searchOverlay.querySelector(".cv-search-panel__chips") : null;
let _searchTimer    = null;
let _soOpenFlag = false, _soNav = false, _soReturnFocus = null;
const _soMissingMovies = new Map();
let _soScope = "all", _soQuery = "", _soSeq = 0, _soTmdbTimer = null, _soChipsHtml = "";
function _soRecentKey() {
  const id = Auth.user?.id;
  return id == null ? null : "cv_search_recent:user:" + id;
}
function _soIsOpen() { return _soOpenFlag; }
/* Champ actif : celui de la topbar (≥ 1024, hors TV) ou celui du panneau */
function _soField() {
  if (document.querySelector(".cv-navigation-island") && !document.documentElement.classList.contains("tv")) return soInput;
  const desk = window.matchMedia("(min-width: 1024px)").matches && !document.documentElement.classList.contains("tv");
  return desk ? searchInput : soInput;
}
function _soSyncClear() {
  if (searchClear) searchClear.classList.toggle("hidden", !searchInput.value);
  if (soClearBtn) soClearBtn.classList.toggle("hidden", !(soInput && soInput.value));
  searchClear?.closest(".cv-search")?.classList.toggle("has-value", !!searchInput.value);
  soClearBtn?.closest(".cv-search")?.classList.toggle("has-value", !!(soInput && soInput.value));
}
searchInput?.closest(".cv-search")?.addEventListener("focusin", () => $("topbar")?.classList.add("search-focused"));
searchInput?.closest(".cv-search")?.addEventListener("focusout", () => $("topbar")?.classList.remove("search-focused"));

/* ── Fournisseurs (contrat CS1) ───────────────────────────────────────────── */
window.CV_SEARCH = window.CV_SEARCH || {};
// Ordre des puces après Tout · Films · Séries · Acteurs (un fournisseur inconnu suit)
const _SO_PROV_ORDER = ["sagas", "music", "musicvideo", "radio", "livetv", "youtube"];
const _SO_PH_ALL = "Films, séries, musique, clips, radios…";
const _SO_FULL = 40;      // résultats d'un fournisseur sous SA puce…
const _SO_PEEK = 8;       // … et dans sa section de « Tout »
function _soProv(key) {
  const reg = window.CV_SEARCH || {};
  const p = key && Object.prototype.hasOwnProperty.call(reg, key) ? reg[key] : null;
  return p && typeof p.find === "function" ? p : null;
}
function _soProvKeys() {
  const keys = Object.keys(window.CV_SEARCH || {}).filter(k => _soProv(k));
  return [..._SO_PROV_ORDER.filter(k => keys.includes(k)), ...keys.filter(k => !_SO_PROV_ORDER.includes(k))];
}
function _soScopeOk(s) { return s === "all" || s === "movies" || s === "series" || s === "people" || !!_soProv(s); }
// Puce présélectionnée quand le panneau s'ouvre depuis cette page
function _soScopeFor(view) {
  if (view === "movies" || view === "series") return view;
  return _soProv(view) ? view : "all";
}
function _soPh(scope) {
  if (scope === "movies") return tr("Rechercher un film…");
  if (scope === "series") return tr("Rechercher une série…");
  if (scope === "people") return tr("Rechercher un acteur, une actrice…");
  const p = _soProv(scope);
  return tr((p && p.placeholder) || _SO_PH_ALL);
}
// Ordinateur, panneau fermé, page fournisseur : le champ du haut filtre la page EN PLACE
function _soInPlace() {
  if (_soOpenFlag || _soField() !== searchInput) return false;
  const p = _soProv(App.view);
  return !!(p && typeof p.query === "function");
}
function _soProvQuery(key, q, opts) {
  const p = _soProv(key);
  if (!p || typeof p.query !== "function") return;
  try { p.query(q, opts || {}); } catch (e) { console.warn("CV_SEARCH." + key + ".query", e); }
}
function _soProvValue(key) {
  const p = _soProv(key);
  try { return p && typeof p.value === "function" ? String(p.value() || "") : ""; } catch (_) { return ""; }
}
/* Placeholders : champ du haut = page (ou puce, panneau ouvert) ; champ du panneau = puce */
function _soSyncPh() {
  const cur = _soPh(_soOpenFlag ? _soScope : _soScopeFor(App.view));
  if (searchInput) {
    if (searchInput.placeholder !== cur) searchInput.placeholder = cur;
    const p = _soInPlace() ? _soProv(App.view) : null;
    searchInput.setAttribute("aria-label", p ? tr("Rechercher dans {where}", { where: p.label ? tr(p.label) : tr("la page") }) : tr("Rechercher"));
  }
  if (soInput && soInput.placeholder !== cur) soInput.placeholder = cur;
}
/* Changement de page (setView) : la page quittée perd sa recherche appliquée, le champ
   se vide et les placeholders suivent la nouvelle page. */
function _soOnViewChange(prev, key) {
  if (prev && prev !== key) {
    const typed = searchInput && !_soOpenFlag ? searchInput.value.trim() : "";
    if (_soProvValue(prev) || (typed && _soProv(prev))) _soProvQuery(prev, "", {});
    if (!_soOpenFlag) { if (searchInput) searchInput.value = ""; if (soInput) soInput.value = ""; }
    _soSyncClear();
  }
  _soSyncPh();
}
/* Une page change elle-même sa recherche (onglet, artiste ouvert pendant une recherche…) :
   le texte du champ du haut suit, SANS relancer de recherche. */
window.cvSearchSync = function (view, q) {
  if (!searchInput || _soOpenFlag || App.view !== view) return;
  q = String(q == null ? "" : q);
  if (searchInput.value !== q) searchInput.value = q;
  _soSyncClear();
};

function _openSearch(opts) {
  opts = opts || {};
  if (!searchOverlay) return;
  if (!_soOpenFlag) {
    _soOpenFlag = true;
    _soReturnFocus = document.activeElement;
    searchOverlay.classList.add("so-visible");
    searchOverlay.setAttribute("aria-hidden", "false");
    [searchInput, soInput].forEach(i => { if (i) i.setAttribute("aria-expanded", "true"); });
    document.body.classList.add("cv-search-open", "cv-modal-open");
    if (_cvTopbar) _cvTopbar.classList.remove("is-hidden");
    if (typeof pauseHero === "function") pauseHero();   // billboard et bande-annonce en pause
    // Puce de la page courante présélectionnée (CS1) ; le retour d'une fiche reprend la sienne
    _soScope = _soScopeOk(opts.scope) ? opts.scope : _soScopeFor(App.view);
    window.navPush(() => _closeSearch({ fromHistory: true }), { kind: "search" });
    _soNav = true;
    const f = _soField(), other = f === searchInput ? soInput : searchInput;
    if (f && other && !f.value && other.value) f.value = other.value;
    _soQuery = ((f && f.value) || "").trim();
    _soSyncClear();
    _soSyncPh();
    _soRender();
  }
  if (opts.focus) {
    const f = _soField();
    // Le champ du panneau vient de devenir visible : focaliser aussi sans
    // attendre une animation (fenêtre inactive, mouvement réduit, petit écran).
    try { f.focus({ preventScroll: true }); } catch (_) {}
    requestAnimationFrame(() => { if (_soOpenFlag) try { f.focus({ preventScroll: true }); } catch (_) {} });
    setTimeout(() => {
      if (_soOpenFlag && (document.activeElement === document.body || document.activeElement === _soReturnFocus)) {
        try { f.focus({ preventScroll: true }); } catch (_) {}
      }
    }, 200);
  }
}

/* Ferme le panneau ; `then` s'exécute quand l'historique est remis d'aplomb (ouvrir
   une fiche, changer de section…). */
function _closeSearch(opts) {
  opts = opts || {};
  if (!_soOpenFlag) {
    if (searchInput && !_soInPlace()) { searchInput.value = ""; }
    _soSyncClear();
    if (opts.then) opts.then();
    return;
  }
  _soOpenFlag = false;
  _soSeq++;
  clearTimeout(_searchTimer); clearTimeout(_soTmdbTimer);
  searchOverlay.classList.remove("so-visible");
  searchOverlay.setAttribute("aria-hidden", "true");
  [searchInput, soInput].forEach(i => { if (i) i.setAttribute("aria-expanded", "false"); });
  document.body.classList.remove("cv-search-open");
  if (!_cvMoreIsOpen()) document.body.classList.remove("cv-modal-open");
  const hadFocus = searchOverlay.contains(document.activeElement) || document.activeElement === searchInput;
  searchInput.value = ""; if (soInput) soInput.value = "";
  _soQuery = "";
  _soSyncClear();
  _soSyncPh();
  if (hadFocus) { try { document.activeElement.blur(); } catch (_) {} }
  if (soResults) soResults.innerHTML = "";
  window.CvSearchExplorer?.reset();
  if (soStatus)  soStatus.textContent = "";
  if (!opts.then && App.view === "home" && typeof resumeHero === "function") setTimeout(resumeHero, 60);
  // Focus rendu au déclencheur (loupe, rail) — jamais au champ, qui rouvrirait le panneau
  const rf = _soReturnFocus; _soReturnFocus = null;
  if (!opts.then && hadFocus && rf && rf !== searchInput && rf.isConnected && !searchOverlay.contains(rf)) {
    try { rf.focus({ preventScroll: true }); } catch (_) {}
  }
  const st = window._navStack, top = st[st.length - 1];
  if (_soNav && !opts.fromHistory && top && top._cvKind === "search") {
    _soNav = false;
    st.pop(); _renderHeaderBack();
    _cvUnwind(opts.then || null);
  } else {
    if (_soNav && !opts.fromHistory) { const i = st.findIndex(f => f && f._cvKind === "search"); if (i >= 0) st.splice(i, 1); _renderHeaderBack(); }
    _soNav = false;
    if (opts.then) opts.then();
  }
}

/* Score de pertinence : 0 = exact, 1 = début, 2 = contient */
/* ── Accent-insensitive normalize ───────────────────────────────── */
function _norm(s) {
  return (s || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
}

/* ── Multi-word match (all words must appear in target) ─────────── */
function _matchAll(target, normQ) {
  const t = _norm(target);
  if (t.includes(normQ)) return true;   // fast-path: whole query found
  const words = normQ.split(/\s+/).filter(Boolean);
  if (words.length <= 1) return false;
  return words.every(w => t.includes(w));
}

function _score(str, q) {
  const s = _norm(str);
  if (s === q)          return 0;
  if (s.startsWith(q))  return 1;
  if (s.includes(q))    return 2;
  // words all present?
  if (_matchAll(str, q)) return 3;
  return 4;
}

/* ── Rendu du panneau ─────────────────────────────────────────────────────── */
const _SO_IC = {
  check:  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg>',
  play:   '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M7 4.5v15l12.5-7.5z"/></svg>',
  info:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8h.01"/></svg>',
  clock:  '<svg class="cv-sr-chip__ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg>',
  x:      '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18"/></svg>',
  search: '<svg class="cv-sr-empty__icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="M20 20l-3.6-3.6"/></svg>',
  plus:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>',
  chev:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 6l6 6-6 6"/></svg>',
};

function _soRecent() {
  const key = _soRecentKey();
  if (!key) return [];
  try { const a = JSON.parse(localStorage.getItem(key) || "[]"); return Array.isArray(a) ? a.filter(x => typeof x === "string").slice(0, 8) : []; }
  catch (_) { return []; }
}
function _soSaveRecent(q) {
  q = String(q || "").trim();
  const key = _soRecentKey();
  if (!key || q.length < 2) return;
  try {
    const list = _soRecent().filter(x => _norm(x) !== _norm(q));
    list.unshift(q);
    localStorage.setItem(key, JSON.stringify(list.slice(0, 8)));
  } catch (_) {}
}
function _soRemoveRecent(q) {
  const key = _soRecentKey();
  if (!key) return;
  try { localStorage.setItem(key, JSON.stringify(_soRecent().filter(x => x !== q))); } catch (_) {}
}

/* Terme recherché en gras (insensible aux accents) */
function _soHl(text, q) {
  text = String(text || "");
  const nq = _norm(q || "").trim();
  if (!nq) return esc(text);
  let norm = "";
  const map = [];
  for (let i = 0; i < text.length; i++) {
    const n = _norm(text[i]);
    for (let k = 0; k < n.length; k++) { norm += n[k]; map.push(i); }
  }
  const at = norm.indexOf(nq);
  if (at < 0) return esc(text);
  const s = map[at], e = map[at + nq.length - 1] + 1;
  return esc(text.slice(0, s)) + `<strong class="cv-sr-hl">${esc(text.slice(s, e))}</strong>` + esc(text.slice(e));
}
// Initiales (cercles et logos sans image)
function _soInitials(name) {
  return String(name || "").split(/\s+/).filter(Boolean).slice(0, 2).map(w => w[0]).join("").toUpperCase();
}

/* Pertinence d'un titre : 0 exact, 1 début, 2 début de mot, 3 contient, 4 tous les mots.
   Titre secondaire (titre deviné du fichier) : +5. -1 = aucune correspondance. */
function _soScoreTitles(titles, q, words) {
  const wordStart = new RegExp("(^|[^a-z0-9])" + q.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
  let best = -1;
  titles.forEach((t, idx) => {
    if (!t) return;
    const n = _norm(t), base = idx === 0 ? 0 : 5;
    let s = -1;
    if (n === q) s = 0;
    else if (n.startsWith(q)) s = 1;
    else if (wordStart.test(n)) s = 2;
    else if (n.includes(q)) s = 3;
    else if (words.length > 1 && words.every(w => n.includes(w))) s = 4;
    if (s >= 0 && (best < 0 || base + s < best)) best = base + s;
  });
  return best;
}

function _soItemInfo(it, type) {
  const movie = type === "movie";
  const title = movie ? (it.title || it.title_guess || "") : (it.name || "");
  const year = movie ? (it.year ? String(it.year) : "") : String(it.first_air_date || "").slice(0, 4);
  const watched = movie ? it.watch_status === "watched" : it.watched === true;
  const pct = movie && !watched ? _progressPctFor(it.file_path) : 0;
  let left = "";
  if (pct > 0) {
    const p = _getProgress(it.file_path);
    const mins = p && +p.duration > 0 ? Math.max(1, Math.round((+p.duration - (+p.position || 0)) / 60)) : 0;
    left = mins ? tr("Reste {n} min", { n: mins }) : tr("En cours");
  }
  return { movie, title, year, watched, pct, left, key: movie ? it.file_path : it.show_key };
}

function _soCardHtml(it, type, q) {
  const f = _soItemInfo(it, type);
  const img = it.poster_path ? API.imageUrl(it.poster_path, "w342") : "";
  const kind = tr(it.missing ? "Fichier indisponible" : f.movie ? "Film" : "Série");
  const meta = [f.year, kind, !f.movie && it.number_of_seasons ? tr("{n} saisons", { n: it.number_of_seasons }) : '', f.movie && it.runtime ? fmtRuntime(it.runtime) : '', f.left].filter(Boolean).join(" · ");
  const label = [f.title, f.year, kind.toLowerCase(), f.watched ? tr("vu") : "", f.left ? tr("en cours, {left}", { left: f.left.toLowerCase() }) : ""].filter(Boolean).join(", ");
  return `<button type="button" class="cv-sr-card cv-sr-card--library" ${window.CvSearchExplorer?.register(type, it, f.key) || ""} data-sr data-type="${f.movie ? "movie" : "show"}" data-key="${esc(f.key)}" title="${esc(f.title)}" aria-label="${esc(label)}">
    <span class="cv-sr-card__art">${img ? `<img src="${img}" alt="" loading="lazy" decoding="async" />` : `<span class="cv-sr-card__fallback" data-no-tr>${esc(f.title)}</span>`}
      ${f.watched ? `<span class="cv-sr-watched" aria-hidden="true">${_SO_IC.check}</span>` : ""}
      ${f.pct > 0 ? `<span class="cv-sr-progress" style="--p:${(f.pct / 100).toFixed(3)}" aria-hidden="true"></span>` : ""}
    </span>
    <span class="cv-sr-card__title" data-no-tr>${_soHl(f.title, q)}</span>
    <span class="cv-sr-card__meta${f.left ? " is-progress" : ""}">${esc(meta)}</span>

  </button>`;
}

function _soBestHtml(it, type, q) {
  const f = _soItemInfo(it, type);
  const bd = it.backdrop_path ? API.imageUrl(it.backdrop_path, "w780") : (it.poster_path ? API.imageUrl(it.poster_path, "w500") : "");
  const bits = [];
  if (f.year) bits.push(`<span>${esc(f.year)}</span>`);
  if (f.movie && it.runtime) bits.push(`<span>${esc(fmtRuntime(it.runtime))}</span>`);
  if (!f.movie && it.number_of_seasons) bits.push(`<span>${trn(it.number_of_seasons, "{n} saison", "{n} saisons")}</span>`);
  if (+it.vote_average > 0) bits.push(`<span>★ ${(+it.vote_average).toLocaleString(cvI18n.loc("fr-FR"), { maximumFractionDigits: 1 })}</span>`);
  if (f.watched) bits.push(`<span class="is-watched">Vu</span>`);
  else if (f.left) bits.push(`<span class="is-progress">${esc(f.left)}</span>`);
  const playLbl = !f.movie ? "Regarder" : f.watched ? "Revoir" : f.pct > 0 ? "Reprendre" : "Lecture";
  const t = f.movie ? "movie" : "show", k = esc(f.key);
  return `<section class="cv-sr-best" aria-label="${tr("Meilleur résultat")}">
    <button type="button" class="cv-sr-best__art" data-sr data-type="${t}" data-key="${k}" aria-label="${esc(tr("Voir la fiche de {title}", { title: f.title }))}">
      ${bd ? `<img src="${bd}" alt="" decoding="async" />` : ""}
    </button>
    <div class="cv-sr-best__body">
      <div class="cv-sr-best__kicker">${tr("Meilleur résultat · {type}", { type: tr(f.movie ? "Film" : "Série") })}</div>
      <h3 class="cv-sr-best__title" data-no-tr>${_soHl(f.title, q)}</h3>
      <div class="cv-sr-best__meta">${bits.join("")}</div>
      ${it.overview ? `<p class="cv-sr-best__overview">${esc(it.overview)}</p>` : ""}
      <div class="cv-sr-best__actions">
        <button type="button" class="cv-sr-btn cv-sr-btn--play" data-sr data-act="play" data-type="${t}" data-key="${k}">${_SO_IC.play}${tr(playLbl)}</button>
        ${f.movie ? `<button type="button" class="cv-sr-btn" data-sr data-type="${t}" data-key="${k}">${_SO_IC.info}Plus d'infos</button>` : ""}
      </div>
    </div>
  </section>`;
}

// `more` : bouton posé à droite du titre (« Tout voir » des sections de fournisseur)
function _soSection(title, count, inner, more) {
  const h = `<h3 class="cv-sr-section__title">${esc(title)}${count ? `<span class="cv-sr-section__count">${count}</span>` : ""}</h3>`;
  return `<section class="cv-sr-section">
    ${more ? `<div class="cv-sr-section__head">${h}${more}</div>` : h}
    ${inner}
  </section>`;
}
function _soSkeleton(n) {
  let h = "";
  for (let i = 0; i < n; i++) h += `<div class="cv-sr-skel-row" aria-hidden="true"><span class="cv-skel cv-sr-skel-thumb"></span><span class="cv-sr-skel-lines"><span class="cv-skel"></span><span class="cv-skel"></span></span></div>`;
  return `<div role="status" aria-label="${tr("Recherche en cours")}">${h}</div>`;
}

/* Puces : Tout · Films · Séries · Acteurs, puis une par fournisseur (Musique, Clips,
   Radio, TV en direct, Vidéos). Visibles dès l'ouverture : la puce de la page est
   présélectionnée et on peut en changer avant de taper. */
function _soRenderChips(show) {
  if (!soChips) return;
  let html = "";
  if (show) {
    const chips = [["all", "Tout"], ["movies", "Films"], ["series", "Séries"], ["people", "Acteurs"],
      ..._soProvKeys().map(k => [k, _soProv(k).label || k])];
    html = chips.map(([k, l]) =>
      `<button type="button" class="cv-sr-chip" role="tab" data-scope="${esc(k)}" aria-selected="${_soScope === k}" data-sr>${esc(l)}</button>`).join("");
  }
  if (html === _soChipsHtml) return;           // inchangées : ni focus ni défilement perdus
  _soChipsHtml = html;
  soChips.innerHTML = html;
  // Puce active hors de la bande (téléphone : « TV en direct » est loin à droite) → ramenée
  const on = soChips.querySelector('[aria-selected="true"]');
  if (on && soChips.scrollWidth > soChips.clientWidth) {
    const cr = soChips.getBoundingClientRect(), r = on.getBoundingClientRect();
    if (r.left < cr.left || r.right > cr.right) soChips.scrollLeft += r.left - cr.left - (cr.width - r.width) / 2;
  }
}
function _soSetScope(scope, focusChip) {
  if (!_soScopeOk(scope)) return;
  _soScope = scope;
  _soSyncPh();
  _soRender();
  if (searchOverlay) searchOverlay.scrollTop = 0;
  if (focusChip && soChips) { const c = soChips.querySelector(`[data-scope="${scope}"]`); if (c) c.focus({ preventScroll: true }); }
}

/* Champ vide : recherches récentes + « Tendances dans ta biblio » (Tout, Films, Séries) */
function _soRenderEmpty() {
  _soMissingMovies.clear();
  // Invalider aussi les recherches encore en vol quand le champ est effacé.
  _soSeq++; clearTimeout(_soTmdbTimer);
  window.CvSearchExplorer?.begin(_soScope, "");
  _soRenderChips(true);
  if (soStatus) soStatus.textContent = "";
  let html = "";
  const rec = _soRecent();
  if (rec.length) {
    html += _soSection("Recherches récentes", 0, `<div class="cv-sr-recents">${rec.map(r =>
      `<span class="cv-sr-chip cv-sr-chip--recent" role="group"><button type="button" class="cv-sr-chip__q" data-sr data-type="recent" data-q="${esc(r)}" data-no-tr>${_SO_IC.clock}${esc(r)}</button><button type="button" class="cv-sr-chip__x" data-sr data-act="remove" data-q="${esc(r)}" aria-label="${esc(tr("Retirer « {q} » des recherches récentes", { q: r }))}">${_SO_IC.x}</button></span>`).join("")}</div>`);
  }
  const wantM = _soScope === "all" || _soScope === "movies", wantS = _soScope === "all" || _soScope === "series";
  const seen = new Set(), trend = [];
  const push = (it, type) => {
    if (!it || !it.poster_path) return;
    const k = type + ":" + (it.tmdb_id || it.file_path || it.show_key);
    if (seen.has(k)) return;
    seen.add(k); trend.push([it, type]);
  };
  if (wantM || wantS) {
    const hd = App.homeData || {};
    if (wantM) (hd.featured || []).forEach(m => push(_movieByFp(m.file_path) || m, "movie"));
    const shows = wantS ? hd.new_shows || [] : [], movs = wantM ? hd.new_movies || [] : [];
    for (let i = 0; i < 10; i++) { if (movs[i]) push(_movieByFp(movs[i].file_path) || movs[i], "movie"); if (shows[i]) push(shows[i], "show"); }
    if (trend.length < 12 && wantM) [...(App.movies || [])].filter(m => m.poster_path).sort((a, b) => (b.vote_average || 0) - (a.vote_average || 0)).slice(0, 24).forEach(m => push(m, "movie"));
    if (trend.length < 12 && wantS) [...(App.series || [])].filter(s => s.poster_path).sort((a, b) => (b.vote_average || 0) - (a.vote_average || 0)).slice(0, 24).forEach(s => push(s, "show"));
  }
  if (trend.length) html += _soSection("Tendances dans ta biblio", 0, `<div class="cv-sr-grid">${trend.slice(0, 18).map(([it, t]) => _soCardHtml(it, t, "")).join("")}</div>`);
  soResults.innerHTML = html || `<div class="cv-sr-empty">${_SO_IC.search}<p class="cv-sr-empty__text">${esc(_soHint())}</p></div>`;
}
function _soHint() {
  if (_soScope === "movies") return tr("Cherche un film par son titre.");
  if (_soScope === "series") return tr("Cherche une série par son titre.");
  if (_soScope === "people") return tr("Cherche un acteur, une actrice ou un réalisateur.");
  const p = _soProv(_soScope);
  if (p) return tr("Cherche dans {where} : les résultats s'affichent dès la deuxième lettre.", { where: p.label ? tr(p.label) : tr("cette section") });
  return tr("Cherche un film, une série, un acteur, un titre de musique, un clip ou une radio.");
}

function _soRender() { if (_soQuery) _runSearch(_soQuery); else _soRenderEmpty(); }

function _runSearch(q) {
  _soMissingMovies.clear();
  const raw = String(q || "").trim();
  _soQuery = raw;
  const ql = _norm(raw).replace(/\s+/g, " ");
  if (!ql) { _soRenderEmpty(); return; }
  window.CvSearchExplorer?.begin(_soScope, raw);
  _soRenderChips(true);
  const seq = ++_soSeq;
  clearTimeout(_soTmdbTimer);
  // Puce d'un fournisseur (Musique, Clips, Radio…) : ses résultats seuls, sans le catalogue
  if (_soProv(_soScope)) { _soRunProvider(_soScope, raw, ql, seq); return; }
  if (!(App.movies || []).length && !(App.series || []).length) {
    const ready = [App.moviesReady, App.seriesReady].filter(Boolean);
    if (ready.length) Promise.allSettled(ready).then(() => {
      if (seq === _soSeq && ((App.movies || []).length || (App.series || []).length)) _runSearch(raw);
    });
  }
  const words = ql.split(" ").filter(Boolean);
  const wantM = _soScope === "all" || _soScope === "movies";
  const wantS = _soScope === "all" || _soScope === "series";
  // Personnes (tableau « persons » de /api/tmdb/search) : puce « Acteurs » ou « Tout »
  const wantPeople = (_soScope === "all" || _soScope === "people") && ql.length >= 3;
  const wantTmdb = (wantM || wantS || wantPeople) && ql.length >= 3;
  // « Tout » : une section par fournisseur (Musique, Clips, Radio, TV en direct, Vidéos)
  const provs = _soScope === "all" && ql.length >= 2 ? _soProvKeys() : [];
  const rank = (a, b) => a.s - b.s || (b.it.vote_average || 0) - (a.it.vote_average || 0);

  const seenT = new Set();
  const movies = !wantM ? [] : (App.movies || [])
    .filter(m => m.poster_path || m.backdrop_path)                // fichiers non reconnus : ignorés
    .map(m => ({ it: m, t: "movie", s: _soScoreTitles([m.title, m.title_guess], ql, words) }))
    .filter(x => x.s >= 0).sort(rank)
    .filter(x => { const k = x.it.tmdb_id ? "t" + x.it.tmdb_id : "f" + x.it.file_path; if (seenT.has(k)) return false; seenT.add(k); return true; })
    .slice(0, 42);
  const shows = !wantS ? [] : (App.series || [])
    .filter(s => s.poster_path || s.backdrop_path)
    .map(s => ({ it: s, t: "show", s: _soScoreTitles([s.name], ql, words) }))
    .filter(x => x.s >= 0).sort(rank).slice(0, 24);

  const all = [...movies, ...shows].sort(rank);
  const best = all.length && all[0].s <= 2 ? all[0] : null;
  const total = movies.length + shows.length;
  let html = "";
  const explorer = window.CvSearchExplorer?.enabled();
  if (best && !explorer) html += _soBestHtml(best.it, best.t, raw);
  const mList = movies.filter(x => explorer || x !== best), sList = shows.filter(x => explorer || x !== best);
  if (mList.length) html += _soSection("Films", movies.length, `<div class="cv-sr-grid">${mList.map(x => _soCardHtml(x.it, "movie", raw)).join("")}</div>`);
  if (sList.length) html += _soSection("Séries", shows.length, `<div class="cv-sr-grid">${sList.map(x => _soCardHtml(x.it, "show", raw)).join("")}</div>`);
  if (wantM) html += '<div class="cv-sr-async" data-slot="missing"></div>';
  if (wantPeople) html += `<div class="cv-sr-async" data-slot="people"></div>`;
  provs.forEach(k => { html += `<div class="cv-sr-async" data-slot="prov-${esc(k)}"></div>`; });
  if (wantTmdb && (wantM || wantS)) html += `<div class="cv-sr-async" data-slot="tmdb"></div>`;
  if (!total && (provs.length || wantTmdb)) html += `<div data-slot="wait">${_soSkeleton(4)}</div>`;
  soStatus.textContent = total ? trn(total, "{n} résultat dans ta bibliothèque", "{n} résultats dans ta bibliothèque") : "";
  soResults.innerHTML = html;

  let pending = 0;
  const done = () => {
    if (seq !== _soSeq || --pending > 0) return;
    const wait = soResults.querySelector('[data-slot="wait"]');
    if (wait) wait.remove();
    if (!soResults.querySelector("[data-sr]")) soResults.innerHTML = _soNoResult(raw);
  };
  if (wantM) {
    pending++;
    API.get("/api/movies/missing?q=" + encodeURIComponent(raw)).then(items => {
      if (seq !== _soSeq || !Array.isArray(items)) return;
      items.forEach(m => _soMissingMovies.set(m.file_path, m));
      const slot = soResults.querySelector('[data-slot="missing"]');
      if (slot && items.length) slot.outerHTML = _soSection("Films disparus", items.length,
        '<div class="cv-sr-grid">' + items.map(it => _soCardHtml(it, "movie", raw)).join("") + '</div>');
    }).catch(() => {}).finally(done);
  }
  // Fournisseurs : 8 résultats chacun, « Tout voir » bascule sur leur puce
  provs.forEach(k => {
    pending++;
    const put = h => { const slot = soResults.querySelector(`[data-slot="prov-${k}"]`); if (slot) slot.outerHTML = h; };
    _soFind(k, raw, _SO_PEEK).then(items => {
      if (seq !== _soSeq) return;
      put(items.length ? _soProvSection(k, items, raw, _SO_PEEK) : "");
    }, () => { if (seq === _soSeq) put(""); }).finally(done);
  });
  if (wantTmdb && API.tmdbSearch) {
    pending++;
    // Acteurs, titres d'origine : TMDB recoupé avec la bibliothèque (déjà affichés exclus)
    _soTmdbTimer = setTimeout(() => {
      if (seq !== _soSeq) return;
      Promise.all([API.tmdbSearch(raw), CvHouseholdRequests.refresh()]).then(([r]) => {
        if (seq !== _soSeq) return;
        const shown = new Set([...movies.map(x => "movie:" + x.it.tmdb_id), ...shows.map(x => "tv:" + x.it.tmdb_id)]);
        const extra = [];
        ((r && r.results) || []).forEach(x => {
          if (!x.in_library || shown.has(x.media_type + ":" + x.tmdb_id)) return;
          if (x.media_type === "movie" && wantM) {
            const m = (App.movies || []).find(y => +y.tmdb_id === +x.tmdb_id && y.file_path);
            if (m) { extra.push([m, "movie"]); shown.add("movie:" + x.tmdb_id); }
          } else if (x.media_type === "tv" && wantS) {
            const s = (App.series || []).find(y => +y.tmdb_id === +x.tmdb_id);
            if (s) { extra.push([s, "show"]); shown.add("tv:" + x.tmdb_id); }
          }
        });
        // Acteurs / réalisateurs (absent sur un ancien serveur : la section disparaît)
        const pslot = soResults.querySelector('[data-slot="people"]');
        if (pslot) pslot.outerHTML = _soPeopleHtml((r && r.persons) || [], raw);
        const slot = soResults.querySelector('[data-slot="tmdb"]');
        if (slot) {
          const requested = (r.results || []).filter(it => !it.in_library && (it.media_type === "tv" ? wantS : wantM) && CvHouseholdRequests.status(it.tmdb_id, it.media_type));
          const matches = requested.slice(0, 12).map(it => `<button type="button" class="cv-sr-btn" data-sr data-type="request-info" data-tmdb="${Number(it.tmdb_id)}" data-kind="${it.media_type === "tv" ? "tv" : "movie"}">${esc(it.title)}${it.year ? " (" + esc(String(it.year)) + ")" : ""} · ${CvHouseholdRequests.label(it.tmdb_id, it.media_type, "Voir la fiche")}</button>`);
          slot.outerHTML = (extra.length ? _soSection("Aussi dans ta bibliothèque", extra.length,
            `<div class="cv-sr-grid">${extra.slice(0, 18).map(([it, t]) => _soCardHtml(it, t, "")).join("")}</div>`) : "") +
            (matches.length ? _soSection("Demandes du foyer", requested.length, matches.join("")) : "");
        }
      }).catch(() => {}).finally(done);
    }, 350);
  }
  if (!pending && !total) soResults.innerHTML = _soNoResult(raw);
}

/* ── Résultats des fournisseurs (contrat CS1) ─────────────────────────────── */
// find() d'un fournisseur, protégé : toujours une promesse de résultats valides
function _soFind(key, q, n) {
  const p = _soProv(key);
  if (!p) return Promise.resolve([]);
  let r;
  try { r = p.find(q, n); } catch (e) { return Promise.reject(e); }
  return Promise.resolve(r).then(list => (Array.isArray(list) ? list : [])
    .filter(it => it && it.id != null && String(it.title || "").trim()).slice(0, 120));
}
// Puce d'un fournisseur : jusqu'à _SO_FULL résultats, sans le catalogue des films
function _soRunProvider(key, raw, ql, seq) {
  const label = tr((_soProv(key) || {}).label || key);
  soStatus.textContent = "";
  if (ql.length < 2) {      // une lettre : trop large (et l'API musique en exige deux)
    soResults.innerHTML = `<div class="cv-sr-empty" role="status">${_SO_IC.search}<p class="cv-sr-empty__text">${esc(tr("Tape au moins deux lettres pour chercher dans {where}.", { where: label }))}</p></div>`;
    return;
  }
  soResults.innerHTML = _soSkeleton(6);
  _soFind(key, raw, _SO_FULL).then(items => {
    if (seq !== _soSeq) return;
    if (!items.length) { soResults.innerHTML = _soProvNoResult(key, raw); return; }
    const n = items.length;
    soStatus.textContent = n >= _SO_FULL ? tr("Les {n} premiers résultats dans {where}", { n, where: label }) : trn(n, "{n} résultat dans {where}", "{n} résultats dans {where}", { where: label });
    soResults.innerHTML = _soProvSection(key, items, raw, 0);
  }, () => {
    if (seq !== _soSeq) return;
    soResults.innerHTML = `<div class="cv-sr-error" role="alert">
      <span class="cv-sr-error__text">${esc(tr("Impossible de chercher dans {where} pour l'instant.", { where: label }))}</span>
      <button type="button" class="cv-sr-btn" data-sr data-type="pretry">Réessayer</button>
    </div>`;
  });
}
/* Une section : cercles (round), vignettes 16:9 en grille (wide), rangées à logo carré
   (square). Dans « Tout » (peek = _SO_PEEK), « Tout voir » bascule sur la puce du
   fournisseur quand il a pu en trouver davantage. */
function _soProvSection(key, items, q, peek) {
  const label = (_soProv(key) || {}).label || key;
  const by = { round: [], wide: [], square: [] };
  items.forEach(it => (by[it.shape] || by.square).push(it));
  let inner = "";
  if (by.round.length) inner += `<div class="cv-sr-people">${by.round.map(it => _soProvRoundHtml(key, it, q)).join("")}</div>`;
  if (by.wide.length) inner += `<div class="cv-sr-grid cv-sr-grid--wide">${by.wide.map(it => _soProvWideHtml(key, it, q)).join("")}</div>`;
  if (by.square.length) inner += `<div class="cv-sr-list cv-sr-list--cols">${by.square.map(it => _soProvRowHtml(key, it, q)).join("")}</div>`;
  const more = !peek || items.length < peek ? "" : `<button type="button" class="cv-sr-more" data-sr data-type="scope" data-scope="${esc(key)}" aria-label="${esc(tr("Tout voir : {what}", { what: tr(label) }))}">${tr("Tout voir")}${_SO_IC.chev}</button>`;
  return _soSection(label, 0, inner, more);
}
function _soProvAttrs(key, it) {
  return `${window.CvSearchExplorer?.register("prov", it, String(it.id), key) || ""} data-sr data-type="prov" data-prov="${esc(key)}" data-id="${esc(String(it.id))}" aria-label="${esc([it.title, it.sub, it.badge].filter(Boolean).join(", "))}"`;
}
function _soProvWideHtml(key, it, q) {
  return `<button type="button" class="cv-sr-card cv-sr-card--wide" ${_soProvAttrs(key, it)}>
    <span class="cv-sr-card__art">${it.img ? `<img src="${esc(it.img)}" alt="" loading="lazy" decoding="async" />` : `<span class="cv-sr-card__fallback" data-no-tr>${esc(it.title)}</span>`}
      ${it.badge ? `<span class="cv-sr-card__badge" aria-hidden="true">${esc(it.badge)}</span>` : ""}
    </span>
    <span class="cv-sr-card__title" data-no-tr>${_soHl(it.title, q)}</span>
    ${it.sub ? `<span class="cv-sr-card__meta">${esc(it.sub)}</span>` : ""}
  </button>`;
}
function _soProvRowHtml(key, it, q) {
  const musicTrack = key === 'music' && String(it.id).startsWith('t:');
  const cover = it.img
    ? `<img class="cv-sr-row__cover cv-sr-row__cover--logo" src="${esc(it.img)}" alt="" loading="lazy" decoding="async" />`
    : `<span class="cv-sr-row__cover cv-sr-row__cover--logo cv-sr-row__ph" aria-hidden="true">${esc(_soInitials(it.title))}</span>`;
  return `<button type="button" class="cv-sr-row" ${_soProvAttrs(key, it)}>
    ${musicTrack ? `<span class="cv-music-result-index" aria-hidden="true">${it.rank || _SO_IC.play}</span>` : ''}${cover}
    <span class="cv-sr-row__body"><span class="cv-sr-row__title" data-no-tr>${_soHl(it.title, q)}</span>${it.sub ? `<span class="cv-sr-row__sub">${esc(it.sub)}</span>` : ""}</span>
    ${it.badge ? `<span class="cv-sr-row__kind cv-tnum">${esc(it.badge)}</span>` : ""}
    ${musicTrack ? `<span class="cv-music-result-play" aria-hidden="true">${_SO_IC.play}</span>` : ''}
  </button>`;
}
function _soProvRoundHtml(key, it, q) {
  return `<div class="cv-card cv-card--person cv-sr-person">
    <button type="button" class="cv-card__link" ${_soProvAttrs(key, it)}>
      <span class="cv-card__art">${it.img ? `<img class="cv-card__img" src="${esc(it.img)}" alt="" loading="lazy" decoding="async" />` : `<span class="cv-card__fallback" aria-hidden="true"><span>${esc(_soInitials(it.title))}</span></span>`}</span>
      <span class="cv-card__title" data-no-tr>${_soHl(it.title, q)}</span>
      ${it.sub ? `<span class="cv-card__meta">${esc(it.sub)}</span>` : ""}
    </button></div>`;
}
// Rien sous la puce d'un fournisseur : son action (« Demander ce clip »…) et « Chercher partout »
function _soProvNoResult(key, q) {
  const p = _soProv(key) || {};
  const e = p.empty && typeof p.empty.run === "function" ? p.empty : null;
  return `<div class="cv-sr-empty" role="status">
    ${_SO_IC.search}
    <h3 class="cv-sr-empty__title">${esc(tr("Aucun résultat pour « {q} »", { q }))}</h3>
    <p class="cv-sr-empty__text">${esc(tr("Rien ne correspond dans {where}. Vérifie l'orthographe ou cherche partout.", { where: tr(p.label || key) }))}</p>
    <div class="cv-sr-empty__actions">
      ${e ? `<button type="button" class="cv-sr-btn cv-sr-btn--accent" data-sr data-type="pempty" data-prov="${esc(key)}" data-q="${esc(q)}">${_SO_IC.plus}${esc(tr(e.label || "Demander"))}</button>` : ""}
      <button type="button" class="cv-sr-btn" data-sr data-type="scope" data-scope="all">Chercher partout</button>
    </div>
  </div>`;
}

/* Cartes rondes « personne » (contrat : persons:[{id, name, profile_path, known_for}]).
   known_for accepté en texte ou en liste (titres ou objets TMDB). */
function _soKnownFor(k) {
  if (!k) return "";
  if (typeof k === "string") return k;
  if (Array.isArray(k)) return k.map(x => typeof x === "string" ? x : (x && (x.title || x.name)) || "").filter(Boolean).slice(0, 2).join(", ");
  return "";
}
function _soPeopleHtml(list, q) {
  const people = (Array.isArray(list) ? list : []).filter(p => p && p.name).slice(0, 12);
  if (!people.length) return "";
  const cards = people.map(p => {
    const img = p.profile_path ? API.imageUrl(p.profile_path, "w185") : "";
    const kf = _soKnownFor(p.known_for);
    const ini = _soInitials(p.name);
    return `<div class="cv-card cv-card--person cv-sr-person">
      <button type="button" class="cv-card__link" ${window.CvSearchExplorer?.register("person", p, String(p.id || p.name)) || ""} data-sr data-type="person" data-id="${esc(String(p.id || ""))}" data-q="${esc(p.name)}" data-profile="${esc(p.profile_path || "")}" aria-label="${esc(p.name + (kf ? tr(", connu pour {titles}", { titles: kf }) : ""))}">
        <span class="cv-card__art">${img ? `<img class="cv-card__img" src="${img}" alt="" loading="lazy" decoding="async" />` : `<span class="cv-card__fallback" aria-hidden="true"><span>${esc(ini)}</span></span>`}</span>
        <span class="cv-card__title" data-no-tr>${_soHl(p.name, q)}</span>
        ${kf ? `<span class="cv-card__meta" data-no-tr>${esc(kf)}</span>` : ""}
      </button></div>`;
  });
  return _soSection("Acteurs", people.length, `<div class="cv-sr-people">${cards.join("")}</div>`);
}

function _soNoResult(q) {
  return `<div class="cv-sr-empty" role="status">
    ${_SO_IC.search}
    <h3 class="cv-sr-empty__title">${esc(tr("Aucun résultat pour « {q} »", { q }))}</h3>
    <p class="cv-sr-empty__text">${tr("Essaie le titre original ou le nom d'un acteur. Pas dans la bibliothèque ? Demande-le.")}</p>
    <button type="button" class="cv-sr-btn cv-sr-btn--accent" data-sr data-type="request" data-q="${esc(q)}">${_SO_IC.search}${esc(tr("Chercher « {q} » dans les demandes", { q }))}</button>
  </div>`;
}

/* Erreur (§6.13) : bandeau danger-soft + [Réessayer] — le catalogue n'a pas pu être chargé */
function _soError() {
  return `<div class="cv-sr-error" role="alert">
    <span class="cv-sr-error__text">Impossible de charger ta bibliothèque pour la recherche.</span>
    <button type="button" class="cv-sr-btn" data-sr data-type="retry">Réessayer</button>
  </div>`;
}

/* ── Actions sur les résultats (délégation) ── */
function _soOpenItem(type, key, act) {
  _soSaveRecent(_soQuery);
  // Fiche ouverte depuis la recherche : sa fermeture rouvrira la recherche (lot fiches)
  if (act !== "play" || type === "show") _cvNoteSearchOrigin(_soQuery, _soScope, key);
  if (type === "movie") {
    const m = _movieByFp(key) || _soMissingMovies.get(key) || (App.movies || []).find(x => x.file_path === key);
    _closeSearch({ then: () => { if (act === "play" && m) playMovie(m); else openMovieDetail(key); } });
  } else if (type === "show") {
    _closeSearch({ then: () => openSeriesDetail(key) });
  }
}
// Résultat d'un fournisseur : le panneau se ferme, puis open(id) (lecture, ouverture…)
function _soOpenProv(key, id) {
  const p = _soProv(key);
  if (!p || typeof p.open !== "function") return;
  _soSaveRecent(_soQuery);
  _closeSearch({ then: () => { try { p.open(id); } catch (e) { console.warn("CV_SEARCH." + key + ".open", e); } } });
}
function _soActivateResult(b, action) {
    const type = b.dataset.type, act = action || b.dataset.act;
    if (act === "remove") { _soRemoveRecent(b.dataset.q); _soRenderEmpty(); const f = _soField(); if (f) f.focus(); return; }
    if (type === "recent") { const f = _soField(); f.value = b.dataset.q; f.dispatchEvent(new Event("input")); f.focus(); return; }
    if (type === "movie" || type === "show") { _soOpenItem(type, b.dataset.key, act); return; }
    if (type === "prov") { _soOpenProv(b.dataset.prov, b.dataset.id); return; }
    if (type === "scope") { _soSetScope(b.dataset.scope, true); return; }
    if (type === "person") {
      const name = b.dataset.q, pid = +b.dataset.id || null, prof = b.dataset.profile || "";
      _soSaveRecent(_soQuery);
      _closeSearch({ then: () => { if (typeof openActorPage === "function") openActorPage(name, pid, "", prof); } });
      return;
    }
    if (type === "retry") {
      soResults.innerHTML = _soSkeleton(6);
      const reload = [];
      if (!(App.movies || []).length && typeof loadMovies === "function") reload.push(loadMovies());
      if (!(App.series || []).length && typeof loadSeries === "function") reload.push(loadSeries());
      Promise.all(reload).then(_soRender, _soRender);
      return;
    }
    if (type === "pretry") { _soRender(); return; }
    if (type === "request-info") {
      _closeSearch({ then: () => openRqDetail(b.dataset.tmdb, b.dataset.kind) });
      return;
    }
    if (type === "request") {
      const q = b.dataset.q;
      _closeSearch({ then: () => {
        setView("requests");
        setTimeout(() => { const inp = $("rq-search-input"); if (inp) { inp.value = q; inp.dispatchEvent(new Event("input")); inp.focus(); } }, 350);
      } });
      return;
    }
    if (type === "pempty") {
      const p = _soProv(b.dataset.prov), q = b.dataset.q;
      if (!p || !p.empty || typeof p.empty.run !== "function") return;
      _soSaveRecent(q);
      _closeSearch({ then: () => { try { p.empty.run(q); } catch (err) { console.warn("CV_SEARCH empty", err); } } });
    }
}
if (soResults) {
  // Fondu des affiches à l'arrivée ; repli propre si l'image manque
  soResults.addEventListener("load", e => { if (e.target.tagName === "IMG") e.target.classList.add("is-loaded"); }, true);
  soResults.addEventListener("error", e => {
    const img = e.target;
    if (img.tagName !== "IMG") return;
    const text = (box, sel) => box ? ((box.querySelector(sel) || {}).textContent || "") : "";
    if (img.closest(".cv-sr-card__art")) {
      img.outerHTML = `<span class="cv-sr-card__fallback" data-no-tr>${esc(text(img.closest(".cv-sr-card"), ".cv-sr-card__title"))}</span>`;
    } else if (img.classList.contains("cv-sr-row__cover")) {          // logo, pochette : initiales
      img.outerHTML = `<span class="cv-sr-row__cover cv-sr-row__cover--logo cv-sr-row__ph" aria-hidden="true">${esc(_soInitials(text(img.closest(".cv-sr-row"), ".cv-sr-row__title")))}</span>`;
    } else if (img.closest(".cv-sr-person .cv-card__art")) {          // portrait : initiales
      img.outerHTML = `<span class="cv-card__fallback" aria-hidden="true"><span>${esc(_soInitials(text(img.closest(".cv-card__link"), ".cv-card__title")))}</span></span>`;
    }
  }, true);
  soResults.addEventListener("click", e => {
    const b = e.target.closest("[data-sr]");
    if (!b) return;
    if (window.CvSearchExplorer?.choose(b, true)) return;
    _soActivateResult(b);
  });
}
if (soChips) soChips.addEventListener("click", e => {
  const c = e.target.closest("[data-scope]");
  if (!c) return;
  _soSetScope(c.dataset.scope, true);
});
/* Un clic dans le vide du panneau ne doit pas voler le focus du champ (sinon il se ferme) */
if (searchOverlay) searchOverlay.addEventListener("mousedown", e => {
  if (!e.target.closest("button, a, input, [tabindex]")) e.preventDefault();
});

/* ── Clavier dans le panneau : flèches géométriques entre résultats (grille 2D) ── */
function _soItems() { return [...searchOverlay.querySelectorAll("[data-sr]")].filter(el => el.offsetParent !== null && !el.disabled); }
if (searchOverlay) searchOverlay.addEventListener("keydown", e => {
  const t = e.target;
  if (e.key === "Escape") {
    if (t && t.matches && t.matches("[data-sr]")) { e.preventDefault(); e.stopPropagation(); const f = _soField(); if (f) f.focus(); }
    return;
  }
  if (!/^Arrow(Up|Down|Left|Right)$/.test(e.key)) return;
  if (!t || !t.matches || !t.matches("[data-sr]")) return;
  const dir = { ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right" }[e.key];
  const next = window.cvNav ? cvNav.pick(t, dir, _soItems()) : null;
  e.preventDefault();
  if (next) { next.focus({ preventScroll: true }); try { next.scrollIntoView({ block: "nearest" }); } catch (_) {} }
  else if (dir === "up") { const f = _soField(); if (f) f.focus(); }
});

/* —— Champs : topbar (≥ 1024) et panneau (téléphone, tablette, TV) —— */
function _soOnInput(inp) {
  const v = inp.value;
  // Ordinateur, page « fournisseur » : la page se filtre EN PLACE (pas de panneau)
  if (inp === searchInput && _soInPlace()) { _soSyncClear(); _soProvQuery(App.view, v.trim()); return; }
  const other = inp === searchInput ? soInput : searchInput;
  if (other && other.value !== v) other.value = v;
  _soSyncClear();
  if (!_soOpenFlag) _openSearch();
  _soSeq++; clearTimeout(_soTmdbTimer);
  window.CvSearchExplorer?.reset();
  clearTimeout(_searchTimer);
  _searchTimer = setTimeout(() => {
    if (!_soOpenFlag || inp.value !== v) return;
    _soQuery = v.trim();
    if (!_soQuery) { _soRenderEmpty(); return; }
    if (App.series.length === 0 && !App.seriesReady) {
      const stillCurrent = () => _soOpenFlag && inp.value === v;
      API.series().then(s => { App.series = s || []; if (stillCurrent()) _runSearch(v); }).catch(() => { if (stillCurrent()) _runSearch(v); });
    } else _runSearch(v);
  }, 150);
}
function _soOnKey(e, inp) {
  const inPlace = inp === searchInput && _soInPlace();
  if (e.key === "ArrowDown") {
    if (inPlace) return;
    // ↓ depuis le champ → 1er RÉSULTAT (§6.13) ; les chips se rejoignent par ↑
    const items = _soOpenFlag ? _soItems() : [];
    const first = items.find(el => !el.classList.contains("cv-sr-chip")) || items[0];
    if (first) { e.preventDefault(); first.focus(); try { first.scrollIntoView({ block: "nearest" }); } catch (_) {} }
    return;
  }
  if (e.key === "Enter") {
    e.preventDefault();
    _soSaveRecent(inp.value);
    // En place : Entrée applique la recherche tout de suite (sans attendre la frappe)
    if (inPlace) { _soProvQuery(App.view, inp.value.trim(), { now: true }); return; }
    const first = soResults.querySelector(".cv-sr-best__art, .cv-sr-card, .cv-sr-person .cv-card__link, .cv-sr-row");
    if (first && _soQuery) first.click();
    return;
  }
  if (e.key === "Escape") {
    e.preventDefault(); e.stopPropagation();
    if (inp.value) { inp.value = ""; _soOnInput(inp); }
    else if (_soOpenFlag) _closeSearch();
    else inp.blur();
  }
}

/* Toute la pilule est cliquable : la loupe et les marges internes ne sont pas
   l'input, un clic dessus ne focalisait rien (barre "morte" 3 fois sur 4). */
const searchWrap = searchInput.closest(".cv-search");
if (searchWrap) {
  searchWrap.addEventListener("mousedown", e => {
    if (e.target === searchInput || searchClear.contains(e.target)) return;
    e.preventDefault();               // pas de sélection parasite, on garde le focus
    searchInput.focus();
  });
}
searchInput.addEventListener("focus", () => { if (!_soInPlace()) _openSearch(); });
// Secours tactile / TV : le focus ne se déclenche pas toujours
searchInput.addEventListener("click", () => {
  if (_soInPlace()) return;
  // Champ masqué (téléphone, tablette, TV) : on passe la main au champ du panneau
  if (!_soOpenFlag) _openSearch({ focus: _soField() !== searchInput });
});
searchInput.addEventListener("input", () => _soOnInput(searchInput));
searchInput.addEventListener("keydown", e => _soOnKey(e, searchInput));
searchInput.addEventListener("blur", () => {
  setTimeout(() => {
    if (!_soOpenFlag || _soField() !== searchInput) return;
    if (document.activeElement !== searchInput && !searchOverlay.contains(document.activeElement)) _closeSearch();
  }, 200);
});
if (soInput) {
  soInput.addEventListener("input", () => _soOnInput(soInput));
  soInput.addEventListener("keydown", e => _soOnKey(e, soInput));
}
if (soClearBtn) soClearBtn.addEventListener("click", () => {
  soInput.value = ""; searchInput.value = "";
  _soOnInput(soInput);
  soInput.focus();
});
searchClear.addEventListener("click", () => {
  searchInput.value = "";
  _soOnInput(searchInput);
  searchInput.focus();
});
if (soCloseBtn) soCloseBtn.addEventListener("click", () => _closeSearch());

/* « / » ouvre la recherche (en place sur une page fournisseur), Échap la ferme (hors champs de saisie) */
document.addEventListener("keydown", e => {
  if (e.key === "Escape" && _soOpenFlag && !e.defaultPrevented) {
    _closeSearch();
    return;
  }
  if (e.defaultPrevented || e.isComposing || e.altKey) return;
  const ae = document.activeElement;
  const editing = ae && (/^(INPUT|TEXTAREA|SELECT)$/.test(ae.tagName) || ae.isContentEditable);
  const searchShortcut = (e.ctrlKey || e.metaKey) && !e.shiftKey && e.key.toLowerCase() === "k";
  if (searchShortcut) {
    if (window.CvWorkspaceNavigation) return;
    if (!Auth.user || (editing && ae !== searchInput && ae !== soInput) ||
        (!_soOpenFlag && (_cvLayers.length || _cvHigherLayerOpen() || window.Music?._fsOpen?.())) ||
        document.querySelector('[role="dialog"][open], dialog[open]')) return;
    e.preventDefault();
    if (_soOpenFlag && _soScope !== "all") _soSetScope("all", false);
    _openSearch({ scope: "all", focus: true });
    return;
  }
  if (e.key === "/" && !_soOpenFlag && !e.ctrlKey && !e.metaKey && !e.altKey &&
      !(ae && (/^(INPUT|TEXTAREA|SELECT)$/.test(ae.tagName) || ae.isContentEditable))) {
    const po = $("player-overlay");
    if (po && !po.classList.contains("hidden") && !po.classList.contains("minimized")) return;
    e.preventDefault();
    if (_soField() === searchInput) { searchInput.focus(); try { searchInput.select(); } catch (_) {} }
    else _openSearch({ focus: true });
  }
});

/* Le champ du haut disparaît (fenêtre rétrécie sous 1024) : une page filtrée en place
   est remise à zéro, le panneau prend le relais ; il revient avec la requête de la page. */
(function () {
  const mq = window.matchMedia("(min-width: 1024px)");
  const onChange = () => {
    if (_soOpenFlag) return;
    if (_soProv(App.view)) {
      if (!mq.matches) { if (_soProvValue(App.view)) _soProvQuery(App.view, ""); searchInput.value = ""; }
      else searchInput.value = _soProvValue(App.view);
      if (soInput) soInput.value = "";
    }
    _soSyncClear();
    _soSyncPh();
  };
  if (mq.addEventListener) mq.addEventListener("change", onChange);
  else if (mq.addListener) mq.addListener(onChange);
})();
_soSyncPh();

/* ══════════════════════════════ SERIES SIDEBAR GENRES ══════════ */
function buildSeriesGenresSidebar() {
  if (!genresList || genresList.closest("[hidden]")) return;
  if (genresLabel) genresLabel.textContent = "Genres";
  const genreSet = new Set();
  App.series.forEach(s => (s.genres || []).forEach(g => genreSet.add(g.name || g)));
  genresList.innerHTML = [...genreSet].sort().slice(0, 18)
    .map(g => `<div class="nav-sub-item" data-series-genre="${esc(g)}">${esc(g)}</div>`)
    .join("");
  genresList.querySelectorAll(".nav-sub-item[data-series-genre]").forEach(el => {
    el.addEventListener("click", () => {
      const toggled = App.filter.genre === el.dataset.seriesGenre;
      App.filter.genre   = toggled ? null : el.dataset.seriesGenre;
      App.filter.showAll = false;
      genresList.querySelectorAll(".nav-sub-item").forEach(x => x.classList.remove("active"));
      if (App.filter.genre) {
        el.classList.add("active");
        // sync the top chips bar
        document.querySelectorAll("#series-filter-bar .genre-chip").forEach(c => {
          c.classList.toggle("active", c.dataset.genre === App.filter.genre);
        });
      } else {
        document.querySelectorAll("#series-filter-bar .genre-chip").forEach(c => {
          c.classList.toggle("active", !c.dataset.genre);
        });
      }
      renderSeries();
    });
  });
  // Reflect current active filter
  if (App.filter.genre) {
    const active = genresList.querySelector(`[data-series-genre="${CSS.escape(App.filter.genre)}"]`);
    if (active) active.classList.add("active");
  }
}

/* ══════════════════════════════ SIDEBAR FILTERS ════════════════ */
function buildSidebarFilters() {
  if (!sourcesList || !genresList || genresList.closest("[hidden]")) return;
  const sources = [...new Set(App.movies.map(m => m.source_name).filter(Boolean))].sort();
  sourcesList.innerHTML = sources
    .map(s => `<div class="nav-sub-item" data-filter-source="${esc(s)}">${esc(s)}</div>`)
    .join("");
  const genreSet = new Set();
  App.movies.forEach(m => (m.genres || []).forEach(g => genreSet.add(g.name || g)));
  genresList.innerHTML = [...genreSet].sort().slice(0, 18)
    .map(g => `<div class="nav-sub-item" data-filter-genre="${esc(g)}">${esc(g)}</div>`)
    .join("");

  document.querySelectorAll(".nav-sub-item[data-filter-source]").forEach(el => {
    el.addEventListener("click", () => {
      App.filter.source = App.filter.source === el.dataset.filterSource ? null : el.dataset.filterSource;
      App.filter.genre  = null;
      App.filter.showAll = false;
      document.querySelectorAll(".nav-sub-item").forEach(x => x.classList.remove("active"));
      if (App.filter.source) el.classList.add("active");
      // sync top chips → reset to "Tous"
      document.querySelectorAll("#movies-filter-bar .genre-chip").forEach(c => c.classList.toggle("active", !c.dataset.genre));
      if (App.view !== "movies") setView("movies");
      else renderMovies();
    });
  });

  document.querySelectorAll(".nav-sub-item[data-filter-genre]").forEach(el => {
    el.addEventListener("click", () => {
      const toggled = App.filter.genre === el.dataset.filterGenre;
      App.filter.genre  = toggled ? null : el.dataset.filterGenre;
      App.filter.source = null;
      App.filter.showAll = false;
      document.querySelectorAll(".nav-sub-item").forEach(x => x.classList.remove("active"));
      if (App.filter.genre) el.classList.add("active");
      // sync top filter bar chips
      document.querySelectorAll("#movies-filter-bar .genre-chip").forEach(c => {
        c.classList.toggle("active", c.dataset.genre === (App.filter.genre || ""));
      });
      if (App.view !== "movies") setView("movies");
      else renderMovies();
    });
  });
}

/* ══════════════════════════════ SCAN (SSE) ════════════════════ */
let _scanSource = null;

function _setScanLabel(t) { const el = $("scan-btn-label"); if (el) el.textContent = t; }
function _endScan(label) {
  if (_scanSource) { _scanSource.close(); _scanSource = null; }
  scanBtn.classList.remove("scanning");
  if (label) _setScanLabel(label);
  setTimeout(() => { scanBtn.disabled = false; _setScanLabel("Scanner"); }, label ? 2500 : 0);
}
function startScan() {
  // Admin seulement (WC-05) : le serveur refuse le scan à un compte famille (403).
  if (!_isAdminUser()) { toast("Le scan est réservé à l'administrateur", "error"); return; }
  // En vue musique/clips, le bouton scanne la bibliothèque MUSIQUE (pas le NAS films/séries)
  if (App.view === "music" || App.view === "musicvideo") { startMusicScan(); return; }
  if (_scanSource) { _scanSource.close(); _scanSource = null; }
  const url = App.view === "series" ? API.scanSeriesUrl() : API.scanMoviesUrl();
  // \u00c9tat affich\u00e9 DANS le bouton (plus de barre en dessous)
  scanBtn.disabled = true;
  scanBtn.classList.add("scanning");
  _setScanLabel("Scan\u2026");
  const discoveries = new Set();
  _scanSource = new EventSource(url);
  _scanSource.addEventListener("message", e => {
    const data = JSON.parse(e.data);
    if (data.type === "movie" && data.data?.first_seen) discoveries.add(_cvMovieIdentity(data.data));
    if (data.type === "status") {
      _setScanLabel("Scan\u2026");
    } else if (data.type === "done") {
      // Catalogue RECHARG\u00c9 (d\u00e9doublonn\u00e9, vraies dates d'ajout) : voir _cvRefreshCatalog.
      _endScan(`\u2713 ${data.count}`);
      _cvRefreshCatalog(discoveries).then(diff => {
        if (App.view === "movies") { renderMovies(); buildSidebarFilters(); }
        if (App.view === "series") renderSeries();
        if (App.view === "home")   { App.homeData = null; loadHome(); }
        else if (diff.changed) App._homeStale = true;
        toast(tr("Scan terminé — {what}", { what: _cvNewTitlesText(diff) }), "success");
      });
    } else if (data.type === "error") {
      _endScan("Scanner");
      toast(tr("Erreur scan : {msg}", { msg: data.msg }), "error");
    }
  });
  _scanSource.onerror = () => { _endScan("Scanner"); };
}

// Scan de la bibliothèque MUSIQUE (D:\Musique ou clips) — progression suivie via /status
function startMusicScan() {
  scanBtn.disabled = true; scanBtn.classList.add("scanning"); _setScanLabel("Scan…");
  API.musicRescan().then(() => _pollMusicScan()).catch(() => _endScan("Scanner"));
}
function _pollMusicScan() {
  API.musicStatus().then(s => {
    if (s && s.scanning) {
      const pct = s.total ? Math.round((s.scanned || 0) * 100 / s.total) : 0;
      _setScanLabel(pct ? (window.cvI18n?.isEn ? `${pct}%` : `${pct} %`) : "Scan…");
      setTimeout(_pollMusicScan, 1500);
    } else {
      _endScan("✓");
      _refreshMusicCount();
      if (window.Music && Music.loaded) { Music.loaded = false; Music.init(); }
      toast("Scan musique terminé", "success");
    }
  }).catch(() => _endScan("Scanner"));
}
scanBtn.addEventListener("click", startScan);
scanClose.addEventListener("click", () => {
  if (_scanSource) { _scanSource.close(); _scanSource = null; }
  scanBar.classList.add("hidden");
  scanBtn.disabled = false;
});

/* ════════════════════════ MENU CONTEXTUEL (clic droit façon Plex) ═════════════
   Films & séries : Lire, Ma liste, Vu/non-vu, Détails, Scanner. */
/* Menu v3 (.cv-menu, §6.14) : icônes SVG monochromes (plus d'emoji), clavier complet
   (↑/↓, Début/Fin, Échap rend le focus au déclencheur), un seul menu ouvert. */
let _appCtxReturn = null;
const _CTX_ICONS = {
  "↓": '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3v12m-5-5 5 5 5-5M4 17v4h16v-4"/></svg>',
  "▶": _SVG_PLAY_I(), "✓": '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12.5l4.5 4.5L19 7"/></svg>',
  "ℹ": '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="9.5"/><path d="M12 11v6M12 7.5v.01"/></svg>',
  "✕": '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M6 6l12 12M18 6L6 18"/></svg>',
  "↺": '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5"/></svg>',
  "♥": '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M12 5v14M5 12h14"/></svg>',
  "💔": '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M5 12h14"/></svg>',
  "🔄": '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12a9 9 0 0 1-15.5 6.2L3 16M3 12a9 9 0 0 1 15.5-6.2L21 8"/><path d="M21 3v5h-5M3 21v-5h5"/></svg>',
};
function _SVG_PLAY_I() { return '<svg viewBox="0 0 24 24" fill="currentColor"><path d="M7 4.5v15a1 1 0 0 0 1.5.86l12.5-7.5a1 1 0 0 0 0-1.72L8.5 3.64A1 1 0 0 0 7 4.5z"/></svg>'; }
function _closeAppCtx(restore) {
  const m = $("app-ctx");
  if (m) m.remove();
  document.removeEventListener("keydown", _appCtxKeys, true);
  if (restore === true && _appCtxReturn && document.contains(_appCtxReturn)) { try { _appCtxReturn.focus({ preventScroll: true }); } catch (_) {} }
  _appCtxReturn = null;
}
function _appCtxKeys(e) {
  const m = $("app-ctx");
  if (!m) return;
  const btns = [...m.querySelectorAll(".cv-menu__item")];
  const i = btns.indexOf(document.activeElement);
  let t = null;
  if (e.key === "Escape" || e.key === "Tab") { e.preventDefault(); e.stopPropagation(); _closeAppCtx(true); return; }
  if (e.key === "ArrowDown") t = btns[(i + 1) % btns.length];
  else if (e.key === "ArrowUp") t = btns[(i - 1 + btns.length) % btns.length];
  else if (e.key === "Home") t = btns[0];
  else if (e.key === "End") t = btns[btns.length - 1];
  else if (e.key === "ArrowLeft" || e.key === "ArrowRight") { e.preventDefault(); e.stopPropagation(); return; }
  if (t) { e.preventDefault(); e.stopPropagation(); t.focus(); }
}
function _showAppCtx(x, y, items, trigger) {
  _closeAppCtx();
  _appCtxReturn = trigger || document.activeElement;
  const m = document.createElement("div");
  m.id = "app-ctx"; m.className = "ctx-menu cv-menu";
  m.setAttribute("role", "menu");
  m.innerHTML = items.map((it, i) => it.sep
    ? '<div class="ctx-sep cv-menu__sep" role="separator"></div>'
    : `<button type="button" role="menuitem" class="ctx-item cv-menu__item${it.danger ? " cv-menu__item--danger" : ""}" data-i="${i}">` +
      `<span class="ctx-ic cv-menu__icon" aria-hidden="true">${it.svg || _CTX_ICONS[it.ic] || ""}</span>${esc(it.label)}</button>`).join("");
  document.body.appendChild(m);
  const w = m.offsetWidth, h = m.offsetHeight;
  m.style.left = Math.max(8, Math.min(x, window.innerWidth - w - 8)) + "px";
  m.style.top  = Math.max(8, Math.min(y, window.innerHeight - h - 8)) + "px";
  m.querySelectorAll(".cv-menu__item").forEach(b => b.addEventListener("click", ev => {
    ev.stopPropagation(); _closeAppCtx(true); const it = items[+b.dataset.i]; if (it && it.act) it.act();
  }));
  document.addEventListener("keydown", _appCtxKeys, true);
  const first = m.querySelector(".cv-menu__item");
  if (first) first.focus({ preventScroll: true });
}
document.addEventListener("click", _closeAppCtx);
document.addEventListener("scroll", _closeAppCtx, true);

function _movieCtxItems(m) {
  const watched = m.watch_status === "watched";
  return [
    { ic: "▶", label: "Lire", act: () => playMovie(m) },
    ...(window.CvVideoQueue && m.file_path && +m.missing !== 1 ? [{ ic: "＋", label: "Ajouter à la file vidéo", act: () => CvVideoQueue.add({ kind: "movie", path: m.file_path, title: m.title || m.title_guess }) }] : []),
    ...(window.CvDesktopOffline && m.file_path && +m.missing !== 1 ? [{ ic: "↓", label: window.CvDesktopOffline.label,
      act: () => window.CvDesktopOffline.movie(m) }] : []),
    { ic: m.favorite ? "💔" : "♥", label: m.favorite ? "Retirer de Ma liste" : "Ajouter à Ma liste", act: async () => {
        const nv = !m.favorite;
        // Plus de bascule « optimiste » silencieuse : un refus (401, réseau…) laisse
        // l'état tel quel et le dit (la session expirée ramène à la connexion).
        try { await API.toggleFavorite(m.file_path, nv); }
        catch (_) { toast("Impossible de modifier Ma liste", "error"); return; }
        m.favorite = nv;
        const i = App.movies.findIndex(x => x.file_path === m.file_path); if (i >= 0) App.movies[i].favorite = nv;
        if (App.view === "movies") renderMovies(); else if (App.view === "favorites") renderFavorites();
        toast(nv ? "Ajouté à Ma liste" : "Retiré de Ma liste");
      } },
    { ic: watched ? "↺" : "✓", label: watched ? "Marquer comme non-vu" : "Marquer comme vu", act: async () => {
        try { await _setMovieWatched(m.file_path, !watched); }
        catch (_) { toast("Impossible de modifier l'état « vu »", "error"); return; }
        m.watch_status = watched ? "unwatched" : "watched";
        toast(watched ? "Marqué non-vu" : "Marqué comme vu");
      } },
    { ic: "ℹ", label: "Détails", act: () => openMovieDetail(m.file_path) },
    // Scan manuel : admin seulement (WC-05).
    ...(_isAdminUser() ? [{ sep: true },
      { ic: "🔄", label: "Scanner la bibliothèque", act: () => { if (App.view !== "movies") setView("movies"); startScan(); } }] : []),
  ];
}
/* Menu contextuel sur une carte « Reprendre la lecture » (film OU épisode) :
   Reprendre · Marquer comme vu (→ retiré de la reprise) · Retirer de « Reprendre ». */
function _resumeCtxItems(fp, card) {
  return [
    { ic: "▶", label: "Reprendre", act: () => card.click() },
    { ic: "✓", label: "Marquer comme vu", act: async () => {
        // Film : état local + cartes à jour ; épisode : le serveur avancera la carte à
        // l'épisode suivant (comportement voulu).
        try { await _setMovieWatched(fp, true); }
        catch (_) { toast("Impossible de modifier l'état « vu »", "error"); return; }
        toast("Marqué comme vu");
      } },
    { ic: "ℹ", label: "Voir la fiche", act: () => {
        const sk = card && card.dataset.showKey;
        if (sk) openSeriesDetail(sk); else openMovieDetail(fp);
      } },
    { ic: "✕", label: "Retirer de « Reprendre »", act: () => _hideFromResume(fp, (card && card.dataset.showKey) || "", card) },
  ];
}
function _seriesCtxItems(s) {
  return [
    { ic: "▶", label: "Ouvrir / Lire", act: () => openSeriesDetail(s.show_key) },
    { ic: s.favorite ? "💔" : "♥", label: s.favorite ? "Retirer de Ma liste" : "Ajouter à Ma liste",
      act: async () => { await _toggleSeriesFavorite(s.show_key, !s.favorite, null);
                         if (App.view === "series") renderSeries(); } },
    // Toute la série vue / non vue (vu-06) : la liste des épisodes vient de la fiche.
    { ic: s.watched ? "↺" : "✓", label: s.watched ? "Marquer toute la série non vue" : "Marquer toute la série vue",
      act: async () => {
        try {
          const d = await API.seriesDetail(s.show_key);
          d.show_key = d.show_key || s.show_key;
          await _setEpisodesWatched(d, d.episodes || [], !s.watched);
          s.watched = (d.episodes || []).filter(e => e.file_path).every(e => e.watch_status === "watched");
          toast(s.watched ? "Série marquée comme vue" : "Série marquée non vue");
        } catch (_) { toast("Impossible de modifier l'état « vu »", "error"); }
      } },
    { ic: "ℹ", label: "Détails", act: () => openSeriesDetail(s.show_key) },
    ...(_isAdminUser() ? [{ sep: true },
      { ic: "🔄", label: "Scanner la bibliothèque", act: () => { if (App.view !== "series") setView("series"); startScan(); } }] : []),
  ];
}
document.addEventListener("contextmenu", e => {
  // Cartes de la GRILLE (.card) ET des rangées (.cv-card / .row-card : Reprendre, genres…).
  const card = e.target.closest(".card, .row-card, .cv-card");
  if (!card) return;
  const fp = card.dataset.fp, sk = card.dataset.showKey;
  if (!fp && !sk) return;
  // Maj+F10 / touche Menu (clavier) : pas de coordonnées → menu calé sous la carte.
  let x = e.clientX, y = e.clientY;
  if (!x && !y) { const r = card.getBoundingClientRect(); x = r.left + 8; y = r.top + Math.min(r.height, r.width * 1.5) * .6; }
  // Carte « Reprendre » → Marquer vu / Retirer (marche aussi pour les épisodes).
  if (card.dataset.type === "inprogress" && fp) {
    e.preventDefault(); _showAppCtx(x, y, _resumeCtxItems(fp, card)); return;
  }
  const m = fp ? _movieByFp(fp) : null;
  if (m) { e.preventDefault(); _showAppCtx(x, y, _movieCtxItems(m)); return; }
  // Épisode (« Nouveaux épisodes ») : pas un film → menu de SA série, précédé de
  // « Lire l'épisode » (avant : aucun menu, Maj+F10 ne faisait rien — relecture W2).
  const s = sk ? (App.series || []).find(x => x.show_key === sk) : null;
  if (!s) return;
  e.preventDefault();
  let items = _seriesCtxItems(s);
  if (fp && card.dataset.type === "episode") {
    const link = card.querySelector(".cv-card__link");
    // « Ouvrir / Lire » (= la fiche) ferait doublon avec « Détails »
    items = [{ ic: "▶", label: "Lire l'épisode", act: () => (link || card).click() }, ...items.slice(1)];
  }
  _showAppCtx(x, y, items, card.querySelector(".cv-card__link"));
});

/* ════════════════ SÉLECTEUR DE SECTION (menu déroulant liquid glass) ═══════════
   Remplace la rangée d'onglets : musique (Accueil/Albums/…), films & séries (genres). */
const hdrDdBtn = $("hdr-dd-btn"), hdrDdLabel = $("hdr-dd-label"), hdrDdMenu = $("hdr-dd-menu");
let _hdrDdItems = [], _hdrDdOnSelect = null;
function _setHeaderDD(items, onSelect) {
  _hdrDdItems = items || []; _hdrDdOnSelect = onSelect || null;
  if (!hdrDdBtn) return;
  if (!_hdrDdItems.length) { hdrDdBtn.classList.add("hidden"); _closeHdrDd(); return; }
  const cur = _hdrDdItems.find(i => i.active) || _hdrDdItems[0];
  if (hdrDdLabel) hdrDdLabel.textContent = cur.label;
  hdrDdBtn.classList.remove("hidden");
}
function _closeHdrDd() { if (hdrDdMenu) hdrDdMenu.classList.add("hidden"); if (hdrDdBtn) { hdrDdBtn.classList.remove("open"); hdrDdBtn.setAttribute("aria-expanded", "false"); } }
function _openHdrDd() {
  if (!hdrDdMenu || !hdrDdBtn) return;
  // hors du #topbar (qui a un backdrop-filter → casserait le position:fixed)
  if (hdrDdMenu.parentElement !== document.body) document.body.appendChild(hdrDdMenu);
  hdrDdMenu.innerHTML = _hdrDdItems.map((it, i) => it.sep ? '<div class="hdr-dd-sep"></div>'
    : `<button class="hdr-dd-item${it.active ? " active" : ""}" data-i="${i}">${it.ic ? `<span class="dd-ic">${it.ic}</span>` : ""}${esc(it.label)}</button>`).join("");
  hdrDdMenu.classList.remove("hidden");
  const r = hdrDdBtn.getBoundingClientRect();
  hdrDdMenu.style.left = Math.max(8, r.left) + "px";
  hdrDdMenu.style.top  = (r.bottom + 8) + "px";
  hdrDdMenu.style.minWidth = Math.max(200, r.width) + "px";
  hdrDdBtn.classList.add("open");
  hdrDdBtn.setAttribute("aria-expanded", "true");
  hdrDdMenu.querySelectorAll(".hdr-dd-item").forEach(b => b.addEventListener("click", ev => {
    ev.stopPropagation(); _closeHdrDd();
    const it = _hdrDdItems[+b.dataset.i]; if (!it) return;
    _hdrDdItems.forEach(x => x.active = false); it.active = true;
    if (hdrDdLabel) hdrDdLabel.textContent = it.label;
    if (_hdrDdOnSelect) _hdrDdOnSelect(it.key, it.label);
  }));
}
if (hdrDdBtn) hdrDdBtn.addEventListener("click", e => { e.stopPropagation(); (hdrDdMenu && !hdrDdMenu.classList.contains("hidden")) ? _closeHdrDd() : _openHdrDd(); });
document.addEventListener("click", _closeHdrDd);
window.addEventListener("scroll", _closeHdrDd, true);
// Synchronise le label quand la sous-vue musique change ailleurs (boutons retour…)
window._hdrDdSyncMusic = function (tab) {
  if (App.view !== "music" || !_hdrDdItems.length) return;
  const it = _hdrDdItems.find(x => x.key === tab);
  if (it) { _hdrDdItems.forEach(x => x.active = false); it.active = true; if (hdrDdLabel) hdrDdLabel.textContent = it.label; }
};
function _genresOf(list) { const s = new Set(); (list || []).forEach(x => (x.genres || []).forEach(g => s.add(g.name || g))); return [...s].sort(); }
function _configHeaderDD(key) {
  if (key === "music") {
    // Musique : plus de menu « Accueil ▾ » dans la topbar (WSEC-13, §6.20) — la barre
    // de chips collante de la page (Accueil · Albums · Artistes · Titres ·
    // Playlists, music.js) est la seule sous-navigation, visible sans ouvrir de menu.
    _setHeaderDD(null);
  } else if (key === "movies" || key === "series") {
    // Films / Séries : plus de menu « Tous les films ▾ » concurrent dans la topbar
    // (CAT-06). Genres, Parcourir et filtres vivent dans la barre de chips du
    // catalogue (catalog.js, lot W3), seule source de vérité.
    _setHeaderDD(null);
  } else {
    _setHeaderDD(null);
  }
}

/* ════════════════ NAVIGATION / HISTORIQUE (bouton retour header + back navigateur) ═══
   Chaque "entrée" dans une sous-page (détail film/série, artiste, album, recherche,
   feuille Plus) empile une fonction de restauration. Le bouton retour ET le bouton
   retour du navigateur dépilent → on revient en arrière dans l'app au lieu de quitter
   le site. Contrat (W1, DESIGN_SYSTEM §7.6) :
   - window.navPush(restore, {hash, kind}) : `hash` = URL de la nouvelle entrée
     (ex. "#/film/603" pour une fiche), `kind` = "section" | "layer" (défaut).
     Le focus courant est mémorisé (data-focus-id) et rendu au retour.
   - window.navBack() : recule d'une entrée (= touche Retour).
   - L'état d'historique porte { cv: profondeur } : un « popstate » dépile jusqu'à la
     profondeur atteinte ; sans pile (lien collé, bouton Avancer), on route par l'URL. */
window._navStack = [];
window._navApplying = false;
const _hdrBackBtn = $("hdr-back-btn");
let _cvSkipPop = 0, _cvAfterPop = null, _cvAfterPopTimer = 0, _cvPendingHash = null;
function _renderHeaderBack() {
  // Le bouton suit la même pile que le bouton Retour du navigateur.
  const sub = window._navStack.some(f => f && (f._cvKind !== "section" || _pcHistory()) && f._cvKind !== "search" && f._cvKind !== "sheet");
  if (_hdrBackBtn) _hdrBackBtn.classList.toggle("hidden", !sub);
}
window.navPush = function (restore, opts) {
  if (window._navApplying || typeof restore !== "function") return;
  opts = opts || {};
  restore._cvKind = opts.kind || restore._cvKind || "layer";
  const ae = document.activeElement;
  restore._cvFocusId = ae && ae.dataset ? (ae.dataset.focusId || "") : "";
  restore._cvFocusEl = ae && ae !== document.body ? ae : null;
  const url = opts.hash || _cvPendingHash || undefined; _cvPendingHash = null;
  sectionForward.clear();
  window._navStack.push(restore);
  try { history.pushState({ cv: window._navStack.length }, "", url); } catch (_) {}
  _renderHeaderBack();
};
window.navBack = function () { if (window._navStack.length) history.back(); };
function _navApply() {
  const restore = window._navStack.pop();
  _renderHeaderBack();
  if (!restore) return;
  if (restore.sectionState) sectionForward.set(window._navStack.length + 1, {restore, dest:_sectionState(App.view)});
  window._navApplying = true;
  try { restore(); } finally { window._navApplying = false; }
  if (restore.sectionState) return;
  // Focus rendu à l'élément d'origine (carte, bouton), jamais au <body> (§7.1)
  requestAnimationFrame(() => {
    let el = null;
    if (restore._cvFocusId) { try { el = document.querySelector(`[data-focus-id="${CSS.escape(restore._cvFocusId)}"]`); } catch (_) {} }
    if (!el && restore._cvFocusEl && restore._cvFocusEl.isConnected) el = restore._cvFocusEl;
    if (el && el.offsetParent !== null && typeof el.focus === "function") { try { el.focus({ preventScroll: false }); } catch (_) {} }
  });
}
/* Recule d'une entrée qu'on a déjà dépilée soi-même (fermeture par l'interface), puis
   exécute `fn` quand le navigateur a vraiment reculé : un pushState lancé AVANT la fin
   du history.back() serait défait par lui (history.back est asynchrone). */
function _cvUnwind(fn) {
  _cvSkipPop++;
  _cvAfterPop = fn || null;
  clearTimeout(_cvAfterPopTimer);
  _cvAfterPopTimer = setTimeout(() => {           // filet : popstate jamais reçu
    if (_cvSkipPop > 0) { _cvSkipPop = 0; const f = _cvAfterPop; _cvAfterPop = null; if (f) f(); }
  }, 400);
  try { history.back(); } catch (_) { _cvSkipPop = 0; const f = _cvAfterPop; _cvAfterPop = null; if (f) f(); }
}
window.addEventListener("popstate", e => {
  if (_cvSkipPop > 0) {
    _cvSkipPop--;
    clearTimeout(_cvAfterPopTimer);
    const f = _cvAfterPop; _cvAfterPop = null;
    if (f) f();
    return;
  }
  const depth = (e.state && typeof e.state.cv === "number") ? e.state.cv : 0;
  if (window._navStack.length > depth) {
    while (window._navStack.length > depth) _navApply();
    return;
  }
  const forward = sectionForward.get(depth);
  if (forward && forward.dest.view === _cvParseHash().view && depth > window._navStack.length) {
    for (let i = window._navStack.length + 1; i <= depth; i++) {
      const entry = sectionForward.get(i);
      if (!entry) break;
      window._navStack.push(entry.restore);
    }
    _restoreSection(forward.dest);
    _renderHeaderBack();
    return;
  }
  _cvRouteFromHash();
});
if (_hdrBackBtn) _hdrBackBtn.addEventListener("click", () => window.navBack());

/* ════════════════ COQUE v3 : routes, rail, barre d'onglets, feuille Plus, topbar ═══
   (lot W1 — DESIGN_SYSTEM §5, §7). Routes par hash, en français :
     #/ · #/films · #/series · #/musique · #/clips · #/ma-liste · #/canal · #/direct ·
     #/youtube · #/demandes · #/idees · #/communaute · #/profil · #/parametres ·
     #/film/<tmdb_id> · #/serie/<show_key encodé>
   API publique : window.cvRouter.{hashFor(view), viewFor(slug), register(nom, fn)}
   — register("film", id => …) permet au lot Fiches de remplacer l'ouverture par défaut. */
const _CV_ROUTES = {
  personal: "bibliotheques", home: "", movies: "films", series: "series", music: "musique", musicvideo: "clips", other: "autre",
  favorites: "ma-liste", sagas: "sagas", canaltv: "canal", livetv: "direct", youtube: "youtube", radio: "radio",
  requests: "demandes", suggestions: "idees", community: "communaute",
  profile: "profil", settings: "parametres", admin: "admin",
};
const _CV_SLUGS = Object.fromEntries(Object.entries(_CV_ROUTES).map(([v, s]) => [s, v]));
const _cvRouteHandlers = {
  // Entrée depuis une fiche publique. La recherche garde les droits du compte connecté.
  recherche(value) {
    let title;
    try { title = decodeURIComponent(value).trim().slice(0, 160); } catch (_) { return false; }
    if (!title || !Auth.user || !searchOverlay) return false;
    for (const field of [searchInput, soInput]) if (field) field.value = title;
    if (_soIsOpen()) _soField()?.dispatchEvent(new Event("input"));
    else _openSearch({ scope: "all", focus: true });
    return true;
  },
  // Les fiches ont leur propre routeur (lot Fiches : window.cvOpenDetailRoute, qui
  // gère aussi l'ouverture au démarrage) ; repli local s'il n'existe pas.
  film(id) {
    if (typeof window.cvOpenDetailRoute === "function") return window.cvOpenDetailRoute("#/film/" + id);
    const tid = +id;
    const m = (App.movies || []).find(x => +x.tmdb_id === tid && x.file_path) ||
              (App.movies || []).find(x => String(x.file_path) === decodeURIComponent(id));
    if (m && typeof openMovieDetail === "function") { openMovieDetail(m.file_path); return true; }
    return false;
  },
  serie(key) {
    if (typeof window.cvOpenDetailRoute === "function") return window.cvOpenDetailRoute("#/serie/" + key);
    const k = decodeURIComponent(key);
    const s = (App.series || []).find(x => x.show_key === k || String(x.tmdb_id) === k);
    if (typeof openSeriesDetail === "function") { openSeriesDetail(s ? s.show_key : k); return true; }
    return false;
  },
};
function _cvHashFor(view) { return "#/" + (_CV_ROUTES[view] != null ? _CV_ROUTES[view] : view); }
function _cvReplaceHash(hash) {
  if (!hash || location.hash === hash) return;
  if (/[#&]jam=/i.test(location.hash || "")) return;        // lien d'invitation Jam : jam.js le lit
  try { history.replaceState(history.state, "", hash); } catch (_) {}
}
window.cvRouter = {
  hashFor: _cvHashFor,
  viewFor: slug => _CV_SLUGS[slug] || null,
  register(name, fn) { if (name && typeof fn === "function") _cvRouteHandlers[name] = fn; },
};
function _cvParseHash() {
  const h = (location.hash || "").replace(/^#\/?/, "");
  if (!h || /^jam=/i.test(h)) return { view: "home" };
  const [slug, ...rest] = h.split("/");
  if (_cvRouteHandlers[slug] && rest.length) return { handler: slug, arg: rest.join("/") };
  return { view: _CV_SLUGS[slug] || null };
}
/* Avancer / lien collé / entrée sans pile : on affiche ce que dit l'URL, sans empiler. */
function _cvRouteFromHash() {
  const r = _cvParseHash();
  if (r.handler) {
    window._navApplying = true;
    try { _cvRouteHandlers[r.handler](r.arg); } finally { window._navApplying = false; }
    return;
  }
  if (r.view && r.view !== App.view) setView(r.view, { noHistory: true });
}
/* Démarrage : l'URL choisit la vue (F5 ne ramène plus toujours à l'accueil, WC-16).
   Une entrée « accueil » est posée dessous : le retour du navigateur y mène. */
function _cvRouteInitial() {
  const r = _cvParseHash();
  const jam = /[#&]jam=/i.test(location.hash || "");
  if (!jam) { try { history.replaceState({ cv: 0 }, "", "#/"); } catch (_) {} }
  setView("home", { noHistory: true });
  if (r.view && r.view !== "home") setView(r.view);
  else if (r.handler) {
    const go = () => { _cvPendingHash = "#/" + r.handler + "/" + r.arg; if (!_cvRouteHandlers[r.handler](r.arg)) _cvPendingHash = null; };
    // La fiche a besoin du catalogue : on attend qu'il soit chargé (sans bloquer l'accueil)
    Promise.all([App.moviesReady, App.seriesReady].filter(Boolean)).then(go, go);
  }
}
function _cvEnterAfterSignIn() {
  refreshRequestsBadge();
  loadMovies();
  loadSeries();
  _cvRouteInitial();
}
/* Une section quitte l'accueil → 1 entrée ; de section en section → on la remplace ;
   retour à l'accueil depuis cette section → on la dépile. */
const sectionForward = new Map(), sectionFocus = new Map();
function _pcHistory() {
  return !document.documentElement.classList.contains("tv") && (!!window.cinevaultDesktop || matchMedia("(pointer:fine)").matches);
}
function _rememberSectionFocus(event) {
  const card = event.target.closest?.("[data-focus-id],.cv-card");
  const link = card?.matches("[data-focus-id]") ? card : card?.querySelector("[data-focus-id]");
  if (link?.closest(".view.active")) sectionFocus.set(App.view, link.dataset.focusId);
}
document.addEventListener("focusin", _rememberSectionFocus);
document.addEventListener("pointerdown", _rememberSectionFocus);
function _sectionState(view) {
  const page = $("view-" + view), grid = $(view + "-grid");
  const id = sectionFocus.get(view);
  const link = id && page?.querySelector('[data-focus-id="' + CSS.escape(id) + '"]');
  return {view, filter:["movies","series"].includes(view) ? {...App.filter} : null,
    sort:_librarySort, scroll:page?.scrollTop || 0, count:grid?._catN || 0, id,
    left:link?.closest(".row-track,.cv-row__track")?.scrollLeft || 0};
}
function _restoreSection(state) {
  setView(state.view, {noHistory:true});
  if (App.view !== state.view) return;
  if (state.filter) {
    App.filter = {...state.filter};
    _librarySort = state.sort;
    if (state.view === "movies") { buildMoviesFilterBar(); renderMovies(); }
    else { buildSeriesFilterBar(); renderSeries(); }
    window.cvSearchSync?.(state.view, state.filter.search);
  }
  const page = $("view-" + state.view), grid = $(state.view + "-grid");
  while (grid?._catN < Math.min(state.count, grid?._catItems?.length || 0)) _catAppendChunk(grid);
  const place = () => {
    if (App.view !== state.view || !page) return;
    const link = state.id && page.querySelector('[data-focus-id="' + CSS.escape(state.id) + '"]');
    if (link && link.offsetParent) {
      const row = link.closest(".row-track,.cv-row__track");
      if (row) row.scrollLeft = state.left;
      link.focus({preventScroll:true});
    }
    page.scrollTop = state.scroll;
  };
  place();
  requestAnimationFrame(place);
}
function _cvNavSection(prev, key) {
  if (_pcHistory()) {
    const state = _sectionState(prev);
    const restore = () => _restoreSection(state);
    restore.sectionState = state;
    window.navPush(restore, {hash:_cvHashFor(key), kind:"section"});
    return;
  }
  const st = window._navStack;
  const top = st[st.length - 1];
  const hash = _cvHashFor(key);
  if (top && top._cvKind === "section") {
    if (key === top._cvTo) { st.pop(); _renderHeaderBack(); _cvUnwind(null); return; }
    _cvReplaceHash(hash);
    return;
  }
  const restore = () => setView(prev);
  restore._cvTo = prev;
  window.navPush(restore, { hash, kind: "section" });
}

/* aria-current sur le rail, la barre d'onglets et la feuille (WC-09) */
/* Entrée du rail sortie de la zone lisible (sous le fondu de 56 dp du bas ou de
   32 dp du haut, rail plus haut que l'écran) : on fait défiler le rail pour l'y
   ramener. Sert à l'entrée active ET au focus clavier (Tab). */
function _cvRailReveal(it) {
  const rn = document.querySelector(".cv-rail__nav");
  if (!rn || !it || !it.offsetParent || !rn.contains(it) || rn.scrollHeight <= rn.clientHeight + 1) return;
  const dp = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--cv-dp")) || 1;
  const r = it.getBoundingClientRect(), p = rn.getBoundingClientRect();
  const below = 56 * dp, above = 32 * dp;
  if (r.bottom > p.bottom - below) rn.scrollTop += r.bottom - (p.bottom - below);
  else if (r.top < p.top + above) rn.scrollTop -= (p.top + above) - r.top;
}
function _cvSyncNavState(key) {
  document.querySelectorAll(".cv-rail__item[data-view], .cv-tabbar__item[data-view], .cv-more-sheet__row[data-view], .cv-topnav [data-view]").forEach(a => {
    if (a.dataset.view === key) a.setAttribute("aria-current", "page");
    else a.removeAttribute("aria-current");
  });
  // Menu horizontal (style Netflix) : « Plus » s'allume si la section n'a pas de lien visible
  const topMore = $("cv-topnav-more");
  if (topMore) {
    const inMenu = !!document.querySelector(`#cv-topnav-menu [data-view="${key}"]`);
    const inOverflow = inMenu && ![...document.querySelectorAll(`.cv-topnav > .cv-topnav__link[data-view="${key}"]`)].some(a => a.offsetParent !== null);
    if (inOverflow) topMore.setAttribute("aria-current", "page"); else topMore.removeAttribute("aria-current");
  }
  // « Plus » actif quand la section courante n'a pas d'onglet
  const inTabs = ["home", "movies", "series", "music"].includes(key);
  document.querySelectorAll('.cv-tabbar__item[data-action="more"]').forEach(b => {
    if (!inTabs) b.setAttribute("aria-current", "page"); else b.removeAttribute("aria-current");
  });
  // Rail tablette / TV : « Plus » actif quand la section vit dans la feuille Plus
  // (entrée « extra » du rail, masquée à ce format). Sur desktop, l'entrée Plus du
  // rail est masquée : l'attribut y reste sans effet.
  const railIt = document.querySelector(`.cv-rail__item[data-view="${key}"]`);
  const inMore = !railIt || (railIt.dataset.tier === "extra" &&
    !(document.documentElement.classList.contains("tv") && railIt.dataset.tv === "1"));
  document.querySelectorAll('.cv-rail__item[data-action="more"]').forEach(b => {
    if (inMore) b.setAttribute("aria-current", "page"); else b.removeAttribute("aria-current");
  });
  // Rail plus haut que l'écran (laptop 800 px) : l'entrée active ne reste jamais
  // cachée sous le fondu du bas — on la ramène dans la zone visible du rail.
  requestAnimationFrame(() => {
    if (App.view === key) _cvRailReveal(railIt);
  });
  try { document.body.dataset.cvView = key; } catch (_) {}
  _cvTopbarReset();
}

/* ── Topbar : transparente → verre après 24 px, masquée à la descente (téléphone) ── */
const _cvTopbar = $("topbar");
const _cvMqCompact = window.matchMedia("(max-width: 599px)");
const _cvMqDesktop = window.matchMedia("(min-width: 1024px)");
const _cvMqWide = window.matchMedia("(min-width: 1440px)");
let _cvScrollRaf = 0, _cvLastTop = 0, _cvResetScroll = false;
function _cvActiveView() { return document.querySelector("#views-wrap > .view.active"); }
function _cvTopbarSync() {
  _cvScrollRaf = 0;
  const v = document.body.classList.contains("cv-actor-open") ? document.querySelector("#actor-overlay .cv-person__scroll") : _cvActiveView();
  if (!_cvTopbar || !v) return;
  const top = v.scrollTop;
  if (_cvResetScroll) { _cvLastTop = top; _cvResetScroll = false; }
  const nx = _cvNxOn() && _cvMqDesktop.matches;
  _cvTopbar.classList.toggle("is-scrolled", top > 24 && !nx);
  _cvTopbar.classList.toggle("is-solid", top > 24 && nx);
  if (_cvMqCompact.matches && !document.body.classList.contains("cv-search-open")) {
    const d = top - _cvLastTop;
    if (top < 64 || d < -6) _cvTopbar.classList.remove("is-hidden");
    else if (d > 6) _cvTopbar.classList.add("is-hidden");
  } else _cvTopbar.classList.remove("is-hidden");
  _cvLastTop = top;
}
function _cvTopbarReset() {
  _cvResetScroll = true;
  if (_cvTopbar) _cvTopbar.classList.remove("is-hidden");
  if (!_cvScrollRaf) _cvScrollRaf = requestAnimationFrame(_cvTopbarSync);
}
(function () {
  const wrap = $("views-wrap");
  if (!wrap) return;
  wrap.addEventListener("scroll", e => {
    if (!e.target || !e.target.classList || !e.target.classList.contains("view")) return;
    if (!_cvScrollRaf) _cvScrollRaf = requestAnimationFrame(_cvTopbarSync);
  }, { capture: true, passive: true });
})();
/* Onglet actif touché de nouveau → remonte en haut (300 ms, instantané en mouvement réduit) */
function _cvScrollTop() {
  const v = _cvActiveView();
  if (!v) return;
  const reduce = (window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches) ||
                 document.body.classList.contains("no-animations");
  try { v.scrollTo({ top: 0, behavior: reduce ? "auto" : "smooth" }); } catch (_) { v.scrollTop = 0; }
}

/* ── Rail desktop : ☰ (écrans tactiles), épingle ≥ 1440, réglage « réduire » ── */
const _cvNavRail = $("sidebar");
function _cvRailOpen(open) {
  if (!_cvNavRail) return;
  _cvNavRail.classList.toggle("is-open", !!open);
  const t = $("sidebar-toggle"); if (t) t.setAttribute("aria-expanded", open ? "true" : "false");
}
function _cvApplyPin() {
  const on = !!(typeof _Settings !== "undefined" && _Settings.railPinned) && _cvMqWide.matches &&
             !document.documentElement.classList.contains("tv") && !_cvNxOn();
  document.documentElement.classList.toggle("cv-rail-pinned", on);
  const b = _cvNavRail && _cvNavRail.querySelector('[data-action="pin"]');
  if (b) b.setAttribute("aria-pressed", on ? "true" : "false");
}
function _cvTogglePin() {
  if (typeof _Settings === "undefined") return;
  _Settings.railPinned = !_Settings.railPinned;
  try { _saveAppSettings(); } catch (_) {}
  _cvApplyPin();
  _cvRailOpen(false);
}
try { _cvMqWide.addEventListener("change", _cvApplyPin); } catch (_) {}
// Le réglage « Réduire la barre latérale » pose .collapsed sur #sidebar → nav-w 0
function _cvSyncRailHidden() {
  document.documentElement.classList.toggle("cv-rail-hidden", !!(_cvNavRail && _cvNavRail.classList.contains("collapsed")));
}
if (_cvNavRail && window.MutationObserver) new MutationObserver(_cvSyncRailHidden).observe(_cvNavRail, { attributes: true, attributeFilter: ["class"] });

/* ── Feuille « Plus » (téléphone : feuille du bas ; tablette : menu ; TV : panneau) ── */
const _cvMore = $("cv-more");
let _cvMoreTrigger = null, _cvMoreNav = false;
function _cvMoreIsOpen() { return !!(_cvMore && !_cvMore.hidden); }
function _cvMoreFocusables() {
  return [..._cvMore.querySelectorAll("a[href], button:not([disabled])")].filter(el => el.offsetParent !== null);
}
function _cvOpenMore(trigger) {
  if (!_cvMore || _cvMoreIsOpen()) return;
  _cvMoreTrigger = trigger || document.activeElement;
  _cvMore.hidden = false;
  _cvMore.classList.remove("is-closing");
  document.body.classList.add("cv-modal-open");
  document.querySelectorAll('[data-action="more"]').forEach(b => b.setAttribute("aria-expanded", "true"));
  ["main", "sidebar"].forEach(id => { const el = $(id); if (el) el.inert = true; });
  requestAnimationFrame(() => {
    _cvMore.classList.add("is-open");
    // Focus initial (§7.5) : l'élément sélectionné, sinon la 1re ligne (pas ✕)
    const cur = _cvMore.querySelector('.cv-more-sheet__row[aria-current="page"]');
    const rows = _cvMoreFocusables().filter(el => el.classList.contains("cv-more-sheet__row"));
    const first = (cur && cur.offsetParent !== null) ? cur : rows[0];
    // Au doigt ou à la souris : le focus va au panneau lui-même (piège Tab, lecteurs
    // d'écran) sans anneau sur une ligne ; au clavier / TV : la ligne (§7.5).
    const target = typeof _cvKeyboardIntent === "function" && !_cvKeyboardIntent()
      ? _cvMore.querySelector(".cv-more-sheet__panel") : first;
    if (target) try { target.focus({ preventScroll: true }); } catch (_) {}
  });
  window.navPush(() => _cvCloseMore({ fromHistory: true }), { kind: "sheet" });
  _cvMoreNav = true;
}
/* Ferme la feuille ; `then` s'exécute une fois l'historique remis d'aplomb. */
function _cvCloseMore(opts) {
  opts = opts || {};
  if (!_cvMoreIsOpen()) { if (opts.then) opts.then(); return; }
  _cvMore.classList.remove("is-open");
  _cvMore.classList.add("is-closing");
  document.querySelectorAll('[data-action="more"]').forEach(b => b.setAttribute("aria-expanded", "false"));
  ["main", "sidebar"].forEach(id => { const el = $(id); if (el) el.inert = false; });
  if (!document.querySelector(".cv-search-panel.so-visible")) document.body.classList.remove("cv-modal-open");
  const dur = (document.body.classList.contains("no-animations") ||
               (window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches)) ? 0 : 220;
  setTimeout(() => { if (!_cvMore.classList.contains("is-open")) { _cvMore.hidden = true; _cvMore.classList.remove("is-closing"); } }, dur);
  const back = opts.restoreFocus !== false && !opts.then;
  if (back && _cvMoreTrigger && _cvMoreTrigger.isConnected) { try { _cvMoreTrigger.focus({ preventScroll: true }); } catch (_) {} }
  if (_cvMoreNav && !opts.fromHistory) {
    _cvMoreNav = false;
    const st = window._navStack;
    if (st.length) st.pop();
    _renderHeaderBack();
    _cvUnwind(opts.then || null);
  } else {
    _cvMoreNav = false;
    if (opts.then) opts.then();
  }
}
if (_cvMore) {
  _cvMore.addEventListener("click", e => { if (e.target.closest("[data-close]")) _cvCloseMore(); });
  _cvMore.addEventListener("keydown", e => {
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); _cvCloseMore(); return; }
    if (e.key === "Tab") {                                  // focus piégé
      const f = _cvMoreFocusables(); if (!f.length) return;
      const i = f.indexOf(document.activeElement);
      if (e.shiftKey && i <= 0) { e.preventDefault(); f[f.length - 1].focus(); }
      else if (!e.shiftKey && i === f.length - 1) { e.preventDefault(); f[0].focus(); }
      return;
    }
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {    // ↑/↓ entre les lignes
      const f = _cvMoreFocusables(); const i = f.indexOf(document.activeElement);
      const n = e.key === "ArrowDown" ? Math.min(f.length - 1, i + 1) : Math.max(0, i - 1);
      if (f[n]) { e.preventDefault(); f[n].focus(); }
    }
  });
  // Glisser vers le bas pour fermer (téléphone) : 30 % de la hauteur ou geste rapide
  const panel = _cvMore.querySelector(".cv-more-sheet__panel");
  const body = _cvMore.querySelector(".cv-more-sheet__body");
  let y0 = 0, t0 = 0, dy = 0, drag = false;
  if (panel) {
    panel.addEventListener("touchstart", e => {
      if (!_cvMqCompact.matches || (body && body.scrollTop > 0 && body.contains(e.target))) return;
      drag = true; dy = 0; y0 = e.touches[0].clientY; t0 = performance.now();
      panel.style.transition = "none";
    }, { passive: true });
    panel.addEventListener("touchmove", e => {
      if (!drag) return;
      dy = Math.max(0, e.touches[0].clientY - y0);
      panel.style.transform = dy ? `translateY(${dy}px)` : "";
    }, { passive: true });
    panel.addEventListener("touchend", () => {
      if (!drag) return;
      drag = false;
      const v = dy / Math.max(1, performance.now() - t0);
      panel.style.transition = ""; panel.style.transform = "";
      if (dy > panel.offsetHeight * 0.3 || v > 0.7) _cvCloseMore();
    });
  }
}
/* Compteurs (Demandes, Idées) recopiés dans la feuille et sur « Plus » */
function _cvSyncMoreCounts() {
  let total = 0;
  document.querySelectorAll(".cv-more-sheet__count[data-mirror]").forEach(c => {
    const src = $(c.dataset.mirror);
    const n = src && !src.classList.contains("hidden") ? (parseInt(src.textContent, 10) || 0) : 0;
    c.textContent = n > 99 ? "99+" : String(n);
    c.classList.toggle("hidden", n <= 0);
    total += n;
  });
  document.querySelectorAll(".cv-more-count").forEach(b => {
    b.textContent = total > 99 ? "99+" : String(total);
    b.classList.toggle("hidden", total <= 0);
  });
}
["requests-badge", "suggestions-badge"].forEach(id => {
  const el = $(id);
  if (el && window.MutationObserver) new MutationObserver(_cvSyncMoreCounts).observe(el, { childList: true, characterData: true, subtree: true, attributes: true, attributeFilter: ["class"] });
});

/* Admin : Paramètres puis la carte Administration (révélée aux admins seulement) */
/* Modalité d'entrée : clavier/télécommande ou pointeur (souris, doigt). Le focus
   programmatique de la coque (contenu après un changement de vue, 1re ligne de la
   feuille Plus) n'est posé QUE pour le clavier et la TV. Un clic souris ou tactile —
   ou un .click() lancé par script, sans aucune touche pressée — ne montre donc jamais
   d'anneau (bug : anneau blanc sur « Lecture » au chargement, côté souris). */
let _cvInputMode = "none";
window.addEventListener("keydown", e => {
  if (e.isTrusted && !/^(Shift|Control|Alt|Meta|CapsLock|OS)$/.test(e.key)) _cvInputMode = "keyboard";
}, true);
["pointerdown", "touchstart"].forEach(t => window.addEventListener(t, e => {
  if (e.isTrusted) _cvInputMode = "pointer";
}, { capture: true, passive: true }));
function _cvKeyboardIntent() {
  return _cvInputMode === "keyboard" || document.documentElement.classList.contains("tv");
}
window.cvKeyboardIntent = _cvKeyboardIntent;   // contrat pour les autres lots (focus initial)

/* Focus rendu au contenu après un changement de vue au clavier / à la télécommande */
function _cvFocusContent() {
  requestAnimationFrame(() => setTimeout(() => {
    const v = _cvActiveView(); if (!v) return;
    // Par ordre de priorité (§7.5) : CTA du billboard, carte mémorisée, chip active…
    const PRIO = [".cv-billboard .cv-btn--play", "#hero-play-btn", ".billb .billb__btn--play", '.cv-card__link[tabindex="0"]', 'a[data-nav-row][tabindex="0"], button[data-nav-row][tabindex="0"]',
                  '.cv-chip[aria-pressed="true"]', "a[href], button:not([disabled]), [tabindex='0']"];
    let el = null;
    for (const sel of PRIO) { el = [...v.querySelectorAll(sel)].find(x => x.offsetParent !== null); if (el) break; }
    if (el) try { el.focus({ preventScroll: false }); } catch (_) {}
  }, 60));
}

/* ── Délégation : un seul écouteur pour toute la navigation de la coque ── */
function _cvGo(view, fromKeyboard, after) {
  const run = () => {
    if (document.body.classList.contains("cv-actor-open") && _cvLeaveActorSection(run)) return;
    _cvRailOpen(false);
    if (view === App.view) { if (!after) _cvScrollTop(); }
    else setView(view);
    if (after) after();
    else if ((fromKeyboard && _cvKeyboardIntent()) || document.documentElement.classList.contains("tv")) _cvFocusContent();
  };
  // Une couche ouverte (feuille Plus, recherche) cède d'abord sa place dans l'historique
  if (_cvMoreIsOpen()) { _cvCloseMore({ then: run }); return; }
  if (typeof _soIsOpen === "function" && _soIsOpen()) { _closeSearch({ then: run }); return; }
  run();
}
document.addEventListener("click", e => {
  const t = e.target;
  if (!t || !t.closest) return;
  const act = t.closest(".cv-rail [data-action], .cv-tabbar [data-action], .cv-more-sheet [data-action], .uqp [data-action]");
  if (act) {
    e.preventDefault();
    _cvCloseTopMenus();
    const a = act.dataset.action, kb = e.detail === 0;
    if (a === "more") { _cvMoreIsOpen() ? _cvCloseMore() : _cvOpenMore(act); }
    else if (a === "search") { _cvRailOpen(false); _openSearch({ focus: true }); }
    else if (a === "pin") _cvTogglePin();
    else if (a === "admin") _cvGo("admin", kb);
    else if (a === "random") _cvCloseMore({ then: () => randomPick() });
    return;
  }
  const nav = t.closest(".cv-rail [data-view], .cv-tabbar [data-view], .cv-more-sheet [data-view], .cv-topbar__logo[data-view], .cv-topnav [data-view], .uqp [data-view]");
  if (!nav) return;
  if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey || e.button > 0) return;   // nouvel onglet : le lien #/… suffit
  e.preventDefault();
  _cvCloseTopMenus();
  _cvGo(nav.dataset.view, e.detail === 0);
});
(function _cvBindShell() {
  const tg = $("sidebar-toggle");
  if (tg) tg.addEventListener("click", e => {
    e.stopPropagation();
    if (_cvMqWide.matches) _cvTogglePin();
    else _cvRailOpen(!(_cvNavRail && _cvNavRail.classList.contains("is-open")));
  });
  // Rail ouvert au clic (☰) : se referme en cliquant ailleurs ou avec Échap
  document.addEventListener("click", e => {
    if (_cvNavRail && _cvNavRail.classList.contains("is-open") && !_cvNavRail.contains(e.target) && e.target !== tg) _cvRailOpen(false);
  });
  document.addEventListener("keydown", e => {
    if (e.key === "Escape" && _cvNavRail && _cvNavRail.classList.contains("is-open")) _cvRailOpen(false);
  });
  const sb = $("cv-search-btn");
  if (sb) sb.addEventListener("click", () => _openSearch({ focus: true }));
  // Molette au-dessus de la topbar ou du rail : fait défiler la vue active. Le défilement
  // vit dans .view.active (pas dans le document) : sans ce relais, la bande de 64 px en
  // haut — transparente sur le billboard — et tout le rail restaient « morts » à la molette.
  const ownScroll = (t, root, dy) => {
    for (let n = t; n && n !== root.parentElement; n = n.parentElement) {
      if (n.scrollHeight > n.clientHeight + 1 && /(auto|scroll)/.test(getComputedStyle(n).overflowY) &&
          (dy > 0 ? n.scrollTop + n.clientHeight < n.scrollHeight - 1 : n.scrollTop > 0)) return true;
    }
    return false;
  };
  ["topbar", "sidebar"].forEach(id => {
    const root = $(id); if (!root) return;
    root.addEventListener("wheel", e => {
      if (e.ctrlKey || !e.deltaY || _cvMoreIsOpen() || _soIsOpen() || ownScroll(e.target, root, e.deltaY)) return;
      const v = document.body.classList.contains("cv-actor-open") ? document.querySelector("#actor-overlay .cv-person__scroll") : _cvActiveView(); if (!v) return;
      v.scrollBy({ top: e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY, left: 0 });
    }, { passive: true });
  });
  // Rail plus haut que l'écran : data-more = above | below | both → fondu (shell.css)
  const rn = document.querySelector(".cv-rail__nav");
  if (rn) {
    const upd = () => {
      const up = rn.scrollTop > 2, down = rn.scrollTop + rn.clientHeight < rn.scrollHeight - 2;
      if (up || down) rn.dataset.more = up && down ? "both" : (up ? "above" : "below");
      else delete rn.dataset.more;
    };
    rn.addEventListener("scroll", upd, { passive: true });
    rn.addEventListener("focusin", e => { const it = e.target.closest && e.target.closest(".cv-rail__item"); if (it) requestAnimationFrame(() => _cvRailReveal(it)); });
    window.addEventListener("resize", upd);
    if (window.ResizeObserver) new ResizeObserver(upd).observe(rn);
    upd();
  }
  _cvSyncRailHidden();
  _cvSyncMoreCounts();
})();

/* ── Rangées : roving tabindex + flèches (§7.2), pour clavier ET télécommande ──
   Contrat (W2/W3) : chaque carte focusable porte data-nav-row="R" (identifiant de
   rangée) et data-nav-col="C" ; une seule a tabindex="0" par rangée. Tab passe de
   rangée en rangée, ←/→ dans la rangée, ↑/↓ vers la rangée voisine (colonne
   mémorisée, sinon la plus proche en X), Début/Fin. tv-nav.js réutilise cvNav. */
const cvNav = window.cvNav = {
  visible(el) {
    if (!el || el.disabled || el.hidden) return false;
    if (el.closest("[inert], [hidden], [aria-hidden='true']")) return false;
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0;
  },
  /* Élément de rangée = porteur de data-nav-row ET focusable (un conteneur .cv-row
     qui porte l'attribut pour son propre usage n'en est pas un). */
  item(el) {
    return el && el.hasAttribute && el.hasAttribute("data-nav-row") && el.matches("a[href], button, [tabindex]") ? el : null;
  },
  rowItems(row, scope) {
    let list;
    try { list = (scope || document).querySelectorAll(`[data-nav-row="${CSS.escape(row)}"]`); } catch (_) { return []; }
    return [...list].filter(x => cvNav.item(x) && cvNav.visible(x));
  },
  /* Candidat le plus proche dans une direction (géométrie ; recouvrement préféré) */
  pick(from, dir, candidates) {
    const a = from.getBoundingClientRect();
    const ax = a.left + a.width / 2, ay = a.top + a.height / 2;
    let best = null, bestScore = Infinity;
    for (const el of candidates) {
      if (el === from) continue;
      const b = el.getBoundingClientRect();
      if (!b.width || !b.height) continue;
      const bx = b.left + b.width / 2, by = b.top + b.height / 2;
      let main, cross, overlap;
      // ←/→ : seulement sur la même « ligne » (recouvrement vertical) ; sinon rien —
      // sur TV, ← en bord de contenu déplie alors le rail (§7.4).
      if (dir === "left")  { main = a.left - b.right;  cross = Math.abs(ay - by); overlap = !(b.bottom <= a.top || b.top >= a.bottom); if (bx >= ax - 1 || !overlap) continue; }
      if (dir === "right") { main = b.left - a.right;  cross = Math.abs(ay - by); overlap = !(b.bottom <= a.top || b.top >= a.bottom); if (bx <= ax + 1 || !overlap) continue; }
      if (dir === "up")    { main = a.top - b.bottom;  cross = Math.abs(ax - bx); overlap = !(b.right <= a.left || b.left >= a.right); if (by >= ay - 1) continue; }
      if (dir === "down")  { main = b.top - a.bottom;  cross = Math.abs(ax - bx); overlap = !(b.right <= a.left || b.left >= a.right); if (by <= ay + 1) continue; }
      const score = Math.max(0, main) + cross * (overlap ? 0.5 : 2) + (overlap ? 0 : 400);
      if (score < bestScore) { bestScore = score; best = el; }
    }
    return best;
  },
  /* Carte tenue dans la vue sans casser le défilement vertical (§7.4) */
  reveal(el) {
    try { el.scrollIntoView({ block: "nearest", inline: "nearest" }); } catch (_) {}
  },
  roving(el) {
    const row = el.getAttribute("data-nav-row");
    if (row == null) return;
    cvNav.rowItems(row).forEach(x => { if (x !== el) { x.setAttribute("tabindex", "-1"); x.removeAttribute("data-nav-last"); } });
    el.setAttribute("tabindex", "0");
    el.setAttribute("data-nav-last", "");
  },
  /* Flèche depuis une carte de rangée ; renvoie true si géré */
  rowKey(e) {
    const el = cvNav.item(e.target);
    if (!el) return false;
    const row = el.getAttribute("data-nav-row");
    const items = cvNav.rowItems(row);
    const i = items.indexOf(el);
    let next = null;
    if (e.key === "ArrowRight") next = items[i + 1] || null;
    else if (e.key === "ArrowLeft") next = items[i - 1] || null;
    else if (e.key === "Home") next = items[0];
    else if (e.key === "End") next = items[items.length - 1];
    else if (e.key === "ArrowUp" || e.key === "ArrowDown") {
      const all = [...document.querySelectorAll("[data-nav-row]")].filter(x => x.getAttribute("data-nav-row") !== row && cvNav.item(x) && cvNav.visible(x));
      const cand = cvNav.pick(el, e.key === "ArrowUp" ? "up" : "down", all);
      if (cand) {
        const target = cvNav.rowItems(cand.getAttribute("data-nav-row"));
        const last = target.find(x => x.hasAttribute("data-nav-last"));
        next = last && cvNav.visible(last) ? last : cand;
      }
    }
    if (!next || next === el) {
      // En butée à droite : on reste (pas de bouclage). À gauche : la TV déplie le rail.
      if (e.key === "ArrowRight" || e.key === "End" || e.key === "Home") { e.preventDefault(); return true; }
      return false;
    }
    e.preventDefault();
    try { next.focus({ preventScroll: true }); } catch (_) {}
    cvNav.reveal(next);
    return true;
  },
};
document.addEventListener("focusin", e => {
  const el = cvNav.item(e.target);
  if (el) cvNav.roving(el);
});
document.addEventListener("keydown", e => {
  if (e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey) return;
  if (!/^(Arrow(Up|Down|Left|Right)|Home|End)$/.test(e.key)) return;
  const t = e.target;
  if (!t || t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName)) return;
  if (!cvNav.item(t)) return;
  if (document.documentElement.classList.contains("tv")) return;   // tv-nav.js s'en charge
  const po = $("player-overlay");
  if (po && !po.classList.contains("hidden") && !po.classList.contains("minimized")) return;
  cvNav.rowKey(e);
});

/* ══════════════════════════════ AUTO-SCAN (toutes les 10 min) ══
   Réindexe silencieusement films, séries puis rafraîchit YouTube.
   Ne gêne pas un scan manuel en cours et ne tourne que connecté.   */
const AUTO_SCAN_MS = 10 * 60 * 1000;
let _autoScanBusy = false;
let _lastAutoScan = null;

function _quietScan(url, onItem) {
  return new Promise(resolve => {
    let es;
    try { es = new EventSource(url); } catch (_) { return resolve(0); }
    let count = 0;
    es.addEventListener("message", e => {
      let d; try { d = JSON.parse(e.data); } catch (_) { return; }
      if (d.type === "movie" || d.type === "show") { try { onItem(d); } catch (_) {} }
      else if (d.type === "done")  { count = d.count || 0; es.close(); resolve(count); }
      else if (d.type === "error") { es.close(); resolve(0); }
    });
    es.onerror = () => { es.close(); resolve(0); };
  });
}

/* Le serveur a son propre pilote automatique qui surveille les partages : le scan
   « client » ne sert plus qu'à l'ADMIN (WC-06). Un compte famille ne scanne JAMAIS
   (sinon chaque onglet ouvert re-parcourait les partages SMB toutes les 10 min, en
   double du pilote serveur, parfois pendant une lecture). */
function _isAdminUser() { return typeof Auth !== "undefined" && !!Auth.isAdmin; }
async function runAutoScan(manual = false) {
  if (_autoScanBusy || _scanSource) return;            // pas de chevauchement
  if (typeof Auth === "undefined" || !Auth.token) return;
  if (!_isAdminUser()) return;                         // admin seulement
  if (!manual && _Settings.autoScan === false) return; // désactivé dans les réglages
  // Auto : jamais onglet caché ni pendant une lecture
  const _po = $("player-overlay");
  const playerOpen = !!(_po && !_po.classList.contains("hidden"));
  if (!manual && (document.hidden || playerOpen)) return;
  _autoScanBusy = true;
  try {
    // Les lignes BRUTES du scan ne sont plus fusionnées dans le catalogue : voir
    // _cvRefreshCatalog (c'étaient elles, les « +4 » fantômes).
    const discoveries = new Set();
    await _quietScan(API.scanMoviesUrl(), event => {
      if (event.data?.first_seen) discoveries.add(_cvMovieIdentity(event.data));
    });
    await _quietScan(API.scanSeriesUrl(), () => {});
    _lastAutoScan = new Date();
    const diff = await _cvRefreshCatalog(discoveries);
    const addM = diff.movies.length, addS = diff.series.length;
    // On ne reconstruit JAMAIS la vue sous les yeux de l'utilisateur quand rien n'a
    // changé ; sur l'accueil, les nouveautés attendent le prochain passage (le hero
    // ne revient plus à la 1re diapo, le défilement ne saute plus — WC-06).
    if (diff.changed || manual) {
      if      (App.view === "movies")  { renderMovies(); buildSidebarFilters(); }
      else if (App.view === "series")    renderSeries();
      else if (App.view === "youtube")   loadYoutube();
      if (diff.changed) App._homeStale = true;
      if (App.view === "home" && manual) { App._homeStale = false; App.homeData = null; loadHome(); }
    }
    _refreshLastScanLabel();
    if (manual || addM + addS > 0)
      toast((manual ? "Scan terminé — " : "Auto-scan — ") + _cvNewTitlesText(diff), "success");
  } finally {
    _autoScanBusy = false;
  }
}

/* Après un scan : le catalogue est RECHARGÉ depuis le serveur (liste dédoublonnée,
   vraie date d'ajout `added_at`) au lieu d'y pousser les lignes brutes du scan. Ces
   lignes comptaient chaque 2e copie d'un film et chaque dossier d'une série fusionnée
   comme des « nouveautés » (le « +4 » qui n'apparaissait nulle part) et, faute de
   date d'ajout, les VRAIES nouveautés tombaient en fin de « Récemment ajoutés ».
   Renvoie {movies, series} réellement nouveaux (visibles, absents avant) + changed. */
function _cvMovieIdentity(m) {
  return m.tmdb_id ? "t" + m.tmdb_id : "f" + String(m.file_path || "").toLowerCase();
}
async function _cvRefreshCatalog(discoveries) {
  const kM = _cvMovieIdentity;
  const kS = s => s.tmdb_id ? "t" + s.tmdb_id : "k" + s.show_key;
  const visM = m => m && !m.missing && (m.poster_path || m.backdrop_path);
  const visS = s => s && s.poster_path && !_isPseudoShow(s.show_key);
  const hadS = (App.series || []).length > 0;
  const beforeM = new Set((App.movies || []).filter(visM).map(kM));
  const beforeS = new Set((App.series || []).filter(visS).map(kS));
  const out = { movies: [], series: [], changed: false };
  let fm = null, fs = null;
  try { fm = await API.movies(); } catch (_) { fm = null; }
  try { fs = hadS ? await API.series() : null; } catch (_) { fs = null; }
  if (Array.isArray(fm)) {
    fm.forEach(m => { if (m && m.overview) m.overview = _cleanOverview(m.overview); });
    const now = new Set(fm.filter(visM).map(kM));
    out.movies = fm.filter(visM).filter(m => discoveries.has(kM(m)));
    out.changed = now.size !== beforeM.size || [...now].some(key => !beforeM.has(key));
    App.movies = fm;
    _invalidateMovieIdx();
  }
  if (Array.isArray(fs)) {
    const now = new Set(fs.filter(visS).map(kS));
    out.series = fs.filter(visS).filter(s => !beforeS.has(kS(s)));
    out.changed = out.changed || out.series.length > 0 || now.size !== beforeS.size;
    App.series = fs;
  }
  window.CvWeeklyTop10.refreshLibrary();
  _updateCountBadge();
  return out;
}
function _cvNewTitlesText(diff) {
  const m = diff.movies.length, s = diff.series.length;
  if (!m && !s) return tr("bibliothèque à jour");
  const names = [...diff.movies.map(x => x.title), ...diff.series.map(x => x.name)].filter(Boolean);
  if (names.length && names.length <= 3) return tr("nouveau : {names}", { names: names.join(", ") });
  const parts = [];
  if (m) parts.push(trn(m, "{n} nouveau film", "{n} nouveaux films"));
  if (s) parts.push(trn(s, "{n} nouvelle série", "{n} nouvelles séries"));
  return parts.join(", ");
}

function _refreshLastScanLabel() {
  const el = $("sx-last-scan");
  if (!el) return;
  if (_autoScanBusy) { el.textContent = "Scan en cours…"; return; }
  if (!_lastAutoScan) { el.textContent = "Aucun scan automatique pour l'instant"; return; }
  const t = _lastAutoScan.toLocaleTimeString(cvI18n.loc("fr-FR"), { hour: "2-digit", minute: "2-digit" });
  el.textContent = "Dernier scan automatique à " + t;
}

let _autoScanTimer = null;
function _armAutoScan() {
  if (_autoScanTimer) { clearInterval(_autoScanTimer); _autoScanTimer = null; }
  if (!_isAdminUser()) return;   // compte famille : aucun minuteur (réarmé après connexion admin)
  const min = Math.max(1, +((typeof _Settings !== "undefined" && _Settings.scanIntervalMin)) || 10);
  _autoScanTimer = setInterval(() => runAutoScan(false), min * 60 * 1000);
}
// NB : _armAutoScan() est appelé dans l'IIFE d'init (après que _Settings soit défini).

/* ══════════════════════════════ HELPERS ════════════════════════ */
function esc(str) {
  return String(str || "")
    .replace(/&/g, "&amp;").replace(/</g, "&lt;")
    .replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

/* ══════════════ SECTIONS (lot W6) : états, dialogues, clavier ══════════════
   Utilitaires communs aux pages secondaires (Musique, Clips, Paramètres, Profil,
   Demandes, Idées, Communauté, Canal, Direct, YouTube) — DESIGN_SYSTEM §6.15 et
   §6.17. Balisage cv-* (le style de base vit dans css/sections.css, à spécificité
   nulle : les composants de components.css le remplacent sans conflit). */
const _CVS_IC = {
  cloudOff: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M22.6 16.8A5 5 0 0 0 18 10h-1.3A8 8 0 0 0 9 4.2M5 5a8 8 0 0 0 4 15h9a5 5 0 0 0 1.7-.3"/><path d="M1 1l22 22"/></svg>`,
  inbox:    `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M22 12h-6l-2 3h-4l-2-3H2"/><path d="M5.45 5.11L2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/></svg>`,
  search:   `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3"/></svg>`,
  tv:       `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="7" width="20" height="13" rx="2"/><path d="M8 3l4 4 4-4"/></svg>`,
  live:     `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><circle cx="12" cy="12" r="2"/><path d="M16.24 7.76a6 6 0 0 1 0 8.49M7.76 16.24a6 6 0 0 1 0-8.49M19.07 4.93a10 10 0 0 1 0 14.14M4.93 19.07a10 10 0 0 1 0-14.14"/></svg>`,
  music:    `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/></svg>`,
  video:    `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="5" width="15" height="14" rx="2"/><path d="M17 10l5-3v10l-5-3z"/></svg>`,
  idea:     `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M9 18h6M10 22h4M12 2a7 7 0 0 0-4 12.7c.6.5 1 1.3 1 2.1V18h6v-1.2c0-.8.4-1.6 1-2.1A7 7 0 0 0 12 2z"/></svg>`,
  users:    `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M17 21v-2a4 4 0 0 0-4-4H5a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M23 21v-2a4 4 0 0 0-3-3.87M16 3.13a4 4 0 0 1 0 7.75"/></svg>`,
  film:     `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="3" width="20" height="18" rx="2"/><path d="M7 3v18M17 3v18M2 8h5M2 13h5M2 18h5M17 8h5M17 13h5M17 18h5"/></svg>`,
  play:     `<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M8 5v14l11-7z"/></svg>`,
  star:     `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><polygon points="12 2 15.09 8.26 22 9.27 17 14.14 18.18 21.02 12 17.77 5.82 21.02 7 14.14 2 9.27 8.91 8.26 12 2"/></svg>`,
  starOn:   `<svg viewBox="0 0 24 24" fill="currentColor" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><polygon points="12 2 15.09 8.26 22 9.27 17 14.14 18.18 21.02 12 17.77 5.82 21.02 7 14.14 2 9.27 8.91 8.26 12 2"/></svg>`,
  link:     `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/></svg>`,
  trash:    `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="3 6 5 6 21 6"/><path d="M19 6l-1 14H6L5 6"/><path d="M10 11v6M14 11v6M9 6V4h6v2"/></svg>`,
  check:    `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 6L9 17l-5-5"/></svg>`,
  plus:     `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>`,
  chevron:  `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="9 6 15 12 9 18"/></svg>`,
};

/* État VIDE ou ERREUR (§6.17) : icône contour, titre, une phrase, une action. On ne
   dit jamais « vide » quand la requête a échoué ; le détail technique (chemin,
   module…) n'est montré qu'à l'admin, replié (WSEC-22). */
function cvsState({ kind = "empty", icon = "inbox", title = "", text = "", action = "", admin = "" } = {}) {
  const err = kind === "error", b = err ? "cv-error" : "cv-empty";
  return `<div class="${b} cvs-state" role="${err ? "alert" : "status"}">
    <span class="${b}__icon" aria-hidden="true">${_CVS_IC[err ? "cloudOff" : icon] || _CVS_IC.inbox}</span>
    <p class="${b}__title">${esc(title)}</p>
    ${text ? `<p class="${b}__text">${esc(text)}</p>` : ""}
    ${action ? `<button type="button" class="cv-btn cv-btn--secondary cvs-state__action">${esc(action)}</button>` : ""}
    ${admin && _isAdminUser() ? `<details class="cvs-state__tech"><summary>Détail technique</summary><code class="cv-error__detail">${esc(admin)}</code></details>` : ""}
  </div>`;
}
function cvsStateInto(el, opts, onAction) {
  if (!el) return;
  el.innerHTML = cvsState(opts);
  const b = el.querySelector(".cvs-state__action");
  if (b && onAction) b.addEventListener("click", onAction);
  // TV : « Réessayer » prend le focus tout seul (§6.17)
  if (b && opts.kind === "error" && document.documentElement.classList.contains("tv")) b.focus();
}

/* Squelettes à la forme exacte du contenu (§6.17) — un seul reflet (.cv-skel). */
function cvsSkeleton(kind, n = 6) {
  const rep = (k, f) => Array.from({ length: k }, f).join("");
  if (kind === "rows")   return `<div class="cvs-skel-rows" aria-hidden="true">${rep(n, () => `<div class="cvs-skel-row"><span class="cv-skel cvs-skel-thumb"></span><span class="cvs-skel-lines"><span class="cv-skel cvs-skel-line"></span><span class="cv-skel cvs-skel-line cvs-skel-line--s"></span></span></div>`)}</div>`;
  if (kind === "tiles")  return `<div class="cvs-skel-grid" aria-hidden="true">${rep(n, () => `<span class="cvs-skel-tile"><span class="cv-skel cvs-skel-tile__art"></span><span class="cv-skel cvs-skel-line"></span></span>`)}</div>`;
  if (kind === "wide")   return `<div class="cvs-skel-grid cvs-skel-grid--wide" aria-hidden="true">${rep(n, () => `<span class="cvs-skel-tile"><span class="cv-skel cvs-skel-tile__art cvs-skel-tile__art--wide"></span><span class="cv-skel cvs-skel-line"></span><span class="cv-skel cvs-skel-line cvs-skel-line--s"></span></span>`)}</div>`;
  if (kind === "people") return `<div class="cvs-skel-grid cvs-skel-grid--people" aria-hidden="true">${rep(n, () => `<span class="cvs-skel-person"><span class="cv-skel cvs-skel-avatar"></span><span class="cv-skel cvs-skel-line"></span><span class="cv-skel cvs-skel-line cvs-skel-line--s"></span></span>`)}</div>`;
  return `<div class="cvs-skel-list" aria-hidden="true">${rep(n, () => `<span class="cv-skel cvs-skel-listrow"></span>`)}</div>`;
}

/* Clavier : tout élément non natif marqué [data-cvs-key] (tabindex="0" role="button")
   s'active à Entrée / Espace comme un bouton (WSEC-07). Un seul écouteur délégué. */
document.addEventListener("keydown", e => {
  if (e.key !== "Enter" && e.key !== " ") return;
  const t = e.target;
  if (!(t instanceof HTMLElement) || !t.hasAttribute("data-cvs-key")) return;
  if (t.matches("button, a[href], input, select, textarea")) return;
  e.preventDefault();
  t.click();
});

/* Hachage stable d'un texte → teinte (avatars à initiales, repli d'image) : même
   recette que le repli d'affiche (§6.2) — saturation 35 %, luminosité 26 %. */
function cvsHue(s) {
  s = String(s || "?"); let h = 0;
  for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) >>> 0;
  return h % 360;
}
function cvsInitials(name) {
  return String(name || "?").trim().split(/\s+/).map(w => w[0] || "").join("").toUpperCase().slice(0, 2) || "?";
}

/* Dialogues maison (§6.15) — remplacent confirm()/prompt()/alert() (WSEC-19).
   Promesses : CvDialog.confirm({title, body, confirmLabel, danger}) → bool ;
   CvDialog.prompt({title, body, value, placeholder, confirmLabel}) → texte | null ;
   CvDialog.choose({title, body, choices:[{label, value, kind}]}) → value | null.
   Focus piégé, Échap / clic sur le voile = Annuler (couche la plus haute seulement),
   focus initial sur Annuler pour une action destructive, rendu au déclencheur. */
window.CvDialog = (function () {
  let seq = 0;
  function show({ title, body = "", input = null, actions, initial = 0, alert = false }) {
    return new Promise(resolve => {
      const prev = document.activeElement;
      const id = "cvd" + (++seq);
      const veil = document.createElement("div");
      veil.className = "cv-veil cvs-dialog-veil";
      veil.innerHTML = `<div class="cv-dialog" role="${alert ? "alertdialog" : "dialog"}" aria-modal="true" aria-labelledby="${id}-t"${body ? ` aria-describedby="${id}-b"` : ""}>
        <h2 class="cv-dialog__title" id="${id}-t">${esc(title)}</h2>
        ${body ? `<p class="cv-dialog__body" id="${id}-b">${esc(body)}</p>` : ""}
        ${input ? `<label class="cv-field cv-focus-field cv-dialog__field"><span class="cv-sr-only">${esc(title)}</span><input type="text" autocomplete="off" maxlength="${input.maxlength || 200}" value="${esc(input.value || "")}" placeholder="${esc(input.placeholder || "")}"></label>` : ""}
        <div class="cv-dialog__actions">${actions.map((a, i) =>
          `<button type="button" class="cv-btn cv-btn--${a.kind || "secondary"}" data-i="${i}">${esc(a.label)}</button>`).join("")}</div>
      </div>`;
      document.body.appendChild(veil);
      document.body.classList.add("cv-modal-open");
      const inp = veil.querySelector("input");
      const btns = [...veil.querySelectorAll(".cv-dialog__actions button")];
      const focusables = () => [...veil.querySelectorAll("input, button")].filter(x => !x.disabled);
      let done = false;
      const close = val => {
        if (done) return; done = true;
        document.removeEventListener("keydown", onKey, true);
        veil.remove();
        if (!document.querySelector(".cvs-dialog-veil")) document.body.classList.remove("cv-modal-open");
        try { if (prev && prev.isConnected && prev.focus) prev.focus(); } catch (_) {}
        resolve(val);
      };
      const valueOf = a => a.value === "__input__" ? (inp ? inp.value.trim() : "") : a.value;
      btns.forEach((b, i) => b.addEventListener("click", () => close(valueOf(actions[i]))));
      veil.addEventListener("mousedown", e => { if (e.target === veil) close(null); });
      function onKey(e) {
        const layers = document.querySelectorAll(".cvs-dialog-veil");
        if (layers[layers.length - 1] !== veil) return;           // seule la couche du dessus
        if (e.key === "Escape" || e.key === "BrowserBack" || e.key === "GoBack") {
          e.preventDefault(); e.stopPropagation(); close(null);
        } else if (e.key === "Tab") {
          const f = focusables(); if (!f.length) return;
          const first = f[0], last = f[f.length - 1];
          if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
          else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
          else if (!veil.contains(document.activeElement)) { e.preventDefault(); first.focus(); }
        } else if (e.key === "Enter" && inp && document.activeElement === inp) {
          e.preventDefault(); const pi = actions.findIndex(a => a.value === "__input__"); if (pi >= 0) btns[pi].click();
        }
      }
      document.addEventListener("keydown", onKey, true);
      requestAnimationFrame(() => { const f = inp || btns[Math.min(initial, btns.length - 1)]; if (f) { f.focus(); if (inp) inp.select(); } });
    });
  }
  return {
    confirm({ title, body = "", confirmLabel = "Confirmer", cancelLabel = "Annuler", danger = false } = {}) {
      return show({ title, body, alert: true, initial: danger ? 0 : 1,
        actions: [{ label: cancelLabel, value: false, kind: "ghost" },
                  { label: confirmLabel, value: true, kind: danger ? "danger" : "accent" }] }).then(v => v === true);
    },
    prompt({ title, body = "", value = "", placeholder = "", confirmLabel = "Valider", maxlength = 200 } = {}) {
      return show({ title, body, input: { value, placeholder, maxlength }, initial: 1,
        actions: [{ label: "Annuler", value: null, kind: "ghost" },
                  { label: confirmLabel, value: "__input__", kind: "accent" }] })
        .then(v => (typeof v === "string" ? v : null));
    },
    choose({ title, body = "", choices = [], cancelLabel = "Annuler" } = {}) {
      return show({ title, body, initial: choices.length,
        actions: [{ label: cancelLabel, value: null, kind: "ghost" },
                  ...choices.map(c => ({ label: c.label, value: c.value, kind: c.kind || "secondary" }))] });
    },
  };
})();

/* ══════════════════════════════ SETTINGS ══════════════════════ */
const _SETTINGS_KEY = "cv_settings";
const _SETTINGS_DEF = {
  accent: "#D4AA55", accentV: 5, noAnim: false, perf: "auto",
  defaultQuality: "auto", volume: 100, autoResume: true,
  subAutoEnable: false, autoScan: true,
  cardSize: "normal", detailSize: "normal", scanIntervalMin: 10, sidebarCollapsed: false, animBg: false,
  // Barre latérale à gauche par défaut (« Netflix » = menu en haut, en option) ; affiches
  // dans les rangées. navV : version du réglage (2 = retour à la barre latérale, 27/09).
  navStyle: "side", cardStyle: "poster", navV: 2, ambiance: true,
};
let _Settings = { ..._SETTINGS_DEF };

/* Les couleurs personnalisées gardent un contraste de 4,5:1 sur les panneaux. */
const _ACCENT_PRESETS = [
  { hex: _SETTINGS_DEF.accent, name: "Or CinéVault" },
  { hex: "#4FC3FF", name: "Cyan" },
  { hex: "#7AA7FF", name: "Bleu" },
  { hex: "#A78BFA", name: "Violet" },
  { hex: "#FF7AB6", name: "Rose" },
];
/* Anciennes valeurs stockées → v3, appliqué UNE seule fois (marqueur accentV) :
   vert, orange et jaune se confondaient avec vu, avertissement et or. */
const _ACCENT_MIGRATE = {
  "#64c8ff": "#4FC3FF", "#34d399": "#4FC3FF", "#fb923c": "#4FC3FF", "#facc15": "#4FC3FF",
  "#f472b6": "#FF7AB6", "#a78bfa": "#A78BFA",
};

(function _loadAppSettings() {
  try {
    const r = localStorage.getItem(_SETTINGS_KEY);
    if (!r) return;
    const saved = JSON.parse(r) || {};
    _Settings = { ..._SETTINGS_DEF, ...saved };
    // Le style « Netflix » a été le défaut quelques heures : on revient à la barre
    // latérale et aux affiches pour tout le monde (un choix explicite reste possible).
    if ((saved.navV || 0) < 2) {
      _Settings.navStyle = "side"; _Settings.cardStyle = "poster"; _Settings.navV = 2;
      localStorage.setItem(_SETTINGS_KEY, JSON.stringify(_Settings));
    }
    if ((saved.accentV || 0) < _SETTINGS_DEF.accentV) {
      const old = String(saved.accent || "").toLowerCase();
      const migrated = (saved.accentV || 0) < 3 ? _ACCENT_MIGRATE[old] : "";
      const candidate = migrated || (/^#[0-9a-f]{6}$/.test(old) ? old.toUpperCase() : _SETTINGS_DEF.accent);
      // v5 : l'ancien ambre par défaut (#FFC583) passe à l'or de la palette noir et or.
      _Settings.accent = (candidate === "#4FC3FF" || candidate === "#FFC583") ? _SETTINGS_DEF.accent : candidate;
      _Settings.accentV = _SETTINGS_DEF.accentV;
      localStorage.setItem(_SETTINGS_KEY, JSON.stringify(_Settings));
    }
  } catch (_) {}
})();

/* Les accents personnalisés sont adaptés à la surface du mode courant. */
function cvAccentTokens(hex, scheme, appearance) {
  const rgb = h => [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16));
  const lin = c => { c /= 255; return c <= .04045 ? c / 12.92 : Math.pow((c + .055) / 1.055, 2.4); };
  const lum = ([r, g, b]) => .2126 * lin(r) + .7152 * lin(g) + .0722 * lin(b);
  const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
  const mix = (a, b, t) => a.map((v, i) => Math.round(v * (1 - t) + b[i] * t));
  const hexOf = c => "#" + c.map(v => v.toString(16).padStart(2, "0")).join("").toUpperCase();
  const light = scheme === "light";
  const background = rgb(light ? "#F6F2EB" : appearance === "console" ? "#181818" : "#0A0A0B");
  const surface = rgb(light ? "#EFE7E2" : appearance === "console" ? "#292929" : "#1C1C1E");
  const white = [255, 255, 255], black = [0, 0, 0], warmInk = rgb("#1A1204");
  const contrastEnd = light ? black : white;
  let accent = rgb(/^#[0-9a-f]{6}$/i.test(hex || "") ? hex : _SETTINGS_DEF.accent);
  for (let step = 0; step < 20 && ratio(accent, surface) < 4.5; step++) {
    accent = accent.map((value, index) => light
      ? Math.floor(value * .92)
      : Math.ceil(value * .92 + contrastEnd[index] * .08));
  }
  const ink = [warmInk, white, black].find(color => ratio(color, accent) >= 4.5) || contrastEnd;
  const readableFill = fill => hexOf(ratio(ink, fill) >= 4.5 ? fill : accent);
  return {
    "--cv-accent": hexOf(accent),
    "--cv-accent-hover": readableFill(mix(accent, contrastEnd, .25)),
    "--cv-accent-pressed": readableFill(mix(accent, black, .15)),
    "--cv-accent-ink": hexOf(ink),
    "--cv-accent-soft": hexOf(mix(background, accent, .16)),
    "--cv-accent-rgb": accent.join(", "),
  };
}

function _cvApplyAccent() {
  const root = document.documentElement;
  const tokens = cvAccentTokens(_Settings.accent, root.dataset.cvColorScheme, root.dataset.cvAppearance);
  const brand = String(_Settings.accent).toUpperCase() === _SETTINGS_DEF.accent;
  root.style.removeProperty("--accent");
  for (const [key, value] of Object.entries(tokens)) {
    if (brand) root.style.removeProperty(key);
    else root.style.setProperty(key, value);
  }
}

window.addEventListener("cv:appearance-change", _cvApplyAccent);

/* Teinte qui se confond avec un signal (vu [130°,170°], or/avertissement
   [20°,55°], direct [340°,15°]) : on PRÉVIENT sans bloquer (§3.3). */
function _cvAccentClash(hex) {
  if (!/^#[0-9a-f]{6}$/i.test(hex || "")) return false;
  const [r, g, b] = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16) / 255);
  const mx = Math.max(r, g, b), mn = Math.min(r, g, b), d = mx - mn;
  if (d < .08) return false;                       // gris : aucune teinte
  let h = mx === r ? ((g - b) / d) % 6 : mx === g ? (b - r) / d + 2 : (r - g) / d + 4;
  h = (h * 60 + 360) % 360;
  return (h >= 130 && h <= 170) || (h >= 20 && h <= 55) || h >= 340 || h <= 15;
}

/* Mode performance (html.perf = verre peint, 0 flou) : "on", "off" ou "auto"
   (auto = TV, ou appareil annoncé ≤ 2 Go de RAM). */
function _cvPerfOn() {
  if (_Settings.perf === "on") return true;
  if (_Settings.perf === "off") return false;
  const root = document.documentElement;
  const mem = navigator.deviceMemory || 0, cores = navigator.hardwareConcurrency || 0;
  // PC modeste : ≤ 2 Go, ou ≤ 4 Go avec ≤ 4 cœurs (vieux portables, mini-PC).
  return root.classList.contains("tv") || (mem > 0 && mem <= 2) || (mem > 0 && mem <= 4 && cores > 0 && cores <= 4);
}

/* Mode TV : même clé que le script de détection de <head> (localStorage.cv_tv).
   "1" Activé, "0" Désactivé, "auto" = retire la clé (user-agent TV). */
function _cvTvModeGet() {
  try { const s = localStorage.getItem("cv_tv"); return s === "1" ? "on" : s === "0" ? "off" : "auto"; }
  catch (_) { return "auto"; }
}
function _cvTvModeSet(mode) {
  try {
    if (mode === "on") localStorage.setItem("cv_tv", "1");
    else if (mode === "off") localStorage.setItem("cv_tv", "0");
    else localStorage.removeItem("cv_tv");
  } catch (_) {}
}

function _saveAppSettings() {
  try { localStorage.setItem(_SETTINGS_KEY, JSON.stringify(_Settings)); } catch (_) {}
}

function _applyAppSettings() {
  const root = document.documentElement;
  // L'accent de marque suit le CSS, les choix personnels suivent le mode courant.
  _cvApplyAccent();
  document.body.classList.toggle("no-animations", _Settings.noAnim);
  // Style « Netflix » (menu en haut, noir neutre) — nx.css / tokens.css ; hors TV
  root.classList.toggle("cv-nx", _Settings.navStyle === "top" && !root.classList.contains("tv"));
  root.classList.toggle("cv-no-amb", _Settings.ambiance === false);
  if (typeof _cvApplyPin === "function") { try { _cvApplyPin(); } catch (_) {} }
  document.body.classList.toggle("aurora-on", !!_Settings.animBg);
  root.classList.toggle("perf", _cvPerfOn());
  const sizes = { compact: ["140px", "210px"], normal: ["170px", "255px"], large: ["200px", "300px"], xlarge: ["240px", "360px"] };
  const cs = sizes[_Settings.cardSize] || sizes.normal;
  root.style.setProperty("--card-w", cs[0]);
  root.style.setProperty("--card-h", cs[1]);
  // Densité v3 (tokens.css : ±1 colonne d'affiches) ; « normal » = pas d'attribut
  if (["compact", "large", "xlarge"].includes(_Settings.cardSize)) root.dataset.cvDensity = _Settings.cardSize;
  else delete root.dataset.cvDensity;
  // Taille de la fiche film / série (settings-cine.css)
  if (["compact", "large", "xlarge"].includes(_Settings.detailSize)) root.dataset.cvFiche = _Settings.detailSize;
  else delete root.dataset.cvFiche;
  // Clés du lecteur écrites UNE fois au démarrage : ensuite seulement quand on change
  // le réglage concerné (sinon changer l'accent ou la taille des cartes écrasait le
  // dernier choix fait DANS le lecteur, et remettait le volume d'une vidéo en cours).
  if (!_applyAppSettings._playerSynced) { _applyAppSettings._playerSynced = true; _syncPlayerPrefs(); }
}

/* ── Réglages « Lecture » / « Sous-titres » réellement appliqués au lecteur (WSEC-01) ──
   Le lecteur (player.js) lit ses propres clés : `cv_quality_max` (PLAFOND de qualité :
   1080p / 720p / 480p ; absente = original — player.js efface l'ancienne clé
   `cv_quality` au chargement et ne la lit plus) et `cv_auto_subs` ('1' / '0'). Les
   réglages y sont donc ÉCRITS — une seule source de vérité, que le lecteur modifie
   aussi quand on change de qualité ou de sous-titres pendant la lecture. Le volume
   initial est posé sur l'élément vidéo, et « Reprendre automatiquement » est appliqué
   à l'ouverture (enveloppe de Player.open).
   Contrat pour player.js : window.AppSettings.{defaultQuality, volume (0-100),
   autoResume (bool), subAutoEnable (bool)} ; relire cv_auto_subs à chaque
   Player.open (lue seulement au chargement de la page aujourd'hui). */
const _QUALITY_TO_PLAYER = { auto: "native", "1080": "1080p", "720": "720p", "480": "480p" };
const _QUALITY_FROM_PLAYER = { native: "auto", "1080p": "1080", "720p": "720", "480p": "480" };
// Réglage « qualité » lu dans le plafond du lecteur (absent ou inconnu = automatique).
function _qualityFromPlayer() {
  let c = null;
  try { c = localStorage.getItem("cv_quality_max"); } catch (_) {}
  return (c && _QUALITY_FROM_PLAYER[c]) || "auto";
}
Object.defineProperty(window, "AppSettings", { get: () => ({ ..._Settings }), configurable: true });
function _syncPlayerPrefs(what = null) {
  try {
    if (!what || what === "quality") {
      const id = _QUALITY_TO_PLAYER[_Settings.defaultQuality] || "native";
      if (id === "native") localStorage.removeItem("cv_quality_max");
      else localStorage.setItem("cv_quality_max", id);
    }
    if (!what || what === "subs") {
      // Mode des sous-titres automatiques (cv_auto_subs2) : off | smart | always.
      // cv_auto_subs ('1'/'0') reste écrit pour les anciennes pages encore ouvertes.
      const m = _cvAutoSubsMode();
      localStorage.setItem("cv_auto_subs3", m);
      localStorage.setItem("cv_auto_subs2", m);
      localStorage.setItem("cv_auto_subs", m === "always" ? "1" : "0");
    }
  } catch (_) {}
  if (!what || what === "volume") {
    const v = Math.max(0, Math.min(100, +_Settings.volume || 0)) / 100;
    const vid = $("player-video"), sl = $("player-vol");
    if (vid) { vid.volume = v; vid.muted = v === 0; }
    if (sl) sl.value = String(v);
  }
}
// Au démarrage : le dernier choix fait DANS le lecteur (plafond de qualité, sous-titres
// auto) fait foi et est reflété dans les réglages.
(function _initPlayerPrefsFromSettings() {
  try {
    _Settings.defaultQuality = _qualityFromPlayer();
    _Settings.subAutoMode = _cvAutoSubsMode();
    _Settings.subAutoEnable = _Settings.subAutoMode === "always";
  } catch (_) {}
})();
/* Sous-titres automatiques : « smart » par défaut = activés quand la langue de la vidéo
   n'est pas la tienne (film en VO → sous-titres français), coupés sinon (sauf passages
   forcés). L'ancien interrupteur ne connaissait que « toujours » / « jamais », et son
   « jamais » était écrit d'office à chaque enregistrement des réglages : d'où des
   sous-titres qui ne s'activaient JAMAIS. Un ancien « toujours » ('1') est respecté. */
function _cvAutoSubsMode() {
  // 30 sept : « Jamais » PAR DÉFAUT (ils s'allumaient tout seuls) — clé cv_auto_subs3,
  // les anciennes clés écrites d'office ne comptent plus.
  try {
    const m = localStorage.getItem("cv_auto_subs3");
    if (m === "off" || m === "smart" || m === "always") return m;
  } catch (_) {}
  return "off";
}

/* Rubriques « Administration » des Paramètres (scan, stockage, système, santé,
   réanalyse, journaux, données) : admin seulement — un compte famille ne les voit
   pas et ne les charge jamais (WSEC-08). */
function _applyRoleVisibility() {
  const admin = _isAdminUser();
  document.querySelectorAll("#set-nav .cvs-admin-only, .uqp .cvs-admin-only").forEach(el => el.classList.toggle("hidden", !admin));
  _cvsSetPageMode(_cvsPageMode);
  if (!admin && typeof App !== "undefined" && App.view === "admin") setView("settings");
  // Rubrique admin ouverte alors que le compte n'est plus admin → Apparence.
  if (!admin && _cvsSetAdminPanels && _cvsSetAdminPanels.has(_cvsSetPanelId)) _cvsShowSetPanel("appearance");
  // Bouton « Scanner » et compteur de la barre du haut : admin seulement (WC-05). Le
  // pilote automatique du serveur surveille déjà les partages, et /api/scan/* répond
  // 403 à un compte famille. Masqués par défaut dans index.html (pas de flash).
  ["scan-btn", "count-badge"].forEach(id => { const el = $(id); if (el) el.classList.toggle("hidden", !admin); });
  // Coque v3 : Scanner et compteur ont quitté la barre du haut (conteneur masqué) ;
  // l'entrée « Admin » du rail et de la feuille Plus n'apparaît qu'aux admins.
  document.querySelectorAll(".cv-admin-only").forEach(el => el.classList.toggle("hidden", !admin));
  try { window.CvLibraries?.apply(); } catch (_) {}      // bibliothèques permises à ce compte
}

/* Recharge films + séries depuis le serveur SANS jamais vider le catalogue avant
   d'avoir la réponse (cache-12). L'accueil sera reconstruit au prochain passage. */
async function _reloadLibrary() {
  const [movies, series] = await Promise.all([API.movies(), API.series()]);
  if (Array.isArray(movies)) App.movies = movies;
  if (Array.isArray(series)) App.series = series;
  _invalidateMovieIdx();
  window.CvWeeklyTop10.refreshLibrary();
  try { buildMoviesFilterBar(); buildSeriesFilterBar(); buildSidebarFilters(); } catch (_) {}
  if (App.view === "movies") renderMovies();
  else if (App.view === "series") renderSeries();
  else if (App.view === "favorites") renderFavorites();
  _updateCountBadge();
  App._homeStale = true;
  loadAllProgress();
}

/* ── Cœurs « J'aime » de la musique = état SERVEUR du compte (cache-11) ──
   music.js lit/écrit encore des clés locales `cv_liked_<id>` : on les RÉALIGNE sur
   /api/music/liked-ids à chaque connexion et à chaque ouverture de la musique. Plus de
   like fantôme d'un autre compte sur un navigateur partagé, plus de « unlike » envoyé
   pour un titre que le serveur ne connaît pas comme liké. (Le Set est aussi exposé :
   window.MusicLikes.has(id) — voir la DEMANDE pour music.js.) */
window.MusicLikes = { ids: new Set(), loaded: false, has(id) { return this.ids.has(id); } };
let _musicLikesSyncing = null;
function _syncMusicLikes() {
  if (typeof Auth === "undefined" || !Auth.token || !API.musicLikedIds) return Promise.resolve();
  if (_musicLikesSyncing) return _musicLikesSyncing;
  _musicLikesSyncing = API.musicLikedIds().then(ids => {
    if (!Array.isArray(ids)) return;
    const set = new Set(ids.map(String));
    window.MusicLikes.ids = set; window.MusicLikes.loaded = true;
    try {
      for (const k of Object.keys(localStorage)) {
        if (k.startsWith("cv_liked_") && !set.has(k.slice(9))) localStorage.removeItem(k);
      }
      set.forEach(id => localStorage.setItem("cv_liked_" + id, "1"));
    } catch (_) {}
  }).catch(() => {}).finally(() => { _musicLikesSyncing = null; });
  return _musicLikesSyncing;
}

/* Le profil (index.html) appelle navigateTo(vue, onglet) : la fonction n'existait pas
   (ReferenceError au clic — WSEC-03). */
function navigateTo(view, tab) {
  if (!view) return;
  setView(view);
  if (view === "profile" && tab) {
    // l'onglet demandé du profil, dès que la page est rendue (js/profile.js)
    if (tab === "activity") tab = "history";          // même contenu, un seul onglet
    if (typeof window.cvProfileTab === "function") window.cvProfileTab(tab);
  }
  const vw = $("view-" + view); if (vw) vw.scrollTop = 0;
}
window.navigateTo = navigateTo;

let _settingsInited = false;
let _admInited = false, _admLogTimer = null, _admLogSince = 0, _admLogLevel = "", _admLogPaused = false;

/* Navigation des Paramètres : une rubrique à la fois (§6.18). `var` (et non let) :
   _applyRoleVisibility peut être appelée avant que cette ligne soit évaluée. */
var _cvsSetPanelId = null;
var _cvsPrefPanelId = null, _cvsAdmPanelId = null, _cvsPageMode = "prefs";
/* Paramètres (préférences du compte) et Administration (serveur) : deux pages, une même vue. */
function _cvsSetPageMode(mode) {
  _cvsPageMode = mode === "admin" ? "admin" : "prefs";
  const view = $("view-settings");
  if (view) view.dataset.mode = _cvsPageMode;
  const h = $("set-h"), sub = $("set-sub"), nav = $("set-nav");
  if (h) h.textContent = _cvsPageMode === "admin" ? "Administration" : "Paramètres";
  if (sub) sub.textContent = _cvsPageMode === "admin"
    ? "Bibliothèques, comptes, stockage, santé et journaux du serveur."
    : "Apparence, musique, lecture et sous-titres de ton compte.";
  if (nav) nav.setAttribute("aria-label", _cvsPageMode === "admin" ? "Rubriques de l’administration" : "Rubriques des paramètres");
}
/* ══════════ Paramètres › Sous-titres v4 (design/SOUS_TITRES_DYNAMIQUES.md) ══════════
   Formulaire GÉNÉRÉ depuis un schéma : chaque réglage écrit dans CvSubs (clé « cv_sub »
   partagée avec le lecteur, qui suit en direct). Aperçu : vraie image de la
   bibliothèque + exemples (normal, cri, chuchotement, chanson, bruitage, dialogue)
   rendus par le MÊME moteur que le lecteur, en démonstration automatique. */
const _CVS_SUB_SAMPLES = [
  { id: "normal",  label: "Normal",       raw: "Je reviens dans une minute, ne bouge pas." },
  { id: "shout",   label: "Cri",          raw: "[en criant] ATTENDS-MOI !" },
  { id: "whisper", label: "Chuchotement", raw: "[chuchotant] Ne fais pas de bruit…" },
  { id: "song",    label: "Chanson",      raw: "♪ Joyeux anniversaire, mon ami ♪" },
  { id: "sound",   label: "Bruitage",     raw: "[Rires]\nOn recommence ?" },
  { id: "talk",    label: "Dialogue",     raw: "- MARIE : Tu viens avec nous ?\n- PAUL : NON, JAMAIS !" },
];
const _CVS_SUB_COLORS = [
  ["#ffffff", "Blanc"], ["#fff4d6", "Crème"], ["#ffe14d", "Jaune"], ["#7fdcff", "Cyan"],
  ["#8cf5a8", "Vert"], ["#ff9ff3", "Rose"], ["#ffb86b", "Orange"], ["#c5b3ff", "Lilas"],
];
const _CVS_SUB_DARKS = [
  ["#000000", "Noir"], ["#1c1c1c", "Anthracite"], ["#0b1a33", "Bleu nuit"], ["#2b0f2e", "Prune"],
  ["#ffffff", "Blanc"], ["#ffe14d", "Jaune"],
];
function _cvsSubSchema() {
  const voiceOk = !!(window.CvSubs && CvSubs.voice.supported && (typeof HTMLMediaElement !== "undefined")
    && typeof HTMLMediaElement.prototype.captureStream === "function" && !/firefox/i.test(navigator.userAgent));
  const pct = v => v + " %";
  return [
    { title: "Général", items: [
      { k: "_auto", type: "seg", label: "Sous-titres automatiques", desc: "Si VO : seulement quand la vidéo n'est pas dans ta langue. Les couper pendant une vidéo remet « Jamais ».",
        opts: [["off", "Jamais"], ["smart", "Si VO"], ["always", "Toujours"]] },
      { k: "lang", type: "select", label: "Langue préférée", desc: "Choisie en priorité quand plusieurs pistes existent.",
        opts: [["fr", "Français"], ["en", "Anglais"], ["any", "Peu importe"]] },
      { k: "sdh", type: "seg", label: "Pour sourds et malentendants", desc: "Pistes SDH, avec les descriptions des sons.",
        opts: [["auto", "Auto"], ["prefer", "Les préférer"], ["avoid", "Les éviter"]] },
      { k: "forced", type: "switch", on: "on", off: "off", label: "Passages en langue étrangère", desc: "Sous-titres coupés : affiche quand même les dialogues étrangers (pistes « forcées »). Seulement si les sous-titres automatiques ne sont pas sur « Jamais ».",
        show: () => _cvAutoSubsMode() !== "off" },
    ]},
    { title: "Texte", items: [
      { k: "font", type: "select", label: "Police", opts: [["default", "Par défaut"], ["sans", "Sans empattement"], ["rounded", "Arrondie"],
        ["serif", "Avec empattements"], ["mono", "Machine à écrire"], ["casual", "Manuscrite"], ["smallcaps", "Petites capitales"]] },
      { k: "scale", type: "range", label: "Taille", min: 50, max: 200, step: 5, fmt: pct,
        presets: [[80, "S"], [100, "M"], [120, "L"], [150, "XL"]] },
      { k: "weight", type: "seg", label: "Graisse", opts: [["normal", "Normale"], ["semibold", "Demi-grasse"], ["bold", "Grasse"]] },
      { k: "color", type: "color", label: "Couleur", swatches: _CVS_SUB_COLORS },
      { k: "textOpacity", type: "seg", label: "Opacité du texte", opts: [[100, "100 %"], [75, "75 %"], [50, "50 %"]] },
      { k: "lineHeight", type: "seg", label: "Interligne", opts: [["tight", "Serré"], ["normal", "Normal"], ["loose", "Aéré"]] },
      { k: "caps", type: "switch", on: "on", off: "off", label: "Tout en majuscules" },
      { k: "italics", type: "switch", on: "on", off: "off", label: "Italiques d'origine", desc: "Voix off, téléphone, pensées : comme dans le fichier." },
    ]},
    { title: "Contour", items: [
      { k: "edge", type: "seg", label: "Style", opts: [["none", "Aucun"], ["outline", "Fin"], ["outline-thick", "Épais"], ["shadow", "Ombre"],
        ["raised", "Relief"], ["depressed", "Creux"], ["glow", "Halo"]] },
      { k: "edgeColor", type: "color", label: "Couleur du contour", swatches: _CVS_SUB_DARKS, show: s => s.edge !== "none" },
    ]},
    { title: "Fond", items: [
      { k: "bgStyle", type: "seg", label: "Fond derrière le texte", desc: "Par ligne : une boîte par ligne. Bloc : une seule boîte. Bandeau : toute la largeur.",
        opts: [["none", "Aucun"], ["line", "Par ligne"], ["box", "Bloc"], ["band", "Bandeau"]] },
      { k: "bgColor", type: "color", label: "Couleur du fond", swatches: _CVS_SUB_DARKS, show: s => s.bgStyle !== "none" },
      { k: "bgOpacity", type: "range", label: "Opacité du fond", min: 10, max: 100, step: 5, fmt: pct, show: s => s.bgStyle !== "none" },
      { k: "bgRadius", type: "switch", on: "on", off: "off", label: "Coins arrondis", show: s => s.bgStyle === "line" || s.bgStyle === "box" },
    ]},
    { title: "Position", items: [
      { k: "pos", type: "seg", label: "Emplacement", opts: [["bottom", "En bas"], ["top", "En haut"]] },
      { k: "vOffset", type: "range", label: "Hauteur", min: 0, max: 25, step: 1, fmt: v => (+v ? "+" + v + " %" : "Normale") },
      { k: "align", type: "seg", label: "Alignement", opts: [["left", "Gauche"], ["center", "Centre"], ["right", "Droite"]] },
      { k: "width", type: "seg", label: "Largeur des lignes", opts: [["narrow", "Étroite"], ["normal", "Normale"], ["wide", "Large"]] },
    ]},
    { title: "Sous-titres dynamiques", desc: "Une emphase légère accompagne les cris et chuchotements. La couleur, l’opacité et la police du texte parlé restent celles que tu as choisies.", items: [
      { k: "dyn", type: "switch", on: "on", off: "off", label: "Activer les sous-titres dynamiques" },
      { k: "dynIntensity", type: "seg", label: "Intensité", opts: [["subtle", "Subtile"], ["normal", "Normale"], ["strong", "Forte"]], show: s => s.dyn === "on" },
      { k: "dynAnim", type: "switch", on: "on", off: "off", label: "Animations", desc: "Mouvements discrets, sans faire disparaître ni assombrir les dialogues.", show: s => s.dyn === "on" },
      { k: "animStyle", type: "seg", label: "Style d’animation", opts: [["adaptive", "Adaptatif"], ["cinema", "Cinéma"], ["slide", "Glissé"], ["pulse", "Impulsion"]], show: s => s.dyn === "on" && s.dynAnim === "on" },
      { k: "animDuration", type: "range", label: "Durée de l’entrée", min: 120, max: 600, step: 20, fmt: v => v + " ms", show: s => s.dyn === "on" && s.dynAnim === "on" },
      { k: "songMotion", type: "switch", on: "on", off: "off", label: "Balancement léger des chansons", show: s => s.dyn === "on" && s.dynAnim === "on" },
      { k: "dynSource", type: "seg", label: "Détection", show: s => s.dyn === "on",
        desc: voiceOk ? "Le texte repère les indications de jeu. La voix peut confirmer un cri soutenu après calibration ; un pic sonore isolé ne suffit pas. Le son de la vidéo reste inchangé."
                      : "La détection par la voix demande Chrome ou Edge ; ici, le texte seul est utilisé.",
        opts: voiceOk ? [["text", "Texte"], ["voice", "Texte + voix"]] : [["text", "Texte"]] },
    ]},
    { title: "Descriptions et personnages", items: [
      { k: "sound", type: "seg", label: "Descriptions sonores", desc: "[Rires], (musique), [en criant]…", opts: [["normal", "Normales"], ["dim", "Estompées"], ["hide", "Masquées"]] },
      { k: "speakers", type: "switch", on: "on", off: "off", label: "Noms des personnages en couleur", desc: "« MARIE : … » dans les sous-titres pour malentendants." },
    ]},
    { title: "Synchronisation", items: [
      { type: "info", label: "Sous-titres en avance ou en retard ?", desc: "Pendant la lecture : touches G (plus tôt) et H (plus tard), par pas de 0,1 s, ou Audio et sous-titres › Apparence › Synchronisation." },
    ]},
  ];
}
/* Les petits menus déroulants deviennent des boutons : tous les choix sont visibles, un clic
   suffit. Le <select> reste là (masqué) et garde toute la logique « change ». */
function _cvsSegmentSelects() {
  if (document.documentElement.classList.contains("tv")) return;   // télécommande : menus d'origine
  const panels = '#view-settings :is([data-set-id="appearance"], [data-set-id="playback"])';
  document.querySelectorAll(panels + " .cv-setting .cv-select > select").forEach(select => {
    if (select.dataset.seg || select.options.length > 4) return;
    select.dataset.seg = "1";
    const wrap = select.parentElement, seg = document.createElement("span");
    seg.className = "sxc-seg"; seg.setAttribute("role", "radiogroup");
    const title = select.closest(".cv-setting").querySelector(".cv-setting__title");
    if (title) seg.setAttribute("aria-label", title.textContent.trim());
    [...select.options].forEach(option => {
      const button = document.createElement("button");
      button.type = "button"; button.setAttribute("role", "radio"); button.dataset.v = option.value;
      button.textContent = option.dataset.short || option.textContent.trim();
      seg.append(button);
    });
    const sync = () => seg.querySelectorAll("button").forEach(button => {
      const on = button.dataset.v === select.value;
      button.setAttribute("aria-checked", String(on)); button.tabIndex = on ? 0 : -1;
    });
    const pick = button => {
      if (select.value === button.dataset.v) return;
      select.value = button.dataset.v; select.dispatchEvent(new Event("change", { bubbles: true })); sync();
    };
    seg.addEventListener("click", e => { const b = e.target.closest("button"); if (b) { e.preventDefault(); pick(b); } });
    seg.addEventListener("keydown", e => {
      const step = e.key === "ArrowRight" ? 1 : e.key === "ArrowLeft" ? -1 : 0;
      const items = [...seg.children], i = items.indexOf(document.activeElement);
      if (!step || i < 0) return;
      e.preventDefault(); e.stopPropagation();
      const next = items[(i + step + items.length) % items.length]; next.focus(); pick(next);
    });
    select.addEventListener("change", sync);
    wrap.hidden = true; wrap.after(seg); sync();
  });
}
function _cvsBuildSubs() {
  const form = $("set-sub-form");
  if (!form || !window.CvSubs) return;
  let uid = 0;
  const id = () => "sub-f-" + (++uid);
  const S = () => CvSubs.get();
  const esc2 = v => esc(String(v));
  const autoOn = () => { try { const v = localStorage.getItem("cv_auto_subs"); if (v === "1" || v === "0") return v === "1"; } catch (_) {} return !!_Settings.subAutoEnable; };

  function rowHtml(it, s) {
    const hid = it.show && !it.show(s) ? " hidden" : "";
    const desc = it.desc ? `<span class="cv-setting__desc">${esc2(it.desc)}</span>` : "";
    const lid = id();
    if (it.type === "info") {
      return `<div class="cv-setting"><span class="cv-setting__text"><span class="cv-setting__title">${esc2(it.label)}</span>${desc}</span></div>`;
    }
    if (it.type === "switch") {
      const on = it.k === "_auto" ? autoOn() : s[it.k] === it.on;
      return `<label class="cv-setting" data-k="${it.k}"${hid} for="${lid}"><span class="cv-setting__text"><span class="cv-setting__title">${esc2(it.label)}</span>${desc}</span>
        <input type="checkbox" role="switch" class="cv-switch" id="${lid}" data-k="${it.k}"${on ? " checked" : ""} /></label>`;
    }
    if (it.type === "select") {
      return `<label class="cv-setting" data-k="${it.k}"${hid} for="${lid}"><span class="cv-setting__text"><span class="cv-setting__title">${esc2(it.label)}</span>${desc}</span>
        <span class="cv-select"><select id="${lid}" data-k="${it.k}">${it.opts.map(([v, l]) => `<option value="${esc2(v)}"${String(s[it.k]) === String(v) ? " selected" : ""}>${esc2(l)}</option>`).join("")}</select></span></label>`;
    }
    if (it.type === "seg") {
      const curV = it.k === "_auto" ? _cvAutoSubsMode() : s[it.k];
      return `<div class="cv-setting cv-setting--stack" data-k="${it.k}"${hid}><span class="cv-setting__text"><span class="cv-setting__title" id="${lid}">${esc2(it.label)}</span>${desc}</span>
        <div class="cv-seg cvs-seg-wrap" role="radiogroup" aria-labelledby="${lid}">${it.opts.map(([v, l]) => {
          const on = String(curV) === String(v);
          return `<button type="button" class="cv-seg__item${on ? " active" : ""}" role="radio" aria-checked="${on}" tabindex="${on ? 0 : -1}" data-k="${it.k}" data-v="${esc2(v)}">${esc2(l)}</button>`;
        }).join("")}</div></div>`;
    }
    if (it.type === "range") {
      const v = s[it.k];
      return `<div class="cv-setting" data-k="${it.k}"${hid}><span class="cv-setting__text"><label class="cv-setting__title" for="${lid}">${esc2(it.label)}</label>${desc}</span>
        <span class="cv-setting__control cvs-range cvs-range--wide">
          ${it.presets ? `<span class="cvs-presets">${it.presets.map(([pv, pl]) => `<button type="button" class="cvs-preset${+pv === +v ? " active" : ""}" data-k="${it.k}" data-v="${pv}" aria-label="${esc2(it.label)} ${esc2(pl)}">${esc2(pl)}</button>`).join("")}</span>` : ""}
          <input type="range" id="${lid}" class="cv-slider" data-k="${it.k}" min="${it.min}" max="${it.max}" step="${it.step}" value="${v}" />
          <span class="cvs-range__val cv-tnum" data-val="${it.k}">${esc2(it.fmt ? it.fmt(v) : v)}</span></span></div>`;
    }
    if (it.type === "color") {
      const cur = String(s[it.k]).toLowerCase();
      const known = it.swatches.some(([c]) => c === cur);
      return `<div class="cv-setting cv-setting--stack" data-k="${it.k}"${hid}><span class="cv-setting__text"><span class="cv-setting__title" id="${lid}">${esc2(it.label)}</span>${desc}</span>
        <div class="cv-setting__control cvs-swatches" role="radiogroup" aria-labelledby="${lid}">${it.swatches.map(([c, n]) => {
          const on = c === cur;
          return `<button type="button" class="cvs-swatch${on ? " active" : ""}" role="radio" aria-checked="${on}" tabindex="${on ? 0 : -1}" data-k="${it.k}" data-v="${c}" title="${esc2(n)}" aria-label="${esc2(n)}" style="--swatch:${c}"></button>`;
        }).join("")}
          <label class="accent-custom${known ? "" : " active"}" title="Couleur personnalisée"><input type="color" data-k="${it.k}" value="${esc2(cur)}" aria-label="${esc2(it.label)} personnalisée" /><span>Autre</span></label>
        </div></div>`;
    }
    return "";
  }
  // Seuls « Général » et « Texte » sont ouverts au départ : le reste se déplie au besoin.
  const openGroups = new Set(["Général", "Texte"]);
  function build() {
    const s = S();
    form.innerHTML = _cvsSubSchema().map(g => `<details class="cvs-sub-group sxc-card" data-g="${esc2(g.title)}"${openGroups.has(g.title) ? " open" : ""}>
        <summary class="cvs-subhead">${esc2(g.title)}</summary><div class="sxc-body">${g.desc ? `<p class="cvs-sub-group__desc">${esc2(g.desc)}</p>` : ""}
        ${g.items.map(it => rowHtml(it, s)).join("")}</div></details>`).join("") +
      `<div class="cvs-actions"><button type="button" class="cv-btn cv-btn--secondary" id="set-sub-reset">Réinitialiser les sous-titres</button></div>`;
    form.querySelectorAll(".cv-slider").forEach(paintRange);
  }
  function paintRange(r) { const f = (+r.value - +r.min) / ((+r.max - +r.min) || 1); r.style.setProperty("--p", f.toFixed(3)); }
  // Visibilité des réglages dépendants (fond, contour, dynamiques…) et états actifs
  function sync() {
    const s = S();
    const flat = _cvsSubSchema().flatMap(g => g.items);
    form.querySelectorAll("[data-k].cv-setting").forEach(row => {
      const it = flat.find(x => x.k === row.dataset.k);
      if (it && it.show) row.hidden = !it.show(s);
    });
    form.querySelectorAll(".cv-seg__item[data-k], .cvs-swatch[data-k], .cvs-preset[data-k]").forEach(b => {
      const cur = b.dataset.k === "_auto" ? _cvAutoSubsMode() : s[b.dataset.k];
      const on = String(cur).toLowerCase() === String(b.dataset.v).toLowerCase();
      b.classList.toggle("active", on);
      if (b.getAttribute("role") === "radio") { b.setAttribute("aria-checked", on ? "true" : "false"); b.tabIndex = on ? 0 : -1; }
    });
    form.querySelectorAll(".cvs-swatches").forEach(g => {
      const k = g.querySelector("[data-k]") && g.querySelector("[data-k]").dataset.k;
      const cust = g.querySelector(".accent-custom");
      if (k && cust) cust.classList.toggle("active", !g.querySelector(".cvs-swatch.active"));
    });
    form.querySelectorAll("input[data-k],select[data-k]").forEach(input => {
      const it = flat.find(x => x.k === input.dataset.k);
      if (!it) return;
      if (input.type === "checkbox") input.checked = s[it.k] === it.on;
      else if (input.dataset.k in s) input.value = s[it.k];
      if (input.type === "range") {
        paintRange(input);
        const label = form.querySelector(`[data-val="${it.k}"]`);
        if (label) label.textContent = it.fmt ? it.fmt(s[it.k]) : s[it.k];
      }
    });
  }
  function put(k, v) {
    if (k === "_auto") {
      const m = (v === "smart" || v === "always") ? v : "off";
      _Settings.subAutoMode = m; _Settings.subAutoEnable = m === "always";
      try { localStorage.setItem("cv_auto_subs3", m); localStorage.setItem("cv_auto_subs2", m); } catch (_) {}
      _saveAppSettings(); _syncPlayerPrefs("subs");
      sync();                          // pas d'événement cv:subs pour ce réglage-là
      return;
    }
    CvSubs.set({ [k]: v });
  }
  build();
  form.addEventListener("toggle", e => {
    const group = e.target.dataset?.g;
    if (!group) return;
    if (e.target.open) openGroups.add(group); else openGroups.delete(group);
  }, true);

  form.addEventListener("click", e => {
    const b = e.target.closest(".cv-seg__item[data-k], .cvs-swatch[data-k], .cvs-preset[data-k]");
    if (b) { put(b.dataset.k, b.dataset.v); return; }
    if (e.target.closest("#set-sub-reset")) {
      CvSubs.reset();
      build();
      toast("Sous-titres remis par défaut");
    }
  });
  form.addEventListener("change", e => {
    const t = e.target;
    if (!t.dataset || !t.dataset.k) return;
    const flat = _cvsSubSchema().flatMap(g => g.items);
    const it = flat.find(x => x.k === t.dataset.k);
    if (t.type === "checkbox") put(t.dataset.k, it && it.on ? (t.checked ? it.on : it.off) : t.checked);
    else if (t.tagName === "SELECT" || t.type === "color") put(t.dataset.k, t.value);
  });
  form.addEventListener("input", e => {
    const t = e.target;
    if (t.type !== "range" || !t.dataset.k) return;
    paintRange(t);
    const it = _cvsSubSchema().flatMap(g => g.items).find(x => x.k === t.dataset.k);
    const lab = form.querySelector(`[data-val="${t.dataset.k}"]`);
    if (lab) lab.textContent = it && it.fmt ? it.fmt(t.value) : t.value;
    put(t.dataset.k, +t.value);
  });
  // Radiogroupes : ←/→ passent à l'option voisine et la sélectionnent
  form.addEventListener("keydown", e => {
    if (!["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"].includes(e.key)) return;
    const g = e.target.closest("[role='radiogroup']");
    if (!g) return;
    const items = [...g.querySelectorAll("[role='radio']")]; const i = items.indexOf(document.activeElement); if (i < 0) return;
    e.preventDefault();
    const n = items[(i + ((e.key === "ArrowLeft" || e.key === "ArrowUp") ? -1 : 1) + items.length) % items.length];
    n.focus(); n.click();
  });

  // ── Aperçu : même moteur que le lecteur, démonstration automatique ──
  const ovl = $("set-sub-prev-ovl"), txt = $("set-sub-prev-text"), img = $("set-sub-preview-img"), chips = $("set-sub-samples");
  const cues = CvSubs.prepare(_CVS_SUB_SAMPLES.map(x => ({ start: 0, end: 1, raw: x.raw, text: CvSubs.cleanText(x.raw) })));
  let cur = 0, demo = false, timer = 0;
  if (chips) {
    chips.innerHTML = [["demo", "Démo"], ..._CVS_SUB_SAMPLES.map(x => [x.id, x.label])].map(([v, l], i) =>
      `<button type="button" class="cv-seg__item" role="radio" data-sample="${v}" aria-checked="${v === 'normal'}" tabindex="${v === 'normal' ? 0 : -1}">${esc2(l)}</button>`).join("");
    chips.addEventListener("click", e => {
      const b = e.target.closest("[data-sample]"); if (!b) return;
      if (b.dataset.sample === "demo") { demo = true; show(cur + 1); }
      else { demo = false; show(_CVS_SUB_SAMPLES.findIndex(x => x.id === b.dataset.sample)); }
      paintChips();
    });
    chips.addEventListener("keydown", e => {
      if (!["ArrowLeft", "ArrowRight"].includes(e.key)) return;
      const items = [...chips.querySelectorAll("[data-sample]")]; const i = items.indexOf(document.activeElement); if (i < 0) return;
      e.preventDefault(); const n = items[(i + (e.key === "ArrowLeft" ? -1 : 1) + items.length) % items.length]; n.focus(); n.click();
    });
  }
  function paintChips() {
    if (!chips) return;
    const act = demo ? "demo" : _CVS_SUB_SAMPLES[cur].id;
    chips.querySelectorAll("[data-sample]").forEach(b => {
      const on = b.dataset.sample === act;
      b.classList.toggle("active", on); b.setAttribute("aria-checked", on ? "true" : "false"); b.tabIndex = on ? 0 : -1;
    });
  }
  function show(i) {
    cur = ((i % cues.length) + cues.length) % cues.length;
    CvSubs.render(txt, [cues[cur]], CvSubs.get(), { preview: true });
    const label = $("set-sub-preview-label");
    if (label) label.textContent = _CVS_SUB_SAMPLES[cur].label + (demo ? " · Démo" : "");
  }
  function paint() {
    if (!ovl) return;
    CvSubs.applyStyle(ovl, CvSubs.get());
    ovl.classList.add("is-preview");
    if (img && !img.dataset.set) {
      const pool = (App.movies || []).filter(m => m.backdrop_path);
      const m = pool[Math.floor(Math.random() * Math.max(1, pool.length))];
      if (m) { img.style.backgroundImage = `url("${API.imageUrl(m.backdrop_path, "w1280")}")`; img.dataset.set = "1"; }
    }
    show(cur);
  }
  _cvsSubPreview = paint;
  paint(); paintChips();
  // Démo : un exemple toutes les 2,8 s, seulement quand le panneau est visible
  timer = setInterval(() => {
    if (!demo || !txt || !txt.isConnected || txt.offsetParent === null || document.hidden) return;
    show(cur + 1);
  }, 2800);
  window.addEventListener("cv:subs", () => { sync(); paint(); });
}

var _cvsSubPreview = null;          // aperçu des sous-titres (posé par initSettingsPage)
var _cvsSetAdminPanels = new Set(["library", "access", "storage", "system", "health", "reanalyse", "logs", "data"]);
function _cvsShowSetPanel(id, focusPanel) {
  if (_cvsSetAdminPanels.has(id) && !_isAdminUser()) id = "appearance";
  if (!document.querySelector(`.cvs-set-panel[data-set-id="${id}"]`)) id = "appearance";
  const sectionChanged = _cvsSetPanelId !== id;
  const animateSection = sectionChanged && _cvsSetPanelId !== null;
  _cvsSetPanelId = id;
  document.querySelectorAll(".cvs-set-panel").forEach(panel => {
    const selected = panel.dataset.setId === id;
    panel.hidden = !selected;
    panel.classList.toggle("is-entering", selected && animateSection);
  });
  document.querySelectorAll("#set-nav .cvs-set-nav__item").forEach(b => {
    const on = b.dataset.setPanel === id;
    b.classList.toggle("active", on);
    if (on) b.setAttribute("aria-current", "true"); else b.removeAttribute("aria-current");
  });
  const adminPanel = _cvsSetAdminPanels.has(id);
  if (adminPanel) _cvsAdmPanelId = id; else _cvsPrefPanelId = id;
  try { localStorage.setItem(adminPanel ? "cv_adm_panel" : "cv_set_panel", id); } catch (_) {}
  // Chargements paresseux des rubriques admin (jamais pour un compte famille)
  if (_isAdminUser()) {
    if (id === "storage") loadStorageInfo();
    if (id === "access") window.CvLibraries?.loadAdminPanel();
    if (id === "system") { loadSystemInfo(); loadWhisperStatus(); }
    if (id === "library") loadLibStats();
    if (id === "health") initAdminPanel();
  }
  if (id === "logs" && _isAdminUser()) startAdminLogs(); else stopAdminLogs();
  if (id === "subtitles" && typeof _cvsSubPreview === "function") _cvsSubPreview();
  if (typeof _cvsMusicSettingsPreview === "function") _cvsMusicSettingsPreview();
  if (id === "music" && !window.CvMusicVisuals.ready)
    window.CvMusicVisuals.load().then(ok => { if (ok && _cvsSetPanelId === "music") _cvsMusicSettingsPreview?.(); });
  if (sectionChanged) {
    const view = $("view-settings");
    if (view?.classList.contains("active")) view.scrollTop = 0;
  }
  // Keep the active item visible without scrolling its ancestor settings page.
  const nav = $("set-nav");
  const active = nav?.querySelector(".cvs-set-nav__item.active");
  if (active && nav.clientWidth) {
    const navBox = nav.getBoundingClientRect();
    const itemBox = active.getBoundingClientRect();
    const left = navBox.left + nav.clientLeft;
    const top = navBox.top + nav.clientTop;
    nav.scrollLeft += Math.min(0, itemBox.left - left) + Math.max(0, itemBox.right - left - nav.clientWidth);
    nav.scrollTop += Math.min(0, itemBox.top - top) + Math.max(0, itemBox.bottom - top - nav.clientHeight);
  }
  if (focusPanel) { const h = document.querySelector(`.cvs-set-panel[data-set-id="${id}"] .cv-group__title`); if (h) { h.tabIndex = -1; h.focus({ preventScroll: true }); } }
}

document.addEventListener("cv:library-change", event => {
  if (!event.detail?.domains?.includes("movies")) return;
  API._streamChecks?.clear();
  if (_movieDetailFp && $("detail-overlay")?.classList.contains("visible") && $("detail-unavail")?.hidden)
    _cvMovieAvailability({}, _movieDetailFp, _movieDetailSeq);
  if (App.view === "admin" && $("sx-admin-card")?.hidden === false) initAdminPanel().catch(() => {});
});

async function initAdminPanel() {
  const card = $("sx-admin-card");
  if (!card || !_isAdminUser()) return;
  // Réservé admin : library-health renvoie 403 sinon.
  const sum = $("adm-health-sum");
  if (sum && !_admHealth) sum.innerHTML = cvsSkeleton("list", 3);
  let health;
  try { health = await API.adminLibraryHealth(); }
  catch (e) {
    if (sum) cvsStateInto(sum, { kind: "error", title: "Santé indisponible", text: "Le serveur n'a pas répondu.", action: "Réessayer", admin: String(e && e.message || e) }, () => initAdminPanel());
    return;
  }
  if (!health || health.error) return;
  renderAdminHealth(health);
  if (_admInited) return;
  _admInited = true;
  initReanalyse();
  // Filtres de niveau des journaux (segments, sélection unique)
  document.querySelectorAll("#adm-logs .sx-adm-lvl").forEach(b => b.addEventListener("click", () => {
    document.querySelectorAll("#adm-logs .sx-adm-lvl").forEach(x => {
      x.classList.toggle("active", x === b); x.setAttribute("aria-checked", x === b ? "true" : "false");
    });
    _admLogLevel = b.dataset.lvl; _admLogSince = 0; $("adm-log-out").textContent = "";
  }));
  const pb = $("adm-log-pause");
  if (pb) pb.addEventListener("click", () => {
    _admLogPaused = !_admLogPaused;
    pb.textContent = _admLogPaused ? "Reprendre" : "Pause";
    pb.setAttribute("aria-pressed", _admLogPaused ? "true" : "false");
  });
}

/* ══ Réanalyse complète (films / séries / musique) ══════════════════════════
   Le scan normal ne DÉCOUVRE que les nouveaux fichiers. La réanalyse répare
   l'existant : fiches au chemin mort après un renommage (« indisponible »),
   doublons que ce renommage a créés, fiches non reconnues. On SIMULE d'abord,
   « Appliquer » ne s'active qu'une fois le bilan affiché. */
let _raPoll = null, _raDrySeen = false;

function _raKinds() {
  return [...document.querySelectorAll(".ra-kind:checked")].map(c => c.value);
}

function _raRenderReport(rep) {
  const box = $("ra-report");
  if (!rep) { box.innerHTML = ""; return; }
  const L = (lab, v) => v ? `<div class="cvs-kv"><span class="cvs-kv__k">${lab}</span><span class="cvs-kv__v cv-tnum">${v}</span></div>` : "";
  const sec = (titre, d) => {
    if (!d || !Object.keys(d).length) return "";
    return `<h3 class="cvs-subhead">${esc(titre)}</h3>`
      + L("Fichiers sur le disque",        d.sur_disque)
      + L("Fiches en base",                d.en_base)
      + L("Doublons de renommage fusionnés", d.fusionnes)
      + L("Progressions récupérées",       d.progressions_recuperees)
      + L("Fiches ré-affichées",           d.reaffiches)
      + L("Fiches masquées (fichier parti)", d.masques)
      + L("Fiches masquées (fichier ILLISIBLE)", d.illisibles_masques)
      + L("Fiches re-reconnues (TMDB)",    d.rematchs)
      + L("Toujours non reconnues",        d.rematchs_echoues)
      + L("Pistes en base",                d.pistes_en_base)
      + L("Pistes masquées",               d.pistes_masquees)
      + L("Pistes ré-affichées",           d.pistes_reaffichees)
      + L("Clips en base",                 d.clips_en_base)
      + L("Clips masqués",                 d.clips_masques)
      + ((d.racines_ignorees && d.racines_ignorees.length)
          ? `<p class="cvs-note cvs-note--warning">Racine(s) ignorée(s), disque non monté : ${esc(d.racines_ignorees.join(", "))}</p>` : "")
      + ((d.racines_illisibles && d.racines_illisibles.length)
          ? d.racines_illisibles.map(x =>
              `<p class="cvs-note cvs-note--danger"><strong>${esc(x.racine)}</strong> : les fichiers sont listés mais leurs <strong>données ne se lisent pas</strong> (${x.testes}/${x.testes} testés en échec), ${x.fiches} fiche(s) injouable(s). Disque défaillant, plein ou déconnecté : à vérifier sur le NAS.</p>`).join("")
          : "");
  };
  let html = "";
  if (rep.dry_run) html += `<p class="cvs-note cvs-note--info">Simulation : rien n'a été modifié.</p>`;
  if (rep.sauvegarde) html += `<p class="cvs-note cvs-note--success">Bases sauvegardées dans ${esc(rep.sauvegarde)}</p>`;
  html += sec("Films", rep.films) + sec("Séries", rep.series);
  // Fausses séries = FILMS rangés par année (films1\2014\…) pris pour des épisodes
  // d'une série « 2014 » : visibles dès la simulation, pour décider avant d'appliquer.
  const fs = rep.series && rep.series.fausses_series;
  if (fs && (fs.episodes || fs.series_supprimees)) {
    const racines = Object.entries(fs.par_racine || {}).map(([r, n]) => `${r || "?"} : ${n}`).join(", ");
    html += `<h3 class="cvs-subhead">Fausses séries (films pris pour des épisodes)</h3>`
      + L(rep.dry_run ? "Épisodes fantômes à retirer" : "Épisodes fantômes retirés", +fs.episodes || 0)
      + L(rep.dry_run ? "Fiches série à supprimer" : "Fiches série supprimées", +fs.series_supprimees || 0)
      + L("Données utilisateur rapatriées vers le film", +fs.donnees_rapatriees || 0)
      + (racines ? `<p class="cvs-note">Par racine : ${esc(racines)}</p>` : "")
      + ((fs.exemples && fs.exemples.length)
          ? `<ul class="cvs-bullets">${fs.exemples.slice(0, 5).map(e =>
              `<li><strong>${esc(e.serie)}</strong> — ${esc(String(e.fichier || "").split(/[\\/]/).pop())}</li>`).join("")}</ul>` : "");
  }
  // Analyses d'intro / générique (segments.db) restées sur un ANCIEN chemin après une
  // renumérotation des partages, recollées au vrai fichier.
  const sg = rep.series && rep.series.segments;
  if (sg && (sg.orphelins || sg.recolles_chemin_relatif || sg.recolles_nom_taille)) {
    html += `<h3 class="cvs-subhead">Intro et générique (analyses)</h3>`
      + L("Analyses sur un ancien chemin", +sg.orphelins || 0)
      + L(rep.dry_run ? "À recoller (chemin relatif)" : "Recollées (chemin relatif)", +sg.recolles_chemin_relatif || 0)
      + L(rep.dry_run ? "À recoller (nom + taille)" : "Recollées (nom + taille)", +sg.recolles_nom_taille || 0)
      + L("Sans correspondance", +sg.sans_correspondance || 0)
      + L("Purgées", +sg.purges || 0);
  }
  html += sec("Musique", rep.musique);
  const ex = [].concat(rep.films?.exemples || [], rep.series?.exemples || []).slice(0, 10);
  if (ex.length) {
    html += `<h3 class="cvs-subhead">Exemples</h3><ul class="cvs-bullets">`;
    ex.forEach(e => {
      if (e.rematch) html += `<li>reconnu : <strong>${esc(e.titre)}</strong> — ${esc(e.rematch)}</li>`;
      else html += `<li><strong>${esc(e.titre)}</strong> — fusion de « ${esc(e.fantome)} » vers « ${esc(e.garde)} »${e.donnees_recuperees ? ` (${e.donnees_recuperees} donnée(s) récupérée(s))` : ""}</li>`;
    });
    html += `</ul>`;
  }
  if (rep.erreurs && rep.erreurs.length)
    html += `<p class="cvs-note cvs-note--danger">Erreurs : ${esc(rep.erreurs.join(" | "))}</p>`;
  box.innerHTML = html;
}

async function _raStart(dry) {
  const kinds = _raKinds();
  if (!kinds.length) { $("ra-status").textContent = "Coche au moins une catégorie."; return; }
  if (!dry && !(await CvDialog.confirm({
    title: "Appliquer la réanalyse ?",
    body: "Les fiches en double créées par un renommage seront fusionnées (progression et favoris conservés). Une sauvegarde des bases est faite avant.",
    confirmLabel: "Appliquer",
  }))) return;
  $("ra-dry").disabled = true; $("ra-run").disabled = true;
  $("ra-report").innerHTML = "";
  $("ra-status").textContent = "Démarrage…";
  let r;
  try {
    r = await API.adminDeepRescan(kinds, dry, !!($("ra-readable") || {}).checked);
  } catch (e) { $("ra-status").textContent = "Erreur : " + e; $("ra-dry").disabled = false; return; }
  if (!r || !r.ok) {
    $("ra-status").textContent = (r && r.msg) || "Impossible de démarrer.";
    $("ra-dry").disabled = false; return;
  }
  clearInterval(_raPoll);
  _raPoll = setInterval(async () => {
    let st;
    try { st = await API.adminDeepRescanStatus(); } catch (_) { return; }
    $("ra-status").textContent = st.running
      ? `En cours — ${st.phase}${st.detail ? " · " + st.detail : ""}`
      : (st.error ? "Erreur : " + st.error : "Terminé.");
    if (st.running) return;
    clearInterval(_raPoll); _raPoll = null;
    _raRenderReport(st.report);
    $("ra-dry").disabled = false;
    if (st.dry && st.report && !st.error) { _raDrySeen = true; $("ra-run").disabled = false; }
    if (!st.dry) { _raDrySeen = false; $("ra-run").disabled = true; loadMovies && loadMovies(); }
  }, 1000);
}

let _raInited = false;
function initReanalyse() {
  if (_raInited) return;
  _raInited = true;
  const d = $("ra-dry"), r = $("ra-run");
  if (d) d.addEventListener("click", () => _raStart(true));
  if (r) r.addEventListener("click", () => _raStart(false));
}

/* ══ Presse-papiers ═════════════════════════════════════════════════════════
   navigator.clipboard n'existe qu'en « contexte sûr » (https, localhost) : sur le
   réseau local en http://192.168…, repli textarea + execCommand("copy"), exécuté
   PENDANT le clic (jamais après un await, sinon le navigateur refuse). */
function cvCopyText(text) {
  text = String(text == null ? "" : text);
  const fallback = () => {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.setAttribute("aria-hidden", "true");
    ta.className = "cv-copy-buffer";
    document.body.appendChild(ta);
    const sel = document.getSelection();
    const prev = sel && sel.rangeCount ? sel.getRangeAt(0) : null;
    const active = document.activeElement;
    ta.select();
    try { ta.setSelectionRange(0, text.length); } catch (_) {}
    let ok = false;
    try { ok = document.execCommand("copy"); } catch (_) { ok = false; }
    ta.remove();
    if (prev && sel) { sel.removeAllRanges(); sel.addRange(prev); }
    if (active && active.focus) { try { active.focus({ preventScroll: true }); } catch (_) {} }
    return ok;
  };
  if (navigator.clipboard && window.isSecureContext) {
    return navigator.clipboard.writeText(text).then(() => true, () => fallback());
  }
  return Promise.resolve(fallback());
}

/* ══ Santé de la bibliothèque (admin) ═══════════════════════════════════════
   Demande du 29/09 : « voir dans quel dossier est chaque film non associé, les
   disparus et les doublons, et où ils sont / étaient, sur quel disque — complet ».
   Données : /api/admin/library-health (app/core/library_health.py). Pastilles de
   disque (filtre), recherche, onglets ; chaque ligne dit fichier, dossier, partage,
   taille et dates, avec « Copier le chemin ». « Relancer l'association » (simulation,
   puis application des choix cochés) vit dans l'onglet « Non reconnus ». */
let _admHealth = null;
const _hl = { tab: "unmatched", disk: "all", q: "", shown: {}, rm: null, rmPoll: null, rmChoice: new Map() };
const _HL_PAGE = 60;
const _HL_IC = {
  copy:   `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>`,
  folder: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>`,
  disk:   `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14c0 1.7 4 3 9 3s9-1.3 9-3V5"/></svg>`,
  arrow:  `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6"/></svg>`,
};
const _HL_TABS = [["unmatched", "Non reconnus"], ["missing", "Disparus"], ["dups", "Doublons"], ["moved", "Déplacés"], ["lowq", "Basse qualité"]];

function _hlNorm(s) { return String(s || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase(); }
function _hlShareOf(p) {
  const m = String(p || "").replace(/\//g, "\\").match(/^\\\\[^\\]+\\[^\\]+/);
  return m ? m[0].toLowerCase() : "";
}
function _hlDate(ts) {
  if (!ts) return "";
  try { return new Date(ts * 1000).toLocaleDateString(cvI18n.loc("fr-FR"), { day: "numeric", month: "short", year: "numeric" }); } catch (_) { return ""; }
}
function _hlSize(mb) {
  if (mb == null || !(+mb > 0)) return "";
  return +mb >= 1024 ? `${(+mb / 1024).toFixed(1).replace(".", ",")} Go` : `${Math.round(+mb)} Mo`;
}
function _hlStatusPill(st) {
  if (st === "offline") return `<span class="cvs-pill cvs-pill--warning">${_CVS_IC.cloudOff}Hors ligne</span>`;
  if (st === "legacy") return `<span class="cvs-pill hl-pill--legacy">Ancien partage</span>`;
  return "";
}
function _hlSeasons(list) {
  const s = (list || []).filter(x => x > 0);
  if (!s.length) return "";
  if (s.length === 1) return `saison ${s[0]}`;
  const contiguous = s.every((x, i) => !i || x === s[i - 1] + 1);
  return contiguous ? `saisons ${s[0]} à ${s[s.length - 1]}` : `saisons ${s.join(", ")}`;
}
function _hlCopyBtn(path, label) {
  if (!path) return "";
  return `<button type="button" class="cv-iconbtn cv-iconbtn--sm hl-copy" data-copy="${esc(path)}" aria-label="${esc(label || "Copier le chemin")}" title="${esc(label || "Copier le chemin")}">${_HL_IC.copy}</button>`;
}
// Le filtre disque + recherche s'applique à un élément via ses chemins et ses textes.
// « legacy » = tous les ANCIENS partages (ceux qui ne sont plus dans la configuration).
function _hlMatch(paths, texts) {
  if (_hl.disk === "legacy") {
    const conf = new Set(((_admHealth || {}).disks || []).map(d => _hlShareOf(d.share || "")));
    if (!paths.some(p => { const s = _hlShareOf(p); return s && !conf.has(s); })) return false;
  } else if (_hl.disk !== "all" && !paths.some(p => _hlShareOf(p) === _hl.disk)) return false;
  if (!_hl.q) return true;
  const hay = _hlNorm(texts.concat(paths).join(" "));
  return _hl.q.split(/\s+/).filter(Boolean).every(w => hay.includes(w));
}

function _admRenderSummary() {
  const c = (_admHealth && _admHealth.counts) || {};
  const el = $("adm-health-sum");
  if (!el) return;
  const fr = n => (+n || 0).toLocaleString(cvI18n.loc("fr-FR"));
  // Tuiles des problèmes = raccourcis vers l'onglet correspondant (boutons) ; les
  // chiffres de la bibliothèque restent de simples tuiles.
  const tile = (n, l, warn, tab) => tab
    ? `<button type="button" class="cvs-stat hl-stat${warn && +n ? " cvs-stat--warning" : ""}" data-hl-tab="${tab}" aria-label="${fr(n)} ${l} : voir la liste"><span class="cvs-stat__n cv-tnum">${fr(n)}</span><span class="cvs-stat__l">${l}</span></button>`
    : `<div class="cvs-stat"><span class="cvs-stat__n cv-tnum">${fr(n)}</span><span class="cvs-stat__l">${l}</span></div>`;
  el.innerHTML = `<div class="cvs-stats">` +
    tile(c.movies, "films") + tile(c.series, "séries") + tile(c.episodes, "épisodes") +
    tile(c.unmatched, "non reconnus", 1, "unmatched") + tile(c.missing_files, "disparus", 1, "missing") +
    tile(c.duplicates, "films en double", 1, "dups") + tile(c.relocated, "déplacés ou renommés", 0, "moved") +
    `</div>`;
  // Compteur de la rubrique « Santé » dans la navigation des Paramètres
  const nb = $("set-health-count");
  const pb = (+c.unmatched || 0) + (+c.missing_files || 0) + (+c.duplicates || 0);
  if (nb) { nb.textContent = pb ? String(pb) : ""; nb.title = pb ? `${pb} élément(s) à vérifier` : ""; }
}

// Ligne corrigée (« Corriger » → fix-match) : retirée tout de suite, compteur à jour,
// puis la santé est relue en fond.
function _admItemFixed(btn, newName) {
  const row = btn && btn.closest(".hl-row");
  if (row) {
    row.classList.add("is-leaving");
    setTimeout(() => row.remove(), 180);
  }
  if (_admHealth && _admHealth.counts && _admHealth.counts.unmatched > 0) {
    _admHealth.counts.unmatched -= 1;
    _admRenderSummary();
  }
  setTimeout(() => { initAdminPanel().catch(() => {}); }, 1200);
}

function renderAdminHealth(h) {
  _admHealth = h;
  _admRenderSummary();
  const box = $("adm-health-main");
  if (!box) return;
  if (!box.dataset.ready) {
    box.dataset.ready = "1";
    box.innerHTML = `
      <div class="hl-disks" id="hl-disks" role="toolbar" aria-label="Filtrer par disque"></div>
      <div class="hl-tools">
        <label class="cv-field cv-focus-field cvs-filter hl-search" for="hl-q">
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3"/></svg>
          <input id="hl-q" type="search" placeholder="Titre, fichier ou dossier" autocomplete="off" spellcheck="false" aria-label="Filtrer par titre, nom de fichier ou dossier" />
        </label>
        <div class="cv-seg hl-tabs" id="hl-tabs" role="tablist" aria-label="Catégories"></div>
      </div>
      <div class="hl-body" id="hl-body" role="tabpanel" aria-labelledby="hl-tab-unmatched"></div>`;
    let t = null;
    $("hl-q").addEventListener("input", e => {
      clearTimeout(t);
      t = setTimeout(() => { _hl.q = _hlNorm(e.target.value.trim()); _hl.shown = {}; _hlRenderTabs(); _hlRenderBody(); }, 180);
    });
    box.addEventListener("click", _hlOnClick);
    $("hl-tabs").addEventListener("keydown", e => {
      if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
      const items = [...$("hl-tabs").querySelectorAll(".cv-seg__item")];
      const i = items.indexOf(document.activeElement); if (i < 0) return;
      e.preventDefault();
      const n = items[(i + (e.key === "ArrowLeft" ? -1 : 1) + items.length) % items.length];
      n.focus(); n.click();
    });
    const sum = $("adm-health-sum");
    if (sum && !sum.dataset.hlBound) {
      sum.dataset.hlBound = "1";
      sum.addEventListener("click", e => {
        const b = e.target.closest("[data-hl-tab]"); if (!b) return;
        _hl.tab = b.dataset.hlTab; _hlRenderTabs(); _hlRenderBody();
        const tabs = $("hl-tabs"); if (tabs) tabs.scrollIntoView({ block: "nearest", behavior: "smooth" });
      });
    }
  }
  _hlRenderDisks(); _hlRenderTabs(); _hlRenderBody();
}

function _hlTabCount(tab) {
  const h = _admHealth || {};
  if (tab === "unmatched") return (h.unmatched || []).filter(u => _hlMatch([u.path || u.folder], [u.title, u.name, u.title_guess])).length;
  if (tab === "missing") return (h.missing_files || []).filter(m => m.type === "movie" && _hlMatch([m.path], [m.title, m.name])).length
    + (h.missing_groups || []).filter(g => _hlMatch([g.folder], [g.title, (g.samples || []).join(" ")])).reduce((n, g) => n + (+g.count || 0), 0);
  if (tab === "dups") return (h.duplicates || []).filter(d => _hlMatch((d.files || []).map(f => f.path), [d.title])).length
    + (h.series_duplicates || []).filter(d => _hlMatch((d.folders || []).map(f => f.folder), [d.title])).length;
  if (tab === "moved") return (h.relocated || []).filter(r => _hlMatch([r.was, r.now], [r.title, r.name]))
    .reduce((n, r) => n + (r.type === "episodes" ? (+r.count || 0) : 1), 0);
  if (tab === "lowq") return (h.low_quality || []).filter(l => _hlMatch([l.path], [l.title, l.name])).length;
  return 0;
}

function _hlRenderTabs() {
  const el = $("hl-tabs"); if (!el) return;
  el.innerHTML = _HL_TABS.map(([k, label]) => {
    const on = _hl.tab === k;
    return `<button type="button" class="cv-seg__item" role="tab" id="hl-tab-${k}" data-hl-tab="${k}" aria-selected="${on}" tabindex="${on ? 0 : -1}">${esc(label)} <span class="hl-tabs__n cv-tnum">${_hlTabCount(k).toLocaleString(cvI18n.loc("fr-FR"))}</span></button>`;
  }).join("");
  const body = $("hl-body"); if (body) body.setAttribute("aria-labelledby", "hl-tab-" + _hl.tab);
}

function _hlRenderDisks() {
  const el = $("hl-disks"); if (!el) return;
  const h = _admHealth || {};
  const chip = (key, label, n, extra, title) => {
    const on = _hl.disk === key;
    return `<button type="button" class="cv-chip hl-disk${on ? " is-on" : ""}" data-hl-disk="${esc(key)}" aria-pressed="${on}"${title ? ` title="${esc(title)}"` : ""}><span class="cv-chip__check" aria-hidden="true">${_CVS_IC.check}</span>${extra || ""}<span>${esc(label)}</span>${n ? `<span class="cv-chip__count cv-tnum" aria-label="${n} à vérifier">${n}</span>` : ""}</button>`;
  };
  const issues = i => (+((i || {}).unmatched) || 0) + (+((i || {}).missing) || 0) + (+((i || {}).duplicates) || 0);
  let html = chip("all", "Tous les disques", 0);
  (h.disks || []).forEach(d => {
    const off = d.online ? "" : `<span class="hl-disk__off" aria-label="hors ligne" title="Hors ligne">${_CVS_IC.cloudOff}</span>`;
    html += chip(_hlShareOf(d.share || ""), d.name, issues(d.issues), off);
  });
  // Anciens partages (disques morts, adresses d'avant MON-SERVEUR) : UNE pastille,
  // leurs noms en infobulle.
  const legacy = h.legacy_shares || [];
  if (legacy.length) {
    const n = legacy.reduce((a, s) => a + issues(s.issues), 0);
    html += chip("legacy", "Anciens partages", n, "", legacy.map(s => s.share).join(" · "));
  }
  el.innerHTML = html;
}

function _hlOnClick(e) {
  const t = e.target;
  const tab = t.closest("[data-hl-tab]");
  if (tab && tab.closest("#hl-tabs")) { _hl.tab = tab.dataset.hlTab; _hlRenderTabs(); _hlRenderBody(); tab.focus && $("hl-tab-" + _hl.tab) && $("hl-tab-" + _hl.tab).focus(); return; }
  const dk = t.closest("[data-hl-disk]");
  if (dk) { _hl.disk = dk.dataset.hlDisk; _hl.shown = {}; _hlRenderDisks(); _hlRenderTabs(); _hlRenderBody(); return; }
  const cp = t.closest(".hl-copy");
  if (cp) {
    const text = cp.dataset.copy || "";
    const r = cvCopyText(text);
    Promise.resolve(r).then(ok => toast(ok ? `Chemin copié : ${text}` : "Copie impossible dans ce navigateur", ok ? "success" : "error"));
    return;
  }
  const fx = t.closest(".hl-fix");
  if (fx) { openFixMatch(fx.dataset.kind, fx.dataset.key, fx.dataset.q, fx.dataset.label, fx); return; }
  const more = t.closest(".hl-more");
  if (more) { _hl.shown[more.dataset.for] = (_hl.shown[more.dataset.for] || _HL_PAGE) + _HL_PAGE; _hlRenderBody(); return; }
  if (t.closest("#hl-rm-go")) { _hlRematchStart(); return; }
  if (t.closest("#hl-rm-apply")) { _hlRematchApply(); return; }
  if (t.closest("#hl-rm-all")) { _hlRematchSelect(true); return; }
  if (t.closest("#hl-rm-none")) { _hlRematchSelect(false); return; }
}

function _hlRenderBody() {
  const el = $("hl-body"); if (!el) return;
  const fn = { unmatched: _hlUnmatchedHtml, missing: _hlMissingHtml, dups: _hlDupsHtml, moved: _hlMovedHtml, lowq: _hlLowqHtml }[_hl.tab] || _hlUnmatchedHtml;
  el.innerHTML = fn();
  if (_hl.tab === "unmatched") _hlRematchRender();
}

function _hlPage(key, arr) {
  const n = _hl.shown[key] || _HL_PAGE;
  return { items: arr.slice(0, n), more: arr.length > n ? `<button type="button" class="cv-btn cv-btn--secondary cvs-more hl-more" data-for="${key}">Afficher plus (${arr.length - n})</button>` : "" };
}

// En-tête de dossier : icône, chemin complet (police mono), disque, état, copier.
function _hlFolderHead(folder, disk, status, n) {
  return `<div class="hl-folder">
    <span class="hl-folder__ic">${_HL_IC.folder}</span>
    <span class="hl-folder__path" title="${esc(folder)}">${esc(folder || "(dossier inconnu)")}</span>
    <span class="hl-folder__meta">${disk ? `<span class="cvs-pill">${esc(disk)}</span>` : ""}${_hlStatusPill(status)}${n ? `<span class="cv-tnum">${n} élément${n > 1 ? "s" : ""}</span>` : ""}</span>
    ${_hlCopyBtn(folder, "Copier le chemin du dossier")}
  </div>`;
}

function _hlUnmatchedHtml() {
  const h = _admHealth || {};
  const list = (h.unmatched || []).filter(u => _hlMatch([u.path || u.folder], [u.title, u.name, u.title_guess]));
  let html = `<section class="hl-rm" id="hl-rm" aria-labelledby="hl-rm-t">
      <div class="hl-rm__head">
        <div class="hl-rm__text">
          <h3 class="hl-rm__title" id="hl-rm-t">Relancer l'association</h3>
          <p class="hl-rm__desc">Nouvelle recherche sur TMDB — titre principal, titre alternatif, titre anglais, année à un an près, titres alternatifs TMDB — pour les fiches non reconnues et les associations douteuses (films rattachés à une fiche qui ne leur ressemble pas). Simulation d'abord : rien ne change tant que tu n'as pas validé.</p>
        </div>
        <button type="button" class="cv-btn cv-btn--accent" id="hl-rm-go">Lancer la simulation</button>
      </div>
      <div class="cvs-status" id="hl-rm-status" role="status" aria-live="polite"></div>
      <div id="hl-rm-out"></div>
    </section>`;
  if (!list.length) {
    return html + cvsState({ icon: "film", title: (h.unmatched || []).length ? "Rien pour ce filtre" : "Tout est reconnu", text: (h.unmatched || []).length ? "Aucune fiche non reconnue sur ce disque ou pour cette recherche." : "Aucune fiche à ré-associer." });
  }
  // Films rangés sous leur dossier ; séries à part (leur « dossier » est la série).
  list.sort((a, b) => ((a.type === "series") - (b.type === "series")) || (a.disk || "").localeCompare(b.disk || "")
    || (a.folder || "").localeCompare(b.folder || "") || (a.name || "").localeCompare(b.name || ""));
  const pg = _hlPage("unmatched", list);
  const nMov = list.filter(x => x.type !== "series").length, nSer = list.length - nMov;
  html += `<h3 class="cvs-subhead">Fiches non reconnues <span class="cvs-section-count">${list.length}</span></h3>
    <p class="cvs-note">Chaque fichier est rangé sous son dossier. « Corriger » ouvre la recherche TMDB ; le chemin se copie pour le retrouver sur le NAS.</p>`;
  let cur = null, serHead = false;
  pg.items.forEach(u => {
    const isSeries = u.type === "series";
    const folder = isSeries ? (u.folder || u.path) : (u.folder || "");
    if (!isSeries && folder !== cur) {
      cur = folder;
      html += _hlFolderHead(folder, u.disk, u.share_status, list.filter(x => x.type !== "series" && x.folder === folder).length);
    }
    if (isSeries && !serHead) {
      serHead = true;
      if (nMov) html += `<h4 class="hl-rm__sub">Séries <span class="cvs-section-count">${nSer}</span></h4>`;
    }
    const hint = u.hint === "bonus" ? `<span class="cv-badge hl-badge--info">Bonus, pas un film</span>`
      : u.hint === "multipart" ? `<span class="cv-badge hl-badge--info">En plusieurs parties</span>` : "";
    const guess = !isSeries && u.title_guess ? `Titre lu : ${u.title_guess}${u.year_guess ? ` (${u.year_guess})` : ""}` : (u.title || u.name);
    const meta = isSeries
      ? [u.disk, `${u.episodes || 0} épisode${(u.episodes || 0) > 1 ? "s" : ""}`, _hlSeasons(u.seasons), u.added_at ? `dernier ajout le ${_hlDate(u.added_at)}` : ""]
      : [_hlSize(u.size_mb), u.added_at ? `vu la première fois le ${_hlDate(u.added_at)}` : ""];
    html += `<div class="hl-row${isSeries ? " hl-row--series" : ""}">
      <div class="hl-row__main">
        <div class="hl-row__top"><span class="cv-badge hl-kind">${isSeries ? "Série" : "Film"}</span><span class="hl-row__title">${esc(guess)}</span>${hint}</div>
        <div class="hl-row__file" title="${esc(u.path || "")}">${esc(isSeries ? (u.folder || u.path || u.name) : u.name)}</div>
        <div class="hl-row__meta">${meta.filter(Boolean).map(esc).join(" · ")}${isSeries ? _hlStatusPill(u.share_status) : ""}</div>
      </div>
      <div class="hl-row__actions">
        ${_hlCopyBtn(isSeries ? (u.folder || u.path) : u.path)}
        <button type="button" class="cv-btn cv-btn--secondary cv-btn--sm hl-fix" data-kind="${isSeries ? "tv" : "movie"}" data-key="${esc(isSeries ? u.name : u.path)}" data-q="${esc(u.title_guess || u.title || u.name || "")}" data-label="${esc(u.title || u.name || "")}">Corriger</button>
      </div>
    </div>`;
  });
  return html + pg.more;
}

function _hlMissingHtml() {
  const h = _admHealth || {};
  const movies = (h.missing_files || []).filter(m => m.type === "movie" && _hlMatch([m.path], [m.title, m.name]));
  const groups = (h.missing_groups || []).filter(g => _hlMatch([g.folder], [g.title, (g.samples || []).join(" ")]));
  let html = `<p class="cvs-note">Disparu = le fichier n'est plus à son emplacement (disque mort, fichier supprimé). Un fichier renommé ou déplacé qui existe encore ailleurs est rangé dans « Déplacés ».${h.missing_since_tracked === false ? "" : " La date de disparition est notée depuis le 29 septembre 2026 : avant, elle est inconnue."}</p>`;
  if (!movies.length && !groups.length) return html + cvsState({ icon: "film", title: "Aucun fichier disparu", text: "Tout ce qui est en base existe encore sur les disques." });
  if (movies.length) {
    movies.sort((a, b) => (a.share || "").localeCompare(b.share || "") || (a.folder || "").localeCompare(b.folder || "") || (a.name || "").localeCompare(b.name || ""));
    const pg = _hlPage("missing", movies);
    html += `<h3 class="cvs-subhead">Films <span class="cvs-section-count">${movies.length}</span></h3>`;
    let cur = null;
    pg.items.forEach(m => {
      if (m.folder !== cur) { cur = m.folder; html += _hlFolderHead(m.folder, m.disk, m.share_status, movies.filter(x => x.folder === m.folder).length); }
      const since = m.since ? `disparu depuis le ${_hlDate(m.since)}` : "date de disparition inconnue";
      html += `<div class="hl-row">
        <div class="hl-row__main">
          <div class="hl-row__top"><span class="hl-row__title">${esc(m.title || m.name)}${m.year ? ` <span class="hl-row__year">(${m.year})</span>` : ""}</span>${m.tmdb_id ? "" : `<span class="cv-badge hl-badge--info">Non reconnu</span>`}</div>
          <div class="hl-row__file" title="${esc(m.path)}">${esc(m.name)}</div>
          <div class="hl-row__meta">${esc(since)}${m.added_at ? ` · ajouté le ${esc(_hlDate(m.added_at))}` : ""}</div>
        </div>
        <div class="hl-row__actions">${_hlCopyBtn(m.path)}</div>
      </div>`;
    });
    html += pg.more;
  }
  if (groups.length) {
    html += `<h3 class="cvs-subhead">Épisodes de séries <span class="cvs-section-count">${groups.reduce((n, g) => n + (+g.count || 0), 0)}</span></h3>`;
    groups.forEach(g => {
      const since = g.since_min ? (g.since_min === g.since_max || !g.since_max ? `disparus depuis le ${_hlDate(g.since_min)}` : `disparus entre le ${_hlDate(g.since_min)} et le ${_hlDate(g.since_max)}`) : "date de disparition inconnue";
      html += `<div class="hl-row hl-row--series">
        <div class="hl-row__main">
          <div class="hl-row__top"><span class="cv-badge hl-kind">Série</span><span class="hl-row__title">${esc(g.title)}</span></div>
          <div class="hl-row__file" title="${esc(g.folder)}">${esc(g.folder)}</div>
          <div class="hl-row__meta">${esc([g.disk, `${g.count} épisode${g.count > 1 ? "s" : ""}`, _hlSeasons(g.seasons), since].filter(Boolean).join(" · "))}${_hlStatusPill(g.share_status)}</div>
          ${(g.samples || []).length ? `<div class="hl-row__sub">${esc(g.samples.join(" · "))}${g.count > g.samples.length ? " …" : ""}</div>` : ""}
        </div>
        <div class="hl-row__actions">${_hlCopyBtn(g.folder, "Copier le chemin du dossier")}</div>
      </div>`;
    });
  }
  return html;
}

function _hlDupsHtml() {
  const h = _admHealth || {};
  const films = (h.duplicates || []).filter(d => _hlMatch((d.files || []).map(f => f.path), [d.title]));
  const shows = (h.series_duplicates || []).filter(d => _hlMatch((d.folders || []).map(f => f.folder), [d.title]));
  const eps = (h.episode_duplicates || []).filter(d => _hlMatch((d.samples || []).flatMap(s => (s.files || []).map(f => f.folder)), [d.title]));
  let html = "";
  if (!films.length && !shows.length && !eps.length) return cvsState({ icon: "film", title: "Aucun doublon", text: "Chaque film n'existe qu'en un exemplaire." });
  if (films.length) {
    html += `<h3 class="cvs-subhead">Films en plusieurs copies <span class="cvs-section-count">${films.length}</span></h3>
      <p class="cvs-note">« Servie » = la copie que l'app lit ; « Meilleure » = la meilleure définition mesurée. Une fiche qui regroupe des films sans rapport est une mauvaise association : « Relancer l'association » (onglet Non reconnus) la corrige.</p>`;
    films.forEach(d => {
      const poster = d.poster_path ? `<img src="${API.imageUrl(d.poster_path, "w92")}" alt="" loading="lazy" decoding="async" />` : "";
      html += `<article class="hl-dup">
        <header class="hl-dup__head">
          <span class="hl-dup__poster">${poster}</span>
          <span class="hl-dup__t"><span class="hl-row__title">${esc(d.title)}${d.year ? ` <span class="hl-row__year">(${d.year})</span>` : ""}</span>
            <span class="hl-row__meta">${d.count} copies${d.size_total_mb ? ` · ${_hlSize(d.size_total_mb)} au total` : ""}</span></span>
        </header>
        ${(d.files || []).map(f => `<div class="hl-copyrow">
            <div class="hl-row__main">
              <div class="hl-row__top"><span class="cvs-pill">${esc(f.disk || "?")}</span>${f.quality ? `<span class="cv-badge hl-badge--tech">${esc(f.quality)}</span>` : ""}${f.kept ? `<span class="cv-badge hl-badge--ok">Servie</span>` : ""}${f.best && !f.kept ? `<span class="cv-badge hl-badge--info">Meilleure</span>` : ""}${_hlStatusPill(f.share_status)}<span class="hl-row__size cv-tnum">${esc(_hlSize(f.size_mb))}</span></div>
              <div class="hl-row__file" title="${esc(f.path)}">${esc(f.name)}</div>
              <div class="hl-row__path">${esc(f.folder)}</div>
            </div>
            <div class="hl-row__actions">${_hlCopyBtn(f.path)}
              <button type="button" class="cv-btn cv-btn--ghost cv-btn--sm hl-fix" data-kind="movie" data-key="${esc(f.path)}" data-q="${esc(d.title)}" data-label="${esc(f.name)}">Corriger</button></div>
          </div>`).join("")}
      </article>`;
    });
  }
  if (shows.length) {
    html += `<h3 class="cvs-subhead">Même série dans plusieurs dossiers <span class="cvs-section-count">${shows.length}</span></h3>
      <p class="cvs-note">Soit la même série rangée deux fois, soit un dossier associé à la mauvaise série (« Knight Rider (2008) » rattaché à « K2000 » de 1982).</p>`;
    shows.forEach(d => {
      const poster = d.poster_path ? `<img src="${API.imageUrl(d.poster_path, "w92")}" alt="" loading="lazy" decoding="async" />` : "";
      html += `<article class="hl-dup">
        <header class="hl-dup__head"><span class="hl-dup__poster">${poster}</span>
          <span class="hl-dup__t"><span class="hl-row__title">${esc(d.title)}${d.first_air_date ? ` <span class="hl-row__year">(${esc(String(d.first_air_date).slice(0, 4))})</span>` : ""}</span>
          <span class="hl-row__meta">${(d.folders || []).length} dossiers</span></span></header>
        ${(d.folders || []).map(f => `<div class="hl-copyrow">
            <div class="hl-row__main">
              <div class="hl-row__top"><span class="cvs-pill">${esc(f.disk || "?")}</span><span class="hl-row__title">${esc(f.name)}</span></div>
              <div class="hl-row__file" title="${esc(f.folder)}">${esc(f.folder)}</div>
              <div class="hl-row__meta">${esc([`${f.episodes} épisode${f.episodes > 1 ? "s" : ""}`, _hlSeasons(f.seasons)].filter(Boolean).join(" · "))}</div>
            </div>
            <div class="hl-row__actions">${_hlCopyBtn(f.folder, "Copier le chemin du dossier")}
              <button type="button" class="cv-btn cv-btn--ghost cv-btn--sm hl-fix" data-kind="tv" data-key="${esc(f.show_key)}" data-q="${esc(f.name)}" data-label="${esc(f.name)}">Corriger</button></div>
          </div>`).join("")}
      </article>`;
    });
  }
  if (eps.length) {
    html += `<h3 class="cvs-subhead">Épisodes en double <span class="cvs-section-count">${eps.reduce((n, d) => n + (+d.slots || 0), 0)}</span></h3>
      <p class="cvs-note">Un même épisode présent deux fois (ou deux séries rangées dans un seul dossier).</p>`;
    eps.forEach(d => {
      html += `<details class="hl-epdup"><summary><span class="hl-row__title">${esc(d.title)}</span><span class="hl-row__meta">${d.slots} épisode${d.slots > 1 ? "s" : ""} en double${d.folders > 1 ? ` · ${d.folders} dossiers` : ""}</span></summary>
        ${(d.samples || []).map(s => `<div class="hl-epdup__slot"><span class="cv-badge hl-badge--tech">${esc(s.code)}</span>
          <ul class="hl-epdup__files">${(s.files || []).map(f => `<li><span class="hl-row__file">${esc(f.name)}</span><span class="hl-row__path">${esc(f.folder)}</span></li>`).join("")}</ul></div>`).join("")}
        ${d.slots > (d.samples || []).length ? `<p class="hl-row__meta">… et ${d.slots - d.samples.length} autre(s).</p>` : ""}
      </details>`;
    });
  }
  return html;
}

function _hlMovedHtml() {
  const h = _admHealth || {};
  const list = (h.relocated || []).filter(r => _hlMatch([r.was, r.now], [r.title, r.name]));
  let html = `<p class="cvs-note">Fiches restées sur un ancien chemin alors que le fichier existe ailleurs (renommé, déplacé, disque renuméroté). Elles sont invisibles dans l'app ; « Réanalyse » les fusionne.</p>`;
  if (!list.length) return html + cvsState({ icon: "film", title: "Rien de déplacé", text: "Aucune fiche fantôme." });
  const pg = _hlPage("moved", list);
  pg.items.forEach(r => {
    const eps = r.type === "episodes";
    html += `<div class="hl-row${eps ? " hl-row--series" : ""}">
      <div class="hl-row__main">
        <div class="hl-row__top">${eps ? `<span class="cv-badge hl-kind">Série</span>` : ""}<span class="hl-row__title">${esc(r.title || r.name)}</span>${eps ? `<span class="hl-row__meta">${esc(r.name)}</span>` : ""}</div>
        <div class="hl-moved"><span class="hl-moved__k">Était</span><span class="cvs-pill">${esc(r.was_disk || "?")}</span>${_hlStatusPill(r.was_status)}<span class="hl-row__path" title="${esc(r.was)}">${esc(r.was)}</span></div>
        <div class="hl-moved"><span class="hl-moved__k">Est</span><span class="cvs-pill">${esc(r.now_disk || "?")}</span><span class="hl-row__path" title="${esc(r.now)}">${esc(r.now)}</span></div>
      </div>
      <div class="hl-row__actions">${_hlCopyBtn(r.now, "Copier le chemin actuel")}</div>
    </div>`;
  });
  return html + pg.more;
}

function _hlLowqHtml() {
  const h = _admHealth || {};
  const list = (h.low_quality || []).filter(l => _hlMatch([l.path], [l.title, l.name]));
  if (!list.length) return cvsState({ icon: "film", title: "Rien en basse qualité", text: "Aucun fichier en basse définition repéré." });
  const pg = _hlPage("lowq", list);
  let html = "";
  pg.items.forEach(l => {
    html += `<div class="hl-row">
      <div class="hl-row__main">
        <div class="hl-row__top"><span class="cv-badge hl-kind">${l.type === "episode" ? "Épisode" : "Film"}</span><span class="hl-row__title">${esc(l.title)}${l.year ? ` <span class="hl-row__year">(${l.year})</span>` : ""}</span><span class="cv-badge hl-badge--info">${esc(l.reason)}</span></div>
        <div class="hl-row__file" title="${esc(l.path)}">${esc(l.path)}</div>
      </div>
      <div class="hl-row__actions">${_hlCopyBtn(l.path)}</div>
    </div>`;
  });
  return html + pg.more;
}

/* ── Relancer l'association : simulation → propositions → application ── */
const _HL_LEVEL = { sure: ["Sûr", "hl-conf--sure"], probable: ["Probable", "hl-conf--probable"], check: ["À vérifier", "hl-conf--check"], weak: ["Incertain", "hl-conf--weak"] };

async function _hlRematchStart() {
  const btn = $("hl-rm-go"); if (btn) btn.disabled = true;
  const st = $("hl-rm-status"); if (st) st.textContent = "Démarrage de la simulation…";
  try {
    await API.post("/api/admin/rematch", { dry: true });
  } catch (e) {
    if (st) st.textContent = /^409\b/.test(String(e && e.message)) ? "Une analyse est déjà en cours, réessaie dans un instant." : "Le serveur n'a pas pu lancer la simulation.";
    if (btn) btn.disabled = false;
    return;
  }
  _hlRematchPoll();
}

function _hlRematchPoll() {
  clearInterval(_hl.rmPoll);
  _hl.rmPoll = setInterval(async () => {
    let s;
    try { s = await API.get(`/api/admin/rematch-status?_=${Date.now()}`); } catch (_) { return; }
    _hl.rm = s;
    const st = $("hl-rm-status");
    if (s.running) {
      if (st) st.textContent = `${s.dry ? "Simulation" : "Application"} en cours — ${s.phase || "…"}`;
      return;
    }
    clearInterval(_hl.rmPoll); _hl.rmPoll = null;
    if (!s.dry && s.applied) {
      const a = s.applied;
      toast(`${a.applied} association${a.applied > 1 ? "s" : ""} appliquée${a.applied > 1 ? "s" : ""}${a.failed && a.failed.length ? ` · ${a.failed.length} échec(s)` : ""}`, a.failed && a.failed.length ? "warning" : "success");
      _hl.rm = null; _hl.rmChoice.clear();
      initAdminPanel().catch(() => {});
      if (typeof loadMovies === "function") loadMovies();
      if ((App.series || []).length && typeof loadSeries === "function") loadSeries();
      return;
    }
    _hlRematchRender();
  }, 1000);
}

function _hlRematchRender() {
  const out = $("hl-rm-out"), st = $("hl-rm-status"), go = $("hl-rm-go");
  if (!out) return;
  if (_hl.rm === null && !_hl.rmPoll) {
    // Dernière simulation encore en mémoire côté serveur (moins d'une heure) : on la remontre.
    _hl.rm = false;
    API.get(`/api/admin/rematch-status?_=${Date.now()}`).then(s => {
      if (s && s.running) { _hl.rm = s; _hlRematchPoll(); return; }
      if (s && s.dry && s.results && s.finished_at && Date.now() / 1000 - s.finished_at < 3600) { _hl.rm = s; _hlRematchRender(); }
    }).catch(() => {});
    return;
  }
  const s = _hl.rm;
  if (!s || !s.results) { out.innerHTML = ""; return; }
  if (go) { go.disabled = !!s.running; go.textContent = "Relancer la simulation"; }
  if (s.error) { if (st) st.textContent = "Erreur : " + s.error; return; }
  const res = s.results || [];
  const sum = s.summary || {};
  if (st) st.textContent = `Simulation terminée${s.finished_at ? ` à ${new Date(s.finished_at * 1000).toLocaleTimeString(cvI18n.loc("fr-FR"), { hour: "2-digit", minute: "2-digit" })}` : ""} : ${sum.sure || 0} sûre(s), ${sum.probable || 0} probable(s), ${sum.check || 0} à vérifier ; ${sum.confirmed || 0} association(s) douteuse(s) finalement confirmée(s). Rien n'a encore été modifié.`;
  const withProp = res.map((r, i) => ({ r, i })).filter(({ r }) => r.best && r.level !== "weak");
  const unm = withProp.filter(({ r }) => r.section === "unmatched");
  const sus = withProp.filter(({ r }) => r.section === "suspect");
  const none = res.map((r, i) => ({ r, i })).filter(({ r }) => r.section === "unmatched" && (!r.best || r.level === "weak"));
  // Choix par défaut : les propositions SÛRES cochées, le reste décoché.
  withProp.forEach(({ r, i }) => { if (!_hl.rmChoice.has(i)) _hl.rmChoice.set(i, { on: r.level === "sure", tmdb_id: r.best.tmdb_id }); });
  const propRow = ({ r, i }) => {
    const ch = _hl.rmChoice.get(i) || { on: false, tmdb_id: r.best.tmdb_id };
    const p = (r.proposals || []).find(x => x.tmdb_id === ch.tmdb_id) || r.best;
    const [lvl, cls] = _HL_LEVEL[p.level] || _HL_LEVEL.check;
    const poster = p.poster_path ? `<img src="${API.imageUrl(p.poster_path, "w92")}" alt="" loading="lazy" decoding="async" />` : "";
    const cur = r.current ? `<span class="hl-prop__cur">Actuellement : ${esc(r.current.title)}${r.current.year ? ` (${r.current.year})` : ""}</span>` : "";
    const alts = (r.proposals || []).length > 1 ? `<select class="hl-prop__alt" data-idx="${i}" aria-label="Autre proposition pour ${esc(r.name || "")}">${(r.proposals || []).map(x => `<option value="${x.tmdb_id}"${x.tmdb_id === ch.tmdb_id ? " selected" : ""}>${esc(x.title)}${x.year ? ` (${x.year})` : ""} · ${Math.round(x.confidence)} %</option>`).join("")}</select>` : "";
    return `<div class="hl-prop${ch.on ? " is-on" : ""}" data-idx="${i}">
      <input type="checkbox" class="hl-prop__chk" id="hl-prop-${i}" data-idx="${i}"${ch.on ? " checked" : ""} aria-label="Appliquer ${esc(p.title)} à ${esc(r.name || "")}" />
      <span class="hl-prop__poster">${poster}</span>
      <label class="hl-prop__main" for="hl-prop-${i}">
        <span class="hl-prop__title"><span class="hl-kind cv-badge">${r.kind === "series" ? "Série" : "Film"}</span><b>${esc(p.title)}</b>${p.year ? ` (${p.year})` : ""}${p.original_title && p.original_title !== p.title ? ` <span class="hl-prop__orig">${esc(p.original_title)}</span>` : ""}<span class="hl-conf ${cls}">${lvl} · ${Math.round(p.confidence)} %</span></span>
        ${cur}
        <span class="hl-row__file" title="${esc(r.key)}">${esc(r.name || r.key)}</span>
        <span class="hl-row__path">${esc(r.folder || "")}${r.disk ? ` · ${esc(r.disk)}` : ""}</span>
      </label>
      <span class="hl-prop__side">${alts}</span>
    </div>`;
  };
  let html = "";
  if (unm.length) html += `<h4 class="hl-rm__sub">À associer <span class="cvs-section-count">${unm.length}</span></h4>` + unm.map(propRow).join("");
  if (sus.length) html += `<h4 class="hl-rm__sub">Associations à corriger <span class="cvs-section-count">${sus.length}</span></h4>
    <p class="cvs-note">Ces fichiers sont rattachés à une fiche qui ne leur correspond pas (année trop différente, ou plusieurs films sans rapport sous la même fiche).</p>` + sus.map(propRow).join("");
  if (none.length) html += `<details class="hl-none"><summary>Sans proposition fiable <span class="cvs-section-count">${none.length}</span></summary>
    ${none.map(({ r }) => `<div class="hl-row"><div class="hl-row__main"><div class="hl-row__top"><span class="hl-row__title">${esc(r.name || r.key)}</span><span class="cv-badge hl-badge--info">${esc(r.level === "bonus" ? "Bonus, pas un film" : r.best ? "Trop incertain" : "Introuvable sur TMDB")}</span></div>
      <div class="hl-row__path">${esc(r.folder || "")}</div></div>
      <div class="hl-row__actions"><button type="button" class="cv-btn cv-btn--secondary cv-btn--sm hl-fix" data-kind="${r.kind === "series" ? "tv" : "movie"}" data-key="${esc(r.key)}" data-q="${esc((r.parsed && r.parsed.title) || r.name || "")}" data-label="${esc(r.name || "")}">Corriger</button></div></div>`).join("")}
  </details>`;
  if (!withProp.length) html += cvsState({ icon: "film", title: "Aucune nouvelle proposition", text: "TMDB ne propose rien de fiable de plus pour l'instant." });
  else html += `<div class="hl-rm__foot">
      <button type="button" class="cv-btn cv-btn--ghost cv-btn--sm" id="hl-rm-all">Tout cocher</button>
      <button type="button" class="cv-btn cv-btn--ghost cv-btn--sm" id="hl-rm-none">Tout décocher</button>
      <span class="hl-rm__count cv-tnum" id="hl-rm-count"></span>
      <button type="button" class="cv-btn cv-btn--accent" id="hl-rm-apply">Appliquer la sélection</button>
    </div>`;
  out.innerHTML = html;
  out.querySelectorAll(".hl-prop__chk").forEach(c => c.addEventListener("change", () => {
    const i = +c.dataset.idx; const ch = _hl.rmChoice.get(i); if (ch) ch.on = c.checked;
    const row = c.closest(".hl-prop"); if (row) row.classList.toggle("is-on", c.checked);
    _hlRematchCount();
  }));
  out.querySelectorAll(".hl-prop__alt").forEach(sel => sel.addEventListener("change", () => {
    const i = +sel.dataset.idx; const ch = _hl.rmChoice.get(i); if (!ch) return;
    ch.tmdb_id = +sel.value; ch.on = true; _hlRematchRender();
  }));
  _hlRematchCount();
}

function _hlRematchCount() {
  const n = [..._hl.rmChoice.values()].filter(c => c.on).length;
  const el = $("hl-rm-count"); if (el) el.textContent = `${n} sélectionnée${n > 1 ? "s" : ""}`;
  const b = $("hl-rm-apply"); if (b) { b.disabled = !n; b.textContent = n ? `Appliquer la sélection (${n})` : "Appliquer la sélection"; }
}

function _hlRematchSelect(on) {
  _hl.rmChoice.forEach(c => { c.on = on; });
  _hlRematchRender();
}

async function _hlRematchApply() {
  const s = _hl.rm; if (!s || !s.results) return;
  const items = [], reject = [];
  _hl.rmChoice.forEach((ch, i) => {
    const r = s.results[i]; if (!r) return;
    const it = { kind: r.kind === "series" ? "series" : "movie", key: r.key, tmdb_id: ch.tmdb_id };
    if (ch.on) items.push(it);
    // Une proposition SÛRE décochée est mémorisée comme refusée : le scan ne
    // l'appliquera jamais tout seul.
    else if (r.best && r.best.level === "sure") reject.push({ ...it, tmdb_id: r.best.tmdb_id });
  });
  if (!items.length && !reject.length) return;
  const ok = await CvDialog.confirm({
    title: `Appliquer ${items.length} association${items.length > 1 ? "s" : ""} ?`,
    body: `Les fiches choisies reçoivent leurs informations TMDB (titre, affiche, synopsis). Favoris, « vu » et progression restent attachés aux fichiers.${reject.length ? ` ${reject.length} proposition(s) sûre(s) décochée(s) seront mémorisées comme refusées.` : ""}`,
    confirmLabel: "Appliquer",
  });
  if (!ok) return;
  const b = $("hl-rm-apply"); if (b) b.disabled = true;
  const st = $("hl-rm-status"); if (st) st.textContent = "Application…";
  try {
    await API.post("/api/admin/rematch", { dry: false, items, reject });
  } catch (e) {
    if (st) st.textContent = /^409\b/.test(String(e && e.message)) ? "Une analyse est déjà en cours." : "L'application a échoué.";
    if (b) b.disabled = false;
    return;
  }
  _hlRematchPoll();
}

// ── Ré-association d'une fiche mal reconnue (modale riche) ────────────────
async function openFixMatch(kind, key, query, currentLabel, srcBtn) {
  const type = kind === "tv" ? "tv" : "movie";
  const guess = (query || "").replace(/[._]/g, " ").replace(/\b(19|20)\d{2}\b.*$/, "").trim();
  const ov = document.createElement("div");
  ov.className = "fx-ov";
  ov.innerHTML = `
    <div class="fx-box" role="dialog" aria-modal="true">
      <div class="fx-head">
        <div class="fx-h-tx">
          <div class="fx-h-t">Corriger la fiche</div>
          <div class="fx-h-s">${esc(currentLabel || query || "")}</div>
        </div>
        <button class="fx-x" title="Fermer">&times;</button>
      </div>
      <div class="fx-search">
        <span class="fx-si"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3"/></svg></span>
        <input class="fx-q" type="text" placeholder="Nom du ${type === "tv" ? "série" : "film"}…" value="${esc(guess)}">
        <div class="fx-kind">
          <button class="fx-k ${type === "movie" ? "on" : ""}" data-k="movie">Film</button>
          <button class="fx-k ${type === "tv" ? "on" : ""}" data-k="tv">Série</button>
        </div>
      </div>
      <div class="fx-results" id="fx-results"></div>
      <div class="fx-foot">
        <span class="fx-hint" id="fx-hint">Choisis la bonne fiche ci-dessus</span>
        <button class="fx-btn fx-cancel">Annuler</button>
        <button class="fx-btn fx-ok" disabled>Appliquer</button>
      </div>
    </div>`;
  document.body.appendChild(ov);
  const $q = ov.querySelector(".fx-q"), $res = ov.querySelector("#fx-results");
  const $ok = ov.querySelector(".fx-ok"), $hint = ov.querySelector("#fx-hint");
  let chosen = null, curType = type, timer = null;

  const close = () => ov.remove();
  ov.querySelector(".fx-x").onclick = close;
  ov.querySelector(".fx-cancel").onclick = close;
  ov.addEventListener("click", e => { if (e.target === ov) close(); });
  document.addEventListener("keydown", function esc2(e) {
    if (e.key === "Escape") { close(); document.removeEventListener("keydown", esc2); }
  });

  ov.querySelectorAll(".fx-k").forEach(b => b.onclick = () => {
    ov.querySelectorAll(".fx-k").forEach(x => x.classList.toggle("on", x === b));
    curType = b.dataset.k; search();
  });

  function pick(card, r) {
    chosen = r;
    $res.querySelectorAll(".fx-card").forEach(c => c.classList.toggle("sel", c === card));
    $ok.disabled = false;
    $hint.textContent = `Sélection : ${r.name}${r.year ? " (" + r.year + ")" : ""}`;
  }

  async function search() {
    const q = $q.value.trim();
    if (!q) { $res.innerHTML = `<div class="fx-empty">Tape un nom pour chercher…</div>`; return; }
    $res.innerHTML = `<div class="fx-load"><span class="fx-spin"></span>Recherche…</div>`;
    chosen = null; $ok.disabled = true;
    let res;
    try { res = await API.adminTmdbSearch(q, curType); }
    catch (_) { $res.innerHTML = `<div class="fx-empty">Recherche impossible.</div>`; return; }
    const list = res.results || [];
    if (!list.length) { $res.innerHTML = `<div class="fx-empty">Aucun résultat pour « ${esc(q)} ».</div>`; return; }
    $res.innerHTML = "";
    list.forEach(r => {
      const card = document.createElement("div");
      card.className = "fx-card";
      const poster = r.poster_path ? API.imageUrl(r.poster_path, "w154") : "";
      card.innerHTML = `
        <div class="fx-pw">${poster ? `<img src="${poster}" alt="" onerror="this.parentNode.classList.add('no')">` : ""}</div>
        <div class="fx-meta">
          <div class="fx-t">${esc(r.name)}</div>
          <div class="fx-y">${r.year ? esc(r.year) : "année inconnue"}${r.vote_count ? ` · ${r.vote_count} votes` : ""}</div>
          <div class="fx-o">${esc(r.overview || "")}</div>
        </div>
        <span class="fx-check"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3"><path d="M20 6L9 17l-5-5"/></svg></span>`;
      card.onclick = () => pick(card, r);
      $res.appendChild(card);
    });
  }

  $q.addEventListener("input", () => { clearTimeout(timer); timer = setTimeout(search, 350); });
  $q.addEventListener("keydown", e => { if (e.key === "Enter") { clearTimeout(timer); search(); } });

  $ok.onclick = async () => {
    if (!chosen) return;
    $ok.disabled = true; $ok.textContent = "Application…";
    try {
      await API.adminFixMatch({ kind: curType === "tv" ? "series" : "movie", key, tmdb_id: chosen.tmdb_id });
      toast(`Fiche corrigée : ${chosen.name} ✓`);
      close();
      _admItemFixed(srcBtn, chosen.name);
    } catch (_) {
      toast("Correction impossible"); $ok.disabled = false; $ok.textContent = "Appliquer";
    }
  };

  setTimeout(() => $q.focus(), 60);
  search();
}

// Petite modale autonome (titre + contenu HTML + bouton Confirmer).
function _admModal(title, html, onOk) {
  const ov = document.createElement("div");
  ov.className = "adm-modal-ov";
  ov.innerHTML = `<div class="adm-modal"><div class="adm-modal-h">${esc(title)}</div>` +
    `<div class="adm-modal-b">${html}</div><div class="adm-modal-f">` +
    `<button class="settings-btn adm-cancel">Annuler</button>` +
    `<button class="settings-btn sx-btn-accent adm-ok">Confirmer</button></div></div>`;
  document.body.appendChild(ov);
  const close = () => ov.remove();
  ov.addEventListener("click", e => { if (e.target === ov) close(); });
  ov.querySelector(".adm-cancel").addEventListener("click", close);
  ov.querySelector(".adm-ok").addEventListener("click", async () => { await onOk(); close(); });
}

function startAdminLogs() {
  stopAdminLogs();
  const out = $("adm-log-out");
  const tick = async () => {
    // Plus de sondage quand on a quitté les Paramètres ou la rubrique Journaux
    if (App.view !== "admin" || _cvsSetPanelId !== "logs") { stopAdminLogs(); return; }
    if (_admLogPaused) return;
    let d; try { d = await API.adminLogs(_admLogSince, _admLogLevel); } catch (_) { return; }
    (d.items || []).forEach(r => {
      const lv = r.level === "error" ? " cvs-log__line--error" : (r.level === "warn" ? " cvs-log__line--warn" : "");
      out.insertAdjacentHTML("beforeend", `<span class="cvs-log__line${lv}">${esc(r.msg)}</span>\n`);
    });
    _admLogSince = d.last_seq || _admLogSince;
    while (out.childNodes.length > 1200) out.removeChild(out.firstChild);
    out.scrollTop = out.scrollHeight;
  };
  tick();
  _admLogTimer = setInterval(tick, 2000);
}
function stopAdminLogs() { if (_admLogTimer) { clearInterval(_admLogTimer); _admLogTimer = null; } }

var _cvsMusicSettingsPreview = null;
function _cvsInitMusicSettings() {
  const panel = document.querySelector('.cvs-set-panel[data-set-id="music"]');
  const preference = window.CvMusicPiPPreference;
  if (!panel || !preference) return;
  if (panel.dataset.ready) { _cvsMusicSettingsPreview?.(); return; }
  panel.dataset.ready = '1';
  const animations = $('set-music-animations-enabled'), effects = $('set-music-word-effects-enabled');
  const controls = $('set-music-animation-options'), stage = $('set-music-animation-preview');
  const systemMotion = window.matchMedia?.('(prefers-reduced-motion: reduce)');
  const globalReduced = () => document.documentElement.classList.contains('cv-reduce-motion') || document.body.classList.contains('no-animations');
  let controller = null, demoTime = 0, demoAnchor = performance.now(), demoRunning = false;
  const demoDuration = 16;
  const demoClock = () => (demoTime + (demoRunning ? (performance.now() - demoAnchor) / 1000 : 0)) % demoDuration;
  const visible = () => !panel.hidden && document.visibilityState !== 'hidden' && (typeof App === 'undefined' || (App.view === 'settings' || App.view === 'admin'));
  const sync = () => {
    const enabled = preference.getAnimationsEnabled?.() !== false;
    const wordEffects = preference.getWordEffectsEnabled?.() !== false;
    const motion = preference.getLyricsMotion?.() || 'full';
    const reduced = preference.shouldReduceLyrics?.(!!systemMotion?.matches, globalReduced()) ?? (!enabled || globalReduced() || motion === 'reduced' || motion === 'auto' && !!systemMotion?.matches);
    animations.checked = enabled; effects.checked = wordEffects; controls.disabled = !enabled;
    document.querySelectorAll('[data-music-lyrics-motion]').forEach(button => {
      button.setAttribute('aria-pressed', String(button.dataset.musicLyricsMotion === motion));
      button.disabled = !enabled;
    });
    const description = !enabled ? 'Animations désactivées. Tes autres choix sont conservés pour la prochaine activation.'
      : globalReduced() ? 'Le réglage général « Réduire les animations » est actif : les mouvements restent réduits.'
      : motion === 'reduced' ? 'Mouvements réduits ; les paroles restent synchronisées.'
      : motion === 'auto' && systemMotion?.matches ? 'Windows demande des mouvements réduits ; les paroles restent synchronisées.'
      : wordEffects ? 'Animations complètes et effets sur les mots activés.' : 'Animations actives, sans effets spéciaux sur les mots.';
    $('set-music-animation-status').textContent = description;
    $('set-music-preview-state').textContent = !enabled ? 'Animations désactivées' : reduced ? 'Mouvements réduits' : 'Animations actives';
    const now = demoClock(); demoTime = now; demoAnchor = performance.now(); demoRunning = enabled && visible();
    if (!controller && visible() && window.CvAnimatedLyrics) {
      stage.replaceChildren();
      controller = window.CvAnimatedLyrics.mount(stage, {
        ambient: false, semanticEffects: enabled && wordEffects, respectSystemMotion: false,
        getAnimationsEnabled: () => preference.getAnimationsEnabled?.() !== false,
        getTime: demoClock, getPlaying: () => demoRunning && visible(), getDuration: () => demoDuration,
        label: 'Exemple de paroles animées',
      });
      controller.setLyrics([{ t: 0, end: demoDuration, text: 'Feu Eau Fumée Éclairs Gold Diamant', words: [
        { t: 0, end: 2, text: 'Feu' }, { t: 2, end: 4, text: 'Eau' },
        { t: 4, end: 6, text: 'Fumée' }, { t: 6, end: 8, text: 'Éclairs' },
        { t: 8, end: 12, text: 'Gold' }, { t: 12, end: 16, text: 'Diamant' },
      ] }], true);
    }
    controller?.setSemanticEffects?.(enabled && wordEffects);
    controller?.setReducedMotion(reduced, motion === 'auto');
    controller?.update({ time: demoClock(), playing: demoRunning, level: demoRunning ? .35 : 0 });
    const status = preference.getStatus?.();
    $('set-music-account-status').textContent = status?.account == null ? 'Réglages appliqués pour cette session.'
      : status.pending ? 'Enregistrement de tes préférences…'
      : status.synced ? 'Ces préférences sont enregistrées dans ton compte.'
      : status.localSaved ? 'Préférences enregistrées sur cet appareil ; elles seront synchronisées avec ton compte.'
      : 'Réglages appliqués pour cette session.';
  };
  _cvsMusicSettingsPreview = sync;
  animations.addEventListener('change', () => preference.setAnimationsEnabled?.(animations.checked));
  effects.addEventListener('change', () => preference.setWordEffectsEnabled?.(effects.checked));
  panel.querySelectorAll('[data-music-lyrics-motion]').forEach(button => button.addEventListener('click', () => preference.setLyricsMotion(button.dataset.musicLyricsMotion)));
  document.querySelectorAll('[data-open-music-settings]').forEach(button => button.addEventListener('click', () => _cvsShowSetPanel('music', true)));
  $('set-music-open-appearance').addEventListener('click', () => {
    _cvsShowSetPanel('appearance', true);
    const pipBox = $('set-music-pip')?.closest('details'); if (pipBox) pipBox.open = true;
    $('set-music-pip')?.scrollIntoView({ block: 'nearest', behavior: 'auto' });
  });
  preference.subscribe(sync);
  window.addEventListener('cv:music-pip-preference-status', sync);
  document.addEventListener('visibilitychange', sync);
  systemMotion?.addEventListener?.('change', sync);
  if (typeof MutationObserver !== 'undefined') {
    const observer = new MutationObserver(sync);
    observer.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
    observer.observe(document.body, { attributes: true, attributeFilter: ['class'] });
  }
  sync();
}

function _cvsInitMusicPiPSettings() {
  const host = $("set-music-pip"), options = $("set-music-pip-options");
  const preference = window.CvMusicPiPPreference, themes = window.CvMusicPiPThemes;
  if (!host || !options || !preference || !themes) return;
  if (host.dataset.ready) { host._syncPreference?.(); return; }
  host.dataset.ready = "1";
  let mode = "cover";
  let previewState = null;
  const systemMotion = window.matchMedia?.('(prefers-reduced-motion: reduce)');
  const globalReduced = () => document.documentElement.classList.contains('cv-reduce-motion') || document.body.classList.contains('no-animations');
  const previewMotion = () => preference.getAnimationsEnabled?.() === false || globalReduced() ? 'reduced' : preference.getLyricsMotion?.() || 'full';
  host.querySelector('.cv-pip-settings__head').insertAdjacentHTML('afterend', '<div class="cv-pip-settings__color"><span>Ambiance du style Verre</span><div class="cv-pip-settings__modes" role="group" aria-label="Ambiance du mini-lecteur Verre"><button type="button" data-pip-setting-color="dark" aria-pressed="true">Sombre</button><button type="button" data-pip-setting-color="light" aria-pressed="false">Clair</button></div></div>');
  const defaults = [
    { id: "immersive", label: "Scène immersive", description: "La pochette et les paroles prennent toute la scène.", number: "2" },
    { id: "clear", label: "Verre clair", description: "Un verre lumineux, des reflets doux et une lecture nette.", number: "3" },
    { id: "vinyl", label: "Disques · Vinyle / CD", description: "Le support et les visuels s’adaptent à l’édition répertoriée.", number: "4" },
  ];
  const items = defaults.map(item => ({ ...item, ...(themes.list || []).find(t => t.id === item.id) }));
  options.innerHTML = items.map(item => `<article class="cv-pip-choice" data-pip-choice="${item.id}">
    <div class="cv-pip-choice__preview"><iframe title="${esc("Aperçu « " + item.label + " »")}" aria-hidden="true" tabindex="-1" loading="lazy" sandbox=""></iframe></div>
    <button type="button" class="cv-pip-choice__select" role="radio" aria-checked="false" tabindex="-1" data-pip-theme="${item.id}" aria-describedby="pip-theme-desc-${item.id}">
      <span class="cv-pip-choice__number">${item.number}</span><span class="cv-pip-choice__copy"><strong>${esc(item.label)}</strong><span id="pip-theme-desc-${item.id}">${esc(item.description || "")}</span></span><span class="cv-pip-choice__check" aria-hidden="true">✓</span>
    </button>${item.id === "clear" ? '<span class="cv-pip-choice__default">Par défaut</span>' : ""}
    </article>`).join("");
  const frames = [...options.querySelectorAll("iframe")];
  const fit = frame => {
    const width = frame.parentElement.clientWidth;
    if (width > 0) frame.style.transform = `scale(${width / 380})`;
  };
  const observer = typeof ResizeObserver !== "undefined" ? new ResizeObserver(entries => {
    entries.forEach(entry => { const frame = entry.target.querySelector("iframe"); if (frame) fit(frame); });
  }) : null;
  frames.forEach(frame => observer?.observe(frame.parentElement));
  const paintPreviews = () => {
    frames.forEach((frame, index) => {
      frame.srcdoc = themes.previewDocument(items[index].id, mode, "", preference.getColorMode?.() || 'dark', previewMotion());
      frame.title = `Aperçu ${mode === "lyrics" ? "des paroles" : "de la pochette"} · ${items[index].label}`;
      fit(frame);
    });
  };
  const sync = () => {
    const selected = preference.get();
    const colorMode = preference.getColorMode?.() || 'dark';
    const lyricsMotion = preference.getLyricsMotion?.() || 'full';
    host.querySelectorAll('[data-pip-setting-color]').forEach(button => button.setAttribute('aria-pressed', String(button.dataset.pipSettingColor === colorMode)));
    host.querySelectorAll('[data-music-lyrics-motion]').forEach(button => button.setAttribute('aria-pressed', String(button.dataset.musicLyricsMotion === lyricsMotion)));
    const nextPreviewState = colorMode + ':' + previewMotion();
    if (previewState !== nextPreviewState) { previewState = nextPreviewState; paintPreviews(); }
    const motionStatus = $('set-music-motion-status');
    if (motionStatus) motionStatus.textContent = preference.getAnimationsEnabled?.() === false ? 'Animations désactivées dans Paramètres › Musique. Tes choix sont conservés.'
      : globalReduced() ? 'Le réglage général « Réduire les animations » est actif : les effets restent réduits.'
      : lyricsMotion === 'reduced' ? 'Effets réduits : le texte reste synchronisé, avec un fond fixe.'
      : lyricsMotion === 'auto' ? `Suit Windows : animations ${systemMotion?.matches ? 'réduites' : 'complètes'}.`
      : 'Effets complets dans le PiP et le plein écran, indépendamment du réglage Windows.';
    options.querySelectorAll("[data-pip-choice]").forEach(card => {
      const active = card.dataset.pipChoice === selected;
      card.classList.toggle("is-selected", active);
      const button = card.querySelector("[data-pip-theme]");
      button.setAttribute("aria-checked", String(active));
      button.tabIndex = active ? 0 : -1;
    });
    const status = preference.getStatus?.();
    const text = $("set-music-pip-status");
    if (text) text.textContent = status?.account == null ? "Connecte-toi pour enregistrer ton choix."
      : status.synced ? "Ton choix est enregistré dans ton compte."
      : status.localSaved ? "Ton choix est enregistré sur cet appareil." : "Choix appliqué pour cette session.";
  };
  host._syncPreference = sync;
  preference.subscribe(sync);
  window.addEventListener("cv:music-pip-preference-status", sync);
  systemMotion?.addEventListener?.('change', sync);
  if (typeof MutationObserver !== 'undefined') {
    const motionObserver = new MutationObserver(sync);
    motionObserver.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
    motionObserver.observe(document.body, { attributes: true, attributeFilter: ['class'] });
  }
  options.addEventListener("click", event => {
    const button = event.target.closest("[data-pip-choice]")?.querySelector("[data-pip-theme]");
    if (button) preference.set(button.dataset.pipTheme);
  });
  options.addEventListener("keydown", event => {
    if (!["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End"].includes(event.key)) return;
    const buttons = [...options.querySelectorAll("[data-pip-theme]")];
    const index = buttons.indexOf(event.target); if (index < 0) return;
    event.preventDefault();
    const target = event.key === "Home" ? 0 : event.key === "End" ? buttons.length - 1
      : (index + (["ArrowLeft", "ArrowUp"].includes(event.key) ? -1 : 1) + buttons.length) % buttons.length;
    buttons[target].focus(); preference.set(buttons[target].dataset.pipTheme);
  });
  host.querySelectorAll("[data-pip-preview-mode]").forEach(button => button.addEventListener("click", () => {
    mode = button.dataset.pipPreviewMode;
    host.querySelectorAll("[data-pip-preview-mode]").forEach(item => item.setAttribute("aria-pressed", String(item === button)));
    paintPreviews();
  }));
  host.querySelectorAll('[data-pip-setting-color]').forEach(button => button.addEventListener('click', () => preference.setColorMode(button.dataset.pipSettingColor)));
  host.querySelectorAll('[data-music-lyrics-motion]').forEach(button => button.addEventListener('click', () => preference.setLyricsMotion(button.dataset.musicLyricsMotion)));
  sync();
}

function initSettingsPage() {
  // À chaque ouverture : adresse, version (/api/ping) et droits (rubriques admin).
  const srvAddr = $("settings-server-addr"); if (srvAddr) srvAddr.textContent = window.location.host;
  const ver = $("set-version");
  if (ver && typeof API !== "undefined" && API.get) API.get("/api/ping").then(p => { if (p && p.version) ver.textContent = p.version; }).catch(() => {});
  _applyRoleVisibility();
  _cvsInitMusicPiPSettings();
  _cvsInitMusicSettings();
  if (!_settingsInited) {
    // Navigation gauche / segments : clic et flèches ↑↓ (←→ en compact)
    const nav = $("set-nav");
    if (nav) {
      nav.querySelectorAll(".cvs-set-nav__item").forEach(b => b.addEventListener("click", () => _cvsShowSetPanel(b.dataset.setPanel)));
      nav.addEventListener("keydown", e => {
        if (!["ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End"].includes(e.key)) return;
        const items = [...nav.querySelectorAll(".cvs-set-nav__item")].filter(x => !x.classList.contains("hidden"));
        const i = items.indexOf(document.activeElement); if (i < 0) return;
        e.preventDefault();
        const n = e.key === "Home" ? 0 : e.key === "End" ? items.length - 1
          : (i + ((e.key === "ArrowUp" || e.key === "ArrowLeft") ? -1 : 1) + items.length) % items.length;
        items[n].focus({ preventScroll: true }); _cvsShowSetPanel(items[n].dataset.setPanel);
      });
    }
  }
  // Chaque page rouvre sa dernière rubrique : Paramètres → une préférence, Administration → une rubrique admin.
  const adminPage = _cvsPageMode === "admin";
  let start = adminPage ? _cvsAdmPanelId : _cvsPrefPanelId;
  if (!start) { try { start = localStorage.getItem(adminPage ? "cv_adm_panel" : "cv_set_panel"); } catch (_) {} }
  if (!start || _cvsSetAdminPanels.has(start) !== adminPage) start = adminPage ? "health" : "appearance";
  _cvsShowSetPanel(start);
  // Admin : la santé (lente côté serveur) est chargée une fois en fond pour le compteur
  // de la rubrique « Santé » ; elle s'affiche ensuite sans attente.
  if (_isAdminUser() && !_admHealth && start !== "health") setTimeout(() => { initAdminPanel().catch(() => {}); }, 600);
  if (_settingsInited) return;
  _settingsInited = true;

  // Les préréglages et le sélecteur personnalisé mémorisent la couleur choisie.
  const accentCustom = $("set-accent-custom");
  const swWrap = document.querySelector(".accent-swatches");
  if (swWrap) {
    swWrap.innerHTML = _ACCENT_PRESETS.map(p =>
      `<button type="button" class="accent-swatch" data-color="${p.hex}" title="${p.name}" aria-label="${p.name}" aria-pressed="false"><span class="accent-swatch__check" aria-hidden="true">${_CVS_IC.check}</span></button>`).join("");
    swWrap.querySelectorAll(".accent-swatch").forEach(b => { b.style.setProperty("--sw", b.dataset.color); });
  }
  // Avertissement de teinte (sans bloquer), sous le libellé de la ligne
  const accentWarn = $("set-accent-warn");
  const accentCustomWrap = accentCustom && accentCustom.closest(".accent-custom");
  function _syncAccentUI(fromPicker) {
    const a = (_Settings.accent || "").toUpperCase();
    let preset = false;
    document.querySelectorAll(".accent-swatch").forEach(b => {
      const on = (b.dataset.color || "").toUpperCase() === a;
      preset = preset || on;
      b.classList.toggle("active", on);
      b.setAttribute("aria-pressed", on ? "true" : "false");
    });
    if (accentCustom && !fromPicker) accentCustom.value = a.toLowerCase();   // <input type=color> = minuscules
    if (accentCustomWrap) { accentCustomWrap.classList.toggle("active", !preset); accentCustomWrap.style.setProperty("--sw", a); }
    if (accentWarn) accentWarn.hidden = preset || !_cvAccentClash(a);
  }
  document.querySelectorAll(".accent-swatch").forEach(btn => {
    btn.addEventListener("click", () => {
      _Settings.accent = btn.dataset.color;
      _saveAppSettings(); _applyAppSettings(); _syncAccentUI();
    });
  });
  if (accentCustom) {
    accentCustom.addEventListener("input", () => {
      _Settings.accent = accentCustom.value.toUpperCase();
      _saveAppSettings(); _applyAppSettings(); _syncAccentUI(true);
    });
    accentCustom.addEventListener("change", () => _syncAccentUI());
  }
  _syncAccentUI();

  // ── Mode TV (Auto / Activé / Désactivé) et mode performance (Auto / Activé /
  // Désactivé) : branchés si le balisage des réglages les propose
  // (#set-tv-mode, #set-perf-mode : <select> aux valeurs auto|on|off).
  // ── Langue de l'interface (Automatique / Français / English) : i18n.js garde le
  // choix (localStorage.cv_lang) et recharge la page.
  const langSel = $("set-lang");
  if (langSel && window.cvI18n) {
    langSel.value = cvI18n.pref || "";
    langSel.addEventListener("change", () => cvI18n.setLang(langSel.value));
  }
  const tvMode = $("set-tv-mode");
  if (tvMode) {
    tvMode.value = _cvTvModeGet();
    tvMode.addEventListener("change", () => {
      _cvTvModeSet(tvMode.value);
      // L'échelle 10-foot et tv-nav.js se décident au chargement : on recharge.
      location.reload();
    });
  }
  const perfMode = $("set-perf-mode");
  if (perfMode) {
    perfMode.value = _Settings.perf || "auto";
    perfMode.addEventListener("change", () => { _Settings.perf = perfMode.value; _saveAppSettings(); _applyAppSettings(); });
  }

  // ── Taille des affiches
  const cardSize = $("set-card-size");
  if (cardSize) { cardSize.value = _Settings.cardSize; cardSize.addEventListener("change", () => { _Settings.cardSize = cardSize.value; _saveAppSettings(); _applyAppSettings(); }); }

  const detailSize = $("set-detail-size");
  if (detailSize) { detailSize.value = _Settings.detailSize || "normal"; detailSize.addEventListener("change", () => { _Settings.detailSize = detailSize.value; _saveAppSettings(); _applyAppSettings(); }); }

  // ── Fond animé (aurora)
  const animBg = $("set-anim-bg");
  if (animBg) { animBg.checked = !!_Settings.animBg; animBg.addEventListener("change", () => { _Settings.animBg = animBg.checked; _saveAppSettings(); _applyAppSettings(); }); }

  // ── Réduire la barre latérale par défaut
  const sbCollapse = $("set-sidebar-collapsed");
  // ── Style de l'interface (Netflix / Classique) et forme des cartes des rangées
  const navStyle = $("set-nav-style");
  if (navStyle) {
    navStyle.value = _Settings.navStyle === "top" ? "top" : "side";
    navStyle.addEventListener("change", () => {
      _Settings.navStyle = navStyle.value; _Settings.navV = 2; _saveAppSettings(); _applyAppSettings();
      try { _cvTopbarReset(); _cvSyncNavState(App.view); } catch (_) {}
    });
  }
  const amb = $("set-ambiance");
  if (amb) {
    amb.checked = _Settings.ambiance !== false;
    amb.addEventListener("change", () => { _Settings.ambiance = amb.checked; _saveAppSettings(); _applyAppSettings(); });
  }
  const cardStyle = $("set-card-style");
  if (cardStyle) {
    cardStyle.value = _Settings.cardStyle === "poster" ? "poster" : "landscape";
    cardStyle.addEventListener("change", () => {
      _Settings.cardStyle = cardStyle.value; _saveAppSettings();
      App._homeStale = true;                  // rangées redessinées au prochain passage
      toast(cardStyle.value === "poster" ? "Rangées en affiches" : "Rangées en vignettes paysage");
    });
  }
  if (sbCollapse) { sbCollapse.checked = !!_Settings.sidebarCollapsed; sbCollapse.addEventListener("change", () => { _Settings.sidebarCollapsed = sbCollapse.checked; _saveAppSettings(); const sb = $("sidebar"); if (sb) sb.classList.toggle("collapsed", sbCollapse.checked); }); }

  // ── Réinitialiser les paramètres
  const btnReset = $("btn-reset-settings");
  if (btnReset) btnReset.addEventListener("click", async () => {
    if (!(await CvDialog.confirm({
      title: "Réinitialiser tes réglages ?",
      body: "L'apparence, la lecture et les sous-titres reviennent aux valeurs par défaut sur cet appareil. La page se recharge.",
      confirmLabel: "Réinitialiser", danger: true,
    }))) return;
    for (const key of ["cv_quality_max", "cv_player_4k", "cv_player_vol", "cv_player_speed",
      "cv_player_fit", "cv_player_time", "cv_auto_subs3", "cv_auto_subs2", "cv_auto_subs", "cv_live_subs", "cv_sub"])
      localStorage.removeItem(key);
    _Settings = { ..._SETTINGS_DEF };
    _saveAppSettings(); _applyAppSettings();
    await window.CvAppearance?.set("default");
    window.CvMusicPiPPreference?.reset();
    _syncPlayerPrefs();
    location.reload();
  });

  // ── Reduce animations
  const noAnim = $("set-no-anim");
  if (noAnim) { noAnim.checked = _Settings.noAnim; noAnim.addEventListener("change", () => { _Settings.noAnim = noAnim.checked; _saveAppSettings(); _applyAppSettings(); }); }

  // ── Default quality
  const qual = $("set-quality");
  if (qual) {
    // la valeur affichée suit aussi un choix fait DANS le lecteur (plafond cv_quality_max)
    _Settings.defaultQuality = _qualityFromPlayer();
    qual.value = _Settings.defaultQuality;
    qual.addEventListener("change", () => { _Settings.defaultQuality = qual.value; _saveAppSettings(); _syncPlayerPrefs("quality"); });
  }

  // ── Volume
  const vol = $("set-volume"), volVal = $("set-volume-val");
  if (vol) {
    // Piste « lue » du curseur (§6.18) : --p = part remplie, en accent
    const paint = () => { vol.style.setProperty("--p", (+vol.value / 100).toFixed(3)); vol.setAttribute("aria-valuetext", vol.value + " %"); };
    vol.value = _Settings.volume;
    if (volVal) volVal.textContent = _Settings.volume + " %";
    paint();
    vol.addEventListener("input", () => { _Settings.volume = +vol.value; if (volVal) volVal.textContent = _Settings.volume + " %"; paint(); _saveAppSettings(); _syncPlayerPrefs("volume"); });
  }

  // ── Auto resume
  const resume = $("set-resume");
  if (resume) { resume.checked = _Settings.autoResume; resume.addEventListener("change", () => { _Settings.autoResume = resume.checked; _saveAppSettings(); }); }

  // ── Sous-titres v4 (js/subtitles.js) : panneau complet généré depuis un schéma,
  //    réglages partagés avec le lecteur (CvSubs, clé « cv_sub »), aperçu animé.
  _cvsBuildSubs();
  _cvsSegmentSelects();                    // après les valeurs posées ci-dessus

  // ── Scan automatique
  const autoScan = $("set-auto-scan");
  if (autoScan) {
    autoScan.checked = _Settings.autoScan !== false;
    autoScan.addEventListener("change", () => {
      _Settings.autoScan = autoScan.checked; _saveAppSettings();
      toast(autoScan.checked ? "Scan automatique activé (" + (_Settings.scanIntervalMin || 10) + " min)" : "Scan automatique désactivé");
    });
  }
  // ── Fréquence du scan auto
  const scanInt = $("set-scan-interval");
  if (scanInt) {
    scanInt.value = String(_Settings.scanIntervalMin || 10);
    scanInt.addEventListener("change", () => {
      _Settings.scanIntervalMin = +scanInt.value; _saveAppSettings(); _armAutoScan();
      toast("Scan automatique toutes les " + _Settings.scanIntervalMin + " min");
    });
  }
  _refreshLastScanLabel();
  const btnScanNow = $("btn-scan-now");
  if (btnScanNow) btnScanNow.addEventListener("click", () => {
    _refreshLastScanLabel();
    runAutoScan(true);
  });

  // ── Refresh library
  const btnRefresh = $("btn-refresh-lib");
  if (btnRefresh) btnRefresh.addEventListener("click", async () => {
    btnRefresh.disabled = true; btnRefresh.setAttribute("aria-busy", "true"); btnRefresh.textContent = "Rechargement…";
    try {
      await _reloadLibrary();
      loadLibStats();
      toast("Catalogue rechargé (" + App.movies.length.toLocaleString(cvI18n.loc("fr-FR")) + " films)", "success");
    } catch (e) {
      toast("Rechargement impossible : " + (e.message || "erreur réseau"), "error");
    } finally { btnRefresh.disabled = false; btnRefresh.removeAttribute("aria-busy"); btnRefresh.textContent = "Recharger le catalogue"; }
  });

  // ── Purge du cache TMDB (admin — cache-12)
  // Appelle la VRAIE route (POST /api/admin/clear-cache {"scope":"tmdb"}, admin
  // seulement : réponses TMDB et dérivées + caches mémoire — RT, Spotify, tendances et
  // BO sont gardés) et dit la vérité : succès avec le nombre d'entrées purgées, 403 =
  // réservé à l'admin, autre erreur = message d'échec. Le catalogue en mémoire n'est
  // plus jamais vidé : on le recharge ensuite depuis le serveur.
  const btnClear = $("btn-clear-cache");
  if (btnClear) btnClear.addEventListener("click", async () => {
    if (!(await CvDialog.confirm({
      title: "Purger le cache TMDB ?",
      body: "Fiches, affiches et bandes-annonces seront re-téléchargées au fil de la navigation.",
      confirmLabel: "Purger", danger: true,
    }))) return;
    btnClear.disabled = true;
    try {
      const r = await API.adminClearCache("tmdb");
      toast(`Cache TMDB purgé (${(r && r.cleared) || 0} entrées)`, "success");
      _reloadLibrary().catch(() => {});
    } catch (e) {
      const st = String((e && e.message) || "");
      toast(st.startsWith("403") ? "Réservé à l'administrateur"
          : st.startsWith("404") ? "Purge indisponible sur ce serveur"
          : "Échec de la purge : " + (st || "erreur réseau"), "error");
    } finally { btnClear.disabled = false; }
  });
  _applyRoleVisibility();

  // ── Whisper status button
  const btnW = $("btn-whisper-status");
  if (btnW) btnW.addEventListener("click", loadWhisperStatus);
}

async function loadWhisperStatus() {
  if (!_isAdminUser()) return;
  const countEl = $("whisper-count"), logEl = $("whisper-log");
  try {
    const d = await API.get("/api/whisper-status");
    if (countEl) countEl.textContent = d.count > 0 ? `${(+d.count).toLocaleString(cvI18n.loc("fr-FR"))} fichiers` : (d.available ? "Aucun pour l'instant" : "Dossier de sortie indisponible");
    if (logEl) {
      if (d.log) { logEl.textContent = d.log; logEl.classList.remove("hidden"); logEl.scrollTop = logEl.scrollHeight; }
      else logEl.classList.add("hidden");
    }
  } catch (_) { if (countEl) countEl.textContent = "Indisponible"; }
}

/* Rubrique « Stockage » : un partage par ligne (nom, en ligne / hors ligne, espace),
   lus sur /api/storage — plus AUCUN nom de partage ni adresse en dur (WSEC-09). */
function _diskClass(p) { return p >= 95 ? "is-full" : p >= 80 ? "is-warn" : "is-ok"; }
function _fmtTo(b) { const t = (+b || 0) / 1e12; return (t < 10 ? t.toFixed(2) : t.toFixed(1)).replace(".", ",") + " To"; }
function _cvsMeter(pct, cls) {
  const p = Math.max(0, Math.min(100, +pct || 0)) / 100;
  return `<div class="cvs-meter ${cls || ""}" role="presentation"><div class="cvs-meter__fill" style="--p:${p.toFixed(3)}"></div></div>`;
}
async function loadStorageInfo() {
  const wrap = $("sx-disks"); if (!wrap || !_isAdminUser()) return;
  if (!wrap.children.length) wrap.innerHTML = cvsSkeleton("list", 4);
  try {
    const d = await API.get("/api/storage");
    const sum = $("sx-storage-summary");
    if (sum) sum.textContent =
      `${_fmtTo(d.used)} utilisés sur ${_fmtTo(d.total)} · ${_fmtTo(d.free)} libres · ${d.online_count} partage(s) en ligne sur ${d.disk_count}`;
    const sf = $("sx-storage-bar-fill");
    if (sf) { sf.style.setProperty("--p", ((+d.pct || 0) / 100).toFixed(3)); sf.parentElement.className = "cvs-meter cvs-meter--lg " + _diskClass(d.pct); }
    wrap.innerHTML = (d.disks || []).map(x => {
      const cls = _diskClass(x.pct);
      // Un partage « serie1 » (minuscules) est rangé « films » par un ancien serveur :
      // on ne montre alors pas un « 0 films » trompeur.
      const isSer = x.kind === "series" || /s[ée]rie/i.test(x.name || "");
      const unit = isSer ? "épisodes" : "films";
      const countTxt = (isSer && x.kind !== "series") ? "" : `${(x.count || 0).toLocaleString(cvI18n.loc("fr-FR"))} ${unit}`;
      const state = x.online
        ? `<span class="cvs-pill cvs-pill--ok">En ligne</span>`
        : `<span class="cvs-pill cvs-pill--warning">${_CVS_IC.cloudOff}Hors ligne</span>`;
      const meta = x.online
        ? [countTxt, `${_fmtTo(x.used)} sur ${_fmtTo(x.total)}`].filter(Boolean).join(" · ")
        : [countTxt && countTxt + " indexés", "partage injoignable"].filter(Boolean).join(" · ");
      return `<div class="cvs-disk${x.online ? "" : " is-offline"}">
        <div class="cvs-disk__head">
          <span class="cvs-disk__name">${esc(x.name)}</span>${state}
          <span class="cvs-disk__pct cv-tnum ${cls}">${x.online ? x.pct + " %" : ""}</span>
        </div>
        ${_cvsMeter(x.online ? x.pct : 0, cls)}
        <div class="cvs-disk__meta">${meta}</div>
      </div>`;
    }).join("");
  } catch (e) {
    cvsStateInto(wrap, { kind: "error", title: "Stockage indisponible", text: "Le serveur n'a pas répondu.", action: "Réessayer", admin: String(e && e.message || e) }, loadStorageInfo);
  }
}

/* Carte « Système serveur » : CPU, RAM, OS, uptime… */
function _fmtUptime(s) {
  if (!s) return "—";
  const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
  if (d) return `${d}j ${h}h`;
  if (h) return `${h}h ${m}min`;
  return `${m} min`;
}
async function loadSystemInfo() {
  const el = $("sx-system"); if (!el || !_isAdminUser()) return;
  if (!el.children.length) el.innerHTML = cvsSkeleton("list", 5);
  try {
    const d = await API.get("/api/system");
    const ramU = (d.ram_used / 1e9).toFixed(1).replace(".", ","), ramT = (d.ram_total / 1e9).toFixed(0);
    const kv = (k, v) => `<div class="cvs-kv"><span class="cvs-kv__k">${k}</span><span class="cvs-kv__v">${v}</span></div>`;
    const gauge = (k, sub, pct) => `<div class="cvs-gauge"><div class="cvs-kv"><span class="cvs-kv__k">${k}<span class="cvs-kv__sub">${sub}</span></span><span class="cvs-kv__v cv-tnum ${_diskClass(pct)}">${pct} %</span></div>${_cvsMeter(pct, _diskClass(pct))}</div>`;
    const tool = (ok, name) => `<span class="cvs-pill ${ok ? "cvs-pill--ok" : "cvs-pill--warning"}">${ok ? _CVS_IC.check : _CVS_IC.cloudOff}${name}</span>`;
    el.innerHTML =
      gauge("Processeur", `${d.cpu_cores} cœurs`, d.cpu_pct) +
      gauge("Mémoire vive", `${ramU} sur ${ramT} Go`, d.ram_pct) +
      kv("Système", esc(d.os || "—")) +
      kv("Machine", esc(d.hostname || "—")) +
      kv("En ligne depuis", _fmtUptime(d.uptime)) +
      kv("Python", esc(d.python || "—")) +
      kv("Outils", `<span class="cvs-pills">${tool(d.ffmpeg, "ffmpeg")}${tool(d.ytdlp, "yt-dlp")}</span>`);
  } catch (e) {
    cvsStateInto(el, { kind: "error", title: "Système indisponible", text: "Le serveur n'a pas répondu.", action: "Réessayer", admin: String(e && e.message || e) }, loadSystemInfo);
  }
}

/* Rubrique « Bibliothèque » : chiffres clés et genres les plus présents */
async function loadLibStats() {
  const el = $("sx-libstats"); if (!el || !_isAdminUser()) return;
  if (!el.children.length) el.innerHTML = cvsSkeleton("list", 2);
  try {
    const d = await API.get("/api/library-stats");
    const hours = Math.round(d.runtime_min / 60);
    const fr = n => (n || 0).toLocaleString(cvI18n.loc("fr-FR"));
    const stat = (n, l) => `<div class="cvs-stat"><span class="cvs-stat__n cv-tnum">${n}</span><span class="cvs-stat__l">${l}</span></div>`;
    const maxPct = Math.max(1, ...(d.top_genres || []).map(g => +g.pct || 0));
    el.innerHTML =
      `<div class="cvs-stats">` +
        stat(fr(d.movies), "films") + stat(fr(d.shows), "séries") + stat(fr(d.episodes), "épisodes") +
        stat(fr(hours) + " h", "de contenu") + stat(String(d.avg_rating || 0).replace(".", ","), "note moyenne") + stat(fr(d.genre_count), "genres") +
      `</div>` +
      ((d.top_genres || []).length ? `<h3 class="cvs-subhead">Genres les plus présents</h3><div class="cvs-bars">` +
        (d.top_genres || []).map(g =>
          `<div class="cvs-bar"><span class="cvs-bar__k">${esc(g.name)}</span>${_cvsMeter(g.pct / maxPct * 100, "cvs-meter--accent")}<span class="cvs-bar__v cv-tnum">${fr(g.count)}</span></div>`).join("") + `</div>` : "");
  } catch (e) {
    cvsStateInto(el, { kind: "error", title: "Statistiques indisponibles", text: "Le serveur n'a pas répondu.", action: "Réessayer", admin: String(e && e.message || e) }, loadLibStats);
  }
}

/* ══════════════════════════ DEMANDER UN FILM ═══════════════════ */
/* Demandes (WSEC-11/12) : recherche TMDB en grille d'affiches avec le bouton
   TOUJOURS visible sous l'affiche (Demander / Déjà demandé / Regarder), puis la liste
   des demandes en lignes compactes filtrées par chips, plus récentes en premier
   dans « Toutes », statut en segments, mise à jour optimiste + toast « Annuler »,
   pagination par 30. */
let _rqInited = false, _rqIsAdmin = false, _rqAll = [], _rqFilter = null, _rqSearchTimer = null, _rqShown = 30, _rqLoaded = false;
const _RQ_PAGE = 30;
let _rqLoadSeq = 0;
document.addEventListener("cv:request-created", event => {
  const row = event.detail;
  ++_rqLoadSeq;
  _rqAll = [row, ..._rqAll.filter(item => item.id !== row.id)];
  if (!_rqMatches(row, _rqFilter || "all")) _rqFilter = "all";
  _rqShown = _RQ_PAGE;
  _rqRenderTabs(); _rqRenderList(); _rqUpdateBadge();
  if (App.view === "requests") loadRequests();
});

function initRequestsPage() {
  loadRequests();
  if (_rqInited) return;
  _rqInited = true;
  const inp = $("rq-search-input");
  if (inp) {
    inp.addEventListener("input", () => {
      clearTimeout(_rqSearchTimer);
      const v = inp.value.trim();
      if (v.length < 2) { $("rq-results").innerHTML = ""; _rqSpin(false); return; }
      _rqSpin(true);
      _rqSearchTimer = setTimeout(() => _rqRunSearch(v), 380);
    });
  }
}

function _rqSpin(on) { const s = $("rq-spin"); if (s) s.classList.toggle("hidden", !on); }

async function _rqRunSearch(q) {
  const box = $("rq-results"); if (!box) return;
  try {
    const [data] = await Promise.all([API.tmdbSearch(q), CvHouseholdRequests.refresh()]);
    _rqSpin(false);
    const inp = $("rq-search-input");
    if (inp && inp.value.trim() !== q) return;            // réponse périmée (frappe entre-temps)
    const res = data.results || [];
    box.innerHTML = res.length
      ? `<p class="cvs-results-count">${res.length} résultat${res.length > 1 ? "s" : ""} pour « ${esc(q)} »</p><div class="rq-results-grid" role="list">${res.map(_rqResultCard).join("")}</div>`
      : cvsState({ icon: "search", title: "Aucun résultat", text: `Rien trouvé pour « ${q} ». Vérifie l'orthographe ou essaie le titre original.` });
  } catch (e) {
    _rqSpin(false);
    cvsStateInto(box, { kind: "error", title: "Recherche impossible", text: "Le service de fiches ne répond pas pour le moment.", action: "Réessayer", admin: String(e && e.message || e) }, () => _rqRunSearch(q));
  }
}

function _rqResultCard(it) {
  const poster = it.poster_path ? API.imageUrl(it.poster_path, "w342") : "";
  const typeLabel = it.media_type === "tv" ? "Série" : "Film";
  const meta = [typeLabel, it.year || ""].filter(Boolean).join(" · ");
  const rating = it.vote_average ? `<span class="rq-card-rating"><span aria-hidden="true">★</span> ${String(it.vote_average).replace(".", ",")}</span>` : "";
  let action, badge = "";
  const status = CvHouseholdRequests.status(it.tmdb_id, it.media_type);
  if (it.in_library) {
    action = `<button type="button" class="cv-btn cv-btn--sm rq-ask-btn rq-watch-btn" data-watch="${it.media_type}" data-tmdb="${it.tmdb_id}">${_CVS_IC.play}<span>Regarder</span></button>`;
    badge = `<span class="cv-badge cv-badge--watched rq-inlib-tag">Dans la biblio</span>`;
  } else {
    const payload = encodeURIComponent(JSON.stringify({
      tmdb_id: it.tmdb_id, media_type: it.media_type, title: it.title,
      original_title: it.original_title || "",
      year: it.year, poster_path: it.poster_path, overview: it.overview,
    }));
    if (status) {
      const st = RQ_STATUS[status] || RQ_STATUS.pending;
      badge = `<span class="cv-badge rq-status-badge ${st.cls}">${esc(st.label)}</span>`;
    }
    action = `<button type="button" class="cv-btn cv-btn--sm rq-ask-btn" ${status ? "disabled" : ""} data-payload="${payload}" >${CvHouseholdRequests.label(it.tmdb_id, it.media_type, "Demander", 0, 0, true)}</button>`;
  }
  const initials = esc(String(it.title || "?").slice(0, 40));
  return `<div class="rq-card${it.in_library ? " rq-card-inlib" : ""}" role="listitem" data-rqd-tmdb="${it.tmdb_id}" data-rqd-type="${it.media_type}">
    <div class="rq-card-poster" tabindex="0" role="button" data-cvs-key aria-label="Voir la fiche de ${esc(it.title)}">
      ${poster ? `<img src="${poster}" alt="" loading="lazy" decoding="async"/>` : `<div class="rq-card-noposter" style="--h:${cvsHue(it.title)}"><span>${initials}</span></div>`}
      ${badge}
    </div>
    <div class="rq-card-title" title="${esc(it.title)}">${esc(it.title)}</div>
    <div class="rq-card-meta">${esc(meta)}${rating}</div>
    ${action}
  </div>`;
}

/* Trouve un titre dans la bibliothèque locale par tmdb_id → permet d'ouvrir la page détail */
function _rqFindInLibrary(tmdbId, mediaType) {
  if (!tmdbId) return null;
  tmdbId = +tmdbId;
  if (mediaType === "tv") {
    const s = (App.series || []).find(x => +x.tmdb_id === tmdbId);
    return s ? { type: "show", showKey: s.show_key } : null;
  }
  const m = (App.movies || []).find(x => +x.tmdb_id === tmdbId);
  return m ? { type: "movie", fp: m.file_path } : null;
}

/* clic « Regarder » (résultat déjà dispo ou demande ajoutée) → ouvre la page détail in-app */
document.addEventListener("click", (e) => {
  const wb = e.target.closest(".rq-watch-btn, .rq-watch-lib");
  if (!wb) return;
  e.preventDefault();
  // Contrat R1 : le serveur fournit file_path / show_key du titre présent ; repli sur
  // le catalogue chargé (ancien serveur, résultats de recherche).
  if (wb.dataset.fp) { openMovieDetail(wb.dataset.fp); return; }
  if (wb.dataset.sk) { openSeriesDetail(wb.dataset.sk); return; }
  const lib = _rqFindInLibrary(wb.dataset.tmdb, wb.dataset.watch);
  if (!lib) return;
  if (lib.type === "movie") openMovieDetail(lib.fp);
  else                       openSeriesDetail(lib.showKey);
});

/* clic « Demander » (délégué) */
document.addEventListener("click", async (e) => {
  const btn = e.target.closest(".rq-ask-btn");
  if (!btn) return;
  e.preventDefault();
  let item; try { item = JSON.parse(decodeURIComponent(btn.dataset.payload)); } catch (_) { return; }
  btn.disabled = true; btn.setAttribute("aria-busy", "true");
  try {
    await API.requestCreate(item);
    toast(`« ${item.title} » demandé`, "success");
  } catch (err) {
    const duplicate = /^409\b/.test(String(err.message));
    toast(duplicate ? "Déjà demandé dans le foyer" : (/^400\b/.test(String(err.message)) ? "Demande refusée. Vérifie si le titre est déjà dans la bibliothèque." : "Impossible d’envoyer la demande. Réessaie dans un instant."), duplicate ? "info" : "error");
  } finally {
    btn.removeAttribute("aria-busy");
    CvHouseholdRequests.paint(btn);
  }
});

async function loadRequests() {
  const seq = ++_rqLoadSeq, session = Auth.token;
  const listEl = $("rq-list");
  if (listEl && !_rqLoaded) {
    if (_rqAll.length) { _rqRenderTabs(); _rqRenderList(); }
    else listEl.innerHTML = cvsSkeleton("rows", 4);
  }
  try {
    const data = await API.requests();
    if (seq !== _rqLoadSeq || Auth.token !== session) return;
    CvHouseholdRequests.replace(data.household);
    _rqIsAdmin = !!data.is_admin;
    _rqAll = data.requests || [];
    _rqLoaded = true;
    if (_rqFilter === null) _rqFilter = "all";
    const titleEl = $("rq-list-title"); if (titleEl) titleEl.textContent = _rqIsAdmin ? "Toutes les demandes" : "Mes demandes";
    const subEl = $("rq-sub"); if (subEl) subEl.textContent = _rqIsAdmin
      ? "Traite les demandes de la famille : statut, lien pour regarder, suppression."
      : "Cherche un film ou une série et demande son ajout à la bibliothèque.";
    _rqRenderTabs();
    _rqRenderList();
    _rqUpdateBadge();
  } catch (e) {
    if (seq !== _rqLoadSeq || Auth.token !== session) return;
    if (listEl && _rqAll.length) {
      _rqRenderTabs(); _rqRenderList();
      const retry = document.createElement("button");
      retry.type = "button"; retry.className = "cv-btn cv-btn--secondary";
      retry.textContent = "Actualisation impossible · Réessayer";
      retry.addEventListener("click", loadRequests);
      listEl.prepend(retry);
    } else if (listEl) cvsStateInto(listEl, /^401\b/.test(String(e && e.message))
      ? { icon: "users", title: "Connecte-toi pour voir tes demandes" }
      : { kind: "error", title: "Demandes indisponibles", text: "Le serveur n'a pas répondu.", action: "Réessayer", admin: String(e && e.message || e) }, loadRequests);
  }
}

const RQ_STATUS = {
  pending:   { label: "En attente",  cls: "st-pending" },
  accepted:  { label: "Acceptée",    cls: "st-accepted" },
  added:     { label: "Ajoutée",     cls: "st-added" },
  refused:   { label: "Refusée",     cls: "st-refused" },
  not_found: { label: "Introuvable", cls: "st-notfound" },
};
// Ordre du sélecteur de statut (admin)
const _RQ_ORDER = ["pending", "accepted", "added", "refused", "not_found"];

// Chip de filtre (§6.6) : sélection = accent-soft + coche ; compteur à droite
function _cvsChip(key, label, count, on, attr) {
  return `<button type="button" class="cv-chip${on ? " is-on" : ""}" ${attr}="${key}" aria-pressed="${on ? "true" : "false"}">` +
    `<span class="cv-chip__check" aria-hidden="true">${_CVS_IC.check}</span><span>${esc(label)}</span>` +
    (count != null ? `<span class="cv-chip__count cv-tnum">${count}</span>` : "") + `</button>`;
}

function _rqMatches(r, f) {
  if (f === "all") return true;
  if (f === "todo") return r.status === "pending" || r.status === "accepted";
  return r.status === f;
}

function _rqRenderTabs() {
  const tabs = $("rq-tabs"); if (!tabs) return;
  const defs = _rqIsAdmin
    ? [["all", "Toutes"], ["todo", "À traiter"], ["pending", "En attente"], ["accepted", "Acceptées"], ["added", "Ajoutées"], ["refused", "Refusées"], ["not_found", "Introuvables"]]
    : [["all", "Toutes"], ["pending", "En attente"], ["accepted", "Acceptées"], ["added", "Ajoutées"], ["refused", "Refusées"], ["not_found", "Introuvables"]];
  tabs.innerHTML = defs.map(([k, label]) => {
    const n = _rqAll.filter(r => _rqMatches(r, k)).length;
    return (n || k === _rqFilter || k === "all" || k === "todo") ? _cvsChip(k, label, n, _rqFilter === k, "data-f") : "";
  }).join("");
  tabs.querySelectorAll(".cv-chip").forEach(t => t.addEventListener("click", () => {
    _rqFilter = t.dataset.f; _rqShown = _RQ_PAGE; _rqRenderTabs(); _rqRenderList();
  }));
}

function _rqRenderList() {
  const el = $("rq-list"); if (!el) return;
  const items = _rqAll.filter(r => _rqMatches(r, _rqFilter || "all"));
  if (_rqFilter === "all") items.sort((a, b) => b.created_at - a.created_at || b.id - a.id);
  if (!items.length) {
    el.innerHTML = _rqAll.length
      ? cvsState({ icon: "inbox", title: _rqFilter === "todo" ? "Rien à traiter" : "Aucune demande ici", text: _rqFilter === "todo" ? "Toutes les demandes ont reçu une réponse." : "Aucune demande dans cette catégorie." })
      : cvsState({ icon: "film", title: "Aucune demande pour l'instant", text: "Cherche un titre ci-dessus pour demander son ajout." });
    return;
  }
  const page = items.slice(0, _rqShown);
  el.innerHTML = page.map(_rqListRow).join("") +
    (items.length > page.length ? `<button type="button" class="cv-btn cv-btn--secondary cvs-more" id="rq-more">Afficher plus (${items.length - page.length})</button>` : "");
  _rqBindRowActions(el);
  const more = $("rq-more");
  if (more) more.addEventListener("click", () => { _rqShown += _RQ_PAGE; _rqRenderList(); });
}

function _rqFmtDate(ts) {
  if (!ts) return "";
  return new Date(ts * 1000).toLocaleDateString(cvI18n.loc("fr-FR"), { day: "numeric", month: "short", year: "numeric" });
}

// Sélecteur de statut (admin) : segments, le statut courant est « rempli » (§6.6)
function _rqStatusSeg(r) {
  return `<div class="cv-seg cvs-status-seg" role="radiogroup" aria-label="Statut de la demande ${esc(r.title)}">` +
    _RQ_ORDER.map(s => `<button type="button" class="cv-seg__item rq-a" role="radio" data-id="${r.id}" data-act="${s}" aria-checked="${r.status === s ? "true" : "false"}"${r.status === s ? ' tabindex="0"' : ' tabindex="-1"'}>${esc(RQ_STATUS[s].label)}</button>`).join("") +
    `</div>`;
}

/* Texte du bouton « Copier » : fourni par le serveur (titre ORIGINAL + année,
   « The Strangers 2008 ») ; repli pour un ancien serveur : titre de la demande. */
function _rqCopyText(r) {
  if (r && r.copy_text) return r.copy_text;
  let t = String((r && r.title) || "").replace(/\s*\[cass[ée]\]\s*$/i, "");
  if (r && (+r.season || +r.episode)) t = t.split(/\s[–—-]\s/)[0];
  const se = +(r && r.season) || 0, ep = +(r && r.episode) || 0;
  if (se && ep) return `${t} S${String(se).padStart(2, "0")}E${String(ep).padStart(2, "0")}`;
  if (se) return `${t} S${String(se).padStart(2, "0")}`;
  return r && r.year ? `${t} ${r.year}` : t;
}

function _rqListRow(r) {
  const poster = r.poster_path ? API.imageUrl(r.poster_path, "w185") : "";
  const st = RQ_STATUS[r.status] || RQ_STATUS.pending;
  const typeLabel = r.media_type === "tv" ? "Série" : "Film";
  const autoAdded = r.status === "added" && r.auto_added_at ? "ajoutée automatiquement le " + _rqFmtDate(r.auto_added_at) : "";
  const meta = [typeLabel, r.year || "", "demandé le " + _rqFmtDate(r.created_at), autoAdded].filter(Boolean).join(" · ");
  const who = _rqIsAdmin ? ` par <b>${esc(r.username || "?")}</b>` : "";
  // Contrat R1 : `in_library` (+ file_path / show_key) vient du serveur ; repli sur le
  // catalogue déjà chargé pour un ancien serveur.
  const lib = r.in_library === undefined ? _rqFindInLibrary(r.tmdb_id, r.media_type) : null;
  const inLib = r.in_library === true || !!lib;
  let watch = "";
  if (inLib) watch = `<button type="button" class="cv-btn cv-btn--sm rq-watch rq-watch-lib" data-watch="${r.media_type}" data-tmdb="${r.tmdb_id}"${r.file_path ? ` data-fp="${esc(r.file_path)}"` : ""}${r.show_key ? ` data-sk="${esc(r.show_key)}"` : ""}>${_CVS_IC.play}<span>${r.media_type === "tv" ? "Ouvrir" : "Regarder"}</span></button>`;
  else if (r.watch_link) watch = `<a class="cv-btn cv-btn--sm cv-btn--secondary rq-watch" href="${esc(r.watch_link)}" target="_blank" rel="noopener">${_CVS_IC.link}<span>Ouvrir le lien</span></a>`;
  const copyTxt = _rqCopyText(r);
  const copy = `<button type="button" class="cv-iconbtn cv-iconbtn--sm rq-a rq-copy" data-id="${r.id}" data-act="copy" aria-label="Copier « ${esc(copyTxt)} »" title="Copier « ${esc(copyTxt)} »">${_HL_IC.copy}</button>`;
  const libBadge = inLib ? `<span class="cv-badge rq-inlib">Dans la bibliothèque</span>` : "";
  let actions, extra = "";
  if (_rqIsAdmin) {
    actions = `${_rqStatusSeg(r)}
      <button type="button" class="cv-iconbtn cv-iconbtn--sm rq-a" data-id="${r.id}" data-act="linkedit" aria-label="Lien pour regarder" title="Lien pour regarder" aria-expanded="false">${_CVS_IC.link}</button>
      <button type="button" class="cv-iconbtn cv-iconbtn--sm cvs-iconbtn--danger rq-a" data-id="${r.id}" data-act="delete" aria-label="Supprimer la demande" title="Supprimer">${_CVS_IC.trash}</button>`;
    extra = `<div class="rq-link-row hidden" data-for="${r.id}">
        <label class="cv-field cv-focus-field"><span class="cv-sr-only">Lien pour regarder ${esc(r.title)}</span><input class="rq-link-input" type="url" data-id="${r.id}" placeholder="Lien pour regarder (https://…)" value="${esc(r.watch_link || "")}" /></label>
        <button type="button" class="cv-btn cv-btn--accent cv-btn--sm rq-a" data-id="${r.id}" data-act="savelink">Enregistrer</button>
      </div>`;
  } else {
    actions = `<button type="button" class="cv-btn cv-btn--ghost cv-btn--sm rq-a" data-id="${r.id}" data-act="delete-own">Annuler la demande</button>`;
  }
  return `<div class="rq-row ${st.cls}" data-rq-id="${r.id}" data-rqd-tmdb="${r.tmdb_id}" data-rqd-type="${r.media_type}">
    <div class="rq-row-poster">${poster ? `<img src="${poster}" alt="" loading="lazy" decoding="async"/>` : `<div class="rq-card-noposter" style="--h:${cvsHue(r.title)}"></div>`}</div>
    <div class="rq-row-main">
      <div class="rq-row-top"><span class="cv-badge rq-status ${st.cls}">${esc(st.label)}</span>${libBadge}</div>
      <button type="button" class="rq-row-title" data-open-rqd>${esc(r.title)}</button>
      <div class="rq-row-meta">${esc(meta)}${who}</div>
    </div>
    <div class="rq-row-actions">${watch}${copy}${actions}</div>
    ${extra}
  </div>`;
}

/* Remplace UNE ligne (mise à jour optimiste) + compteurs, sans re-rendre les 330. */
function _rqRefreshRow(r) {
  const el = $("rq-list"); if (!el) return;
  const old = el.querySelector(`.rq-row[data-rq-id="${r.id}"]`);
  _rqRenderTabs(); _rqUpdateBadge();
  if (!old) return;
  if (!_rqMatches(r, _rqFilter || "all")) { old.remove(); if (!el.querySelector(".rq-row")) _rqRenderList(); return; }
  const tmp = document.createElement("div"); tmp.innerHTML = _rqListRow(r).trim();
  const row = tmp.firstElementChild; old.replaceWith(row); _rqBindRowActions(row);
}

async function _rqSetStatus(r, status, silent) {
  const before = { status: r.status, watch_link: r.watch_link };
  r.status = status; _rqRefreshRow(r);
  try {
    await API.requestUpdate(r.id, { status });
    CvHouseholdRequests.refresh(true);
    if (silent) return;
    const lbl = { pending: "remise en attente", accepted: "acceptée", added: "marquée ajoutée", refused: "refusée", not_found: "marquée introuvable" }[status] || "mise à jour";
    toast(`Demande ${lbl}`, "success", { action: "Annuler", onAction: () => _rqSetStatus(r, before.status, true) });
  } catch (e) {
    r.status = before.status; _rqRefreshRow(r);
    toast("Le statut n'a pas pu être changé. Réessaie dans un instant.", "error");
  }
}

function _rqBindRowActions(scope) {
  scope.querySelectorAll("[data-open-rqd]").forEach(b => b.addEventListener("click", () => {
    const row = b.closest(".rq-row"); if (row) openRqDetail(row.dataset.rqdTmdb, row.dataset.rqdType);
  }));
  // Segments de statut : ←/→ déplacent la sélection (radiogroup)
  scope.querySelectorAll(".cvs-status-seg").forEach(g => g.addEventListener("keydown", e => {
    if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
    const items = [...g.querySelectorAll(".cv-seg__item")]; const i = items.indexOf(document.activeElement); if (i < 0) return;
    e.preventDefault(); const n = items[(i + (e.key === "ArrowLeft" ? -1 : 1) + items.length) % items.length]; n.focus(); n.click();
  }));
  scope.querySelectorAll(".rq-a").forEach(btn => {
    btn.addEventListener("click", async () => {
      const act = btn.dataset.act;
      const id  = btn.dataset.id;
      const r = _rqAll.find(x => String(x.id) === String(id));
      if (!id || !r) return;
      if (act === "copy") {
        // Pendant le clic (aucun await avant) : le repli http du presse-papiers l'exige.
        const text = _rqCopyText(r);
        Promise.resolve(cvCopyText(text)).then(ok =>
          toast(ok ? `Copié : ${text}` : "Copie impossible dans ce navigateur", ok ? "success" : "error"));
        return;
      }
      if (act === "linkedit") {
        const box = btn.closest(".rq-row").querySelector(".rq-link-row");
        const open = box.classList.toggle("hidden") === false;
        btn.setAttribute("aria-expanded", open ? "true" : "false");
        if (open) { const i = box.querySelector("input"); if (i) i.focus(); }
        return;
      }
      if (act === "delete" || act === "delete-own") {
        if (!(await CvDialog.confirm({ title: act === "delete" ? "Supprimer cette demande ?" : "Annuler ta demande ?", body: `« ${r.title} » sera retiré de la liste.`, confirmLabel: act === "delete" ? "Supprimer" : "Annuler la demande", cancelLabel: "Garder", danger: true }))) return;
        try {
          await API.requestDelete(id);
          CvHouseholdRequests.refresh(true);
          _rqAll = _rqAll.filter(x => x !== r);
          const row = btn.closest(".rq-row"); if (row) row.remove();
          _rqRenderTabs(); _rqUpdateBadge();
          if (!$("rq-list").querySelector(".rq-row")) _rqRenderList();
          toast("Demande supprimée", "success");
        } catch (_) { toast("La suppression a échoué. Réessaie dans un instant.", "error"); }
        return;
      }
      if (act === "savelink") {
        const inp = btn.closest(".rq-row").querySelector(".rq-link-input");
        const link = inp ? inp.value.trim() : "";
        btn.disabled = true;
        try {
          await API.requestUpdate(id, { watch_link: link });
          r.watch_link = link; _rqRefreshRow(r);
          toast(link ? "Lien enregistré" : "Lien retiré", "success");
        } catch (_) { btn.disabled = false; toast("Le lien n'a pas pu être enregistré.", "error"); }
        return;
      }
      if (RQ_STATUS[act] && act !== r.status) _rqSetStatus(r, act);
    });
  });
}

function _rqUpdateBadge() {
  const badge = $("requests-badge"); if (!badge) return;
  const pending = _rqAll.filter(r => r.status === "pending").length;
  if (_rqIsAdmin && pending > 0) { badge.textContent = pending; badge.classList.remove("hidden"); }
  else badge.classList.add("hidden");
}

/* Rafraîchit le badge « en attente » (admin) sans ouvrir la page */
async function refreshRequestsBadge() {
  const seq = _rqLoadSeq, session = Auth.token;
  try {
    const data = await API.requests();
    if (seq !== _rqLoadSeq || Auth.token !== session) return;
    _rqIsAdmin = !!data.is_admin;
    _rqAll = data.requests || [];
    CvHouseholdRequests.replace(data.household);
    _rqUpdateBadge();
  } catch (_) {}
}
window.refreshRequestsBadge = refreshRequestsBadge;

/* ══════════════ BOÎTE À IDÉES (suggestions d'amélioration) ══════════════ */
let _sgIsAdmin = false, _sgAll = [], _sgInited = false, _sgFilter = null, _sgShown = 30, _sgLoaded = false;
const SG_STATUS = {
  new:      { label: "Nouvelle",  cls: "st-pending" },
  planned:  { label: "Planifiée", cls: "st-accepted" },
  done:     { label: "Faite",     cls: "st-added" },
  declined: { label: "Refusée",   cls: "st-refused" },
};
const _SG_ORDER = ["new", "planned", "done", "declined"];

function initSuggestionsPage() {
  loadSuggestions();
  if (_sgInited) return;
  _sgInited = true;
  const input = $("sg-input"), count = $("sg-count"), send = $("sg-send");
  if (input && count) input.addEventListener("input", () => { count.textContent = `${input.value.length} / 2000`; });
  if (send) send.addEventListener("click", sendSuggestion);
  // Admin : le compositeur est replié derrière « Écrire une idée »
  const tg = $("sg-compose-toggle");
  if (tg) tg.addEventListener("click", () => {
    const box = $("sg-compose"); if (!box) return;
    const open = box.classList.toggle("hidden") === false;
    tg.setAttribute("aria-expanded", open ? "true" : "false");
    if (open && input) input.focus();
  });
}

async function sendSuggestion() {
  const input = $("sg-input"), send = $("sg-send");
  if (!input) return;
  const text = input.value.trim();
  if (!text) { toast("Écris ton idée d'abord", "error"); input.focus(); return; }
  send.disabled = true; send.setAttribute("aria-busy", "true"); send.textContent = "Envoi…";
  try {
    const res = await API.suggestionCreate(text);
    if (res && res.ok) {
      input.value = ""; const c = $("sg-count"); if (c) c.textContent = "0 / 2000";
      toast("Merci, ton idée a bien été envoyée", "success");
      loadSuggestions();
    } else { toast((res && res.error) || "L'idée n'a pas pu être envoyée.", "error"); }
  } catch (_) { toast("L'idée n'a pas pu être envoyée. Réessaie dans un instant.", "error"); }
  send.disabled = false; send.removeAttribute("aria-busy"); send.textContent = "Envoyer l'idée";
}

async function loadSuggestions() {
  const listEl = $("sg-list");
  if (listEl && !_sgLoaded) listEl.innerHTML = cvsSkeleton("list", 4);
  try {
    const data = await API.suggestions();
    _sgIsAdmin = !!data.is_admin;
    _sgAll = data.suggestions || [];
    _sgLoaded = true;
    if (_sgFilter === null) _sgFilter = _sgIsAdmin ? "new" : "all";
    const titleEl = $("sg-list-title"); if (titleEl) titleEl.textContent = _sgIsAdmin ? "Toutes les idées" : "Mes idées";
    const subEl = $("sg-sub"); if (subEl) subEl.textContent = _sgIsAdmin
      ? "Les idées de la famille : planifie, marque comme faite ou refuse."
      : "Suggère une amélioration de l'app : chaque idée est lue.";
    // Admin : compositeur replié, filtres visibles
    const tg = $("sg-compose-toggle"), box = $("sg-compose"), tabs = $("sg-tabs");
    if (tg) tg.classList.toggle("hidden", !_sgIsAdmin);
    if (box && _sgIsAdmin && tg && tg.getAttribute("aria-expanded") !== "true") box.classList.add("hidden");
    if (box && !_sgIsAdmin) box.classList.remove("hidden");
    if (tabs) tabs.classList.toggle("hidden", !_sgIsAdmin);
    _sgRenderTabs();
    _sgRenderList();
    _sgUpdateBadge();
  } catch (e) {
    if (listEl) cvsStateInto(listEl, /^401\b/.test(String(e && e.message))
      ? { icon: "users", title: "Connecte-toi pour proposer une idée" }
      : { kind: "error", title: "Idées indisponibles", text: "Le serveur n'a pas répondu.", action: "Réessayer", admin: String(e && e.message || e) }, loadSuggestions);
  }
}

function _sgRenderTabs() {
  const tabs = $("sg-tabs"); if (!tabs || !_sgIsAdmin) return;
  const defs = [["new", "À traiter"], ["planned", "Planifiées"], ["done", "Faites"], ["declined", "Refusées"], ["all", "Toutes"]];
  tabs.innerHTML = defs.map(([k, label]) => {
    const n = k === "all" ? _sgAll.length : _sgAll.filter(s => (s.status || "new") === k).length;
    return _cvsChip(k, label, n, _sgFilter === k, "data-f");
  }).join("");
  tabs.querySelectorAll(".cv-chip").forEach(t => t.addEventListener("click", () => {
    _sgFilter = t.dataset.f; _sgShown = 30; _sgRenderTabs(); _sgRenderList();
  }));
}

function _sgRenderList() {
  const el = $("sg-list"); if (!el) return;
  const items = _sgAll.filter(s => !_sgIsAdmin || _sgFilter === "all" || (s.status || "new") === _sgFilter);
  if (!items.length) {
    el.innerHTML = _sgAll.length
      ? cvsState({ icon: "idea", title: "Rien à traiter", text: "Toutes les idées de cette catégorie ont été vues." })
      : cvsState({ icon: "idea", title: _sgIsAdmin ? "Aucune idée pour l'instant" : "Tu n'as encore proposé aucune idée", text: _sgIsAdmin ? "Les suggestions de la famille arriveront ici." : "Écris-la ci-dessus : elle sera lue." });
    return;
  }
  const page = items.slice(0, _sgShown);
  el.innerHTML = page.map(_sgRow).join("") +
    (items.length > page.length ? `<button type="button" class="cv-btn cv-btn--secondary cvs-more" id="sg-more">Afficher plus (${items.length - page.length})</button>` : "");
  _sgBind(el);
  const more = $("sg-more"); if (more) more.addEventListener("click", () => { _sgShown += 30; _sgRenderList(); });
}

function _sgRow(s) {
  const st = SG_STATUS[s.status] || SG_STATUS.new;
  const who = _sgIsAdmin ? `<span class="rq-row-meta">par <b>${esc(s.username || "?")}</b></span>` : "";
  let actions;
  if (_sgIsAdmin) {
    actions = `<div class="cv-seg cvs-status-seg" role="radiogroup" aria-label="Statut de l'idée">` +
      _SG_ORDER.map(k => `<button type="button" class="cv-seg__item sg-a" role="radio" data-id="${s.id}" data-act="${k}" aria-checked="${(s.status || "new") === k ? "true" : "false"}" tabindex="${(s.status || "new") === k ? 0 : -1}">${esc(SG_STATUS[k].label)}</button>`).join("") +
      `</div><button type="button" class="cv-iconbtn cv-iconbtn--sm cvs-iconbtn--danger sg-a" data-id="${s.id}" data-act="delete" aria-label="Supprimer l'idée" title="Supprimer">${_CVS_IC.trash}</button>`;
  } else {
    actions = `<button type="button" class="cv-btn cv-btn--ghost cv-btn--sm sg-a" data-id="${s.id}" data-act="delete-own">Supprimer</button>`;
  }
  return `<div class="rq-row ${st.cls} sg-row" data-sg-id="${s.id}">
    <div class="rq-row-main">
      <div class="rq-row-top"><span class="cv-badge rq-status ${st.cls}">${esc(st.label)}</span>${who}<span class="rq-row-meta sg-date">${_rqFmtDate(s.created_at)}</span></div>
      <p class="sg-text">${esc(s.text)}</p>
    </div>
    <div class="rq-row-actions">${actions}</div>
  </div>`;
}

function _sgBind(scope) {
  scope.querySelectorAll(".cvs-status-seg").forEach(g => g.addEventListener("keydown", e => {
    if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
    const items = [...g.querySelectorAll(".cv-seg__item")]; const i = items.indexOf(document.activeElement); if (i < 0) return;
    e.preventDefault(); const n = items[(i + (e.key === "ArrowLeft" ? -1 : 1) + items.length) % items.length]; n.focus(); n.click();
  }));
  scope.querySelectorAll(".sg-a").forEach(btn => {
    btn.addEventListener("click", async () => {
      const act = btn.dataset.act;
      const id  = btn.dataset.id;
      const s = _sgAll.find(x => String(x.id) === String(id));
      if (!id || !s) return;
      if (act === "delete" || act === "delete-own") {
        if (!(await CvDialog.confirm({ title: "Supprimer cette idée ?", body: "Elle disparaîtra de la liste.", confirmLabel: "Supprimer", cancelLabel: "Garder", danger: true }))) return;
        try {
          await API.suggestionDelete(id);
          _sgAll = _sgAll.filter(x => x !== s);
          _sgRenderTabs(); _sgRenderList(); _sgUpdateBadge();
          toast("Idée supprimée", "success");
        } catch (_) { toast("La suppression a échoué. Réessaie dans un instant.", "error"); }
        return;
      }
      if (!SG_STATUS[act] || act === (s.status || "new")) return;
      const before = s.status || "new";
      const apply = async (to, silent) => {
        s.status = to; _sgRenderTabs(); _sgRenderList(); _sgUpdateBadge();
        try {
          await API.suggestionUpdate(id, to);
          if (!silent) toast(`Idée ${{ new: "remise à traiter", planned: "planifiée", done: "marquée faite", declined: "refusée" }[to]}`, "success", { action: "Annuler", onAction: () => apply(before, true) });
        } catch (_) {
          s.status = before; _sgRenderTabs(); _sgRenderList(); _sgUpdateBadge();
          toast("Le statut n'a pas pu être changé. Réessaie dans un instant.", "error");
        }
      };
      apply(act);
    });
  });
}

function _sgUpdateBadge() {
  const badge = $("suggestions-badge"); if (!badge) return;
  const fresh = _sgAll.filter(s => s.status === "new").length;
  if (_sgIsAdmin && fresh > 0) { badge.textContent = fresh; badge.classList.remove("hidden"); }
  else badge.classList.add("hidden");
}

async function refreshSuggestionsBadge() {
  try {
    const data = await API.suggestions();
    _sgIsAdmin = !!data.is_admin; _sgAll = data.suggestions || [];
    _sgUpdateBadge();
  } catch (_) {}
}
window.refreshSuggestionsBadge = refreshSuggestionsBadge;

/* ══════════════ FICHE TMDB (info + Demander) ══════════════ */
let _rqdData = null, _rqdNav = false, _rqdSeq = 0, _rqdAfterClose = null, _rqdActorTrigger = null;
function _rqPad2(n){ return String(n).padStart(2, "0"); }
function _rqdDate(iso){ if (!iso) return ""; const d = new Date(iso + "T00:00:00"); if (isNaN(d)) return iso; return d.toLocaleDateString(cvI18n.loc("fr-FR"), { day: "numeric", month: "long", year: "numeric" }); }

function _rqdShow(){ const o = $("rqd-overlay"), seq = _rqdSeq; o.classList.remove("hidden"); requestAnimationFrame(() => { if (seq === _rqdSeq) o.classList.add("visible"); }); }
function closeRqDetail(){
  if (_rqdNav && !window._navApplying) { _rqdNav = false; history.back(); return; }
  _rqdNav = false; ++_rqdSeq;
  const o = $("rqd-overlay"); o.classList.remove("visible");
  setTimeout(() => { if (!o.classList.contains("visible")) o.classList.add("hidden"); }, 220);
  const next = _rqdAfterClose; _rqdAfterClose = null;
  if (typeof next === "function") { o.classList.add("hidden"); setTimeout(next, 0); }
}

async function openRqDetail(tmdbId, mediaType, options = {}){
  if (document.body.classList.contains("cv-actor-open")) options = { ...options, fromActor: true };
  const overlay = $("rqd-overlay");
  if (options.fromActor && overlay.classList.contains("hidden") && window.navPush) {
    _rqdActorTrigger = document.activeElement;
    const depth = window._navStack.length;
    window.navPush(() => closeRqDetail());
    _rqdNav = window._navStack.length > depth;
  }
  const seq = ++_rqdSeq;
  const body = $("rqd-body");
  $("rqd-backdrop").style.backgroundImage = "";
  body.innerHTML = `<div class="rqd-loading"><div class="rq-spin"></div></div>`;
  _rqdShow();
  let d;
  try { [d] = await Promise.all([API.tmdbDetail(mediaType, tmdbId), CvHouseholdRequests.refresh()]); } catch (_) { d = null; }
  if (seq !== _rqdSeq) return;
  if (!d || d.error) { body.innerHTML = `<div class="rqd-loading">Fiche indisponible.</div>`; return; }
  _rqdData = d;
  if (d.backdrop_path) $("rqd-backdrop").style.backgroundImage = `url('${API.imageUrl(d.backdrop_path, "w1280")}')`;
  body.innerHTML = (d.media_type === "tv") ? _rqdRenderTv(d) : _rqdRenderMovie(d);
  _rqdBind();
  // notes Rotten Tomatoes (asynchrone) dans la rangée de scores
  const sess = tmdbId;
  API.rt(d.title || "", d.year || 0, d.media_type === "tv" ? "tv" : "movie").then(rt => {
    const slot = $("rqd-scores");
    if (!slot || !_rqdData || String(_rqdData.tmdb_id) !== String(sess)) return;
    slot.innerHTML = _rtChips(rt, d.vote_average);
  }).catch(() => {});
}

function _rqdActionBtns(d, label) {
  if (d.in_library) return `<button class="rqd-btn rqd-btn-watch" data-watch="${d.media_type}" data-tmdb="${d.tmdb_id}">▶ Regarder maintenant</button>`;
  return `<button class="rqd-btn rqd-btn-ask" data-ask data-season="0" data-episode="0">${CvHouseholdRequests.label(d.tmdb_id, d.media_type, label, 0, 0, true)}</button>
    <button class="rqd-btn rqd-btn-list" data-ask data-mylist data-season="0" data-episode="0">${CvHouseholdRequests.label(d.tmdb_id, d.media_type, "＋ Ma liste", 0, 0, true)}</button>`;
}

// petite ligne « Réalisé par / Créé par » + studios/pays
function _rqdByline(d){
  const parts = [];
  if (d.director) parts.push(`${d.media_type === "tv" ? "Créé par" : "Réalisé par"} <b>${esc(d.director)}</b>`);
  if ((d.companies || []).length) parts.push(esc(d.companies.join(", ")));
  if ((d.countries || []).length) parts.push(esc(d.countries.join(", ")));
  return parts.length ? `<div class="rqd-byline">${parts.join('<span class="rqd-sep">·</span>')}</div>` : "";
}

// bandeau DISTRIBUTION (photos rondes) sur la fiche TMDB
function _rqdCastStrip(d){
  const cast = (d.cast || []).slice(0, 12);
  if (!cast.length) return "";
  return `<div class="rqd-cast-h">Distribution</div><div class="rqd-cast">${cast.map(a => `
    <div class="rqd-actor">
      <div class="rqd-actor-ph">${a.profile_path ? `<img loading="lazy" src="${API.imageUrl(a.profile_path, "w185")}" alt="" onerror="this.remove()">` : `<span class="rqd-actor-init">${esc((a.name || "?").slice(0, 1))}</span>`}</div>
      <span class="rqd-actor-n">${esc(a.name)}</span>
      <span class="rqd-actor-r">${esc(a.character || "")}</span>
    </div>`).join("")}</div>`;
}

// tête COMMUNE de la fiche (film & série, possédé ou non) — v2 « de zéro »
function _rqdHead(d, extra, askLabel){
  const poster = d.poster_path ? API.imageUrl(d.poster_path, "w342") : "";
  const isTv = d.media_type === "tv";
  const pills = [];
  if (d.year) pills.push(`<span class="rqd-pill">${esc(String(d.year))}</span>`);
  if (!isTv && d.runtime) pills.push(`<span class="rqd-pill">${fmtRuntime(d.runtime)}</span>`);
  if (isTv && d.number_of_seasons) pills.push(`<span class="rqd-pill">${d.number_of_seasons} saison${d.number_of_seasons > 1 ? "s" : ""}</span>`);
  if (isTv && d.number_of_episodes) pills.push(`<span class="rqd-pill">${d.number_of_episodes} épisodes</span>`);
  (d.genres || []).slice(0, 3).forEach(g => pills.push(`<span class="rqd-pill rqd-pill-genre">${esc(g)}</span>`));
  const badge = d.in_library
    ? `<span class="rqd-badge rqd-badge-lib">✓ Dans ta bibliothèque</span>`
    : `<span class="rqd-badge rqd-badge-miss">Pas encore sur le serveur</span>`;
  return `<div class="rqd-head">
    <div class="rqd-poster">${poster ? `<img src="${poster}" alt=""/>` : `<div class="rq-card-noposter">${isTv ? "📺" : "🎬"}</div>`}</div>
    <div class="rqd-info">
      <div class="rqd-topline"><span class="rqd-type">${isTv ? "Série" : "Film"}</span>${badge}</div>
      <h2 class="rqd-title">${esc(d.title)}</h2>
      ${d.tagline ? `<div class="rqd-tagline">${esc(d.tagline)}</div>` : ""}
      <div class="rqd-pills">${pills.join("")}</div>
      <div class="rqd-scores" id="rqd-scores">${_rtChips(null, d.vote_average)}</div>
      <div class="rqd-actions">${_rqdActionBtns(d, askLabel)}</div>
      ${_rqdByline(d)}
      ${extra || ""}
      <p class="rqd-overview">${esc(d.overview || "Pas de description disponible.")}</p>
    </div>
  </div>`;
}

function _rqdRenderMovie(d){
  let extra = "";
  if (!d.in_library && !d.released) extra = `<div class="rqd-next rqd-soon">🎬 Pas encore sorti — sortie prévue le <b>${_rqdDate(d.release_date) || "à venir"}</b></div>`;
  return _rqdHead(d, extra, "Demander ce film") + _rqdCastStrip(d);
}

function _rqdRenderTv(d){
  let nextBanner = "";
  if (d.next_episode && d.next_episode.air_date) {
    const ne = d.next_episode;
    nextBanner = `<div class="rqd-next">🗓️ Prochain épisode : <b>S${_rqPad2(ne.season_number)}E${_rqPad2(ne.episode_number)}</b>${ne.name ? " – " + esc(ne.name) : ""} le <b>${_rqdDate(ne.air_date)}</b></div>`;
  } else if (d.status === "Ended" || d.status === "Canceled") {
    nextBanner = `<div class="rqd-next rqd-ended">✔ Série terminée — tous les épisodes sont sortis</div>`;
  }
  const seasonsHtml = (d.seasons || []).map(s => _rqdSeasonRow(s, d.tmdb_id)).join("");
  return _rqdHead(d, nextBanner, "Demander toute la série")
    + _rqdCastStrip(d)
    + `<div class="rqd-seasons-h">Saisons &amp; épisodes <span>— demande une saison ou un épisode précis</span></div>
  <div class="rqd-seasons">${seasonsHtml}</div>`;
}

function _rqdSeasonRow(s, tmdbId){
  const tag = s.released
    ? `<span class="rqd-tag rqd-tag-out">Sortie</span>`
    : `<span class="rqd-tag rqd-tag-soon">À venir${s.air_date ? " · " + _rqdDate(s.air_date) : ""}</span>`;
  return `<div class="rqd-season" data-season="${s.season_number}">
    <div class="rqd-season-head">
      <div class="rqd-season-name">${esc(s.name)}<span class="rqd-season-ep">${s.episode_count} ép.</span></div>
      <div class="rqd-season-right">${tag}
        <button class="rqd-mini rqd-btn-ask" data-ask data-season="${s.season_number}" data-episode="0">${CvHouseholdRequests.label(tmdbId, "tv", "Demander la saison", s.season_number, 0, true)}</button>
        <button class="rqd-mini rqd-toggle-eps">Épisodes ▾</button>
      </div>
    </div>
    <div class="rqd-eps hidden" data-eps="${s.season_number}"></div>
  </div>`;
}

async function _rqdLoadEps(seasonNum, container){
  if (container.dataset.loaded) return;
  container.innerHTML = `<div class="rqd-loading-sm"><div class="rq-spin"></div></div>`;
  try {
    const data = await API.tmdbSeason(_rqdData.tmdb_id, seasonNum);
    const eps = data.episodes || [];
    container.innerHTML = eps.map(e => {
      const tag = e.released
        ? `<span class="rqd-tag rqd-tag-out">Sortie</span>`
        : `<span class="rqd-tag rqd-tag-soon">${e.air_date ? _rqdDate(e.air_date) : "à venir"}</span>`;
      return `<div class="rqd-ep">
        <span class="rqd-ep-num">E${_rqPad2(e.episode_number)}</span>
        <span class="rqd-ep-name">${esc(e.name || "Épisode " + e.episode_number)}</span>
        ${tag}
        <button class="rqd-mini rqd-btn-ask" data-ask data-season="${seasonNum}" data-episode="${e.episode_number}">${CvHouseholdRequests.label(_rqdData.tmdb_id, "tv", "Demander", seasonNum, e.episode_number, true)}</button>
      </div>`;
    }).join("") || `<div class="rqd-loading-sm">Aucun épisode listé.</div>`;
    _rqdBindAsk(container);
    container.dataset.loaded = "1";
  } catch (_) { container.innerHTML = `<div class="rqd-loading-sm">Erreur de chargement.</div>`; }
}

function _rqdBindAsk(scope){
  CvHouseholdRequests.paint(scope);
  scope.querySelectorAll("[data-ask]").forEach(btn => {
    if (btn._bound) return; btn._bound = true;
    btn.addEventListener("click", () => _rqdAsk(btn));
  });
}

function _rqdBind(){
  const body = $("rqd-body");
  body.querySelectorAll(".rqd-toggle-eps").forEach(btn => btn.addEventListener("click", () => {
    const season = btn.closest(".rqd-season"); const sn = +season.dataset.season;
    const eps = season.querySelector(".rqd-eps");
    const show = eps.classList.contains("hidden");
    eps.classList.toggle("hidden");
    btn.textContent = show ? "Épisodes ▴" : "Épisodes ▾";
    if (show) _rqdLoadEps(sn, eps);
  }));
  body.querySelectorAll("[data-watch]").forEach(btn => btn.addEventListener("click", () => {
    const lib = _rqFindInLibrary(btn.dataset.tmdb, btn.dataset.watch);
    if (!lib) return;
    if (_rqdNav && !window._navApplying) {
      const trigger = _rqdActorTrigger;
      _rqdAfterClose = () => _cvOpenActorTitle(lib.type === "movie" ? "movie" : "tv", lib.type === "movie" ? lib.fp : lib.showKey, trigger);
      closeRqDetail(); return;
    }
    closeRqDetail(); if (lib.type === "movie") openMovieDetail(lib.fp); else openSeriesDetail(lib.showKey);
  }));
  _rqdBindAsk(body);
}

async function _rqdAsk(btn){
  const d = _rqdData; if (!d) return;
  const season = +(btn.dataset.season || 0), episode = +(btn.dataset.episode || 0);
  let title = d.title;
  if (episode)     title += ` – S${_rqPad2(season)}E${_rqPad2(episode)}`;
  else if (season) title += ` – Saison ${season}`;
  btn.disabled = true; btn.setAttribute("aria-busy", "true");
  try {
    await API.requestCreate({
      tmdb_id: d.tmdb_id, media_type: d.media_type, title,
      original_title: d.original_title || "",
      year: d.year || 0, poster_path: d.poster_path || "", overview: d.overview || "",
      season, episode,
    });
    toast("Demande envoyée", "success");
  } catch (err) {
    const duplicate = /^409\b/.test(String(err.message));
    toast(duplicate ? "Déjà demandé dans le foyer" : (/^400\b/.test(String(err.message)) ? "Demande refusée. Vérifie si le titre est déjà dans la bibliothèque." : "Impossible d’envoyer la demande. Réessaie dans un instant."), duplicate ? "info" : "error");
  } finally {
    btn.removeAttribute("aria-busy");
    CvHouseholdRequests.paint(btn);
  }
}

/* clic sur une carte/ligne de demande → ouvre la fiche info */
document.addEventListener("click", (e) => {
  if (e.target.closest(".rq-ask-btn, .rq-watch-btn, .rq-watch-lib")) return;
  const card = e.target.closest(".rq-card[data-rqd-tmdb]");
  if (card) { openRqDetail(card.dataset.rqdTmdb, card.dataset.rqdType); return; }
  const row = e.target.closest(".rq-row[data-rqd-tmdb]");
  if (row && !e.target.closest(".rq-a, .rq-link-input, .rq-watch, button, a, input")) {
    openRqDetail(row.dataset.rqdTmdb, row.dataset.rqdType);
  }
});
/* fermeture de la fiche */
(function _bindRqd(){
  const close = $("rqd-close"), ov = $("rqd-overlay");
  if (close) close.addEventListener("click", closeRqDetail);
  if (ov) ov.addEventListener("click", e => { if (e.target === ov) closeRqDetail(); });
  document.addEventListener("keydown", e => { if (e.key === "Escape" && ov && !ov.classList.contains("hidden")) closeRqDetail(); });
})();

/* ══════════════════════════════ INIT ══════════════════════════ */
/* Différé : ce bloc est placé AVANT la définition de `const Auth`,
   `_Settings`, etc. Les exécuter tout de suite lèverait une ReferenceError
   (temporal dead zone). On attend donc que tout le script soit chargé. */
function _cvBoot() {
  (async () => {
    try { _applyAppSettings(); } catch (_) {}
    try { if (_Settings.sidebarCollapsed) { const sb = $("sidebar"); if (sb) sb.classList.add("collapsed"); } } catch (_) {}
    try { _cvApplyPin(); } catch (_) {}      // barre latérale épinglée (≥ 1440)
    try { _armAutoScan(); } catch (_) {}
    try { _initAuthUI(); } catch (_) {}
    let authed = false;
    try { authed = await Auth.init(); } catch (_) {}
    if (authed) {
      loadMovies();
      loadSeries();
      try { _armAutoScan(); } catch (_) {}   // admin seulement (rôle connu après Auth.init)
      // L'URL choisit la vue de départ (#/films, #/musique…) ; accueil sinon.
      try { _cvRouteInitial(); } catch (_) { setView("home"); }
      _syncMusicLikes();
      try { refreshRequestsBadge(); } catch (_) {}
      try { refreshSuggestionsBadge(); } catch (_) {}
    } else {
      _populateAuthWall();   // mur d'affiches + compteurs du login
    }
  })();
}
if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", _cvBoot);
} else {
  setTimeout(_cvBoot, 0);   // script déjà parsé → différer pour initialiser les const
}





/* ══════════════════════════════════════════════════════════════
   AUTH
   ══════════════════════════════════════════════════════════════ */
const Auth = {
  _user: null,
  get user() { return this._user; },
  set user(value) {
    const switched = this._user && this._user.id !== value?.id;
    this._user = value;
      if (switched) {
        ++_homeLoadSeq; App.homeData = null;
        ++_rqLoadSeq; _rqAll = []; _rqFilter = null; _rqLoaded = false; _rqIsAdmin = false;
        $("rq-list")?.replaceChildren(); $("rq-results")?.replaceChildren();
        _endOpening();
        sectionForward.clear(); sectionFocus.clear();
        for (const entry of window._navStack) {
          if (entry.sectionState) { entry.sectionState.filter = null; entry.sectionState.id = ""; entry.sectionState.scroll = 0; }
        }
        if (_soIsOpen()) _closeSearch();
      }
    window.CvMusicPiPPreference?.loadUser(value).catch(() => {});
    document.dispatchEvent(new CustomEvent("cv:auth-changed", { detail: { userId: value?.id || null } }));
  },
  isAdmin: false,   // renseigné par /api/auth/me (champ is_admin)
  libraries: null,  // bibliothèques permises à ce compte (/api/auth/me) ; null = serveur ancien
  get token() {
    // Primary: localStorage. Fallback: cookie (in case localStorage is wiped by Android WebView)
    let t = localStorage.getItem("cv_token");
    if (!t) {
      const m = document.cookie.match(/(?:^|;\s*)cv_token=([^;]+)/);
      if (m) { t = m[1]; localStorage.setItem("cv_token", t); }
    }
    return t || null;
  },
  set token(v) {
    if (v) {
      localStorage.setItem("cv_token", v);
      document.cookie = `cv_token=${v};max-age=2592000;path=/;SameSite=Strict`;
      window.cinevaultDesktop?.refreshOffline?.().catch(() => {});
      API._authExpiredSent = false;   // nouvelle session : on pourra de nouveau signaler une expiration
    } else {
      localStorage.removeItem("cv_token");
      document.cookie = "cv_token=;max-age=0;path=/;SameSite=Strict";
      window.cinevaultDesktop?.logoutOffline?.().catch(() => {});
    }
  },

  async init() {
    if (!this.token) { _showAuthOverlay(); return false; }
    // Retry up to 3 times for true network errors (server starting up)
    // but bail immediately on 401 (invalid token)
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        const r = await fetch("/api/auth/me", { headers: API._headers() });
        if (r.status === 401) {
          // Server says token is explicitly invalid — clear it and stop
          this.token = null;
          this.user  = null;
          _showAuthOverlay();
          return false;
        }
        if (r.ok) {
          const res = await r.json();
          if (res.ok) {
            this.libraries = res.libraries || (res.user && res.user.libraries) || null;
            this.user = res.user;
            this.isAdmin = !!res.is_admin;
            _applyRoleVisibility();
            _hideAuthOverlay();
            _updateUserAvatar();
            _scheduleAutoRecap();
            return true;
          }
        }
        // Non-401 HTTP error — treat like network error and retry
      } catch (_) {
        // True network error (server unreachable) — keep token and retry
      }
      if (attempt < 2) await new Promise(ok => setTimeout(ok, 1500));
    }
    // Server still unreachable after retries — show overlay, keep token for next load
    _showAuthOverlay();
    return false;
  },

  async login(username, password) {
    const res = await API.authLogin({ username, password });
    if (!res.ok) return res.error || "Erreur de connexion.";
    this.token = res.token;
    this.libraries = res.libraries || (res.user && res.user.libraries) || null;
    this.user  = res.user;
    this.isAdmin = !!res.is_admin;
    _hideAuthOverlay();
    _updateUserAvatar();
    _cvEnterAfterSignIn();
    _scheduleAutoRecap();
    _syncMusicLikes();
    // Le rôle (admin) n'est pas toujours dans la réponse de connexion : on le relit.
    API.authMe().then(me => { this.isAdmin = !!(me && me.is_admin); if (me && me.libraries) this.libraries = me.libraries; _applyRoleVisibility(); _armAutoScan(); }).catch(() => {});
    return null;
  },

  async register(username, display_name, password, avatar_color) {
    const res = await API.authRegister({ username, display_name, password, avatar_color });
    if (!res.ok) return res.error || "Erreur d'inscription.";
    this.token = res.token;
    this.libraries = res.libraries || (res.user && res.user.libraries) || null;
    this.user  = res.user;
    _hideAuthOverlay();
    _updateUserAvatar();
    _cvEnterAfterSignIn();
    return null;
  },

  logout(reload = true) {
    if (this.token) API.authLogout().catch(() => {});
    this.token = null;
    this.user  = null;
    if (reload) { location.reload(); }
    else _showAuthOverlay();
  },
};

function _showAuthOverlay() {
  const el = $("auth-overlay");
  if (el) { el.classList.remove("hidden"); }
  _populateAuthWall();
}
function _hideAuthOverlay() {
  const el = $("auth-overlay");
  if (el) el.classList.add("hidden");
}

/* Session expirée (R14) : api.js a reçu un 401 sur un jeton présenté (auth_expired, ou
   jeton confirmé invalide par /api/auth/me) → retour à l'écran de connexion, sans
   recharger la page (le lecteur éventuel est fermé proprement). Après reconnexion,
   Auth.login recharge films, séries et accueil. */
window.addEventListener("cv:auth-expired", () => {
  if (!Auth.token) return;
  try { if (typeof Player !== "undefined" && Player && typeof Player.close === "function") Player.close(); } catch (_) {}
  Auth.token = null;
  API._authExpiredSent = true;   // pas de second signalement avant la reconnexion
  Auth.user = null;
  Auth.isAdmin = false;
  try { _applyRoleVisibility(); _armAutoScan(); } catch (_) {}
  // Cœurs musique du compte sortant : oubliés (un autre compte peut se reconnecter
  // sur ce navigateur) ; _syncMusicLikes les recharge à la connexion.
  try {
    window.MusicLikes.ids = new Set(); window.MusicLikes.loaded = false;
    for (const k of Object.keys(localStorage)) if (k.startsWith("cv_liked_")) localStorage.removeItem(k);
  } catch (_) {}
  toast("Session expirée — reconnecte-toi", "error");
  _showAuthOverlay();
});

/* Mur d'affiches ANIMÉ + compteurs — alimenté par la vraie bibliothèque */
async function _populateAuthWall() {
  const wall = $("auth-wall");
  if (!wall || wall.childElementCount || wall.dataset.filling) return;   // déjà construit / en cours
  wall.dataset.filling = "1";   // verrou synchrone : évite le double remplissage (appels concurrents)
  try {
    const movies = await API.movies();
    const mEl = $("auth-stat-movies");
    if (mEl) mEl.textContent = (movies || []).length.toLocaleString(cvI18n.loc("fr-FR"));

    const posters = (movies || []).filter(m => m.poster_path).map(m => m.poster_path);
    if (posters.length) {
      // Mélange (Fisher-Yates)
      for (let i = posters.length - 1; i > 0; i--) {
        const j = Math.floor(Math.random() * (i + 1));
        [posters[i], posters[j]] = [posters[j], posters[i]];
      }
      const COLS = 11, PER = 6;
      let p = 0;
      const frag = document.createDocumentFragment();
      for (let c = 0; c < COLS; c++) {
        const col = document.createElement("div");
        col.className = "auth-col " + (c % 2 ? "auth-col-down" : "auth-col-up");
        col.style.setProperty("--dur", (52 + (c % 5) * 9) + "s");
        const srcs = [];
        for (let k = 0; k < PER; k++) srcs.push(API.imageUrl(posters[p++ % posters.length], "w342"));
        // duplique la séquence pour un défilement sans couture
        srcs.concat(srcs).forEach(src => {
          const img = document.createElement("img");
          img.className = "auth-col-tile";
          img.decoding = "async";
          img.alt = "";
          img.src = src;
          col.appendChild(img);
        });
        frag.appendChild(col);
      }
      wall.appendChild(frag);
      setTimeout(() => wall.classList.add("loaded"), 80);
      _initAuthParallax();   // le mur d'affiches réagit (doucement) à la souris
    }
  } catch (_) {}

  // Compteur séries (endpoint public)
  try {
    const sEl = $("auth-stat-series");
    if (sEl && sEl.textContent === "—") {
      const series = await API.series();
      sEl.textContent = (series || []).length.toLocaleString(cvI18n.loc("fr-FR"));
    }
  } catch (_) {}
}

/* PARALLAXE du login : le mur d'affiches (et l'aurore, en contre-sens) suivent
   doucement la souris → l'écran de connexion « respire » sous le curseur.
   Coupé sous prefers-reduced-motion. rAF pour rester fluide. */
function _initAuthParallax() {
  const ov = $("auth-overlay");
  if (!ov || ov._parallax) return;
  ov._parallax = true;   // réactivité souris demandée explicitement (ne bouge qu'au mouvement du curseur)
  const vp = document.querySelector(".auth-wall-vp");
  let raf = null, nx = 0, ny = 0;
  const apply = () => {
    raf = null;
    if (vp) vp.style.transform = "translate3d(" + (nx * -32).toFixed(1) + "px," + (ny * -32).toFixed(1) + "px,0)";
  };
  ov.addEventListener("mousemove", (e) => {
    nx = (e.clientX / (window.innerWidth  || 1)) - 0.5;   // -0.5 … 0.5
    ny = (e.clientY / (window.innerHeight || 1)) - 0.5;
    if (!raf) raf = requestAnimationFrame(apply);
  });
  ov.addEventListener("mouseleave", () => { nx = 0; ny = 0; if (!raf) raf = requestAnimationFrame(apply); });
}

function _updateUserAvatar() {
  const btn = $("user-avatar-btn");
  const initEl = $("user-avatar-initials");
  if (!btn || !Auth.user) return;
  btn.style.background = Auth.user.avatar_color || "#4f46e5";
  btn.classList.remove("hidden");
  if (Auth.user.avatar_url) {
    initEl.style.display = "none";
    btn.style.backgroundImage = `url("${Auth.user.avatar_url}")`;
    btn.style.backgroundSize  = "cover";
    btn.style.backgroundPosition = "center";
  } else {
    const initials = (Auth.user.display_name || Auth.user.username || "?")
      .split(" ").map(w => w[0]).join("").toUpperCase().slice(0, 2);
    initEl.textContent = initials;
    initEl.style.display = "";
    btn.style.backgroundImage = "";
  }
}

/* Le propriétaire peut réserver la création de comptes à la maison ou aux invités :
   on le dit avant que la personne remplisse le formulaire (le serveur refuse aussi). */
async function _checkSignupAllowed() {
  const form = $("auth-register-form"), note = $("reg-closed");
  if (!form || !note) return;
  const info = await API.authSignup().catch(() => null);   // serveur ancien : formulaire normal
  const closed = info?.allowed === false;
  note.textContent = closed ? info.reason : "";
  form.classList.toggle("closed", closed);
}

function _initAuthUI() {
  /* Tab switching */
  document.querySelectorAll(".auth-tab").forEach(btn => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".auth-tab").forEach(b => b.classList.remove("active"));
      btn.classList.add("active");
      const tab = btn.dataset.tab;
      $("auth-login-form").classList.toggle("hidden", tab !== "login");
      $("auth-register-form").classList.toggle("hidden", tab !== "register");
      if (tab === "register") _checkSignupAllowed();
    });
  });

  /* Color picker */
  let _selectedColor = _SETTINGS_DEF.accent;
  document.querySelectorAll(".color-dot").forEach(dot => {
    dot.addEventListener("click", () => {
      document.querySelectorAll(".color-dot").forEach(d => d.classList.remove("selected"));
      dot.classList.add("selected");
      _selectedColor = dot.dataset.color;
    });
  });

  /* Login form */
  const loginForm = $("auth-login-form");
  if (loginForm) loginForm.addEventListener("submit", async e => {
    e.preventDefault();
    const btn = loginForm.querySelector("button[type=submit]");
    const errEl = $("login-error");
    if (btn.disabled) return;
    btn.disabled = true; btn.textContent = "Connexion…";
    loginForm.setAttribute("aria-busy", "true");
    errEl.classList.add("hidden");
    try {
      const err = await Auth.login($("login-username").value.trim(), $("login-password").value);
      if (err) { errEl.textContent = err; errEl.classList.remove("hidden"); }
    } catch (_) {
      errEl.textContent = "La connexion a échoué. Tu peux réessayer."; errEl.classList.remove("hidden");
    } finally {
      btn.disabled = false; btn.textContent = "Se connecter";
      loginForm.removeAttribute("aria-busy");
    }
  });

  /* Register form */
  const regForm = $("auth-register-form");
  if (regForm) regForm.addEventListener("submit", async e => {
    e.preventDefault();
    const btn = regForm.querySelector("button[type=submit]");
    const errEl = $("reg-error");
    if (btn.disabled) return;
    btn.disabled = true; btn.textContent = "Création…";
    regForm.setAttribute("aria-busy", "true");
    errEl.classList.add("hidden");
    try {
      const err = await Auth.register($("reg-username").value.trim(), $("reg-displayname").value.trim(),
        $("reg-password").value, _selectedColor);
      if (err) { errEl.textContent = err; errEl.classList.remove("hidden"); }
    } catch (_) {
      errEl.textContent = "La création du compte a échoué. Tu peux réessayer."; errEl.classList.remove("hidden");
    } finally {
      btn.disabled = false; btn.textContent = "Créer mon compte";
      regForm.removeAttribute("aria-busy");
    }
  });

  /* User avatar → quick panel (toggle) */
  const avatarBtn = $("user-avatar-btn");
  if (avatarBtn) {
    avatarBtn.addEventListener("click", e => { e.stopPropagation(); _toggleUserQuickPanel(); });
    $("uqp-shortcuts")?.addEventListener("click", event => {
      if (!event.target.closest("button.uqp-shortcut-btn")) return;
      _cvCloseTopMenus();
      avatarBtn.focus({ preventScroll: true });
    }, { capture: true });
  }
  /* Close quick panel when clicking anywhere else */
  window.addEventListener("keydown", e => {
    const panel = $("user-quick-panel");
    if (!panel || panel.classList.contains("hidden")) return;
    if (e.key === "Escape") {
      e.preventDefault();
      e.stopImmediatePropagation();
      _cvCloseTopMenus();
      avatarBtn?.focus({ preventScroll: true });
    } else if (e.key === "Tab") {
      const controls = _cvFocusables(panel);
      const first = controls[0], last = controls.at(-1);
      const outside = !panel.contains(document.activeElement);
      if (first && (outside || (!e.shiftKey && document.activeElement === last) || (e.shiftKey && document.activeElement === first))) {
        e.preventDefault();
        (e.shiftKey ? last : first).focus({ preventScroll: true });
      }
    }
  }, true);
  document.addEventListener("click", e => {
    const panel = $("user-quick-panel");
    if (panel && !panel.classList.contains("hidden") && !panel.contains(e.target)) {
      panel.classList.add("hidden");
      avatarBtn?.setAttribute("aria-expanded","false");
    }
  });
}

/* ── Quick profile panel ─────────────────────────────────────────────────── */
function _toggleUserQuickPanel() {
  const panel = $("user-quick-panel");
  if (!panel) return;
  if (!panel.classList.contains("hidden")) {
    panel.classList.add("hidden");
    $("user-avatar-btn")?.setAttribute("aria-expanded","false");
    return;
  }
  _cvCloseTopMenus();
  _populateUserQuickPanel();
  panel.classList.remove("hidden");
  $("user-avatar-btn")?.setAttribute("aria-expanded","true");
  panel.classList.add("animating-in");
  if (_cvKeyboardIntent()) _cvFocusables(panel)[0]?.focus({ preventScroll: true });
}

async function _populateUserQuickPanel() {
  if (!Auth.user) return;
  const u = Auth.user;

  /* Avatar */
  const avEl = $("uqp-avatar");
  if (avEl) {
    avEl.style.background = u.avatar_color || "#6366f1";
    if (u.avatar_url) {
      avEl.style.backgroundImage = `url("${u.avatar_url}")`;
      avEl.style.backgroundSize  = "cover";
      avEl.style.backgroundPosition = "center";
      avEl.textContent = "";
    } else {
      avEl.style.backgroundImage = "";
      avEl.textContent = (u.display_name || u.username || "?")
        .split(" ").map(w => w[0]).join("").toUpperCase().slice(0, 2);
    }
  }

  /* Name / handle */
  const nameEl   = $("uqp-name");
  const handleEl = $("uqp-handle");
  if (nameEl)   nameEl.textContent   = u.display_name || u.username || "—";
  if (handleEl) handleEl.textContent = "@" + (u.username || "");

  /* Buttons */
  const profBtn   = $("uqp-profile-btn");
  const logoutBtn = $("uqp-logout-btn");
  if (profBtn) profBtn.onclick = e => { _cvCloseTopMenus(); _cvGo("profile", e.detail === 0); };
  // Dialogue maison (§6.15, WSEC-19) à la place du confirm() natif
  if (logoutBtn) logoutBtn.onclick = async () => {
    _cvCloseTopMenus();
    const ok = window.CvDialog
      ? await CvDialog.confirm({ title: "Se déconnecter ?", body: "Tu devras saisir à nouveau ton mot de passe sur cet appareil.", confirmLabel: "Se déconnecter" })
      : true;
    if (ok) Auth.logout();
  };

  /* Stats (async) */
  try {
    const r = await API.myStats();
    const d = (r && r.stats) || r || {};              // réponse {user, stats} (les chiffres sont dans stats)
    if ($("uqp-stat-movies")) $("uqp-stat-movies").textContent = d.movies_count ?? "—";
    if ($("uqp-stat-series")) $("uqp-stat-series").textContent = d.series_count  ?? "—";
    if ($("uqp-stat-hours"))  $("uqp-stat-hours").textContent  = (d.total_hours != null ? (+d.total_hours).toLocaleString(cvI18n.loc("fr-FR"), { maximumFractionDigits: 1 }) + " h" : "—");
  } catch (_) {}

  /* In-progress (async) */
  try {
    const items = _cleanInProgress(await API.inProgress());
    const list  = $("uqp-ip-list");
    if (list) {
      if (!items?.length) {
        list.innerHTML = '<span class="uqp-ip-empty">Rien en cours</span>';
      } else {
        list.innerHTML = "";
        items.slice(0, 5).forEach(item => {
          const el = document.createElement("div");
          el.className = "uqp-ip-item";
          // Même source d'images que partout ailleurs ; jamais d'image vide (icône cassée).
          const art = item.poster_path || item.poster;
          el.innerHTML = `
            ${art ? `<img src="${esc(API.imageUrl(art, "w185"))}" onerror="this.style.visibility='hidden'" alt="" loading="lazy" />` : '<span class="uqp-ip-noart" aria-hidden="true"></span>'}
            <div class="uqp-ip-item-title">${_esc(item.title || item.name || "")}</div>`;
          el.addEventListener("click", () => {
            _cvCloseTopMenus();
            if (_soIsOpen()) _closeSearch({ then: () => _playInProgressItem(item) });
            else _playInProgressItem(item);
          });
          list.appendChild(el);
        });
      }
    }
  } catch (_) {}
}



/* (Profil, Communauté et Bilans : js/profile.js — contrat H1.) */
function _getInitials(user) {
  return (user.display_name || user.username || "?")
    .split(" ").map(w => w[0]).join("").toUpperCase().slice(0, 2);
}

function _fmtTime(secs) {
  if (!secs) return "0 min restante";
  const m = Math.round(secs / 60);
  if (m < 60) return m + " min restante";
  return Math.floor(m / 60) + "h " + (m % 60) + "min";
}

/* Horodatage type lecteur : "1:23:45" ou "23:45" */
function _fmtClock(secs) {
  secs = Math.max(0, Math.floor(secs || 0));
  const h = Math.floor(secs / 3600), m = Math.floor((secs % 3600) / 60), s = secs % 60;
  const pad = n => String(n).padStart(2, "0");
  return h > 0 ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`;
}

function _timeAgo(ts) {
  if (!ts) return "";
  const diff = Math.floor(Date.now() / 1000) - ts;
  if (diff < 3600)  return "il y a " + Math.floor(diff / 60) + " min";
  if (diff < 86400) return "il y a " + Math.floor(diff / 3600) + " h";
  if (diff < 604800) return "il y a " + Math.floor(diff / 86400) + " j";
  return new Date(ts * 1000).toLocaleDateString(cvI18n.loc("fr-FR"));
}



/* ══════════════════════════════════════════════════════════════
   BILANS — le récit plein écran vit dans js/profile.js (showRecap) ;
   ici seulement le bandeau discret « Ton bilan est prêt » de l'accueil.
   ══════════════════════════════════════════════════════════════ */

/* Bilan automatique (WC-04) : la modale ne s'ouvre PLUS JAMAIS toute seule. Au plus
   une fois tous les 4 jours et PAR COMPTE, on vérifie en silence qu'il y a de quoi
   faire un bilan ; si oui, un bandeau discret (fermable) apparaît en tête de l'accueil
   et la modale ne s'ouvre qu'au clic. Pas d'activité → rien du tout (et la période est
   mémorisée : plus de toast d'échec à chaque visite). */
const _RECAP_PERIOD_S = 4 * 86400;
let _recapNudgeReady = false;
function _recapKey() { return "cv_last_recap_" + ((Auth.user && Auth.user.username) || "_"); }
function _scheduleAutoRecap() {
  if (!Auth.user) return;
  let last = 0;
  try { last = parseInt(localStorage.getItem(_recapKey()) || "0", 10) || 0; } catch (_) {}
  if ((Date.now() / 1000 - last) <= _RECAP_PERIOD_S) return;
  API.myRecap("last4").then(d => {
    if (d && d.has_data) { _recapNudgeReady = true; _maybeShowRecapNudge(); }
    else { try { localStorage.setItem(_recapKey(), String(Math.floor(Date.now() / 1000))); } catch (_) {} }
  }).catch(() => {});   // erreur réseau : silence, on réessaiera à la prochaine visite
}
function _maybeShowRecapNudge() {
  if (!_recapNudgeReady) return;
  const wrap = $("home-recap") || $("home-rows");
  if (!wrap || wrap.querySelector(".recap-nudge")) return;
  const el = document.createElement("div");
  el.className = "recap-nudge";
  el.setAttribute("role", "status");
  // Carte de 88 en tête de l'accueil (§5.9) : kicker or + [Voir] secondaire + ✕
  el.innerHTML = `<span class="recap-nudge-txt"><span class="recap-nudge-kicker">4 derniers jours</span>Ton bilan est prêt</span>
    <button type="button" class="cv-btn cv-btn--secondary recap-nudge-open">Voir</button>
    <button type="button" class="cv-iconbtn cv-iconbtn--bare recap-nudge-close" aria-label="Masquer" title="Masquer"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg></button>`;
  const done = () => {
    _recapNudgeReady = false;
    try { localStorage.setItem(_recapKey(), String(Math.floor(Date.now() / 1000))); } catch (_) {}
    el.remove();
  };
  el.querySelector(".recap-nudge-open").onclick = () => { done(); showRecap("last4"); };
  el.querySelector(".recap-nudge-close").onclick = done;
  wrap.prepend(el);
}

function _esc(str) {
  return String(str ?? "").replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;");
}


/* ══════════════════════════════════════════════════════════════
   ACTOR OVERLAY — shows all library content with this actor
   ══════════════════════════════════════════════════════════════ */
/* Portrait cinéma : photographie nette et mosaïque de sa filmographie, rangées films et
   séries réunies à l'arrivée. Les vrais nœuds restent conservés au retour d'une
   fiche ; aucune reconstruction de la page ni requête par carte. */
let _actorSess = 0;
let _actorNav = false;
const _actorTemplate = $("actor-overlay").innerHTML;
let _actorChromeAnchor = null;
const _cvPageChromeOwners = new Set();

// Réutiliser la vraie barre de l'accueil : aucun doublon d'identifiant ou d'écouteur.
// Elle sort du <main> inerte lorsqu'une fiche se trouve sous la page personne.
function _cvActorChrome(on) {
  _cvPageChrome("actor", on);
}
function _cvPageChrome(owner, on) {
  if (on) _cvPageChromeOwners.add(owner); else _cvPageChromeOwners.delete(owner);
  _cvSyncPageChrome();
}
function _cvSyncPageChrome() {
  const topbar = $("topbar");
  if (!topbar) return;
  const actor = _cvPageChromeOwners.has("actor");
  if (actor) {
    if (!_actorChromeAnchor) {
      _actorChromeAnchor = document.createComment("navigation partagée — retour dans main");
      topbar.before(_actorChromeAnchor);
      document.body.append(topbar);
    }
    topbar.inert = false; topbar.removeAttribute("aria-hidden");
    topbar.classList.remove("is-hidden");
  } else if (_actorChromeAnchor) {
    _actorChromeAnchor.replaceWith(topbar); _actorChromeAnchor = null;
  }
  document.body.classList.toggle("cv-actor-open", actor);
  _cvTopbarSync();
}

// Quitter une page personne par un onglet global dépile ses vraies couches.
// Chaque popstate est terminé avant de choisir la section, même après un acteur imbriqué.
function _cvLeaveActorSection(run) {
  if (!document.body.classList.contains("cv-actor-open")) return false;
  const stack = window._navStack || [];
  let base = stack.length;
  while (base && stack[base - 1]._cvKind !== "section") base--;
  const step = () => {
    if (stack.length > base) { _navApply(); _cvUnwind(step); return; }
    if (document.body.classList.contains("cv-actor-open")) { _actorNav = false; closeActorOverlay(); }
    run();
  };
  step(); return true;
}

function _cvActorBanner(backdrop, reflection, movies, shows, showInfo) {
  // Une seule image, légère : celle de son œuvre la plus en vue qui a un vrai décor.
  const works = movies.concat(shows.map(showInfo));
  const path = (works.find(w => w.backdrop_path) || {}).backdrop_path;
  reflection.replaceChildren();
  backdrop.innerHTML = path ? `<span class="cv-person__scene"><img src="${esc(API.imageUrl(path, "w780"))}" alt="" decoding="async" onerror="this.parentElement.hidden=true" /></span>` : "";
}

function _cvAge(birth, death) {
  const b = new Date(birth), e = death ? new Date(death) : new Date();
  if (isNaN(b) || isNaN(e)) return 0;
  let a = e.getFullYear() - b.getFullYear();
  if (e.getMonth() < b.getMonth() || (e.getMonth() === b.getMonth() && e.getDate() < b.getDate())) a--;
  return a > 0 && a < 130 ? a : 0;
}

function openActorPage(actorName, actorId, character, profilePath) {
  const overlay = $("actor-overlay");
  if (!overlay.hasChildNodes()) overlay.innerHTML = _actorTemplate;
  if (overlay.classList.contains("hidden") && window.navPush) {
    const n0 = window._navStack ? window._navStack.length : 0;
    window.navPush(() => closeActorOverlay());
    _actorNav = !window._navStack || window._navStack.length > n0;
  }
  const sess = ++_actorSess;
  const ae = document.activeElement;
  if (overlay.classList.contains("hidden") && ae && ae !== document.body) overlay._cvOpener = ae;
  overlay.classList.remove("hidden");
  _cvActorChrome(true);
  requestAnimationFrame(() => { if (sess === _actorSess) overlay.classList.add("visible"); });
  const scrollEl = overlay.querySelector(".cv-person__scroll");
  if (scrollEl) scrollEl.scrollTop = 0;
  if (scrollEl && !scrollEl._cvActorScroll) {
    scrollEl._cvActorScroll = true;
    scrollEl.addEventListener("scroll", () => { if (!_cvScrollRaf) _cvScrollRaf = requestAnimationFrame(_cvTopbarSync); }, { passive: true });
  }

  // Remise à zéro : nom et portrait tout de suite, le reste en squelette
  $("actor-name").textContent = actorName || "";
  $("actor-known-for").textContent = character ? (character === "Création" ? "Création" : `Dans le rôle de ${character}`) : "Portrait de cinéma";
  $("actor-known-for").hidden = false;
  ["actor-birthday", "actor-birthplace", "actor-profession"].forEach(id => { $(id).textContent = ""; $(id).classList.add("hidden"); });
  $("actor-summary").hidden = true;
  $("actor-bio-section").classList.add("hidden");
  $("actor-bio-more").classList.add("hidden");
  ["actor-movies-section", "actor-shows-section", "actor-filmography-section"].forEach(id => {
    $(id).classList.add("hidden");
    $(id).classList.toggle("is-expanded", id === "actor-filmography-section");
    delete $(id).dataset.expanded;
  });
  overlay.querySelectorAll("[data-actor-all]").forEach(b => { b.setAttribute("aria-expanded", "false"); b.innerHTML = 'Tout voir <span aria-hidden="true">→</span>'; b.hidden = false; b.onclick = null; });
  const tabs = $("actor-tabs"); tabs.hidden = true; tabs.innerHTML = "";
  const collection = $("actor-collection-panel"); collection.setAttribute("role", "region"); collection.setAttribute("aria-labelledby", "actor-name");
  $("actor-empty-msg").classList.add("hidden");
  const loading = $("actor-loading");
  loading.innerHTML = Array.from({ length: 8 }, () => `<span class="cv-person__skel"><span class="cv-skel"></span><span class="cv-skel"></span></span>`).join("");
  loading.classList.remove("hidden");

  const backdrop = $("actor-backdrop");
  const reflection = $("actor-glass-reflection");
  const photoWrap = $("actor-photo-wrap");
  const initials = `<span class="cv-person__initials" aria-hidden="true">${esc(_cvInitials(actorName))}</span>`;
  const setPortrait = path => {
    photoWrap.innerHTML = initials + (path ? `<img src="${esc(API.imageUrl(path, "h632"))}" alt="" fetchpriority="high" decoding="async" onerror="this.remove()" />` : "");
  };
  backdrop.style.backgroundImage = "";
  backdrop.replaceChildren(); reflection.replaceChildren();
  setPortrait(profilePath);
  requestAnimationFrame(() => { const b = $("actor-close"); if (sess === _actorSess && b) try { b.focus({ preventScroll: true }); } catch (_) {} });

  Promise.all([
    API.actor(actorName).catch(() => ({ movies: [], shows: [] })),
    API.actorDetail(actorName, actorId).catch(() => ({})),
  ]).then(([libData, tmdbData]) => {
    if (sess !== _actorSess) return;          // une autre personne a été ouverte entre-temps
    libData = libData || {}; tmdbData = tmdbData || {};
    loading.classList.add("hidden"); loading.innerHTML = "";
    // TMDB donne parfois le nom seulement en coréen, japonais… : on affiche sa version latine
    if (tmdbData.latin_name && !/[A-Za-z]/.test(actorName || "")) $("actor-name").textContent = tmdbData.latin_name;
    if (!profilePath && tmdbData.profile_path) setPortrait(tmdbData.profile_path);
    else if (tmdbData.profile_path && tmdbData.profile_path !== profilePath) {
      const initialPhoto = photoWrap.querySelector("img");
      const fallback = () => { if (sess === _actorSess) setPortrait(tmdbData.profile_path); };
      if (!initialPhoto || initialPhoto.complete && !initialPhoto.naturalWidth) fallback();
      else initialPhoto.addEventListener("error", fallback, { once: true });
    }

    // « Né le 12 mars 1975 (50 ans) · Lieu » (ACT-01 : date formatée + âge)
    const bits = [];
    if (tmdbData.birthday) {
      // Genre inconnu (TMDB ne le donne pas toujours) : date seule, jamais « Né(e) »
      const g = +tmdbData.gender === 1 ? "Née" : (+tmdbData.gender === 2 ? "Né" : "");
      const age = _cvAge(tmdbData.birthday, tmdbData.deathday);
      const b = _fmtDate(tmdbData.birthday), dd = tmdbData.deathday ? _fmtDate(tmdbData.deathday) : "";
      if (dd) bits.push(g ? `${g} le ${b} · mort${g === "Née" ? "e" : ""} le ${dd}${age ? ` (${age} ans)` : ""}` : `${b} – ${dd}${age ? ` (${age} ans)` : ""}`);
      else bits.push(g ? `${g} le ${b}${age ? ` (${age} ans)` : ""}` : `${b}${age ? ` (${age} ans)` : ""}`);
    }
    if (bits.length) { $("actor-birthday").textContent = bits.join(" · "); $("actor-birthday").classList.remove("hidden"); }
    if (tmdbData.place_of_birth) { $("actor-birthplace").textContent = tmdbData.place_of_birth; $("actor-birthplace").classList.remove("hidden"); }
    const department = { Acting: "Interprétation", Directing: "Réalisation", Writing: "Scénario", Production: "Production", Sound: "Son", Camera: "Image", Editing: "Montage", Art: "Direction artistique", Crew: "Équipe technique", "Visual Effects": "Effets visuels", "Costume & Make-Up": "Costumes et maquillage" }[tmdbData.known_for_department];
    if (department) { $("actor-profession").textContent = department; $("actor-profession").classList.remove("hidden"); }
    if (tmdbData.biography) {
      const bio = $("actor-bio"), more = $("actor-bio-more");
      // TMDB renvoie parfois du Markdown (*titre*) : on retire les astérisques
      tmdbData.biography = String(tmdbData.biography).replace(/\*{1,2}([^*\n]+)\*{1,2}/g, "$1");
      bio.textContent = tmdbData.biography;
      $("actor-bio-section").classList.remove("hidden");
      requestAnimationFrame(() => {
        if (sess !== _actorSess) return;
        if (bio.scrollHeight > bio.clientHeight + 4) {
          more.classList.remove("hidden");
          more.onclick = () => _cvTextSheet(actorName, tmdbData.biography);
        }
      });
    }

    // /api/actor renvoie TOUTE la filmographie avec in_library
    const movies = libData.movies || [];
    const inLib  = movies.filter(m => m.in_library && m.file_path);
    const ask    = movies.filter(m => !(m.in_library && m.file_path));
    // /api/actor renvoie aussi TOUTES les séries TMDB (in_library=false, show_key="") :
    // possédées d'abord (fiche locale), puis absentes marquées « À demander » (fiche TMDB)
    // — avant, toutes passaient pour possédées et ouvraient une fiche vide.
    const allShows = libData.shows || [];
    const ownShows = allShows.filter(s => s.in_library && s.show_key);
    const askShows = allShows.filter(s => !(s.in_library && s.show_key) && s.tmdb_id && s.poster_path);
    const shows = ownShows.concat(askShows);
    const seriesByKey = new Map((App.series || []).map(s => [s.show_key, s]));
    const seriesByTmdb = new Map((App.series || []).filter(s => s.tmdb_id).map(s => [String(s.tmdb_id), s]));
    const showInfo = s => seriesByKey.get(s.show_key) || seriesByTmdb.get(String(s.tmdb_id)) || s;
    _cvActorBanner(backdrop, reflection, inLib.concat(ask), shows, showInfo);
    const summary = $("actor-summary");
    const counts = [];
    if (inLib.length) counts.push(`${inLib.length} film${inLib.length > 1 ? "s" : ""}`);
    if (ownShows.length) counts.push(`${ownShows.length} série${ownShows.length > 1 ? "s" : ""}`);
    summary.replaceChildren();
    const summaryLabel = document.createElement("span"); summaryLabel.textContent = counts.length ? "Dans ta bibliothèque" : "Sa filmographie";
    const summaryValue = document.createElement("strong"); summaryValue.textContent = counts.length ? counts.join(" · ") : "À découvrir";
    summary.append(summaryLabel, summaryValue);
    summary.hidden = !(movies.length || shows.length);
    const state = (item, kind) => {
      const local = kind === "movie" ? (_movieByFp(item.file_path) || item) : showInfo(item);
      const watched = kind === "movie" ? (_isMovieWatched(local) || !!_getProgress(item.file_path)?.finished) : local.watched === true || local.watch_status === "watched";
      const pct = kind === "movie" && !watched ? _progressPctFor(item.file_path) : 0;
      const favorite = !!local.favorite;
      if (watched) return `<span class="cv-person__state is-watched">${_CV_IC.check} Vu</span>`;
      if (pct) return `<span class="cv-person__state is-progress">${_CV_IC.play} Reprendre <span class="cv-person__state-bar" style="--p:${Math.min(1, pct / 100)}"><span></span></span></span>`;
      if (favorite) return `<span class="cv-person__state">${_CV_IC.check} Dans ma liste</span>`;
      return "";
    };
    const card = (m, owned) => _cvTitleCard({ tmdbId: m.tmdb_id, title: m.title, year: m.year || (m.release_date || "").slice(0, 4), owned,
        attrs: owned ? `data-fp="${esc(m.file_path)}"` : m.tmdb_id ? `data-tmdb="${esc(String(m.tmdb_id))}"` : "disabled",
        poster: m.poster_path ? API.imageUrl(m.poster_path, "w342") : "", artOverlay: owned ? state(m, "movie") : "" });
    $("actor-movies-grid").innerHTML = inLib.map(m => card(m, true)).join("");
    $("actor-shows-grid").innerHTML = shows.map(s => {
      const own = !!(s.in_library && s.show_key);
      const poster = showInfo(s).poster_path || s.poster_path;
      return _cvTitleCard({ tmdbId: s.tmdb_id, kind: "tv", title: s.name, year: (s.first_air_date || "").slice(0, 4), owned: own,
        attrs: own ? `data-sk="${esc(s.show_key)}"` : `data-tmdb="${esc(String(s.tmdb_id))}" data-kind="tv"`,
        poster: poster ? API.imageUrl(poster, "w342") : "", artOverlay: own ? state(s, "tv") : "" });
    }).join("");
    $("actor-shows-h").textContent = ownShows.length ? "Séries" : "Séries à découvrir";
    $("actor-filmography-grid").innerHTML = ask.map(m => card(m, false)).join("");
    // Keep the person entry and its actual DOM, including the selected tab and
    // scroll position, underneath each title opened from this filmography.
    const root = overlay;
    root.querySelectorAll(".cv-person__grid .cv-detail__card[data-fp]").forEach(el => el.addEventListener("click", () => _cvOpenActorTitle("movie", el.dataset.fp, el)));
    root.querySelectorAll(".cv-person__grid .cv-detail__card[data-sk]").forEach(el => el.addEventListener("click", () => _cvOpenActorTitle("tv", el.dataset.sk, el)));
    root.querySelectorAll(".cv-person__grid .cv-detail__card[data-tmdb]").forEach(el => el.addEventListener("click", () => openRqDetail(el.dataset.tmdb, el.dataset.kind === "tv" ? "tv" : "movie", { fromActor: true })));

    // Films réunit les deux rangées du portrait ; les onglets suivants ouvrent
    // les collections complètes, sans recopier les cartes ni perdre leur état.
    const secs = [
      ["actor-movies-section", "Films", inLib.length],
      ["actor-shows-section", "Séries", shows.length],
      ["actor-filmography-section", inLib.length ? "À découvrir" : "Films", ask.length],
    ].filter(s => s[2] > 0);
    const select = id => {
      const home = id === "actor-movies-section";
      secs.forEach(([sid]) => $(sid).classList.toggle("hidden", sid !== id && !(home && sid === "actor-shows-section")));
      const showSection = $("actor-shows-section"), showAll = showSection.querySelector("[data-actor-all]");
      const expanded = showSection.dataset.expanded === "true";
      showSection.classList.toggle("is-expanded", !home || expanded);
      if (showAll) { showAll.hidden = !home || shows.length <= 2; showAll.setAttribute("aria-expanded", String(expanded)); showAll.innerHTML = expanded ? 'Réduire <span aria-hidden="true">↑</span>' : 'Tout voir <span aria-hidden="true">→</span>'; }
      tabs.querySelectorAll(".cv-seg__item").forEach(b => { const on = b.dataset.sec === id; b.setAttribute("aria-selected", on ? "true" : "false"); b.tabIndex = on ? 0 : -1; });
      collection.setAttribute("role", secs.length > 1 ? "tabpanel" : "region");
      collection.setAttribute("aria-labelledby", secs.length > 1 ? `actor-tab-${id}` : $(id).getAttribute("aria-labelledby"));
    };
    if (secs.length > 1) {
      tabs.innerHTML = secs.map(([sid, label, n], i) =>
        `<button type="button" role="tab" id="actor-tab-${sid}" class="cv-seg__item" data-sec="${sid}" aria-controls="actor-collection-panel" aria-selected="${i === 0}" tabindex="${i === 0 ? 0 : -1}">${esc(label)}<span class="cv-person__count cv-tnum">${n}</span></button>`).join("");
      tabs.querySelectorAll(".cv-seg__item").forEach((b, i, all) => {
        b.addEventListener("click", () => select(b.dataset.sec));
        b.addEventListener("keydown", e => {
          const n = e.key === "ArrowRight" ? all[(i + 1) % all.length] : e.key === "ArrowLeft" ? all[(i + all.length - 1) % all.length] : e.key === "Home" ? all[0] : e.key === "End" ? all[all.length - 1] : null;
          if (n) { e.preventDefault(); n.focus(); select(n.dataset.sec); }
        });
      });
      tabs.hidden = false;
    }
    overlay.querySelectorAll("[data-actor-all]").forEach(b => {
      const section = $(b.dataset.actorAll), limit = b.dataset.actorAll === "actor-shows-section" ? 2 : 6;
      b.hidden = (b.dataset.actorAll === "actor-shows-section" ? shows.length : inLib.length) <= limit;
      b.onclick = () => {
        const expanded = section.classList.toggle("is-expanded");
        section.dataset.expanded = String(expanded);
        b.setAttribute("aria-expanded", String(expanded));
        b.innerHTML = expanded ? 'Réduire <span aria-hidden="true">↑</span>' : 'Tout voir <span aria-hidden="true">→</span>';
      };
    });
    if (secs.length) select(secs[0][0]);
    if (!secs.length && !tmdbData.biography) $("actor-empty-msg").classList.remove("hidden");
  });
}

function _cvOpenActorTitle(kind, key, trigger) {
  const actor = $("actor-overlay");
  if (!actor || actor.classList.contains("hidden") || !actor.hasChildNodes()) return;
  const detail = $(kind === "tv" ? "series-overlay" : "detail-overlay");
  const previousKey = kind === "tv" ? _currentSeries?.show_key : _movieDetailFp;
  const previous = !detail.classList.contains("hidden") && previousKey ? {
    key: previousKey, nav: kind === "tv" ? _seriesDetailNav : _movieDetailNav,
    scroll: detail.scrollTop, season: kind === "tv" ? _cvCurrentSeason() : null,
    opener: detail._cvOpener, search: detail._cvSearchFrom,
  } : null;
  const scroll = actor.querySelector(".cv-person__scroll")?.scrollTop || 0;
  const nav = _actorNav, opener = actor._cvOpener;
  const contents = document.createDocumentFragment();
  ++_actorSess; _actorNav = false;
  _cvActorChrome(false);
  actor.classList.remove("visible"); actor.classList.add("hidden");
  contents.append(...actor.childNodes);
  let restored = false;
  const restore = () => {
    if (restored) return;
    restored = true;
    if (previous) {
      // A film → person → film chain reuses one detail overlay. Reopen its
      // original title without adding history, while the retained person stays
      // in front. The original history callback remains in the stack.
      const applying = window._navApplying; window._navApplying = true;
      let pending;
      try { pending = kind === "tv" ? openSeriesDetail(previous.key) : openMovieDetail(previous.key); }
      finally { window._navApplying = applying; }
      if (kind === "tv") _seriesDetailNav = previous.nav; else _movieDetailNav = previous.nav;
      detail._cvOpener = previous.opener; detail._cvSearchFrom = previous.search;
      const sequence = kind === "tv" ? _seriesDetailSeq : _movieDetailSeq;
      Promise.resolve(pending).then(() => {
        if (sequence !== (kind === "tv" ? _seriesDetailSeq : _movieDetailSeq)) return;
        if (kind === "tv" && previous.season != null) showSeason(previous.season, { focusTab: false });
        detail.scrollTop = previous.scroll;
      });
    }
    ++_actorSess; _actorNav = nav; actor._cvOpener = opener;
    actor.replaceChildren(contents);
    actor.classList.remove("hidden"); actor.classList.add("visible");
    _cvActorChrome(true);
    const scroller = actor.querySelector(".cv-person__scroll");
    if (scroller) scroller.scrollTop = scroll;
    if (trigger?.isConnected) trigger.focus({ preventScroll: true });
  };
  return kind === "tv" ? openSeriesDetail(key, restore) : openMovieDetail(key, restore);
}

// Keep legacy alias
const openActorOverlay = openActorPage;

function closeActorOverlay() {
  // fermé directement (← Retour / Échap) → on consomme l'entrée d'historique
  if (_actorNav && !window._navApplying) { _actorNav = false; history.back(); return; }
  _actorNav = false;
  _actorSess++;
  _cvCloseSheet();
  const overlay = $("actor-overlay");
  overlay.classList.remove("visible");
  _cvActorChrome(false);
  setTimeout(() => { if (!overlay.classList.contains("visible")) overlay.classList.add("hidden"); }, 280);
  const op = overlay._cvOpener; overlay._cvOpener = null;
  if (op && op.isConnected && op.focus) setTimeout(() => { try { op.focus({ preventScroll: true }); } catch (_) {} }, 0);
}

// Event listeners for actor page
$("actor-overlay").addEventListener("click", e => { if (e.target.closest("#actor-close")) closeActorOverlay(); });
document.addEventListener("keydown", e => {
  const ov = $("actor-overlay");
  if (!ov || ov.classList.contains("hidden")) return;
  if (_soIsOpen() || _cvMoreIsOpen() || !$("user-quick-panel")?.classList.contains("hidden")) return;
  const vis = id => { const el = $(id); return !!(el && !el.classList.contains("hidden")); };
  if (e.key === "Escape") {
    // la couche la plus haute seulement (fiche TMDB, bande-annonce, feuille de texte)
    if (vis("rqd-overlay") || vis("trailer-fs") || document.querySelector(".cv-detail-sheet")) return;
    e.preventDefault();
    closeActorOverlay();
  } else if (e.key === "Tab" && !vis("rqd-overlay") && !document.querySelector(".cv-detail-sheet")) {
    // Le portrait et la vraie navigation du haut partagent un seul parcours clavier.
    const f = [..._cvFocusables($("topbar")), ..._cvFocusables(ov)];
    if (!f.length) return;
    if (!ov.contains(document.activeElement) && !$("topbar").contains(document.activeElement)) { e.preventDefault(); f[0].focus(); }
    else if (e.shiftKey && document.activeElement === f[0]) { e.preventDefault(); f[f.length - 1].focus(); }
    else if (!e.shiftKey && document.activeElement === f[f.length - 1]) { e.preventDefault(); f[0].focus(); }
  }
}, true);

/* ══════════════════════════════ BANDE-ANNONCE : plein écran + mode cinéma ══ */
let _detailTrailerKey = null;
let _seriesTrailerKey = null;
let _detailFadeTimer  = null;

/* ── Mode cinéma des fiches ────────────────────────────────────────────────
   Desktop à la souris : après 2,4 s de lecture sans interaction, le héros
   s'efface complètement. Les détails sous la vidéo restent lisibles. Souris,
   focus ou défilement rendent la fiche ; le clavier la maintient visible.
   Le choix explicite du son reste prioritaire. Film et série, même règle. */
const _cvCine = { movie: { t: null, on: false, raised: false, keyboard: false }, tv: { t: null, on: false, raised: false, keyboard: false } };
function _cvCineEls(kind) {
  return kind === "tv"
    ? { ov: $("series-overlay"), modal: $("series-modal"), wrap: $("series-header-video-wrap"), vid: () => _seriesVideoEl, iframe: $("series-header-iframe") }
    : { ov: $("detail-overlay"), modal: $("detail-modal"), wrap: $("detail-header-video-wrap"), vid: () => _detailVideoEl, iframe: $("detail-header-iframe") };
}
function _dxTrailerPlaying(kind = "movie") {
  const e = _cvCineEls(kind), vid = e.vid();
  return !!(e.wrap && !e.wrap.classList.contains("hidden") && (!vid || (!vid.paused && !vid.ended && vid.readyState >= 2)));
}
function _dxPostYT(func, args, kind = "movie") {
  try { const f = _cvCineEls(kind).iframe; if (f && f.contentWindow && f.src && f.src.includes("youtube")) f.contentWindow.postMessage(JSON.stringify({ event: "command", func: func, args: (args || "") }), "*"); } catch (_) {}
}
function _fadeDetailVolume(up, kind = "movie") {
  if (_detailFadeTimer) { clearInterval(_detailFadeTimer); _detailFadeTimer = null; }
  const vid = _cvCineEls(kind).vid();
  let v = up ? 0 : 100;
  if (up) { _detailMuted = false; if (vid) { try { vid.muted = false; vid.volume = 0; } catch (_) {} } _dxPostYT("unMute", "", kind); }
  _cvPaintMute(kind);
  _detailFadeTimer = setInterval(() => {
    v += up ? 9 : -9;
    if (v < 0) v = 0; if (v > 100) v = 100;
    if (vid) { try { vid.volume = v / 100; } catch (_) {} }
    _dxPostYT("setVolume", [v], kind);
    if ((up && v >= 100) || (!up && v <= 0)) {
      clearInterval(_detailFadeTimer); _detailFadeTimer = null;
      if (!up) { _detailMuted = true; if (vid) { try { vid.muted = true; } catch (_) {} } _dxPostYT("mute", "", kind); _cvPaintMute(kind); }
    }
  }, 55);
}
function _cvCinemaArm(kind) {
  const c = _cvCine[kind];
  clearTimeout(c.t);
  if (!_cvCanAutoTrailer() || !_dxTrailerPlaying(kind) || c.keyboard) return;
  c.t = setTimeout(() => _cvCinemaEnter(kind), 2400);
}
function _cvCinemaEnter(kind) {
  const c = _cvCine[kind], e = _cvCineEls(kind);
  if (!e.modal || !_dxTrailerPlaying(kind) || c.on || c.keyboard) return;
  if (_cvLayers[_cvLayers.length - 1] !== e.ov || _cvHigherLayerOpen()) return;
  const hero = e.modal.querySelector(".cv-detail__hero");
  if (e.ov.scrollTop > ((hero && hero.offsetHeight) || 400) * .4) return;   // seulement héros à l'écran
  c.on = true;
  e.modal.classList.add("is-cinema");
  if (_detailMuted && !_cvMuteChosen) { c.raised = true; _fadeDetailVolume(true, kind); }
}
function _cvCinemaWake(kind, event) {
  const c = _cvCine[kind], e = _cvCineEls(kind);
  if (event?.type === "keydown") c.keyboard = true;
  else if (["mousemove", "wheel", "touchstart"].includes(event?.type)) c.keyboard = false;
  if (c.on) {
    c.on = false;
    if (e.modal) e.modal.classList.remove("is-cinema");
    if (c.raised) { c.raised = false; if (_dxTrailerPlaying(kind)) _fadeDetailVolume(false, kind); }
  }
  _cvCinemaArm(kind);
}
function _cvCinemaReset(kind, keepKeyboard = false) {
  const c = _cvCine[kind], e = _cvCineEls(kind);
  clearTimeout(c.t); c.t = null;
  if (c.raised && _detailFadeTimer) { clearInterval(_detailFadeTimer); _detailFadeTimer = null; }
  c.on = false; c.raised = false;
  if (!keepKeyboard) c.keyboard = false;
  if (e.modal) e.modal.classList.remove("is-cinema");
}
// Choix EXPLICITE du son par l'utilisateur (bouton son) : le mode cinéma le respecte.
let _cvMuteChosen = false;
["detail-mute-btn", "series-mute-btn"].forEach(id => { const b = $(id); if (b) b.addEventListener("click", () => { _cvMuteChosen = true; }, true); });
function openGenre(name){ if(!name)return; App.filter.genre=name; App.filter.source=null; App.filter.showAll=false; App.filter.search=""; closeMovieDetail(); setView("movies"); try{ renderMovies(); }catch(_){} }

/* Bande-annonce plein écran (bouton « Bande-annonce », seul mode sur mobile — DET-01/03).
   Dialogue : focus sur ✕ à l'ouverture, rendu au bouton d'origine à la fermeture,
   Échap ferme (A11Y-01). La vidéo de fond de la fiche est coupée pendant ce temps. */
let _trailerFsOpener = null;
/* L'iframe est RECRÉÉE à chaque ouverture et à chaque fermeture : changer son src
   (YouTube → about:blank) ajoutait une entrée à l'historique de la page, et le Retour
   suivant (Échap sur la fiche = history.back) renavigait l'iframe cachée au lieu de
   fermer la fiche. Une iframe neuve se charge sans entrée ; retirée, elle emporte les
   siennes. */
function _cvFreshTrailerIframe(url) {
  const old = $("trailer-fs-iframe");
  if (!old) return null;
  const f = document.createElement("iframe");
  f.id = "trailer-fs-iframe"; f.title = "Bande-annonce";
  f.setAttribute("frameborder", "0");
  f.setAttribute("allow", "autoplay; encrypted-media; fullscreen; picture-in-picture");
  if (url) f.src = url;
  old.replaceWith(f);
  return f;
}
function _cvOpenTrailerFs(key, bgVideo, kind) {
  const fs = $("trailer-fs");
  if (!fs || !$("trailer-fs-iframe")) return;
  if (!key) { toast("Bande-annonce indisponible"); return; }
  _trailerFsOpener = document.activeElement && document.activeElement !== document.body ? document.activeElement : null;
  _cvFreshTrailerIframe("https://www.youtube-nocookie.com/embed/" + encodeURIComponent(key) + "?autoplay=1&rel=0&modestbranding=1&fs=1&hl=fr&cc_lang_pref=fr");
  fs.classList.remove("hidden");
  requestAnimationFrame(() => {
    fs.classList.add("visible");
    const c = $("trailer-fs-close"); if (c) { try { c.focus({ preventScroll: true }); } catch (_) {} }
  });
  _detailMuted = true;
  if (bgVideo) { try { bgVideo.muted = true; bgVideo.pause(); } catch (_) {} }
  _dxPostYT("mute", "", kind);
  _cvCinemaReset(kind);
}
function openTrailerFs() { _cvOpenTrailerFs(_detailTrailerKey, _detailVideoEl, "movie"); }
function openSeriesTrailerFs() { _cvOpenTrailerFs(_seriesTrailerKey, _seriesVideoEl, "tv"); }
function _closeTrailerFs(opts){
  const fs=$("trailer-fs");
  if(!fs || fs.classList.contains("hidden")) return;
  // (opts peut être un événement de clic : seul noFocus === true compte)
  const noFocus = !!(opts && opts.noFocus === true);
  if (noFocus) _trailerFsOpener = null;
  fs.classList.remove("visible");
  // iframe neuve et vide (son coupé net, aucune entrée d'historique — cf. _cvFreshTrailerIframe)
  setTimeout(()=>{ fs.classList.add("hidden"); _cvFreshTrailerIframe(""); },220);
  // la vidéo muette de fond (desktop) reprend là où elle était — sauf quand une AUTRE
  // fiche s'ouvre par le code (noFocus) : l'ancienne vidéo ne doit pas repartir dessous
  if (!noFocus) [_detailVideoEl, _seriesVideoEl].forEach(v => { if (v && v.isConnected && v.paused) { try { v.play().catch(() => {}); } catch (_) {} } });
  const op = _trailerFsOpener; _trailerFsOpener = null;
  if (op && op.isConnected && op.focus) setTimeout(() => { try { op.focus({ preventScroll: true }); } catch (_) {} }, 0);
}
(function _bindTrailerFs(){
  const close=$("trailer-fs-close"), fs=$("trailer-fs");
  if(close) close.onclick=_closeTrailerFs;
  if(fs) fs.addEventListener("click",e=>{ if(e.target===fs) _closeTrailerFs(); });
  // Capture : la bande-annonce est la couche la plus haute, Échap ne ferme qu'elle
  document.addEventListener("keydown",e=>{
    if(e.key==="Escape" && fs && !fs.classList.contains("hidden")) { e.preventDefault(); e.stopPropagation(); _closeTrailerFs(); }
  }, true);
})();

/* ══ Coque v3 (W1) : navigation 10-foot chargée SEULEMENT en mode TV (§4.2, §9.2) ══ */
(function _cvLoadTvNav() {
  if (!document.documentElement.classList.contains("tv") || document.getElementById("cv-tv-nav")) return;
  const s = document.createElement("script");
  s.id = "cv-tv-nav";
  s.src = "/static/js/tv-nav.js?v=20261221param1";
  s.defer = true;
  document.body.appendChild(s);
})();
