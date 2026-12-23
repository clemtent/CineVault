/* ═══════════════════════════════════════════════════════════════════════════
   player.js — Lecteur vidéo web v2 (INTERFACE)
   design/LECTEUR_V2.md · DESIGN_SYSTEM §6.19 (lecteur), §7.6-7.8 (Retour, clavier,
   touches média). Le MOTEUR (comment lire : direct, HLS, compatible, URL, direct)
   vit dans js/player-engine.js (window.CvEngine) ; ici : chrome, panneaux,
   sous-titres, épisodes, progression, clavier, tactile, télécommande.

   API publique INCHANGÉE (app.js, catalog.js, clips.js, music.js) :
     Player.open(filePath, title, startSec, episodeCtx, liveUrl, directUrl)
     Player.close() · minimize() · expand() · playClips() · queueClips() · clipQueueInfo()
     évènement document « cv:clip-start »
   États posés sur #player-overlay : .visible .controls-visible .is-paused .is-touch
   .is-live .is-starting .is-busy .is-slow .has-panel .has-error .has-dialog .is-still
   .is-ended .is-fullscreen .minimized
   ═══════════════════════════════════════════════════════════════════════════ */

const Player = (() => {
  const $ = id => document.getElementById(id);
  const overlay    = $("player-overlay");
  const video      = $("player-video");
  const freezeCv   = $("plx-freeze");
  const topEl      = $("plx-top");
  const backBtn    = $("player-back");
  const kickerEl   = $("plx-kicker");
  const titleEl    = $("player-title");
  const subtitleEl = $("player-subtitle");
  const liveBadge  = $("player-live-badge");
  const badgesEl   = $("plx-badges");
  const castBtn    = $("plx-cast-btn");
  const pipBtn     = $("player-pip");
  const miniBtn    = $("player-mini-btn");
  const centerEl   = $("plx-center");
  const cPlay      = $("plx-c-play");
  const cBack      = $("plx-c-back");
  const cFwd       = $("plx-c-fwd");
  const loadingEl  = $("plx-loading");
  const loadingImg = $("plx-loading-img");
  const loadingLbl = $("plx-loading-label");
  const loadingRetry = $("plx-loading-retry");
  const osdEl      = $("plx-osd");
  const tapL       = $("plx-tap-l");
  const tapR       = $("plx-tap-r");
  const skipBtn    = $("plx-skip");
  const skipLabel  = $("plx-skip-label");
  const unEl       = $("plx-upnext");
  const unImg      = $("plx-un-img");
  const unLabel    = $("plx-un-label");
  const unCode     = $("plx-un-code");
  const unTitle    = $("plx-un-title");
  const unNote     = $("plx-un-note");
  const unNoteText = $("plx-un-note-text");
  const unPlay     = $("plx-un-play");
  const unFill     = $("plx-un-fill");
  const unPlayLbl  = $("plx-un-play-label");
  const unReplay   = $("plx-un-replay");
  const unCancel   = $("plx-un-cancel");
  const stillEl    = $("plx-still");
  const endEl      = $("plx-end");
  const bottomEl   = $("plx-bottom");
  const curEl      = $("plx-cur");
  const remBtn     = $("plx-rem");
  const seekbar    = $("player-seekbar");
  const barBuf     = $("plx-bar-buf");
  const barHover   = $("plx-bar-hover");
  const barSegs    = $("plx-bar-segs");
  const barPlayed  = $("plx-bar-played");
  const barChaps   = $("plx-bar-chaps");
  const barThumb   = $("plx-bar-thumb");
  const tipEl      = $("plx-tip");
  const tipImg     = $("plx-tip-img");
  const tipTime    = $("plx-tip-time");
  const tipChap    = $("plx-tip-chap");
  const playBtn    = $("player-play");
  const back10     = $("player-back10");
  const fwd10      = $("player-fwd10");
  const muteBtn    = $("player-mute");
  const volSlider  = $("player-vol");
  const chapRowEl  = $("plx-chapter");
  const endsAtEl   = $("plx-endsat");
  const prevEpBtn  = $("player-prev-ep-btn");
  const epListBtn  = $("player-ep-list-btn");
  const nextEpBtn  = $("player-next-ep-btn");
  const subBtn     = $("player-sub-btn");
  const setBtn     = $("player-settings-btn");
  const fsBtn      = $("player-fs");
  const panelEl    = $("plx-panel");
  const panelBody  = $("plx-panel-body");
  const epsEl      = $("plx-eps");
  const epsTitle   = $("plx-eps-title");
  const epsSeasons = $("plx-eps-seasons");
  const epsList    = $("plx-eps-list");
  const epsClose   = $("plx-eps-close");
  const dialogEl   = $("plx-dialog");
  const errorEl    = $("plx-error");
  const subOvl     = $("player-sub-overlay");
  const subTxt     = $("player-sub-text");
  const miniPlay   = $("player-mini-play");
  const miniTitle  = $("player-mini-title");
  const miniExpand = $("player-mini-expand");
  const miniClose  = $("player-mini-close");
  const miniFill   = $("plx-mini-fill");
  const miniRoot = $("player-mini"), miniPrev = $("player-mini-prev"), miniNext = $("player-mini-next"), miniSmaller = $("player-mini-smaller"), miniLarger = $("player-mini-larger");
  const miniSubtitle = $("player-mini-subtitle"), miniSeek = $("player-mini-seek"), miniTime = $("player-mini-time"), miniDuration = $("player-mini-duration"), miniProgress = $("player-mini-progress");
  [titleEl, subtitleEl, miniTitle, unTitle, $("plx-still-title"), $("plx-still-sub"), $("plx-still-desc"), $("plx-end-title"), $("plx-end-sub")]
    .forEach(el => { if (el) el.setAttribute("data-no-tr", ""); });
  let _miniScrubbing = false;
  let _miniWidth = 420;
  try { const w = Number(localStorage.getItem("plx_mini_width")); if (w >= 320 && w <= 760) _miniWidth = w; } catch (_) {}
  overlay.style.setProperty("--pl-mini-width", String(_miniWidth));

  /* ── Constantes ─────────────────────────────────────────────────────── */
  const FINISHED_RATIO = 0.92;        // C4 : même seuil que le serveur
  const ADV_TOTAL_MS = 10000;         // C5 : décompte de la carte « Épisode suivant »
  const ADV_FALLBACK_S = 25;          // C5 : sans générique connu, carte 25 s avant la fin
  const STILL_THERE_AFTER = 3;        // « Toujours là ? » après 3 épisodes enchaînés sans geste
  const SPEEDS = [0.5, 0.75, 1, 1.25, 1.5, 2];
  const Q_HEIGHT = { "1080p": 1080, "720p": 720, "480p": 480 };

  /* ── Icônes (SVG trait 2, jamais d'emoji) ───────────────────────────── */
  const IC = {
    play:    '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M7.5 4.65v14.7a1 1 0 0 0 1.53.85l11.4-7.35a1 1 0 0 0 0-1.7L9.03 3.8a1 1 0 0 0-1.53.85z"/></svg>',
    pause:   '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><rect x="5.5" y="4" width="4.6" height="16" rx="1.3"/><rect x="13.9" y="4" width="4.6" height="16" rx="1.3"/></svg>',
    back:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3.5 12a8.5 8.5 0 1 0 2.6-6.1"/><polyline points="3.2 3.6 3.2 8.4 8 8.4"/></svg>',
    fwd:     '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20.5 12a8.5 8.5 0 1 1-2.6-6.1"/><polyline points="20.8 3.6 20.8 8.4 16 8.4"/></svg>',
    volHi:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M11 5 6 9H3v6h3l5 4z"/><path d="M15.5 8.5a5 5 0 0 1 0 7M18.6 5.4a9.4 9.4 0 0 1 0 13.2"/></svg>',
    volLo:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M11 5 6 9H3v6h3l5 4z"/><path d="M15.5 8.5a5 5 0 0 1 0 7"/></svg>',
    volOff:  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M11 5 6 9H3v6h3l5 4z"/><path d="m16 9.5 5 5M21 9.5l-5 5"/></svg>',
    cc:      '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2.5" y="4.5" width="19" height="15" rx="3"/><path d="M10.5 10.3a2.3 2.3 0 1 0 0 3.4M17 10.3a2.3 2.3 0 1 0 0 3.4"/></svg>',
    gear:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06A1.65 1.65 0 0 0 4.68 15a1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06A1.65 1.65 0 0 0 9 4.68a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06A1.65 1.65 0 0 0 19.4 9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/></svg>',
    fsIn:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M8 3H5a2 2 0 0 0-2 2v3m18 0V5a2 2 0 0 0-2-2h-3m0 18h3a2 2 0 0 0 2-2v-3M3 16v3a2 2 0 0 0 2 2h3"/></svg>',
    fsOut:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M8 3v3a2 2 0 0 1-2 2H3m18 0h-3a2 2 0 0 1-2-2V3m0 18v-3a2 2 0 0 1 2-2h3M3 16h3a2 2 0 0 1 2 2v3"/></svg>',
    check:   '<svg class="plx-check" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>',
    blank:   '<span class="plx-check plx-check--blank" aria-hidden="true"></span>',
    chevL:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="15 18 9 12 15 6"/></svg>',
    chevR:   '<svg class="plx-chev" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="9 18 15 12 9 6"/></svg>',
    close:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M18 6 6 18M6 6l12 12"/></svg>',
    next:    '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M5 5.6v12.8a1 1 0 0 0 1.55.83l9-6.4a1 1 0 0 0 0-1.66l-9-6.4A1 1 0 0 0 5 5.6zM17 5h2.4v14H17z"/></svg>',
    prev:    '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M19 5.6v12.8a1 1 0 0 1-1.55.83l-9-6.4a1 1 0 0 1 0-1.66l9-6.4A1 1 0 0 1 19 5.6zM4.6 5H7v14H4.6z"/></svg>',
    eps:     '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="12" rx="2"/><path d="M7 20h10"/></svg>',
    info:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 11v5.5M12 7.6v.01"/></svg>',
    moon:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/></svg>',
    speed:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4.5 17a8.5 8.5 0 1 1 15 0"/><path d="m12 13 4-4.5"/></svg>',
    hd:      '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2.5" y="4.5" width="19" height="15" rx="3"/><path d="M7 9v6M7 12h3.5M10.5 9v6M14 9v6h1.6a3 3 0 0 0 0-6z"/></svg>',
    chapters:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M9 6h11M9 12h11M9 18h11"/><circle cx="4.5" cy="6" r="1.3" fill="currentColor"/><circle cx="4.5" cy="12" r="1.3" fill="currentColor"/><circle cx="4.5" cy="18" r="1.3" fill="currentColor"/></svg>',
    audio:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 18v-6a9 9 0 0 1 18 0v6"/><path d="M21 19a2 2 0 0 1-2 2h-1v-6h3zM3 19a2 2 0 0 0 2 2h1v-6H3z"/></svg>',
    style:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 7h10M18 7h2M4 17h4M12 17h8"/><circle cx="16" cy="7" r="2"/><circle cx="10" cy="17" r="2"/></svg>',
    cast:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 16.1A5 5 0 0 1 5.9 20M2 12.05A9 9 0 0 1 9.95 20M2 8V6a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-6"/><path d="M2 20h.01"/></svg>',
    tv:      '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="4" width="20" height="13" rx="2"/><path d="M8 21h8M12 17v4"/></svg>',
    phone:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="6" y="2" width="12" height="20" rx="2.5"/><path d="M11 18h2"/></svg>',
    replay:  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3.5 12a8.5 8.5 0 1 0 2.6-6.1"/><polyline points="3.2 3.6 3.2 8.4 8 8.4"/></svg>',
    alert:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9.5"/><path d="M12 7.5V13M12 16.5v.01"/></svg>',
    offline: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m2 2 20 20M8.5 16.4a5 5 0 0 1 7 0M5 12.9a10 10 0 0 1 5.2-2.8M14.4 10a10 10 0 0 1 4.6 2.9M1.4 9a16 16 0 0 1 4.8-3.1M10.7 5a16 16 0 0 1 11.9 4M12 20h.01"/></svg>',
    jump:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M3 12h18"/><circle cx="12" cy="12" r="3" fill="currentColor"/></svg>',
    skip:    '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M5 5.6v12.8a1 1 0 0 0 1.55.83l9-6.4a1 1 0 0 0 0-1.66l-9-6.4A1 1 0 0 0 5 5.6zM17 5h2.4v14H17z"/></svg>',
    fit:     '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="5" width="20" height="14" rx="2"/><rect x="7.5" y="8" width="9" height="8" rx="1"/></svg>',
  };

  /* ── Outils ─────────────────────────────────────────────────────────── */
  function esc(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }
  function fmt(s) {
    if (s == null || !isFinite(s)) return "--:--";
    s = Math.max(0, Math.floor(s));
    const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = s % 60;
    return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${String(sec).padStart(2, "0")}` : `${m}:${String(sec).padStart(2, "0")}`;
  }
  function spoken(s) {
    s = Math.max(0, Math.floor(s || 0));
    const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = s % 60;
    if (h) return `${h} h ${m} min`;
    if (m) return `${m} min ${sec} s`;
    return `${sec} s`;
  }
  function frameUrl(fp, t, w) {
    return API.withTk(`/api/frame?path=${encodeURIComponent(fp)}&t=${Math.max(0, Math.round(t))}&w=${w || 240}`);
  }
  function isTv() { return document.documentElement.classList.contains("tv"); }
  // Nom usuel d'une définition : la LARGEUR compte (un film 2,39:1 en 1920 × 800 est
  // un « 1080p », pas un « 800p »).
  function resLabel(w, h) {
    w = +w || 0; h = +h || 0;
    if (!w && !h) return "";
    if (w >= 3200 || h >= 1800) return "4K";
    if (w >= 1900 || h >= 1000) return "1080p";
    if (w >= 1260 || h >= 700) return "720p";
    if (w >= 840 || h >= 470) return "480p";
    return (h || Math.round(w * 9 / 16)) + "p";
  }
  function nowMs() { return performance.now(); }
  function mbps(bps) { return bps > 0 ? dec((bps / 1e6).toFixed(bps >= 1e7 ? 0 : 1).replace(".", ",")) + " Mb/s" : ""; }
  // Nombres à virgule française (« 0,5 s ») : point décimal en anglais.
  function dec(s) { return cvI18n.isEn ? String(s).replace(/(\d),(\d)/g, "$1.$2") : s; }
  // « 75 % » en français, « 75% » en anglais.
  function withUnit(v, unit) { return cvI18n.isEn && unit === "%" ? v + "%" : v + " " + unit; }
  function focusEl(el, visible) {
    if (!el) return;
    try { el.focus({ preventScroll: true, focusVisible: !!visible }); } catch (_) { try { el.focus(); } catch (__) {} }
  }

  /* ── État ───────────────────────────────────────────────────────────── */
  let _isOpen = false, _session = 0, _switchSeq = 0, _opener = null;
  let _filePath = "", _directUrl = null, _liveUrl = null, _clipId = "";
  let _episodeCtx = null, _check = null, _realDur = 0;
  let _playSessionId = "", _resumeGuard = 0, _lastSavedPos = -1, _serverBase = null, _ended = false;
  let _saveTimer = null;
  let _titleMain = "", _titleSub = "", _fullTitle = "";
  let _touchUI = false, _lastInputKeyboard = false, _lastTouchAt = 0, _lastGestureAt = 0;
  let _autoChain = 0;
  let _chanSkips = 0, _chanAnchor = 0;
  let _creditsRefetched = false;
  let _startedOnce = false;          // 1re image affichée pour ce titre

  // Pistes et réglages du titre courant
  let _subList = [], _activeSub = null, _subCues = null, _subDelay = 0, _subTimer = 0, _subLastText = "";
  let _localSub = null, _localSubSeq = 0;
  let _subFrame = 0, _subNextEdge = Infinity, _subClock = -1;
  let _autoMode = "off", _subsReady = false, _audioReady = false, _autoSubsDone = false, _autoSubsWait = 0;
  let _applyingTrackPref = false;
  let _startupAudioPending = false;
  let _audioList = [], _activeAudio = null;
  let _qualityList = [], _activeQuality = "native";
  let _qualityContext = "", _qualityEditContext = "";
  let _titlePref = {}, _titlePrefKey = "", _titlePrefsStore = "";
  let _loopA = null, _loopB = null, _returnSubs = false;
  let _chapters = [];
  let _skipSegments = null, _skipActive = null, _skipIsNext = false, _skipTuckT = null;
  let _segmentCache = null;
  function _segmentModel() {
    const duration=_dur();
    if(!_segmentCache||_segmentCache.raw!==_skipSegments||_segmentCache.chapters!==_chapters||_segmentCache.duration!==duration)
      _segmentCache={raw:_skipSegments,chapters:_chapters,duration,value:window.CvSegments?CvSegments.resolve({segments:_skipSegments,chapters:_chapters,duration}):{...(_skipSegments||{}),posts:[]}};
    return _segmentCache.value;
  }

  /* Sous-titres v4 : js/subtitles.js (CvSubs, clé « cv_sub » partagée avec Paramètres). */
  function _readPlayerPref(key, fallback) {
    try { return JSON.parse(localStorage.getItem(key) || "null") ?? fallback; } catch (_) { return fallback; }
  }
  function _savePlayerPref(key, value) {
    try { localStorage.setItem(key, JSON.stringify(value)); } catch (_) {}
  }
  function _playerProfile() {
    return typeof Auth === "undefined" ? "guest" : String(Auth.user?.id ?? "guest");
  }
  function _loadTitlePrefs() {
    _titlePrefsStore = "cv_player_titles_v1_" + _playerProfile();
    _titlePrefKey = _filePath && !_episodeCtx?.isChannel ? _filePath : _clipId ? "clip:" + _clipId : "";
    const entries = _readPlayerPref(_titlePrefsStore, []);
    _titlePref = (_titlePrefKey && Array.isArray(entries) && entries.find(item => item?.[0] === _titlePrefKey)?.[1]) || {};
  }
  function _rememberTitle(patch) {
    if (!_titlePrefKey || _applyingTrackPref || _titlePrefsStore !== "cv_player_titles_v1_" + _playerProfile()) return;
    _titlePref = { ..._titlePref, ...patch };
    const entries = _readPlayerPref(_titlePrefsStore, []);
    const others = Array.isArray(entries) ? entries.filter(item => item?.[0] !== _titlePrefKey) : [];
    _savePlayerPref(_titlePrefsStore, [[_titlePrefKey, _titlePref], ...others.slice(0, 119)]);
  }
  function _subS() {
    if (!window.CvSubs) return {};
    const s = CvSubs.get(), scale = Number(_titlePref.scale);
    if (scale >= 50 && scale <= 200) s.scale = scale;
    return s;
  }
  function _applySubStyle() { if (subOvl && window.CvSubs) CvSubs.applyStyle(subOvl, _subS()); }
  function _setPlayerSubStyle(patch) {
    if (!window.CvSubs) return;
    if (_titlePrefKey && patch.scale != null) {
      const { scale, ...style } = patch;
      _rememberTitle({ scale: Math.min(200, Math.max(50, Number(scale) || 100)) });
      CvSubs.set(style);
    } else CvSubs.set(patch);
  }

  /* ── Moteur ─────────────────────────────────────────────────────────── */
  const engine = window.CvEngine.create(video, {
    busy: (on, info) => _onBusy(on, info || {}),
    state: playing => _onPlayState(playing),
    mode: info => _onMode(info),
    fatal: err => _onFatal(err),
    ended: () => _onEnded(),
    codecs: () => { if (_page === "info") _renderPanel(); },
    seeked: () => { _subLastText = "#"; _updateSubOverlay(); _paint(); },
    switching: () => _freeze(),
    fallback: f => _onFallback(f),
    net: online => _osd(online ? "info" : "offline", online ? tr("Connexion rétablie") : tr("Connexion perdue : reprise dès son retour")),
    // Relance décidée par le moteur (réseau revenu, serveur de nouveau joignable) : la carte
    // d'erreur s'efface d'elle-même, le chargement prend le relais.
    retrying: info => {
      if (errorEl && !errorEl.hidden) { _hideError(); _osd("info", tr("Connexion rétablie : reprise")); }
      _showPrestart(info && info.target != null ? info.target : _ct());
    },
    liveReset: () => _liveSubsReset(),
    liveTracks: found => _liveTracksFound(found),
    liveCues: d => _liveCuesParsed(d),
  });
  const _ct = () => engine.time();
  function _dur() {
    if (_realDur > 0) return _realDur;
    return engine.duration();
  }
  function _isPaused() { return !engine.wantsPlay(); }

  function _newPlaySessionId() {
    try { if (window.crypto && crypto.randomUUID) return crypto.randomUUID(); } catch (_) {}
    return "ps-" + Date.now().toString(36) + "-" + Math.random().toString(36).slice(2, 10);
  }

  /* Titre « terminé » (C4) : ≥ 92 % de la durée, ou dans le générique de fin connu. */
  function _isFinishedPos(pos, d, creditsStart) {
    if (!(d > 60) || !(pos > 0)) return false;
    if (pos >= d * FINISHED_RATIO) return true;
    return creditsStart > d * 0.5 && pos >= creditsStart;
  }
  function _resumeFrom(p) {
    if (!p || p.finished === true) return 0;
    const pos = Number(p.resume_at != null ? p.resume_at : p.position) || 0;
    const dur = Number(p.duration) || 0;
    if (_isFinishedPos(pos, dur, 0)) return 0;
    return pos > 0 ? pos : 0;
  }
  function _creditsStartSec() {
    const c = _segmentModel().credits;
    return (c && c.start > 0) ? c.start : 0;
  }
  // Scène APRÈS le générique : générique détecté qui se termine avant la fin du fichier.
  function _hasPostCredits() {
    const model=_segmentModel();
    return model.posts.length>0||!!model.estimate;
  }
  function _curEp() {
    const c = _episodeCtx;
    return c && Array.isArray(c.episodes) ? c.episodes[c.currentIndex] || null : null;
  }
  function _movie() {
    try {
      if (_filePath && typeof App !== "undefined" && App && Array.isArray(App.movies)) return App.movies.find(m => m.file_path === _filePath) || null;
    } catch (_) {}
    return null;
  }

  /* ═════════════════════════════════════════════════════════════════════
     OUVERTURE / FERMETURE
     ═════════════════════════════════════════════════════════════════════ */
  function open(filePath, title = "", startSec = 0, episodeCtx = null, liveUrl = null, directUrl = null, handoff = null) {
    if (!handoff && window.CvTheater?.routePlayback(filePath, title, startSec, episodeCtx, liveUrl, directUrl)) return true;
    if (window.CvVideoRooms?.blocksOpen(filePath)) return;
    window.CvVideoQueue?.onOpen();
    // Bandes-annonces, musique et radio coupées : jamais deux sons à la fois.
    if (window.stopAllTrailers) { try { window.stopAllTrailers(); } catch (_) {} }
    _pauseOtherAudio();
    _stopNight();
    // Un autre titre tournait (mini-lecteur, zapping) : on enregistre SA position.
    _leaveCurrent(false);
    engine.stop();
    { const ae = document.activeElement;
      if (!_isOpen && ae && ae !== document.body && !overlay.contains(ae)) _opener = ae; }
    const sess = ++_session;
    _handoff = handoff;
    _switchSeq++;
    _isOpen = true;
    _clipQueue = null;               // playClips la remet juste après
    _liveUrl = liveUrl || null;
    _directUrl = directUrl || null;
    _filePath = liveUrl || directUrl ? "" : (filePath || "");
    _clipId = _clipIdFrom(directUrl);
    _episodeCtx = episodeCtx;
    _loadTitlePrefs();
    _loopA = _loopB = null;
    _returnSubs = false;
    _check = null;
    _realDur = 0;
    _ended = false;
    _startedOnce = false;
    _pauseDismissed = false;
    _creditsRefetched = false;
    _lastSavedPos = -1;
    _serverBase = null;
    _playSessionId = _newPlaySessionId();
    window.CvPlaybackTimeline?.begin(_playSessionId);
    startSec = Math.max(0, Number(startSec) || 0);
    _resumeGuard = startSec;
    _chanAnchor = startSec;
    // Pistes remises à zéro
    _activeSub = null; _subList = []; _subDelay = Math.max(-30, Math.min(30, Number(_titlePref.delay) || 0)); _subCues = null;
    _localSub = null;
    _activeAudio = null; _audioList = [];
    _startupAudioPending = false;
    _qualityList = []; _activeQuality = "native";
    _qualityContext = ""; _qualityEditContext = "";
    _chapters = [];
    _skipSegments = null; _skipActive = null;
    _autoMode = _readAutoMode();
    _subsReady = false; _audioReady = false; _autoSubsDone = false;
    clearTimeout(_autoSubsWait);
    if (window.CvSubs) CvSubs.voice.resetLevel();
    _clearTrack();
    _cancelAutoAdv();
    _hideEndScreen();
    _hideStill(true);
    _hideDialog();
    _hideError();
    _closePanels();
    _setEpsOpen(false);
    _unfreeze();
    if (skipBtn) skipBtn.classList.add("hidden");

    _setTitle(title, episodeCtx);
    _renderBarMarks();
    _setBadges();
    overlay.classList.toggle("is-live", !!liveUrl);
    overlay.classList.add("is-starting");
    overlay.classList.remove("minimized", "is-ended", "has-error", "has-dialog");
    try {
      if (window.matchMedia && matchMedia("(hover: none) and (pointer: coarse)").matches) { _touchUI = true; overlay.classList.add("is-touch"); }
    } catch (_) {}
    if (liveBadge) liveBadge.hidden = !liveUrl;
    _applySpeed(liveUrl ? 1 : _savedSpeed(), true);
    _applyFit(_savedFit(), true);
    _restoreVolume();
    try {
      const pu = liveUrl ? "" : _posterFor(_filePath, episodeCtx, _clipId);
      if (pu) video.poster = pu; else video.removeAttribute("poster");
    } catch (_) {}

    overlay.classList.remove("hidden");
    requestAnimationFrame(() => { if (_session === sess) overlay.classList.add("visible"); });
    document.body.style.overflow = "hidden";
    _onPlayState(true);
    _paint();
    showControls();
    _showPrestart(startSec);

    _dvrStop();
    if (liveUrl) {
      engine.openLive(liveUrl);
      _dvrStart();
    } else if (directUrl) {
      engine.openUrl(directUrl, { clipId: _clipId, start: startSec });
    } else {
      _startLibrary(sess, _filePath, startSec);
    }

    const hasCtx = !!episodeCtx;
    if (prevEpBtn) prevEpBtn.hidden = !(hasCtx && _getPrevEp());
    if (nextEpBtn) nextEpBtn.hidden = !(hasCtx && _getNextEp()) && !_hasWaitingVideoQueue();
    if (epListBtn) epListBtn.hidden = !hasCtx;
    _updateNavLabels();
    _msSetup();
    _checkDevices();
    _layoutSubs();
    // Une fiche lente ne doit pas limiter définitivement Reprendre à un seul épisode.
    if (episodeCtx && episodeCtx.detailsPending) {
      Promise.resolve(episodeCtx.detailsPending).then(data => _completeEpisodeContext(sess, filePath, data)).catch(() => {});
    }
    window.CvVideoRooms?.opened(roomPlayback({ position: startSec, playing: true }));
    return true;
  }

  function _completeEpisodeContext(sess, fp, data) {
    if (sess !== _session || !_isOpen || fp !== _filePath || !_episodeCtx || !data ||
        typeof _buildEpCtx !== "function") return;
    if (data.show_key && _episodeCtx.showKey && data.show_key !== _episodeCtx.showKey) return;
    const ctx = _buildEpCtx(data, fp);
    if (!ctx.episodes.some(ep => ep.file_path === fp)) return;
    _episodeCtx = ctx;
    if (prevEpBtn) prevEpBtn.hidden = !_getPrevEp();
    if (nextEpBtn) nextEpBtn.hidden = !_getNextEp() && !_hasWaitingVideoQueue();
    if (epListBtn) epListBtn.hidden = false;
    _updateNavLabels();
    if (_epsOpen && episodePanel) episodePanel.open(ctx);
    if (_ended && !_usesVideoQueue() && _getNextEp()) { _hideEndScreen(); _finishEpisodeNavigation(); }
  }

  function _clipIdFrom(url) {
    const m = /\/api\/music\/video\/stream\/([^?&#/]+)/.exec(String(url || ""));
    if (!m) return "";
    try { return decodeURIComponent(m[1]); } catch (_) { return m[1]; }
  }
  function _pauseOtherAudio() {
    if (window.CvTheater?.output?.()) window.Music?.cvTheaterExit?.();
    try { const ma = $("music-audio"); if (ma && !ma.paused) ma.pause(); } catch (_) {}
    try { if (window.Radio && Radio.current && typeof Radio.pause === "function") Radio.pause(); } catch (_) {}
  }
  function _withTimeout(p, ms) {
    return Promise.race([Promise.resolve(p).catch(() => null), new Promise(r => setTimeout(r, ms))]);
  }

  /* Démarrage d'un fichier de BIBLIOTHÈQUE : sonde C2 (SANS ffmpeg) → vraie cause si le
     fichier est illisible, mode direct ou HLS, durée ; reprise bornée (C4) ; plafond de
     qualité ; piste audio retenue pour la série. Puis le moteur lance la lecture. */
  let _waits = {}, _openStart = 0;
  let _handoff = null;
  async function _startLibrary(sess, fp, startSec) {
    // Le contrôle indispensable part avant les métadonnées secondaires.
    const check=API.streamCheck(fp,{cv_session:_playSessionId},900).catch(()=>null);
    _waits = {
      segments: startSec>0?_fetchSkipSegments(fp):null,
      quality: _fetchQualityTracks(fp),
      audio: !_handoff&&_serAudioWanted()?_fetchAudioTracks(fp):null,
    };
    if (!(_episodeCtx && _episodeCtx.isChannel)) {
      (_episodeCtx ? API.seriesProgress(fp) : API.movieProgress(fp))
        .then(p => { if (sess === _session) _serverBase = Number(p && p.position) || 0; })
        .catch(() => {});
    }
    await _checkAndStart(sess, fp, startSec, check);
  }
  /* Sonde C2 puis départ du moteur. « Réessayer » la rejoue telle quelle quand l'échec est
     arrivé AVANT le moteur (disque, fichier absent, accès) : le moteur n'a alors rien à
     relancer, et sans ça l'écran de chargement tournait dans le vide. */
  async function _checkAndStart(sess, fp, startSec, pendingCheck) {
    _openStart = startSec;
    const waits = _waits;
    let info = null;
    try { info = await (pendingCheck||API.streamCheck(fp, {cv_session:_playSessionId}, 900)); } catch (_) { info = null; }
    if (sess !== _session) return;
    _check = info && !info._unsupported && info.status!=="storage_busy" ? info : null;
    _setQualityContext(_check);
    const dd = Number(_check && _check.duration);
    if (dd > 0) { _realDur = dd; _paint(); _renderBarMarks(); }
    const st = _checkStatus(info);
    if (st === "missing" || st === "unreadable" || st === "forbidden") {
      const conversion = st === "unreadable" && info?.http === 503;
      _failPlayback(conversion ? info.reason : _errorDetail(st, info && info.reason),
        conversion ? "Code 503 · conversion" : _errorCode(st), info?.storage_failure || st === "missing");
      return;
    }
    if (!(_realDur > 0)) _fetchDuration(fp);
    _setBadges();

    // Une seule fenêtre d'attente pour les options nécessaires, pas trois délais successifs.
    const options=[];
    if(_qualityCap()||_want4k())options.push(waits.quality);
    if(!_handoff&&_serAudioWanted())options.push(waits.audio);
    if(options.length){await _withTimeout(Promise.allSettled(options),500);if(sess!==_session)return;}

    // Reprise d'un titre TERMINÉ → « Revoir » depuis 0 (C4) : durée + début du générique.
    if (!_handoff && startSec > 0 && !window.CvVideoRooms?.following()) {
      if (_isFinishedPos(startSec, _dur(), _creditsStartSec())) { startSec = 0; _resumeGuard = 0; _showPrestart(0); }
    }
    // Les préférences explicites partagent une attente maximale de 500 ms.
    if (_qualityCap() || _want4k()) {
      _applyQualityCap();
    }
    // Piste audio retenue pour la série : on l'applique DÈS le départ (pas de rechargement).
    let audio = _handoff?.audio ?? null;
    if (_handoff) {
      _activeAudio = audio;
    } else if (_serAudioWanted()) {
      const t = _serAudioTrack();
      if (t) { audio = t.index; _activeAudio = t.index; _renderPanelIf("av"); }
      _startupAudioPending = !_audioReady;
    }
    engine.openLibrary({ path: fp, start: startSec, check: _check, duration: _realDur, quality: _activeQuality, audio,
      autoplay: !_handoff && (window.CvVideoRooms?.autoplay(fp, true) ?? true), session: _playSessionId });
    startSaveTimer();
    // Les menus se complètent après le départ du flux et ne retardent pas la première image.
    if(!waits.segments)waits.segments=_fetchSkipSegments(fp);
    if(!waits.audio)waits.audio=_fetchAudioTracks(fp);
    _fetchSubtitles(fp);_fetchChapters(fp);
  }

  function _checkStatus(info) {
    if (!info) return "";
    if (info.status) return info.status;
    if (info._http === 401 || info._http === 403) return "forbidden";
    return "";
  }

  /* On quitte le titre courant : sauvegarde UNIQUE (ou de sa FIN s'il est terminé, C4),
     puis on oublie le chemin — plus aucune sauvegarde tardive ne peut le ré-écrire. */
  function _leaveCurrent(markFinished) {
    if (!_filePath) return;
    stopSaveTimer();
    const d = Math.floor(_dur());
    if (markFinished && d > 0) saveProgress(d);
    else saveProgress();
    _filePath = "";
  }

  function close() {
    window.Devices?.playerClosed?.();
    window.CvVideoRooms?.closed(roomPlayback());
    _leaveCurrent(false);
    _session++;
    _switchSeq++;
    _isOpen = false;
    _stopNight();
    stopSaveTimer();
    engine.stop();
    _cancelAutoAdv();
    _clearSleep();
    _hideBusy(true);
    _unfreeze();
    _episodeCtx = null;
    _skipSegments = null; _skipActive = null;
    if (skipBtn) skipBtn.classList.add("hidden");
    _ended = false;
    _resumeGuard = 0;
    _lastSavedPos = -1;
    _chanSkips = 0;
    _autoChain = 0;
    _activeQuality = "native";
    _titlePrefKey = ""; _titlePref = {};
    _loopA = _loopB = null; _returnSubs = false;
    _clearTrack();
    _realDur = 0; _check = null;
    _activeSub = null; _subList = []; _activeAudio = null; _audioList = []; _qualityList = [];
    _localSub = null;
    overlay.classList.remove("is-sub-drop");
    _closePanels();
    _setEpsOpen(false);
    _hideEndScreen();
    _hideStill(true);
    _hideDialog();
    _hideError();
    clearTimeout(_skipTuckT);
    clearTimeout(_hideTimer);
    _stopRaf();
    _dvrStop();
    overlay.classList.remove("is-live", "is-paused", "has-panel", "is-ended", "controls-visible", "is-busy", "is-slow", "is-starting");
    if (liveBadge) liveBadge.hidden = true;
    if (nextEpBtn) nextEpBtn.hidden = true;
    if (prevEpBtn) prevEpBtn.hidden = true;
    if (epListBtn) epListBtn.hidden = true;
    overlay.classList.remove("visible", "minimized");
    _directUrl = null; _liveUrl = null; _clipId = ""; _clipQueue = null;
    overlay.style.cursor = "";
    video.removeAttribute("poster");
    _msRelease();
    clearInterval(_devTimer); _devTimer = 0;
    const closedSession = _session;
    setTimeout(() => { if (_session === closedSession) overlay.classList.add("hidden"); }, 300);
    const op = _opener; _opener = null;
    setTimeout(() => {
      if (_session !== closedSession) return;
      const ae = document.activeElement;
      if (ae && ae !== document.body && !overlay.contains(ae)) return;
      if (op && op.isConnected && op.getClientRects().length && !op.closest("[inert]")) { focusEl(op, _lastInputKeyboard || isTv()); return; }
      if (isTv() && typeof window._cvFocusContent === "function") window._cvFocusContent();
    }, 320);
    document.body.style.overflow = "";
    if (_fsElement()) { const ex = document.exitFullscreen || document.webkitExitFullscreen; try { const p = ex && ex.call(document); if (p && p.catch) p.catch(() => {}); } catch (_) {} }
    setTimeout(() => { try { window.refreshInProgress && window.refreshInProgress(); } catch (_) {} }, 700);
  }

  /* ── Titre sur deux niveaux ───────────────────────────────────────────
     « 13 Reasons Why — S01E04 — Cassette 2 » → titre « 13 Reasons Why » + sous-titre
     « S1 · É4 · Cassette 2 ». Chaîne : le film d'abord. Surtitre : Clip, YouTube,
     chaîne, TV en direct. Film : « 2021 · 1 h 52 » en sous-titre. */
  function _setTitle(title, ctx) {
    let main = String(title || "").trim(), sub = "", kicker = "";
    const parts = main.split(/\s+[—–]\s+/).map(s => s.trim()).filter(Boolean);
    const ep = ctx && Array.isArray(ctx.episodes) ? ctx.episodes[ctx.currentIndex] : null;
    if (ctx && !ctx.isChannel && ep) {
      main = ctx.seriesName || parts[0] || main;
      sub = tr("S{s} · É{e}", { s: ep.season_number || 1, e: ep.episode_number || 1 }) + (ep.title ? ` · ${ep.title}` : "");
    } else if (ctx && ctx.isChannel) {
      main = parts.length > 1 ? parts.slice(1).join(" — ") : (ep && ep.title) || main;
      kicker = tr("Chaîne · {name}", { name: ctx.seriesName || parts[0] || "" });
    } else if (parts.length > 1) {
      main = parts[0];
      sub = parts.slice(1).join(" · ");
    }
    sub = sub.replace(/\bS(\d{1,2})E(\d{1,3})\b/gi, (m, s, e) => tr("S{s} · É{e}", { s: +s, e: +e }));
    if (/^en direct$/i.test(sub)) sub = "";
    if (_liveUrl) kicker = tr("TV en direct");
    else if (_directUrl) kicker = tr("Clip vidéo");
    else if (!ctx && _filePath) {
      const yt = /[\\/]downloads[\\/]([^\\/]+)[\\/][^\\/]+$/i.exec(_filePath);
      const m = _movie();
      if (yt) kicker = "YouTube · " + yt[1];
      else if (m && !sub) {
        const bits = [];
        if (m.year) bits.push(String(m.year));
        const rt = Number(m.runtime) || 0;
        if (rt > 0) bits.push(rt >= 60 ? tr("{h} h {m}", { h: Math.floor(rt / 60), m: String(rt % 60).padStart(2, "0") }) : `${rt} min`);
        sub = bits.join(" · ");
      }
    }
    _titleMain = main; _titleSub = sub;
    _fullTitle = sub && !(_filePath && !ctx && /^\d{4}( · |$)/.test(sub)) ? `${main} · ${sub}` : main;
    titleEl.textContent = main;
    titleEl.title = _fullTitle;
    if (subtitleEl) { subtitleEl.textContent = sub; subtitleEl.hidden = !sub; }
    if (kickerEl) { kickerEl.textContent = kicker; kickerEl.hidden = !kicker; }
  }

  // Image d'attente : still de l'épisode (w780), backdrop du film (w1280), vignette du clip.
  function _posterFor(fp, ctx, clipId) {
    try {
      const ep = ctx && Array.isArray(ctx.episodes) ? ctx.episodes[ctx.currentIndex] : null;
      if (ep && ep.still_path) return API.imageUrl(ep.still_path, "w780");
      if (clipId) return API.mvThumbUrl(clipId);
      if (fp && typeof App !== "undefined" && App && Array.isArray(App.movies)) {
        const m = App.movies.find(x => x.file_path === fp);
        if (m && m.backdrop_path) return API.imageUrl(m.backdrop_path, "w1280");
      }
      if (fp && /[\\/]downloads[\\/]/i.test(fp) && API.youtubeThumbUrl) return API.youtubeThumbUrl(fp);
    } catch (_) {}
    return "";
  }

  /* ═════════════════════════════════════════════════════════════════════
     ÉTATS DU MOTEUR : lecture/pause, occupation, mode, erreur, fin
     ═════════════════════════════════════════════════════════════════════ */
  function _onPlayState(playing) {
    const paused = !playing;
    const ico = paused ? IC.play : IC.pause;
    const lbl = paused ? tr("Lecture") : tr("Pause");
    if (playBtn) { playBtn.innerHTML = ico; playBtn.setAttribute("aria-label", lbl); }
    if (cPlay) { cPlay.innerHTML = ico; cPlay.setAttribute("aria-label", lbl); }
    overlay.classList.toggle("is-paused", paused);
    if (paused) {
      clearTimeout(_hideTimer);
      overlay.classList.add("controls-visible");
      overlay.style.cursor = "";
      _pauseDismissed = false;
      _hideStill();                                  // fiche de pause après stabilisation du moteur
      clearTimeout(_subTimer); _subTimer = 0;
      _stopSubFrames();
      if (_filePath && !_ended && _startedOnce) { saveProgress(); stopSaveTimer(); }
      _stopRaf();
    } else {
      _hideStill(true);
      if (_endscreenOn) _hideEndScreen();
      if (_ended) _ended = false;                    // relancé après la fin : on revoit
      if (_endCardOn) _resetAutoAdvCard();
      if (_filePath && !_saveTimer) startSaveTimer();
      if (_subCues) { _subLastText = "#"; _updateSubOverlay(); }
      showControls();
      _kickRaf();
    }
    if (overlay.classList.contains("minimized")) _syncMini();
    _syncSubMotion(paused || _busy.on || video.seeking);
    _msState();
    if (!_prestart) window.CvVideoRooms?.changed(roomPlayback({ playing }));
  }

  let _busy = { on: false, reason: "", target: null, slow: false };
  let _busyShowT = null, _busyRetryT = null, _prestart = false;
  // Avant même que le moteur ne démarre (sonde C2 en cours) : écran de départ.
  function _showPrestart(target) {
    _prestart = true;
    _onBusy(true, { reason: "start", target: target > 0 ? target : null, slow: false });
  }
  function _onBusy(on, info) {
    if (on) {
      _busy = { on: true, reason: info.reason || "load", target: info.target != null ? info.target : null, slow: !!info.slow };
      _hideStill(true);
      overlay.classList.add("is-busy");
      overlay.classList.toggle("is-slow", _busy.slow);
      clearTimeout(_hideTimer);
      overlay.classList.add("controls-visible");
      overlay.style.cursor = "";
      // 250 ms avant d'afficher : un saut dans le tampon ne clignote pas.
      if (loadingEl.hidden && !_busyShowT) {
        _busyShowT = setTimeout(() => { _busyShowT = null; if (_busy.on) { loadingEl.hidden = false; _renderBusy(); } }, _busy.reason === "start" ? 0 : 250);
      } else if (!loadingEl.hidden) _renderBusy();
      if (!_busyRetryT) _busyRetryT = setTimeout(() => { _busyRetryT = null; if (_busy.on && loadingRetry) loadingRetry.hidden = !(_filePath || _directUrl || _liveUrl); }, 10000);
      _paint();
      _syncSubMotion(true);
      return;
    }
    if (_prestart && engine.mode === "") return;   // le moteur n'a pas encore démarré
    _hideBusy(false);
  }
  function _hideBusy(force) {
    _prestart = false;
    const was = _busy.on;
    _busy = { on: false, reason: "", target: null, slow: false };
    clearTimeout(_busyShowT); _busyShowT = null;
    clearTimeout(_busyRetryT); _busyRetryT = null;
    overlay.classList.remove("is-busy", "is-slow");
    _syncSubMotion();
    if (loadingEl) loadingEl.hidden = true;
    if (loadingRetry) loadingRetry.hidden = true;
    if (loadingImg) { loadingImg.hidden = true; loadingImg.removeAttribute("src"); delete loadingImg.dataset.t; }
    if (!force && _isPaused()) _hideStill();
    if (!force && was) {
      if (!_isPaused()) {
        overlay.classList.remove("is-starting");
        _startedOnce = true;
        _unfreeze();
        showControls();
      } else if (video.readyState >= 2) {
        overlay.classList.remove("is-starting");
        _unfreeze();
      }
    }
  }
  function _renderBusy() {
    if (!_busy.on) return;
    const r = _busy.reason;
    const is4k = _srcIs4k();
    let label = "";
    if (r === "offline") label = tr("Connexion perdue : la lecture reprendra toute seule");
    else if (r === "seek") label = _busy.target != null ? fmt(_busy.target) : "";
    else if (r === "switch") label = _busy.slow ? tr("Préparation du flux…") : "";
    else if (r === "stall") label = _busy.slow ? tr("Connexion lente…") : "";
    else label = _busy.slow ? (is4k && _activeQuality === "4k" ? tr("Préparation du flux 4K…") : tr("Préparation du flux…")) : "";
    if (loadingLbl) { loadingLbl.textContent = label; loadingLbl.hidden = !label; }
    loadingEl.dataset.reason = r;
    // Vignette de la position visée (arrondie à 5 s : même cache que l'aperçu de la barre).
    // Demandée seulement si l'attente dure (chaque /api/frame inédit lance un ffmpeg).
    const t = _busy.target;
    if (loadingImg && _filePath && t != null && (r === "seek" || r === "start" && t > 0)) {
      const b = Math.round(t / 5) * 5;
      if (loadingImg.dataset.t !== String(b)) {
        loadingImg.dataset.t = String(b);
        const u = frameUrl(_filePath, b, 320);
        const im = new Image();
        im.onload = () => { if (_busy.on && loadingImg.dataset.t === String(b)) { loadingImg.src = u; loadingImg.hidden = false; } };
        im.src = u;
      }
    } else if (loadingImg && r !== "seek") { loadingImg.hidden = true; }
  }
  if (loadingRetry) loadingRetry.addEventListener("click", e => { e.stopPropagation(); loadingRetry.hidden = true; engine.retry(); });

  function _onMode(info) {
    overlay.dataset.mode = (info && info.mode) || "";      // crochet design / diagnostic
    window.CvPlaybackTimeline?.network(_modeShort(), 0, _ct());
    _setBadges();
    if (_page === "info") engine.checkOutput();
    if (_page === "info" || _page === "quality" || _page === "tools") _renderPanel();
    if (info && info.mode === "progressive" && info.compat) overlay.classList.add("is-compat");
    else overlay.classList.remove("is-compat");
  }
  function _onFallback(f) {
    if (!f) return;
    if (f.to === "progressive" && _isOpen) _osd("info", tr("Lecture instable : mode compatible"));
    else if (f.from === "direct" && f.to === "hls") _osd("info", tr("Passage en lecture adaptée"));
    else if (f.from === "url" && f.to === "hls") _osd("info", tr("Clip converti pour ce navigateur"));
    _setBadges();
  }
  function _onFatal(err) {
    _hideBusy(true);
    _unfreeze();
    const st = err && err.status;
    if (_liveUrl) {
      window.dispatchEvent(new CustomEvent('cv:livetv-fatal', {detail:{url:_liveUrl,status:st,reason:err?.reason||''}}));
      _showError(tr("Cette chaîne ne diffuse pas pour le moment."), tr("Direct · {reason}", { reason: (err && err.reason) || tr("flux indisponible") })); return;
    }
    if (_directUrl) { _showError(tr("Ce clip n'a pas pu être lu."), tr("Clip · flux indisponible")); return; }
    if (st === "interrupted") { _failPlayback(tr("La lecture s'est interrompue avant la fin : le fichier est illisible à cet endroit."), tr("Flux interrompu")); return; }
    // Serveur injoignable : passer au programme suivant d'une chaîne n'y changerait rien ;
    // le moteur relancera tout seul ce titre dès que le serveur répondra.
    if (st === "network") { _showError(_errorDetail(st), _errorCode(st)); return; }
    _failPlayback(_errorDetail(st, err && err.reason), _errorCode(st, err && err.reason),
      st === "missing" || st === "unreadable" || st === 404 || st === 502);
  }

  /* ── Image figée pendant un changement (piste, qualité, secours) ─────────
     Capture de l'image courante dans un canvas posé sur la vidéo : jamais d'écran noir
     le temps que le nouveau flux arrive. (Un flux d'un autre site sans CORS reste
     DESSINABLE : on ne lit jamais les pixels.) */
  function _freeze() {
    if (!freezeCv || !video.videoWidth || video.readyState < 2) return;
    try {
      freezeCv.width = video.videoWidth;
      freezeCv.height = video.videoHeight;
      freezeCv.getContext("2d").drawImage(video, 0, 0, freezeCv.width, freezeCv.height);
      freezeCv.hidden = false;
      clearTimeout(freezeCv._t);
      freezeCv._t = setTimeout(_unfreeze, 20000);
    } catch (_) { freezeCv.hidden = true; }
  }
  function _unfreeze() { if (freezeCv && !freezeCv.hidden) { freezeCv.hidden = true; clearTimeout(freezeCv._t); } }

  /* ── Pastilles d'état (4K, HDR, Compatible) : seulement si utiles ──────── */
  function _srcIs4k() {
    const nat = _qualityList.find(q => q.native);
    const h = (_check && +_check.height) || (nat && +nat.height) || 0;
    const w = (_check && +_check.width) || (nat && +nat.width) || 0;
    return h >= 1800 || w >= 3200;
  }
  function _setBadges() {
    if (!badgesEl) return;
    const out = [];
    const inf = engine.info();
    if (inf.mode === "progressive" && inf.compat) out.push(["Compatible", tr("Mode compatible : vidéo réencodée en H.264 de base")]);
    const w = video.videoWidth || 0, h = video.videoHeight || 0;
    if (w && h && !(inf.mode === "progressive" && inf.compat)) {
      if (h >= 1800 || w >= 3200) out.push(["4K", tr("Lecture en {w} × {h}", { w, h })]);
      else if (_srcIs4k() && _filePath) {
        const cap = _activeQuality !== "native" && _activeQuality !== "4k" ? " · " + tr("plafond de qualité choisi") : "";
        out.push([tr("{res} · source 4K", { res: resLabel(w, h) }), tr("Source 4K lue en {w} × {h}", { w, h }) + cap]);
      } else if (!_filePath && (w >= 1900 || h >= 1000)) out.push(["HD", tr("Lecture en {w} × {h}", { w, h })]);
    }
    if (_check && _check.hdr && inf.videoCopy) {
      out.push(["HDR", tr("Grande gamme dynamique de la source conservée")]);
    }
    badgesEl.innerHTML = out.map(([t, tip]) => `<span class="plx-badge" title="${esc(tip)}">${esc(t)}</span>`).join("");
  }
  video.addEventListener("loadedmetadata", () => { _setBadges(); _layoutSubs(); });
  video.addEventListener("resize", () => { _setBadges(); _layoutSubs(); });

  /* ═════════════════════════════════════════════════════════════════════
     ERREURS : carte centrée, VRAIE raison, issues
     ═════════════════════════════════════════════════════════════════════ */
  function _errorDetail(status, reason) {
    let detail = tr("Ce format n'est pas lisible par le navigateur.");
    if (status === "missing" || status === 404)          detail = tr("Le serveur ne trouve plus le fichier de ce titre.");
    else if (status === "unreadable" || status === 502)  detail = tr("Le serveur n’arrive pas à lire ce fichier.");
    else if (status === "forbidden" || status === 403)   detail = tr("Accès refusé à ce fichier (session expirée ou emplacement non autorisé). Reconnecte-toi puis réessaie.");
    else if (status === "network")                        detail = tr("Le serveur ne répond pas. Vérifie la connexion : la lecture reprendra toute seule dès son retour.");
    else if (status === "storage_busy" || status === 503) detail = tr("Le stockage ou le serveur répond trop lentement. La lecture reprendra automatiquement dès qu’il sera disponible.");
    else if (status === "server" || (typeof status === "number" && status >= 500)) detail = tr("Erreur de conversion sur le serveur (ffmpeg).");
    else if (status === "quality_unavailable") detail = tr("Ce flux n’a pas pu être lu dans la qualité demandée. Tu peux réessayer ou choisir le mode compatible pour adapter l’image.");
    // Raison du serveur ajoutée seulement si elle APPORTE quelque chose (disque, fichier
    // absent, accès, réseau et conversion ont déjà leur phrase claire).
    const known = status === "missing" || status === "unreadable" || status === "forbidden" || status === "network" || status === "server" || status === 404 || status === 502 || status === 403;
    if (!known && reason && typeof reason === "string" && reason.length < 300 && detail.indexOf(reason) < 0) detail += "\n" + reason;
    return detail;
  }
  function _errorCode(status, reason) {
    // Les codes traduits gardent « Code 404 · … » en tête (_showError s'en sert).
    if (status === "missing" || status === 404)    return tr("Code 404 · fichier absent");
    if (status === "unreadable" || status === 502) return tr("Code 502 · lecture du fichier");
    if (status === "forbidden" || status === 403)  return tr("Code 403 · accès");
    if (status === "storage_busy" || status === 503) return tr("Code 503 · temporairement indisponible");
    if (status === "server")                        return "Code " + (/^\d{3}$/.test(String(reason)) ? reason : "5xx") + " · conversion";
    if (status === "network")                       return tr("Réseau · serveur injoignable");
    if (status === "quality_unavailable")           return tr("Qualité d’origine indisponible");
    if (typeof status === "number" && status > 0)   return "Code " + status;
    return tr("Format non pris en charge");
  }
  /* Échec définitif : sur une CHAÎNE on saute au programme suivant (3 fois au plus — un
     disque illisible ne doit pas arrêter la chaîne), sinon carte d'erreur. */
  function _failPlayback(detail, code, storage) {
    _hideBusy(true);
    if (_episodeCtx && _episodeCtx.isChannel && _getNextEp() && _chanSkips < 3) {
      _chanSkips++;
      _osd("info", tr("Programme indisponible : suivant"));
      _playNextEpisode(false);
      return;
    }
    _showError(detail, code, storage);
  }
  function _hideError() {
    if (!errorEl) return;
    errorEl.hidden = true;
    errorEl.innerHTML = "";
    overlay.classList.remove("has-error");
  }
  function _showError(msg, code, storage) {
    _hideBusy(true);
    _hideStill(true);
    _closePanels();
    _setEpsOpen(false);
    _resetAutoAdvCard();
    if (skipBtn) { skipBtn.classList.add("hidden"); _skipActive = null; }
    // Plus rien ne joue : le bouton repasse sur « Lecture » (sans l'écran « Vous regardez »).
    [playBtn, cPlay].forEach(b => { if (b) { b.innerHTML = IC.play; b.setAttribute("aria-label", tr("Lecture")); } });
    const lines = String(msg || "").split("\n");
    const offline = /^Réseau/.test(code || "") || code === tr("Réseau · serveur injoignable");
    // Disque, fichier absent, accès refusé, serveur injoignable : le mode compatible n'y
    // changerait rien — on ne le propose que pour un souci de lecture.
    const hard = offline || /^Code (404|502|403)/.test(code || "");
    const canCompat = !!_filePath && !engine.info().compat && !hard;
    const hasNext = !!_getNextEp();
    errorEl.innerHTML =
      '<div class="plx-error__card">' +
        `<div class="plx-error__icon${offline ? " is-warn" : ""}" aria-hidden="true">${offline ? IC.offline : IC.alert}</div>` +
        `<div class="plx-error__title" id="plx-error-title">${offline ? tr("Serveur injoignable") : _liveUrl ? tr("Impossible de lire cette chaîne") : tr("Impossible de lire ce titre")}</div>` +
        `<div class="plx-error__what" data-no-tr></div>` +
        '<div class="plx-error__msg" id="plx-error-msg"></div>' +
        '<div class="plx-error__reason" hidden></div>' +
        '<div class="plx-error__code"></div>' +
        '<div class="plx-error__actions">' +
          '<button type="button" class="plx-cta" data-err="retry">' + IC.replay + '<span>' + tr("Réessayer") + '</span></button>' +
          (canCompat ? '<button type="button" class="plx-sec" data-err="compat">' + tr("Mode compatible") + '</button>' : '') +
          (hasNext ? '<button type="button" class="plx-sec" data-err="next">' + (_episodeCtx && _episodeCtx.isChannel ? tr("Programme suivant") : tr("Épisode suivant")) + '</button>' : '') +
          '<button type="button" class="plx-sec" data-err="report">' + tr("Signaler le problème") + '</button>' +
          '<button type="button" class="plx-ghost" data-err="back">' + tr("Retour") + '</button>' +
        '</div>' +
      '</div>';
    errorEl.querySelector(".plx-error__what").textContent = _fullTitle || "";
    errorEl.querySelector(".plx-error__msg").textContent = lines[0] || "";
    if (lines.length > 1) { const r = errorEl.querySelector(".plx-error__reason"); r.textContent = lines.slice(1).join(" "); r.hidden = false; }
    errorEl.querySelector(".plx-error__code").textContent = code || "";
    if (storage && _filePath && !_episodeCtx) {
      const panel = errorEl.querySelector(".plx-error__card");
      const host = panel.insertBefore(document.createElement("div"), panel.querySelector(".plx-error__actions"));
      const message = panel.querySelector(".plx-error__msg");
      window.CvStorageWatch.mount(host, _filePath, {buttonClass:"plx-sec",
        describe: text => { message.textContent = text || lines[0] || ""; },
        available: () => { message.textContent = tr("Le disque est accessible. Choisis Réessayer pour relancer la lecture."); }
      });
    }
    errorEl.querySelectorAll("[data-err]").forEach(b => b.addEventListener("click", e => {
      e.stopPropagation();
      const a = b.dataset.err;
      if (a === 'report') { _reportPlayback(); return; }
      _hideError();
      if (a === "back") { close(); return; }
      if (a === "retry") {
        if (!engine.kind && _filePath) {
          // 0,6 s de chargement visible : un échec immédiat donnerait l'impression que le
          // bouton n'a rien fait.
          const s = _session;
          _showPrestart(_openStart);
          setTimeout(() => { if (s === _session && _isOpen) _checkAndStart(s, _filePath, _openStart); }, 600);
        } else { _showPrestart(_ct()); engine.retry(); }
      }
      else if (a === "compat") { _showPrestart(_ct()); engine.forceCompat(); }
      else if (a === "next") _playNextEpisode(false);
    }));
    errorEl.hidden = false;
    overlay.classList.add("has-error", "controls-visible");
    clearTimeout(_hideTimer);
    focusEl(errorEl.querySelector("[data-err='retry']"), _lastInputKeyboard || isTv());
  }

  /* ═════════════════════════════════════════════════════════════════════
     AFFICHER / MASQUER LES CONTRÔLES
     3 s de lecture (4 s au tactile et sur TV) ; JAMAIS en pause, pendant un chargement,
     un panneau, l'écran de fin, ni souris posée sur la barre. Caché = visibility:hidden
     (plus aucun bouton fantôme cliquable ou focusable).
     ═════════════════════════════════════════════════════════════════════ */
  let _hideTimer = null;
  function _hideDelay() { return (_touchUI || isTv()) ? 4000 : 3000; }
  function _chromeBusy() {
    // Souris posée sur la barre du bas : on garde. (Pas sur l'en-tête : un curseur oublié en
    // haut de l'écran garderait les contrôles affichés pour toujours.)
    return _isPaused() || _busy.on || !!_page || _epsOpen || _endscreenOn || !dialogEl.hidden || !errorEl.hidden
      || (overlay.classList.contains("minimized") && (_miniScrubbing || (_lastInputKeyboard && miniRoot?.contains(document.activeElement))))
      || (!_touchUI && bottomEl && bottomEl.matches(":hover"));
  }
  function _hideControlsNow() {
    if (_chromeBusy()) return false;
    const ae = document.activeElement;
    if (ae && ae !== overlay && ((bottomEl && bottomEl.contains(ae)) || (topEl && topEl.contains(ae)) || (centerEl && centerEl.contains(ae)) || miniRoot?.contains(ae))) {
      focusEl(overlay, false);
    }
    overlay.classList.remove("controls-visible");
    if (!_touchUI) overlay.style.cursor = "none";
    _hideTip();
    return true;
  }
  function showControls() {
    _hideStill(_isPaused() ? false : true);
    overlay.classList.add("controls-visible");
    overlay.style.cursor = "";
    clearTimeout(_hideTimer);
    _hideTimer = setTimeout(function tick() {
      if (!_isOpen) return;
      if (!_hideControlsNow() && overlay.classList.contains("controls-visible")) _hideTimer = setTimeout(tick, _hideDelay());
    }, _hideDelay());
    _kickRaf();
  }
  function _toggleControls() {
    if (overlay.classList.contains("controls-visible") && !_isPaused()) {
      clearTimeout(_hideTimer);
      if (!_hideControlsNow()) showControls();
    } else showControls();
  }
  overlay.addEventListener("mousemove", () => {
    if (_touchUI && nowMs() - _lastTouchAt < 800) return;   // « mousemove » de compatibilité au doigt
    if (_touchUI) { _touchUI = false; overlay.classList.remove("is-touch"); }
    showControls();
  });
  overlay.addEventListener("mouseleave", () => {
    if (!_isPaused() && !_busy.on && !_page && !_epsOpen && !_touchUI) { clearTimeout(_hideTimer); _hideControlsNow(); }
  });
  overlay.addEventListener("pointerdown", e => {
    _lastGestureAt = nowMs(); _autoChain = 0;
    if (e.pointerType !== "mouse") {
      _lastTouchAt = nowMs();
      if (!_touchUI) { _touchUI = true; overlay.classList.add("is-touch"); }
    }
    if (_isSurface(e.target)) return;   // la surface (vidéo) gère elle-même le tap
    showControls();
  }, true);
  // Hauteur réelle de la barre du bas → Passer, Épisode suivant, sous-titres et panneaux
  // se posent juste au-dessus (--pl-bar-h).
  if (bottomEl && typeof ResizeObserver === "function") {
    new ResizeObserver(() => { const h = bottomEl.offsetHeight; if (h > 0) overlay.style.setProperty("--pl-bar-h", h + "px"); }).observe(bottomEl);
  }
  // Position des sous-titres sur l'IMAGE réelle (2,39:1 compris) : hauteur affichée et
  // bandes noires calculées d'après object-fit: contain.
  function _layoutSubs() {
    if (!subOvl) return;
    const W = overlay.clientWidth || window.innerWidth, Hh = overlay.clientHeight || window.innerHeight;
    if (!W || !Hh) return;
    const vw = video.videoWidth || 16, vh = video.videoHeight || 9;
    const ph = overlay.dataset.fit === "contain" ? Math.min(Hh, W * vh / vw) : Hh;
    subOvl.style.setProperty("--pl-vid-h", ph.toFixed(1) + "px");
    subOvl.style.setProperty("--pl-vid-gap", ((Hh - ph) / 2).toFixed(1) + "px");
  }
  window.addEventListener("resize", () => { if (_isOpen) _layoutSubs(); });

  /* ── Surface : tactile (tap, double tap ±10 s cumulables) et souris ── */
  function _isSurface(t) {
    if (!t || !overlay.contains(t)) return false;
    if (t === video || t === overlay || t === freezeCv) return true;
    return !t.closest("button, input, a, select, [role=slider], [role=button], .plx-panel, .plx-eps, .plx-upnext, .plx-end, .plx-error, .plx-dialog, .plx-mini, .plx-skip, .player-sub-overlay, .plx-top, .plx-bottom");
  }
  let _tapTimer = null, _lastTap = { t: 0, side: 0 }, _tapCombo = { t: 0, side: 0, acc: 0 };
  function _ripple(side) {
    const el = side < 0 ? tapL : tapR;
    if (!el) return;
    const t = nowMs();
    if (_tapCombo.side === side && t - _tapCombo.t < 900) _tapCombo.acc += 10; else _tapCombo.acc = 10;
    _tapCombo.side = side; _tapCombo.t = t;
    const lbl = el.querySelector(".plx-tap__lbl");
    if (lbl) lbl.textContent = `${side < 0 ? "−" : "+"}${_tapCombo.acc} s`;
    el.classList.remove("is-on");
    void el.offsetWidth;
    el.classList.add("is-on");
    clearTimeout(el._t);
    el._t = setTimeout(() => el.classList.remove("is-on"), 700);
  }
  overlay.addEventListener("pointerup", e => {
    if (e.pointerType === "mouse" || !_isOpen || overlay.classList.contains("minimized")) return;
    if (!_isSurface(e.target)) return;
    if (_page || _epsOpen) return;
    if (_endscreenOn || !errorEl.hidden || !dialogEl.hidden) return;
    const r = overlay.getBoundingClientRect();
    const x = (e.clientX - r.left) / Math.max(1, r.width);
    const side = x < 1 / 3 ? -1 : (x > 2 / 3 ? 1 : 0);
    const t = nowMs();
    const canSeek = _liveUrl ? _dvrOn : !!(_filePath || _directUrl);
    const combo = _tapCombo.side === side && t - _tapCombo.t < 700;
    if (side && canSeek && (combo || (_lastTap.side === side && t - _lastTap.t < 300))) {
      clearTimeout(_tapTimer); _tapTimer = null;
      _lastTap = { t: 0, side: 0 };
      _seekBy(side * 10, false);       // l'onde affiche déjà le cumul (pas d'OSD en double)
      _ripple(side);
      return;
    }
    _lastTap = { t, side };
    clearTimeout(_tapTimer);
    // Tap simple = afficher / masquer les contrôles (JAMAIS pause), après le délai de
    // détection du double tap sur les côtés.
    _tapTimer = setTimeout(() => {
      _tapTimer = null;
      if (overlay.classList.contains("is-still")) { _hideStill(); showControls(); return; }
      _toggleControls();
    }, side && canSeek ? 280 : 0);
  });
  function _isMouseSurface(t) {
    return t === video || t === overlay || t === freezeCv || t === stillEl || (stillEl && stillEl.contains(t)) || t === centerEl;
  }
  overlay.addEventListener("click", e => {
    if (!_isOpen) return;
    if (overlay.classList.contains("minimized")) { if (!e.target.closest("button,input,.plx-mini__progress")) showControls(); return; }
    if (nowMs() - _lastTouchAt < 800) return;
    if (!_isMouseSurface(e.target)) return;
    if (_page || _epsOpen) return;              // le clic dehors les ferme
    if (_endscreenOn || !errorEl.hidden || !dialogEl.hidden) return;
    _togglePlay(true);
    showControls();
  });
  overlay.addEventListener("dblclick", e => {
    if (!_isOpen || nowMs() - _lastTouchAt < 800) return;
    if (!_isMouseSurface(e.target)) return;
    if (overlay.classList.contains("minimized")) { expand(); return; }
    _toggleFullscreen();
  });

  function _togglePlay(showOsd) {
    if (engine.fatalInfo || !errorEl.hidden) return;
    if (window.CvVideoRooms?.blockPlayback({ allowResume: true })) return;
    if (_isPaused()) engine.play(); else engine.pause();
    if (showOsd) _osd(_isPaused() ? "pause" : "play", _isPaused() ? tr("Pause") : tr("Lecture"));
  }
  if (cPlay) cPlay.addEventListener("click", e => { e.stopPropagation(); _togglePlay(false); showControls(); });
  if (cBack) cBack.addEventListener("click", e => { e.stopPropagation(); _seekBy(-10, true); showControls(); });
  if (cFwd)  cFwd.addEventListener("click", e => { e.stopPropagation(); _seekBy(10, true); showControls(); });
  if (playBtn) playBtn.addEventListener("click", () => _togglePlay(false));
  if (back10) back10.addEventListener("click", () => _seekBy(-10, true));
  if (fwd10) fwd10.addEventListener("click", () => _seekBy(10, true));

  /* ═════════════════════════════════════════════════════════════════════
     TEMPS, BARRE DE PROGRESSION, APERÇU
     ═════════════════════════════════════════════════════════════════════ */
  let _showRemaining = true;
  try { _showRemaining = localStorage.getItem("cv_player_time") !== "elapsed"; } catch (_) {}
  if (remBtn) remBtn.addEventListener("click", e => {
    e.stopPropagation();
    _showRemaining = !_showRemaining;
    try { localStorage.setItem("cv_player_time", _showRemaining ? "remaining" : "elapsed"); } catch (_) {}
    _paint();
  });
  let _dragging = false, _dragPct = 0, _lastEndsAtMin = -1, _lastCurS = -1, _lastRemKey = "";
  function _paint() {
    if (_epsOpen) episodePanel?.tick();
    if (overlay.classList.contains("is-still")) _updateStillProgress();
    const d = _dur();
    const t = _dragging && d > 0 ? _dragPct * d : _ct();
    const pct = d > 0 ? Math.max(0, Math.min(1, t / d)) : 0;
    barPlayed.style.transform = `scaleX(${pct.toFixed(5)})`;
    barThumb.style.left = (pct * 100).toFixed(4) + "%";
    if (miniFill) miniFill.style.transform = `scaleX(${(_miniScrubbing && miniSeek ? Number(miniSeek.value)/1000 : pct).toFixed(4)})`;
    if (miniSeek && overlay.classList.contains('minimized') && !_miniScrubbing) {
      miniSeek.disabled = !(d > 0) || !!_liveUrl;
      miniSeek.value = Math.round(pct * 1000);
      miniSeek.setAttribute('aria-valuetext',tr('{a} sur {b}', { a: fmt(t), b: fmt(d) }));
      if (miniTime) miniTime.textContent = fmt(t);
      if (miniDuration) miniDuration.textContent = fmt(d);
    }
    const s = Math.floor(t);
    if (s !== _lastCurS) {
      _lastCurS = s;
      curEl.textContent = fmt(t);
      if (chapRowEl) {
        const i = _chapters.length ? _chapterAt(t) : -1;
        const n = i >= 0 ? _chapName(i) : "";
        if (chapRowEl.textContent !== n) chapRowEl.textContent = n;
      }
    }
    if (d > 0) {
      const remKey = _showRemaining ? "r" + Math.floor(Math.max(0, d - t)) : "d" + Math.floor(d);
      if (remKey !== _lastRemKey) {
        _lastRemKey = remKey;
        remBtn.textContent = _showRemaining ? "−" + fmt(Math.max(0, d - t)) : fmt(d);
        remBtn.setAttribute("aria-label", _showRemaining ? tr("Temps restant {t}, afficher la durée", { t: spoken(d - t) }) : tr("Durée {t}, afficher le temps restant", { t: spoken(d) }));
      }
      const rate = video.playbackRate || 1;
      const end = new Date(Date.now() + Math.max(0, d - t) * 1000 / rate);
      const key = end.getHours() * 60 + end.getMinutes();
      if (endsAtEl && key !== _lastEndsAtMin) {
        _lastEndsAtMin = key;
        const hm = cvI18n.isEn ? end.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" }) : `${String(end.getHours()).padStart(2, "0")}:${String(end.getMinutes()).padStart(2, "0")}`;
        endsAtEl.textContent = tr("Fin à {t}", { t: hm });
      }
      seekbar.setAttribute("aria-valuemax", String(Math.round(d)));
      seekbar.setAttribute("aria-valuenow", String(Math.round(t)));
      seekbar.setAttribute("aria-valuetext", tr("{a} sur {b}", { a: spoken(t), b: spoken(d) }));
      const be = engine.bufferedEnd();
      barBuf.style.transform = `scaleX(${Math.max(0, Math.min(1, be / d)).toFixed(4)})`;
    } else {
      remBtn.textContent = "--:--";
      _lastRemKey = "";
      if (endsAtEl) endsAtEl.textContent = "";
      barBuf.style.transform = "scaleX(0)";
    }
  }
  // Un seul requestAnimationFrame à la fois : barre fluide pendant la lecture, contrôles
  // visibles seulement ; sinon « timeupdate » suffit.
  let _raf = 0;
  function _kickRaf() {
    if (_raf || !_isOpen || _isPaused()) return;
    const loop = () => {
      _raf = 0;
      if (!_isOpen || _isPaused() || document.hidden || (!overlay.classList.contains("controls-visible") && !overlay.classList.contains("minimized"))) return;
      _paint();
      _raf = requestAnimationFrame(loop);
    };
    _raf = requestAnimationFrame(loop);
  }
  function _stopRaf() { if (_raf) { cancelAnimationFrame(_raf); _raf = 0; } }

  function _pctFromEvent(e) {
    const r = seekbar.getBoundingClientRect();
    return Math.max(0, Math.min(1, (e.clientX - r.left) / Math.max(1, r.width)));
  }
  let _tipReqT = null;
  function _showTip(pct) {
    if (!tipEl || _liveUrl) return;
    const d = _dur();
    if (!(d > 0)) return;
    const sec = pct * d;
    tipTime.textContent = fmt(sec);
    const i = _chapters.length ? _chapterAt(sec) : -1;
    tipChap.textContent = i >= 0 ? _chapName(i) : "";
    tipChap.hidden = i < 0;
    if (_filePath) {
      const bucket = Math.round(sec / 5) * 5;          // arrondi 5 s → cache + perf
      if (tipImg.dataset.t !== String(bucket)) {
        tipImg.dataset.t = String(bucket);
        clearTimeout(_tipReqT);
        _tipReqT = setTimeout(() => {
          const u = frameUrl(_filePath, bucket, 240);
          const im = new Image();
          im.onload = () => { if (tipImg.dataset.t === String(bucket)) { tipImg.src = u; tipEl.classList.add("has-img"); } };
          im.src = u;
        }, 110);
      }
      tipEl.classList.remove("no-img");
    } else tipEl.classList.add("no-img");
    tipEl.hidden = false;
    const rect = seekbar.getBoundingClientRect();
    const w = tipEl.offsetWidth || 200;
    const vw = document.documentElement.clientWidth || window.innerWidth;
    const xView = Math.max(w / 2 + 8, Math.min(vw - w / 2 - 8, rect.left + pct * rect.width));
    tipEl.style.left = (xView - rect.left) + "px";
    if (barHover) barHover.style.transform = `scaleX(${pct.toFixed(4)})`;
  }
  function _hideTip() {
    if (tipEl) tipEl.hidden = true;
    if (barHover) barHover.style.transform = "scaleX(0)";
  }
  seekbar.style.touchAction = "none";
  let _touchSeekAt = 0;
  seekbar.addEventListener("pointerdown", e => {
    if (e.button !== 0 || _dragging || _liveUrl) return;
    if (!(_dur() > 0)) return;
    _dragging = true;
    seekbar.classList.add("is-drag");
    _dragPct = _pctFromEvent(e);
    _paint(); _showTip(_dragPct);
    const move = ev => { _dragPct = _pctFromEvent(ev); _paint(); _showTip(_dragPct); };
    const end = ev => {
      _dragging = false;
      seekbar.classList.remove("is-drag");
      _hideTip();
      if (ev.pointerType !== "mouse") _touchSeekAt = nowMs();
      document.removeEventListener("pointermove", move);
      document.removeEventListener("pointerup", end);
      document.removeEventListener("pointercancel", end);
      const d = _dur();
      if (ev.type === "pointerup" && d > 0) _seekTo(_dragPct * d);
      else _paint();
      showControls();
    };
    document.addEventListener("pointermove", move);
    document.addEventListener("pointerup", end);
    document.addEventListener("pointercancel", end);
  });
  seekbar.addEventListener("mousemove", e => {
    if (_dragging || nowMs() - _touchSeekAt < 1000) return;
    _showTip(_pctFromEvent(e));
  });
  seekbar.addEventListener("mouseleave", () => { if (!_dragging) _hideTip(); });

  /* Saut absolu (barre, chapitre, Passer, 0-9…) : la cible s'affiche tout de suite,
     le moteur regroupe les sauts hors tampon. */
  function _seekTo(t, fromRoom = false) {
    if (!fromRoom && window.CvVideoRooms?.blockPlayback()) return;
    if (_liveUrl || (!_filePath && !_directUrl)) return;
    const d = _dur();
    t = Math.max(0, d > 0 ? Math.min(t, d) : t);
    if (_loopB !== null && (t < _loopA || t > _loopB)) _loopA = _loopB = null;
    _resumeGuard = 0;
    if (_ended && d > 0 && t < d - 1) _ended = false;
    if (_autoAdvShown && d > 0 && t < _advTriggerAt(d)) _resetAutoAdvCard();
    else if (_endCardOn && d > 0 && t < d - 1) _resetAutoAdvCard();
    if (_endscreenOn && d > 0 && t < d - 1) _hideEndScreen();
    engine.seek(t);
    _lastCurS = -1; _lastRemKey = "";
    _paint();
    _subLastText = "#";
    _updateSubOverlay();
    if (!fromRoom) window.CvVideoRooms?.changed(roomPlayback({ position: t }));
  }
  /* ── Direct « décodeur » : pause qui garde la place, ◀◀/▶▶ 30 s, retour au direct.
     Le serveur capte la chaîne (jusqu'à 2 h) ; on lit la fenêtre seekable de hls.js. */
  const dvrEl = $("plx-dvr"), dvrRange = $("plx-dvr-range"), dvrBehind = $("plx-dvr-behind"), dvrLive = $("plx-dvr-live");
  let _dvrTimer = 0, _dvrHold = 0, _dvrDrag = false, _dvrOn = false, _dvrLastTxt = "";
  function _liveCid() {
    const m = /\/api\/livetv\/stream\/([^/?#]+)/.exec(_liveUrl || "");
    try { return m ? decodeURIComponent(m[1]) : ""; } catch (_) { return ""; }
  }
  function _dvrStart() {
    _dvrStop();
    if (!_liveUrl) return;
    _dvrTimer = setInterval(_dvrPaint, 500);
    const cid = _liveCid();
    // Lecteur ouvert (même en pause) : le serveur garde la capture du direct.
    if (cid) _dvrHold = setInterval(() => {
      if (_isOpen && _liveUrl && engine.hasLiveBuffer()) API.get(`/api/livetv/ts/${encodeURIComponent(cid)}/hold`).catch(() => {});
    }, 30000);
  }
  function _dvrStop() {
    clearInterval(_dvrTimer); clearInterval(_dvrHold); _dvrTimer = _dvrHold = 0;
    _dvrDrag = false; _dvrSet(false); _dvrLastTxt = "";
    if (liveBadge && overlay.classList.contains("is-behind")) {
      const dot = liveBadge.querySelector(".plx-badge__dot");
      liveBadge.textContent = tr("En direct"); if (dot) liveBadge.prepend(dot);
    }
    overlay.classList.remove("is-behind");
  }
  function _skipLabels(n) {
    [back10, fwd10].forEach((b, i) => {
      if (!b) return;
      const num = b.querySelector(".plx-skipnum"); if (num) num.textContent = String(n);
      b.setAttribute("aria-label", i ? tr("Avancer de {n} secondes", { n }) : tr("Reculer de {n} secondes", { n }));
      b.title = `${i ? "+" : "−"}${n} s`;
    });
  }
  function _dvrSet(on) {
    if (_dvrOn === on) return;
    _dvrOn = on;
    overlay.classList.toggle("is-dvr", on);
    if (dvrEl) dvrEl.hidden = !on;
    _skipLabels(on ? 30 : 10);
  }
  function _dvrPaint() {
    if (!_isOpen || !_liveUrl || !dvrEl) return;
    const w = engine.hasLiveBuffer() ? engine.liveWindow() : null;
    const on = !!w && w.span >= 20;
    _dvrSet(on);
    if (!on) return;
    const pos = _dvrDrag ? w.start + Number(dvrRange.value) / 1000 * w.span : w.cur;
    const behind = Math.max(0, w.live - pos) < 8 ? 0 : Math.max(0, w.live - pos);
    if (!_dvrDrag) dvrRange.value = String(Math.round(Math.max(0, Math.min(1, (w.cur - w.start) / Math.max(1, w.span))) * 1000));
    dvrRange.style.setProperty("--p", (Number(dvrRange.value) / 10).toFixed(2) + "%");
    const txt = behind ? "−" + fmt(behind) : (cvI18n.isEn ? "Live" : "Direct");
    if (txt !== _dvrLastTxt) {
      _dvrLastTxt = txt;
      dvrBehind.textContent = txt;
      dvrRange.setAttribute("aria-valuetext", behind ? tr("{t} de retard sur le direct", { t: spoken(behind) }) : tr("En direct"));
      dvrRange.title = tr("Retour possible jusqu’à {t} en arrière", { t: fmt(w.span) });
    }
    if (overlay.classList.contains("is-behind") !== !!behind && liveBadge) {
      const dot = liveBadge.querySelector(".plx-badge__dot");
      liveBadge.textContent = behind ? tr("En différé") : tr("En direct");
      if (dot) liveBadge.prepend(dot);
    }
    overlay.classList.toggle("is-behind", !!behind);
    if (dvrLive) {
      dvrLive.setAttribute("aria-label", behind ? tr("Revenir au direct") : tr("Vous êtes en direct"));
      dvrLive.setAttribute("aria-pressed", behind ? "false" : "true");
    }
  }
  function _liveSeekBy(delta) {
    const w = engine.hasLiveBuffer() ? engine.liveWindow() : null;
    if (!w || w.span < 20) { _osd("jump", tr("Aucun retour disponible pour ce flux")); return; }
    engine.seekLiveTo(w.cur + delta);
    _osd("jump", delta < 0 ? `−${Math.abs(delta)} s` : `+${delta} s`);
    setTimeout(_dvrPaint, 60);
  }
  function _liveGoLive() {
    if (!engine.seekLive(0)) return;
    if (_isPaused()) engine.play();
    _osd("jump", cvI18n.isEn ? "Live" : "Direct");
    setTimeout(_dvrPaint, 60);
  }
  if (dvrRange) {
    dvrRange.addEventListener("input", e => { e.stopPropagation(); _dvrDrag = true; _dvrPaint(); showControls(); });
    dvrRange.addEventListener("change", e => {
      e.stopPropagation();
      const w = engine.liveWindow();
      _dvrDrag = false;
      if (w) engine.seekLiveTo(w.start + Number(dvrRange.value) / 1000 * w.span);
      setTimeout(_dvrPaint, 60);
    });
    dvrRange.addEventListener("click", e => e.stopPropagation());
  }
  if (dvrLive) dvrLive.addEventListener("click", e => { e.stopPropagation(); _liveGoLive(); showControls(); });

  // Saut relatif avec OSD cumulé (« +30 s » après trois appuis rapprochés).
  let _osdSeek = { dir: 0, acc: 0, t: 0 }, _kbTipT = null;
  function _seekBy(delta, osd) {
    if (window.CvVideoRooms?.blockPlayback()) return;
    if (_liveUrl) { if (_dvrOn) _liveSeekBy(delta > 0 ? 30 : -30); return; }
    if (!_filePath && !_directUrl) return;
    const t = nowMs();
    const dir = delta > 0 ? 1 : -1;
    if (_osdSeek.dir === dir && t - _osdSeek.t < 1200) _osdSeek.acc += delta; else _osdSeek.acc = delta;
    _osdSeek.dir = dir; _osdSeek.t = t;
    _seekTo(_ct() + delta);
    if (_lastInputKeyboard && _filePath) {
      const d = _dur();
      if (d > 0) {
        _showTip(Math.max(0, Math.min(1, _ct() / d)));
        clearTimeout(_kbTipT);
        _kbTipT = setTimeout(() => { if (!_dragging) _hideTip(); }, 1200);
      }
    }
    if (osd !== false) {
      const a = Math.abs(_osdSeek.acc);
      _osd(dir > 0 ? "fwd" : "back", `${dir > 0 ? "+" : "−"}${a >= 60 ? Math.floor(a / 60) + " min" + (a % 60 ? " " + (a % 60) + " s" : "") : a + " s"}`);
    }
  }

  /* ── Chapitres et segments sur la barre ─────────────────────────────── */
  function _renderBarMarks() {
    const d = _dur();
    if (barChaps) {
      barChaps.innerHTML = d > 0 ? _chapters.filter(c => c.start > 1 && c.start < d - 1)
        .map(c => `<span class="plx-bar__chap" style="left:${(c.start / d * 100).toFixed(3)}%"></span>`).join("") : "";
    }
    if (barSegs) {
      let html = "";
      const sg = _segmentModel();
      if (d > 0 && sg && _filePath) {
        ["recap", "intro"].forEach(k => {
          const s = sg[k];
          if (s && s.end > s.start && s.start < d) {
            const l = Math.max(0, s.start / d * 100), w = Math.max(0, Math.min(d, s.end) - s.start) / d * 100;
            html += `<span class="plx-bar__seg is-${k}" style="left:${l.toFixed(3)}%;width:${w.toFixed(3)}%"></span>`;
          }
        });
        const c = sg.credits;
        if (c && c.start > 0 && c.start < d) {
          const end = c.end > c.start ? Math.min(d, c.end) : d;
          html += `<span class="plx-bar__seg is-credits" style="left:${(c.start / d * 100).toFixed(3)}%;width:${((end - c.start) / d * 100).toFixed(3)}%"></span>`;
        }
        sg.posts.forEach(p=>{html+=`<span class="plx-bar__seg is-post" title="${esc(tr("Scène post-générique"))}" style="left:${(p.start/d*100).toFixed(3)}%;width:${((p.end-p.start)/d*100).toFixed(3)}%"></span>`;});
      }
      if (barSegs.innerHTML !== html) barSegs.innerHTML = html;
    }
  }
  function _chapName(i) {
    const c = _chapters[i];
    if (!c) return "";
    const raw = (c.title || "").trim();
    return (!raw || /^\d{1,2}:\d{2}/.test(raw) || /^chapt/i.test(raw)) ? tr("Chapitre {n}", { n: i + 1 }) : raw;
  }
  function _chapterAt(sec) {
    for (let i = _chapters.length - 1; i >= 0; i--) if (sec >= _chapters[i].start - 0.5) return i;
    return -1;
  }
  function _chapLen(secs) {
    const t = Math.round(secs), h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), s = t % 60;
    if (h > 0) return tr("{h} h {m}", { h, m: String(m).padStart(2, "0") });
    if (m > 0) return s > 0 ? `${m} min ${s} s` : `${m} min`;
    return `${s} s`;
  }

  /* ═════════════════════════════════════════════════════════════════════
     DONNÉES DU TITRE (durée, segments, chapitres, pistes, qualité)
     ═════════════════════════════════════════════════════════════════════ */
  async function _fetchDuration(fp) {
    try {
      const res = await API.duration(fp);
      if (fp !== _filePath) return;
      if (res && res.duration > 0) {
        _realDur = res.duration;
        engine.setDuration(_realDur);
        _paint();
        _renderBarMarks();
        saveProgress();
      }
    } catch (_) {}
  }
  async function _fetchChapters(fp) {
    let list = [];
    try { const data = await API.chapters(fp); list = (data && Array.isArray(data.chapters)) ? data.chapters : []; } catch (_) {}
    if (fp !== _filePath) return;
    _chapters = list.filter(c => Number.isFinite(+c.start) && +c.start >= 0).sort((a,b)=>a.start-b.start);
    _renderBarMarks();
    _refreshSkipBtn();_renderPanelIf("segments");
    _renderPanelIf("home");
  }
  async function _fetchSkipSegments(fp) {
    try {
      const isSeries = !!(_episodeCtx && !_episodeCtx.isChannel);
      const data = await API.skipSegments(fp, isSeries);
      if (fp !== _filePath) return;
      _skipSegments = data || null;
      _renderBarMarks();
      _refreshSkipBtn();_renderPanelIf("segments");_renderPanelIf("home");
      // Récap, intro et générique s'analysent EN FOND côté serveur : on les redemande.
      const needRecap = isSeries && !(data && data.recap);
      const needIntro = isSeries && !(data && data.intro);
      const needCredits = isSeries && !(data && data.credits);
      if (needRecap || needIntro || needCredits) _repollSegments(fp, isSeries);
    } catch (_) { if (fp === _filePath) _skipSegments = null; }
  }
  async function _repollSegments(fp, isSeries) {
    const sess = _session;
    for (const wait of [12, 18, 25, 40, 55, 60, 60]) {
      await new Promise(r => setTimeout(r, wait * 1000));
      if (sess !== _session || fp !== _filePath || !_isOpen) return;
      const have = _skipSegments || {};
      if ((!isSeries || (have.recap && have.intro)) && (!_episodeCtx || have.credits)) return;
      await _refetchSegments(fp, isSeries);
    }
  }
  async function _refetchSegments(fp, isSeries) {
    try {
      const d = await API.skipSegments(fp, isSeries);
      if (fp !== _filePath || !d) return;
      _skipSegments = d;
      _renderBarMarks();_refreshSkipBtn();_renderPanelIf("segments");_renderPanelIf("home");
    } catch (_) {}
  }
  async function _fetchQualityTracks(fp) {
    let list = [];
    try { list = await API.qualityTracks(fp); } catch (_) { list = []; }
    if (fp !== _filePath) return;
    _qualityList = Array.isArray(list) ? list : [];
    _setBadges();
    _renderPanelIf("quality");
    _renderPanelIf("home");
  }
  async function _fetchAudioTracks(fp) {
    const session = _session;
    let list = [];
    try { list = await API.audioTracks(fp); } catch (_) { list = []; }
    if (session !== _session || fp !== _filePath) return;
    _audioList = Array.isArray(list) ? list : [];
    if (_handoff && _handoff.audio != null) {
      _handoff.audioReady = _audioList.some(track => track.index === _handoff.audio);
      _handoff.audioMissing = !_handoff.audioReady;
    }
    if (_startupAudioPending) {
      _startupAudioPending = false;
      const restored = _serAudioTrack();
      if (restored) { _activeAudio = restored.index; engine.setAudio(restored.index); }
    }
    _renderPanelIf("av");
    _renderPanelIf("home");
    _audioReady = true;
    _autoSubsWhenReady();
  }
  async function _fetchSubtitles(fp) {
    const session = _session;
    let list = [];
    try { list = await API.subtitles(fp); } catch (_) { list = []; }
    if (session !== _session || fp !== _filePath) return;
    _subList = Array.isArray(list) ? list : [];
    if (_localSub) _subList.push(_localSub);
    _renderPanelIf("av");
    _renderPanelIf("home");
    _subsReady = true;
    _autoSubsWhenReady();
    clearTimeout(_autoSubsWait);
    _autoSubsWait = setTimeout(() => { if (fp === _filePath) { _audioReady = true; _autoSubsWhenReady(); } }, 4000);
  }

  /* ═════════════════════════════════════════════════════════════════════
     PASSER L'INTRO / LE RÉCAP / LE GÉNÉRIQUE
     Visible pendant tout le segment, même contrôles masqués ; barre qui se vide sur
     la durée restante ; ignoré 8 s → rangé (revient avec les contrôles).
     ═════════════════════════════════════════════════════════════════════ */
  const SKIP_LABELS = { recap: "Passer le récap", intro: "Passer l'intro", credits: "Passer le générique" };
  function _updateSkipBtn(ct) {
    if (!skipBtn) {
      if (_skipActive && skipBtn) skipBtn.classList.add("hidden");
      _skipActive = null;
      return;
    }
    let type = null;
    const sg = _segmentModel();
    if (sg.recap && ct >= sg.recap.start && ct < sg.recap.end) type = "recap";
    if (sg.intro && ct >= sg.intro.start && ct < sg.intro.end) type = "intro";
    // Pendant la carte « Épisode suivant », c'est ELLE qui remplace « Passer le générique ».
    if (sg.credits && !_autoAdvShown && ct >= sg.credits.start && ct < sg.credits.end) type = "credits";
    if (sg.posts.some(p=>ct>=p.start&&ct<p.end)) type=null;
    if (type === _skipActive) return;
    _skipActive = type;
    clearTimeout(_skipTuckT);
    // Carte refusée pendant le générique → le bouton blanc propose « Épisode suivant »
    // (sauf scène après le générique à ne pas rater).
    _skipIsNext = type === "credits" && !_usesVideoQueue() && _autoAdvCancelled && !!_getNextEp() && !_hasPostCredits();
    if (type) {
      const nextScene=type==='credits'&&sg.posts.find(p=>p.start>ct+1&&p.start<sg.credits.end);
      const lbl = tr(_skipIsNext ? (_episodeCtx && _episodeCtx.isChannel ? "Programme suivant" : "Épisode suivant") : nextScene ? "Scène post-générique" : (SKIP_LABELS[type] || "Passer"));
      if (skipLabel) skipLabel.textContent = lbl;
      skipBtn.setAttribute("aria-label", lbl);
      const seg = sg[type];
      const left = Math.max(1, (seg.end - ct) / (video.playbackRate || 1));
      skipBtn.style.setProperty("--skip-dur", left.toFixed(1) + "s");
      skipBtn.classList.remove("hidden", "is-tucked", "is-draining");
      void skipBtn.offsetWidth;
      skipBtn.classList.add("is-draining");
      _skipTuckT = setTimeout(() => { if (_skipActive === type) skipBtn.classList.add("is-tucked"); }, 8000);
      const ae = document.activeElement;
      if ((_lastInputKeyboard || isTv()) && !overlay.classList.contains("minimized") && (!ae || ae === document.body || ae === overlay || !overlay.contains(ae))) focusEl(skipBtn, true);
    } else {
      if (document.activeElement === skipBtn) focusEl(overlay, false);
      skipBtn.classList.add("hidden");
      skipBtn.classList.remove("is-tucked", "is-draining");
    }
  }
  function _refreshSkipBtn() { _skipActive = undefined; _updateSkipBtn(_ct()); }
  if (skipBtn) skipBtn.addEventListener("click", e => {
    e.stopPropagation();
    if (_skipIsNext && _skipActive === "credits") { _skipIsNext = false; _playNextEpisode(true); return; }
    const model=_segmentModel();
    if (!_skipActive || !model[_skipActive]) return;
    const post=_skipActive==='credits'&&model.posts.find(p=>p.start>_ct()+1&&p.start<model.credits.end);
    const end = post?post.start:model[_skipActive].end;
    skipBtn.classList.add("hidden");
    _skipActive = null;
    if(post)_jumpToPost(end);else { _seekTo(end); _osd("jump", tr("Passé")); }
  });
  function _jumpToPost(time) {
    if(!Number.isFinite(time)||time<0||!(_dur()>time))return;
    _resetAutoAdvCard();_autoAdvCancelled=true;_hideEndScreen();
    _seekTo(time);_closePanels();_osd("jump",tr("Scène post-générique"));
  }

  /* ═════════════════════════════════════════════════════════════════════
     ÉPISODES : suivant, précédent, carte « Épisode suivant » (C5), carte de fin
     ═════════════════════════════════════════════════════════════════════ */
  function _nextIdx() {
    if (!_episodeCtx) return -1;
    const { episodes, currentIndex, isChannel } = _episodeCtx;
    if (!Array.isArray(episodes) || currentIndex < 0) return -1;
    const cur = episodes[currentIndex];
    const curSpecial = !!cur && Number(cur.season_number) === 0;
    for (let i = currentIndex + 1; i < episodes.length; i++) {
      const e = episodes[i];
      if (!e || !e.file_path) continue;
      if (!isChannel && !curSpecial && Number(e.season_number) === 0) continue;
      return i;
    }
    return -1;
  }
  function _getNextEp() { const i = _nextIdx(); return i >= 0 ? _episodeCtx.episodes[i] : null; }
  function _getPrevEp() {
    if (!_episodeCtx) return null;
    const { episodes, currentIndex } = _episodeCtx;
    const special = Number(episodes[currentIndex]?.season_number) === 0;
    for (let i = currentIndex - 1; i >= 0; i--) {
      const ep = episodes[i];
      if (ep?.file_path && (_episodeCtx.isChannel || special || Number(ep.season_number) !== 0)) return ep;
    }
    return null;
  }
  function _advTriggerAt(d) {
    const cs = _creditsStartSec();
    if (cs > 0 && cs < d) return cs;
    return Math.max(0, d - ADV_FALLBACK_S);
  }
  function _inEndZone() {
    const d = _dur();
    if (!_filePath || !(d > 0)) return false;
    const ct = _ct();
    return ct >= _advTriggerAt(d) - 1 || _isFinishedPos(ct, d, _creditsStartSec());
  }
  function _playEpisodeByIdx(i, fromCard) {
    if (window.CvVideoRooms?.blockPlayback()) return;
    if (!_episodeCtx) return;
    const ctxNow = _episodeCtx;
    const { episodes, seriesName } = ctxNow;
    const ep = episodes[i];
    if (!ep || !ep.file_path) return;
    _setEpsOpen(false);
    _closePanels();
    // L'épisode quitté depuis la carte ou pendant son générique est TERMINÉ (C5).
    _leaveCurrent(!!fromCard || _inEndZone());
    _cancelAutoAdv();
    const my = ++_switchSeq;
    // Libérer le flux et ses requêtes pendant la lecture de la position suivante.
    // Une sonde encore en vol sur l'ancien épisode doit aussi perdre sa session.
    ++_session;
    engine.stop();
    _showPrestart(0);
    const isChan = !!ctxNow.isChannel;
    let ttl;
    if (isChan) ttl = `${seriesName ? seriesName + " — " : ""}${ep.title || ""}`;
    else {
      const sn = String(ep.season_number || 1).padStart(2, "0");
      const en = String(ep.episode_number || 1).padStart(2, "0");
      ttl = `${seriesName} — S${sn}E${en} — ${ep.title || ""}`;
    }
    const ctx = Object.assign({}, ctxNow, { currentIndex: i });
    const go = start => {
      if (my !== _switchSeq || !_isOpen) return;
      const mini = overlay.classList.contains("minimized");
      open(ep.file_path, ttl, start, ctx);
      if (mini) minimize();
    };
    if (isChan) { go(0); return; }      // une chaîne repart au début de chaque programme
    let autoRes = true;
    try { autoRes = !(window.AppSettings && window.AppSettings.autoResume === false); } catch (_) {}
    if (!autoRes) { go(0); return; }
    _withTimeout(API.seriesProgress(ep.file_path), 900).then(p => go(_resumeFrom(p))).catch(() => go(0));
  }
  function _canAdvanceVideoQueue() { return !_liveUrl && !_episodeCtx?.isChannel && !window.CvVideoRooms?.following(); }
  function _hasWaitingVideoQueue() { return _canAdvanceVideoQueue() && !!window.CvVideoQueue?.count(); }
  function _usesVideoQueue() { return _canAdvanceVideoQueue() && !!(window.CvVideoQueue?.count() || window.CvVideoQueue?.active()); }
  function _advanceVideoQueue() {
    if (!_hasWaitingVideoQueue()) return false;
    const mini = overlay.classList.contains("minimized");
    const advanced = window.CvVideoQueue.play();
    if (advanced && mini) minimize();
    return advanced;
  }
  function _videoNext() { if (!_advanceVideoQueue() && !_clipStep(1)) _playNextEpisode(false); }
  function _playNextEpisode(fromCard) { const i = _nextIdx(); if (i >= 0) _playEpisodeByIdx(i, !!fromCard); }
  function _playPrevEpisode() { const p = _getPrevEp(); if (p) _playEpisodeByIdx(_episodeCtx.episodes.indexOf(p), false); }
  /* Enchaînement AUTOMATIQUE (décompte écoulé, fin du fichier) : après 3 épisodes sans
     aucun geste, « Toujours là ? » met en pause au lieu d'enchaîner (on s'est endormi). */
  function _advanceAuto() {
    _autoChain++;
    if (_autoChain >= STILL_THERE_AFTER) { _askStillThere(); return; }
    _playNextEpisode(true);
  }
  function _updateNavLabels() {
    const chan = !!(_episodeCtx && _episodeCtx.isChannel);
    const clip = !!_clipQueue;
    if (nextEpBtn) {
      const l = tr(_hasWaitingVideoQueue() ? "Vidéo suivante dans la file" : clip ? "Clip suivant" : chan ? "Programme suivant" : "Épisode suivant");
      nextEpBtn.setAttribute("aria-label", l);
      nextEpBtn.title = l + " (N)";
      const sp = nextEpBtn.querySelector(".plx-btn__label");
      if (sp) sp.textContent = tr(clip ? "Suivant" : chan ? "Programme suivant" : "Épisode suivant");
    }
    if (prevEpBtn) {
      const l = tr(clip ? "Clip précédent" : chan ? "Programme précédent" : "Épisode précédent");
      prevEpBtn.setAttribute("aria-label", l);
      prevEpBtn.title = l + " (P)";
    }
    _syncMiniNav();
  }
  if (nextEpBtn) nextEpBtn.addEventListener("click", e => { e.stopPropagation(); _videoNext(); });
  if (prevEpBtn) prevEpBtn.addEventListener("click", e => { e.stopPropagation(); if (!_clipStep(-1)) _playPrevEpisode(); });

  /* Carte « Épisode suivant » : 10 s de LECTURE effective, figée en pause, pendant un
     saut, un chargement, un panneau, au survol ou focus hors du bouton principal. */
  let _autoAdvTimer = null, _autoAdvShown = false, _endCardOn = false, _autoAdvCancelled = false;
  let _autoAdvLeftMs = ADV_TOTAL_MS, _autoAdvCounting = false, _autoAdvLastTick = 0;
  function _setAdvFill(ratio, animate) {
    if (!unFill) return;
    unFill.style.transition = animate ? "" : "none";
    unFill.style.transform = `scaleX(${Math.max(0, Math.min(1, ratio)).toFixed(4)})`;
  }
  function _renderAutoAdv() {
    if (!_autoAdvCounting) return;
    const left = Math.max(0, _autoAdvLeftMs);
    _setAdvFill(1 - left / ADV_TOTAL_MS, true);
    if (unPlay) unPlay.setAttribute("aria-label", tr("{label}, lecture dans {n} secondes", { label: unPlayLbl ? unPlayLbl.textContent : tr("Épisode suivant"), n: Math.ceil(left / 1000) }));
  }
  function _stopAutoAdvTimer() { clearInterval(_autoAdvTimer); _autoAdvTimer = null; _autoAdvCounting = false; }
  function _autoAdvTick() {
    if (!_autoAdvShown || !_autoAdvCounting) return;
    // Marks can arrive after the countdown has started. Protect late results too.
    if(_hasPostCredits()){
      _stopAutoAdvTimer();unEl?.classList.add('is-hold');
      if(unNote)unNote.hidden=false;
      if(unNoteText)unNoteText.textContent=tr(_segmentModel().posts.length?'Scène après le générique':'Du contenu peut suivre le générique');
      unPlay?.removeAttribute('aria-label');_setAdvFill(1,false);return;
    }
    const t = nowMs();
    const dt = Math.min(1500, Math.max(0, t - _autoAdvLastTick));
    _autoAdvLastTick = t;
    const ae = document.activeElement;
    const hovered = !_touchUI && unEl && unEl.matches(":hover");
    const focusedAside = unEl && ae && unEl.contains(ae) && ae !== unPlay;
    const frozen = _isPaused() || _busy.on || engine.pendingTarget() !== null || _dragging || hovered || focusedAside || overlay.classList.contains("has-panel");
    if (unEl) unEl.classList.toggle("is-frozen", frozen);
    if (!frozen) _autoAdvLeftMs -= dt;
    _renderAutoAdv();
    if (_autoAdvLeftMs <= 0) { _stopAutoAdvTimer(); _advanceAuto(); }
  }
  function _fillNextCard(next) {
    const isChan = !!(_episodeCtx && _episodeCtx.isChannel);
    if (unCode) unCode.textContent = isChan ? tr("Ensuite sur {name}", { name: (_episodeCtx && _episodeCtx.seriesName) || tr("la chaîne") }) : tr("S{s} · É{e}", { s: next.season_number || 1, e: next.episode_number || 1 });
    if (unTitle) unTitle.textContent = next.title || "";
    if (unImg) {
      const media = unImg.parentElement;
      if (next.still_path) { unImg.src = API.imageUrl(next.still_path, "w300"); unImg.hidden = false; if (media) media.classList.remove("is-empty"); }
      else { unImg.removeAttribute("src"); unImg.hidden = true; if (media) media.classList.add("is-empty"); }
    }
    return isChan;
  }
  function _showAutoAdv() {
    if (_autoAdvShown || window.CvVideoRooms?.blockPlayback()) return;
    const next = _getNextEp();
    if (!next || !unEl) return;
    _autoAdvShown = true;
    const isChan = _fillNextCard(next);
    unEl.classList.remove("hidden", "is-frozen", "is-end", "is-hold");
    if (unReplay) unReplay.hidden = true;
    if (unCancel) unCancel.textContent = _creditsStartSec() > 0 ? tr("Regarder le générique") : tr("Annuler");
    _refreshSkipBtn();
    _autoAdvLeftMs = ADV_TOTAL_MS;
    _setAdvFill(0, false);
    // GARDE ANTI-COUPURE : scène après le générique, ou minuterie « fin de l'épisode » →
    // la carte reste mais on n'enchaîne pas tout seul.
    const hold = _hasPostCredits() ? "post" : (_sleepMode === "episode" ? "sleep" : null);
    if (unLabel) unLabel.textContent = isChan ? tr("À suivre") : tr("Épisode suivant");
    if (unPlayLbl) unPlayLbl.textContent = isChan ? tr("Programme suivant") : tr("Épisode suivant");
    if (hold) {
      unEl.classList.add("is-hold");
      if (unNote) unNote.hidden = false;
      if (unNoteText) unNoteText.textContent = tr(hold === "post" ? (_segmentModel().posts.length ? "Scène après le générique" : "Du contenu peut suivre le générique") : "Minuterie : arrêt à la fin de l'épisode");
      _setAdvFill(1, false);
      return;
    }
    if (unNote) unNote.hidden = true;
    _autoAdvCounting = true;
    _renderAutoAdv();
    _autoAdvLastTick = nowMs();
    clearInterval(_autoAdvTimer);
    _autoAdvTimer = setInterval(_autoAdvTick, 250);
    if ((_lastInputKeyboard || isTv()) && unPlay && !overlay.classList.contains("minimized")) focusEl(unPlay, true);
  }
  /* CARTE DE FIN (C5) : en fin de fichier, si l'enchaînement n'a pas lieu (carte refusée,
     scène après le générique) : « Épisode terminé » → [Épisode suivant] [Revoir] [Retour]. */
  function _showEndCard() {
    const next = _getNextEp();
    if (!next || !unEl) return;
    _stopAutoAdvTimer();
    _autoAdvShown = true;
    _endCardOn = true;
    const isChan = _fillNextCard(next);
    if (unLabel) unLabel.textContent = isChan ? tr("Programme terminé") : tr("Épisode terminé");
    if (unPlayLbl) unPlayLbl.textContent = isChan ? tr("Programme suivant") : tr("Épisode suivant");
    if (unCancel) unCancel.textContent = tr("Retour");
    if (unReplay) unReplay.hidden = false;
    if (unNote) unNote.hidden = true;
    if (unPlay) unPlay.removeAttribute("aria-label");
    _setAdvFill(1, false);
    unEl.classList.remove("hidden", "is-frozen", "is-hold");
    unEl.classList.add("is-end");
    _refreshSkipBtn();
    if ((_lastInputKeyboard || isTv()) && unPlay && !overlay.classList.contains("minimized")) focusEl(unPlay, true);
  }
  function _resetAutoAdvCard() {
    _stopAutoAdvTimer();
    _autoAdvShown = false;
    _autoAdvLeftMs = ADV_TOTAL_MS;
    if (unEl) {
      if (unEl.contains(document.activeElement)) focusEl(overlay, false);
      unEl.classList.add("hidden");
      unEl.classList.remove("is-frozen", "is-hold");
    }
    if (unNote) unNote.hidden = true;
    _setAdvFill(0, false);
    if (_endCardOn) {
      _endCardOn = false;
      if (unCancel) unCancel.textContent = tr("Regarder le générique");
      if (unReplay) unReplay.hidden = true;
      if (unEl) unEl.classList.remove("is-end");
    }
  }
  function _cancelAutoAdv() { _resetAutoAdvCard(); _autoAdvCancelled = false; }
  function _dismissAutoAdv() { _cancelAutoAdv(); _autoAdvCancelled = true; _refreshSkipBtn(); }
  if (unCancel) unCancel.addEventListener("click", e => {
    e.stopPropagation();
    if (_endCardOn) { _resetAutoAdvCard(); close(); return; }
    _dismissAutoAdv();
  });
  if (unPlay) unPlay.addEventListener("click", e => { e.stopPropagation(); _autoChain = 0; _playNextEpisode(true); });
  if (unReplay) unReplay.addEventListener("click", e => { e.stopPropagation(); _resetAutoAdvCard(); _replayFromStart(); });

  /* ── Pause : contexte immédiat, progression et actions communes ────── */
  let _stillT = null, _pauseDismissed = false, _pauseScrubbing = false;
  function _canShowStill() {
    return !!(stillEl && _isOpen && _isPaused() && !_ended && !_endscreenOn && !_page && !_epsOpen && !_busy.on
      && !overlay.classList.contains("minimized") && errorEl.hidden && dialogEl.hidden && !_liveUrl && !document.hidden);
  }
  function _hideStill(noRearm) {
    clearTimeout(_stillT); _stillT = null;
    if (!noRearm && !_pauseDismissed && _canShowStill() && overlay.classList.contains("is-still")) {
      _updateStillProgress(); return;
    }
    if (overlay.classList.contains("is-still")) {
      _pauseScrubbing=false;
      if (stillEl && stillEl.contains(document.activeElement)) focusEl(playBtn || overlay, _lastInputKeyboard || isTv());
      overlay.classList.remove("is-still");
      if (stillEl) { stillEl.setAttribute("aria-hidden", "true"); stillEl.inert=true; }
    }
    if (!noRearm && !_pauseDismissed && _canShowStill()) _stillT = setTimeout(_showStill, 240);
  }
  function _updateStillProgress() {
    const duration = _dur(), seek=$("plx-pause-seek"), current = _pauseScrubbing && seek && duration>0 ? Number(seek.value)/1000*duration : Math.max(0, _ct());
    const time = $("plx-pause-time"), remaining = $("plx-pause-remaining"), fill = $("plx-pause-fill"), total=$("plx-pause-duration");
    if (time) time.textContent = fmt(current);
    if (total) total.textContent = duration>0 ? fmt(duration) : "";
    if (remaining) remaining.textContent = duration > 0 ? tr("{t} restantes", { t: spoken(Math.max(0,duration-current)) }) : "";
    if (fill) fill.style.transform = "scaleX(" + (duration > 0 ? Math.min(1, current / duration).toFixed(5) : 0) + ")";
    if(seek){
      seek.disabled=!(duration>0);
      if(!_pauseScrubbing)seek.value=Math.round(duration>0?current/duration*1000:0);
      seek.setAttribute('aria-valuetext',tr('{a} sur {b}', { a: fmt(current), b: fmt(duration) }));
      seek.parentElement.style.setProperty('--pl-pause-position',(duration>0?current/duration*100:0)+'%');
    }
  }
  function _showStill() {
    _stillT = null;
    if (_pauseDismissed || !_canShowStill()) return;
    const ep = _curEp(), movie = _movie();
    const series = _episodeCtx && typeof App !== "undefined" && Array.isArray(App.series)
      ? App.series.find(item => item.show_key === _episodeCtx.showKey) : null;
    const clip = _clipQueue && _clipQueue.items[_clipQueue.index];
    const isClip = !!(_directUrl || clip), isEpisode = !!(_episodeCtx && !_episodeCtx.isChannel);
    const kind = $("plx-pause-kind"), art = $("plx-pause-art");
    stillEl.dataset.kind = isClip ? "clip" : isEpisode ? "episode" : "movie";
    if (kind) kind.textContent = tr(isClip ? "Clip vidéo" : isEpisode ? "Série" : _episodeCtx && _episodeCtx.isChannel ? "Canal TV" : "Film");
    const title = $("plx-still-title"), subtitle = $("plx-still-sub"), desc = $("plx-still-desc"), metadata=$("plx-pause-meta");
    if (title) title.textContent = clip ? (clip.title || _titleMain) : _titleMain;
    const meta = clip ? [clip.artist, _clipQueue.items.length > 1 ? "Clip " + (_clipQueue.index + 1) + " / " + _clipQueue.items.length : ""].filter(Boolean).join(" · ") : isEpisode&&ep ? (Number(ep.season_number)===0?tr('Spéciaux · Épisode {e}', { e: ep.episode_number??1 }):tr('Saison {s} · Épisode {e}', { s: ep.season_number??1, e: ep.episode_number??1 })) : _titleSub;
    if(metadata){metadata.textContent=meta;metadata.hidden=!meta;}
    if (subtitle) { const name=isEpisode&&ep?ep.title||'':''; subtitle.textContent=name; subtitle.hidden=!name; }
    const overview = (ep && ep.overview) || (movie && movie.overview) || "";
    if (desc) { desc.textContent = overview; desc.hidden = !overview || isClip; }
    let image = "";
    if (movie && movie.poster_path) image = API.imageUrl(movie.poster_path, "w342");
    else if (_episodeCtx && (_episodeCtx.poster_path || series && series.poster_path))
      image = API.imageUrl(_episodeCtx.poster_path || series.poster_path, "w342");
    else if (clip && clip.id) image = API.mvThumbUrl(clip.id);
    else if (isClip && _clipId) image = API.mvThumbUrl(_clipId);
    if (art) {
      art.hidden = !image;
      if (image && art.getAttribute("src") !== image) art.src = image;
      if (!image) art.removeAttribute("src");
    }
    const episodes = $("plx-pause-episodes");
    if (episodes) episodes.hidden = !isEpisode;
    _updateStillProgress();
    clearTimeout(_hideTimer);
    overlay.classList.add("is-still", "controls-visible");
    overlay.style.cursor = "";
    stillEl.setAttribute("aria-hidden", "false");
    stillEl.inert=false;
    if((_lastInputKeyboard||isTv())&&[playBtn,cPlay,overlay,document.body].includes(document.activeElement))focusEl($("plx-pause-resume"),true);
  }
  document.addEventListener("visibilitychange", () => {
    if (!_isOpen) return;
    if (document.hidden) _hideStill(true);
    else if (_isPaused()) _hideStill();
  });
  if ($("plx-pause-art")) $("plx-pause-art").addEventListener("error", () => { $("plx-pause-art").hidden = true; });
  if ($("plx-pause-resume")) $("plx-pause-resume").addEventListener("click", e => { e.stopPropagation(); engine.play(); showControls(); });
  if ($("plx-pause-restart")) $("plx-pause-restart").addEventListener("click", e => { e.stopPropagation(); _seekTo(0); engine.play(); showControls(); });
  if ($("plx-pause-episodes")) $("plx-pause-episodes").addEventListener("click", e => { e.stopPropagation(); _hideStill(true); _setEpsOpen(true); });
  const pauseSeek=$("plx-pause-seek");
  if(pauseSeek){
    pauseSeek.addEventListener('click',e=>e.stopPropagation());
    pauseSeek.addEventListener('input',()=>{_pauseScrubbing=true;_updateStillProgress();});
    pauseSeek.addEventListener('change',()=>{const target=Number(pauseSeek.value)/1000*_dur();_pauseScrubbing=false;if(_dur()>0)_seekTo(target);_updateStillProgress();});
    pauseSeek.addEventListener('blur',()=>{_pauseScrubbing=false;_updateStillProgress();});
    pauseSeek.addEventListener('pointercancel',()=>{_pauseScrubbing=false;_updateStillProgress();});
    pauseSeek.addEventListener('keydown',e=>{if(/^(Arrow|Home|End)/.test(e.key)||e.key===' ')e.stopPropagation();});
  }

  /* ── Écran de fin (film ou dernier épisode) : Revoir · Retour + suggestions ── */
  let _endscreenOn = false;
  function _suggestionsFor(fp) {
    if (!fp || typeof App === "undefined" || !App || !Array.isArray(App.movies)) return [];
    const cur = App.movies.find(m => m.file_path === fp);
    const gname = g => String((g && (g.name || g)) || "").toLowerCase();
    const curG = new Set(((cur && cur.genres) || []).map(gname).filter(Boolean));
    const seen = new Set();
    return App.movies
      .filter(m => m && m.file_path && m.file_path !== fp && m.poster_path && !m.missing
                   && m.watch_status !== "watched" && !(cur && m.tmdb_id && m.tmdb_id === cur.tmdb_id))
      .map(m => ({ m, s: ((m.genres || []).map(gname).filter(g => curG.has(g)).length * 10) + (Number(m.vote_average) || 0) }))
      .sort((a, b) => b.s - a.s)
      .filter(x => { const k = x.m.tmdb_id || x.m.file_path; if (seen.has(k)) return false; seen.add(k); return true; })
      .slice(0, 3)
      .map(x => x.m);
  }
  function _showEndScreen() {
    if (!endEl) return;
    _endscreenOn = true;
    _closePanels();
    _setEpsOpen(false);
    _hideStill(true);
    const t = $("plx-end-title"), s = $("plx-end-sub");
    if (t) t.textContent = _titleMain;
    if (s) { s.textContent = _titleSub; s.hidden = !_titleSub; }
    const box = $("plx-end-suggest"), row = $("plx-end-row");
    const sugg = _episodeCtx ? [] : _suggestionsFor(_filePathEnded || _filePath);
    if (row) {
      row.innerHTML = "";
      sugg.forEach(m => {
        const b = document.createElement("button");
        b.type = "button";
        b.className = "plx-end__card";
        b.setAttribute("data-no-tr", "");
        b.setAttribute("aria-label", m.title || "");
        b.innerHTML = `<img alt="" loading="lazy" decoding="async"><span class="plx-end__card-title"></span>`;
        b.querySelector("img").src = API.imageUrl(m.poster_path, "w342");
        b.querySelector(".plx-end__card-title").textContent = m.title || "";
        b.addEventListener("click", e => {
          e.stopPropagation();
          close();
          setTimeout(() => { try { if (typeof openMovieDetail === "function") openMovieDetail(m.file_path); } catch (_) {} }, 320);
        });
        row.appendChild(b);
      });
    }
    if (box) box.hidden = !sugg.length;
    endEl.hidden = false;
    overlay.classList.add("is-ended", "controls-visible");
    clearTimeout(_hideTimer);
    focusEl($("plx-end-replay"), _lastInputKeyboard || isTv());
  }
  let _filePathEnded = "";
  function _hideEndScreen() {
    if (!_endscreenOn && (!endEl || endEl.hidden)) return;
    _endscreenOn = false;
    if (endEl) { if (endEl.contains(document.activeElement)) focusEl(overlay, false); endEl.hidden = true; }
    overlay.classList.remove("is-ended");
  }
  function _replayFromStart() {
    if (window.CvVideoRooms?.blockPlayback()) return;
    _hideEndScreen();
    _ended = false;
    _resumeGuard = 0;
    _seekTo(0);
    engine.play();
    showControls();
  }
  { const r = $("plx-end-replay"), b = $("plx-end-back");
    if (r) r.addEventListener("click", e => { e.stopPropagation(); _replayFromStart(); });
    if (b) b.addEventListener("click", e => { e.stopPropagation(); close(); }); }

  /* ── Fin de lecture ─────────────────────────────────────────────────── */
  function _onEnded() {
    if (_loopB !== null && !window.CvVideoRooms?.following()) { _seekTo(_loopA); engine.play(); return; }
    if (_ended) return;
    if (_directUrl && !_filePath) {                   // clip : on enchaîne la file
      if (_advanceVideoQueue()) return;
      if (_clipStep(1)) return;
      showControls();
      return;
    }
    if (!_filePath) { showControls(); return; }
    const d = _dur();
    if (!(d > 0)) { showControls(); return; }
    // VRAIE fin : on enregistre la FIN (→ « vu » + historique, C4).
    _ended = true;
    _filePathEnded = _filePath;
    saveProgress(Math.floor(d));
    showControls();
    if (_sleepMode === "episode") { _autoAdvCancelled = true; _clearSleep(); _showSleepDone(); return; }
    if (_advanceVideoQueue()) return;
    if (_usesVideoQueue()) { _showEndScreen(); return; }
    if (!_getNextEp()) { _showEndScreen(); return; }
    _finishEpisodeNavigation();
  }
  function _finishEpisodeNavigation() {
    if (window.CvVideoRooms?.blockPlayback()) return;
    // Les scènes post-générique ont été lues : elles ne bloquent plus la vraie fin.
    if (_autoAdvCancelled || _sleepMode === "episode") _showEndCard();
    else _advanceAuto();
  }

  /* ── Boîte de dialogue (minuterie terminée, « Toujours là ? ») ─────────── */
  function _showDialog(o) {
    if (!dialogEl) return;
    dialogEl.innerHTML =
      '<div class="plx-dialog__card">' +
        `<div class="plx-dialog__icon" aria-hidden="true">${o.icon || IC.moon}</div>` +
        `<div class="plx-dialog__title" id="plx-dialog-title">${esc(o.title)}</div>` +
        `<div class="plx-dialog__text">${esc(o.text || "")}</div>` +
        '<div class="plx-dialog__actions">' +
          (o.secondary ? `<button type="button" class="plx-ghost" data-dlg="2">${esc(o.secondary.label)}</button>` : "") +
          `<button type="button" class="plx-cta" data-dlg="1">${esc(o.primary.label)}</button>` +
        '</div>' +
      '</div>';
    dialogEl.querySelector('[data-dlg="1"]').addEventListener("click", e => { e.stopPropagation(); _hideDialog(); o.primary.fn(); });
    const s = dialogEl.querySelector('[data-dlg="2"]');
    if (s) s.addEventListener("click", e => { e.stopPropagation(); _hideDialog(); o.secondary.fn(); });
    dialogEl.hidden = false;
    overlay.classList.add("has-dialog", "controls-visible");
    clearTimeout(_hideTimer);
    _closePanels();
    _setEpsOpen(false);
    focusEl(dialogEl.querySelector('[data-dlg="1"]'), _lastInputKeyboard || isTv());
    clearTimeout(dialogEl._t);
    if (o.timeout) dialogEl._t = setTimeout(() => { if (!dialogEl.hidden) _hideDialog(); }, o.timeout);
  }
  function _hideDialog() {
    if (!dialogEl || dialogEl.hidden) return;
    clearTimeout(dialogEl._t);
    if (dialogEl.contains(document.activeElement)) focusEl(overlay, false);
    dialogEl.hidden = true;
    dialogEl.innerHTML = "";
    overlay.classList.remove("has-dialog");
  }
  function _showSleepDone() {
    _showDialog({
      icon: IC.moon, title: tr("Minuterie de veille"), text: tr("La lecture a été mise en pause."),
      primary: { label: tr("Reprendre"), fn: () => { if (_ended && _getNextEp()) _playNextEpisode(true); else engine.play(); } },
      secondary: { label: tr("Fermer"), fn: () => {} },
    });
  }
  function _askStillThere() {
    engine.pause();
    const t = new Date();
    const hh = cvI18n.isEn ? t.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" }) : `${t.getHours()}h${String(t.getMinutes()).padStart(2, "0")}`;
    _showDialog({
      icon: IC.moon, title: tr("Toujours là ?"),
      text: tr("{n} épisodes d'affilée sans un geste : on a mis en pause à {t}.", { n: STILL_THERE_AFTER, t: hh }),
      primary: { label: tr("Continuer"), fn: () => { _autoChain = 0; if (_ended || _inEndZone()) _playNextEpisode(true); else engine.play(); } },
      secondary: { label: tr("Quitter"), fn: () => close() },
    });
  }

  /* ═════════════════════════════════════════════════════════════════════
     PANNEAU « RÉGLAGES » (pages) et PANNEAU « ÉPISODES »
     Ordinateur : popover au-dessus de la barre ; téléphone : feuille du bas ;
     tablette et TV : panneau droit. Surface opaque, jamais de flou. Un seul à la fois.
     Pages : home · av (audio + sous-titres) · appearance · quality · speed · sleep ·
     chapters · info · cast.
     ═════════════════════════════════════════════════════════════════════ */
  let _page = null, _pageStack = [], _panelReturnFocus = null, _infoTimer = 0;
  const PAGE_TITLES = { home: "Réglages", av: "Audio et sous-titres", appearance: "Sous-titres · Studio",
    quality: "Qualité", fit: "Format de l'image", speed: "Vitesse de lecture", sleep: "Minuterie de veille", chapters: "Chapitres",
    info: "Infos de lecture", cast: "Lire sur…", segments: "Intros et génériques", tools: "Outils de lecture", shortcuts: "Raccourcis clavier", queue: "File vidéo" };
  /* back = retour arrière (on dépile) ; sinon la page courante est empilée. */
  function _openPanel(page, trigger, back) {
    if (!PAGE_TITLES[page]) return;
    if (_epsOpen) _setEpsOpen(false);
    const was = _page;
    if (!was) { _panelReturnFocus = trigger || document.activeElement; _pageStack = []; }
    else if (!back && was !== page) _pageStack.push(was);
    _page = page;
    if (page === "appearance" && was !== page) _psaBg = null;
    panelEl.hidden = false;
    panelEl.dataset.page = page;
    panelEl.classList.remove("is-anim", "is-back");
    void panelEl.offsetWidth;
    panelEl.classList.add("is-anim");
    if (back) panelEl.classList.add("is-back");
    overlay.classList.add("has-panel");
    const viaSub = _panelReturnFocus === subBtn;
    if (subBtn) subBtn.setAttribute("aria-expanded", String(viaSub));
    if (setBtn) setBtn.setAttribute("aria-expanded", String(!viaSub && _panelReturnFocus !== castBtn));
    _renderPanel();
    showControls();
    clearInterval(_infoTimer); _infoTimer = 0;
    if (page === "info") {
      engine.checkOutput();
      _infoTimer = setInterval(() => { if (_page === "info") _renderPanel(true); }, 1000);
    }
    if (page === "cast") _refreshDevices();
    if (_lastInputKeyboard || isTv()) {
      requestAnimationFrame(() => {
        const sc = panelBody.querySelector(".plx-panel__scroll");
        const t = (sc && (sc.querySelector("[aria-checked='true'], .is-active") || sc.querySelector("button:not([disabled]), input:not([disabled])")))
               || panelBody.querySelector(".plx-panel__close");
        focusEl(t, true);
      });
    }
  }
  function _closePanels() {
    if (!_page) return;
    const prev = _page;
    _page = null;
    clearInterval(_infoTimer); _infoTimer = 0;
    clearInterval(_devPanelTimer); _devPanelTimer = 0;
    panelEl.hidden = true;
    panelBody.innerHTML = "";
    overlay.classList.toggle("has-panel", _epsOpen);
    [subBtn, setBtn].forEach(b => b && b.setAttribute("aria-expanded", "false"));
    const back = _panelReturnFocus && document.contains(_panelReturnFocus) ? _panelReturnFocus : (prev === "av" ? subBtn : setBtn);
    _panelReturnFocus = null;
    const ae = document.activeElement;
    if ((_lastInputKeyboard || isTv()) && back && (!ae || ae === document.body || panelEl.contains(ae) || ae === overlay)) focusEl(back, true);
    showControls();
  }
  function _togglePanel(page, trigger) { if (_page === page) _closePanels(); else _openPanel(page, trigger); }
  function _renderPanelIf(page) { if (_page === page) _renderPanel(); }
  // Page précédente : la pile, sinon le parent naturel (Apparence → sous-titres → Réglages).
  function _backTarget(page) { return _pageStack.length ? _pageStack[_pageStack.length - 1] : (page === "appearance" ? "av" : "home"); }
  function _panelBack() {
    if (!_page) return;
    const from = _page;
    const to = _pageStack.length ? _pageStack.pop() : (from === "appearance" ? "av" : "home");
    _openPanel(to, null, true);
    _refocusAfter(`[data-go="${from}"]`);
  }
  function _head(page) {
    const back = page !== "home" ? `<button type="button" class="plx-panel__back" data-back aria-label="${esc(tr("Retour : {page}", { page: tr(PAGE_TITLES[_backTarget(page)] || "Réglages") }))}">${IC.chevL}</button>` : "";
    return `<div class="plx-panel__head">${back}<span class="plx-panel__title">${esc(tr(PAGE_TITLES[page]))}</span>` +
      `<button type="button" class="plx-panel__close" data-close aria-label="${esc(tr("Fermer"))}">${IC.close}</button></div>`;
  }
  function _renderPanel(soft) {
    if (!_page) return;
    const page = _page;
    // Rendu « doux » (rafraîchissement des infos) : le focus reste sur la même ligne.
    const keepFocus = soft && panelBody.contains(document.activeElement) ? document.activeElement.dataset.k : null;
    let html = _head(page) + '<div class="plx-panel__scroll">';
    panelEl.classList.toggle("is-wide", page === "av" && _audioList.length > 1);
    panelEl.classList.toggle("is-xwide", page === "appearance");
    panelEl.classList.toggle("is-chapters", page === "chapters");
    if (page === "home") html += _pageHome();
    else if (page === "av") html += _pageAv();
    else if (page === "appearance") html += _pageAppearance();
    else if (page === "quality") html += _pageQuality();
    else if (page === "fit") html += _pageFit();
    else if (page === "speed") html += _pageSpeed();
    else if (page === "sleep") html += _pageSleep();
    else if (page === "chapters") html += _pageChapters();
    else if (page === "segments") html += _pageSegments();
    else if (page === "info") html += _pageInfo();
    else if (page === "tools") html += _pageTools();
    else if (page === "shortcuts") html += _pageShortcuts();
    else if (page === "queue") html += window.CvVideoQueue?.render() || "";
    else if (page === "cast") html += _pageCast();
    html += "</div>";
    if (soft && page === "info") {
      const sc = panelBody.querySelector(".plx-panel__scroll");
      const tmp = document.createElement("div");
      tmp.innerHTML = html;
      const nsc = tmp.querySelector(".plx-panel__scroll");
      if (sc && nsc) { sc.innerHTML = nsc.innerHTML; return; }
    }
    panelBody.innerHTML = html;
    if (page === "appearance") { _refreshSubControls(); _refreshSubDelay(); }
    if (page === "chapters") requestAnimationFrame(() => { const a = panelBody.querySelector(".plx-chap.is-active"); if (a) a.scrollIntoView({ block: "center" }); });
    if (keepFocus) { const t = panelBody.querySelector(`[data-k="${CSS.escape(keepFocus)}"]`); if (t) focusEl(t, true); }
  }
  // Délégation : un seul écouteur pour toutes les pages (pas de fuite d'écouteurs).
  panelEl.addEventListener("click", e => {
    e.stopPropagation();
    const el = e.target.closest("button, [data-go]");
    if (!el || !panelEl.contains(el)) return;
    if (el.hasAttribute("data-close")) { _closePanels(); return; }
    if (el.hasAttribute("data-back")) { _panelBack(); return; }
    if (el.dataset.go) { _openPanel(el.dataset.go); return; }
    const d = el.dataset;
    if (d.playbackReport !== undefined) { _closePanels(); _reportPlayback(); return; }
    if (d.videoQueueAction) {
      const index = Number(d.index);
      if (window.CvVideoQueue?.act(d.videoQueueAction, index) && d.videoQueueAction !== "play") {
        const next = index + (d.videoQueueAction === "up" ? -1 : d.videoQueueAction === "down" ? 1 : 0);
        _refocusAfter(`[data-index="${next}"][data-video-queue-action="play"]`);
      }
      return;
    }
    if (d.shortcutsReset !== undefined) { _savePlayerPref(_shortcutStore(), {}); _renderPanel(); _refocusAfter("[data-shortcuts-reset]"); return; }
    if (d.playerTool) { _runPlayerTool(d.playerTool); return; }
    if (d.liveBuffer !== undefined) {
      _closePanels();
      const enabled = !engine.hasLiveBuffer();
      if (engine.liveBuffer(enabled)) { _osd('jump', enabled ? tr('Retour en arrière activé') : tr('Retour en arrière désactivé')); _dvrStart(); }
      return;
    }
    if (d.liveSeek !== undefined) {
      _closePanels();
      if (!engine.seekLive(Number(d.liveSeek))) _osd('jump', tr('Aucun retour disponible pour ce flux'));
      return;
    }
    if(d.postJump!==undefined){_jumpToPost(Number(d.postJump));return;}
    if(d.segmentJump!==undefined){const time=Number(d.segmentJump);if(Number.isFinite(time)&&time>=0&&time<_dur())_seekTo(time);_closePanels();return;}
    if(d.segmentsRefresh!==undefined){
      el.disabled=true;el.querySelector('.plx-item__label').textContent=tr('Vérification…');
      Promise.allSettled([_fetchChapters(_filePath),_refetchSegments(_filePath,!!_episodeCtx)]).then(()=>_renderPanelIf('segments'));return;
    }
    if (d.sub !== undefined) { if (d.sub) _selectSub(d.sub); else _disableSub(true); _renderPanel(); _refocusAfter(`[data-sub="${CSS.escape(d.sub)}"]`); return; }
    if (d.audio !== undefined) { const idx = d.audio === "" ? null : parseInt(d.audio, 10); _selectAudio(idx); _renderPanel(); _refocusAfter(`[data-audio="${d.audio}"]`); return; }
    if (d.subAuto) { _setAutoMode(d.subAuto); _renderPanel(); _refocusAfter(`[data-sub-auto="${d.subAuto}"]`); return; }
    if (d.subDelay !== undefined) { const v = parseFloat(d.subDelay); _nudgeSubDelay(v); _refocusAfter(v === 0 ? '[data-sub-delay="-0.1"]' : `[data-sub-delay="${d.subDelay}"]`); return; }
    if (d.subTab) { _psaTab = d.subTab; _renderPanel(); _refocusAfter(`[data-sub-tab="${d.subTab}"]`); return; }
    if (d.subPreset) { const preset = SUB_PRESETS.find(p => p.id === d.subPreset); if (preset) _setPlayerSubStyle(preset.patch); return; }
    if (d.subFrame !== undefined) { _psaBg = null; _paintSubPreview(_subS()); return; }
    if (d.subReplay !== undefined) {
      const ct=_ct()-_subDelay,actual=_psaSample==='current'&&_subCues?.filter(c=>c.start<=ct&&c.end>ct);
      _psaTestCues=actual?.length?actual.map(c=>({...c,id:'test-'+c.id,start:0,end:Math.max(1,c.end-c.start)})):null;
      _psaTestUntil=Date.now()+1000;
      if (window.CvSubs) CvSubs.clear(panelBody.querySelector('.plx-appear__text'));
      _paintSubPreview(_subS());return;
    }
    if (d.subReset !== undefined) { if (window.CvSubs) { const {lang,sdh,forced}=CvSubs.get(); _setPlayerSubStyle({...CvSubs.DEF,lang,sdh,forced}); } return; }
    if (d.qualityNetwork) { _qualityEditContext = d.qualityNetwork; _renderPanel(); _refocusAfter(`[data-quality-network="${d.qualityNetwork}"]`); return; }
    if (d.ambient !== undefined) { window.CvAmbient?.setEnabled(d.ambient === 'on'); _renderPanelIf('fit'); _refocusAfter(`[data-ambient="${d.ambient}"]`); return; }
    if (d.subSet) { if (window.CvSubs) CvSubs.set({ [d.subSet]: d.v }); _refocusAfter(`[data-sub-set="${d.subSet}"][data-v="${d.v}"]`); return; }
    if (d.subColor) { if (window.CvSubs) CvSubs.set({ color: d.subColor }); _refocusAfter(`[data-sub-color="${d.subColor}"]`); return; }
    if (d.quality) { _selectQuality(d.quality); _closePanels(); return; }
    if (d.fit) { _applyFit(d.fit); _osd("info", tr("Format : {f}", { f: _fitLabel(d.fit).toLowerCase() })); _closePanels(); return; }
    if (d.speed) { const r = parseFloat(d.speed); _applySpeed(r); _osd("speed", tr("Vitesse {v}", { v: _speedLabel(r).toLowerCase() })); _closePanels(); return; }
    if (d.sleep) { _handleSleepOpt(d.sleep); return; }
    if (d.chap !== undefined) { const i = +d.chap; if (_chapters[i]) _seekTo(_chapters[i].start); _closePanels(); return; }
    if (d.cast) { const dev = _devList.find(x => x.device === d.cast); if (dev) _castTo(dev); _closePanels(); return; }
  });
  panelEl.addEventListener("input", e => {
    const input = e.target;
    if (input.dataset.subInput) {
      _setPlayerSubStyle({ [input.dataset.subInput]: input.type === "range" ? Number(input.value) : input.value });
    } else if (input.dataset.subSync !== undefined) {
      if (input.value !== "" && Number.isFinite(Number(input.value))) _applySubDelay(Number(input.value));
    } else if (input.dataset.subSample !== undefined) {
      _psaSample = input.value; _psaTestUntil = 0;
      _paintSubPreview(_subS());
    }
  });
  panelEl.addEventListener("change", e => {
    if (e.target.matches("[data-local-sub-file]")) _loadLocalSubtitle(e.target.files?.[0]);
  });
  panelEl.addEventListener("keydown", e => {
    const action = e.target.dataset.shortcut;
    if (!action || e.key === "Tab") return;
    e.stopPropagation();
    e.preventDefault();
    if (["Escape", "GoBack", "BrowserBack"].includes(e.key)) { _panelBack(); return; }
    if (e.key.startsWith("Arrow")) { _layerNav(e.key, panelEl, e.target); return; }
    _recordShortcut(action, e);
  });
  panelEl.addEventListener("keydown", e => {
    if (e.target.matches('input[type="range"]') && /^(Arrow|Home|End)/.test(e.key)) { e.stopPropagation(); return; }
    const tab = e.target.closest('[data-sub-tab]');
    if (!tab || !['ArrowLeft','ArrowRight','Home','End'].includes(e.key)) return;
    e.preventDefault(); e.stopPropagation();
    const tabs = [...panelEl.querySelectorAll('[data-sub-tab]')], index = tabs.indexOf(tab);
    const next = e.key === 'Home' ? 0 : e.key === 'End' ? tabs.length - 1 : (index + (e.key === 'ArrowRight' ? 1 : -1) + tabs.length) % tabs.length;
    _psaTab = tabs[next].dataset.subTab; _renderPanel();
    panelEl.querySelector(`[data-sub-tab="${_psaTab}"]`)?.focus({ preventScroll: true });
  });
  panelEl.addEventListener("change", e => {
    if (e.target.dataset.subSync !== undefined) { e.target.value = _subDelay; _refreshSubDelay(); }
  });
  function _refocusAfter(sel) {
    if (!(_lastInputKeyboard || isTv()) || !sel) return;
    requestAnimationFrame(() => { const t = panelBody.querySelector(sel); if (t) focusEl(t, true); });
  }
  if (subBtn) subBtn.addEventListener("click", e => { e.stopPropagation(); _togglePanel("av", subBtn); });
  if (setBtn) setBtn.addEventListener("click", e => { e.stopPropagation(); _togglePanel(_page && _page !== "av" ? _page : "home", setBtn); });
  if (castBtn) castBtn.addEventListener("click", e => { e.stopPropagation(); _togglePanel("cast", castBtn); });
  // Clic en dehors : ferme le panneau (et la liste des épisodes) sans toucher à la lecture.
  document.addEventListener("click", e => {
    if (!_isOpen) return;
    const t = e.target;
    if (_page && !panelEl.contains(t) && ![subBtn, setBtn, castBtn].some(b => b && b.contains(t))) _closePanels();
    if (_epsOpen && epsEl && !epsEl.contains(t) && !(epListBtn && epListBtn.contains(t))) _setEpsOpen(false);
  });

  function _item(o) {
    // o : { icon, label, value, go, attrs, chevron, disabled }
    return `<button type="button" class="plx-item"${o.go ? ` data-go="${o.go}"` : ""}${o.attrs || ""}${o.disabled ? " disabled" : ""}>` +
      `<span class="plx-item__icon">${o.icon || ""}</span><span class="plx-item__label">${esc(tr(o.label))}</span>` +
      `<span class="plx-item__value">${esc(o.value || "")}</span>${o.go ? IC.chevR : ""}</button>`;
  }
  function _radio(o) {
    // o : { label, on, attrs, badges, sub }
    return `<button type="button" class="plx-opt${o.on ? " is-active" : ""}" role="menuitemradio" aria-checked="${o.on}"${o.attrs || ""}>` +
      `<span class="plx-opt__label">${esc(tr(o.label))}${o.sub ? `<span class="plx-opt__sub">${esc(tr(o.sub))}</span>` : ""}</span>${o.badges || ""}${o.on ? IC.check : IC.blank}</button>`;
  }

  /* ── Page d'accueil des réglages ───────────────────────────────────── */
  function _pageHome() {
    let h = '<div class="plx-list">';
    const a = _audioList.find(t => t.index === _activeAudio) || _audioList.find(t => t.default || t.selected);
    const s = _subList.find(x => _subUrl(x) === _activeSub);
    // Valeur courte : langue de l'audio · sous-titres (« VFF · Sans sous-titres »).
    const aShort = a && _audioList.length > 1 ? _niceTrackLabel(a.label || "").split(" · ")[0] : "";
    const sShort = s ? tr("ST {track}", { track: _niceTrackLabel(s.label || s.name || tr("activés")).split(" · ")[0] }) : tr("Sans sous-titres");
    h += _item({ icon: IC.cc, label: "Audio et sous-titres", value: (aShort ? aShort + " · " : "") + sShort, go: "av" });
    h += _item({ icon: IC.style, label: "Style des sous-titres", value: tr("Texte · effets · synchro"), go: "appearance" });
    if (_filePath && !_liveUrl) h += _item({ icon: IC.hd, label: "Qualité", value: _qualityValue(), go: "quality" });
    h += _item({ icon: IC.fit, label: "Format de l'image", value: _fitLabel(), go: "fit" });
    if (!_liveUrl) h += _item({ icon: IC.speed, label: "Vitesse", value: _speedLabel(video.playbackRate || 1), go: "speed" });
    if (!_liveUrl && (_filePath || _directUrl)) h += _item({ icon: IC.replay, label: "Outils de lecture", value: _loopB !== null ? tr("Boucle active") : _night ? tr("Mode soirée") : "", go: "tools" });
    if (!isTv()) h += _item({ icon: IC.info, label: "Raccourcis clavier", go: "shortcuts" });
    if (window.CvVideoQueue) h += _item({ icon: CvVideoQueue.icon, label: "File vidéo", value: String(CvVideoQueue.count()), go: "queue" });
    h += _item({ icon: IC.moon, label: "Minuterie de veille", value: _sleepValue(), go: "sleep" });
    if (_chapters.length) h += _item({ icon: IC.chapters, label: "Chapitres", value: String(_chapters.length), go: "chapters" });
    if (_filePath && !_liveUrl) {
      const marks=_segmentModel(),post=marks.posts.find(p=>p.start>_ct()+1)||marks.posts[0];
      h += _item({icon:IC.chapters,label:"Intros et génériques",go:"segments"});
      if(post)h+=_item({icon:IC.play,label:"Scène post-générique",value:fmt(post.start),attrs:` data-post-jump="${post.start}"`});
    }
    if (_filePath && !(_episodeCtx && _episodeCtx.isChannel) && _devList.length) h += _item({ icon: IC.cast, label: "Lire sur…", value: _devList.length === 1 ? _devList[0].name : tr("{n} appareils", { n: _devList.length }), go: "cast" });
    h += _item({ icon: IC.info, label: "Infos de lecture", value: tr(_modeShort()), go: "info" });
    if (_liveUrl && /\/api\/livetv\/stream\//.test(_liveUrl)) {
      const enabled = engine.hasLiveBuffer();
      h += _item({icon: IC.replay, label: 'Retour en arrière dans le direct', value: enabled ? tr('Activé') : tr('Désactivé'), attrs: ' data-live-buffer'});
      if (enabled) {
        h += _item({icon: IC.replay, label: 'Reculer de 30 secondes', attrs: ' data-live-seek="30"'});
        h += _item({icon: IC.play, label: 'Revenir au direct', attrs: ' data-live-seek="0"'});
      }
    }
    h += _item({ icon: IC.alert, label: "Signaler un problème de lecture", attrs: ' data-playback-report' });
    h += "</div>";
    return h;
  }

  function _pageSegments(){
    const m=_segmentModel();let h='<div class="plx-list">',count=0;
    for(const [kind,label] of [['recap','Passer le récap'],['intro',"Passer l’intro"],['credits','Début du générique de fin']]){
      const s=m[kind];if(!s)continue;count++;
      const target=kind==='credits'?s.start:s.end;
      h+=_item({icon:IC.chapters,label,value:fmt(target),attrs:` data-segment-jump="${target}"`});
    }
    m.posts.forEach((p,i)=>{count++;h+=_item({icon:IC.play,label:tr('Scène post-générique')+(m.posts.length>1?' '+(i+1):''),value:fmt(p.start),attrs:` data-post-jump="${p.start}"`});});
    if(m.estimate)h+=_item({icon:IC.chapters,label:'Fin estimée du générique',value:fmt(m.estimate.start),attrs:` data-segment-jump="${m.estimate.start}"`});
    if(!count)h+='<p class="plx-segments-note">'+tr('Aucun repère précis disponible pour ce titre. Les repères apparaissent après leur détection.')+'</p>';
    if(m.estimate)h+='<p class="plx-segments-note">'+tr('Cette fin de générique est estimée. Elle ne confirme pas la présence d’une scène supplémentaire.')+'</p>';
    h+=_item({icon:IC.chapters,label:'Vérifier les repères',attrs:' data-segments-refresh'});
    return h+'</div>';
  }

  function _pageTools() {
    const room = !!window.CvVideoRooms?.following();
    const unavailable = room || !(_dur() > 0);
    const action = (key, label, icon, opts = {}) => _item({ label, icon, attrs: ` data-player-tool="${key}"`, ...opts });
    return '<div class="plx-list">' +
      action("scene", "Revenir au début de la scène", IC.replay, { disabled: unavailable }) +
      action("a", "Définir le point A", IC.play, { value: _loopA === null ? "" : fmt(_loopA), disabled: unavailable }) +
      action("b", "Définir le point B", IC.play, { value: _loopB === null ? "" : fmt(_loopB), disabled: unavailable || _loopA === null }) +
      action("clear", "Arrêter la boucle A–B", IC.close, { disabled: _loopA === null }) +
      action("step-back", "Image précédente", IC.chevL, { disabled: unavailable }) +
      action("step-next", "Image suivante", IC.play, { disabled: unavailable }) +
      action("night", "Mode soirée", IC.moon, { value: tr(_night?.routed ? "Activé" : _night ? "En attente de l’audio" : _nightAvailable() ? "Désactivé" : "Indisponible"), disabled: !_nightAvailable() }) +
      (window.CvTheater ? action("displays", "Deux écrans", IC.fsIn, { value: window.CvTheater.output() ? tr("Activé") : "" }) : "") +
      action("local-sub", "Choisir des sous-titres locaux", IC.cc, { value: tr("SRT ou VTT") }) +
      '<input type="file" hidden accept=".srt,.vtt" data-local-sub-file>' +
      '</div><p class="plx-hint">' + (room ? tr('L’hôte contrôle les déplacements.') : tr('Le retour reprend le dernier repère ou recule de 10 s. Le pas d’image suit la cadence moyenne, selon la précision du navigateur.')) + '</p>';
  }

  function _returnToScene() {
    const at = _ct(), marks = _segmentModel();
    const boundaries = [..._chapters, marks.intro, marks.recap, marks.credits, ...marks.posts];
    const previous = boundaries.reduce((start, mark) => mark && +mark.start < at - 3 ? Math.max(start, +mark.start) : start, -1);
    const target = previous >= 0 ? previous : Math.max(0, at - 10);
    if (!_activeSub && !_subCues && target < at) {
      const track = _pickBestSub();
      if (track) {
        _returnSubs = { until: at };
        _applyingTrackPref = true; _selectSub(track); _applyingTrackPref = false;
      }
    }
    _seekTo(target);
    _osd("jump", previous >= 0 ? tr("Retour au repère précédent") : tr("Retour de 10 secondes"));
  }

  function _runPlayerTool(name) {
    if (name === "night") { _toggleNight(); return; }
    if (name === "displays") { window.CvTheater?.picker(); return; }
    if (name === "local-sub") { panelBody.querySelector("[data-local-sub-file]")?.click(); return; }
    if (window.CvVideoRooms?.blockPlayback() || !(_dur() > 0)) return;
    if (name === "scene") { _closePanels(); _returnToScene(); return; }
    if (name === "a") { _loopA = _ct(); _loopB = null; }
    if (name === "b" && _loopA !== null) {
      const end = _ct();
      if (end - _loopA < .5) { _osd("info", tr("Place B au moins 0,5 s après A")); return; }
      _loopB = end;
      _seekTo(_loopA);
    }
    if (name === "clear") _loopA = _loopB = null;
    if (name === "step-back" || name === "step-next") {
      if (!_isPaused()) engine.pause();
      if (video.readyState < 2 || video.seeking || engine.pendingTarget() !== null) {
        _osd("info", tr("Patiente pendant le déplacement de la vidéo"));
        return;
      }
      const fps = Number(_check?.frame_rate) || 25;
      _seekTo(_ct() + (name === "step-next" ? 1 : -1) / fps);
    }
    _renderPanelIf("tools");
    _refocusAfter(`[data-player-tool="${name}"]:not([disabled])`);
  }

  const PLAYER_SHORTCUTS = {
    search: ["Recherche / palette", "Mod+k"],
    play: ["Lecture / pause", "k", () => _togglePlay(true)],
    back: ["Reculer de 10 secondes", "j", () => _seekBy(-10)],
    forward: ["Avancer de 10 secondes", "l", () => _seekBy(10)],
    mute: ["Couper / rétablir le son", "m", _toggleMute],
    fullscreen: ["Plein écran", "f", _toggleFullscreen],
    tracks: ["Ouvrir les choix de pistes", "s", () => _togglePanel("av", subBtn)],
    audioNext: ["Piste audio suivante", "", () => {
      if (_audioList.length < 2) return;
      const at = _audioList.findIndex(t => _activeAudio === t.index || (_activeAudio === null && t.default));
      _selectAudio(_audioList[(at + 1) % _audioList.length].index);
    }],
    captions: ["Activer / couper les sous-titres", "c", _toggleSubs],
    captionsNext: ["Piste de sous-titres suivante", "", () => {
      if (!_subList.length) return;
      const at = _subList.findIndex(t => _activeSub === _subUrl(t));
      _selectSub(_subUrl(_subList[(at + 1) % _subList.length]));
    }],
    captionsEarlier: ["Sous-titres plus tôt", "g", () => { if (_activeSub !== null) _nudgeSubDelay(-0.1); }],
    captionsLater: ["Sous-titres plus tard", "h", () => { if (_activeSub !== null) _nudgeSubDelay(0.1); }],
    info: ["Infos de lecture", "i", () => _togglePanel("info", setBtn)],
    next: ["Vidéo suivante", "n", _videoNext],
    previous: ["Épisode ou clip précédent", "p", () => { if (!_clipStep(-1) && _getPrevEp()) _playPrevEpisode(); }],
  };
  function _shortcutStore() { return "cv_player_shortcuts_v1_" + _playerProfile(); }
  function _shortcutMap() {
    const saved = _readPlayerPref(_shortcutStore(), {});
    return Object.fromEntries(Object.entries(PLAYER_SHORTCUTS).map(([key, [, defaultKey]]) => [key, typeof saved[key] === "string" ? saved[key] : defaultKey]));
  }
  function _shortcutLabel(key) {
    return key ? key.replace("Mod+", /Mac|iPhone|iPad/.test(navigator.platform) ? "⌘+" : "Ctrl+").replace(/.$/, letter => letter.toUpperCase()) : tr("Aucun");
  }
  function _shortcutCombo(event) {
    const key = String(event.key || "").toLowerCase();
    if (!/^[a-z]$/.test(key) || event.altKey || event.isComposing) return null;
    return event.ctrlKey || event.metaKey ? `Mod+${event.shiftKey ? 'Shift+' : ''}${key}` : key;
  }
  function matchesSearchShortcut(event) {
    const key = _shortcutMap().search;
    return !!key && _shortcutCombo(event) === key;
  }
  function _pageShortcuts() {
    const keys = _shortcutMap();
    const instructions = tr("Sélectionne une case et appuie sur la lettre voulue. Pour la recherche, ajoute Ctrl ou ⌘. Suppr efface le raccourci.");
    return `<p class="plx-hint" data-shortcut-status role="status">${instructions}</p><div class="plx-list">` + Object.entries(PLAYER_SHORTCUTS).map(([action, [label]]) =>
      `<label class="plx-shortcut-row"><span>${esc(tr(label))}</span><input class="cv-input plx-shortcut-key" type="text" readonly value="${esc(_shortcutLabel(keys[action]))}" data-shortcut="${action}" aria-label="${esc(tr(label))}"></label>`).join("") +
      '</div><div class="plx-auto"><button type="button" class="plx-seg__btn" data-shortcuts-reset>' + tr("Rétablir les raccourcis d’origine") + '</button></div>';
  }
  function _recordShortcut(action, event) {
    if (!Object.hasOwn(PLAYER_SHORTCUTS, action) || event.repeat) return;
    const status = panelBody.querySelector("[data-shortcut-status]");
    const key = ["Backspace", "Delete"].includes(event.key) ? "" : _shortcutCombo(event);
    if (key == null || (key && key.startsWith("Mod+") !== (action === "search"))) {
      status.textContent = action === "search" ? tr("Choisis Ctrl ou ⌘ avec une lettre.") : tr("Choisis une lettre seule, de A à Z.");
      return;
    }
    const keys = _shortcutMap();
    const conflict = key && Object.keys(keys).find(other => other !== action && keys[other] === key);
    if (conflict) { status.textContent = tr("Cette touche est déjà attribuée à « {action} ».", { action: tr(PLAYER_SHORTCUTS[conflict][0]) }); return; }
    _savePlayerPref(_shortcutStore(), { ..._readPlayerPref(_shortcutStore(), {}), [action]: key });
    event.target.value = _shortcutLabel(key);
    status.textContent = key ? tr("Raccourci enregistré · {key}", { key: _shortcutLabel(key) }) : tr("Raccourci désactivé");
  }

  /* ── Audio et sous-titres (2 colonnes si plusieurs pistes audio) ─────── */
  function _pageAv() {
    let h = '<div class="plx-cols">';
    if (_audioList.length > 1) h += `<section class="plx-col" aria-label="Audio"><div class="plx-col__title">${IC.audio}<span>Audio</span></div>${_audioOptions()}</section>`;
    h += `<section class="plx-col" aria-label="${esc(tr("Sous-titres"))}"><div class="plx-col__title">${IC.cc}<span>${tr("Sous-titres")}</span></div>${_subOptions()}</section>`;
    h += "</div>";
    return h;
  }
  function _audioOptions() {
    let h = "";
    for (const t of _audioList) {
      const on = _activeAudio === t.index || (_activeAudio === null && !!(t.default || t.selected));
      h += _radio({ label: _niceTrackLabel(t.label || tr("Piste {n}", { n: +t.index + 1 })), on, attrs: ` data-audio="${+t.index}" data-k="a${+t.index}"`, badges: _audioBadges(t) });
    }
    return h;
  }
  function _subOptions() {
    let h = _radio({ label: "Désactivés", on: _activeSub === null, attrs: ' data-sub="" data-k="s-off"' });
    if (!_subList.length) {
      h += `<div class="plx-opt is-empty" aria-disabled="true"><span class="plx-opt__label">${_liveUrl ? tr("Aucun sous-titre diffusé pour l’instant (détection automatique)") : tr("Aucun sous-titre pour ce titre")}</span></div>`;
    } else {
      // Deux pistes au même nom (« Français » fichier + « Français » intégré) : on dit d'où
      // vient chacune, sinon impossible de choisir.
      const names = _subList.map(s => _niceTrackLabel(s.label || s.name || tr("Piste")));
      const dup = n => names.filter(x => x === n).length > 1;
      _subList.forEach((s, i) => {
        const url = _subUrl(s);
        let sub = s.local ? "Fichier local" : "";
        if (!s.local && dup(names[i])) {
          const m = /[?&]stream=(\d+)/.exec(s.url || "");
          const ext = s.path ? String(s.path).split(".").pop().toUpperCase() : "";
          sub = s.ai ? "" : s.whisper ? "Whisper" : s.embedded ? (tr("Piste intégrée") + (m ? " " + m[1] : "")) : (ext ? tr("Fichier {ext}", { ext }) : "");
        }
        h += _radio({ label: names[i], sub, on: _activeSub === url, attrs: ` data-sub="${esc(url)}" data-k="s${i}"`, badges: _subBadges(s) });
      });
    }
    if (!_liveUrl) {
      h += '<div class="plx-auto"><span class="plx-auto__label">' + tr("Sous-titres automatiques") + '</span><div class="plx-seg" role="radiogroup" aria-label="' + esc(tr("Sous-titres automatiques")) + '">' +
        [["off", "Jamais", "Tu les choisis toi-même"], ["smart", "Si VO", "En français quand la vidéo n’est pas en français"],
         ["always", "Toujours", "Dès le lancement : ta langue d’abord, sinon n’importe quelle langue"]].map(([v, l, t]) =>
          `<button type="button" class="plx-seg__btn${_autoMode === v ? " is-active" : ""}" role="radio" aria-checked="${_autoMode === v}" data-sub-auto="${v}" title="${esc(tr(t))}">${tr(l)}</button>`).join("") +
        "</div></div>";
    }
    if (_activeSub !== null && !String(_activeSub).startsWith("live:")) {
      h += '<div class="plx-sync"><span class="plx-auto__label">' + tr("Synchronisation") + '</span><div class="plx-seg plx-seg--sync" role="group" aria-label="' + esc(tr("Décalage des sous-titres")) + '">' +
        '<button type="button" class="plx-seg__btn" data-sub-delay="-0.1" title="' + esc(tr("Plus tôt (G)")) + '" aria-label="' + esc(tr("Sous-titres plus tôt")) + '">' + dec("−0,1 s") + '</button>' +
        `<span class="plx-seg__val" aria-live="polite">${esc(_subDelay === 0 ? dec("0,0 s") : _fmtSubDelay())}</span>` +
        '<button type="button" class="plx-seg__btn" data-sub-delay="0.1" title="' + esc(tr("Plus tard (H)")) + '" aria-label="' + esc(tr("Sous-titres plus tard")) + '">' + dec("+0,1 s") + '</button>' +
        (_subDelay !== 0 ? '<button type="button" class="plx-seg__btn" data-sub-delay="0" aria-label="' + esc(tr("Remettre la synchronisation à zéro")) + '">' + tr("Zéro") + '</button>' : "") +
        "</div></div>";
    }
    h += _item({ icon: IC.style, label: "Style et animations", value: tr("Réglages complets"), go: "appearance" });
    return h;
  }

  /* ── Apparence des sous-titres (aperçu en direct + réglages groupés) ──── */
  const SUB_COLORS = [
    ["#ffffff", "Blanc"], ["#fff4d6", "Crème"], ["#ffe14d", "Jaune"], ["#7fdcff", "Cyan"],
    ["#8cf5a8", "Vert"], ["#ff9ff3", "Rose"], ["#ffb86b", "Orange"], ["#c5b3ff", "Lilas"],
  ];
  const SUB_PRESETS = [
    { id: "cinema", label: "Cinéma", patch: { font:"default", scale:100, weight:"semibold", color:"#ffffff", textOpacity:100, edge:"outline", bgStyle:"none", dyn:"on", dynIntensity:"subtle", dynAnim:"on", animStyle:"cinema", animDuration:280, songMotion:"off", italics:"on" } },
    { id: "readable", label: "Très lisible", patch: { font:"sans", scale:120, weight:"bold", color:"#ffffff", textOpacity:100, edge:"outline-thick", bgStyle:"box", bgColor:"#000000", bgOpacity:80, dyn:"off", dynAnim:"off", italics:"off" } },
    { id: "dynamic", label: "Dynamique", patch: { font:"default", scale:100, weight:"semibold", color:"#ffffff", textOpacity:100, edge:"outline", bgStyle:"none", dyn:"on", dynIntensity:"normal", dynAnim:"on", animStyle:"adaptive", animDuration:320, songMotion:"on" } },
    { id: "minimal", label: "Minimal", patch: { font:"default", scale:90, weight:"normal", color:"#ffffff", textOpacity:100, edge:"shadow", bgStyle:"none", dyn:"off", dynAnim:"off", songMotion:"off" } },
  ];
  const SUB_ANIMATIONS = [["adaptive","Adaptatif","Un mouvement adapté aux cris et chuchotements."],["cinema","Cinéma","Une entrée douce, avec un léger relief."],["slide","Glissé","Le texte se pose depuis le bas."],["pulse","Impulsion","Une petite impulsion, sans tremblement."]];
  const SUB_SAMPLES = [["current","Réplique de la vidéo","Je reviens dans une minute."],["normal","Dialogue","Je reviens dans une minute."],["shout","Cri","[en criant] Attends-moi !"],["whisper","Chuchotement","[chuchotant] Ne fais pas de bruit…"],["song","Chanson","♪ On reprend depuis le début ♪"],["sound","Bruitage","[Pluie et tonnerre]"]];
  let _psaTab = "text", _psaSample = "current", _psaTestUntil = 0, _psaTestCues = null;
  function _pageAppearance() {
    const ss = _subS();
    const seg = (key, opts, label) => `<div class="plx-seg" role="group" aria-label="${esc(tr(label))}">` + opts.map(([v, l]) => {
      const on = String(ss[key]) === String(v);
      return `<button type="button" class="plx-seg__btn${on ? " is-active" : ""}" aria-pressed="${on}" data-sub-set="${key}" data-v="${v}">${tr(l)}</button>`;
    }).join("") + "</div>";
    const field = (label, body, dep = "") => `<div class="plx-field"${dep ? ` data-sub-dep="${dep}"` : ""}><span class="plx-field__label">${tr(label)}</span>${body}</div>`;
    const select = (key, opts, label) => `<select class="cv-select" data-sub-input="${key}" aria-label="${esc(tr(label))}">${opts.map(([v,l]) => `<option value="${v}"${String(ss[key]) === String(v) ? " selected" : ""}>${tr(l)}</option>`).join("")}</select>`;
    const range = (key, min, max, step, label, unit = "%") => `<div class="plx-sub-range"><input class="cv-slider" type="range" min="${min}" max="${max}" step="${step}" value="${ss[key]}" data-sub-input="${key}" aria-label="${esc(tr(label))}"><output data-sub-output="${key}" data-unit="${unit}">${withUnit(ss[key], unit)}</output></div>`;
    const color = (key, label) => `<label class="plx-sub-color"><input type="color" value="${ss[key]}" data-sub-input="${key}" aria-label="${esc(tr(label))}"><span>${tr(label)}</span></label>`;
    const group = (title, body) => `<section class="plx-sub-section"><h3>${tr(title)}</h3><div class="plx-sub-fields">${body}</div></section>`;
    let h = '<div class="plx-appear plx-sub-studio">';
    h += '<div class="plx-sub-preview-bar"><span data-sub-preview-status>' + tr("Aperçu des sous-titres") + '</span><div class="plx-seg"><button type="button" class="plx-seg__btn" data-sub-frame>' + tr("Image actuelle") + '</button><button type="button" class="plx-seg__btn" data-sub-replay>' + tr("Tester l’animation") + '</button></div></div>';
    h += '<div class="cvs-sub-preview plx-appear__preview"><div class="plx-appear__img"></div><div class="player-sub-overlay is-preview plx-appear__ovl"><div class="player-sub-text plx-appear__text"></div></div></div>';
    h += '<div class="plx-sub-sample"><label for="plx-sub-sample">' + tr("Tester avec") + '</label><select id="plx-sub-sample" class="cv-select" data-sub-sample>' + SUB_SAMPLES.map(([v,l]) => `<option value="${v}"${_psaSample === v ? " selected" : ""}>${tr(l)}</option>`).join("") + '</select></div>';
    h += '<div class="plx-sub-presets" role="group" aria-label="' + esc(tr("Styles prêts à l’emploi")) + '">' + SUB_PRESETS.map(p => `<button type="button" class="plx-seg__btn" data-sub-preset="${p.id}" aria-pressed="${Object.entries(p.patch).every(([k,v]) => ss[k] === v)}">${tr(p.label)}</button>`).join("") + '</div>';
    h += '<div class="plx-sub-tabs" role="tablist" aria-label="' + esc(tr("Réglages des sous-titres")) + '">' + [["text","Texte"],["dynamic","Dynamique"],["sync","Synchro"]].map(([v,l]) => `<button type="button" role="tab" id="plx-sub-tab-${v}" aria-controls="plx-sub-pane" aria-selected="${_psaTab === v}" tabindex="${_psaTab === v ? 0 : -1}" data-sub-tab="${v}">${tr(l)}</button>`).join("") + '</div>';
    h += `<div id="plx-sub-pane" class="plx-sub-pane" role="tabpanel" aria-labelledby="plx-sub-tab-${_psaTab}">`;
    if (_psaTab === "text") {
      h += group("Le texte", field("Police", select("font", [["default","Par défaut"],["sans","Sans empattement"],["rounded","Arrondie"],["serif","Avec empattement"],["mono","Monospace"],["casual","Manuscrite"],["smallcaps","Petites capitales"]], "Police")) +
        field("Taille", range("scale",50,200,5,"Taille du texte")) +
        field("Graisse", seg("weight",[["normal","Normale"],["semibold","Demi-grasse"],["bold","Grasse"]],"Graisse")) +
        field("Couleur", '<div class="plx-colors" role="group" aria-label="' + esc(tr("Couleur du texte")) + '">' + SUB_COLORS.map(([c,n]) => `<button type="button" class="plx-color${ss.color === c ? " is-active" : ""}" aria-pressed="${ss.color === c}" data-sub-color="${c}" title="${esc(tr(n))}" aria-label="${esc(tr(n))}" style="--swatch:${c}"></button>`).join("") + color("color","Autre couleur") + '</div>') +
        field("Opacité du texte", seg("textOpacity",[[100,"100 %"],[75,"75 %"],[50,"50 %"]],"Opacité du texte")) +
        field("Interligne", seg("lineHeight",[["tight","Serré"],["normal","Normal"],["loose","Aéré"]],"Interligne")) +
        field("Italiques de la piste", seg("italics",[["on","Conserver"],["off","Retirer"]],"Italiques d’origine")) +
        field("Majuscules", seg("caps",[["off","D’origine"],["on","Tout en capitales"]],"Majuscules")));
      h += group("Détacher du fond", field("Contour", select("edge",[["none","Aucun"],["outline",cvI18n.isEn?"Thin":"Fin"],["outline-thick","Épais"],["shadow","Ombre"],["raised","Relief"],["depressed","Creux"],["glow","Halo"]],"Contour")) + field("Couleur du contour",color("edgeColor","Choisir le contour")) +
        field("Fond",seg("bgStyle",[["none","Aucun"],["line","Par ligne"],["box","Bloc"],["band","Bandeau"]],"Fond")) + field("Opacité du fond",range("bgOpacity",0,100,5,"Opacité du fond"),"background") +
        field("Couleur du fond",color("bgColor","Choisir le fond"),"background") + field("Coins du fond",seg("bgRadius",[["on","Arrondis"],["off",cvI18n.isEn?"Square":"Droits"]],"Coins du fond"),"background"));
      h += group("À ta place", field("Position",seg("pos",[["bottom","En bas"],["top","En haut"]],"Position")) + field("Hauteur",range("vOffset",0,25,1,"Hauteur")) +
        field("Alignement",seg("align",[["left","Gauche"],["center","Centre"],["right","Droite"]],"Alignement")) + field("Largeur",seg("width",[["narrow","Étroite"],["normal","Normale"],["wide","Large"]],"Largeur")));
    } else if (_psaTab === "dynamic") {
      h += '<p class="plx-sub-note">' + tr("Le texte reste complet et lisible dès son apparition. Les effets suivent la réplique, sans retarder les mots.") + '</p>';
      h += group("L’emphase",field("Sous-titres dynamiques",seg("dyn",[["on","Activés"],["off","Désactivés"]],"Sous-titres dynamiques")) +
        field("Intensité des cris et chuchotements",seg("dynIntensity",[["subtle","Subtile"],["normal","Normale"],["strong","Forte"]],"Intensité"),"dynamic") +
        field("Détection",seg("dynSource",window.CvSubs && CvSubs.voice.supported() ? [["text","Texte"],["voice","Texte + voix"]] : [["text","Texte"]],"Détection"),"dynamic"));
      h += group("Les animations",field("Mouvements",seg("dynAnim",[["on","Avec animation"],["off","Sans animation"]],"Animations"),"dynamic") +
        field("Style d’entrée",'<div class="plx-sub-effects">' + SUB_ANIMATIONS.map(([v,l,d]) => `<button type="button" data-sub-set="animStyle" data-v="${v}" aria-pressed="${ss.animStyle === v}"><strong>${tr(l)}</strong><span>${tr(d)}</span></button>`).join("") + '</div>',"animation") +
        field("Durée de l’entrée",range("animDuration",120,600,20,"Durée de l’animation","ms"),"animation") +
        field("Balancement des chansons",seg("songMotion",[["on","Léger"],["off","Fixe"]],"Balancement des chansons"),"animation"));
      h += '<p class="plx-sub-note">' + tr("La durée se raccourcit pour les répliques brèves. Pause, reprise et vitesse s’appliquent aussi aux animations. Les préférences de réduction des mouvements sont respectées.") + '</p>';
      h += group("Descriptions et personnages",field("Bruitage et descriptions",seg("sound",[["normal","Normaux"],["dim","Estompés"],["hide","Masqués"]],"Descriptions sonores")) + field("Noms des personnages",seg("speakers",[["on","En couleur"],["off","Texte simple"]],"Noms des personnages")));
    } else {
      h += '<section class="plx-sub-sync"><p>' + tr("Si le texte arrive trop tôt ou trop tard, ajuste son décalage pendant la lecture.") + '</p><output class="plx-sub-offset" data-sub-delay-value aria-live="polite">' + esc(_fmtSubDelay()) + '</output>';
      h += '<div class="plx-sub-sync-actions" role="group" aria-label="' + esc(tr("Décalage des sous-titres")) + '">' + [["-0.5","−0,5 s"],["-0.1","−0,1 s"],["0.1","+0,1 s"],["0.5","+0,5 s"]].map(([v,l]) => `<button type="button" class="plx-seg__btn" data-sub-delay="${v}" aria-label="${esc(tr(v.startsWith('-') ? 'Plus tôt de {d}' : 'Plus tard de {d}', { d: dec(l.replace(/[−+]/g,'')) }))}">${dec(l)}</button>`).join("") + '</div>';
      h += '<div class="plx-sub-sync-labels"><span>' + tr("Plus tôt") + '</span><span>' + tr("Plus tard") + '</span></div><input class="cv-slider" type="range" min="-10" max="10" step="0.1" value="' + _subDelay + '" data-sub-sync aria-label="' + esc(tr("Décalage des sous-titres en secondes")) + '">';
      h += '<label class="plx-sub-exact">' + tr("Valeur précise (secondes)") + '<input class="cv-input" type="number" min="-30" max="30" step="0.1" value="' + _subDelay + '" data-sub-sync aria-label="' + esc(tr("Décalage précis en secondes")) + '"></label><button type="button" class="plx-seg__btn" data-sub-delay="0">' + tr("Remettre à zéro") + '</button><p class="plx-sub-note">' + tr("G : plus tôt · H : plus tard. Ce décalage vaut pour la vidéo en cours ; les pistes IA peuvent encore être en génération.") + '</p></section>';
    }
    h += '</div><footer class="plx-sub-footer"><span>' + (_titlePrefKey ? tr('Taille et décalage mémorisés pour ce titre') : tr('Style mémorisé pour les prochaines lectures')) + '</span><button type="button" class="plx-seg__btn" data-sub-reset>' + tr("Réinitialiser le style") + '</button></footer></div>';
    return h;
  }
  let _psaBg = null;
  function _refreshSubControls() {
    if (_page !== "appearance") return;
    const ss = _subS();
    panelBody.querySelectorAll('[data-sub-set]').forEach(b => {
      const on = String(ss[b.dataset.subSet]) === b.dataset.v;
      b.classList.toggle('is-active',on); b.setAttribute('aria-pressed',String(on));
    });
    panelBody.querySelectorAll('[data-sub-preset]').forEach(b => { const p = SUB_PRESETS.find(p => p.id === b.dataset.subPreset); b.setAttribute('aria-pressed',String(Object.entries(p.patch).every(([k,v]) => ss[k] === v))); });
    panelBody.querySelectorAll('[data-sub-color]').forEach(b => { const on = b.dataset.subColor === ss.color; b.classList.toggle('is-active',on); b.setAttribute('aria-pressed',String(on)); });
    panelBody.querySelectorAll('[data-sub-input]').forEach(input => { input.value = ss[input.dataset.subInput]; if (input.type === 'range') input.style.setProperty('--p',String((input.value-input.min)/(input.max-input.min))); });
    panelBody.querySelectorAll('[data-sub-output]').forEach(o => { o.textContent = withUnit(ss[o.dataset.subOutput], o.dataset.unit); });
    panelBody.querySelectorAll('[data-sub-dep]').forEach(field => { const dep=field.dataset.subDep, enabled=dep === 'background' ? ss.bgStyle !== 'none' : ss.dyn === 'on' && (dep !== 'animation' || ss.dynAnim === 'on'); field.querySelectorAll('button,input,select').forEach(el => { el.disabled = !enabled; }); });
    _paintSubPreview(ss);
  }
  function _psaFrame() {
    try {
      if (video.readyState >= 2 && video.videoWidth) {
        const c = document.createElement("canvas");
        c.width = 640; c.height = Math.round(640 * video.videoHeight / video.videoWidth) || 360;
        c.getContext("2d").drawImage(video, 0, 0, c.width, c.height);
        return 'url("' + c.toDataURL("image/jpeg", 0.72) + '")';
      }
    } catch (_) {}
    const p = video.getAttribute("poster");
    return p ? 'url("' + p.replace(/"/g, "%22") + '")' : "";
  }
  function _paintSubPreview(ss) {
    if (!window.CvSubs || !panelBody) return;
    const ovl = panelBody.querySelector(".plx-appear__ovl");
    const txt = panelBody.querySelector(".plx-appear__text");
    const img = panelBody.querySelector(".plx-appear__img");
    if (!ovl || !txt) return;
    if (_psaBg === null) _psaBg = _psaFrame();
    if (img && _psaBg) img.style.backgroundImage = _psaBg;
    CvSubs.applyStyle(ovl, ss);
    ovl.classList.add("is-preview");
    const ct = _ct() - _subDelay, testing = _psaSample === 'current' && Date.now() < _psaTestUntil && _psaTestCues;
    const actual = !testing && _psaSample === 'current' && _subCues?.filter(c => c.start <= ct && c.end > ct);
    const sample = SUB_SAMPLES.find(s => s[0] === _psaSample) || SUB_SAMPLES[0];
    const cues = testing || (actual?.length ? actual : CvSubs.prepare([{ start:0,end:10,raw:tr(sample[2]) }]));
    const status = panelBody.querySelector('[data-sub-preview-status]');
    if (status) status.textContent = testing ? tr('Test de la réplique') : actual?.length ? tr('Réplique en cours · en direct') : tr('Aperçu · {sample}', { sample: sample[0] === 'current' ? tr('exemple de dialogue') : tr(sample[1]).toLowerCase() });
    CvSubs.render(txt, cues, ss, { preview: true, ...(actual?.length ? {time:ct} : {}) });
    if (actual?.length) CvSubs.syncAnimations(txt,{time:ct,paused:video.paused || _isPaused() || _busy.on,rate:video.playbackRate});
  }

  /* ── Qualité mémorisée par appareil et type de connexion ─────────────── */
  const QUALITY_NETWORKS = { lan: "À la maison", wan: "À distance", cellular: "Données mobiles" };
  function _setQualityContext(info) {
    const host = location.hostname;
    const localHost = /^(localhost|127\.|192\.168\.|10\.|172\.(1[6-9]|2\d|3[01])\.|\[::1\])/.test(host) || host.endsWith(".local");
    const mobileData = navigator.connection?.type === "cellular";
    const lan = info?.lan ?? localHost;
    _qualityContext = lan ? "lan" : mobileData ? "cellular" : "wan";
    _qualityEditContext = _qualityContext;
  }
  function _qualityStore() {
    const device = isTv() ? "tv" : window.cinevaultDesktop ? "desktop" : /Android|iPhone|iPad|Mobile/i.test(navigator.userAgent) ? "mobile" : "web";
    return `cv_player_quality_v1_${_playerProfile()}_${device}`;
  }
  function _qualityPref(context = _qualityContext) {
    const val = _readPlayerPref(_qualityStore(), {})?.[context];
    if (val === "native" || val === "4k" || Object.hasOwn(Q_HEIGHT, val)) return val;
    try {
      if (localStorage.getItem("cv_player_4k") === "1") return "4k";
      const old = localStorage.getItem("cv_quality_max");
      if (Object.hasOwn(Q_HEIGHT, old)) return old;
    } catch (_) {}
    return "native";
  }
  function _can4k() {
    return _srcIs4k() && (API.hevcSupported() || (API.av1Supported && API.av1Supported()));
  }
  function _qualityValue() {
    const r = resLabel(video.videoWidth, video.videoHeight);
    if (engine.info().compat) return r ? `Compatible · ${r}` : "Compatible";
    if (_activeQuality === "4k") return "4K";
    if (_activeQuality !== "native") return _activeQuality;
    return r ? `Source · ${r}` : "Source";
  }
  function _pageQuality() {
    const current = _qualityEditContext === _qualityContext;
    const chosen = _qualityPref(_qualityEditContext);
    let h = `<div class="plx-auto"><span class="plx-auto__label">${tr("Préférence de cet appareil")}</span><div class="plx-seg" role="group" aria-label="${esc(tr("Type de connexion"))}">${Object.entries(QUALITY_NETWORKS).map(([key, label]) => {
      const on = key === _qualityEditContext;
      return `<button type="button" class="plx-seg__btn${on ? ' is-active' : ''}" aria-pressed="${on}" data-quality-network="${key}">${tr(label)}</button>`;
    }).join("")}</div></div><p class="plx-hint">${tr("Connexion de cette lecture · {net}", { net: tr(QUALITY_NETWORKS[_qualityContext] || "Détection…") })}</p><div class="plx-list plx-list--opts">`;
    const nat = _qualityList.find(q => q.native);
    const natW = nat ? (+nat.width || 0) : (_check ? +_check.width || 0 : 0);
    const natH = nat ? (+nat.height || 0) : (_check ? +_check.height || 0 : 0);
    if (!_qualityList.length && !_check) h += '<div class="plx-opt is-empty"><span class="plx-opt__label">' + tr("Détection…") + '</span></div>';
    if (!current || _can4k() || chosen === "4k") h += _radio({ label: "4K Ultra HD", sub: "Si la source et le lecteur le permettent", on: chosen === "4k", attrs: ' data-quality="4k" data-k="q4k"', badges: '<span class="plx-tag">4K</span>' });
    const autoSub = natH ? tr("{res} · vidéo conservée si compatible", { res: resLabel(natW, natH) }) : "Vidéo conservée si compatible";
    h += _radio({ label: "Qualité d’origine", sub: autoSub, on: chosen === "native" && (!current || !engine.info().compat), attrs: ' data-quality="native" data-k="qnat"' });
    Object.keys(Q_HEIGHT).forEach(id => {
      h += _radio({ label: `Maximum ${id}`, sub: "Appliqué aux sources plus grandes", on: chosen === id, attrs: ` data-quality="${id}" data-k="q${id}"` });
    });
    h += "</div>";
    const st = engine.stats();
    if (st.width) h += `<p class="plx-hint">${tr("Affiché en {w} × {h}", { w: st.width, h: st.height })}${_check && _check.height ? ` · source ${_check.width} × ${_check.height}` : ""}.</p>`;
    return h;
  }
  function _qualityCap() {
    const cap = _qualityPref();
    return Q_HEIGHT[cap] ? cap : null;
  }
  function _want4k() { return _qualityPref() === "4k"; }
  /* Plafond appliqué au fichier courant : le palier le plus haut ≤ plafond, SEULEMENT s'il
     réduit la source (jamais d'agrandissement). 4K retenue + source 4K + navigateur capable
     → 4K. Sinon : automatique. */
  function _applyQualityCap() {
    const cap = _qualityCap();
    let pick = "native";
    const nat = _qualityList.find(q => q.native);
    const natH = nat ? (Number(nat.height) || 0) : (_check ? +_check.height || 0 : 0);
    if (_want4k() && !cap && _can4k()) pick = "4k";
    else if (cap && natH > Q_HEIGHT[cap]) {
      const tiers = _qualityList.filter(q => !q.native && Q_HEIGHT[q.id] && Q_HEIGHT[q.id] <= Q_HEIGHT[cap]).sort((a, b) => Q_HEIGHT[b.id] - Q_HEIGHT[a.id]);
      if (tiers.length) pick = tiers[0].id;
    }
    _activeQuality = pick;
  }
  function _selectQuality(id) {
    if (id !== "4k" && id !== "native" && !Object.hasOwn(Q_HEIGHT, id)) return;
    const key = _qualityStore(), context = _qualityEditContext || _qualityContext;
    _savePlayerPref(key, { ..._readPlayerPref(key, {}), [context]: id });
    if (context !== _qualityContext) { _osd("info", tr("Préférence enregistrée · {net}", { net: tr(QUALITY_NETWORKS[context]) })); return; }
    const previous = _activeQuality;
    _applyQualityCap();
    if (_activeQuality !== previous || (id === "native" && engine.info().compat)) engine.setQuality(_activeQuality);
    _osd("info", _activeQuality === "4k" ? tr("Qualité 4K") : _activeQuality === "native" ? tr("Qualité d’origine") : tr("Qualité {q}", { q: _activeQuality }));
  }

  /* ── Vitesse (mémorisée) ───────────────────────────────────────────── */
  function _speedLabel(r) { return r === 1 ? tr("Normale") : dec(String(r).replace(".", ",")) + "×"; }
  function _savedSpeed() {
    let r = 1;
    try { r = parseFloat(localStorage.getItem("cv_player_speed") || "1"); } catch (_) {}
    return SPEEDS.includes(r) ? r : 1;
  }
  function _applySpeed(r, silent) {
    if (!silent && window.CvVideoRooms?.blockPlayback()) return;
    if (!SPEEDS.includes(r)) r = 1;
    try { video.defaultPlaybackRate = r; video.playbackRate = r; } catch (_) {}
    if (!silent) { try { localStorage.setItem("cv_player_speed", String(r)); } catch (_) {} }
    if (setBtn) setBtn.classList.toggle("is-on", r !== 1);
    _renderPanelIf("speed");
    if (!silent) window.CvVideoRooms?.changed(roomPlayback({ rate: r }));
  }
  function _stepSpeed(dir) {
    if (_liveUrl) return;
    const cur = video.playbackRate || 1;
    let i = SPEEDS.indexOf(cur); if (i < 0) i = 2;
    i = Math.max(0, Math.min(SPEEDS.length - 1, i + dir));
    _applySpeed(SPEEDS[i]);
    _osd("speed", tr("Vitesse {v}", { v: _speedLabel(SPEEDS[i]).toLowerCase() }));
  }
  // La vitesse retombe à 1 à chaque nouveau flux : on la ré-applique.
  video.addEventListener("loadedmetadata", () => {
    const want = video.defaultPlaybackRate || 1;
    if (video.playbackRate !== want) { try { video.playbackRate = want; } catch (_) {} }
  });

  /* ── Format de l'image (mémorisé) ──────────────────────────────────────
     « Ajusté » (défaut) garde l'image entière avec, selon le format source,
     des bandes noires ; « Rempli » et « Étiré » couvrent tout l'écran (demande :
     plus de bordures noires) en rognant ou en déformant l'image. S'applique
     aussi à l'image figée (.plx-freeze) pour qu'un changement de flux ne
     « saute » pas d'un format à l'autre. */
  const FIT_OPTS = [
    { id: "contain", label: "Ajusté", sub: "Image entière, bandes noires possibles" },
    { id: "cover", label: "Rempli", sub: "Écran rempli, bords de l'image rognés" },
    { id: "fill", label: "Étiré", sub: "Écran rempli, image déformée" },
  ];
  function _savedFit() {
    let f = _titlePref.fit;
    if (!f) { try { f = localStorage.getItem("cv_player_fit") || "contain"; } catch (_) {} }
    return FIT_OPTS.some(o => o.id === f) ? f : "contain";
  }
  function _fitLabel(id) { return tr((FIT_OPTS.find(o => o.id === (id || _savedFit())) || FIT_OPTS[0]).label); }
  function _applyFit(id, silent) {
    if (!FIT_OPTS.some(o => o.id === id)) id = "contain";
    overlay.dataset.fit = id;
    _layoutSubs();
    if (!silent && _titlePrefKey) _rememberTitle({ fit: id });
    else if (!silent) { try { localStorage.setItem("cv_player_fit", id); } catch (_) {} }
    _renderPanelIf("fit");
  }
  function _pageFit() {
    const cur = _savedFit();
    return '<div class="plx-list plx-list--opts">' + FIT_OPTS.map(o =>
      _radio({ label: o.label, sub: o.sub, on: o.id === cur, attrs: ` data-fit="${o.id}" data-k="t${o.id}"` })).join("") + '</div><div class="plx-auto"><span class="plx-auto__label">' + tr("Ambiance latérale") + '</span><div class="plx-seg" role="group" aria-label="' + esc(tr("Ambiance latérale")) + '">' + [['on','Immersive'],['off','Bandes noires']].map(([v,l]) => `<button type="button" class="plx-seg__btn${(window.CvAmbient?.enabled() !== false) === (v === 'on') ? ' is-active' : ''}" aria-pressed="${(window.CvAmbient?.enabled() !== false) === (v === 'on')}" data-ambient="${v}">${tr(l)}</button>`).join('') + '</div></div><p class="plx-hint">' + tr("Les bandes à gauche et à droite reprennent les couleurs floutées de la vidéo. L’image centrale reste intacte.") + '</p>';
  }
  function _pageSpeed() {
    const cur = video.playbackRate || 1;
    return '<div class="plx-list plx-list--opts">' + SPEEDS.map(r => _radio({ label: _speedLabel(r), on: r === cur, attrs: ` data-speed="${r}" data-k="v${r}"` })).join("") + "</div>";
  }

  /* ── Minuterie de veille ───────────────────────────────────────────── */
  const SLEEP_OPTS = [
    { id: "episode", label: "Fin de l'épisode" }, { id: "15", label: "15 minutes" }, { id: "30", label: "30 minutes" },
    { id: "60", label: "1 heure" }, { id: "120", label: "2 heures" },
  ];
  let _sleepMode = null, _sleepTimer = null, _sleepEndTime = 0, _sleepItv = null;
  function _sleepValue() {
    if (!_sleepMode) return tr("Désactivée");
    if (_sleepMode === "episode") return _episodeCtx ? tr("Fin de l'épisode") : tr("Fin du film");
    const rem = Math.max(0, _sleepEndTime - Date.now());
    const m = Math.floor(rem / 60000), s = Math.floor((rem % 60000) / 1000);
    return m > 0 ? `${m} min` : `${s} s`;
  }
  function _pageSleep() {
    let h = "";
    if (_sleepMode && _sleepMode !== "episode") {
      const total = parseInt(_sleepMode, 10) * 60000, rem = Math.max(0, _sleepEndTime - Date.now());
      const m = Math.floor(rem / 60000), s = Math.floor((rem % 60000) / 1000);
      h += `<div class="plx-sleep"><div class="plx-sleep__row"><span class="plx-sleep__time">${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}</span>` +
        `<span class="plx-sleep__lbl">${tr("avant la pause")}</span></div><div class="plx-sleep__bar"><div class="plx-sleep__fill" style="transform:scaleX(${(rem / total).toFixed(3)})"></div></div></div>`;
    }
    h += '<div class="plx-list plx-list--opts">';
    SLEEP_OPTS.forEach(o => {
      const label = o.id === "episode" && !_episodeCtx ? "Fin du film" : o.label;
      h += _radio({ label, on: _sleepMode === o.id, attrs: ` data-sleep="${o.id}" data-k="z${o.id}"` });
    });
    if (_sleepMode) h += `<button type="button" class="plx-opt plx-opt--danger" data-sleep="cancel" data-k="zoff"><span class="plx-opt__label">${tr("Désactiver la minuterie")}</span></button>`;
    h += "</div>";
    return h;
  }
  function _handleSleepOpt(id) {
    if (id === "cancel" || _sleepMode === id) { _clearSleep(); _closePanels(); _osd("sleep", tr("Minuterie désactivée")); return; }
    _clearSleep(true);
    _sleepMode = id;
    if (id !== "episode") {
      const ms = parseInt(id, 10) * 60000;
      _sleepEndTime = Date.now() + ms;
      _sleepTimer = setTimeout(() => {
        saveProgress();
        engine.pause();
        _sleepMode = null; _sleepEndTime = 0;
        clearInterval(_sleepItv);
        _updateSleepIndicator();
        _showSleepDone();
      }, ms);
      _sleepItv = setInterval(() => { _updateSleepIndicator(); _renderPanelIf("sleep"); }, 1000);
    }
    _updateSleepIndicator();
    _closePanels();
    const o = SLEEP_OPTS.find(x => x.id === id);
    _osd("sleep", id === "episode" ? (_episodeCtx ? tr("Pause à la fin de l'épisode") : tr("Pause à la fin du film")) : tr("Pause dans {t}", { t: o ? tr(o.label) : "" }));
  }
  function _clearSleep(silent) {
    clearTimeout(_sleepTimer); clearInterval(_sleepItv);
    _sleepTimer = null; _sleepItv = null; _sleepEndTime = 0; _sleepMode = null;
    if (!silent) _updateSleepIndicator();
  }
  function _updateSleepIndicator() { if (setBtn) setBtn.classList.toggle("has-dot", !!_sleepMode); }

  /* ── Chapitres ─────────────────────────────────────────────────────── */
  function _pageChapters() {
    const cur = _chapterAt(_ct());
    return '<div class="plx-list">' + _chapters.map((c, i) => {
      const thumb = _filePath ? esc(frameUrl(_filePath, c.start, 240)) : "";
      const hasEnd = c.end > c.start;
      const range = hasEnd ? `${fmt(c.start)} – ${fmt(c.end)}` : fmt(c.start);
      const len = hasEnd ? ` · ${_chapLen(c.end - c.start)}` : "";
      return `<button type="button" class="plx-chap${i === cur ? " is-active" : ""}" role="menuitemradio" aria-checked="${i === cur}" data-chap="${i}" data-k="c${i}">` +
        `<span class="plx-chap__thumb">${thumb ? `<img loading="lazy" src="${thumb}" alt="" onerror="this.remove()">` : ""}<span class="plx-chap__n">${i + 1}</span></span>` +
        `<span class="plx-chap__info"><span class="plx-chap__t">${esc(_chapName(i))}</span><span class="plx-chap__time">${range}${len}</span></span></button>`;
    }).join("") + "</div>";
  }

  /* ── Infos de lecture (en direct, toutes les secondes) ─────────────── */
  function _modeShort() {
    const m = engine.mode, inf = engine.info();
    if (m === "direct") return "Direct";
    if (m === "hls" || m === "hls-native") return _directUrl ? "Clip · HLS" : "HLS";
    if (m === "progressive") return inf.compat ? "Compatible" : inf.videoCopy ? "Vidéo d’origine" : (inf.quality === "4k" ? "4K continu" : "Continu");
    if (m === "url") return "Direct";
    if (m === "live") return "En direct";
    return "";
  }
  function _codecName(c) {
    const s = String(c || "").toLowerCase();
    if (!s) return "";
    if (/^avc|^h264/.test(s)) return "H.264";
    if (/^hvc|^hev|^hevc|^h265/.test(s)) return "HEVC";
    if (/^av01|^av1/.test(s)) return "AV1";
    if (/^vp09|^vp9/.test(s)) return "VP9";
    if (/^mp4a\.40\.(2|5|29)|^aac/.test(s)) return "AAC";
    if (/^ac-?3/.test(s)) return "AC-3";
    if (/^ec-?3|^eac3/.test(s)) return "E-AC-3";
    if (/opus/.test(s)) return "Opus";
    if (/dts/.test(s)) return "DTS";
    if (/truehd/.test(s)) return "TrueHD";
    if (/flac/.test(s)) return "FLAC";
    if (/mp3|^mp4a\.6b|^mp4a\.40\.34/.test(s)) return "MP3";
    return c;
  }
  function _pageInfo() {
    const s = engine.stats();
    const rows = [];
    const add = (k, v, cls) => { if (v) rows.push(`<div class="plx-info__row${cls ? " " + cls : ""}"><span class="plx-info__k">${esc(tr(k))}</span><span class="plx-info__v">${esc(v)}</span></div>`); };
    const sect = t => rows.push(`<div class="plx-info__sect">${esc(t)}</div>`);
    const modeTxt = tr({
      direct: "Direct · fichier original",
      hls: (_directUrl ? "Clip converti · HLS" : "HLS · segments préparés par le serveur"),
      "hls-native": "HLS du navigateur",
      progressive: s.compat ? "Compatible · H.264 de base (secours)" : s.videoCopy ? "Vidéo d’origine · flux continu" : (s.quality === "4k" ? "4K · flux continu" : "Flux continu"),
      url: "Clip · lecture directe",
      live: "TV en direct",
    }[s.mode] || "—");
    sect(cvI18n.isEn ? "Playback" : "Lecture");
    add("Mode", modeTxt);
    add("Moteur", s.engine);
    if (s.fellBack && s.fellBack.length) add("Secours", s.fellBack.map(m => ({ direct: "direct", hls: "HLS", "hls-native": "HLS", progressive: tr("continu"), url: "direct" }[m] || m)).join(" → ") + " → " + tr(_modeShort()));
    sect(tr("Image"));
    const range = v => ({ hdr: "HDR", hdr10: "HDR10", pq: "PQ", hlg: "HLG", sdr: "SDR", dolby_vision: "Dolby Vision" })[v] || tr("HDR indéterminé");
    if (s.source && s.source.width) add("Fichier source", `${s.source.width} × ${s.source.height} · ${range(s.source.range)}`);
    const delivery = s.delivery || {};
    const servedSize = delivery.width ? `${delivery.width} × ${delivery.height}` : s.width ? `${s.width} × ${s.height}` : delivery.height ? tr("{n} lignes", { n: delivery.height }) : tr("Définition indéterminée");
    add(delivery.planned ? "Flux reçu · HDR prévu" : "Flux reçu", `${servedSize} · ${range(delivery.range)}`);
    if (s.width) add("Image décodée", `${s.width} × ${s.height}`);
    if (_check?.frame_rate) add("Cadence source", tr("{n} i/s", { n: _check.frame_rate.toLocaleString(cvI18n.loc("fr-CA"), { maximumFractionDigits: 3 }) }));
    const rect = video.getBoundingClientRect();
    if (rect.width && rect.height) {
      const fit = overlay.dataset.fit, scale = s.width && s.height && fit === "contain" ? Math.min(rect.width / s.width, rect.height / s.height) : 0;
      const width = scale ? s.width * scale : rect.width;
      const height = scale ? s.height * scale : rect.height;
      add("Zone affichée", tr("{w} × {h} px CSS", { w: Math.round(width), h: Math.round(height) }));
    }
    const hdrScreen = window.matchMedia?.("(video-dynamic-range: high)").matches || window.matchMedia?.("(dynamic-range: high)").matches;
    add("Sortie écran", hdrScreen ? tr("Compatibilité HDR signalée · sortie HDR indéterminée") : tr("Sortie HDR indéterminée"));
    const vc = _codecName(s.codecs.video) || ((s.mode === "direct" || s.videoCopy) && s.source ? _codecName(s.source.vcodec) : "");
    add("Codec", vc + (s.codecs.video && vc !== s.codecs.video ? ` (${s.codecs.video})` : ""));
    if (s.frames) add("Images perdues", tr("{a} sur {b}", { a: s.dropped, b: s.frames.toLocaleString(cvI18n.loc("fr-FR")) }) + (s.frames > 0 ? ` (${withUnit(dec((s.dropped / s.frames * 100).toFixed(2).replace(".", ",")), "%")})` : ""), s.dropped / Math.max(1, s.frames) > 0.02 ? "is-warn" : "");
    sect(tr("Son"));
    const a = _audioList.find(t => t.index === _activeAudio) || _audioList.find(t => t.default || t.selected);
    if (a) add("Piste", _niceTrackLabel(a.label || ""));
    const ac = _codecName(s.codecs.audio) || (s.mode === "direct" && s.source ? _codecName(s.source.acodec) : "");
    add("Codec", ac + (s.source && s.source.acodec && s.mode !== "direct" && _codecName(s.source.acodec) !== ac ? ` (source ${_codecName(s.source.acodec)})` : ""));
    const sub = _subList.find(x => _subUrl(x) === _activeSub);
    add("Sous-titres", sub ? _niceTrackLabel(sub.label || sub.name || tr("Activés")) : tr("Désactivés"));
    sect(tr("Réseau"));
    add("Débit vidéo", mbps(s.bitrate));
    add("Réseau estimé", mbps(s.bandwidth));
    add("Tampon devant", s.buffer > 0 ? `${Math.round(s.buffer)} s` : "0 s", s.buffer < 3 && !_isPaused() ? "is-warn" : "");
    add("Vitesse", _speedLabel(video.playbackRate || 1));
    return `<div class="plx-info">${rows.join("")}</div>`;
  }

  /* ── Lire sur un autre appareil (hub /api/devices, si un appareil est en ligne) ── */
  let _devList = [], _devTimer = 0, _devPanelTimer = 0, _deviceTransfer = false;
  async function _refreshDevices() {
    try {
      const r = await API.get("/api/devices");
      const me = window.Devices?.deviceId;
      _devList = me ? ((r && r.devices) || []).filter(d => d?.online && d.handoff && d.is_self && d.device !== me) : [];
    } catch (_) { _devList = []; }
    _updateCastBtn();
    _renderPanelIf("cast");
    _renderPanelIf("home");
    if (_page === "cast" && !_devPanelTimer) _devPanelTimer = setInterval(() => { if (_page === "cast") _refreshDevices(); else { clearInterval(_devPanelTimer); _devPanelTimer = 0; } }, 4000);
  }
  function _checkDevices() {
    _devList = [];
    _updateCastBtn();
    clearInterval(_devTimer); _devTimer = 0;
    if (!_filePath || (_episodeCtx && _episodeCtx.isChannel)) return;
    _refreshDevices();
    _devTimer = setInterval(() => { if (_isOpen && !document.hidden) _refreshDevices(); }, 30000);
  }
  function _updateCastBtn() { if (castBtn) castBtn.hidden = !(_filePath && _devList.length && !(_episodeCtx && _episodeCtx.isChannel)); }
  function _pageCast() {
    if (!_devList.length) return '<p class="plx-hint plx-hint--big">' + tr("Aucun autre appareil en ligne.") + '<br>' + tr("Ouvre CinéVault sur ta TV ou ton téléphone pour le voir apparaître ici.") + '</p>';
    return '<div class="plx-list">' + _devList.map(d => `<button type="button" class="plx-item" data-cast="${esc(d.device)}" data-k="d${esc(d.device)}">` +
      `<span class="plx-item__icon">${d.kind === "tv" ? IC.tv : IC.phone}</span><span class="plx-item__label">${esc(d.name)}</span>` +
      `<span class="plx-item__value">${esc(d.now ? (typeof d.now === "string" ? d.now : (d.now.title || tr("En lecture"))) : tr("Prêt"))}</span></button>`).join("") + "</div>" +
      '<p class="plx-hint">' + tr("Le minutage, les pistes et la pause suivent le transfert.") + '</p>';
  }
  async function _castTo(dev) {
    if (_deviceTransfer || !_filePath || _episodeCtx?.isChannel || !window.Devices?.handoff) return;
    if (window.CvVideoRooms?.following()) { _osd("info", tr("Quitte le salon avant de transférer la lecture")); return; }
    const sub = _subList.find(track => _subUrl(track) === _activeSub);
    const subtitle = window.Devices.subtitleKey(sub);
    if (_activeSub !== null && !subtitle) {
      _osd("info", tr("Le sous-titre importé sur cet appareil ne peut pas être transféré."));
      return;
    }
    _deviceTransfer = true;
    const session = _session;
    const current = () => _isOpen && session === _session;
    const state = {kind: _episodeCtx ? "episode" : "movie", file_path: _filePath,
      position: _ct(), duration: _dur(), playing: !_isPaused() && !_ended,
      audio: _activeAudio, subtitle};
    _osd("cast", tr("Préparation sur {name}…", { name: dev.name }));
    try {
      await window.Devices.handoff(dev, state, current, () => engine.pause(),
        () => { if (current() && state.playing) engine.play(); });
      if (current()) {
        close();
        if (typeof toast === "function") toast(tr("Lecture transférée sur {name}", { name: dev.name }));
      }
    } catch (_) {
      if (current()) _osd("info", tr("Transfert vers {name} indisponible", { name: dev.name }));
    } finally { _deviceTransfer = false; }
  }

  function prepareHandoff({media, session: state, ttl}) {
    if (_isOpen || !media?.file_path || !state) return null;
    if (state.kind !== "movie" && state.kind !== "episode") return null;
    const episode = state.kind === "episode";
    const details = episode ? API.seriesDetail(media.show_key).catch(() => null) : null;
    const context = episode ? {showKey: media.show_key, showName: media.series_title,
      currentIndex: 0, episodes: [media], detailsPending: details} : null;
    const transfer = {...state, subtitleReady: !state.subtitle, audioReady: state.audio == null};
    if (!open(media.file_path, media.title, state.position, context, null, null, transfer)) return null;
    const session = _session;
    const current = () => _isOpen && _session === session;
    const deadline = performance.now() + Math.max(1, ttl - 3) * 1000;
    return {
      ready: (async () => {
        while (current() && performance.now() < deadline && !engine.fatalInfo && !transfer.subtitleMissing && !transfer.audioMissing) {
          if (!_prestart && video.readyState >= 2 && !video.seeking && transfer.subtitleReady && transfer.audioReady &&
              Math.abs(_ct() - state.position) < 1.1) return true;
          await new Promise(resolve => setTimeout(resolve, 100));
        }
        return false;
      })(),
      cancel: () => { if (current()) close(); },
      commit: () => { if (current() && state.playing) engine.play(); },
    };
  }

  /* ── Panneau « Épisodes » : cartes immersives ─────────────────────── */
  let _epsOpen = false;
  const episodePanel = window.CvEpisodes && epsEl ? CvEpisodes.create({
    element: epsEl, image: (path,size) => API.imageUrl(path,size),
    nextIndex: _nextIdx,
    progress: paths => API.progressBatch ? API.progressBatch(paths) : Promise.resolve({}),
    clock: () => ({position:_ct(),duration:_dur(),paused:_isPaused()}),
    pick: index => {
      if(index === _episodeCtx?.currentIndex){ _setEpsOpen(false); if(_ended)_seekTo(0); if(_isPaused())engine.play(); }
      else _playEpisodeByIdx(index,false);
    },
  }) : null;
  function _setEpsOpen(open) {
    const was = _epsOpen;
    _epsOpen = !!open && !!_episodeCtx && !!episodePanel;
    if(!epsEl)return;
    if(_epsOpen){
      if(_page)_closePanels();
      episodePanel.open(_episodeCtx);
      epsEl.hidden=false;
      epsEl.classList.remove("is-anim");void epsEl.offsetWidth;epsEl.classList.add("is-anim");
      if(epListBtn){epListBtn.classList.add("is-on");epListBtn.setAttribute("aria-expanded","true");}
      overlay.classList.add("has-panel");showControls();
      if(_lastInputKeyboard||isTv())requestAnimationFrame(()=>focusEl(episodePanel.focusTarget(),true));
    }else{
      episodePanel?.close();epsEl.hidden=true;
      if(epListBtn){epListBtn.classList.remove("is-on");epListBtn.setAttribute("aria-expanded","false");}
      overlay.classList.toggle("has-panel",!!_page);
      if(was&&epsEl.contains(document.activeElement)&&epListBtn&&!epListBtn.hidden)focusEl(epListBtn,true);
      if(was)showControls();
    }
  }
  if(epListBtn)epListBtn.addEventListener("click",e=>{e.stopPropagation();_setEpsOpen(!_epsOpen);});
  if(epsClose)epsClose.addEventListener("click",e=>{e.stopPropagation();_setEpsOpen(false);});

  /* ═════════════════════════════════════════════════════════════════════
     SOUS-TITRES (CvSubs v4)
     ═════════════════════════════════════════════════════════════════════ */
  window.addEventListener("cv:subs", () => {
    _applySubStyle();
    _subLastText = "#";
    _updateSubOverlay();
    if (_page === "appearance") _refreshSubControls();
  });
  function _syncSubMotion(paused) {
    if (window.CvSubs && subTxt) CvSubs.syncAnimations(subTxt, { time:_ct() - _subDelay, rate:video.playbackRate, paused:paused ?? (video.paused || _isPaused() || _busy.on || video.seeking) });
  }
  /* Répliques affichées (timeupdate + rendez-vous précis au début / à la fin de la
     prochaine réplique : les sous-titres tombent pile sur la voix). Position ABSOLUE. */
  function _stopSubFrames() {
    if (_subFrame && video.cancelVideoFrameCallback) video.cancelVideoFrameCallback(_subFrame);
    _subFrame = 0; _subNextEdge = Infinity; _subClock = -1;
  }
  function _startSubFrames() {
    if (_subFrame || !video.requestVideoFrameCallback || !_isOpen || !_subCues?.length || video.paused || _isPaused()) return;
    _subFrame = video.requestVideoFrameCallback(() => {
      _subFrame = 0;
      if (!_isOpen || !_subCues?.length || video.paused || _isPaused()) return;
      const ct = _ct() - _subDelay;
      if (ct >= _subNextEdge || ct < _subClock - .04) _updateSubOverlay();
      _subClock = ct;
      _startSubFrames();
    });
  }
  function _updateSubOverlay() {
    clearTimeout(_subTimer); _subTimer = 0;
    if (!_subCues || !subTxt) return;
    const ct = _ct() - _subDelay;
    const active = [];
    let edge = Infinity;
    for (const c of _subCues) {
      if (c.start > ct) { edge = Math.min(edge, c.start); break; }
      if (ct < c.end) { active.push(c); edge = Math.min(edge, c.end); }
    }
    _subClock = ct; _subNextEdge = edge;
    const key = active.map(c => c.id).join(",");
    if (key !== _subLastText) {
      _subLastText = key;
      const shown = window.CvSubs ? CvSubs.render(subTxt, active, CvSubs.get(), {time:ct}) : false;
      subTxt.style.display = shown ? "block" : "none";
    }
    _syncSubMotion();
    if (_page === "appearance") _paintSubPreview(_subS());
    if (!_isPaused() && !video.paused && isFinite(edge)) {
      const ms = (edge - ct) * 1000 / (video.playbackRate || 1);
      if (ms > 0 && ms < 2500) _subTimer = setTimeout(_updateSubOverlay, Math.max(8, ms + 4));
    }
    _startSubFrames();
  }
  function _nudgeSubDelay(d) {
    _applySubDelay(d === 0 ? 0 : _subDelay + d);
    _osd("subs", tr("Sous-titres : {d}", { d: _fmtSubDelay() }));
  }
  function _applySubDelay(value) {
    _subDelay = Math.max(-30, Math.min(30, Math.round(value * 10) / 10));
    _rememberTitle({ delay: _subDelay });
    _subLastText = "#";
    _updateSubOverlay();
    if (_page === "av") _renderPanel();
    _refreshSubDelay();
  }
  function _refreshSubDelay() {
    if (_page !== "appearance") return;
    panelBody.querySelectorAll('[data-sub-delay-value]').forEach(el => { el.textContent = _fmtSubDelay(); });
    panelBody.querySelectorAll('[data-sub-sync]').forEach(el => {
      if (el !== document.activeElement) el.value = _subDelay;
      if (el.type === 'range') el.style.setProperty('--p',String((Number(el.value)-Number(el.min))/(Number(el.max)-Number(el.min))));
    });
  }
  function _fmtSubDelay() {
    return _subDelay === 0 ? tr("synchronisés") : `${_subDelay > 0 ? "+" : "−"}${dec(Math.abs(_subDelay).toFixed(1).replace(".", ","))} s`;
  }
  function _readAutoMode() {
    try { const m = localStorage.getItem("cv_auto_subs3"); if (m === "off" || m === "smart" || m === "always") return m; } catch (_) {}
    return "off";
  }
  function _saveAutoMode(m) {
    _autoMode = m;
    try {
      localStorage.setItem("cv_auto_subs3", m);
      localStorage.setItem("cv_auto_subs2", m);
      localStorage.setItem("cv_auto_subs", m === "always" ? "1" : "0");
    } catch (_) {}
  }
  function _setAutoMode(m) {
    _saveAutoMode(m);
    if (_activeSub === null && _subList.length && _autoMode !== "off") {
      if (_titlePref.sub === false) _rememberTitle({ sub: null });
      if (_autoMode === "always") {
        const best = _pickBestSub();
        if (best) { _applyingTrackPref = true; _selectSub(best); _applyingTrackPref = false; }
      } else _applySerSubsOrAuto();
    }
  }
  function _autoSubsWhenReady() {
    if (!_subsReady || !_audioReady || _autoSubsDone) return;
    _autoSubsDone = true;
    clearTimeout(_autoSubsWait);
    if (_handoff) {
      if (_handoff.subtitle) {
        const track = _subList.find(item => window.Devices?.subtitleKey(item) === _handoff.subtitle);
        if (!track) { _handoff.subtitleMissing = true; return; }
        _applyingTrackPref = true;
        _selectSub(_subUrl(track));
        _applyingTrackPref = false;
      }
      _handoff.subtitleReady = true;
    } else _applySerSubsOrAuto();
  }
  function _trackLang(label) {
    const l = String(label || "");
    if (/fran|french|\bvf[fiq]?\b|\bfr\b|\bfre\b|\bfra\b/i.test(l)) return "fr";
    if (/english|anglais|\beng?\b/i.test(l)) return "en";
    return "";
  }
  function _audioLangNow() {
    const a = _audioList.find(t => t.index === _activeAudio) || _audioList.find(t => t.default || t.selected) || _audioList[0];
    return a ? (_trackLang(a.label) || _trackLang(a.language || a.lang || "")) : "";
  }
  function _fileLangHint(fp) {
    const n = String(fp || "").split(/[\\/]/).pop();
    if (/(^|[^a-z])(vostfr|vost|subfrench|vo)([^a-z]|$)/i.test(n)) return "vo";
    if (/(^|[^a-z])(multi|vff|vfq|vfi|vf2?|truefrench|french)([^a-z]|$)/i.test(n)) return "fr";
    return "";
  }
  // URL d'une piste (jeton inclus, C1) — sert aussi de clé de sélection (`_activeSub`).
  function _subUrl(s) {
    if (!s) return "";
    if (s.live || s.local) return s.key;
    return s.url ? API.withTk(s.url) : API.subtitleUrl(s.path);
  }
  function _subIdentity(track) {
    if (!track) return "";
    if (track.path) return String(track.path);
    try {
      const url = new URL(track.url, location.origin);
      for (const key of ["tk", "token", "t"]) url.searchParams.delete(key);
      return url.pathname + url.search;
    } catch (_) { return ""; }
  }
  function _subLabel(s) { return String((s && (s.label || s.name)) || ""); }
  function _isSdhSub(s) { return /\bsdh\b|malentendant|\bsourds?\b|hearing|\bcc\b/i.test(_subLabel(s)); }
  function _isForcedSub(s) { return !!(s && s.forced) || /forc/i.test(_subLabel(s)); }
  function _pickBestSub() {
    const p = _subS(), want = p.lang || "fr";
    const isWhisper = s => !!s.whisper || /whisper/i.test(_subLabel(s));
    const real = _subList.filter(s => !s.ai);
    const full = real.filter(s => !_isForcedSub(s));
    let cands = want === "any" ? full : full.filter(s => _trackLang(_subLabel(s)) === want || (want === "fr" && isWhisper(s)));
    if (!cands.length) cands = full.length ? full : real.slice();
    if (!cands.length && _autoMode === "always") cands = _subList.filter(s => s.ai);
    if (cands.length > 1) {
      const sdh = p.sdh || "auto";
      const pref = cands.filter(s => sdh === "prefer" ? _isSdhSub(s) : !_isSdhSub(s));
      if (pref.length) cands = pref;
    }
    return cands[0] ? _subUrl(cands[0]) : null;
  }
  // « Passages en langue étrangère » : piste FORCÉE dans ta langue quand l'audio l'est aussi.
  function _pickForcedSub() {
    const want = _subS().lang || "fr";
    const f = _subList.filter(s => !s.ai && _isForcedSub(s)).find(s => want === "any" || _trackLang(_subLabel(s)) === want);
    if (!f) return null;
    const a = _audioList.find(t => t.index === _activeAudio) || _audioList.find(t => t.default || t.selected) || _audioList[0];
    const al = a ? _trackLang(a.label) : "";
    if (al && want !== "any" && al !== want) return null;
    return _subUrl(f);
  }
  /* Libellé AFFICHÉ d'une piste : langue répétée retirée, « forcé » devient un badge. */
  const LANG_SYN = [
    ["français", "francais", "french", "fre", "fra", "vf", "vff", "vfq", "vfi"], ["english", "anglais", "eng"],
    ["español", "espanol", "spanish", "espagnol", "spa", "castellano"], ["deutsch", "german", "allemand", "ger", "deu"],
    ["italiano", "italian", "italien", "ita"], ["português", "portugues", "portuguese", "portugais", "por"],
    ["japanese", "japonais", "jpn", "日本語"], ["korean", "coréen", "coreen", "kor", "한국어"],
    ["chinese", "chinois", "chi", "zho", "中文"], ["russian", "russe", "rus", "русский"],
  ];
  function _langGroup(w) {
    const k = String(w || "").toLowerCase();
    for (let i = 0; i < LANG_SYN.length; i++) if (LANG_SYN[i].includes(k)) return i;
    return -1;
  }
  function _niceTrackLabel(raw) {
    let s = String(raw || "").replace(/\(\s*(?:forced|forcés?|forces?)\s*\)?/gi, " ").replace(/\(\s*\)/g, " ");
    if ((s.match(/\(/g) || []).length !== (s.match(/\)/g) || []).length) s = s.replace(/[()]/g, " ");
    const seen = new Set();
    const segs = s.split(/\s*·\s*/).map(seg => seg.split(/\s+/).filter(w => {
      if (!w) return false;
      const g = _langGroup(w.replace(/[^\p{L}]/gu, ""));
      if (g < 0) return true;
      if (seen.has(g)) return false;
      seen.add(g); return true;
    }).join(" ")).filter(Boolean);
    return segs.join(" · ").trim() || String(raw || "").trim();
  }
  function _subBadges(s) {
    const lbl = _niceTrackLabel(s.label || s.name || "");
    const b = [];
    if (s.ai && !/\bIA\b/.test(lbl)) b.push("IA");
    if (/\bvf\b|\bfr\b|french/i.test(lbl) && !/fran[cç]ais/i.test(lbl)) b.push("FR");
    if ((s.forced || /forc/i.test(s.label || s.name || "")) && !/forc/i.test(lbl)) b.push("Forcés");
    if (s.whisper && !/whisper/i.test(lbl)) b.push("Whisper");
    return b.map(x => `<span class="plx-tag">${esc(tr(x))}</span>`).join("");
  }
  function _audioBadges(t) {
    const lbl = String(t.label || "");
    const ch = Number(t.channels) || 0;
    return ch >= 6 && !/5\.1|7\.1/.test(lbl) ? `<span class="plx-tag">${ch >= 8 ? "7.1" : "5.1"}</span>` : "";
  }
  async function _selectSub(url) {
    if (String(url).startsWith("live:")) { _selectLiveSub(url, false); return; }
    if (!_applyingTrackPref) _returnSubs = false;
    _activeSub = url;
    const s = _subList.find(x => _subUrl(x) === url);
    if (s && !s.local) {
      _rememberTitle({ sub: { key: _subIdentity(s), label: _subLabel(s) } });
      _saveSerTrack("sub", _subLabel(s));
    }
    _subCues = null;
    _subLastText = "#";
    _stopSubFrames();
    if (window.CvSubs) CvSubs.voice.stop();
    if (subBtn) subBtn.classList.add("is-on");
    if (subTxt) { if (window.CvSubs) CvSubs.clear(subTxt); else subTxt.textContent = ""; subTxt.style.display = "none"; }
    const session = _session;
    const same = () => session === _session && _activeSub === url;
    const show = text => {
      _subCues = window.CvSubs ? CvSubs.prepare(CvSubs.parse(text), { previous: _subCues }) : [];
      if (subOvl) { _applySubStyle(); subOvl.classList.remove("hidden"); }
      _updateSubOverlay();
    };
    if (s?.local) {
      show(s.text);
      return;
    }
    try {
      // Piste INTÉGRÉE pas encore extraite : 202 + répliques déjà prêtes (X-Subtitle-Upto),
      // affichées au fil de l'eau jusqu'à la piste complète (200).
      let resp = null, shownUpto = -1;
      const t0 = Date.now();
      const sel = _subList.find(x => _subUrl(x) === url);
      const fetchUrl = sel && sel.ai ? url + (url.indexOf("?") >= 0 ? "&" : "?") + "t=" + Math.floor(_ct()) : url;
      if (sel && sel.ai) _osd("subs", tr("Sous-titres IA : génération à partir d’ici…"));
      for (;;) {
        resp = await fetch(fetchUrl, { headers: API._headers() });
        if (!same()) return;
        if (resp.status !== 202) break;
        const upto = parseFloat(resp.headers.get("X-Subtitle-Upto") || "0") || 0;
        if (upto > shownUpto) {
          const partial = await resp.text();
          if (!same()) return;
          if (upto > 0) show(partial);
          if (shownUpto < 0) _osd("subs", upto > 0 ? tr("Sous-titres : le reste arrive…") : tr("Extraction des sous-titres… (la première fois, cela peut prendre quelques minutes)"));
          shownUpto = upto;
        }
        if (Date.now() - t0 > 20 * 60 * 1000) break;
        const ra = Math.min(15, Math.max(2, parseInt(resp.headers.get("Retry-After") || "3", 10) || 3));
        await new Promise(r => setTimeout(r, ra * 1000));
        if (!same()) return;
      }
      if (!resp.ok || resp.status === 202) {
        if (shownUpto > 0) return;
        throw new Error(`HTTP ${resp.status}`);
      }
      const text = await resp.text();
      if (!same()) return;
      show(text);
      if (_subCues.length === 0) _osd("subs", tr("Aucun sous-titre dans ce fichier"));
      else if (shownUpto >= 0) _osd("subs", tr("Sous-titres prêts"));
    } catch (_) {
      if (!same()) return;
      _subCues = [];
      _osd("subs", tr("Sous-titres indisponibles"));
    }
    _renderPanelIf("av");
  }

  async function _loadLocalSubtitle(file) {
    if (!file || !_isOpen || _liveUrl || !window.CvSubs) return;
    if (!/\.(srt|vtt)$/i.test(file.name) || file.size > 5 * 1024 * 1024) {
      _osd("subs", tr("Choisis un fichier SRT ou VTT de 5 Mo maximum"));
      return;
    }
    const session = _session, sequence = ++_localSubSeq;
    try {
      const bytes = new Uint8Array(await file.arrayBuffer());
      if (session !== _session || sequence !== _localSubSeq) return;
      let content;
      if (bytes[0] === 0xff && bytes[1] === 0xfe) content = new TextDecoder("utf-16le").decode(bytes);
      else if (bytes[0] === 0xfe && bytes[1] === 0xff) content = new TextDecoder("utf-16be").decode(bytes);
      else {
        try { content = new TextDecoder("utf-8", { fatal: true }).decode(bytes); }
        catch (_) { content = new TextDecoder("windows-1252").decode(bytes); }
      }
      if (!CvSubs.parse(content).some(cue => cue.end > cue.start)) {
        _osd("subs", tr("Aucune réplique valide dans ce fichier"));
        return;
      }
      _localSub = { key: "local-sub:" + sequence, local: true, label: file.name, text: content };
      _subList = [..._subList.filter(track => !track.local), _localSub];
      _selectSub(_localSub.key);
      _renderPanelIf("av");
      _osd("subs", tr("Sous-titres locaux chargés"));
    } catch (_) { if (session === _session) _osd("subs", tr("Impossible de lire ces sous-titres")); }
  }
  overlay.addEventListener("dragover", e => {
    if (!_isOpen || _liveUrl || !Array.from(e.dataTransfer?.types || []).includes("Files")) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = "copy";
    overlay.classList.add("is-sub-drop");
  });
  overlay.addEventListener("dragleave", e => {
    if (!overlay.contains(e.relatedTarget)) overlay.classList.remove("is-sub-drop");
  });
  overlay.addEventListener("drop", e => {
    overlay.classList.remove("is-sub-drop");
    if (!_isOpen || _liveUrl || !e.dataTransfer?.files.length) return;
    e.preventDefault();
    _loadLocalSubtitle(e.dataTransfer.files[0]);
  });
  function _disableSub(user) {
    if (_liveUrl) {
      try { localStorage.setItem(LIVE_SUBS_KEY, "0"); } catch (_) {}
      const h = engine.hls;
      if (h && h.subtitleTrack !== -1) { try { h.subtitleTrack = -1; } catch (_) {} }
      _liveWantKey = null;
    }
    _returnSubs = false;
    _activeSub = null;
    if (user) {
      _rememberTitle({ sub: false });
      _saveSerTrack("sub", "__off__");
    }
    _subCues = null;
    clearTimeout(_subTimer); _subTimer = 0;
    _stopSubFrames();
    if (subBtn) subBtn.classList.remove("is-on");
    if (subOvl) subOvl.classList.add("hidden");
    if (subTxt) { if (window.CvSubs) { CvSubs.clear(subTxt); CvSubs.voice.stop(); } subTxt.textContent = ""; subTxt.style.display = "none"; }
  }
  function _clearTrack() {
    _subCues = null;
    _subLastText = "";
    clearTimeout(_subTimer); _subTimer = 0;
    _stopSubFrames();
    if (window.CvSubs) { CvSubs.clear(subTxt); CvSubs.voice.stop(); }
    if (subOvl) subOvl.classList.add("hidden");
    if (subTxt) { subTxt.textContent = ""; subTxt.style.display = "none"; }
    if (subBtn) subBtn.classList.remove("is-on");
    Array.from(video.querySelectorAll("track")).forEach(t => t.remove());
  }
  // C : sous-titres oui / non (dernière piste de la série, sinon la meilleure).
  function _toggleSubs() {
    if (_activeSub !== null) { _disableSub(true); _osd("subs", tr("Sous-titres désactivés")); return; }
    if (!_subList.length) { _osd("subs", tr("Aucun sous-titre")); return; }
    let pick = null;
    if (_episodeCtx && _episodeCtx.showKey) {
      let lbl = null; try { lbl = localStorage.getItem("cv_ser_sub_" + _episodeCtx.showKey); } catch (_) {}
      if (lbl && lbl !== "__off__") {
        const s = _subList.find(x => (x.label || x.name || "").toLowerCase().trim() === lbl.toLowerCase().trim());
        if (s) pick = _subUrl(s);
      }
    }
    if (!pick) pick = _pickBestSub();
    if (!pick) return;
    _selectSub(pick);
    const s = _subList.find(x => _subUrl(x) === pick);
    _osd("subs", tr("Sous-titres : {d}", { d: (s && _niceTrackLabel(s.label || s.name)) || tr("activés") }));
  }

  /* ── Mémoire des pistes par SÉRIE (audio + sous-titres) ─────────────── */
  function _saveSerTrack(kind, value) {
    if (_applyingTrackPref) return;
    if (!_episodeCtx || !_episodeCtx.showKey || _episodeCtx.isChannel) return;
    try { localStorage.setItem("cv_ser_" + kind + "_" + _episodeCtx.showKey, value); } catch (_) {}
  }
  function _serAudioWanted() {
    if (_titlePref.audio != null) return true;
    if (!_episodeCtx || !_episodeCtx.showKey || _episodeCtx.isChannel) return false;
    try { return !!localStorage.getItem("cv_ser_aud_" + _episodeCtx.showKey); } catch (_) { return false; }
  }
  function _serAudioTrack() {
    const saved = _titlePref.audio;
    if (saved != null) {
      if (saved === "default") return null;
      const tracks = _audioList.filter(t => t.label === saved.label && t.lang === saved.lang);
      const track = tracks.find(t => t.index === saved.index) || (tracks.length === 1 ? tracks[0] : null);
      return track && !track.default && !track.selected ? track : null;
    }
    if (!_episodeCtx || !_episodeCtx.showKey || _audioList.length < 2) return null;
    let lbl; try { lbl = localStorage.getItem("cv_ser_aud_" + _episodeCtx.showKey); } catch (_) {}
    if (!lbl) return null;
    const want = lbl.toLowerCase().trim();
    const t = _audioList.find(x => (x.label || "").toLowerCase().trim() === want)
           || _audioList.find(x => { const l = (x.label || "").toLowerCase(); return l && (l.includes(want) || want.includes(l)); });
    if (!t) return null;
    // Piste par défaut : rien à forcer (lecture directe possible).
    const def = _audioList.find(x => x.default || x.selected);
    return def && def.index === t.index ? null : t;
  }
  function _applySerSubsOrAuto() {
    if (_activeSub !== null) return;
    if (_titlePref.sub === false) return;
    if (_titlePref.sub) {
      const saved = _titlePref.sub;
      const named = _subList.filter(s => _subLabel(s) === saved.label);
      const track = _subList.find(s => saved.key && _subIdentity(s) === saved.key) || (named.length === 1 ? named[0] : null);
      if (track) {
        _applyingTrackPref = true; _selectSub(_subUrl(track)); _applyingTrackPref = false;
        return;
      }
    }
    if (_episodeCtx && _episodeCtx.showKey) {
      let lbl; try { lbl = localStorage.getItem("cv_ser_sub_" + _episodeCtx.showKey); } catch (_) {}
      if (lbl === "__off__") return;
      if (lbl && _subList.length) {
        const want = lbl.toLowerCase().trim();
        const s = _subList.find(x => ((x.label || x.name || "").toLowerCase().trim()) === want)
               || _subList.find(x => { const l = (x.label || x.name || "").toLowerCase(); return l && (l.includes(want) || want.includes(l)); });
        if (s) { _applyingTrackPref = true; _selectSub(_subUrl(s)); _applyingTrackPref = false; return; }
      }
    }
    if (_autoMode === "always" && _subList.length) { const b = _pickBestSub(); if (b) { _applyingTrackPref = true; _selectSub(b); _applyingTrackPref = false; } return; }
    if (_autoMode === "smart" && _subList.length) {
      const want = _subS().lang || "fr";
      const al = _audioLangNow();
      const hint = _fileLangHint(_filePath);
      const foreign = want !== "any" && (al ? al !== want : hint === "vo" ? true : hint === "fr" ? want !== "fr" : false);
      if (foreign) {
        const full = _subList.filter(x => !x.ai && !_isForcedSub(x));
        const mine = full.find(x => _trackLang(_subLabel(x)) === want || (want === "fr" && (x.whisper || /whisper/i.test(_subLabel(x)))));
        if (mine) {
          _applyingTrackPref = true; _selectSub(_subUrl(mine)); _applyingTrackPref = false;
          _osd("subs", want === "fr" ? tr("Sous-titres activés : la vidéo n’est pas en français") : tr("Sous-titres activés : la vidéo n’est pas en anglais"));
          return;
        }
        const other = full.find(x => !al || _trackLang(_subLabel(x)) !== al) || full[0];
        if (other) {
          _applyingTrackPref = true; _selectSub(_subUrl(other)); _applyingTrackPref = false;
          _osd("subs", tr("Sous-titres activés (pas de piste dans ta langue)"));
          return;
        }
      }
    }
    // « Jamais » = rien d'automatique, pas même les passages en langue étrangère.
    if (_autoMode !== "off" && _subS().forced === "on" && _subList.length) {
      const f = _pickForcedSub();
      if (f) { _applyingTrackPref = true; _selectSub(f); _applyingTrackPref = false; }
    }
  }
  function _selectAudio(idx) {
    const before = _activeAudio;
    _activeAudio = idx;
    _startupAudioPending = false;
    const t = _audioList.find(x => x.index === idx);
    const useDefault = idx == null || t?.default || t?.selected;
    if (t || idx == null) _rememberTitle({ audio: useDefault ? "default" : { index: idx, label: t.label, lang: t.lang } });
    _saveSerTrack("aud", t ? (t.label || ("Piste " + (idx + 1))) : ("Piste " + ((idx || 0) + 1)));
    if (before !== idx && !(before == null && useDefault)) engine.setAudio(useDefault ? null : idx);
    _osd("info", tr("Audio : {track}", { track: t ? _niceTrackLabel(t.label || "") : tr("piste {n}", { n: (idx || 0) + 1 }) }));
  }

  /* ── Sous-titres de la TV EN DIRECT ─────────────────────────────────────
     Détectés dans le flux (pistes WebVTT de la playlist, sous-titres codés CEA-608/708),
     même panneau et même rendu que les films ; choix retenu (cv_live_subs). */
  const LIVE_SUBS_KEY = "cv_live_subs";
  let _liveCueSeq = 0, _liveSeen = new Set(), _liveCaps = {}, _liveSubPicked = false, _liveWantKey = null;
  function _liveLangName(code) {
    const c = String(code || "").toLowerCase().slice(0, 2);
    return tr(({ fr: "Français", en: "Anglais", es: "Espagnol", de: "Allemand", it: "Italien", pt: "Portugais", ar: "Arabe",
              nl: "Néerlandais", ru: "Russe", ja: "Japonais", ko: "Coréen", zh: "Chinois" })[c] || "");
  }
  function _liveSubsReset() {
    _liveCueSeq = 0; _liveSeen = new Set(); _liveCaps = {}; _liveSubPicked = false; _liveWantKey = null;
    if (_activeSub && String(_activeSub).startsWith("live:")) {
      _liveWantKey = _activeSub;          // même chaîne rechargée : remise dès qu'elle réapparaît
      _activeSub = null; _subCues = null;
      if (subBtn) subBtn.classList.remove("is-on");
      _clearTrack();
    }
    if (_liveUrl) { _subList = []; _renderPanelIf("av"); }
  }
  function _liveTracksFound(found) {
    const hls = engine.hls;
    if (!_liveUrl || !hls) return;
    const list = _subList.filter(s => s.live === "cc");
    (hls.subtitleTracks || []).forEach((t, i) => {
      const lang = t.lang || "";
      const name = t.name && !/^(subs?|subtitles?|\d+)$/i.test(t.name) ? t.name : (_liveLangName(lang) || tr("Sous-titres"));
      list.push({ live: "sub", key: "live:sub:" + i, hlsIndex: i, lang,
                  label: name + (_liveLangName(lang) && !name.includes(_liveLangName(lang)) ? " · " + _liveLangName(lang) : ""),
                  forced: !!t.forced, def: !!t.default, ai: t.groupId === "cvcc" || /\(IA\)/.test(t.name || "") });
    });
    (found || []).forEach(t => {
      if (!t || t.kind !== "captions" || !t._id || list.some(s => s.key === "live:cc:" + t._id)) return;
      const media = t.closedCaptions || {};
      const lang = media.lang || "";
      const name = media.name && !/^(cc\d?|captions?)$/i.test(media.name) ? media.name : (_liveLangName(lang) || tr("Sous-titres codés"));
      list.push({ live: "cc", key: "live:cc:" + t._id, id: t._id, lang, label: name + " · CC", def: !!t.default });
    });
    list.sort((a, b) => (a.live === b.live ? 0 : a.live === "sub" ? -1 : 1));
    const changed = list.map(s => s.key).join("|") !== _subList.map(s => s.key).join("|");
    _subList = list;
    if (changed) { _renderPanelIf("av"); _renderPanelIf("home"); }
    _liveAutoPick();
  }
  function _liveAutoPick() {
    if (_liveSubPicked || _activeSub !== null || !_subList.length) return;
    if (_liveWantKey && _subList.some(s => s.key === _liveWantKey)) { _liveSubPicked = true; _selectLiveSub(_liveWantKey, false); return; }
    let pref = null;
    try { pref = localStorage.getItem(LIVE_SUBS_KEY); } catch (_) {}
    if (pref === "0" || (pref !== "1" && _autoMode !== "always")) {
      if (!_liveSubPicked) { _liveSubPicked = true; _osd("subs", tr("Sous-titres disponibles sur cette chaîne")); }
      return;
    }
    const want = _subS().lang || "fr";
    const full = _subList.filter(s => !s.forced && !s.ai);
    const pool = full.length ? full : _subList;
    const pick = (want !== "any" && pool.find(s => (s.lang || "").slice(0, 2) === want)) || pool.find(s => s.def) || pool[0];
    if (!pick) return;
    _liveSubPicked = true;
    _selectLiveSub(pick.key, true);
  }
  function _liveCuesParsed(d) {
    if (!d || !Array.isArray(d.cues) || !d.cues.length || !_liveUrl) return;
    const batch = [];
    d.cues.forEach(c => {
      const raw = String((c && c.text) || "").replace(/\{\\[^}]*\}/g, "").replace(/\r\n?/g, "\n").trim();
      const start = Number(c && c.startTime), end = Number(c && c.endTime);
      if (!raw || !(end > start)) return;
      const k = d.type + "|" + d.track + "|" + start.toFixed(2) + "|" + end.toFixed(2) + "|" + raw;
      if (_liveSeen.has(k)) return;
      if (_liveSeen.size > 3000) _liveSeen = new Set();
      _liveSeen.add(k);
      batch.push({ start, end, raw, text: raw });
    });
    if (!batch.length || !window.CvSubs) return;
    CvSubs.prepare(batch, { capsOK: d.type === "captions" ? false : undefined });
    batch.forEach(c => { c.id = "L" + (++_liveCueSeq); });
    let key;
    if (d.type === "captions") {
      key = "live:cc:" + d.track;
      const arr = (_liveCaps[d.track] = (_liveCaps[d.track] || []).concat(batch));
      if (arr.length > 400) arr.splice(0, arr.length - 300);
      if (!_subList.some(s => s.key === key)) _liveTracksFound([{ kind: "captions", _id: d.track, closedCaptions: null }]);
    } else {
      const cur = _subList.find(s => s.key === _activeSub);
      key = cur && cur.live === "sub" ? cur.key : null;
    }
    if (!key || key !== _activeSub) return;
    const nowT = video.currentTime || 0;
    let cues = (_subCues || []).filter(c => c.end > nowT - 30).concat(batch);
    cues.sort((a, b) => a.start - b.start);
    if (cues.length > 300) cues = cues.slice(-300);
    _subCues = cues;
    _updateSubOverlay();
  }
  function _selectLiveSub(key, auto) {
    const s = _subList.find(x => x.key === key);
    if (!s) return;
    _activeSub = key;
    _subLastText = "#";
    if (subBtn) subBtn.classList.add("is-on");
    if (!auto) { try { localStorage.setItem(LIVE_SUBS_KEY, "1"); } catch (_) {} }
    if (subTxt) { if (window.CvSubs) CvSubs.clear(subTxt); subTxt.style.display = "none"; }
    const hls = engine.hls;
    if (s.live === "sub") {
      _subCues = [];
      if (hls) { try { hls.subtitleDisplay = false; hls.subtitleTrack = s.hlsIndex; } catch (_) {} }
    } else {
      if (hls && hls.subtitleTrack !== -1) { try { hls.subtitleTrack = -1; } catch (_) {} }
      const nowT = video.currentTime || 0;
      _subCues = (_liveCaps[s.id] || []).filter(c => c.end > nowT - 30).slice();
    }
    if (subOvl) { _applySubStyle(); subOvl.classList.remove("hidden"); }
    _updateSubOverlay();
    if (auto) _osd("subs", tr("Sous-titres : {d}", { d: _niceTrackLabel(s.label) }));
    _renderPanelIf("av");
  }

  /* ═════════════════════════════════════════════════════════════════════
     OSD : pastille centrale (saut, volume, vitesse, infos)
     ═════════════════════════════════════════════════════════════════════ */
  const OSD_ICONS = { fwd: IC.fwd, back: IC.back, vol: IC.volHi, mute: IC.volOff, speed: IC.speed, subs: IC.cc, sleep: IC.moon,
                      play: IC.play, pause: IC.pause, info: IC.info, jump: IC.jump, cast: IC.cast, offline: IC.offline };
  let _osdT = null;
  function _osd(kind, text, level) {
    if (!osdEl || overlay.classList.contains("minimized") || !_isOpen) return;
    osdEl.innerHTML = `<span class="plx-osd__icon" aria-hidden="true">${OSD_ICONS[kind] || ""}</span><span class="plx-osd__text"></span>` +
      (level != null ? `<span class="plx-osd__level" aria-hidden="true"><span style="transform:scaleX(${Math.max(0, Math.min(1, level)).toFixed(3)})"></span></span>` : "");
    osdEl.querySelector(".plx-osd__text").textContent = text || "";
    osdEl.classList.remove("is-on");
    void osdEl.offsetWidth;
    osdEl.classList.add("is-on");
    clearTimeout(_osdT);
    _osdT = setTimeout(() => osdEl.classList.remove("is-on"), text && text.length > 34 ? 2600 : 1000);
  }

  /* ═════════════════════════════════════════════════════════════════════
     VOLUME (mémorisé), PLEIN ÉCRAN, IMAGE DANS L'IMAGE, MINI-LECTEUR
     ═════════════════════════════════════════════════════════════════════ */
  let _night = null;
  function _nightAvailable() {
    return !_liveUrl && !!(_filePath || _clipId) && typeof video.captureStream === "function" && !!window.AudioContext;
  }
  function _logicalMuted() { return _night?.routed ? _night.muted : video.muted; }
  function _setLogicalMute(value) {
    if (_night?.routed) {
      _night.muted = value;
      _syncVolUI();
    } else video.muted = value;
  }
  function _routeNight(n, track) {
    if (_night !== n) return;
    n.source?.disconnect();
    n.source = null;
    if (n.routed) {
      n.routed = false;
      video.muted = n.muted;
    }
    if (!track || track.muted || track.readyState !== "live" || n.context.state !== "running") return;
    try {
      n.source = n.context.createMediaStreamSource(new MediaStream([track]));
      n.source.connect(n.equalizer);
      n.muted = video.muted;
      n.routed = true;
      _syncVolUI();
      video.muted = true;
    } catch (_) { _stopNight(); }
  }
  function _refreshNight(n = _night) {
    if (!n || _night !== n) return;
    const track = n.capture.getAudioTracks()[0];
    if (n.track !== track) {
      n.trackEvents?.abort();
      n.track = track;
      if (track) {
        n.trackEvents = new AbortController();
        for (const event of ["mute", "unmute", "ended"]) track.addEventListener(event, n.refresh, { signal: n.trackEvents.signal });
      }
    }
    if (!!n.source !== !!(track && !track.muted && track.readyState === "live" && n.context.state === "running") || n.source && n.source.mediaStream.getAudioTracks()[0] !== track) _routeNight(n, track);
  }
  function _stopNight() {
    const n = _night;
    if (!n) return;
    _night = null;
    n.events.abort();
    n.trackEvents?.abort();
    n.source?.disconnect();
    n.capture.getTracks().forEach(track => track.stop());
    if (n.routed) video.muted = n.muted;
    n.context.close().catch(() => {});
    _syncVolUI();
  }
  async function _toggleNight() {
    if (_night) { _stopNight(); _osd("info", tr("Mode soirée désactivé")); }
    else {
      if (!_nightAvailable() || video.readyState < 2) { _osd("info", tr("Mode soirée disponible pendant la lecture")); return; }
      let context;
      try {
        context = new window.AudioContext();
        const capture = video.captureStream(), events = new AbortController();
        const bass = context.createBiquadFilter(), equalizer = context.createBiquadFilter();
        const compressor = context.createDynamicsCompressor(), gain = context.createGain();
        bass.type = "lowshelf"; bass.frequency.value = 180; bass.gain.value = -4;
        equalizer.type = "peaking"; equalizer.frequency.value = 2100; equalizer.Q.value = .7; equalizer.gain.value = 4;
        compressor.threshold.value = -23; compressor.knee.value = 14; compressor.ratio.value = 4;
        compressor.attack.value = .006; compressor.release.value = .24;
        equalizer.connect(bass); bass.connect(compressor); compressor.connect(gain); gain.connect(context.destination);
        gain.gain.value = 0;
        const n = { context, capture, gain, equalizer, events, muted: false, routed: false };
        n.refresh = () => _refreshNight(n);
        _night = n;
        capture.getVideoTracks().forEach(track => track.stop());
        capture.addEventListener("addtrack", e => {
          if (e.track.kind === "video") e.track.stop();
          else n.refresh();
        }, { signal: events.signal });
        capture.addEventListener("removetrack", n.refresh, { signal: events.signal });
        context.addEventListener("statechange", n.refresh, { signal: events.signal });
        await context.resume();
        if (_night !== n) return;
        n.refresh();
        _osd("info", n.routed ? tr("Mode soirée activé") : tr("Mode soirée en attente d’une piste audio"));
      } catch (_) {
        if (_night?.context === context) _stopNight();
        else context?.close().catch(() => {});
        _osd("info", tr("Mode soirée indisponible sur ce lecteur"));
      }
    }
    _renderPanelIf("tools");
    _refocusAfter('[data-player-tool="night"]');
  }
  function _settingsVolume() {
    try {
      const a = window.AppSettings;
      if (!a || a.volume === undefined || a.volume === null || a.volume === "") return null;
      const v = Number(a.volume);
      return isFinite(v) ? Math.max(0, Math.min(100, v)) : null;
    } catch (_) { return null; }
  }
  function _saveVolume() {
    try { localStorage.setItem("cv_player_vol", JSON.stringify({ v: video.volume, m: _logicalMuted(), s: _settingsVolume() })); } catch (_) {}
  }
  function _restoreVolume() {
    let mem = null;
    try { mem = JSON.parse(localStorage.getItem("cv_player_vol") || "null"); } catch (_) {}
    const s = _settingsVolume();
    let fromMem = false;
    if (mem && typeof mem.v === "number") {
      if (s !== null && mem.s !== null && mem.s !== undefined && mem.s !== s) { try { localStorage.removeItem("cv_player_vol"); } catch (_) {} }
      else { video.volume = Math.max(0, Math.min(1, mem.v)); video.muted = !!mem.m; fromMem = true; }
    }
    if (!fromMem && s !== null) { video.volume = s / 100; video.muted = s === 0; }
    _syncVolUI();
  }
  function _syncVolUI() {
    const muted = _logicalMuted();
    const v = muted ? 0 : video.volume;
    if (_night?.routed) _night.gain.gain.value = v;
    if (volSlider) {
      volSlider.value = String(v);
      volSlider.style.setProperty("--vol", (v * 100).toFixed(0) + "%");
      volSlider.setAttribute("aria-valuetext", muted ? tr("Son coupé") : withUnit(Math.round(v * 100), "%"));
    }
    if (muteBtn) {
      muteBtn.setAttribute("aria-label", v === 0 ? tr("Rétablir le son") : tr("Couper le son"));
      muteBtn.innerHTML = v === 0 ? IC.volOff : (v < 0.5 ? IC.volLo : IC.volHi);
    }
  }
  function _setVolume(v, silent) {
    v = Math.max(0, Math.min(1, v));
    video.volume = v;
    _setLogicalMute(v === 0);
    _saveVolume();
    if (!silent) _osd(v === 0 ? "mute" : "vol", v === 0 ? tr("Son coupé") : "Volume " + withUnit(Math.round(v * 100), "%"), v);
  }
  function _toggleMute() {
    const muted = !_logicalMuted();
    if (!muted && video.volume === 0) video.volume = 0.5;
    _setLogicalMute(muted);
    _saveVolume();
    _osd(muted ? "mute" : "vol", muted ? tr("Son coupé") : "Volume " + withUnit(Math.round(video.volume * 100), "%"), muted ? 0 : video.volume);
  }
  video.addEventListener("volumechange", _syncVolUI);
  if (muteBtn) muteBtn.addEventListener("click", e => { e.stopPropagation(); _toggleMute(); });
  if (volSlider) volSlider.addEventListener("input", () => _setVolume(parseFloat(volSlider.value), true));

  function _fsElement() { return document.fullscreenElement || document.webkitFullscreenElement || null; }
  function _toggleFullscreen() {
    if (_fsElement()) {
      const ex = document.exitFullscreen || document.webkitExitFullscreen;
      if (ex) { try { const p = ex.call(document); if (p && p.catch) p.catch(() => {}); } catch (_) {} }
      return;
    }
    const req = overlay.requestFullscreen || overlay.webkitRequestFullscreen;
    if (req) { try { const p = req.call(overlay); if (p && p.catch) p.catch(() => {}); } catch (_) {} return; }
    if (video.webkitEnterFullscreen) { try { video.webkitEnterFullscreen(); } catch (_) {} }   // iPhone
  }
  function _syncFs() {
    const on = !!_fsElement();
    if (fsBtn) {
      fsBtn.innerHTML = on ? IC.fsOut : IC.fsIn;
      fsBtn.setAttribute("aria-label", on ? tr("Quitter le plein écran") : tr("Plein écran"));
      fsBtn.title = (on ? tr("Quitter le plein écran") : tr("Plein écran")) + " (F)";
    }
    overlay.classList.toggle("is-fullscreen", on);
    setTimeout(_layoutSubs, 60);
  }
  document.addEventListener("fullscreenchange", _syncFs);
  document.addEventListener("webkitfullscreenchange", _syncFs);
  if (fsBtn) fsBtn.addEventListener("click", e => { e.stopPropagation(); _toggleFullscreen(); });

  if (pipBtn) {
    if (!document.pictureInPictureEnabled) pipBtn.hidden = true;
    else pipBtn.addEventListener("click", async e => {
      e.stopPropagation();
      try {
        if (document.pictureInPictureElement) await document.exitPictureInPicture();
        else await video.requestPictureInPicture();
      } catch (_) {}
    });
  }
  if (backBtn) backBtn.addEventListener("click", e => { e.stopPropagation(); close(); });

  function minimize() {
    if (window.CvTheater?.output()) return;
    if (overlay.classList.contains("hidden")) return;
    _miniScrubbing = false;
    overlay.classList.add("minimized");
    if (overlay.contains(document.activeElement)) { try { document.activeElement.blur(); } catch (_) {} }
    _closePanels();
    _setEpsOpen(false);
    _hideStill(true);
    document.body.style.overflow = "";
    if (_fsElement()) { const ex = document.exitFullscreen || document.webkitExitFullscreen; try { const p = ex && ex.call(document); if (p && p.catch) p.catch(() => {}); } catch (_) {} }
    _syncMini();
    showControls();
    _kickRaf();
  }
  function expand() {
    _miniScrubbing = false;
    overlay.classList.remove("minimized");
    document.body.style.overflow = "hidden";
    showControls();
    setTimeout(_layoutSubs, 30);
  }
  function _syncMini() {
    if (miniTitle) { miniTitle.textContent = _titleMain || _fullTitle || titleEl.textContent || ""; miniTitle.title = _fullTitle; }
    if (miniSubtitle) { miniSubtitle.textContent = _titleSub || (_liveUrl ? tr('En direct') : ''); miniSubtitle.title = _titleSub; }
    if (miniProgress) miniProgress.hidden = !!_liveUrl;
    _miniRatio();
    _syncMiniNav();
    if (miniPlay) { miniPlay.innerHTML = _isPaused() ? IC.play : IC.pause; miniPlay.setAttribute("aria-label", _isPaused() ? tr("Lecture") : tr("Pause")); }
    _paint();
  }
  function _miniRatio() {
    if (video.videoWidth && video.videoHeight) overlay.style.setProperty('--pl-mini-ratio',String(Math.max(1.2,Math.min(2.4,video.videoWidth/video.videoHeight))));
    _syncMiniSize();
  }
  function _syncMiniNav() {
    for (const [mini, full, icon] of [[miniPrev, prevEpBtn, IC.prev], [miniNext, nextEpBtn, IC.next]]) {
      if (!mini) continue;
      mini.innerHTML = icon; mini.hidden = !full || full.hidden;
      const label = full?.getAttribute("aria-label") || (mini === miniNext ? tr("Suivant") : tr("Précédent"));
      mini.setAttribute("aria-label", label); mini.title = label;
    }
  }
  function _syncMiniSize() {
    if (!overlay.classList.contains("minimized")) return;
    const dp = parseFloat(getComputedStyle(overlay).getPropertyValue("--cv-dp")) || 1;
    const width = overlay.getBoundingClientRect().width / dp;
    overlay.classList.toggle("mini-compact", overlay.getBoundingClientRect().height / dp < 160);
    if (miniSmaller) miniSmaller.disabled = width <= 321;
    if (miniLarger) miniLarger.disabled = _miniWidth >= 760 || width < _miniWidth - 1;
  }
  function _resizeMini(delta) {
    const dp = parseFloat(getComputedStyle(overlay).getPropertyValue("--cv-dp")) || 1;
    _miniWidth = Math.max(320, Math.min(760, overlay.getBoundingClientRect().width / dp + delta));
    overlay.style.setProperty("--pl-mini-width", String(_miniWidth));
    try { localStorage.setItem("plx_mini_width", String(_miniWidth)); } catch (_) {}
    _syncMiniSize(); showControls();
  }
  window.addEventListener("resize", _syncMiniSize);
  ['loadedmetadata','resize'].forEach(event=>video.addEventListener(event,_miniRatio));
  if (miniSeek) {
    miniSeek.addEventListener('click',e=>e.stopPropagation());
    miniSeek.addEventListener('input',()=>{ _miniScrubbing=true; const t=Number(miniSeek.value)/1000*_dur(); if(miniTime)miniTime.textContent=fmt(t); if(miniFill)miniFill.style.transform=`scaleX(${Number(miniSeek.value)/1000})`; });
    miniSeek.addEventListener('change',()=>{ _miniScrubbing=false; if(!_liveUrl && _dur()>0) _seekTo(Number(miniSeek.value)/1000*_dur()); _paint(); });
    miniSeek.addEventListener('blur',()=>{ _miniScrubbing=false; _paint(); });
  }
  if (miniBtn) miniBtn.addEventListener("click", e => { e.stopPropagation(); minimize(); });
  if (miniPlay) miniPlay.addEventListener("click", e => { e.stopPropagation(); _togglePlay(false); });
  if (miniPrev) miniPrev.addEventListener("click", e => { e.stopPropagation(); if (_clipQueue) _clipStep(-1); else _playPrevEpisode(); });
  if (miniNext) miniNext.addEventListener("click", e => { e.stopPropagation(); _videoNext(); });
  if (miniSmaller) miniSmaller.addEventListener("click", e => { e.stopPropagation(); _resizeMini(-80); });
  if (miniLarger) miniLarger.addEventListener("click", e => { e.stopPropagation(); _resizeMini(80); });
  if (miniRoot) miniRoot.addEventListener("focusin", showControls);
  if (miniExpand) miniExpand.addEventListener("click", e => { e.stopPropagation(); expand(); });
  if (miniClose) miniClose.addEventListener("click", e => { e.stopPropagation(); close(); });

  /* ── Touches média du système (Media Session) ─────────────────────────
     Titre et image dans l'écran verrouillé / la surcouche Windows ; à la fermeture, la
     musique reprend ses propres commandes. */
  function _msSetup() {
    if (!("mediaSession" in navigator)) return;
    const ms = navigator.mediaSession;
    const set = (a, h) => { try { ms.setActionHandler(a, h); } catch (_) {} };
    set("play", () => { if (!window.CvVideoRooms?.blockPlayback({ allowResume: true })) engine.play(); });
    set("pause", () => { if (!window.CvVideoRooms?.blockPlayback()) engine.pause(); });
    set("stop", () => close());
    set("seekbackward", _liveUrl ? null : d => _seekBy(-((d && d.seekOffset) || 10)));
    set("seekforward", _liveUrl ? null : d => _seekBy((d && d.seekOffset) || 10));
    set("seekto", _liveUrl ? null : d => { if (d && d.seekTime != null) _seekTo(d.seekTime); });
    set("previoustrack", () => { if (!_clipStep(-1)) _playPrevEpisode(); });
    set("nexttrack", _videoNext);
    try {
      if (typeof MediaMetadata !== "undefined") {
        const art = video.getAttribute("poster");
        ms.metadata = new MediaMetadata({
          title: _titleSub && _episodeCtx && !_episodeCtx.isChannel ? _titleSub : _titleMain,
          artist: _episodeCtx && !_episodeCtx.isChannel ? _titleMain : (_titleSub || "CinéVault"),
          album: "CinéVault",
          artwork: art ? [{ src: new URL(art, location.href).href, sizes: "1280x720", type: "image/jpeg" }] : [],
        });
      }
    } catch (_) {}
    _msState();
  }
  function _msState() {
    if (!("mediaSession" in navigator) || !_isOpen) return;
    try { navigator.mediaSession.playbackState = _isPaused() ? "paused" : "playing"; } catch (_) {}
  }
  function _msRelease() {
    if (!("mediaSession" in navigator)) return;
    try {
      const M = window.Music;
      if (M && typeof M._mediaSessionSetup === "function") M._mediaSessionSetup();
      if (M && M.track && typeof M._updateMediaSession === "function") M._updateMediaSession(M.track);
      else navigator.mediaSession.metadata = null;
      navigator.mediaSession.playbackState = M && M.audio && !M.audio.paused ? "playing" : "none";
    } catch (_) {}
  }

  /* ═════════════════════════════════════════════════════════════════════
     PROGRESSION : sauvegarde (5 s en lecture, à la pause, au départ), resynchro
     ═════════════════════════════════════════════════════════════════════ */
  function saveProgress(overridePos) {
    if (!_filePath) return;
    if (_episodeCtx && _episodeCtx.isChannel) return;     // chaîne : pas dans « Reprendre »
    const dur = Math.floor(_dur());
    if (!(dur > 0)) return;                               // jamais de durée 0
    let pos;
    if (overridePos !== undefined) pos = Math.floor(overridePos);
    else if (_ended) pos = dur;
    else {
      pos = Math.floor(_ct());
      if (!(pos > 0)) return;
      // Reprise demandée mais pas encore atteinte : on n'écrase pas la vraie position.
      if (_resumeGuard > 0 && pos < _resumeGuard - 90) return;
      if (_lastSavedPos >= 0 && Math.abs(pos - _lastSavedPos) < 2) return;
    }
    if (!(pos > 0)) return;
    pos = Math.min(pos, dur);
    _lastSavedPos = pos;
    const extra = { session_id: _playSessionId, playing: !_isPaused() };
    const saveFn = _episodeCtx ? API.saveSeriesProgress.bind(API) : API.saveMovieProgress.bind(API);
    saveFn(_filePath, pos, dur, extra).catch(() => {});
  }
  function startSaveTimer() { stopSaveTimer(); if (_filePath) _saveTimer = setInterval(saveProgress, 5000); }
  function stopSaveTimer() { if (_saveTimer) { clearInterval(_saveTimer); _saveTimer = null; } }
  /* Sauvegarde de SECOURS : onglet fermé, navigateur en arrière-plan, téléphone verrouillé
     (requête keepalive, terminée même si la page disparaît). */
  function _saveOnLeave() {
    if (!_filePath || !_isOpen) return;
    if (_episodeCtx && _episodeCtx.isChannel) return;
    if (!_startedOnce) return;
    const dur = Math.floor(_dur());
    if (!(dur > 0)) return;
    let pos = _ended ? dur : Math.floor(_ct());
    if (!(pos > 0)) return;
    if (!_ended && _resumeGuard > 0 && pos < _resumeGuard - 90) return;
    if (_lastSavedPos >= 0 && Math.abs(pos - _lastSavedPos) < 2) return;
    pos = Math.min(pos, dur);
    _lastSavedPos = pos;
    API.saveProgressBeacon(_filePath, pos, dur, !!_episodeCtx, { session_id: _playSessionId, playing: !_isPaused() });
  }
  /* Retour sur l'onglet, vidéo en pause : un autre appareil a peut-être avancé. */
  async function _syncFromServer() {
    if (window.CvVideoRooms?.following()) return;
    if (!_filePath || !_isOpen || !_isPaused() || _ended) return;
    if (_episodeCtx && _episodeCtx.isChannel) return;
    const fp = _filePath, sess = _session;
    let p = null;
    try { p = await (_episodeCtx ? API.seriesProgress(fp) : API.movieProgress(fp)); } catch (_) { return; }
    if (sess !== _session || fp !== _filePath || !_isPaused() || _ended || !p) return;
    const sp = Number(p.position) || 0, sd = Number(p.duration) || 0;
    if (!(sp > 0)) return;
    const ref = _lastSavedPos >= 0 ? _lastSavedPos : _serverBase;
    if (ref === null || Math.abs(sp - ref) <= 5) return;
    if (Math.abs(sp - _ct()) <= 30) return;
    _lastSavedPos = Math.floor(sp);
    _resumeGuard = 0;
    if (p.finished === true || _isFinishedPos(sp, sd || _dur(), _creditsStartSec())) { _osd("info", tr("Déjà terminé sur un autre appareil")); return; }
    _seekTo(sp);
    _osd("info", tr("Repris à {t} (autre appareil)", { t: fmt(sp) }));
  }
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") _saveOnLeave();
    else { _syncFromServer(); _kickRaf(); }
  });
  window.addEventListener("pagehide", _saveOnLeave);

  /* ── Lecture en cours : barre, segments, carte, sous-titres ────────── */
  let lastTimelineCheck = 0;
  video.addEventListener("timeupdate", () => {
    if (window.CvPlaybackTimeline && _isOpen && performance.now() - lastTimelineCheck >= 5000) {
      lastTimelineCheck = performance.now();
      const stats = engine.stats();
      window.CvPlaybackTimeline.network(null, stats.bandwidth, _ct());
    }
    if (!_isOpen) return;
    if (!_dragging && !_raf) _paint();
    if (!video.seeking && engine.pendingTarget() === null) {
      const t = _ct();
      if (_loopB !== null && !_isPaused() && t >= _loopB) { _seekTo(_loopA); return; }
      if (_returnSubs && t >= _returnSubs.until) _disableSub(false);
    }
    if (!_filePath) { _updateSubOverlay(); return; }
    const ct = _ct(), d = _dur();
    if (!_isPaused() && video.readyState >= 3 && !_busy.on) _startedOnce = true;
    if (!_isPaused() && ct - (_chanAnchor || 0) >= 30) { _chanSkips = 0; _chanAnchor = ct; }
    // Point de reprise atteint → la garde anti-écrasement est levée.
    if (_resumeGuard > 0 && engine.pendingTarget() === null && video.readyState >= 2 && ct >= _resumeGuard - 30) _resumeGuard = 0;
    // Générique inconnu à l'approche de la fin : redemandé UNE fois.
    if (!_creditsRefetched && d > 0 && _creditsStartSec() === 0 && d - ct <= 150) {
      _creditsRefetched = true;
      _refetchSegments(_filePath, !!(_episodeCtx && !_episodeCtx.isChannel));
    }
    if (!_usesVideoQueue() && !_autoAdvShown && !_autoAdvCancelled && !_ended && d > 60 && engine.pendingTarget() === null && ct >= _advTriggerAt(d) && _getNextEp()) _showAutoAdv();
    _updateSkipBtn(ct);
    _updateSubOverlay();
    if (overlay.classList.contains("minimized") && miniFill) _paint();
  });
  video.addEventListener("ratechange", () => { if (_subCues) _updateSubOverlay(); });
  ["seeking", "seeked", "loadeddata", "playing"].forEach(event => video.addEventListener(event, () => {
    if (_isOpen && _subCues) { _subLastText = "#"; _updateSubOverlay(); }
  }));
  if (window.CvSubs) CvSubs.voice.attach(video);

  /* ═════════════════════════════════════════════════════════════════════
     CLAVIER ET TÉLÉCOMMANDE
     ═════════════════════════════════════════════════════════════════════ */
  document.addEventListener("pointerdown", () => { _lastInputKeyboard = false; }, true);
  function _isTypingTarget(t) {
    if (!t || t === document.body || t === document.documentElement) return false;
    const tag = (t.tagName || "").toUpperCase();
    if (tag === "TEXTAREA" || tag === "SELECT") return true;
    if (tag === "INPUT") {
      const ty = String(t.type || "text").toLowerCase();
      return !["range", "checkbox", "radio", "button", "submit", "reset", "color", "file", "image"].includes(ty);
    }
    return !!t.isContentEditable;
  }
  function _visibleFocusables(root, sel) {
    if (!root) return [];
    return [...root.querySelectorAll(sel || "button, [role=slider]")].filter(b =>
      !b.disabled && !b.hidden && b.offsetParent !== null && b.getClientRects().length && getComputedStyle(b).visibility !== "hidden");
  }
  function _navRows() {
    const rows = [
      _visibleFocusables(topEl),
      _visibleFocusables(centerEl),
      _visibleFocusables(bottomEl, "#player-seekbar"),
      _visibleFocusables(bottomEl && bottomEl.querySelector(".plx-row")),
    ];
    if (skipBtn && !skipBtn.classList.contains("hidden")) rows.push([skipBtn].filter(b => b.offsetParent !== null));
    if (overlay.classList.contains("is-still") && stillEl)
      rows.splice(1, 0, _visibleFocusables(stillEl, "button, input"));
    return rows.filter(r => r.length);
  }
  function _nearestX(list, ref) {
    const a = ref.getBoundingClientRect(), cx = a.left + a.width / 2;
    let best = list[0], bd = Infinity;
    list.forEach(b => { const r = b.getBoundingClientRect(); const dd = Math.abs(r.left + r.width / 2 - cx); if (dd < bd) { bd = dd; best = b; } });
    return best;
  }
  function _arrowNav(key, ae) {
    const rows = _navRows();
    const ri = rows.findIndex(r => r.includes(ae));
    if (ri < 0) return false;
    const row = rows[ri], ci = row.indexOf(ae);
    if (key === "ArrowLeft" || key === "ArrowRight") {
      const ni = ci + (key === "ArrowRight" ? 1 : -1);
      if (ni >= 0 && ni < row.length) focusEl(row[ni], true);
      return true;
    }
    const nr = ri + (key === "ArrowDown" ? 1 : -1);
    if (nr >= 0 && nr < rows.length) focusEl(_nearestX(rows[nr], ae), true);
    return true;
  }
  // Flèches dans un calque (panneau, carte, écran de fin, erreur, dialogue) : focus piégé.
  function _layerNav(key, layer, ae) {
    if (layer === epsEl && episodePanel?.navigate(key,ae)) return true;
    const items = _visibleFocusables(layer, "button, select, [data-shortcut], [role=button], [tabindex='0']");
    if (!items.length) return true;
    let i = items.indexOf(ae);
    if (i < 0) { focusEl(items[0], true); return true; }
    const cols = layer.querySelector(".plx-cols");
    if (cols && (key === "ArrowLeft" || key === "ArrowRight")) {
      const colEls = [...cols.querySelectorAll(".plx-col")].filter(c => c.offsetParent !== null);
      const ci = colEls.findIndex(c => c.contains(ae));
      const target = colEls[ci + (key === "ArrowRight" ? 1 : -1)];
      if (target) {
        const cand = _visibleFocusables(target, "button");
        if (cand.length) {
          const y = ae.getBoundingClientRect().top;
          let best = cand[0], bd = Infinity;
          cand.forEach(b => { const d = Math.abs(b.getBoundingClientRect().top - y); if (d < bd) { bd = d; best = b; } });
          focusEl(best, true);
        }
      }
      return true;
    }
    // Rangée de boutons segmentés (Jamais / Si VO / Toujours…) : ←/→ dans la rangée.
    const seg = ae.closest(".plx-seg, .plx-colors, .plx-eps__seasons");
    if (seg && (key === "ArrowLeft" || key === "ArrowRight")) {
      const btns = _visibleFocusables(seg, "button");
      const k = btns.indexOf(ae) + (key === "ArrowRight" ? 1 : -1);
      if (k >= 0 && k < btns.length) focusEl(btns[k], true);
      return true;
    }
    const horiz = layer.matches(".plx-upnext, .plx-end, .plx-error, .plx-dialog");
    const fwd = key === "ArrowDown" || key === "ArrowRight";
    if (!horiz && (key === "ArrowLeft" || key === "ArrowRight")) {
      if (key === "ArrowLeft" && layer === panelEl) { const b = panelBody.querySelector(".plx-panel__back"); if (b) { b.click(); return true; } }
      return true;
    }
    i = Math.max(0, Math.min(items.length - 1, i + (fwd ? 1 : -1)));
    focusEl(items[i], true);
    try { items[i].scrollIntoView({ block: "nearest" }); } catch (_) {}
    return true;
  }

  /* Raccourcis (lecteur plein écran ouvert, hors champ de saisie, sans Ctrl/Alt/Cmd) :
     Espace/K lecture · ←/→ et J/L ±10 s (Maj : 30 s) · ↑/↓ volume (TV : barre / actions)
     · M muet · F plein écran · C sous-titres · G/H synchro · S panneau sous-titres ·
     N/P suivant/précédent · 0-9 position en % · < > vitesse · I infos · Échap : couche
     la plus haute d'abord, puis quitte. Touches média incluses. */
  document.addEventListener("keydown", e => {
    const focusFromKeyboard = _lastInputKeyboard;
    _lastInputKeyboard = true;
    if (!_isOpen || overlay.classList.contains("hidden")) return;
    if (document.querySelector('dialog[open]')) return;
    if (overlay.classList.contains("minimized")) {
      // Le mini-lecteur ne vole pas les raccourcis de la page en arrière-plan.
      if (overlay.contains(e.target)) showControls();
      return;
    }
    if (_isTypingTarget(e.target) || _isTypingTarget(document.activeElement)) return;
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    _lastGestureAt = nowMs(); _autoChain = 0;
    const key = e.key, code = e.keyCode;
    const ae = document.activeElement;
    const inPlayer = !!(ae && ae !== document.body && ae !== overlay && overlay.contains(ae));
    const tv = isTv();
    const done = () => { e.preventDefault(); e.stopImmediatePropagation(); };

    const isBack = key === "Escape" || key === "GoBack" || key === "BrowserBack" || code === 461 || code === 10009 || (tv && key === "Backspace");
    if (isBack) {
      if (!dialogEl.hidden) { _hideDialog(); done(); return; }
      if (_page) { if (_pageStack.length || _page === "appearance") _panelBack(); else _closePanels(); done(); return; }
      if (_epsOpen) { _setEpsOpen(false); done(); return; }
      if (overlay.classList.contains("is-still")) { _pauseDismissed = true; _hideStill(true); showControls(); done(); return; }
      if (tv && overlay.classList.contains("controls-visible") && !_isPaused() && !_endscreenOn && errorEl.hidden) { clearTimeout(_hideTimer); _hideControlsNow(); done(); return; }
      if (key === "Escape" && _fsElement()) return;   // le navigateur quitte d'abord le plein écran
      done();
      close();
      return;
    }

    const layer = inPlayer && ae.closest(".plx-panel, .plx-eps, .plx-upnext, .plx-end, .plx-error, .plx-dialog");
    if (layer && /^Arrow/.test(key)) { done(); _layerNav(key, layer, ae); showControls(); return; }

    // Espace / Entrée sur un bouton du lecteur : action NATIVE du bouton. Si ce focus vient
    // d'un CLIC souris, Espace reste lecture / pause.
    if ((key === " " || key === "Enter") && inPlayer && ae.matches("button, a, [role=button], [tabindex]") && ae !== seekbar) {
      if (focusFromKeyboard || key === "Enter") { e.stopImmediatePropagation(); showControls(); return; }
      done();
      try { ae.blur(); } catch (_) {}
      _togglePlay(true);
      showControls();
      return;
    }
    if ((key === "Enter" || key === "Select") && !inPlayer) {
      done();
      showControls();
      focusEl(playBtn, true);
      return;
    }
    if (/^Arrow(Left|Right|Up|Down)$/.test(key)) {
      const horiz = key === "ArrowLeft" || key === "ArrowRight";
      const onBar = ae === seekbar;
      if (inPlayer && focusFromKeyboard && !onBar && !(horiz && (ae === volSlider || ae === dvrRange))) {
        if (_arrowNav(key, ae)) { done(); showControls(); return; }
      }
      if (horiz) {
        done();
        if (_liveUrl && !_dvrOn) { showControls(); return; }
        _seekBy((key === "ArrowRight" ? 1 : -1) * (e.shiftKey ? 30 : 10));
        showControls();
        return;
      }
      done();
      if (onBar && focusFromKeyboard) { _arrowNav(key, ae); showControls(); return; }
      if (tv) {
        showControls();
        focusEl(key === "ArrowUp" ? (_liveUrl ? playBtn : seekbar) : playBtn, true);
        return;
      }
      _setVolume((_logicalMuted() ? 0 : video.volume) + (key === "ArrowUp" ? 0.05 : -0.05));
      showControls();
      return;
    }
    if (_liveUrl && _dvrOn && (key === "End" || key === "Home")) {
      done();
      if (key === "End") _liveGoLive();
      else { const w = engine.liveWindow(); if (w) engine.seekLiveTo(w.start); }
      showControls();
      return;
    }
    if (ae === seekbar && (key === "Home" || key === "End")) {
      done();
      const d = _dur();
      if (d > 0) _seekTo(key === "Home" ? 0 : d - 1);
      showControls();
      return;
    }
    if (/^[0-9]$/.test(key)) {
      done();
      const d = _dur();
      if (d > 0 && !_liveUrl) { _seekTo(d * parseInt(key, 10) / 10); _osd("jump", withUnit(parseInt(key, 10) * 10, "%")); }
      showControls();
      return;
    }
    const shortcut = _shortcutCombo(e);
    if (shortcut) {
      const action = Object.entries(_shortcutMap()).find(([name, binding]) => name !== "search" && binding === shortcut)?.[0];
      if (action) { done(); PLAYER_SHORTCUTS[action][2](); showControls(); return; }
    }
    switch (key) {
      case " ": case "MediaPlayPause":
        done(); _togglePlay(true); showControls(); break;
      case "MediaPlay": done(); if (_isPaused()) _togglePlay(true); showControls(); break;
      case "MediaPause": case "MediaStop": done(); if (!_isPaused()) _togglePlay(true); showControls(); break;
      case "MediaRewind": done(); PLAYER_SHORTCUTS.back[2](); showControls(); break;
      case "MediaFastForward": done(); PLAYER_SHORTCUTS.forward[2](); showControls(); break;
      case "AudioVolumeMute": done(); _toggleMute(); showControls(); break;
      case "MediaTrackNext": done(); PLAYER_SHORTCUTS.next[2](); break;
      case "MediaTrackPrevious": done(); PLAYER_SHORTCUTS.previous[2](); break;
      case "<": done(); _stepSpeed(-1); showControls(); break;
      case ">": done(); _stepSpeed(1); showControls(); break;
    }
  });
  // Molette sur la barre de volume : ±5 %.
  if (volSlider) volSlider.addEventListener("wheel", e => { e.preventDefault(); _setVolume((_logicalMuted() ? 0 : video.volume) + (e.deltaY < 0 ? 0.05 : -0.05)); }, { passive: false });

  /* ═════════════════════════════════════════════════════════════════════
     FILE DE CLIPS (musique)
     Player.playClips(liste, index, nom) : fin → clip suivant ; ⏮ ⏭ et N / P.
     Élément : { id, title, artist, stream? } (stream absent → /api/music/video/stream/<id>).
     ═════════════════════════════════════════════════════════════════════ */
  let _clipQueue = null;
  function _clipStreamUrl(v) { return v.stream ? API.withTk(v.stream) : API.mvStreamUrl(v.id); }
  function _playClipAt(i) {
    const q = _clipQueue;
    const v = q && q.items[i];
    if (!v) return false;
    const n = q.items.length;
    const mini = overlay.classList.contains("minimized");
    const where = n > 1 ? ` · Clip ${i + 1}/${n}` + (q.name ? ` · ${q.name}` : "") : "";
    open(null, `${v.title || "Clip"} — ${v.artist || ""}${where}`, 0, null, null, _clipStreamUrl(v));
    _clipQueue = Object.assign({}, q, { index: i });
    _updateClipNav();
    if (mini) minimize();
    try { document.dispatchEvent(new CustomEvent("cv:clip-start", { detail: { id: v.id || "", title: v.title || "", artist: v.artist || "", index: i, total: n } })); } catch (_) {}
    return true;
  }
  function queueClips(items, next) {
    const q = _clipQueue;
    const add = (items || []).filter(v => v && (v.id || v.stream));
    if (!q || !_isOpen || !add.length) return false;
    const at = next ? q.index + 1 : q.items.length;
    q.items = q.items.slice(0, at).concat(add, q.items.slice(at));
    _updateClipNav();
    return true;
  }
  function clipQueueInfo() {
    const q = _clipQueue;
    return q && _isOpen ? { index: q.index, total: q.items.length, current: q.items[q.index] || null } : null;
  }
  function _updateClipNav() {
    const q = _clipQueue;
    if (!q) return;
    if (prevEpBtn) prevEpBtn.hidden = !(q.index > 0);
    if (nextEpBtn) nextEpBtn.hidden = !(q.index < q.items.length - 1) && !_hasWaitingVideoQueue();
    _updateNavLabels();
  }
  function _clipStep(d) {
    if (!_clipQueue) return false;
    const i = _clipQueue.index + d;
    if (i < 0 || i >= _clipQueue.items.length) return false;
    return _playClipAt(i);
  }
  function playClips(items, index, name) {
    const list = (items || []).filter(v => v && (v.id || v.stream));
    if (!list.length) return;
    _clipQueue = { items: list, index: 0, name: name || "" };
    _playClipAt(Math.max(0, Math.min(list.length - 1, Number(index) || 0)));
  }

  /* Volume et premières icônes posés dès le chargement de la page. */
  _syncVolUI();
  _syncFs();
  _onPlayState(false);

  function _reportPlayback() {
    const audio = _audioList.find(track => track.index === _activeAudio) || _audioList.find(track => track.default || track.selected);
    const sub = _subList.find(track => _subUrl(track) === _activeSub);
    window.CvPlaybackReport?.open({session_id: _playSessionId, title: _fullTitle || _titleMain,
      position: Number(_ct()) || 0, mode: _modeShort(),
      device: window.cinevaultDesktop ? 'Windows' : isTv() ? 'Web · mode TV' : 'Web',
      audio: audio?.label || audio?.title || String(_activeAudio ?? ''),
      timeline: window.CvPlaybackTimeline?.snapshot(),
      subtitles: sub?.label || sub?.name || ''});
  }

  function activity() {
    if (!_isOpen) return null;
    const youtube=/yt-stream|youtube|application[\\/]downloads/i.test(String(_filePath||_directUrl||""));
    const priv = !!(window.CvLibraries && CvLibraries.isPrivate(_filePath));      // bibliothèque privée : rien n'est annoncé
    const kind = priv ? "private" : youtube ? "youtube" : _episodeCtx ? "episode" : _clipId ? "clip" : _liveUrl ? "live" : "movie";
    const movie = kind === "movie" ? _movie() : null;
    const episode = kind === "episode" ? _episodeCtx.episodes?.[_episodeCtx.currentIndex] : null;
    const poster = movie?.poster_path || (kind === "episode" ? _episodeCtx.poster_path || episode?.still_path : "");
    return { title: priv ? "" : (_fullTitle || _titleMain), kind, poster,
      session_id: kind === "movie" || kind === "episode" ? _playSessionId : "",
      position: Number(_ct()) || 0, duration: Number(_dur()) || 0, active: !_isPaused() && !video.ended };
  }
  function roomPlayback(changes = {}) {
    if (!_isOpen || !_filePath || _episodeCtx?.isChannel || window.CvLibraries?.isPrivate(_filePath)) return null;
    if (!_episodeCtx && !window.CvVideoRooms?.hasMedia(_filePath) && typeof _movieByFp === "function" && !_movieByFp(_filePath)) return null;
    return { kind: _episodeCtx ? "episode" : "movie", file_path: _filePath, position: _ct(),
      playing: !_isPaused() && !_ended, rate: video.playbackRate || 1, ...changes };
  }

  function applyRoomPlayback({ media, target, playing, rate }) {
    if (!_isOpen || _filePath !== media.file_path || _prestart || engine.fatalInfo) return;
    if (video.playbackRate !== rate) _applySpeed(rate, true);
    const duration = _dur();
    const time = duration > 0 ? Math.min(target, duration) : target;
    if (Math.abs(_ct() - time) > (playing ? 1.45 : 0.35)) _seekTo(time, true);
    if (playing && !_ended && _isPaused()) engine.play();
    else if (!playing && !_isPaused()) engine.pause();
  }

  function resumeRoomPlayback() { if (_isOpen && !_prestart && !engine.fatalInfo && _isPaused()) engine.play(); }

  function _theaterArtwork(wide, poster) {
    const isTmdbImage = value => typeof value === "string" && /^\/[A-Za-z0-9_-]{1,160}\.(?:jpe?g|png|webp)$/i.test(value);
    const landscape = wide.find(isTmdbImage);
    if (landscape) return { kind: "wide", ref: landscape };
    const portrait = poster.find(isTmdbImage);
    return portrait ? { kind: "poster", ref: portrait } : null;
  }

  let _theaterMovieDetail = null;
  function theaterMedia() {
    if (!_isOpen || !(_filePath || _directUrl || _liveUrl)) return null;
    const session = _session;
    let title = _titleMain, subtitle = _titleSub, artwork = null;
    if (_episodeCtx && !_episodeCtx.isChannel && _filePath) {
      const { showKey, seriesName, showName, backdrop_path, poster_path } = _episodeCtx;
      const ep = _curEp();
      const episode = ep && String(ep.file_path).toLowerCase() === _filePath.toLowerCase() ? ep : null;
      const series = showKey && window.App?.series?.find(item => item.show_key === showKey);
      title = seriesName || showName || series?.name || series?.show_name || title;
      if (episode) {
        const part = value => /^\d{1,4}$/.test(String(value)) ? Number(value) : null;
        const season = part(episode.season_number), number = part(episode.episode_number);
        const code = season != null && number != null ? tr("S{s} · É{e}", { s: season, e: number }) : "";
        subtitle = [code, episode.title || episode.episode_title].filter(Boolean).join(" · ") || subtitle;
      }
      artwork = _theaterArtwork([episode?.still_path, backdrop_path, series?.backdrop_path], [poster_path, series?.poster_path]);
    } else if (_clipId && /^[A-Za-z0-9_-]{1,192}$/.test(_clipId)) {
      artwork = { kind: "clip", ref: _clipId };
    } else if (_filePath) {
      const movie = typeof _movieByFp === "function" ? _movieByFp(_filePath) : _movie();
      const detail = _theaterMovieDetail?.session === session ? _theaterMovieDetail.data : null;
      artwork = _theaterArtwork([movie?.backdrop_path, detail?.backdrop_path], [movie?.poster_path, detail?.poster_path]);
      title = movie?.title || detail?.title || title;
      if (!artwork && _theaterMovieDetail?.session !== session && typeof API.movieDetail === "function") {
        // Une copie secondaire peut ne pas figurer dans la liste dédupliquée des films.
        const missing = _theaterMovieDetail = { session, data: null };
        API.movieDetail(_filePath).then(data => {
          if (_session === session) missing.data = data;
        }).catch(() => {});
      }
    }
    return { session, title: String(title || "").slice(0, 240), subtitle: String(subtitle || "").slice(0, 320), artwork };
  }

  function theaterSnapshot() {
    if (!_isOpen) return { active: false, session: _session };
    const audio = _audioList.slice(0, 64).map(t => ({
      id: t.index,
      label: _niceTrackLabel(t.label || tr("Piste {n}", { n: +t.index + 1 })),
      selected: _activeAudio === t.index || (_activeAudio === null && !!(t.default || t.selected)),
    }));
    const subtitles = [{ id: -1, label: tr("Désactivés"), selected: _activeSub === null }];
    _subList.slice(0, 63).forEach((track, id) => {
      subtitles.push({ id, label: _niceTrackLabel(track.label || track.name || tr("Piste {n}", { n: id + 1 })),
        selected: _subUrl(track) === _activeSub });
    });
    return {
      active: true,
      session: _session,
      title: _fullTitle || _titleMain,
      live: !!_liveUrl,
      loading: overlay.classList.contains("is-starting") || overlay.classList.contains("is-busy"),
      playing: !_isPaused() && !_ended,
      position: Number(_ct()) || 0,
      duration: Number(_dur()) || 0,
      audio,
      subtitles,
    };
  }

  function theaterCommand(name, detail) {
    if (!_isOpen) return;
    if (name === "play" || name === "pause" || name === "toggle") {
      if (name === "toggle" || (name === "play") === _isPaused()) _togglePlay(false);
      return;
    }
    if (detail?.session !== _session) return;
    if (name === "seek" && !_liveUrl && _dur() > 0 && Number.isFinite(detail.position)) _seekTo(detail.position);
    else if (name === "audio" && _audioList.some(track => track.index === detail.id)) _selectAudio(detail.id);
    else if (name === "subtitle" && detail.id === -1) _selectSub(null);
    else if (name === "subtitle" && Number.isInteger(detail.id) && _subList[detail.id]) _selectSub(_subUrl(_subList[detail.id]));
  }

  document.addEventListener("cv:video-queue-changed", () => {
    if (!_isOpen) return;
    if (_usesVideoQueue() && _autoAdvShown) _resetAutoAdvCard();
    if (nextEpBtn) nextEpBtn.hidden = !_getNextEp() && !(_clipQueue && _clipQueue.index < _clipQueue.items.length - 1) && !_hasWaitingVideoQueue();
    _updateNavLabels();
    _renderPanelIf("home");
    _renderPanelIf("queue");
  });

  return { open, close, minimize, expand, playClips, queueClips, clipQueueInfo, activity,
    roomPlayback, applyRoomPlayback, resumeRoomPlayback, matchesSearchShortcut, prepareHandoff, theaterMedia, theaterSnapshot, theaterCommand };
})();
