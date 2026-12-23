/* ═══════════════════════════════════════════════════════════════════════════
   player-engine.js — MOTEUR du lecteur vidéo web v2 (window.CvEngine)
   Conception : design/LECTEUR_V2.md §2. Aucune interface ici.

   Le moteur décide COMMENT lire et tient la position ABSOLUE dans le fichier :
     direct       /api/stream (fichier brut, plages d'octets) quand le serveur le dit (C2)
     hls          /api/hls via hls.js (MSE) : playlist VOD complète, segments SANS état,
                  PTS absolus → video.currentTime = position du fichier, saut/pause natifs
     hls-native   même playlist lue par le navigateur (iPhone, Safari sans MSE)
     progressive  /api/stream en continu (fMP4), vidéo copiée si possible, conversion
                  sinon ; chaque saut hors tampon relance le flux (décalage C3)
     url          URL brute (clip) ; repli HLS par /api/music/video/hls/<id>
     live         chaîne en direct (hls.js, relais ?proxy=1 au premier blocage)
   Cascade de secours : direct → HLS → compatible pour les modes adaptables.
   Serveur injoignable : resondé toutes les 5 s, la lecture repart seule à son retour.
   Le lecteur (player.js) passe des « hooks » : busy, state, mode, fatal, ended,
   codecs, seeked, switching, fallback, retrying, net, liveReset,
   liveTracks, liveCues.
   ═══════════════════════════════════════════════════════════════════════════ */
(function () {
  "use strict";

  const SEEK_MS = 250;            // sauts hors tampon regroupés (direct / HLS / URL)
  const PROG_SEEK_MS = 400;       // en progressif, chaque saut relance ffmpeg : on regroupe plus
  // Tampon vide sans aucune activité réseau depuis… → relance. Un segment HLS se fabrique
  // à la demande (1 à 6 s, davantage si NVENC est occupé) : on lui laisse le temps.
  const STALL_MS = { direct: 12000, url: 12000, hls: 25000, "hls-native": 25000, progressive: 18000, live: 15000 };
  const START_MS = { hls: 45000, "hls-native": 45000, progressive: 30000 };  // 1er segment : transcodage + file NVENC
  const FATAL_STATUS = { missing: 1, unreadable: 1, forbidden: 1 };
  // Réponse NON JSON avec l'un de ces codes = le relais (cloudflared, box) répond à la place
  // du serveur, qui est donc arrêté ou injoignable : c'est un problème de réseau.
  const PROXY_DOWN = /^(502|503|504|52\d|530)$/;
  const NET_PROBE_MS = 5000;

  const now = () => (window.performance && performance.now) ? performance.now() : Date.now();
  function hasMse() {
    try { return !!(window.Hls && Hls.isSupported && Hls.isSupported()); } catch (_) { return false; }
  }
  function canNativeHls(v) {
    try { return !!(v && v.canPlayType("application/vnd.apple.mpegurl")); } catch (_) { return false; }
  }
  function sourceAboveHd(check) {
    return Number(check?.width) > 1920 || Number(check?.height) > 1080;
  }
  // Statut d'une réponse /api/stream/check (C2) : la garde d'accès répond 401/403 sans `status`.
  function checkStatus(info) {
    if (!info) return "";
    if (info.status) return info.status;
    if (info._http === 401 || info._http === 403) return "forbidden";
    return "";
  }
  // URL sans jeton (affichée dans « Infos de lecture », jamais le jeton de session).
  function safeUrl(u) { return String(u || "").replace(/([?&])tk=[^&]*/g, "$1tk=…"); }

  /* ── Relais de la TV en direct : chaînes déjà passées par le relais (session) ── */
  const LIVE_PROXY_KEY = "cv_live_proxy";
  const liveKey = url => String(url).replace(/[?&]tk=[^&]*/g, "");
  function liveNeedsProxy(url) {
    try { return JSON.parse(sessionStorage.getItem(LIVE_PROXY_KEY) || "[]").includes(liveKey(url)); } catch (_) { return false; }
  }
  function rememberLiveProxy(url) {
    try {
      const k = liveKey(url);
      const a = JSON.parse(sessionStorage.getItem(LIVE_PROXY_KEY) || "[]");
      if (!a.includes(k)) { a.push(k); sessionStorage.setItem(LIVE_PROXY_KEY, JSON.stringify(a.slice(-60))); }
    } catch (_) {}
  }
  const addQ = (u, kv) => u + (u.indexOf("?") >= 0 ? "&" : "?") + kv;

  function create(video, hooks) {
    const H = hooks || {};
    function emit(name, a, b) {
      const f = H[name];
      if (typeof f !== "function") return;
      try { f(a, b); } catch (e) { if (window.console) console.warn("[lecteur] hook " + name, e); }
    }

    const S = {
      gen: 0,               // chaque (re)chargement incrémente : les rappels périmés s'ignorent
      kind: "",             // library | url | live
      mode: "",
      desc: null,           // { path, audio, quality, compat, userCompat, noDirect, noHls, check, clipId, url }
      hls: null,
      url: "",
      offset: 0, tsPreserved: false, calPos: null,   // progressif (C3)
      target: null,         // position visée : départ ou saut pas encore atteint
      startPending: false,  // direct / url / HLS natif : positionnement initial après loadedmetadata
      seekTimer: 0,
      dur: 0,
      want: false,          // l'utilisateur veut que ça joue
      quietUntil: 0,        // rechargement en cours : les « pause » du <video> ne sont pas des gestes
      busy: false, busyReason: "", busySince: 0, slow: false,
      lastActivity: 0, lastCt: -1, progressAt: 0, playingSince: 0,
      recover: 0, netRetry: 0, mediaRetry: 0, premature: 0,
      silent: 0, played: false, // reprises silencieuses (même mode, même qualité) / a déjà joué
      serverErr: 0,         // dernier code 5xx vu pendant la cascade (vraie cause si tout échoue)
      netProbe: false, netProbeAt: 0,   // serveur injoignable : sonde périodique
      storageWait: null,    // indisponibilité temporaire : conserver le mode et la position
      fellBack: [],
      codecs: { video: "", audio: "" },
      outputProbe: null, outputProbePending: null,
      bytes: 0, mediaSec: 0,
      dec0: null,           // octets décodés au départ (débit en lecture directe)
      liveUrl: "", liveProxied: false, liveMediaRecovered: false, liveDvr: false,
      stopped: true,
      fatal: null,
    };
    let tick = 0;

    /* ── Occupation (chargement, saut, tampon vide, changement) ─────────── */
    function setBusy(on, reason) {
      if (on) {
        const r = reason || "load";
        if (!S.busy) { S.busy = true; S.busySince = now(); S.slow = false; }
        S.busyReason = r;
        emit("busy", true, { reason: r, target: S.target, slow: S.slow });
      } else if (S.busy) {
        S.busy = false; S.busyReason = ""; S.slow = false;
        emit("busy", false, {});
      }
    }
    function setWant(v) {
      v = !!v;
      if (S.want === v) return;
      S.want = v;
      emit("state", v);
    }

    /* ── Position absolue ───────────────────────────────────────────────── */
    function off() { return S.mode === "progressive" && !S.tsPreserved ? S.offset : 0; }
    function time() {
      if (S.target !== null) return S.target;
      return (video.currentTime || 0) + off();
    }
    function duration() {
      if (S.dur > 0) return S.dur;
      const d = video.duration;
      return (isFinite(d) && d > 0) ? d + off() : 0;
    }
    function rangeAt(t) {
      const b = video.buffered;
      for (let i = 0; b && i < b.length; i++) {
        if (t >= b.start(i) - 0.6 && t <= b.end(i) + 0.4) return [b.start(i), b.end(i)];
      }
      return null;
    }
    function bufferedEnd() {
      const r = rangeAt(video.currentTime || 0);
      return r ? r[1] + off() : time();
    }
    function relaunchPos() { return S.target !== null ? S.target : time(); }

    /* ── Démontage ───────────────────────────────────────────────────────── */
    // removeAttribute + load() : contrairement à `src = ""`, ça ne déclenche PAS « error »,
    // et l'algorithme de chargement remet `paused` sans évènement « pause ». La fenêtre
    // `quietUntil` couvre les navigateurs qui en émettent quand même une.
    function teardown() {
      S.storageWait = null;
      clearTimeout(S.seekTimer); S.seekTimer = 0;
      S.quietUntil = now() + 600;
      const hls = S.hls;
      S.hls = null;
      if (!video.paused) { try { video.pause(); } catch (_) {} }
      if (hls) { try { hls.destroy(); } catch (_) {} }
      if (video.getAttribute("src")) {
        video.removeAttribute("src");
        try { video.load(); } catch (_) {}
      }
    }

    function play() {
      setWant(true);
      if (S.startPending) return;                  // on attend d'être à la bonne position
      const p = video.play();
      if (p && p.catch) {
        const g = S.gen;
        p.catch(err => {
          if (g !== S.gen) return;
          // Lecture automatique refusée (aucun geste) : état « en pause » lisible, pas d'erreur.
          if (err && err.name === "NotAllowedError") { setWant(false); setBusy(false); }
        });
      }
    }
    function pause() { setWant(false); try { video.pause(); } catch (_) {} }

    /* ── Chargement d'un mode ────────────────────────────────────────────── */
    function begin(mode, pos, reason) {
      const g = ++S.gen;
      teardown();
      S.mode = mode;
      S.fatal = null;
      pos = Math.max(0, Number(pos) || 0);
      S.target = pos > 0 ? pos : null;
      S.startPending = false;
      S.offset = 0; S.tsPreserved = false; S.calPos = null;
      S.codecs = { video: "", audio: "" };
      S.outputProbe = null; S.outputProbePending = null;
      S.dec0 = null;
      S.lastActivity = now(); S.lastCt = -1; S.progressAt = now(); S.playingSince = 0;
      setBusy(true, reason || "start");
      S.quietUntil = now() + 600;
      if (mode === "direct") {
        S.startPending = pos > 0;
        S.url = traced(API.streamUrl(S.desc.path, 0, null, progressiveQuality(), false, { copy: videoCopy() }));
        video.src = S.url;
        video.load();
      } else if (mode === "url" && /\.m3u8(\?|$)/.test(S.desc.url || "") && hasMse() && !canNativeHls(video)) {
        // Enregistrement TV en cours (ou remux raté) : liste HLS lue par hls.js.
        attachHls(g, S.desc.url, pos);
      } else if (mode === "url") {
        S.startPending = pos > 0;
        S.url = S.desc.url;
        video.src = S.url;
        video.load();
      } else if (mode === "hls") {
        attachHls(g, hlsUrl(), pos);
      } else if (mode === "hls-native") {
        S.startPending = pos > 0;
        S.url = hlsUrl();
        video.src = S.url;
        video.load();
      } else if (mode === "progressive") {
        const d = S.desc;
        const q = progressiveQuality();
        S.offset = pos; S.calPos = pos;
        S.url = traced(API.streamUrl(d.path, pos, d.audio, q, !!d.compat, { copy: videoCopy() }));
        video.src = S.url;
        video.load();
        calibrate(g, pos);
      } else if (mode === "live") {
        attachLive(g);
      }
      emit("mode", info());
      if (S.want && mode !== "hls" && mode !== "live") play();
    }

    function serverQuality() {
      const q = S.desc && S.desc.quality;
      return (q === "1080p" || q === "720p" || q === "480p") ? q : "native";
    }
    function sourceRequested() {
      const d = S.desc;
      return S.kind === "library" && !!d && !d.compat && (d.quality === "native" || d.quality === "4k");
    }
    function videoCopy() {
      const check = S.desc?.check;
      return sourceRequested() && !S.desc.noCopy && (check?.mode === "remux" || check?.direct === true);
    }
    function protectsSource() {
      return sourceRequested() && (videoCopy() || S.desc.quality === "4k" || sourceAboveHd(S.desc.check));
    }
    function progressiveQuality() {
      return protectsSource() && (S.desc.quality === "4k" || sourceAboveHd(S.desc.check)) ? "original" : serverQuality();
    }
    function streamOptions(pos) {
      return { t: pos, audio: S.desc.audio, quality: progressiveQuality(), compat: !!S.desc.compat,
        copy: videoCopy(), cv_session: S.desc.session };
    }
    function traced(url) {
      return S.desc?.session ? addQ(url, 'cv_session=' + encodeURIComponent(S.desc.session)) : url;
    }
    function hlsUrl() {
      const d = S.desc;
      let u = d.clipId ? "/api/music/video/hls/" + encodeURIComponent(d.clipId) : "/api/hls?path=" + encodeURIComponent(d.path);
      if (d.audio !== null && d.audio !== undefined) u = addQ(u, "audio=" + d.audio);
      const q = serverQuality();
      if (q !== "native") u = addQ(u, "quality=" + encodeURIComponent(q));
      // hls.js 1.5 ne lit pas le HEVC en MPEG-TS : H.264 ≤ 1080p demandé explicitement.
      u = addQ(u, "hevc=0");
      return API.withTk(traced(u));
    }

    /* ── HLS via hls.js (VOD) ───────────────────────────────────────────── */
    function hlsConfig(pos) {
      const pol = (ttfb, load, tRetry, eRetry, eDelay, eMax) => ({ default: {
        maxTimeToFirstByteMs: ttfb, maxLoadTimeMs: load,
        timeoutRetry: { maxNumRetry: tRetry, retryDelayMs: 0, maxRetryDelayMs: 0 },
        errorRetry: { maxNumRetry: eRetry, retryDelayMs: eDelay, maxRetryDelayMs: eMax },
      } });
      return {
        debug: false,
        enableWorker: true,
        lowLatencyMode: false,
        autoStartLoad: true,
        startPosition: pos > 0 ? pos : -1,
        startFragPrefetch: true,
        // 30 s d'avance (le serveur prépare 3 segments devant), 90 s gardées derrière :
        // reculer d'une minute est instantané.
        maxBufferLength: 30,
        maxMaxBufferLength: 90,
        maxBufferSize: 120 * 1000 * 1000,
        backBufferLength: 90,
        maxBufferHole: 0.5,
        nudgeMaxRetry: 6,
        testBandwidth: false,
        capLevelToPlayerSize: false,
        renderTextTracksNatively: false,
        // Manifeste : 503 « analyse en cours » (durée pas encore connue) → 3 réessais espacés
        // (~10 s), puis le moteur passe au secours compatible plutôt que de faire attendre.
        manifestLoadPolicy: pol(20000, 30000, 1, 3, 2000, 5000),
        playlistLoadPolicy: pol(20000, 30000, 1, 3, 2000, 5000),
        // Segment : fabriqué À LA DEMANDE (1 à 6 s, plus si NVENC est occupé) → 1er octet 35 s.
        fragLoadPolicy: pol(35000, 120000, 3, 4, 1500, 8000),
      };
    }
    function attachHls(g, url, pos) {
      S.url = url;
      const hls = S.hls = new Hls(hlsConfig(pos));
      const E = Hls.Events;
      const mine = () => g === S.gen && S.hls === hls;
      hls.on(E.MANIFEST_PARSED, () => {
        if (!mine()) return;
        S.lastActivity = now();
        if (S.want) play();
      });
      hls.on(E.FRAG_LOADING, () => { if (mine()) S.lastActivity = now(); });
      hls.on(E.FRAG_LOADED, (_e, d) => {
        if (!mine()) return;
        S.lastActivity = now();
        try {
          const f = d && d.frag, st = f && f.stats;
          const bytes = st ? (st.total || st.loaded || 0) : 0;
          if (bytes > 0 && f.duration > 0) { S.bytes += bytes; S.mediaSec += f.duration; }
          if (S.mediaSec > 600) { S.bytes /= 2; S.mediaSec /= 2; }   // moyenne glissante
        } catch (_) {}
      });
      hls.on(E.FRAG_BUFFERED, () => { if (mine()) { S.lastActivity = now(); S.netRetry = 0; } });
      hls.on(E.BUFFER_CODECS, (_e, d) => {
        if (!mine() || !d) return;
        S.codecs = { video: (d.video && (d.video.codec || d.video.levelCodec)) || "", audio: (d.audio && (d.audio.codec || d.audio.levelCodec)) || "" };
        emit("codecs", S.codecs);
      });
      hls.on(E.ERROR, (_e, data) => { if (mine()) onHlsError(hls, g, data); });
      hls.loadSource(url);
      hls.attachMedia(video);
    }
    function onHlsError(hls, g, data) {
      if (!data) return;
      const T = Hls.ErrorTypes;
      if (!data.fatal) {
        if (data.type === T.NETWORK_ERROR) S.lastActivity = now();   // hls.js réessaie lui-même
        return;
      }
      const code = data.response && data.response.code;
      if (data.type === T.NETWORK_ERROR) {
        if (code === 404) { fatal("missing"); return; }
        if (code === 401 || code === 403) { fatal("forbidden"); return; }
        if (code >= 500 || code === 410) { fallback("server-" + code); return; }
        if (typeof navigator !== "undefined" && navigator.onLine === false) { offline(); return; }
        S.netRetry++;
        if (S.netRetry <= 3) {
          setBusy(true, "stall");
          const pos = relaunchPos();
          setTimeout(() => {
            if (g !== S.gen || S.hls !== hls) return;
            try { hls.startLoad(pos); } catch (_) { fallback("network"); }
          }, 1200 * S.netRetry);
          return;
        }
        fallback("network");
        return;
      }
      if (data.type === T.MEDIA_ERROR) {
        S.mediaRetry++;
        if (S.mediaRetry === 1) { try { hls.recoverMediaError(); return; } catch (_) {} }
        if (S.mediaRetry === 2) { try { hls.swapAudioCodec(); hls.recoverMediaError(); return; } catch (_) {} }
        fallback("media");
        return;
      }
      fallback("hls");
    }

    /* ── Progressif : vrai départ du flux (C3) ──────────────────────────── */
    async function calibrate(g, pos) {
      if (!(pos > 0) || !S.desc || !S.desc.path) return;
      let info = null;
      try {
        info = await API.streamCheck(S.desc.path, streamOptions(pos), 4000);
      } catch (_) { return; }
      if (g === S.gen && info?.ok && !info._unsupported) S.outputProbe = info;
      if (g !== S.gen || S.tsPreserved || S.mode !== "progressive" || !info || info._unsupported) return;
      const raw = info.start != null ? info.start : info.stream_start;
      const st = Number(raw);
      if (raw == null || !isFinite(st) || st < 0 || Math.abs(st - pos) > 30) return;
      S.offset = st;
      emit("seeked");
    }

    /* ── TV en direct ───────────────────────────────────────────────────── */
    function attachLive(g) {
      const url = S.liveUrl;
      let src = S.liveProxied ? addQ(url, "proxy=1") : url;
      // cc=1 : la playlist déclare aussi la piste « En direct (IA) » (contrat L2).
      src = addQ(src, 'cc=1');
      if (S.liveDvr) src = addQ(src, 'dvr=1');
      S.url = src;
      S.liveMediaRecovered = false;
      emit("liveReset");
      if (hasMse()) {
        const hls = S.hls = new Hls({
          enableWorker: true,
          // Retour en arrière « décodeur » : fenêtre longue côté serveur, 10 min gardées en
          // mémoire. hls.js ne rattrape pas le direct tout seul (liveMaxLatencyDurationCount
          // reste à Infinity par défaut) : en pause, on reste à sa place.
          ...(S.liveDvr ? {backBufferLength: 600} : {}),
          renderTextTracksNatively: false,
          enableCEA708Captions: true,
          captionsTextTrack1Label: tr("Sous-titres codés"), captionsTextTrack1LanguageCode: "",
          captionsTextTrack2Label: tr("Sous-titres codés 2"), captionsTextTrack2LanguageCode: "",
        });
        const E = Hls.Events;
        const mine = () => g === S.gen && S.hls === hls;
        hls.on(E.MANIFEST_PARSED, () => { if (mine() && S.want) play(); });
        hls.on(E.FRAG_LOADED, () => { if (mine()) S.lastActivity = now(); });
        hls.on(E.FRAG_BUFFERED, () => { if (mine()) S.lastActivity = now(); });
        hls.on(E.BUFFER_CODECS, (_e, d) => {
          if (!mine() || !d) return;
          S.codecs = { video: (d.video && d.video.codec) || "", audio: (d.audio && d.audio.codec) || "" };
          emit("codecs", S.codecs);
        });
        hls.on(E.NON_NATIVE_TEXT_TRACKS_FOUND, (_e, d) => { if (mine()) emit("liveTracks", d && d.tracks); });
        hls.on(E.SUBTITLE_TRACKS_UPDATED, () => { if (mine()) emit("liveTracks", null); });
        hls.on(E.CUES_PARSED, (_e, d) => { if (mine()) emit("liveCues", d); });
        hls.on(E.ERROR, (_e, data) => {
          if (!mine() || !data) return;
          const T = Hls.ErrorTypes;
          // CDN injoignable DEPUIS LE NAVIGATEUR (CORS, contenu mixte : statut 0) → relais
          // tout de suite, sans attendre la fin des réessais de hls.js.
          const blocked = data.type === T.NETWORK_ERROR && (data.fatal || (data.response && data.response.code === 0));
          if (blocked && liveToProxy()) return;
          if (!data.fatal) return;
          if (data.type === T.MEDIA_ERROR && !S.liveMediaRecovered) {
            S.liveMediaRecovered = true;
            try { hls.recoverMediaError(); return; } catch (_) {}
          }
          if (liveToProxy()) return;
          fatal("live", data.details || "");
        });
        hls.loadSource(src);
        hls.attachMedia(video);
      } else {
        video.src = src;
        video.load();
        if (S.want) play();
      }
    }
    // Bascule UNIQUE vers le relais du serveur ; false si on y est déjà.
    function liveToProxy() {
      if (S.kind !== "live" || S.liveProxied) return false;
      S.liveProxied = true;
      rememberLiveProxy(S.liveUrl);
      begin("live", 0, "switch");
      return true;
    }

    function liveBuffer(enabled) {
      if (S.kind !== 'live' || !/\/api\/livetv\/stream\//.test(S.liveUrl)) return false;
      S.liveDvr = enabled;
      try { localStorage.setItem('cv_live_dvr', enabled ? '1' : '0'); } catch (_) {}
      begin('live', 0, 'switch');
      return true;
    }

    /* Fenêtre du direct disponible : début, fin (direct), position, retard (s). */
    function liveWindow() {
      if (S.kind !== 'live' || !video.seekable?.length) return null;
      const last = video.seekable.length - 1;
      const start = video.seekable.start(last), end = video.seekable.end(last);
      if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start) return null;
      const sync = S.hls?.liveSyncPosition;
      const live = Number.isFinite(sync) && sync > start ? Math.min(sync, end) : Math.max(start, end - 6);
      const cur = video.currentTime;
      return { start, end, live, cur, behind: Math.max(0, live - cur), span: live - start };
    }
    function seekLiveTo(t) {
      const w = liveWindow();
      if (!w || !S.liveDvr) return false;
      video.currentTime = Math.min(w.live, Math.max(w.start + 0.5, t));
      return true;
    }
    function seekLive(behind) {
      if (S.kind !== 'live' || !S.liveDvr || !video.seekable?.length) return false;
      const last = video.seekable.length - 1;
      const start = video.seekable.start(last), end = video.seekable.end(last);
      if (!Number.isFinite(end) || end - start < 6) return false;
      const live = S.hls?.liveSyncPosition;
      const target = behind === 0 ? (Number.isFinite(live) ? live : end - 2) : video.currentTime - behind;
      video.currentTime = Math.min(end - 1, Math.max(start + 0.25, target));
      return true;
    }

    /* ── Erreurs, secours en cascade ────────────────────────────────────── */
    function nextMode() {
      const d = S.desc;
      if (S.kind === "url") return (S.mode === "url" && d.clipId && hasMse()) ? "hls" : "";
      if (protectsSource()) return "";
      if (S.mode === "direct") { d.noDirect = true; return hasMse() ? "hls" : (canNativeHls(video) ? "hls-native" : "progressive"); }
      if (S.mode === "hls" || S.mode === "hls-native") { d.noHls = true; d.compat = true; return "progressive"; }
      if (S.mode === "progressive" && !d.compat) { d.compat = true; return "progressive"; }
      return "";
    }
    /* Le serveur refuse NETTEMENT la vidéo d'origine à cette position (422 : copie ou
       résolution d'origine impossibles). Un nouvel essai identique échouerait pareil :
       on descend d'un cran, sans écran d'erreur ni message, et c'est RETENU pour toute
       la lecture (les sauts suivants ne redemandent plus) :
       copie → conversion à la même qualité → mode compatible. */
    function degrade(pos) {
      const d = S.desc;
      if (!d || S.kind !== "library") return false;
      if (!d.noCopy && !d.compat && (videoCopy() || protectsSource())) d.noCopy = true;
      else if (!d.compat) { d.compat = true; d.autoCompat = true; d.quality = d.quality === "4k" ? "native" : d.quality; }
      else return false;
      S.fellBack.push(S.mode);
      S.netRetry = 0; S.mediaRetry = 0; S.recover = 0; S.premature = 0;
      begin(protectsSource() ? "progressive" : preferred(), pos, "seek");
      return true;
    }
    function refusedHere(info) {
      const st = checkStatus(info);
      return st === "copy_unavailable" || st === "quality_unavailable";
    }
    async function fallback(why) {
      const g = S.gen;
      if (S.kind === "live") { if (!liveToProxy()) fatal("live", why); return; }
      // Flux d'origine (copie, 4K) qui casse : d'abord demander au serveur s'il REFUSE
      // cette position. Si oui, inutile de reprendre à l'identique.
      if (S.kind === "library" && S.mode === "progressive" && protectsSource()) {
        const pos = relaunchPos();
        let info = null;
        try { info = await API.streamCheck(S.desc.path, Object.assign(streamOptions(pos), { fresh: true }), 4000); } catch (_) {}
        if (g !== S.gen || S.stopped) return;
        if (refusedHere(info) && degrade(pos)) return;
      }
      // REPRISE SILENCIEUSE : un flux du serveur qui a DÉJÀ joué et qui casse (connexion
      // endormie pendant une pause, reconnexion refusée, serveur un instant occupé) est
      // d'abord recréé tel quel au repère, jusqu'à 3 fois, sans écran ni mode compatible.
      if (S.kind === "library" && S.played && S.silent < 3 &&
          (S.mode === "progressive" || S.mode === "hls" || S.mode === "hls-native")) {
        S.silent++;
        const mode = S.mode, pos = relaunchPos();
        setBusy(true, "stall");
        emit("retrying", { target: pos, silent: true });
        setTimeout(() => {
          if (g !== S.gen || S.stopped) return;
          S.netRetry = 0; S.mediaRetry = 0; S.recover = 0;
          begin(mode, pos, "stall");
        }, 600 * S.silent);
        return;
      }
      if (S.kind === "library") {
        // Diagnostic C2 : la VRAIE cause (fichier absent, disque, accès, serveur injoignable).
        let info = null, st = "";
        try {
          info = await API.streamCheck(S.desc.path, streamOptions(0), 5000);
          if (info && info._unsupported) st = PROXY_DOWN.test(String(info._http)) ? "network" : "";
          else st = checkStatus(info);
        } catch (_) { st = "network"; }
        if (g !== S.gen || S.stopped) return;
        if (FATAL_STATUS[st]) { fatal(st, info && info.reason); return; }
        if (st === "quality_unavailable" || st === "copy_unavailable") {
          if (degrade(relaunchPos())) return;
          fatal("quality_unavailable", info?.reason);
          return;
        }
        if (st === "storage_busy") { waitForStorage(info); return; }
        if (st === "network") {
          // Navigateur hors ligne → on attend le retour du réseau ; serveur injoignable → vraie erreur.
          if (navigator.onLine === false) offline(); else fatal("network");
          return;
        }
      }
      // Erreur 5xx du serveur vue en route (playlist, flux) : si tout échoue, c'est ELLE la
      // vraie cause (conversion ffmpeg), pas « format illisible par le navigateur ».
      const m5 = /^server-(5\d\d)$/.exec(String(why || ""));
      if (m5) S.serverErr = +m5[1];
      const from = S.mode;
      const nm = nextMode();
      if (!nm) {
        if (S.kind === "url") fatal("clip");
        else if (why === "network") fatal("network");
        else if (protectsSource()) fatal("quality_unavailable");
        else if (S.serverErr) fatal("server", String(S.serverErr));
        else fatal("format");
        return;
      }
      S.fellBack.push(from);
      S.netRetry = 0; S.mediaRetry = 0; S.recover = 0; S.premature = 0;
      emit("fallback", { from, to: nm, why });
      begin(nm, relaunchPos(), "switch");
    }
    function waitForStorage(info) {
      if (!S.storageWait) S.storageWait = { since: now(), next: 0, probing: false };
      S.storageWait.next = now() + Math.max(1, Math.min(5, Number(info && info.retry_after) || 2)) * 1000;
      setBusy(true, "storage");
    }
    function probeStorage() {
      const waiting = S.storageWait, g = S.gen;
      if (!waiting || waiting.probing || now() < waiting.next) return;
      waiting.probing = true;
      API.streamCheck(S.desc.path, streamOptions(0), 4000).then(info => {
        if (g !== S.gen || S.stopped || S.storageWait !== waiting) return;
        const st = checkStatus(info);
        if (FATAL_STATUS[st]) { S.storageWait = null; fatal(st, info.reason); return; }
        if (st === "ok" && !info._unsupported) {
          S.desc.check = info;
          begin(preferred(), relaunchPos(), "stall");
          return;
        }
        if (now() - waiting.since >= 60000) {
          S.storageWait = null; fatal("storage_busy", info && info.reason); return;
        }
        waitForStorage(info);
      }).catch(() => {
        if (g !== S.gen || S.storageWait !== waiting) return;
        if (now() - waiting.since >= 60000) { S.storageWait = null; fatal("storage_busy"); }
        else waiting.next = now() + NET_PROBE_MS;
      }).finally(() => { waiting.probing = false; });
    }
    function fatal(status, reason) {
      if (S.stopped) return;
      clearTimeout(S.seekTimer); S.seekTimer = 0;
      if (S.hls) { try { S.hls.stopLoad(); } catch (_) {} }
      S.fatal = { status: status || "format", reason: reason || "", mode: S.mode };
      S.netProbeAt = now();
      setBusy(false);
      setWant(false);
      try { video.pause(); } catch (_) {}
      emit("fatal", S.fatal);
    }
    function offline() {
      setBusy(true, "offline");
      emit("net", false);
    }
    async function onVideoError() {
      if (S.stopped || !video.getAttribute("src")) return;
      const g = S.gen;
      if (S.mode === "hls" && S.hls) {
        // hls.js signale lui-même ses erreurs de décodage ; filet si rien ne vient.
        setTimeout(() => {
          if (g !== S.gen || !video.error) return;
          onHlsError(S.hls, g, { fatal: true, type: Hls.ErrorTypes.MEDIA_ERROR, details: "videoError" });
        }, 800);
        return;
      }
      if (S.mode === "live") { if (!liveToProxy()) fatal("live", "media"); return; }
      fallback("media");
    }

    /* ── Fin de lecture ─────────────────────────────────────────────────── */
    function onEnded() {
      if (S.kind === "library" && S.mode === "progressive") {
        // FIN PRÉMATURÉE : un flux continu « se termine » dès que ffmpeg s'arrête (disque
        // lent, coupure). On reprend au même endroit (2 fois), sinon vraie erreur.
        const d = duration(), ct = time();
        if (d > 0 && ct < d - Math.max(30, d * 0.03)) {
          if (S.premature < 2) { S.premature++; begin("progressive", ct, "stall"); return; }
          fatal("interrupted");
          return;
        }
      }
      setBusy(false);
      setWant(false);
      emit("ended");
    }

    /* ── Sauts ──────────────────────────────────────────────────────────── */
    function seek(t) {
      if (!S.mode || S.kind === "live" || S.fatal) return;
      const d = duration();
      t = Math.max(0, Number(t) || 0);
      if (d > 0) t = Math.min(t, Math.max(0, d - 0.3));
      S.target = t;
      clearTimeout(S.seekTimer); S.seekTimer = 0;
      if (S.mode === "progressive") {
        const stream = t - off();
        if (stream >= 0 && rangeAt(stream)) { applySeek(stream); return; }
        setBusy(true, "seek");
        S.seekTimer = setTimeout(() => { S.seekTimer = 0; const tt = S.target; if (tt !== null) begin("progressive", tt, "seek"); }, PROG_SEEK_MS);
        return;
      }
      if (video.readyState < 1) {
        // Pas encore de métadonnées : la cible (S.target) sera appliquée à loadedmetadata
        // (direct, URL, HLS natif) ; hls.js, lui, repart directement au bon segment.
        if (S.mode === "hls" && S.hls) { try { S.hls.startLoad(t); } catch (_) {} }
        else S.startPending = true;
        return;
      }
      if (rangeAt(t)) { applySeek(t); return; }
      setBusy(true, "seek");
      S.seekTimer = setTimeout(() => { S.seekTimer = 0; if (S.target !== null) applySeek(S.target); }, SEEK_MS);
    }
    function applySeek(streamT) {
      try { video.currentTime = streamT; } catch (_) {}
    }
    function targetReached() {
      if (S.target === null) return true;
      const cur = (video.currentTime || 0) + off();
      return Math.abs(cur - S.target) < 1.6;
    }

    /* ── Évènements du <video> ──────────────────────────────────────────── */
    video.addEventListener("loadedmetadata", () => {
      if (S.stopped) return;
      // Garde pour un serveur ancien qui ignore encore la qualité protégée.
      if (S.mode === "progressive" && protectsSource()) {
        const { width = 0, height = 0 } = S.desc.check || {};
        const orientationChanged = (width > height) !== (video.videoWidth > video.videoHeight);
        const w = orientationChanged ? video.videoHeight : video.videoWidth;
        const h = orientationChanged ? video.videoWidth : video.videoHeight;
        if ((w > 0 && Number(width) - w > 16) || (h > 0 && Number(height) - h > 16)) {
          teardown();
          fatal("quality_unavailable");
          return;
        }
      }
      if (S.startPending && (S.mode === "direct" || S.mode === "url" || S.mode === "hls-native")) {
        const d = isFinite(video.duration) ? video.duration : 0;
        const t = d > 0 ? Math.min(S.target || 0, Math.max(0, d - 1)) : (S.target || 0);
        try { video.currentTime = t; } catch (_) {}
        if (t <= 0) { S.startPending = false; S.target = null; if (S.want) play(); }
      }
      if (!(S.dur > 0) && isFinite(video.duration) && video.duration > 0 && S.mode !== "progressive" && S.mode !== "live") S.dur = video.duration;
    });
    video.addEventListener("seeked", () => {
      if (S.stopped) return;
      if (S.startPending) {
        S.startPending = false;
        if (S.want) play();
      }
      if (S.target !== null && targetReached()) S.target = null;
      if (video.paused && video.readyState >= 2 && !S.seekTimer && S.target === null) setBusy(false);
      emit("seeked");
    });
    video.addEventListener("seeking", () => {
      if (S.stopped || !video.getAttribute("src")) return;
      if (!rangeAt(video.currentTime || 0)) setBusy(true, "seek");
    });
    video.addEventListener("waiting", () => {
      if (S.stopped || !video.getAttribute("src") && !S.hls) return;
      if (!video.paused) setBusy(true, video.seeking ? "seek" : (S.busy ? S.busyReason || "stall" : "stall"));
    });
    video.addEventListener("playing", () => {
      if (S.stopped) return;
      S.progressAt = now();
      if (!S.playingSince) S.playingSince = now();
      S.played = true;
      if (S.target !== null && targetReached()) S.target = null;
      if (S.mode === "progressive" && S.target !== null && !S.seekTimer) S.target = null;
      if (!S.seekTimer && S.target === null) setBusy(false);
      if (!S.dec0 && typeof video.webkitVideoDecodedByteCount === "number") {
        S.dec0 = { bytes: (video.webkitVideoDecodedByteCount || 0) + (video.webkitAudioDecodedByteCount || 0), t: video.currentTime || 0 };
      }
    });
    video.addEventListener("canplay", () => {
      if (S.stopped) return;
      // Progressif : le fMP4 garde parfois les horodatages d'origine → currentTime EST déjà
      // la position du fichier (sinon le décalage vient de t, recalé par calibrate).
      if (S.mode === "progressive" && S.calPos !== null) {
        if (!videoCopy() && video.currentTime > 1.0 && Math.abs(video.currentTime - S.calPos) < 20) { S.tsPreserved = true; }
        S.calPos = null;
        if (S.target !== null && !S.seekTimer) S.target = null;
      }
      if (video.paused && !S.startPending && !S.seekTimer && (S.target === null || targetReached())) { S.target = null; setBusy(false); }
    });
    video.addEventListener("progress", () => { S.lastActivity = now(); });
    video.addEventListener("timeupdate", () => {
      if (S.stopped) return;
      const ct = video.currentTime || 0;
      if (!video.paused && Math.abs(ct - S.lastCt) > 0.05) {
        S.lastCt = ct; S.progressAt = now();
        if (S.busy && S.busyReason !== "seek" && video.readyState >= 3 && !S.seekTimer) setBusy(false);
      }
      if (S.target !== null && !S.seekTimer && !S.startPending && targetReached() && video.readyState >= 2) S.target = null;
    });
    video.addEventListener("pause", () => {
      if (S.stopped || now() < S.quietUntil || video.ended || S.fatal) return;
      if (S.want) setWant(false);       // pause venue d'ailleurs (PiP, touches du système, radio…)
    });
    video.addEventListener("play", () => {
      if (S.stopped || S.fatal) return;
      if (!S.want) setWant(true);
    });
    video.addEventListener("error", onVideoError);
    video.addEventListener("ended", () => { if (!S.stopped) onEnded(); });
    video.addEventListener("durationchange", () => {
      if (!S.stopped && !(S.dur > 0) && isFinite(video.duration) && video.duration > 0 && S.mode !== "progressive" && S.mode !== "live") S.dur = video.duration;
    });
    window.addEventListener("online", () => {
      if (S.stopped) return;
      emit("net", true);
      if (S.busy && S.busyReason === "offline") recover(true);
      else if (S.fatal && S.fatal.status === "network") retry();
    });
    window.addEventListener("offline", () => { if (!S.stopped && S.kind !== "") emit("net", false); });

    /* ── Chien de garde : position figée alors qu'on veut lire ──────────── */
    function recover(force) {
      if (!force) S.recover++;
      S.lastActivity = now();
      if (S.recover > 2) { fallback("stall"); return; }
      const pos = relaunchPos();
      if (S.mode === "hls" && S.hls) {
        setBusy(true, "stall");
        try { S.hls.stopLoad(); S.hls.startLoad(pos); } catch (_) { begin("hls", pos, "stall"); }
        return;
      }
      if (S.mode === "live") { begin("live", 0, "stall"); return; }
      begin(S.mode, pos, "stall");
    }
    function onTick() {
      if (S.stopped || !S.mode) return;
      const t = now();
      if (S.fatal) {
        // Serveur injoignable : resondé toutes les 5 s ; la lecture repart toute seule dès
        // qu'il répond (serveur redémarré, box ou Wi-Fi revenus).
        if (["network", "storage_busy"].includes(S.fatal.status) && S.kind === "library" && !S.netProbe && t - (S.netProbeAt || 0) > NET_PROBE_MS) netProbe();
        return;
      }
      if (S.storageWait) { probeStorage(); return; }
      // Lecture continue depuis 20 s → compteurs de secours remis à zéro.
      if (!video.paused && S.playingSince && t - S.progressAt < 2000 && t - S.playingSince > 20000) {
        S.recover = 0; S.netRetry = 0; S.mediaRetry = 0; S.premature = 0; S.silent = 0; S.playingSince = t;
      }
      if (!S.busy) return;
      if (!S.slow && t - S.busySince > 3000) { S.slow = true; emit("busy", true, { reason: S.busyReason, target: S.target, slow: true }); }
      if (S.busyReason === "offline") {
        // Certains navigateurs n'émettent pas « online » : on revérifie toutes les 5 s.
        if (navigator.onLine !== false && t - S.lastActivity > 5000) recover(true);
        return;
      }
      if (S.seekTimer) return;
      if (!S.want && S.busyReason !== "seek" && S.busyReason !== "start" && S.busyReason !== "switch") return;
      const lim = (S.busyReason === "start" || S.busyReason === "switch") ? (START_MS[S.mode] || STALL_MS[S.mode] || 15000) : (STALL_MS[S.mode] || 15000);
      const idle = t - Math.max(S.busySince, S.lastActivity);
      if (idle > lim) recover(false);
    }
    function netProbe() {
      const g = S.gen;
      S.netProbe = true; S.netProbeAt = now();
      API.streamCheck(S.desc.path, streamOptions(0), 4000).then(info => {
        S.netProbe = false;
        if (g !== S.gen || S.stopped || !S.fatal || !["network", "storage_busy"].includes(S.fatal.status)) return;
        if (info && !info._unsupported && checkStatus(info) === "ok") retry();
      }, () => { S.netProbe = false; });
    }
    function startTick() { if (!tick) tick = setInterval(onTick, 1000); }
    function stopTick() { clearInterval(tick); tick = 0; }

    /* ── Ouvertures ─────────────────────────────────────────────────────── */
    function reset(kind) {
      stop(true);
      S.kind = kind;
      S.stopped = false;
      S.fatal = null;
      S.fellBack = [];
      S.serverErr = 0;
      S.recover = 0; S.netRetry = 0; S.mediaRetry = 0; S.premature = 0;
      S.silent = 0; S.played = false;
      S.bytes = 0; S.mediaSec = 0;
      S.dur = 0;
      startTick();
    }
    function preferred() {
      const d = S.desc;
      if (d.compat) return "progressive";
      const ck = d.check;
      const known = ck && !ck._unsupported && typeof ck.direct === "boolean";
      const direct = known ? ck.direct === true : /\.(mp4|m4v|webm)$/i.test(d.path || "");
      if (direct && !d.noDirect && d.audio == null && (d.quality === "native" || (known && d.quality === "4k"))) return "direct";
      if (protectsSource()) return "progressive";
      if (!d.noHls && hasMse()) return "hls";
      if (!d.noHls && canNativeHls(video)) return "hls-native";
      return "progressive";
    }
    /* Film, épisode, vidéo YouTube : desc = { path, start, check, duration, audio,
       quality ('native'|'1080p'|'720p'|'480p'|'4k'), compat, autoplay }. */
    function openLibrary(desc) {
      reset("library");
      const d = desc || {};
      S.desc = {
        path: d.path, check: d.check || null, session: d.session,
        audio: d.audio === undefined ? null : d.audio,
        quality: d.quality || "native",
        compat: !!d.compat, userCompat: !!d.compat,
        noDirect: false, noHls: false,
      };
      S.dur = Number(d.duration) || (d.check && Number(d.check.duration)) || 0;
      setWant(d.autoplay !== false);
      begin(preferred(), d.start || 0, "start");
    }
    /* Clip (URL brute) : repli HLS par l'identifiant du clip si le navigateur ne la lit pas. */
    function openUrl(url, opts) {
      reset("url");
      const o = opts || {};
      S.desc = { url, clipId: o.clipId || "", audio: null, quality: "native", noHls: false };
      setWant(o.autoplay !== false);
      begin("url", o.start || 0, "start");
    }
    function openLive(url) {
      reset("live");
      S.desc = { url };
      S.liveUrl = url;
      // Retour en arrière actif par défaut (désactivable dans le menu du lecteur).
      let dvrPref = '1';
      try { dvrPref = localStorage.getItem('cv_live_dvr') ?? '1'; } catch (_) {}
      S.liveDvr = dvrPref !== '0' && /\/api\/livetv\/stream\//.test(url);
      S.liveProxied = liveNeedsProxy(url);
      setWant(true);
      begin("live", 0, "start");
    }
    function stop(silent) {
      S.gen++;
      S.stopped = true;
      stopTick();
      clearTimeout(S.seekTimer); S.seekTimer = 0;
      teardown();
      S.mode = ""; S.kind = ""; S.desc = null; S.target = null; S.startPending = false;
      S.fatal = null; S.dur = 0;
      if (S.busy) { S.busy = false; if (!silent) emit("busy", false, {}); }
      S.want = false;
    }

    /* ── Pistes, qualité, secours manuel, Réessayer ─────────────────────── */
    function switchTo(mode) {
      if (S.stopped || !S.desc) return;
      const pos = relaunchPos();
      S.recover = 0; S.netRetry = 0; S.mediaRetry = 0; S.premature = 0;
      emit("switching", { to: mode });
      begin(mode, pos, "switch");
    }
    function setAudio(idx) {
      if (S.kind !== "library" || !S.desc) return;
      S.desc.audio = (idx === null || idx === undefined) ? null : +idx;
      switchTo(preferred());
    }
    function setQuality(q) {
      if (!S.desc || (S.kind !== "library" && !(S.kind === "url" && S.mode === "hls"))) return;
      S.desc.quality = q || "native";
      if (S.kind === "library") {
        S.desc.compat = false; S.desc.userCompat = false; S.desc.autoCompat = false;
        S.desc.noDirect = false; S.desc.noHls = false; S.desc.noCopy = false;
      }
      switchTo(S.kind === "library" ? preferred() : "hls");
    }
    function forceCompat() {
      if (S.kind !== "library" || !S.desc) return;
      S.desc.compat = true; S.desc.userCompat = true;
      S.desc.quality = S.desc.quality === "4k" ? "native" : S.desc.quality;
      setWant(true);
      switchTo("progressive");
    }
    function retry() {
      if (!S.kind) return;
      const pos = relaunchPos();
      emit("retrying", { target: pos });
      S.stopped = false;
      startTick();
      S.fatal = null;
      S.serverErr = 0;
      S.recover = 0; S.netRetry = 0; S.mediaRetry = 0; S.premature = 0;
      setWant(true);
      if (S.kind === "library") {
        // Un refus net du serveur (copie, qualité d'origine) reste retenu : « Réessayer »
        // ne doit pas faire revenir l'erreur au prochain saut.
        S.desc.noDirect = false; S.desc.noHls = false; S.desc.compat = !!(S.desc.userCompat || S.desc.autoCompat);
        begin(preferred(), pos, "start");
      } else if (S.kind === "url") {
        S.desc.noHls = false;
        begin(S.mode === "hls" ? "hls" : "url", pos, "start");
      } else {
        S.liveProxied = liveNeedsProxy(S.liveUrl);
        begin("live", 0, "start");
      }
    }

    /* ── Infos de lecture ───────────────────────────────────────────────── */
    function info() {
      const d = S.desc || {};
      const copied = (S.mode === "direct" || S.mode === "progressive") && videoCopy();
      return {
        kind: S.kind, mode: S.mode, fellBack: S.fellBack.slice(),
        audio: d.audio === undefined ? null : d.audio,
        quality: d.quality || "native", compat: !!d.compat,
        videoCopy: copied,
        url: safeUrl(S.url),
      };
    }
    function stats() {
      const out = info();
      out.engine = (S.mode === "hls" || S.mode === "live") && S.hls ? "hls.js " + (window.Hls && Hls.version || "")
        : S.mode === "hls-native" ? "HLS du navigateur" : "lecteur du navigateur";
      out.width = video.videoWidth || 0;
      out.height = video.videoHeight || 0;
      out.codecs = Object.assign({}, S.codecs);
      out.bitrate = S.mediaSec > 4 ? Math.round(S.bytes * 8 / S.mediaSec) : 0;
      if (!out.bitrate && S.dec0 && typeof video.webkitVideoDecodedByteCount === "number") {
        const b = (video.webkitVideoDecodedByteCount || 0) + (video.webkitAudioDecodedByteCount || 0) - S.dec0.bytes;
        const dt = (video.currentTime || 0) - S.dec0.t;
        if (dt > 4 && b > 0) out.bitrate = Math.round(b * 8 / dt);
      }
      out.bandwidth = S.hls && S.hls.bandwidthEstimate > 0 && isFinite(S.hls.bandwidthEstimate) ? Math.round(S.hls.bandwidthEstimate) : 0;
      out.buffer = Math.max(0, bufferedEnd() - time());
      try {
        const q = video.getVideoPlaybackQuality && video.getVideoPlaybackQuality();
        if (q) { out.dropped = q.droppedVideoFrames; out.frames = q.totalVideoFrames; }
      } catch (_) {}
      out.source = d0(S.desc && S.desc.check);
      const level = S.hls?.levels?.[S.hls.currentLevel];
      if ((out.mode === "direct" || out.videoCopy) && out.source) {
        out.delivery = { width: out.source.width, height: out.source.height, range: out.source.range };
      } else if (level) {
        out.delivery = { width: +level.width || 0, height: +level.height || 0, range: level.videoRange?.toLowerCase() };
      } else if (S.outputProbe && out.mode === "progressive") {
        out.delivery = { height: S.outputProbe.output_height, range: S.outputProbe.output_hdr, planned: true };
      }
      return out;
    }
    function checkOutput() {
      if (S.kind !== "library" || S.mode !== "progressive" || videoCopy() || S.outputProbe || S.outputProbePending) return;
      const g = S.gen;
      S.outputProbePending = API.streamCheck(S.desc.path, streamOptions(0), 1600).then(data => {
        if (S.gen === g && data?.ok && !data._unsupported) S.outputProbe = data;
      }).catch(() => {}).finally(() => {
        if (S.gen === g) { S.outputProbePending = null; emit("codecs", S.codecs); }
      });
    }
    function d0(ck) {
      if (!ck || ck._unsupported) return null;
      return { width: +ck.width || 0, height: +ck.height || 0, vcodec: ck.vcodec || "", acodec: ck.acodec || "",
               hdr: !!ck.hdr, range: ck.source_hdr || (ck.hdr ? "hdr" : ""), container: ck.container || "", direct: ck.direct === true };
    }

    return {
      openLibrary, openUrl, openLive, stop,
      liveBuffer, seekLive, liveWindow, seekLiveTo, hasLiveBuffer: () => S.liveDvr,
      play, pause,
      toggle() { if (S.want) pause(); else play(); },
      wantsPlay: () => S.want,
      seek, time, duration, bufferedEnd,
      pendingTarget: () => S.target,
      isBusy: () => S.busy,
      setAudio, setQuality, forceCompat, retry,
      info, stats, checkOutput,
      get mode() { return S.mode; },
      get kind() { return S.kind; },
      get hls() { return S.hls; },
      get fatalInfo() { return S.fatal; },
      hasMse,
      canNativeHls: () => canNativeHls(video),
      setDuration(d) { if (d > 0) S.dur = d; },
    };
  }

  window.CvEngine = { create, hasMse };
})();
