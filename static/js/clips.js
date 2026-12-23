/* ═══════════════════════════════════════════════════════════════════════════
   clips.js — page « Clips » (vidéos musicales) : #/clips, #view-musicvideo.
   Remplace l'ancien module « MusicVideo » de music.js (même point d'entrée :
   window.MusicVideo.init(), appelé par setView).
   - Catalogue chargé UNE fois (/api/music/video-library : date d'ajout, genre,
     année, énergie ; repli sur /api/music/videos) → tout le reste est calculé
     ici, instantanément (rangées, tri, filtres, recherche).
   - Accueil : bandeau « À la une » (aperçu vidéo muet, vignettes, son, pause),
     Vus récemment, Nouveautés, Artistes, Au hasard, Le meilleur de…, rangées
     par genre / énergie / décennie, Pour chanter, Lives & reprises.
   - Tous les clips (tri, filtres, chargement progressif), Artistes, page
     d'artiste, Mes playlists, Demandes ; recherche instantanée.
   - Cartes 16:9 du design system (.cv-card--landscape) : aperçu au survol,
     menu ⋮ (Lire, Lire ensuite, file d'attente, playlist, artiste), « En cours ».
   - Lecture continue (Player.playClips) ; « Lire ensuite » insère dans la file
     du lecteur (Player.queueClips), sinon dans la file d'attente de la page.
   - Clavier, D-pad (TV : appui long sur OK ou touche Menu = menu ⋮), tactile.
   ═══════════════════════════════════════════════════════════════════════════ */
(function () {
  "use strict";

  const $ = id => document.getElementById(id);
  const docEl = document.documentElement;
  const E = s => String(s == null ? "" : s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const isTV = () => docEl.classList.contains("tv");
  const isPhone = () => window.innerWidth < 600;
  const reduced = () => (typeof _heroReduced === "function" ? _heroReduced()
    : !!(window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches));
  const say = (msg, kind, opts) => { if (typeof toast === "function") toast(msg, kind || "", opts || null); };
  const view = () => $("view-musicvideo");
  const content = () => $("mv-content");
  const viewActive = () => { const v = view(); return !!(v && v.classList.contains("active")); };
  const playerActive = () => { const po = $("player-overlay"); return !!(po && !po.classList.contains("hidden")); };
  const fmtN = n => (+n || 0).toLocaleString(cvI18n.loc("fr-FR"));
  // Clés du dictionnaire : « {n} clip » / « {n} clips », « {n} artiste » / « {n} artistes »…
  const plural = (n, w, ws) => trn(n, "{n} " + w, "{n} " + (ws || w + "s"), { n: fmtN(n) });
  // Libellé propre aux clips quand le même mot français a un autre sens ailleurs
  // (le dictionnaire anglais est commun à tout le site : « Reprise », « En cours », « Annuler »).
  const byLang = (fr, en) => (window.cvI18n && cvI18n.isEn ? en : fr);
  const DAY = 86400;
  const PAGE = 48;
  const SLIDE_MS = 14000;

  /* ── Icônes (traits, currentColor) ──────────────────────────────────────── */
  const svg = (p, fill) => `<svg viewBox="0 0 24 24" ${fill ? 'fill="currentColor"' : 'fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"'} aria-hidden="true">${p}</svg>`;
  const IC = {
    play: svg('<path d="M7 4.5v15a1 1 0 0 0 1.5.86l12.5-7.5a1 1 0 0 0 0-1.72L8.5 3.64A1 1 0 0 0 7 4.5z"/>', true),
    shuffle: svg('<path d="M16 3h5v5"/><path d="M4 20 21 3"/><path d="M21 16v5h-5"/><path d="M15 15l6 6"/><path d="M4 4l5 5"/>'),
    plus: svg('<path d="M12 5v14M5 12h14"/>'),
    more: svg('<circle cx="12" cy="5" r="1.7"/><circle cx="12" cy="12" r="1.7"/><circle cx="12" cy="19" r="1.7"/>', true),
    next: svg('<path d="M4 6h11M4 11h11M4 16h6"/><path d="M15 14.5v6l5-3z" fill="currentColor"/>'),
    queue: svg('<path d="M4 6h16M4 11h16M4 16h8"/><path d="M18 14v6M15 17h6"/>'),
    playlist: svg('<path d="M3 6h13M3 11h13M3 16h8"/><path d="M18 13v7M14.5 16.5h7"/>'),
    artist: svg('<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>'),
    back: svg('<path d="M15 18l-6-6 6-6"/>'),
    chevL: svg('<path d="M15 18l-6-6 6-6"/>'),
    chevR: svg('<path d="M9 6l6 6-6 6"/>'),
    close: svg('<path d="M6 6l12 12M18 6L6 18"/>'),
    soundOff: svg('<path d="M11 5 6 9H2v6h4l5 4z"/><path d="M23 9l-6 6M17 9l6 6"/>'),
    soundOn: svg('<path d="M11 5 6 9H2v6h4l5 4z"/><path d="M15.5 8.5a5 5 0 0 1 0 7M19 5a10 10 0 0 1 0 14"/>'),
    pause: svg('<rect x="6" y="5" width="4" height="14" rx="1"/><rect x="14" y="5" width="4" height="14" rx="1"/>', true),
    trash: svg('<path d="M3 6h18"/><path d="M19 6l-1 14H6L5 6"/><path d="M10 11v6M14 11v6M9 6V4h6v2"/>'),
    send: svg('<path d="M22 2 11 13"/><path d="M22 2 15 22l-4-9-9-4z"/>'),
    grid: svg('<rect x="3" y="4" width="8" height="7" rx="1.5"/><rect x="13" y="4" width="8" height="7" rx="1.5"/><rect x="3" y="13" width="8" height="7" rx="1.5"/><rect x="13" y="13" width="8" height="7" rx="1.5"/>'),
    edit: svg('<path d="M12 20h9"/><path d="M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4z"/>'),
    download: svg('<path d="M12 4v11"/><path d="m7 10 5 5 5-5"/><path d="M5 20h14"/>'),
    check: svg('<path d="M5 12.5l4.5 4.5L19 7.5"/>'),
    retry: svg('<path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/>'),
  };

  /* ── Texte : noms de fichiers → titres lisibles ─────────────────────────── */
  let RX_SEP, RX_WORDS, RX_PICTO;
  try { RX_SEP = new RegExp("[^\\p{L}\\p{N}]+", "gu"); } catch (_) { RX_SEP = /[^0-9a-zÀ-ɏͰ-ϿЀ-ӿ]+/g; }
  try { RX_WORDS = new RegExp("[^\\p{L}\\p{N}#]+", "u"); } catch (_) { RX_WORDS = /[^0-9a-z#À-ɏͰ-ϿЀ-ӿ]+/; }
  try { RX_PICTO = new RegExp("[\\p{Extended_Pictographic}\\uFE0F\\u200D]", "gu"); } catch (_) { RX_PICTO = /[️‍]/g; }
  // Caractères « pleine largeur » mis par yt-dlp à la place des caractères interdits
  const FW = { "⧸": "/", "⧹": "\\", "：": ":", "＂": "\"", "？": "?", "＊": "*", "｜": "|", "＜": "<", "＞": ">" };
  const tidy = s => String(s || "").replace(/[⧸⧹：＂？＊｜＜＞]/g, ch => FW[ch] || ch).replace(/\s+/g, " ").trim();
  const fold = s => String(s || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
  const norm = s => fold(s).replace(RX_SEP, " ").trim();
  const keyOf = s => fold(s).replace(RX_SEP, "");
  const JUNK = new Set(["official", "officiel", "officielle", "oficial", "music", "musical", "musique", "video", "videos",
    "videoclip", "clip", "lyric", "lyrics", "paroles", "audio", "hd", "hq", "4k", "uhd", "1080p", "720p", "mv",
    "visualizer", "visualiser", "vertical", "premiere", "full", "explicit", "new", "nouveau", "nouvelle", "the",
    "премьера", "премьеры", "клипа", "клип", "официальныи", "видео"]);
  function isJunk(text) {
    const w = fold(text).split(RX_WORDS).filter(Boolean);
    return w.length > 0 && w.every(x => JUNK.has(x) || x.charAt(0) === "#" || /^(19|20)\d\d$/.test(x));
  }
  const NOSPLIT = /^(live|remix|acoustic|acoustique|version|edit|extended|radio|remaster|reprise|cover|instrumental|part|pt\.?|single|from|bonus|demo|sped|slowed|original|official)\b/i;
  /* Titre affiché : « (Official Music Video) », « .f270 », « #hashtags », émojis, noms de
     fichiers en tirets (« nom-artiste-titre-official-lyric-video ») et « Artiste -
     Titre » sont nettoyés ; un crédit d'un autre artiste devient l'artiste affiché. */
  function cleanTitle(raw, artist, pa) {
    let s = tidy(raw).replace(/\.f\d{2,4}$/i, "");
    let slug = false;
    if (!/\s/.test(s) && /[-_]/.test(s) && s.length > 12) { slug = true; s = s.replace(/[-_]+/g, " "); }
    s = s.replace(RX_PICTO, "");
    s = s.replace(/\s*[([{]([^()[\]{}]*)[)\]}]/g, (m, inner) => (isJunk(inner) ? " " : m));
    s = s.replace(/\s+#\s+/g, " - ").replace(/(?:\s+#[^\s#]+)+\s*$/, "").replace(/#/g, " ").replace(/\s+/g, " ").trim();
    let outArtist = artist;
    const parts = s.split(/\s+[|]\s+|\s+[-–—]\s*|\s*[-–—]\s+/).map(x => x.trim()).filter(Boolean);
    while (parts.length > 1 && isJunk(parts[parts.length - 1])) parts.pop();
    if (parts.length > 1) {
      const left = parts[0], rest = parts.slice(1).join(" - ");
      const kl = keyOf(left), ka = keyOf(artist), kp = keyOf(pa);
      if (kl && (kl === ka || kl === kp || (kp && kl.indexOf(kp) === 0) || (ka && ka.indexOf(kl) === 0 && kl.length >= 3))) {
        s = rest;                                                   // « Artiste - Titre »
        if (kl.length > ka.length) outArtist = tidy(left);          // crédit plus complet (« X & Y »)
      } else if (left.split(" ").length <= 6 && !/[()[\]]/.test(left) && rest.length > 1 && !NOSPLIT.test(rest)) {
        outArtist = tidy(left); s = rest;                           // « Faouzia - UNETHICAL » dans le dossier d'Ava Max
      } else s = parts.join(" - ");
    } else s = parts[0] || "";
    if (slug) {
      let w = s.split(" ").filter(Boolean);
      const aw = norm(pa || artist).split(" ").filter(Boolean);
      if (aw.length && w.length > aw.length && aw.every((x, k) => norm(w[k]) === x)) w = w.slice(aw.length);
      while (w.length > 1 && isJunk(w[w.length - 1])) w.pop();
      s = w.map(x => x.charAt(0).toUpperCase() + x.slice(1)).join(" ");
    }
    s = s.replace(/\(\s*\)|\[\s*\]/g, "").replace(/\s+/g, " ").replace(/^[\s\-–—|:_.,]+|[\s\-–—|:_,]+$/g, "").trim();
    return { title: s || tidy(raw), artist: outArtist || artist };
  }
  function kindOf(t) {
    t = fold(t);
    if (/\blive\b|en direct|en live|concert|performance/.test(t)) return "Live";
    if (/\bcover\b|\breprise\b/.test(t)) return "Reprise";
    if (/\bremix\b/.test(t)) return "Remix";
    if (/acoustic|acoustique|unplugged/.test(t)) return "Acoustique";
    if (/lyric|paroles/.test(t)) return "Paroles";
    if (/visuali[sz]er/.test(t)) return "Visualiseur";
    if (/vertical/.test(t)) return "Vertical";
    return "";
  }
  const LIVE_KINDS = new Set(["Live", "Reprise", "Acoustique"]);
  // Genre de clip : code interne (français) → libellé affiché
  const kindLabel = k => (!k ? "" : k === "Reprise" ? byLang("Reprise", "Cover") : tr(k));
  const UNKNOWN = /^(inconnu|unknown( artist)?|various( artists?)?|divers|artiste inconnu|n\/a|-)$/i;
  const GENRES = [
    ["pop", "Pop", /\bpop\b|k-?pop/i],
    ["dance", "Dance & électro", /dance|electro|house|edm|techno|trance|dubstep/i],
    ["rap", "Rap & hip-hop", /\brap\b|hip ?-?hop|trap|drill/i],
    ["alt", "Alternative & indé", /alternative|indie|indé/i],
    ["rnb", "R&B & soul", /r&b|rnb|soul|funk/i],
    ["rock", "Rock", /rock|metal|punk/i],
    ["ost", "Films & jeux vidéo", /films?|games?|soundtrack|bande/i],
    ["fr", "Chanson française", /chanson|variet/i],
    ["latin", "Latino", /latin|reggaeton/i],
    ["auteurs", "Auteurs-compositeurs", /singer|songwriter/i],
    ["country", "Country & folk", /country|folk/i],
  ];
  const genreKey = g => { if (!g) return ""; for (const [k, , rx] of GENRES) if (rx.test(g)) return k; return "autre"; };
  const genreLabel = k => { const g = GENRES.find(x => x[0] === k); return g ? tr(g[1]) : ""; };
  function hue(s) { s = String(s || "?"); let h = 0; for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) >>> 0; return h % 360; }
  function initials(n) { return String(n || "?").trim().split(/\s+/).map(w => w.charAt(0)).join("").toUpperCase().slice(0, 2) || "?"; }
  function ago(ts) {
    if (!ts) return "";
    const d = Math.floor((Date.now() / 1000 - ts) / DAY);
    if (d < 0) return "";
    if (d === 0) return tr("Ajouté aujourd'hui");
    if (d === 1) return tr("Ajouté hier");
    if (d < 7) return tr("Ajouté il y a {n} jours", { n: d });
    if (d < 30) { const w = Math.round(d / 7); return trn(w, "Ajouté il y a {n} semaine", "Ajouté il y a {n} semaines"); }
    if (d < 330) { const m = Math.round(d / 30); return tr(m === 1 ? "Ajouté il y a 1 mois" : "Ajouté il y a {n} mois", { n: m }); }
    return "";
  }
  /* Hasard reproductible pendant la visite (l'accueil ne se rebat pas à chaque retour) */
  function rng(seed) {
    let a = seed >>> 0;
    return () => { a = (a + 0x6D2B79F5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  }
  function shuffle(arr, r) { r = r || Math.random; const a = arr.slice(); for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(r() * (i + 1)); const t = a[i]; a[i] = a[j]; a[j] = t; } return a; }
  /* Sélection variée : un clip par artiste à tour de rôle (pas 10 fois le même) */
  function diverse(list, r, n) {
    const by = new Map();
    shuffle(list, r).forEach(c => { if (!by.has(c.mk)) by.set(c.mk, []); by.get(c.mk).push(c); });
    const groups = [...by.values()];
    const out = [];
    while (out.length < n && groups.some(g => g.length)) groups.forEach(g => { if (g.length && out.length < n) out.push(g.shift()); });
    return out;
  }
  const byNew = (a, b) => (b.added - a.added) || a.title.localeCompare(b.title, "fr");

  /* ── État ─────────────────────────────────────────────────────────────── */
  const S = {
    wired: false, loadP: null, ready: false, offline: false, isAdmin: false, photos: null,
    all: [], byId: new Map(), artists: [], byMk: new Map(), byKey: new Map(),
    tab: "home", page: null, q: "", qT: 0,
    sort: "recent", fGenre: "", fDecade: 0, fKind: "", shown: 0, artSort: "count",
    lists: Object.create(null), queue: [], nowId: "", histDirty: false,
    seed: (Math.random() * 1e9) | 0, randSeed: 0, heroI: 0, cur: null,
  };
  S.randSeed = S.seed + 7;

  // Les liens art/linkArt renvoient vers des artistes qui contiennent ces mêmes
  // clips. Comparer les données visibles, jamais sérialiser ce graphe circulaire.
  function catalogSignature(){
    return JSON.stringify([
      S.all.map(c=>[c.id,c.title,c.artistLabel,c.pa,c.paRaw,c.mk,c.kind,c.added,c.isNew,c.genre,c.gk,c.year,c.energy,c.mood,c.fmt]),
      S.photos?[...S.photos].sort():null,
    ]);
  }

  /* ── Catalogue ────────────────────────────────────────────────────────── */
  function load(force) {
    if (S.loadP && !force) return S.loadP;
    const p = API.get("/api/music/video-library")
      .then(d => {
        // Photos d'artistes déjà en cache côté serveur (absent = ancien serveur : on essaie tout)
        S.photos = d && Array.isArray(d.photos) ? new Set(d.photos) : null;
        return d && Array.isArray(d.videos) ? d.videos : [];
      })
      .catch(err => {
        const missing = typeof _isMissingRoute === "function" ? _isMissingRoute(err) : /^(404|405)\b/.test(String((err && err.message) || ""));
        if (!missing) throw err;
        // Serveur pas encore à jour : liste simple (sans dates ni genres)
        return API.mvVideos().then(l => (l || []).map(v => ({ id: v.id, title: v.title, artist: v.artist, pa: v.artist, mk: "", added: 0 })));
      })
      .then(raw => { ingest(raw); S.ready = true; setStatus(); return S.all; });
    S.loadP = p.catch(err => { S.loadP = null; throw err; });
    return S.loadP;
  }
  function ingest(raw) {
    const now = Date.now() / 1000;
    const all = [], seen = new Map();
    (raw || []).forEach(v => {
      if (!v || !v.id) return;
      const paRaw = String(v.pa || v.artist || "");
      const pa = tidy(paRaw);
      const t = cleanTitle(v.title || "", tidy(v.artist || pa), pa);
      const unknown = UNKNOWN.test(pa);
      const label = unknown && UNKNOWN.test(t.artist) ? tr("Artiste inconnu") : t.artist;
      const added = +v.added || 0;
      const c = {
        id: String(v.id), title: t.title, artistLabel: label, pa, paRaw, mk: v.mk || keyOf(pa) || "x",
        kind: kindOf(v.title || ""), added, isNew: !!added && now - added < 14 * DAY,
        genre: v.genre || "", gk: genreKey(v.genre), year: +v.year || 0,
        energy: v.energy == null ? null : +v.energy, mood: v.mood || "",
        fmt: /\.f\d{2,4}$/i.test(String(v.title || "")),
      };
      // Doublon (même artiste, même titre, même genre de clip) : on garde le fichier
      // « fusionné », pas le flux intermédiaire de yt-dlp (« titre.f270 », souvent sans son)
      const dk = c.mk + "|" + norm(c.title) + "|" + c.kind;
      const prev = seen.get(dk);
      if (prev) { if (prev.fmt && !c.fmt) { all[all.indexOf(prev)] = c; seen.set(dk, c); } return; }
      seen.set(dk, c);
      all.push(c);
    });
    const groups = new Map();
    all.forEach(c => {
      let g = groups.get(c.mk);
      if (!g) { g = { mk: c.mk, names: new Map(), raws: new Set(), clips: [], gk: c.gk }; groups.set(c.mk, g); }
      g.clips.push(c);
      g.names.set(c.pa, (g.names.get(c.pa) || 0) + 1);
      g.raws.add(c.paRaw);
    });
    const artists = [...groups.values()].map(g => {
      const name = [...g.names.entries()].sort((a, b) => b[1] - a[1])[0][0] || tr("Artiste inconnu");
      const clips = g.clips.slice().sort(byNew);
      const ys = clips.map(c => c.year).filter(Boolean);
      const raws = [...g.raws];
      // Photo : le nom exact sous lequel elle est en cache ; sans liste (ancien serveur), on tente le nom
      const photo = S.photos ? (raws.find(n => S.photos.has(n)) || "") : name;
      return { mk: g.mk, name, names: [...g.names.keys()], clips, n: clips.length, gk: g.gk, gl: genreLabel(g.gk),
               y0: ys.length ? Math.min(...ys) : 0, y1: ys.length ? Math.max(...ys) : 0,
               unknown: UNKNOWN.test(name), key: norm(name), photo, raw: raws[0] || name };
    });
    S.all = all;
    S.byId = new Map(all.map(c => [c.id, c]));
    S.artists = artists;
    S.byMk = new Map(artists.map(a => [a.mk, a]));
    S.byKey = new Map();
    artists.forEach(a => { a.names.concat([a.name]).forEach(n => { const k = keyOf(n); if (k && !S.byKey.has(k)) S.byKey.set(k, a); }); });
    // Artiste affiché ↔ page d'artiste : même artiste → casse canonique (« hayley kiyoko »
    // → « Hayley Kiyoko ») ; crédit d'un AUTRE artiste (« Faouzia » rangée chez Ava Max) →
    // lien vers SA page s'il en a une, sinon pas de lien trompeur.
    all.forEach(c => {
      const g = c.art = S.byMk.get(c.mk) || null;
      const kl = keyOf(c.artistLabel), kg = g ? keyOf(g.name) : "";
      if (g && kl === kg) { c.artistLabel = g.name; c.linkArt = g.unknown ? null : g; }
      else if (g && kg && kl.indexOf(kg) === 0) c.linkArt = g.unknown ? null : g;
      else {
        const first = c.artistLabel.split(/\s*(?:,|&|\+|\bx\b|\bfeat\.?|\bft\.?|\bwith\b|\bet\b|\band\b)\s*/i)[0];
        const o = S.byKey.get(kl) || S.byKey.get(keyOf(first));
        c.linkArt = o && !o.unknown ? o : null;
      }
      c.search = norm(`${c.title} ${c.artistLabel} ${c.pa}`);
    });
    document.querySelectorAll("#view-musicvideo [data-clp-count]").forEach(el => {
      const k = el.dataset.clpCount;
      if (k === "sg") return;
      el.textContent = k === "all" ? fmtN(all.length) : k === "artists" ? fmtN(artists.filter(a => !a.unknown).length) : "";
    });
    if (S.tabFade) S.tabFade();
  }
  function setStatus() {
    const el = $("mv-status");
    if (!el) return;
    // Message neutre (WSEC-22) : jamais de chemin disque montré à la famille
    if (S.offline) { el.textContent = "Les clips sont momentanément indisponibles."; return; }
    if (!S.ready) return;
    const n = S.all.length, na = S.artists.filter(a => !a.unknown).length;
    const week = S.all.filter(c => c.added && Date.now() / 1000 - c.added < 7 * DAY).length;
    const b = (v, one, many) => trn(v, one, many, { n: fmtN(v) });
    el.innerHTML = `${b(n, "<b>{n}</b> clip", "<b>{n}</b> clips")} · ${b(na, "<b>{n}</b> artiste", "<b>{n}</b> artistes")}`
      + (week ? " · " + tr("{x} cette semaine", { x: b(week, "<b>{n}</b> nouveauté", "<b>{n}</b> nouveautés") }) : "");
  }
  function refreshStatus() {
    if (typeof API === "undefined" || !API.musicStatus) return;
    API.musicStatus().then(s => {
      S.isAdmin = !!(s && s.is_admin) || (typeof Auth !== "undefined" && !!Auth.isAdmin);
      const b = $("mv-add-btn");
      if (b) b.classList.remove("hidden");
      S.offline = !!(s && s.video_root_ok === false);
      setStatus();
    }).catch(() => {});
  }

  /* ── Historique local (« Vus récemment ») ─────────────────────────────── */
  const hKey = () => "cv_clips_vus_" + ((typeof Auth !== "undefined" && Auth.user && (Auth.user.username || Auth.user.id)) || "_");
  function histGet() {
    try { const a = JSON.parse(localStorage.getItem(hKey()) || "[]"); return Array.isArray(a) ? a.filter(x => typeof x === "string") : []; }
    catch (_) { return []; }
  }
  function histAdd(id) {
    if (!id) return;
    try { const a = histGet().filter(x => x !== id); a.unshift(id); localStorage.setItem(hKey(), JSON.stringify(a.slice(0, 30))); } catch (_) {}
    S.histDirty = true;
  }
  function histClear() { try { localStorage.removeItem(hKey()); } catch (_) {} }

  /* ── Lecture ──────────────────────────────────────────────────────────── */
  const toItem = c => ({ id: c.id, title: c.title, artist: c.artistLabel });
  function play(list, i, name) {
    list = (list || []).filter(Boolean);
    if (!list.length) return;
    i = Math.max(0, Math.min(list.length - 1, i | 0));
    let items = list;
    // File d'attente de la page : elle passe juste après le clip choisi
    if (S.queue.length) {
      const first = list[i];
      const ids = new Set(S.queue.map(c => c.id));
      items = [first].concat(S.queue.filter(c => c.id !== first.id), list.slice(i + 1).filter(c => !ids.has(c.id)));
      i = 0; S.queue = []; renderQbar();
    }
    try { if (window.Music && Music.audio) Music.audio.pause(); } catch (_) {}
    stopCardPreview();
    stopHeroVideo();
    histAdd(items[i].id);
    if (typeof Player !== "undefined" && Player.playClips) Player.playClips(items.map(toItem), i, name || "");
    else if (typeof Player !== "undefined") Player.open(null, `${items[i].artistLabel} — ${items[i].title}`, 0, null, null, API.mvStreamUrl(items[i].id));
  }
  function playShuffled(list, name, first) {
    let l = shuffle(list || []);
    if (first) l = [first].concat(l.filter(c => c.id !== first.id));
    play(l.slice(0, 300), 0, name || tr("Lecture aléatoire"));
  }
  function enqueue(list, next) {
    list = (list || []).filter(Boolean);
    if (!list.length) return;
    const lbl = list.length === 1 ? tr("« {title} »", { title: list[0].title }) : plural(list.length, "clip");
    if (typeof Player !== "undefined" && Player.queueClips && Player.queueClips(list.map(toItem), !!next)) {
      say(tr(next ? "{x} sera lu juste après" : "{x} ajouté à la file de lecture", { x: lbl }), "success");
      return;
    }
    const ids = new Set(list.map(c => c.id));
    S.queue = S.queue.filter(c => !ids.has(c.id));
    S.queue = next ? list.concat(S.queue) : S.queue.concat(list);
    renderQbar();
    say(tr(next ? "{x} en tête de ta file d'attente" : "{x} ajouté à ta file d'attente", { x: lbl }), "success", { action: tr("Lire"), onAction: playQueue });
    live(tr("File d'attente : {x}", { x: plural(S.queue.length, "clip") }));
  }
  function playQueue() {
    const q = S.queue.slice();
    S.queue = [];
    renderQbar();
    play(q, 0, tr("File d'attente"));
  }
  function addToPlaylist(c) {
    if (window.PlaylistPicker && PlaylistPicker.open) PlaylistPicker.open(c.id, "video");
  }
  function setNow(id) {
    S.nowId = id || "";
    document.querySelectorAll("#view-musicvideo .clp-card.is-now").forEach(x => x.classList.remove("is-now"));
    if (!S.nowId) return;
    let sel = "";
    try { sel = `#view-musicvideo .clp-card[data-cid="${CSS.escape(S.nowId)}"]`; } catch (_) { return; }
    document.querySelectorAll(sel).forEach(x => x.classList.add("is-now"));
  }
  function live(msg) {
    const el = $("clp-live");
    if (!el) return;
    el.textContent = "";
    setTimeout(() => { el.textContent = msg; }, 30);
  }

  /* ── Cartes ───────────────────────────────────────────────────────────── */
  function clipAria(c) {
    return tr("Lire {title}, {artist}", { title: c.title, artist: c.artistLabel }) + (c.year ? `, ${c.year}` : "") + (c.kind ? `, ${kindLabel(c.kind)}` : "") + (c.isNew ? tr(", nouveau") : "");
  }
  function cardHtml(c, i, list) {
    return `<div class="cv-card cv-card--landscape clp-card${c.id === S.nowId ? " is-now" : ""}" data-cid="${E(c.id)}" role="listitem">`
      + `<a class="cv-card__link" href="#" tabindex="-1" data-nav-col="${i}" data-focus-id="clp-${E(list)}-${E(c.id)}" aria-label="${E(clipAria(c))}">`
      + `<div class="cv-card__art is-loading"><img class="cv-card__img" src="${API.mvThumbUrl(c.id)}" alt="" loading="lazy" decoding="async">`
      + (c.isNew ? `<span class="cv-card__badge-a cv-badge cv-badge--new">Nouveau</span>` : "")
      + (c.kind ? `<span class="clp-card__kind cv-badge cv-badge--tech">${E(kindLabel(c.kind))}</span>` : "")
      + `<span class="clp-card__now" aria-hidden="true"><span class="clp-eq"><i></i><i></i><i></i></span>${byLang("En cours", "Playing")}</span>`
      + `<span class="cv-card__playdisc" aria-hidden="true">${IC.play}</span></div>`
      + `<div class="cv-card__title" data-no-tr>${E(c.title)}</div>`
      + `<div class="cv-card__meta"><span data-no-tr>${E(c.artistLabel)}</span>${c.year ? `<span class="clp-year">${c.year}</span>` : ""}</div>`
      + `</a><div class="cv-card__actions"><button type="button" class="cv-card__qbtn" data-act="menu" tabindex="-1" aria-haspopup="menu" aria-label="${tr("Plus d'actions : {title}", { title: E(c.title) })}" title="Plus d'actions">${IC.more}</button></div></div>`;
  }
  function artistCardHtml(a, i, list) {
    const fb = a.clips[0] ? API.mvThumbUrl(a.clips[0].id) : "";
    const src = a.photo ? API.musicArtistImg(a.photo) : fb;
    return `<div class="cv-card clp-artist" data-mk="${E(a.mk)}" role="listitem">`
      + `<a class="cv-card__link" href="#" tabindex="-1" data-nav-col="${i}" data-focus-id="clp-${E(list)}-a-${E(a.mk)}" aria-label="${E(`${a.name}, ${plural(a.n, "clip")}`)}">`
      + `<div class="cv-card__art${src ? " is-loading" : ""}"><span class="clp-artist__ph" style="--h:${hue(a.name)}" aria-hidden="true">${E(initials(a.name))}</span>`
      + (src ? `<img class="cv-card__img" src="${src}"${a.photo && fb ? ` data-fb="${E(fb)}"` : ""} alt="" loading="lazy" decoding="async">` : "") + `</div>`
      + `<div class="cv-card__title" data-no-tr>${E(a.name)}</div>`
      + `<div class="cv-card__meta">${plural(a.n, "clip")}${a.gl ? " · " + E(a.gl) : ""}</div></a></div>`;
  }
  function moreCardHtml(r, i) {
    return `<div class="cv-card cv-card--landscape cv-card--more clp-more" role="listitem"><a class="cv-card__link" href="#" tabindex="-1" data-nav-col="${i}" data-go="${E(r.more)}" aria-label="${E(tr("Tout voir : {title}", { title: r.title }))}"><div class="cv-card__art">${IC.chevR}<span>Tout voir</span></div></a></div>`;
  }
  function rowHtml(r) {
    S.lists[r.id] = r.list;
    const sg = r.kind === "sg" || r.kind === "sg-wait";
    const cards = r.kind === "artists" ? r.list.map((a, i) => artistCardHtml(a, i, r.id))
      : r.kind === "sg" ? r.list.map((it, i) => sgCardHtml(it, i, r.id))
      : r.kind === "sg-wait" ? Array.from({ length: 6 }, () => '<span class="cv-skel clp-skel-row__card" aria-hidden="true"></span>')
      : r.list.map((c, i) => cardHtml(c, i, r.id));
    if (r.more && isTV()) cards.push(moreCardHtml(r, r.list.length));
    return `<section class="cv-row cv-row--landscape clp-row${r.kind === "artists" ? " clp-row--artists" : ""}${sg ? " clp-row--sg" : ""}" role="region" aria-labelledby="clp-r-${E(r.id)}-t" data-nav-row="clp-${E(r.id)}" data-list="${E(r.id)}" data-kind="${E(r.kind || "clips")}"${sg ? ` data-at="${E(r.at || "")}"` : ""}${r.kind === "sg-wait" ? ' aria-busy="true"' : ""}>
      <div class="cv-row__head">
        <h2 class="cv-row__title" id="clp-r-${E(r.id)}-t">${E(r.title)}</h2>
        ${r.tool ? `<button type="button" class="clp-row__tool" data-act="${E(r.tool.act)}">${r.tool.icon || ""}<span>${E(r.tool.label)}</span></button>` : ""}
        ${r.more ? `<a class="cv-row__more" href="#" data-go="${E(r.more)}">Tout voir<span aria-hidden="true">&nbsp;›</span></a>` : ""}
      </div>
      ${r.sub ? `<p class="cv-row__sub">${E(r.sub)}</p>` : ""}
      <div class="cv-row__viewport">
        <button type="button" class="cv-row__arrow--prev is-hidden" tabindex="-1" aria-hidden="true">${IC.chevL}</button>
        <div class="cv-row__track" role="list">${cards.join("")}</div>
        <button type="button" class="cv-row__arrow--next" tabindex="-1" aria-hidden="true">${IC.chevR}</button>
      </div>
    </section>`;
  }
  function bindRows(scope) {
    // TV : aucune carte « tabulable » d'office → l'entrée dans la page (focus initial, sortie
    // du rail) tombe sur Lecture du bandeau (tv-nav.js) et non sur la 1re rangée, qui le cachait.
    const tvHero = isTV() && !!(content() && content().querySelector(".clp-hero"));
    scope.querySelectorAll(".clp-row").forEach(row => {
      const track = row.querySelector(".cv-row__track");
      if (!track) return;
      if (!tvHero && !track.querySelector('.cv-card__link[tabindex="0"]')) { const f = track.querySelector(".cv-card__link"); if (f) f.tabIndex = 0; }
      if (row._clpArrows) return;
      row._clpArrows = true;
      if (typeof _bindRowArrows === "function") { _bindRowArrows(row, track); return; }
      const prev = row.querySelector(".cv-row__arrow--prev"), next = row.querySelector(".cv-row__arrow--next");
      const step = d => track.scrollBy({ left: d * Math.max(160, track.clientWidth * 0.8), behavior: reduced() ? "auto" : "smooth" });
      if (prev) prev.addEventListener("click", () => step(-1));
      if (next) next.addEventListener("click", () => step(1));
    });
  }
  function gridHtml(list, listId, label, from) {
    from = from || 0;
    return list.map((c, i) => cardHtml(c, from + i, listId)).join("");
  }
  function initRoving(scope) {
    scope.querySelectorAll(".clp-grid, .clp-artist-grid").forEach(g => {
      if (!g.querySelector('.cv-card__link[tabindex="0"]')) { const f = g.querySelector(".cv-card__link"); if (f) f.tabIndex = 0; }
    });
  }

  /* ── Squelettes et états ──────────────────────────────────────────────── */
  function skeleton(kind) {
    const card = '<span class="cv-skel clp-skel-row__card"></span>';
    const row = `<div class="clp-skel-row" aria-hidden="true"><span class="cv-skel clp-skel-row__t"></span><div class="clp-skel-row__track">${card.repeat(6)}</div></div>`;
    if (kind === "home") return `<div aria-busy="true"><span class="cv-skel clp-skel-hero" aria-hidden="true"></span>${row}${row}</div>`;
    if (kind === "artists") return typeof cvsSkeleton === "function" ? cvsSkeleton("people", 12) : row;
    if (kind === "list") return typeof cvsSkeleton === "function" ? cvsSkeleton("list", 4) : row;
    return typeof cvsSkeleton === "function" ? cvsSkeleton("wide", 12) : row;
  }
  function stateHtml(o) {
    if (typeof cvsState === "function") return cvsState(o);
    return `<div class="cv-empty" role="status"><p class="cv-empty__title">${E(o.title || "")}</p>${o.text ? `<p class="cv-empty__text">${E(o.text)}</p>` : ""}${o.action ? `<button type="button" class="cv-btn cv-btn--secondary cvs-state__action">${E(o.action)}</button>` : ""}</div>`;
  }
  function showState(o, onAction) {
    const c = content();
    if (!c) return;
    c.innerHTML = stateHtml(o);
    const b = c.querySelector(".cvs-state__action");
    if (b && onAction) b.addEventListener("click", onAction);
    if (b && o.kind === "error" && isTV()) b.focus();
  }
  function showLoadError() {
    showState({ kind: "error", title: "Clips indisponibles", text: "La liste des clips n'a pas pu être chargée.", action: "Réessayer" }, () => render());
  }

  /* ══ ACCUEIL ═══════════════════════════════════════════════════════════ */
  function topArtists(n) {
    return S.artists.filter(a => !a.unknown).sort((a, b) => b.n - a.n || a.name.localeCompare(b.name, "fr")).slice(0, n);
  }
  function featured() {
    const r = rng(S.seed + 1);
    const picks = [], seen = new Set();
    const take = c => { if (!c || seen.has(c.mk) || (c.art && c.art.unknown)) return; picks.push(c); seen.add(c.mk); };
    S.all.filter(c => c.added).sort(byNew).slice(0, 10).forEach(c => { if (picks.length < 2) take(c); });
    shuffle(S.artists.filter(a => a.n >= 3 && !a.unknown), r).forEach(a => { if (picks.length < 5) take(a.clips[Math.floor(r() * a.clips.length)]); });
    shuffle(S.all, r).forEach(c => { if (picks.length < 5) take(c); });
    return picks;
  }
  function homeRows() {
    const r = rng(S.seed + 2);
    const rows = [];
    const seen = histGet().map(id => S.byId.get(id)).filter(Boolean).slice(0, 20);
    if (seen.length) rows.push({ id: "vus", title: "Vus récemment", list: seen, tool: { act: "hist-clear", label: "Effacer", icon: IC.close } });
    const fresh = S.all.filter(c => c.added).sort(byNew);
    if (fresh.length) rows.push({ id: "new", title: "Nouveautés", sub: "Les derniers clips arrivés dans la bibliothèque", list: fresh.slice(0, 24), more: "all:recent" });
    const sgr = sgRow();
    if (sgr) rows.push(sgr);
    const arts = topArtists(24);
    if (arts.length > 2) rows.push({ id: "artists", kind: "artists", title: "Artistes", sub: "Ceux qui ont le plus de clips", list: arts, more: "artists" });
    rows.push({ id: "random", title: "Au hasard", sub: "Une sélection différente à chaque visite", list: diverse(S.all, rng(S.randSeed), 24), tool: { act: "reshuffle", label: "Mélanger", icon: IC.shuffle } });
    const spots = shuffle(S.artists.filter(a => a.n >= 8 && !a.unknown), r).slice(0, 2)
      .map(a => ({ id: "spot-" + a.mk, title: tr("Le meilleur de {name}", { name: a.name }), sub: `${plural(a.n, "clip")}${a.gl ? " · " + a.gl : ""}`, list: shuffle(a.clips, r).slice(0, 20), more: "artist:" + a.mk }));
    const byG = new Map();
    S.all.forEach(c => { if (c.gk && c.gk !== "autre") { if (!byG.has(c.gk)) byG.set(c.gk, []); byG.get(c.gk).push(c); } });
    const genreRows = [...byG.entries()].filter(([, l]) => l.length >= 8).sort((a, b) => b[1].length - a[1].length)
      .map(([k, l]) => ({ id: "g-" + k, title: genreLabel(k), sub: plural(l.length, "clip"), list: diverse(l, r, 24), more: "all:g:" + k }));
    const up = S.all.filter(c => (c.energy != null && c.energy >= 0.72) || c.mood === "banger" || c.mood === "dance");
    const soft = S.all.filter(c => (c.energy != null && c.energy <= 0.45) || c.mood === "sad" || c.mood === "chill" || c.mood === "love");
    const moodRows = [];
    if (up.length >= 8) moodRows.push({ id: "up", title: "Ça bouge !", sub: "Les clips les plus énergiques", list: diverse(up, r, 24) });
    if (soft.length >= 8) moodRows.push({ id: "soft", title: "Tout en douceur", sub: "Ballades et clips plus calmes", list: diverse(soft, r, 24) });
    const byD = new Map();
    S.all.forEach(c => { if (c.year) { const d = Math.floor(c.year / 10) * 10; if (!byD.has(d)) byD.set(d, []); byD.get(d).push(c); } });
    const decades = [...byD.keys()].sort((a, b) => b - a);
    const decadeRows = decades.length > 1 ? decades.slice(1).filter(d => byD.get(d).length >= 8)
      .map(d => ({ id: "d-" + d, title: tr("Souvenirs des années {d}", { d }), sub: plural(byD.get(d).length, "clip"), list: diverse(byD.get(d), r, 24), more: "all:d:" + d })) : [];
    const lives = S.all.filter(c => LIVE_KINDS.has(c.kind));
    const sing = S.all.filter(c => c.kind === "Paroles");
    const order = [spots[0], genreRows[0], moodRows[0], genreRows[1], decadeRows[0], spots[1], moodRows[1], ...genreRows.slice(2), ...decadeRows.slice(1)];
    order.forEach(x => { if (x) rows.push(x); });
    if (sing.length >= 6) rows.push({ id: "sing", title: "Pour chanter", sub: "Les clips avec les paroles à l'écran", list: diverse(sing, r, 24), more: "all:k:lyrics" });
    if (lives.length >= 6) rows.push({ id: "live", title: "Lives & reprises", sub: "En concert, en acoustique ou repris par d'autres", list: diverse(lives, r, 24), more: "all:k:live" });
    return rows;
  }
  function exploreHtml() {
    const na = S.artists.filter(a => !a.unknown).length;
    return `<section class="clp-explore" aria-labelledby="clp-explore-t">
      <div><h2 id="clp-explore-t">Envie d'autre chose ?</h2><p>${tr("{clips} de {artists} à parcourir, ou de nouveaux clips à télécharger.", { clips: plural(S.all.length, "clip"), artists: plural(na, "artiste") })}</p></div>
      <div class="clp-explore__actions">
        <button type="button" class="cv-btn cv-btn--secondary" data-go="all:recent">${IC.grid}<span>Tous les clips</span></button>
        <button type="button" class="cv-btn cv-btn--ghost" data-act="request">${IC.download}<span>Télécharger</span></button>
      </div></section>`;
  }
  function renderHome() {
    const c = content();
    stopHero();
    S.cur = () => show("home", { fromNav: true });
    if (!S.all.length) {
      showState({ icon: "video", title: "Aucun clip pour l'instant", text: "Les clips ajoutés à la bibliothèque apparaîtront ici.", action: "Télécharger" }, openAdd);
      return;
    }
    const slides = featured();
    S.lists.hero = slides;
    S.histDirty = false;
    c.innerHTML = `<div class="clp-amb" aria-hidden="true"><img alt="" decoding="async"></div>`
      + (slides.length ? heroHtml(slides) : "")
      + homeRows().map(rowHtml).join("")
      + exploreHtml();
    bindRows(c);
    sgHomeSync();
    const h = c.querySelector(".clp-hero");
    if (h) heroInit(h, slides, S.heroI < slides.length ? S.heroI : 0);
    // TV, arrivée directe sur #/clips (aucune touche encore pressée) : le bandeau d'abord,
    // focus sur Lecture (le focus automatique de tv-nav a pu partir avant le chargement)
    if (h && isTV() && !S.touched && viewActive()) {
      const ae = document.activeElement, r = $("sidebar");
      if (!ae || ae === document.body || (view().contains(ae) && !(r && r.contains(ae)))) {
        const p = h.querySelector('[data-hero="play"].cv-btn');
        const v = view();
        if (v) {
          const top = h.getBoundingClientRect().top - v.getBoundingClientRect().top + v.scrollTop;
          v.scrollTop = Math.max(0, top - (parseFloat(getComputedStyle(v).paddingTop) || 0));
        }
        if (p) p.focus({ preventScroll: true });
      }
    }
  }
  function replaceRow(r) {
    const c = content();
    const old = c && c.querySelector(`.clp-row[data-list="${r.id}"]`);
    if (!old) return null;
    const tmp = document.createElement("div");
    tmp.innerHTML = rowHtml(r);
    const row = tmp.firstElementChild;
    old.replaceWith(row);
    bindRows(c);
    return row;
  }
  function refreshRecentRow() {
    if (!S.histDirty || !S.ready || S.tab !== "home" || S.page || S.q || !viewActive()) return;
    S.histDirty = false;
    const c = content();
    const seen = histGet().map(id => S.byId.get(id)).filter(Boolean).slice(0, 20);
    const old = c.querySelector('.clp-row[data-list="vus"]');
    if (!seen.length) { if (old) old.remove(); return; }
    const r = { id: "vus", title: "Vus récemment", list: seen, tool: { act: "hist-clear", label: "Effacer", icon: IC.close } };
    if (old) { replaceRow(r); return; }
    const tmp = document.createElement("div");
    tmp.innerHTML = rowHtml(r);
    const anchor = c.querySelector(".clp-hero") || c.querySelector(".clp-amb");
    if (anchor) anchor.after(tmp.firstElementChild); else c.prepend(tmp.firstElementChild);
    bindRows(c);
  }

  /* ── Bandeau « À la une » ────────────────────────────────────────────── */
  const H = { el: null, slides: [], i: -1, front: 0, timer: 0, previewT: 0, t0: 0, left: SLIDE_MS, hold: new Set(), user: false, sound: false, vid: null, io: null, start: 0 };
  function heroHtml(slides) {
    const many = slides.length > 1;
    // TV : les actions du bandeau forment une « rangée » (←/→ entre elles, contrat cvNav) et
    // Lecture est l'entrée de la page (tv-nav.js : button[data-nav-row][tabindex="0"])
    const tvRow = isTV() ? ' data-nav-row="clp-hero"' : "";
    const thumbs = many ? slides.map((c, i) => `<button type="button" role="tab" class="clp-hero__thumb" data-slide="${i}" aria-selected="false" tabindex="-1" aria-label="${E(`${c.title}, ${c.artistLabel}`)}"><img src="${API.mvThumbUrl(c.id)}" alt="" loading="lazy" decoding="async"><span class="clp-hero__bar" aria-hidden="true"><i></i></span></button>`).join("")
      + slides.map((c, i) => `<button type="button" role="tab" class="clp-hero__dot" data-slide="${i}" aria-selected="false" tabindex="-1" aria-label="${E(tr("À la une, {i} sur {n} : {title}", { i: i + 1, n: slides.length, title: c.title }))}"></button>`).join("") : "";
    return `<section class="clp-hero${many ? "" : " is-still"}" aria-roledescription="carrousel" aria-label="À la une">
      <div class="clp-hero__media" data-hero="play">
        <img class="clp-hero__img" alt="" decoding="async"><img class="clp-hero__img" alt="" decoding="async">
        <video class="clp-hero__video" muted playsinline preload="none" tabindex="-1" aria-hidden="true"></video>
        <div class="clp-hero__scrim"></div>
      </div>
      <div class="clp-hero__body">
        <p class="clp-hero__kicker"></p>
        <h2 class="clp-hero__title" data-no-tr></h2>
        <button type="button" class="clp-hero__artist" data-hero="artist"></button>
        <p class="clp-hero__meta"></p>
        <div class="clp-hero__actions">
          <button type="button" class="cv-btn cv-btn--play" data-hero="play"${tvRow}${tvRow ? ' tabindex="0"' : ""}>${IC.play}<span>Lecture</span></button>
          <button type="button" class="cv-btn cv-btn--secondary clp-hero__shuffle" data-hero="shuffle" aria-label="Lecture aléatoire"${tvRow}>${IC.shuffle}<span class="clp-lbl-long">Lecture aléatoire</span><span class="clp-lbl-short" aria-hidden="true">Aléatoire</span></button>
          <button type="button" class="cv-iconbtn" data-hero="add" aria-label="Ajouter à une playlist" title="Ajouter à une playlist"${tvRow}>${IC.plus}</button>
          <button type="button" class="cv-iconbtn" data-hero="menu" aria-haspopup="menu" aria-label="Plus d'actions" title="Plus d'actions"${tvRow}>${IC.more}</button>
        </div>
      </div>
      <div class="clp-hero__ctrl">
        ${many ? `<div class="clp-hero__rail" role="tablist" aria-label="Choisir le clip à la une">${thumbs}</div>` : ""}
        <div class="clp-hero__btns">
          ${many ? `<button type="button" class="cv-iconbtn cv-iconbtn--sm clp-hero__pause" data-hero="pause" aria-pressed="false" aria-label="Mettre en pause" title="Mettre en pause">${IC.pause}</button>` : ""}
          <button type="button" class="cv-iconbtn cv-iconbtn--sm clp-hero__sound" data-hero="sound" aria-pressed="false" aria-label="Activer le son de l'aperçu" title="Activer le son" hidden>${IC.soundOff}</button>
        </div>
      </div>
    </section>`;
  }
  // Pas de défilement automatique : survol, focus, menu, son, pause demandée, mouvement réduit…
  const heroHeld = () => H.hold.size > 0 || H.user || H.sound || H.slides.length < 2 || reduced();
  function heroChange(fn) {
    if (!H.el) { fn(); return; }
    const was = heroHeld();
    fn();
    const now = heroHeld();
    if (!was && now) {
      H.left = Math.max(1500, H.left - (Date.now() - H.t0));
      clearTimeout(H.timer);
      H.el.classList.add("is-paused");
    } else if (was && !now) heroArm();
  }
  const heroHold = (why, on) => heroChange(() => { if (on) H.hold.add(why); else H.hold.delete(why); });
  function heroArm() {
    clearTimeout(H.timer);
    if (!H.el) return;
    if (heroHeld()) { H.el.classList.add("is-paused"); return; }
    H.el.classList.remove("is-paused");
    H.t0 = Date.now();
    H.timer = setTimeout(() => heroGo(H.i + 1), H.left);
  }
  function previewOK() {
    if (isTV() || reduced() || docEl.classList.contains("perf")) return false;
    if (navigator.connection && navigator.connection.saveData) return false;
    if (!(window.matchMedia && matchMedia("(min-width: 1024px) and (hover: hover) and (pointer: fine)").matches)) return false;
    return viewActive() && !playerActive() && !document.hidden && !S.q;
  }
  function heroInit(el, slides, start) {
    stopHero();
    H.el = el; H.slides = slides; H.i = -1; H.front = 0; H.left = SLIDE_MS;
    H.hold = new Set(); H.user = false; H.sound = false;
    H.vid = el.querySelector(".clp-hero__video");
    el.style.setProperty("--clp-slide-dur", SLIDE_MS + "ms");
    el.addEventListener("click", heroClick);
    el.addEventListener("pointerenter", e => { if (e.pointerType === "mouse") heroHold("hover", true); });
    el.addEventListener("pointerleave", () => heroHold("hover", false));
    el.addEventListener("focusin", () => heroHold("focus", true));
    el.addEventListener("focusout", e => { if (!el.contains(e.relatedTarget)) heroHold("focus", false); });
    const rail = el.querySelector(".clp-hero__rail");
    if (rail) rail.addEventListener("keydown", heroRailKeys);
    const v = H.vid;
    v.addEventListener("loadedmetadata", () => {
      const d = v.duration;
      H.start = isFinite(d) && d > 40 ? Math.min(Math.max(12, d * 0.3), d - 25) : 0;
      if (H.start) { try { v.currentTime = H.start; } catch (_) {} }
    });
    v.addEventListener("playing", () => {
      if (!H.el || !v.getAttribute("src")) return;
      H.el.classList.add("has-video");
      const sb = H.el.querySelector(".clp-hero__sound");
      if (sb) sb.hidden = false;
    });
    v.addEventListener("ended", () => { try { v.currentTime = H.start; v.play().catch(() => {}); } catch (_) {} });
    v.addEventListener("error", () => { if (v.getAttribute("src")) stopHeroVideo(); });
    // Hors de l'écran (page défilée) : plus de rotation ni de vidéo
    if ("IntersectionObserver" in window) {
      H.io = new IntersectionObserver(ents => {
        const vis = ents.some(x => x.isIntersecting);
        const was = H.hold.has("offscreen");
        heroHold("offscreen", !vis);
        if (!vis) stopHeroVideo(); else if (was && !v.getAttribute("src")) schedulePreview(500);
      }, { threshold: 0.3 });
      H.io.observe(el);
    }
    if (!viewActive()) H.hold.add("view");
    if (playerActive()) H.hold.add("player");
    heroGo(start || 0, true);
  }
  function stopHeroVideo() {
    const v = H.vid;
    if (!v) return;
    if (H.el) H.el.classList.remove("has-video");
    try { v.pause(); } catch (_) {}
    if (v.getAttribute("src")) { v.removeAttribute("src"); try { v.load(); } catch (_) {} }
    const sb = H.el && H.el.querySelector(".clp-hero__sound");
    if (sb && !H.sound) sb.hidden = true;
  }
  function stopHero() {
    clearTimeout(H.timer); clearTimeout(H.previewT);
    stopHeroVideo();
    if (H.io) { try { H.io.disconnect(); } catch (_) {} H.io = null; }
    H.el = null; H.vid = null; H.slides = [];
  }
  function schedulePreview(ms) {
    clearTimeout(H.previewT);
    if (H.el && previewOK() && !CP.card && !H.hold.has("offscreen") && !H.hold.has("menu") && !(H.user && !H.sound)) H.previewT = setTimeout(startHeroVideo, ms);
  }
  function startHeroVideo() {
    const v = H.vid, c = H.slides[H.i];
    if (!v || !c || !previewOK() || CP.card || H.hold.has("offscreen")) return;
    v.muted = !H.sound;
    v.volume = 0.7;
    H.start = 0;
    v.src = API.mvStreamUrl(c.id);
    const p = v.play();
    if (p && p.catch) p.catch(() => {});
  }
  function heroGo(i, first) {
    if (!H.el || !H.slides.length) return;
    const n = H.slides.length;
    i = ((i % n) + n) % n;
    if (i === H.i && !first) return;
    H.i = i; S.heroI = i;
    const c = H.slides[i], el = H.el;
    stopHeroVideo();
    clearTimeout(H.timer); clearTimeout(H.previewT);
    const imgs = el.querySelectorAll(".clp-hero__img");
    const nxt = imgs[first ? 0 : 1 - H.front], prv = imgs[first ? 1 : H.front];
    H.front = first ? 0 : 1 - H.front;
    const src = API.mvThumbUrl(c.id);
    const shown = () => { nxt.classList.add("is-active"); prv.classList.remove("is-active"); };
    nxt.onload = shown;
    nxt.onerror = () => { nxt.removeAttribute("src"); shown(); };
    nxt.src = src;
    if (nxt.complete && nxt.naturalWidth) shown();
    const fill = () => {
      if (!H.el || H.i !== i) return;
      const kick = el.querySelector(".clp-hero__kicker");
      kick.innerHTML = `<span>À la une</span>${c.isNew ? '<span class="cv-badge cv-badge--new">Nouveau</span>' : ""}`;
      el.querySelector(".clp-hero__title").textContent = c.title;
      const ab = el.querySelector(".clp-hero__artist");
      const la = c.linkArt;
      ab.innerHTML = `<img alt="" decoding="async"><span data-no-tr></span>`;
      ab.querySelector("span").textContent = c.artistLabel;
      ab.disabled = !la;
      if (la) ab.setAttribute("aria-label", tr("Voir les clips de {name}", { name: la.name })); else ab.removeAttribute("aria-label");
      const im = ab.querySelector("img");
      if (la && la.photo) {
        im.addEventListener("error", () => im.remove());
        im.src = API.musicArtistImg(la.photo);
      } else im.remove();
      const meta = [c.year || "", c.gk ? genreLabel(c.gk) : "", kindLabel(c.kind), ago(c.added), la && la.n > 1 ? trn(la.n, "{n} clip de l'artiste", "{n} clips de l'artiste", { n: fmtN(la.n) }) : ""].filter(Boolean);
      el.querySelector(".clp-hero__meta").innerHTML = meta.map(E).join('<span class="clp-dot" aria-hidden="true">·</span>');
      el.setAttribute("aria-label", tr("À la une : {title}, {artist}", { title: c.title, artist: c.artistLabel }));
      el.classList.remove("is-switching");
    };
    if (first || reduced()) fill(); else { el.classList.add("is-switching"); setTimeout(fill, 200); }
    const amb = content() && content().querySelector(".clp-amb");
    if (amb) {
      const im = amb.querySelector("img");
      im.onload = () => amb.classList.add("is-on");
      im.src = src;
    }
    el.querySelectorAll("[data-slide]").forEach(b => {
      const on = +b.dataset.slide === i;
      b.setAttribute("aria-selected", on ? "true" : "false");
      b.tabIndex = on ? 0 : -1;
    });
    el.querySelectorAll(".clp-hero__bar i").forEach(x => { x.style.animation = "none"; void x.offsetWidth; x.style.animation = ""; });
    H.left = SLIDE_MS;
    heroArm();
    schedulePreview(first ? 1500 : 1200);
  }
  function heroList() {
    const c = H.slides[H.i];
    const rest = H.slides.slice(H.i + 1).concat(H.slides.slice(0, H.i));
    const ids = new Set(H.slides.map(x => x.id));
    return [c].concat(rest, diverse(S.all.filter(x => !ids.has(x.id)), rng(S.seed + 9), 60));
  }
  function setUserPause(on) {
    heroChange(() => { H.user = on; });
    const b = H.el && H.el.querySelector(".clp-hero__pause");
    if (b) {
      b.setAttribute("aria-pressed", on ? "true" : "false");
      b.innerHTML = on ? IC.play : IC.pause;
      b.setAttribute("aria-label", on ? "Reprendre" : "Mettre en pause");
      b.title = on ? "Reprendre" : "Mettre en pause";
    }
    if (on && !H.sound) { try { H.vid.pause(); } catch (_) {} }
    else if (!on && H.vid && H.vid.getAttribute("src")) { const p = H.vid.play(); if (p && p.catch) p.catch(() => {}); }
    else if (!on) schedulePreview(400);
  }
  function setSound(on) {
    heroChange(() => { H.sound = on; });
    const v = H.vid;
    if (v) { v.muted = !on; if (on && v.paused && v.getAttribute("src")) { const p = v.play(); if (p && p.catch) p.catch(() => {}); } }
    const b = H.el && H.el.querySelector(".clp-hero__sound");
    if (b) {
      b.setAttribute("aria-pressed", on ? "true" : "false");
      b.innerHTML = on ? IC.soundOn : IC.soundOff;
      b.setAttribute("aria-label", on ? "Couper le son de l'aperçu" : "Activer le son de l'aperçu");
      b.title = on ? "Couper le son" : "Activer le son";
    }
  }
  function heroClick(e) {
    const b = e.target.closest("[data-hero], [data-slide]");
    if (!b || !H.el || !H.el.contains(b)) return;
    if (b.dataset.slide != null) { heroGo(+b.dataset.slide); return; }
    const c = H.slides[H.i];
    if (!c) return;
    const act = b.dataset.hero;
    if (act === "play") play(heroList(), 0, tr("À la une"));
    else if (act === "shuffle") playShuffled(S.all, tr("Lecture aléatoire"), c);
    else if (act === "add") addToPlaylist(c);
    else if (act === "menu") openMenu(c, b, { list: heroList(), i: 0, name: tr("À la une") }, { kbd: e.detail === 0 });
    else if (act === "artist") { if (c.linkArt) openArtist(c.linkArt.mk); }
    else if (act === "pause") setUserPause(!H.user);
    else if (act === "sound") setSound(!H.sound);
  }
  function heroRailKeys(e) {
    // TV : la navigation spatiale a déjà déplacé le focus → la sélection le suit
    if (e.defaultPrevented) {
      const a = document.activeElement;
      if (a && a.dataset && a.dataset.slide != null && e.currentTarget.contains(a)) heroGo(+a.dataset.slide);
      return;
    }
    const tabs = [...e.currentTarget.querySelectorAll("[data-slide]")].filter(x => x.offsetParent !== null);
    const i = tabs.indexOf(document.activeElement);
    if (i < 0) return;
    let t = null;
    if (e.key === "ArrowRight") t = tabs[(i + 1) % tabs.length];
    else if (e.key === "ArrowLeft") t = tabs[(i - 1 + tabs.length) % tabs.length];
    else if (e.key === "Home") t = tabs[0];
    else if (e.key === "End") t = tabs[tabs.length - 1];
    if (!t) return;
    e.preventDefault(); e.stopPropagation();
    t.focus();
    heroGo(+t.dataset.slide);
  }

  /* ── Aperçu au survol d'une carte (ordinateur) ───────────────────────── */
  const CP = { card: null, pending: null, t: 0, vid: null };
  function startCardPreview(card) {
    stopCardPreview();
    const id = card.dataset.cid, art = card.querySelector(".cv-card__art");
    if (!id || !art || !previewOK()) return;
    const v = document.createElement("video");
    v.className = "clp-card__video";
    v.muted = true; v.playsInline = true; v.preload = "metadata"; v.tabIndex = -1;
    v.setAttribute("aria-hidden", "true");
    const bar = document.createElement("span");
    bar.className = "clp-card__pbar";
    bar.innerHTML = "<i></i>";
    let start = 0;
    v.addEventListener("loadedmetadata", () => {
      const d = v.duration;
      if (isFinite(d) && d > 30) { start = Math.min(Math.max(10, d * 0.32), d - 22); try { v.currentTime = start; } catch (_) {} }
    });
    v.addEventListener("playing", () => { if (CP.vid === v) { v.classList.add("is-on"); card.classList.add("is-previewing"); } });
    v.addEventListener("timeupdate", () => {
      const p = Math.min(1, Math.max(0, (v.currentTime - start) / 20));
      bar.style.setProperty("--p", p.toFixed(3));
      if (v.currentTime - start > 20) { try { v.currentTime = start; } catch (_) {} }
    });
    v.addEventListener("error", () => { if (CP.vid === v) stopCardPreview(); });
    art.appendChild(v);
    art.appendChild(bar);
    CP.card = card; CP.vid = v;
    heroHold("card", true);
    stopHeroVideo();
    v.src = API.mvStreamUrl(id);
    const p = v.play();
    if (p && p.catch) p.catch(() => {});
  }
  function stopCardPreview() {
    clearTimeout(CP.t); CP.pending = null;
    const v = CP.vid, card = CP.card;
    CP.vid = null; CP.card = null;
    if (v) { try { v.pause(); } catch (_) {} v.removeAttribute("src"); try { v.load(); } catch (_) {} v.remove(); }
    if (card) { card.classList.remove("is-previewing"); const b = card.querySelector(".clp-card__pbar"); if (b) b.remove(); }
    if (H.el && H.hold.has("card")) { heroHold("card", false); schedulePreview(700); }
  }

  /* ══ TOUS LES CLIPS ════════════════════════════════════════════════════ */
  const SORTS = [["recent", "Récents"], ["az", "A → Z"], ["artist", "Artiste"], ["random", "Au hasard"]];
  function allList() {
    let l = S.all;
    if (S.fGenre) l = l.filter(c => c.gk === S.fGenre);
    if (S.fDecade) l = l.filter(c => c.year && Math.floor(c.year / 10) * 10 === S.fDecade);
    if (S.fKind === "live") l = l.filter(c => LIVE_KINDS.has(c.kind));
    else if (S.fKind === "lyrics") l = l.filter(c => c.kind === "Paroles");
    else if (S.fKind === "new") l = l.filter(c => c.isNew);
    l = l.slice();
    if (S.sort === "az") l.sort((a, b) => a.title.localeCompare(b.title, "fr", { sensitivity: "base" }));
    else if (S.sort === "artist") l.sort((a, b) => (a.art ? a.art.name : a.pa).localeCompare(b.art ? b.art.name : b.pa, "fr", { sensitivity: "base" }) || (b.year - a.year) || a.title.localeCompare(b.title, "fr"));
    else if (S.sort === "random") l = shuffle(l, rng(S.seed + 3));
    else l.sort(byNew);
    return l;
  }
  function chipsHtml() {
    const cnt = (f) => S.all.filter(f).length;
    const gk = new Map();
    S.all.forEach(c => { if (c.gk && c.gk !== "autre") gk.set(c.gk, (gk.get(c.gk) || 0) + 1); });
    const genres = [...gk.entries()].filter(([, n]) => n >= 3).sort((a, b) => b[1] - a[1]);
    const dk = new Map();
    S.all.forEach(c => { if (c.year) { const d = Math.floor(c.year / 10) * 10; dk.set(d, (dk.get(d) || 0) + 1); } });
    const decs = [...dk.entries()].filter(([, n]) => n >= 3).sort((a, b) => b[0] - a[0]);
    const chip = (f, label, n, on) => `<button type="button" class="cv-chip" data-f="${E(f)}" aria-pressed="${on ? "true" : "false"}">${E(label)}<span class="cv-chip__count">${fmtN(n)}</span></button>`;
    const parts = [];
    const nNew = cnt(c => c.isNew), nLive = cnt(c => LIVE_KINDS.has(c.kind)), nLyr = cnt(c => c.kind === "Paroles");
    if (nNew) parts.push(chip("k:new", "Nouveautés", nNew, S.fKind === "new"));
    if (nLive) parts.push(chip("k:live", "Lives & reprises", nLive, S.fKind === "live"));
    if (nLyr) parts.push(chip("k:lyrics", "Avec paroles", nLyr, S.fKind === "lyrics"));
    if (genres.length) { if (parts.length) parts.push('<span class="clp-chips__sep" aria-hidden="true"></span>'); genres.forEach(([k, n]) => parts.push(chip("g:" + k, genreLabel(k), n, S.fGenre === k))); }
    if (decs.length > 1) { parts.push('<span class="clp-chips__sep" aria-hidden="true"></span>'); decs.forEach(([d, n]) => parts.push(chip("d:" + d, tr("Années {d}", { d }), n, S.fDecade === d))); }
    return parts.length ? `<div class="clp-chips" role="group" aria-label="Filtrer les clips">${parts.join("")}</div>` : "";
  }
  function renderAll() {
    S.cur = () => show("all", { fromNav: true });
    const c = content();
    c.innerHTML = `<div class="clp-tools">
        <div class="cv-seg" role="tablist" aria-label="Trier les clips">${SORTS.map(([k, l]) => `<button type="button" class="cv-seg__item" role="tab" data-sort="${k}" aria-selected="${S.sort === k}" tabindex="${S.sort === k ? 0 : -1}">${E(l)}</button>`).join("")}</div>
        <div class="clp-tools__end">
          <span class="clp-tools__count" id="clp-all-count" aria-live="polite"></span>
          <button type="button" class="cv-btn cv-btn--secondary cv-btn--sm" data-act="all-play">${IC.play}<span>Tout lire</span></button>
          <button type="button" class="cv-btn cv-btn--secondary cv-btn--sm" data-act="all-shuffle">${IC.shuffle}<span>Aléatoire</span></button>
        </div>
      </div>
      ${chipsHtml()}
      <div class="clp-grid" role="list" data-list="all" aria-label="Tous les clips"></div>
      <div class="clp-sentinel" aria-hidden="true"></div>
      <div class="clp-more-wrap"><button type="button" class="cv-btn cv-btn--secondary" data-act="more" hidden>Afficher plus de clips</button></div>`;
    fillAll();
  }
  function fillAll() {
    const c = content();
    const grid = c.querySelector('.clp-grid[data-list="all"]');
    if (!grid) return;
    const list = allList();
    S.lists.all = list;
    S.shown = Math.min(PAGE, list.length);
    grid.innerHTML = list.length ? gridHtml(list.slice(0, S.shown), "all") : "";
    const cnt = $("clp-all-count");
    const f = S.fGenre ? genreLabel(S.fGenre) : S.fDecade ? tr("années {d}", { d: S.fDecade }) : S.fKind === "live" ? tr("lives & reprises") : S.fKind === "lyrics" ? tr("avec paroles") : S.fKind === "new" ? tr("nouveautés") : "";
    if (cnt) cnt.textContent = plural(list.length, "clip") + (f ? ` · ${f}` : "");
    if (!list.length) grid.innerHTML = `<div class="clp-grid__empty">${stateHtml({ icon: "video", title: "Aucun clip avec ces filtres", text: "Retire un filtre pour en voir davantage." })}</div>`;
    initRoving(c);
    updateMore();
    watchSentinel();
  }
  function appendMore() {
    const list = S.lists.all || [];
    const grid = content() && content().querySelector('.clp-grid[data-list="all"]');
    if (!grid || S.shown >= list.length) return;
    const next = Math.min(list.length, S.shown + PAGE);
    grid.insertAdjacentHTML("beforeend", gridHtml(list.slice(S.shown, next), "all", "", S.shown));
    S.shown = next;
    updateMore();
  }
  function updateMore() {
    const b = content() && content().querySelector('[data-act="more"]');
    const list = S.lists.all || [];
    if (b) { b.hidden = S.shown >= list.length; b.textContent = tr("Afficher plus de clips ({n})", { n: fmtN(list.length - S.shown) }); }
  }
  let _sentIO = null;
  function watchSentinel() {
    if (_sentIO) { try { _sentIO.disconnect(); } catch (_) {} _sentIO = null; }
    const s = content() && content().querySelector(".clp-sentinel");
    if (!s || !("IntersectionObserver" in window)) return;
    _sentIO = new IntersectionObserver(ents => { if (ents.some(x => x.isIntersecting)) appendMore(); }, { root: view(), rootMargin: "900px 0px" });
    _sentIO.observe(s);
  }

  /* ══ ARTISTES ══════════════════════════════════════════════════════════ */
  function renderArtists() {
    S.cur = () => show("artists", { fromNav: true });
    const c = content();
    const list = S.artists.slice().sort((a, b) => (a.unknown - b.unknown) || (S.artSort === "az"
      ? a.name.localeCompare(b.name, "fr", { sensitivity: "base" }) : (b.n - a.n || a.name.localeCompare(b.name, "fr"))));
    S.lists.artistsAll = list;
    c.innerHTML = `<div class="clp-tools">
        <div class="cv-seg" role="tablist" aria-label="Trier les artistes">
          <button type="button" class="cv-seg__item" role="tab" data-asort="count" aria-selected="${S.artSort === "count"}" tabindex="${S.artSort === "count" ? 0 : -1}">Les plus fournis</button>
          <button type="button" class="cv-seg__item" role="tab" data-asort="az" aria-selected="${S.artSort === "az"}" tabindex="${S.artSort === "az" ? 0 : -1}">A → Z</button>
        </div>
        <div class="clp-tools__end"><span class="clp-tools__count">${plural(list.filter(a => !a.unknown).length, "artiste")}</span></div>
      </div>
      <div class="clp-artist-grid" role="list" aria-label="Artistes">${list.map((a, i) => artistCardHtml(a, i, "artists")).join("")}</div>`;
    initRoving(c);
  }

  /* ══ PAGE D'ARTISTE ════════════════════════════════════════════════════ */
  function navInto(thunk) {
    const v = view(), y = v ? v.scrollTop : 0;
    const back = S.cur || (() => show(S.tab, { fromNav: true }));
    if (!window._navApplying && typeof window.navPush === "function") {
      window.navPush(() => { back(); requestAnimationFrame(() => { const vv = view(); if (vv) vv.scrollTop = y; }); });
    }
    S.cur = thunk;
  }
  function goBack() {
    if (window._navStack && window._navStack.length && typeof window.navBack === "function") window.navBack();
    else show(S.tab);
  }
  function openArtist(mk, opts) {
    opts = opts || {};
    const a = S.byMk.get(mk);
    if (!a) return;
    closeMenu(); stopCardPreview();
    if (S.q) clearSearch(false);
    if (!opts.noPush) navInto(() => openArtist(mk, { noPush: true }));
    else S.cur = () => openArtist(mk, { noPush: true });
    S.page = { type: "artist", mk };
    stopHero();
    const clips = a.clips.slice().sort((x, y) => (y.year - x.year) || (y.added - x.added));
    S.lists.artist = clips;
    const bg = clips[0] ? API.mvThumbUrl(clips[0].id) : "";
    const years = a.y0 ? (a.y0 === a.y1 ? String(a.y0) : `${a.y0} – ${a.y1}`) : "";
    const c = content();
    c.innerHTML = `<button type="button" class="cv-btn cv-btn--ghost cv-btn--sm clp-back" data-act="back">${IC.back}<span>Retour</span></button>
      <header class="clp-ahead">
        ${bg ? `<img class="clp-ahead__bg" src="${bg}" alt="" aria-hidden="true">` : ""}
        <div class="clp-ahead__photo"><span class="clp-artist__ph" style="--h:${hue(a.name)}" aria-hidden="true">${E(initials(a.name))}</span><img class="clp-ahead__img" src="${API.musicArtistImg(a.photo || a.raw)}" data-fb="${E(bg)}" alt=""></div>
        <div class="clp-ahead__text">
          <p class="clp-ahead__kicker">Artiste</p>
          <h2 class="clp-ahead__name" data-no-tr>${E(a.name)}</h2>
          <p class="clp-ahead__meta">${[plural(a.n, "clip"), a.gl, years].filter(Boolean).map(E).join(" · ")}</p>
          <div class="clp-ahead__actions">
            <button type="button" class="cv-btn cv-btn--play" data-act="artist-play">${IC.play}<span>Lecture</span></button>
            <button type="button" class="cv-btn cv-btn--secondary" data-act="artist-shuffle">${IC.shuffle}<span>Aléatoire</span></button>
          </div>
        </div>
      </header>
      <h3 class="clp-h2">Tous ses clips</h3>
      <div class="clp-grid" role="list" data-list="artist" aria-label="${E(tr("Clips de {name}", { name: a.name }))}">${gridHtml(clips, "artist")}</div>
      <div class="clp-sgart" data-mk="${E(a.mk)}"></div>
      <div class="clp-similar" data-mk="${E(a.mk)}"></div>`;
    const img = c.querySelector(".clp-ahead__img");
    if (img) {
      img.addEventListener("error", () => { if (img.dataset.fb && !img._fb) { img._fb = 1; img.src = img.dataset.fb; } else img.remove(); });
    }
    initRoving(c);
    if (!opts.noFocus && !opts.noPush) { const p = c.querySelector('[data-act="artist-play"]'); if (p && (isTV() || document.activeElement === document.body)) p.focus({ preventScroll: true }); }
    const v = view();
    if (v && !opts.keepScroll) v.scrollTop = 0;
    sgArtist(a);
    similar(a);
  }
  function similar(a) {
    const r = rng(S.seed + 5);
    const done = list => {
      const box = content() && content().querySelector(`.clp-similar[data-mk="${CSS.escape(a.mk)}"]`);
      if (!box) return;
      const ids = new Set([a.mk]);
      const pick = [];
      (list || []).forEach(x => { const b = S.byKey.get(keyOf(x && x.name)); if (b && !ids.has(b.mk) && !b.unknown) { ids.add(b.mk); pick.push(b); } });
      if (pick.length < 60 && a.gk) shuffle(S.artists.filter(b => b.gk === a.gk && !ids.has(b.mk) && !b.unknown), r).slice(0, 60 - pick.length).forEach(b => { ids.add(b.mk); pick.push(b); });
      if (!pick.length) return;
      const related = pick.slice(0, 60); let shown = 24;
      const paint = () => {
        S.lists.sim = related;
        box.innerHTML = `<section class="clp-discovery"><div class="clp-discovery__head"><div><h2>Artistes du même style</h2><p>Continue ta découverte parmi les artistes de ta bibliothèque.</p></div><span class="clp-discovery__count">${plural(related.length, "artiste")}</span></div><div class="clp-artist-grid" role="list" data-list="sim">${related.slice(0, shown).map((b, i) => artistCardHtml(b, i, "sim")).join("")}</div>${shown < related.length ? '<button type="button" class="cv-btn cv-btn--secondary clp-discovery__more">Afficher davantage d’artistes</button>' : ""}</section>`;
        initRoving(box);
        box.querySelector(".clp-discovery__more")?.addEventListener("click", () => { shown += 24; paint(); });
      };
      paint();
    };
    if (API.musicArtistSimilar) API.musicArtistSimilar(a.name).then(done).catch(() => done([]));
    else done([]);
  }

  /* ══ RECHERCHE INSTANTANÉE ═════════════════════════════════════════════
     Le champ est celui de la barre du HAUT (contrat CS1, app.js) : sur cette page il
     cherche dans les clips — en place sur ordinateur (CV_SEARCH.musicvideo.query),
     dans le panneau de recherche sur téléphone, tablette et TV (….find). */
  function findClips(q) {
    const nq = norm(q), toks = nq.split(" ").filter(Boolean);
    if (!toks.length) return [];
    // Titre qui commence par la recherche, puis artiste, puis titre ou artiste qui la contient
    const rank = x => { const t = norm(x.title), a = norm(x.artistLabel); return t.indexOf(nq) === 0 ? 0 : a.indexOf(nq) === 0 ? 1 : t.indexOf(nq) > 0 ? 2 : a.indexOf(nq) > 0 ? 3 : 4; };
    return S.all.filter(x => toks.every(t => x.search.indexOf(t) >= 0)).sort((x, y) => rank(x) - rank(y) || byNew(x, y));
  }
  function findArtists(q) {
    const toks = norm(q).split(" ").filter(Boolean);
    if (!toks.length) return [];
    return S.artists.filter(a => !a.unknown && toks.every(t => a.key.indexOf(t) >= 0)).sort((a, b) => b.n - a.n);
  }
  function runSearch(q) {
    const prev = S.q;
    S.q = q.length >= 2 ? q : "";
    if (S.q) { closeMenu(); stopCardPreview(); stopHero(); renderSearch(); }
    else if (prev) restoreAfterSearch();
  }
  function restoreAfterSearch() {
    if (S.cur) S.cur(); else render();
  }
  function clearSearch(restore) {
    clearTimeout(S.qT);
    const had = !!S.q;
    S.q = "";
    // Le champ du haut suit (onglet, artiste ouvert pendant une recherche…)
    if (had && typeof window.cvSearchSync === "function") window.cvSearchSync("musicvideo", "");
    if (restore && had) restoreAfterSearch();
  }
  function renderSearch() {
    const c = content();
    if (!S.ready) {
      c.innerHTML = skeleton("grid");
      load().then(() => { if (S.q) renderSearch(); }).catch(showLoadError);
      return;
    }
    const q = S.q;
    const clips = findClips(q);
    const arts = findArtists(q).slice(0, 16);
    S.lists.search = clips;
    if (!clips.length && !arts.length) {
      showState({ icon: "search", title: "Aucun clip trouvé", text: tr("Rien ne correspond à « {q} ». Tu peux le chercher sur YouTube et le télécharger dans la bibliothèque.", { q }), action: "Télécharger ce clip" }, () => openAdd(q));
      live(tr("Aucun clip pour {q}", { q }));
      return;
    }
    const lim = 96;
    const nClips = `<b>${plural(clips.length, "clip")}</b>`;
    c.innerHTML = `<p class="clp-results__count">${arts.length
        ? tr("{clips} et {artists} pour « {q} »", { clips: nClips, artists: `<b>${plural(arts.length, "artiste")}</b>`, q: E(q) })
        : tr("{clips} pour « {q} »", { clips: nClips, q: E(q) })}</p>`
      + (arts.length ? rowHtml({ id: "s-art", kind: "artists", title: "Artistes", list: arts }) : "")
      + (clips.length ? `<h2 class="clp-h2">Clips</h2><div class="clp-grid" role="list" data-list="search" aria-label="Résultats">${gridHtml(clips.slice(0, lim), "search")}</div>` : "")
      + (clips.length > lim ? `<p class="clp-results__count">${tr("… et {x}. Précise ta recherche pour les voir.", { x: plural(clips.length - lim, "autre clip", "autres clips") })}</p>` : "");
    bindRows(c);
    initRoving(c);
    scrollToContent(false);
    live(trn(clips.length, "{n} clip trouvé", "{n} clips trouvés", { n: fmtN(clips.length) }));
  }

  /* ══ PLAYLISTS DE CLIPS ════════════════════════════════════════════════ */
  function plCardHtml(p, i) {
    const cover = p.cover_id ? `<img class="cv-card__img" src="${API.mvThumbUrl(p.cover_id)}" alt="" loading="lazy" decoding="async">` : "";
    return `<div class="cv-card cv-card--landscape clp-plcard" data-pl="${E(p.id)}" role="listitem">`
      + `<a class="cv-card__link" href="#" tabindex="-1" data-nav-col="${i}" data-focus-id="clp-pl-${E(p.id)}" aria-label="${E(tr("Ouvrir la playlist {name}, {n}", { name: p.name, n: plural(p.count || 0, "clip") }))}">`
      + `<div class="cv-card__art${cover ? " is-loading" : ""}">${cover || `<div class="cv-card__fallback clp-fb" style="--h:${hue(p.name)}"><span data-no-tr>${E(p.name)}</span></div>`}`
      + `<span class="clp-plcard__count cv-badge cv-badge--tech">${plural(p.count || 0, "clip")}</span></div>`
      + `<div class="cv-card__title" data-no-tr>${E(p.name)}</div><div class="cv-card__meta"><span>Playlist de clips</span></div></a></div>`;
  }
  function renderPlaylists() {
    S.cur = () => show("playlists", { fromNav: true });
    const c = content();
    c.innerHTML = skeleton("grid");
    API.plList("video").then(list => {
      if (S.tab !== "playlists" || S.page || S.q) return;
      list = list || [];
      c.innerHTML = `<form class="clp-plnew" data-form="plnew">
          <label class="cv-field cv-focus-field"><span class="cv-sr-only">Nom de la nouvelle playlist de clips</span><input id="clp-plname" placeholder="Nouvelle playlist de clips" maxlength="80" autocomplete="off"></label>
          <button type="submit" class="cv-btn cv-btn--accent">${IC.plus}<span>Créer</span></button>
        </form>`
        + (list.length ? `<div class="clp-grid" role="list" aria-label="Mes playlists de clips">${list.map(plCardHtml).join("")}</div>`
          : stateHtml({ icon: "video", title: "Aucune playlist de clips", text: "Crée-en une ci-dessus, puis ajoute des clips avec le bouton « Plus d'actions » d'une vignette." }));
      initRoving(c);
    }).catch(() => showState({ kind: "error", title: "Playlists indisponibles", text: "Le serveur n'a pas répondu.", action: "Réessayer" }, () => renderPlaylists()));
  }
  function openPlaylist(id, opts) {
    opts = opts || {};
    closeMenu(); stopCardPreview();
    if (!opts.noPush) navInto(() => openPlaylist(id, { noPush: true }));
    else S.cur = () => openPlaylist(id, { noPush: true });
    S.page = { type: "playlist", id };
    const c = content();
    c.innerHTML = skeleton("grid");
    API.plGet(id).then(p => {
      if (!S.page || S.page.type !== "playlist" || S.page.id !== id) return;
      const items = (p.items || []).map(it => {
        const k = S.byId.get(String(it.id));
        if (k) return Object.assign({}, k, { itemId: it.item_id || it.id });
        const t = cleanTitle(it.title || "", tidy(it.artist || ""), tidy(it.artist || ""));
        return { id: String(it.id), title: t.title, artistLabel: t.artist || tr("Artiste inconnu"), pa: it.artist || "", mk: keyOf(it.artist || ""), kind: kindOf(it.title || ""), year: 0, added: 0, itemId: it.item_id || it.id };
      });
      S.lists.playlist = items;
      S.page.name = p.name;
      c.innerHTML = `<button type="button" class="cv-btn cv-btn--ghost cv-btn--sm clp-back" data-act="back">${IC.back}<span>Mes playlists</span></button>
        <div class="clp-plhead">
          <div><h2 data-no-tr>${E(p.name)}</h2><p>${tr("{n} · playlist de clips", { n: plural(items.length, "clip") })}</p></div>
          <div class="clp-plhead__actions">
            ${items.length ? `<button type="button" class="cv-btn cv-btn--play" data-act="pl-play">${IC.play}<span>Tout regarder</span></button>
            <button type="button" class="cv-btn cv-btn--secondary" data-act="pl-shuffle">${IC.shuffle}<span>Aléatoire</span></button>` : ""}
            <button type="button" class="cv-btn cv-btn--ghost" data-act="pl-rename">${IC.edit}<span>Renommer</span></button>
            <button type="button" class="cv-btn cv-btn--danger" data-act="pl-delete">${IC.trash}<span>Supprimer</span></button>
          </div>
        </div>
        ${items.length ? `<div class="clp-grid" role="list" data-list="playlist" aria-label="${E(tr("Clips de la playlist {name}", { name: p.name }))}">${gridHtml(items, "playlist")}</div>`
          : stateHtml({ icon: "video", title: "Playlist vide", text: "Ajoute des clips avec le bouton « Plus d'actions » d'une vignette." })}`;
      initRoving(c);
      const v = view();
      if (v && !opts.keepScroll) v.scrollTop = 0;
    }).catch(() => showState({ kind: "error", title: "Playlist indisponible", text: "Elle a peut-être été supprimée.", action: "Retour" }, goBack));
  }
  function plCreate(name) {
    if (!name) return;
    API.plCreate(name, "video").then(() => { say("Playlist créée", "success"); renderPlaylists(); })
      .catch(() => say("La playlist n'a pas pu être créée.", "error"));
  }

  /* Historique des téléchargements : conservé par compte côté serveur. */
  let _reqTimer = 0;
  function renderRequests() {
    S.cur = () => show("requests", { fromNav: true });
    const c = content();
    c.innerHTML = skeleton("list");
    clearTimeout(_reqTimer);
    API.mvReqList().then(d => {
      if (S.tab !== "requests" || S.page || S.q) return;
      const reqs = (d && d.requests) || [];
      const admin = !!(d && d.is_admin);
      const head = `<div class="clp-tools"><p class="clp-tools__count">${admin ? "Les téléchargements de la famille et leur état." : "Tes téléchargements de clips et leur état."}</p>
        <div class="clp-tools__end"><button type="button" class="cv-btn cv-btn--accent cv-btn--sm" data-act="request">${IC.download}<span>Télécharger</span></button></div></div>`;
      if (!reqs.length) {
        c.innerHTML = head + stateHtml({ icon: "video", title: "Aucun téléchargement", text: admin ? "Les téléchargements de la famille apparaîtront ici." : "Cherche un clip ou colle son lien YouTube pour le télécharger." });
        return;
      }
      const ST = { pending: ["st-pending", "En attente"], accepted: ["st-accepted", "Acceptée"], refused: ["st-refused", "Refusée"], done: ["st-added", "Ajoutée"] };
      if (reqs.some(r => r.job)) _reqTimer = setTimeout(() => { if (S.tab === "requests" && !S.page && !S.q && viewActive()) renderRequests(); }, 3000);
      c.innerHTML = head + `<div class="cvs-list">${reqs.map(r => {
        const st = r.job ? ["st-accepted", r.job.status === "queued" ? "En file" : "Téléchargement"] : (ST[r.status] || ["st-pending", r.status]);
        const jobTxt = r.job ? (r.job.status === "queued"
          ? (r.job.position > 1 ? tr("Téléchargement automatique : {n} avant lui", { n: r.job.position - 1 }) : tr("Téléchargement automatique : c'est le prochain"))
          : `${r.job.phase || tr("téléchargement")}${r.job.pct ? " · " + r.job.pct + " %" : ""}`) : "";
        const note = jobTxt || r.note || "";
        const actions = admin
          ? `<button type="button" class="cv-btn cv-btn--secondary cv-btn--sm" data-req="find" data-rid="${+r.id}">Chercher</button>
             <button type="button" class="cv-btn cv-btn--accent cv-btn--sm" data-req="done" data-rid="${+r.id}">Marquer ajouté</button>
             <button type="button" class="cv-btn cv-btn--ghost cv-btn--sm" data-req="refuse" data-rid="${+r.id}">Refuser</button>`
          : `<button type="button" class="cv-btn cv-btn--ghost cv-btn--sm" data-req="delete" data-rid="${+r.id}">Retirer de l’historique</button>`;
        return `<div class="rq-row mv-req ${st[0]}" data-q="${E(r.query)}">
          <div class="rq-row-main">
            <div class="rq-row-top"><span class="cv-badge rq-status ${st[0]}">${E(st[1])}</span>${admin ? `<span class="rq-row-meta">${tr("par <b>{user}</b>", { user: E(r.username || "?") })}</span>` : ""}</div>
            <div class="mv-req-q" data-no-tr>${E(r.query)}</div>
            ${note ? `<div class="mv-req-note">${E(note)}</div>` : ""}
          </div>
          <div class="rq-row-actions">${actions}</div></div>`;
      }).join("")}</div>`;
    }).catch(() => showState({ kind: "error", title: "Historique indisponible", text: "Le serveur n'a pas répondu.", action: "Réessayer" }, () => renderRequests()));
  }
  function reqAction(act, id, row) {
    if (act === "delete") API.mvReqDelete(id).then(renderRequests).catch(() => say("Action impossible", "error"));
    else if (act === "done" || act === "refuse") API.mvReqUpdate(id, act).then(renderRequests).catch(() => say("Action impossible", "error"));
    else if (act === "find") { openAdd(); const q = row && row.dataset.q; if (q) { $("mv-add-query").value = q; ytSearch(); } }
  }

  /* ══ À TÉLÉCHARGER : clips suggérés d'après ta musique (contrat C-S1) ══════
     Des clips OFFICIELS de titres de ta bibliothèque musique que les clips n'ont pas
     encore — y compris d'artistes qui n'en ont AUCUN. Un clic : téléchargement en
     qualité max (file ytdl du serveur), progression en direct sur la carte, puis le
     clip se lit ici. Route absente (serveur pas encore relancé) : onglet et rangée
     restent masqués, rien d'autre ne change. */
  const SG = { ok: null, items: [], total: 0, building: false, pending: 0, at: 0, p: null,
               byKey: new Map(), jobs: new Map(), pollT: 0, libT: 0, buildT: 0, homeT: 0, dlg: null };
  const qs = o => new URLSearchParams(o).toString();
  const sgApi = {
    list: o => API.get("/api/music/clip-suggestions?" + qs(o)),
    dl: key => API.post("/api/music/clip-suggestions/download", { key }),
    hide: (key, undo) => API.post("/api/music/clip-suggestions/hide", undo ? { key, undo: true } : { key }),
    exists: o => API.get("/api/music/clip-exists?" + qs(o)),
    jobs: () => API.get("/api/youtube/jobs"),
  };
  const isMissing = err => (typeof _isMissingRoute === "function" ? _isMissingRoute(err) : /^(404|405)\b/.test(String((err && err.message) || "")));
  const fmtViews = n => {
    n = +n || 0;
    const f = (v, u) => v.toLocaleString(cvI18n.loc("fr-FR"), { maximumFractionDigits: v < 10 ? 1 : 0 }) + "\u00a0" + u;
    return n >= 1e9 ? f(n / 1e9, tr("Md")) : n >= 1e6 ? f(n / 1e6, "M") : n >= 1e3 ? f(n / 1e3, "k") : String(n);
  };
  const sgThumb = it => (it && it.yt && it.yt.thumb ? API.withTk(it.yt.thumb) : "");
  const BUSY = new Set(["sending", "queued", "running", "checking"]);
  const sgBusy = j => !!(j && BUSY.has(j.state));
  const sgHave = j => !!(j && (j.state === "done" || j.state === "exists") && j.videoId);

  function loadSg(force) {
    if (SG.ok === false) return Promise.resolve(SG);
    if (SG.p) return SG.p;
    if (!force && SG.at && Date.now() - SG.at < 90000) return Promise.resolve(SG);
    const p = sgApi.list({ limit: 400 }).then(d => {
      SG.ok = true;
      SG.items = ((d && d.items) || []).filter(it => it && it.key && it.yt && it.yt.id);
      SG.total = Math.max(+(d && d.total) || 0, SG.items.length);
      SG.building = !!(d && d.building);
      SG.pending = +(d && d.pending) || 0;
      SG.at = Date.now();
      SG.items.forEach(it => {
        SG.byKey.set(it.key, it);
        const j = it.job;
        if (j && (j.status === "queued" || j.status === "running") && !sgBusy(SG.jobs.get(it.key))) trackJob(it.key, j, it);
      });
      sgTabSync();
      return SG;
    }, err => {
      if (isMissing(err)) { SG.ok = false; sgTabSync(); return SG; }
      throw err;
    });
    SG.p = p;
    const clear = () => { if (SG.p === p) SG.p = null; };
    p.then(clear, clear);
    return p;
  }
  function sgTabSync() {
    const tab = document.querySelector('#view-musicvideo [data-vtab="sg"]');
    if (tab) tab.hidden = SG.ok !== true;
    const n = document.querySelector('#view-musicvideo [data-clp-count="sg"]');
    if (n) n.textContent = SG.ok === true && SG.total ? fmtN(SG.total) : "";
    if (SG.ok === false && S.tab === "sg" && viewActive()) show("home");
    if (S.tabFade) S.tabFade();
  }

  /* ── Cartes ── */
  function sgAria(it, j) {
    const st = sgHave(j) ? tr("dans tes clips") : sgBusy(j) ? tr("téléchargement en cours") : j && j.state === "error" ? tr("échec du téléchargement") : tr("à télécharger");
    return `${it.title}, ${it.artist}, ${st}${it.reason ? ". " + it.reason : ""}` + tr(". Voir les détails");
  }
  function sgCls(j) { return "cv-card cv-card--landscape clp-sg" + (j && j.state ? " is-" + j.state : ""); }
  function sgPhase(j) {
    const p = String((j && j.phase) || "").trim();
    return p ? p.charAt(0).toUpperCase() + p.slice(1) : tr("Téléchargement");
  }
  function sgStHtml(j) {
    if (!j || !j.state) return "";
    if (sgHave(j)) return `<span class="clp-sg__ok cv-badge">${IC.check}<span>Dans tes clips</span></span>`;
    if (j.state === "error") return `<span class="clp-sg__ov is-err"><b>Échec</b><small>${E(j.error || "Le téléchargement n'a pas abouti")}</small></span>`;
    if (j.state === "running") {
      const pct = Math.max(0, Math.min(100, Math.round(+j.pct || 0)));
      return `<span class="clp-sg__ov"><b class="cv-tnum">${pct}\u00a0%</b><small>${E(sgPhase(j))}</small></span><span class="clp-sg__bar" aria-hidden="true"><i style="--p:${(pct / 100).toFixed(3)}"></i></span>`;
    }
    const txt = j.state === "checking" ? "Ajout à tes clips…" : j.state === "sending" ? "Envoi…"
      : j.position > 1 ? tr("En file · {n} avant", { n: j.position - 1 }) : "En file d'attente";
    return `<span class="clp-sg__ov"><span class="clp-spin" aria-hidden="true"></span><small>${E(txt)}</small></span>`;
  }
  function sgBtnHtml(it, j) {
    const have = sgHave(j), busy = sgBusy(j);
    const lbl = tr(have ? "Lire {title}" : busy ? "{title} : téléchargement en cours" : j && j.state === "error" ? "Réessayer de télécharger {title}" : "Télécharger le clip {title}", { title: it.title });
    const tip = have ? "Lire" : busy ? "En cours…" : j && j.state === "error" ? "Réessayer" : "Télécharger";
    const ic = have ? IC.play : busy ? '<span class="clp-spin" aria-hidden="true"></span>' : j && j.state === "error" ? IC.retry : IC.download;
    return `<button type="button" class="clp-sg__btn${have ? " is-play" : ""}" tabindex="-1" aria-label="${E(lbl)}" title="${E(tip)}"${busy ? ' aria-busy="true"' : ""}>${ic}</button>`;
  }
  function sgCardHtml(it, i, list) {
    const j = SG.jobs.get(it.key) || null;
    const dur = it.yt.duration ? fmtDur(it.yt.duration) : "";
    return `<div class="${sgCls(j)}" data-sgk="${E(it.key)}" role="listitem">`
      + `<a class="cv-card__link" href="#" tabindex="-1" data-nav-col="${i}" data-focus-id="clp-${E(list)}-sg-${E(it.yt.id)}" aria-label="${E(sgAria(it, j))}">`
      + `<div class="cv-card__art is-loading"><img class="cv-card__img" src="${E(sgThumb(it))}" alt="" loading="lazy" decoding="async">`
      + (dur ? `<span class="clp-sg__dur cv-badge cv-badge--tech">${dur}</span>` : "")
      + `<span class="clp-sg__st">${sgStHtml(j)}</span></div>`
      + `<div class="cv-card__title" data-no-tr>${E(it.title)}</div>`
      + `<div class="cv-card__meta"><span data-no-tr>${E(it.artist)}</span></div>`
      + (it.reason && list !== "sgLone" ? `<div class="clp-sg__why">${E(it.reason)}</div>` : "")
      + `</a>${sgBtnHtml(it, j)}</div>`;
  }
  /* Mise à jour EN PLACE (pas de rechargement d'image) de toutes les cartes de ce clip */
  function sgPaint(key) {
    const it = SG.byKey.get(key), j = SG.jobs.get(key) || null;
    if (!it) return;
    document.querySelectorAll(`#view-musicvideo .clp-sg[data-sgk="${CSS.escape(key)}"]`).forEach(card => {
      card.className = sgCls(j);
      const st = card.querySelector(".clp-sg__st");
      if (st) st.innerHTML = sgStHtml(j);
      const link = card.querySelector(".cv-card__link");
      if (link) link.setAttribute("aria-label", sgAria(it, j));
      const b = card.querySelector(".clp-sg__btn");
      if (b) {
        const had = document.activeElement === b;
        const tmp = document.createElement("div");
        tmp.innerHTML = sgBtnHtml(it, j);
        const nb = tmp.firstElementChild;
        b.replaceWith(nb);
        if (had) nb.focus({ preventScroll: true });
      }
    });
    if (SG.dlg && SG.dlg.key === key) SG.dlg.paint();
  }

  /* ── Téléchargement et suivi ── */
  function setJob(key, patch) {
    const j = Object.assign(SG.jobs.get(key) || {}, patch);
    SG.jobs.set(key, j);
    sgPaint(key);
    return j;
  }
  function trackJob(key, job, it) {
    it = it || SG.byKey.get(key) || {};
    setJob(key, { jobId: job.id, state: job.status === "running" ? "running" : "queued", pct: +job.pct || 0,
                  phase: job.phase || "", position: +job.position || 0, error: "",
                  artist: it.artist || "", title: it.title || "", yt: it.yt ? it.yt.id : "" });
    schedulePoll(1500);
  }
  function schedulePoll(ms) { clearTimeout(SG.pollT); SG.pollT = setTimeout(pollJobs, ms || 2500); }
  function pollJobs() {
    const act = [...SG.jobs.entries()].filter(([, j]) => j.state === "queued" || j.state === "running");
    if (!act.length) return;
    sgApi.jobs().then(d => {
      const byId = new Map(((d && d.jobs) || []).map(x => [x.id, x]));
      act.forEach(([key, j]) => {
        const x = byId.get(j.jobId);
        if (!x) { arrived(key, ""); return; }                 // tâche oubliée (serveur relancé ?)
        if (x.status === "queued" || x.status === "running") setJob(key, { state: x.status, pct: +x.pct || 0, phase: x.phase || "", position: +x.position || 0 });
        else if (x.status === "done") arrived(key, x.result);
        else setJob(key, { state: "error", error: x.status === "cancelled" ? tr("Téléchargement annulé") : (x.error || tr("Échec du téléchargement")) });
      });
    }).catch(() => {}).then(() => {
      if ([...SG.jobs.values()].some(j => j.state === "queued" || j.state === "running")) schedulePoll(2500);
    });
  }
  /* Tâche terminée : on retrouve le clip (son lien YouTube d'abord, sinon artiste + titre) */
  function arrived(key, result) {
    const j = SG.jobs.get(key) || {};
    setJob(key, { state: "checking", pct: 100 });
    const q = { artist: j.artist || "", title: j.title || "" };
    if (j.yt) q.url = "https://www.youtube.com/watch?v=" + j.yt;
    sgApi.exists(q).then(r => {
      const vid = r && r.exists && r.video ? String(r.video.id) : (result ? String(result) : "");
      if (vid) {
        setJob(key, { state: "done", videoId: vid });
        libraryChanged();
        const it = SG.byKey.get(key);
        if (it && viewActive()) say(tr("« {title} » est dans tes clips", { title: it.title }), "success", { action: tr("Lire"), onAction: () => playId(vid) });
      } else setJob(key, { state: "error", error: tr("Téléchargé, mais pas encore visible dans les clips") });
    }).catch(() => setJob(key, { state: "error", error: tr("Vérification impossible") }));
  }
  /* Un clip est arrivé : catalogue rechargé, compteurs et « Nouveautés » à jour */
  function libraryChanged() {
    clearTimeout(SG.libT);
    SG.libT = setTimeout(() => {
      load(true).then(() => {
        setStatus();
        if (viewActive() && S.tab === "home" && !S.page && !S.q) {
          const fresh = S.all.filter(c => c.added).sort(byNew);
          if (fresh.length) replaceRow({ id: "new", title: "Nouveautés", sub: "Les derniers clips arrivés dans la bibliothèque", list: fresh.slice(0, 24), more: "all:recent" });
        }
      }).catch(() => {});
    }, 1200);
  }
  function playId(id) {
    load().then(() => {
      const c = S.byId.get(String(id));
      if (c) play([c], 0, ""); else say("Ce clip n'est pas encore lisible : réessaie dans un instant.", "error");
    }).catch(() => say("Les clips n'ont pas pu être chargés.", "error"));
  }
  function sgDownload(it) {
    const key = it.key, j = SG.jobs.get(key);
    if (sgBusy(j)) { say("Ce clip est déjà en cours de téléchargement", "info"); return; }
    if (sgHave(j)) { playId(j.videoId); return; }
    setJob(key, { state: "sending", pct: 0, phase: "", error: "", artist: it.artist, title: it.title, yt: it.yt.id });
    sgApi.dl(key).then(r => {
      if (r && r.exists && r.video) {
        const vid = String(r.video.id);
        setJob(key, { state: "exists", videoId: vid });
        say(tr("Tu as déjà « {title} »", { title: r.video.title || it.title }), "info", { action: tr("Lire"), onAction: () => playId(vid) });
        return;
      }
      if (r && r.ok && r.job) { trackJob(key, r.job, it); say(tr("« {title} » se télécharge", { title: it.title }), "success"); return; }
      throw new Error((r && r.error) || "refus");
    }).catch(err => {
      SG.jobs.delete(key);
      sgPaint(key);
      const m = String((err && err.message) || "");
      if (/^404\b/.test(m)) { sgDrop(it); say("Cette suggestion n'est plus disponible", "info"); return; }
      say(/^429\b/.test(m) ? "Beaucoup de clips sont déjà en file : attends la fin des téléchargements en cours."
        : /^409\b/.test(m) ? "Le clip officiel n'a pas encore été trouvé : réessaie un peu plus tard."
        : /^40[13]\b/.test(m) ? "Connecte-toi pour télécharger des clips." : "Le téléchargement n'a pas pu démarrer.", "error");
    });
  }
  function sgPrimary(it) {
    const j = SG.jobs.get(it.key);
    if (sgHave(j)) playId(j.videoId);
    else if (sgBusy(j)) sgOpen(it);
    else sgDownload(it);
  }
  /* Retire une suggestion de la liste et de l'écran (focus passé à la carte voisine) */
  function sgDrop(it) {
    const at = SG.items.findIndex(x => x.key === it.key);
    if (at >= 0) { SG.items.splice(at, 1); SG.total = Math.max(0, SG.total - 1); }
    sgTabSync();
    document.querySelectorAll(`#view-musicvideo .clp-sg[data-sgk="${CSS.escape(it.key)}"]`).forEach(card => {
      const next = card.nextElementSibling || card.previousElementSibling;
      const link = next && next.querySelector && next.querySelector(".cv-card__link");
      const focused = card.contains(document.activeElement);
      card.remove();
      if (focused && link) { link.tabIndex = 0; link.focus({ preventScroll: true }); }
    });
    return at;
  }
  function sgHide(it) {
    sgApi.hide(it.key).catch(() => {});
    const at = sgDrop(it);
    say("Suggestion masquée", "success", { action: byLang("Annuler", "Undo"), onAction: () => {
      sgApi.hide(it.key, true).catch(() => {});
      if (!SG.items.some(x => x.key === it.key)) { SG.items.splice(Math.max(0, at), 0, it); SG.total++; }
      sgTabSync();
      if (!viewActive()) return;
      if (S.tab === "sg" && !S.page && !S.q) renderSg(true);
      else if (S.tab === "home" && !S.page && !S.q) { const r = sgRow(); if (r) { r.at = Date.now(); replaceRow(r); } }
    } });
  }

  /* ── Petite fenêtre : vignette 16:9, texte, boutons (habillage de CvDialog : voile,
     piège du focus, Échap et clic dehors, ←/→ entre les boutons à la télécommande) ── */
  let _dlgSeq = 0;
  function clpDialog(o) {
    const prev = document.activeElement;
    const id = "clp-dlg-" + (++_dlgSeq);
    const veil = document.createElement("div");
    veil.className = "cv-veil cvs-dialog-veil";
    veil.innerHTML = `<div class="cv-dialog clp-dlg" role="dialog" aria-modal="true" aria-labelledby="${id}-t">`
      + (o.img ? `<div class="clp-dlg__art"><img src="${E(o.img)}" alt="" decoding="async">${o.badge ? `<span class="clp-dlg__badge cv-badge cv-badge--tech">${E(o.badge)}</span>` : ""}</div>` : "")
      + `<div class="clp-dlg__body">`
      + (o.kicker ? `<p class="clp-dlg__kicker">${E(o.kicker)}</p>` : "")
      + `<h2 class="cv-dialog__title clp-dlg__title" id="${id}-t" data-no-tr>${E(o.title)}</h2>`
      + (o.sub ? `<p class="clp-dlg__sub" data-no-tr>${E(o.sub)}</p>` : "")
      + (o.meta ? `<p class="clp-dlg__meta">${E(o.meta)}</p>` : "")
      + (o.text ? `<p class="clp-dlg__text">${E(o.text)}</p>` : "")
      + `<div class="clp-dlg__state" aria-live="polite"></div></div>`
      + `<div class="cv-dialog__actions clp-dlg__actions"></div></div>`;
    const img = veil.querySelector(".clp-dlg__art img");
    if (img) img.addEventListener("error", () => { const a = img.closest(".clp-dlg__art"); if (a) a.classList.add("is-empty"); img.remove(); });
    let acts = [];
    const box = veil.querySelector(".clp-dlg__actions");
    const btns = () => [...box.querySelectorAll(".cv-btn")];
    function paint() {
      const st = veil.querySelector(".clp-dlg__state");
      if (st) st.innerHTML = o.state ? o.state() : "";
      acts = (typeof o.actions === "function" ? o.actions() : o.actions) || [];
      const fi = btns().indexOf(document.activeElement);
      box.innerHTML = acts.map((a, i) => (a.href
        ? `<a class="cv-btn cv-btn--${a.kind || "secondary"}" href="${E(a.href)}" target="_blank" rel="noopener noreferrer" data-i="${i}">`
        : `<button type="button" class="cv-btn cv-btn--${a.kind || "secondary"}" data-i="${i}"${a.busy ? ' aria-busy="true"' : ""}>`)
        + `${a.icon || ""}<span>${E(a.label)}</span>${a.href ? "</a>" : "</button>"}`).join("");
      if (fi >= 0) { const b = btns()[Math.min(fi, acts.length - 1)]; if (b) b.focus({ preventScroll: true }); }
    }
    let done = false;
    function close() {
      if (done) return;
      done = true;
      document.removeEventListener("keydown", onKey, true);
      veil.remove();
      if (!document.querySelector(".cvs-dialog-veil")) document.body.classList.remove("cv-modal-open");
      if (SG.dlg === api) SG.dlg = null;
      try { if (prev && prev.isConnected && prev.focus) prev.focus({ preventScroll: true }); } catch (_) {}
      if (o.onClose) o.onClose();
    }
    box.addEventListener("click", e => {
      const b = e.target.closest("[data-i]");
      if (!b) return;
      const a = acts[+b.dataset.i];
      if (!a) return;
      if (!a.href) e.preventDefault();
      if (a.busy) return;
      if (!a.keep) close();
      if (a.run) a.run();
    });
    veil.addEventListener("mousedown", e => { if (e.target === veil) close(); });
    function onKey(e) {
      const layers = document.querySelectorAll(".cvs-dialog-veil");
      if (layers[layers.length - 1] !== veil) return;            // seule la couche du dessus
      const k = e.key;
      if (k === "Escape" || k === "BrowserBack" || k === "GoBack" || e.keyCode === 461 || e.keyCode === 10009) {
        e.preventDefault(); e.stopPropagation(); close(); return;
      }
      const list = btns();
      if (!list.length) return;
      const i = list.indexOf(document.activeElement);
      if (k === "Tab") {
        e.preventDefault();
        (list[(i + (e.shiftKey ? -1 : 1) + list.length) % list.length] || list[0]).focus();
      } else if (/^Arrow(Left|Right|Up|Down)$/.test(k)) {
        e.preventDefault(); e.stopPropagation();
        const d = k === "ArrowLeft" || k === "ArrowUp" ? -1 : 1;
        (list[i < 0 ? list.length - 1 : (i + d + list.length) % list.length]).focus();
      }
    }
    document.addEventListener("keydown", onKey, true);
    document.body.appendChild(veil);
    document.body.classList.add("cv-modal-open");
    const api = { key: o.key || "", paint, close, el: veil };
    paint();
    requestAnimationFrame(() => { const l = btns(); const f = l[o.focus == null ? l.length - 1 : o.focus]; if (f) f.focus({ preventScroll: true }); });
    return api;
  }
  /* « Tu as déjà ce clip » (demande, téléchargement, suggestion) */
  function showHave(v, text) {
    if (!v || v.id == null) return;
    const id = String(v.id), c = S.byId.get(id);
    clpDialog({
      img: API.mvThumbUrl(id), kicker: "Déjà dans tes clips",
      title: (c && c.title) || v.title || tr("Ce clip"), sub: (c && c.artistLabel) || v.artist || "",
      text: text || "Pas besoin de le télécharger : il est déjà dans ta bibliothèque.",
      actions: [{ label: "Fermer", kind: "ghost" }, { label: "Lire", kind: "accent", icon: IC.play, run: () => playId(id) }],
    });
  }
  /* Fiche d'une suggestion : aperçu, raison, Télécharger / Voir sur YouTube / Pas intéressé */
  function sgOpen(it) {
    const key = it.key;
    const yt = it.yt || {};
    const meta = [yt.channel, yt.views ? tr("{n} vues", { n: fmtViews(yt.views) }) : "", yt.duration ? fmtDur(yt.duration) : ""].filter(Boolean).join(" · ");
    SG.dlg = clpDialog({
      key, img: sgThumb(it), badge: yt.duration ? fmtDur(yt.duration) : "",
      kicker: it.no_clip_artist ? "Son premier clip dans ta bibliothèque" : "Clip à télécharger",
      title: it.title, sub: it.artist, meta, text: it.no_clip_artist ? "" : (it.reason || ""),
      state() {
        const j = SG.jobs.get(key);
        if (sgHave(j)) return `<p class="clp-dlg__note is-ok">${IC.check}<span>Dans tes clips</span></p>`;
        if (j && j.state === "error") return `<p class="clp-dlg__note is-err">${E(j.error || tr("Le téléchargement n'a pas abouti"))}</p>`;
        if (j && j.state === "running") {
          const pct = Math.round(+j.pct || 0);
          return `<div class="clp-dlg__prog"><span class="cv-tnum">${E(sgPhase(j))} · ${pct}\u00a0%</span><span class="clp-sg__bar is-inline" aria-hidden="true"><i style="--p:${(pct / 100).toFixed(3)}"></i></span></div>`;
        }
        if (sgBusy(j)) return `<p class="clp-dlg__note"><span class="clp-spin" aria-hidden="true"></span><span>${j.state === "checking" ? "Ajout à tes clips…" : j.position > 1 ? tr("En file d'attente · {n} avant lui", { n: j.position - 1 }) : "En file d'attente"}</span></p>`;
        return `<p class="clp-dlg__note is-hint">${tr("Qualité maximale (jusqu'à la 4K), rangé avec les clips de {artist}.", { artist: E(it.artist) })}</p>`;
      },
      actions() {
        const j = SG.jobs.get(key);
        const out = [];
        if (!sgHave(j) && !sgBusy(j)) out.push({ label: "Pas intéressé", kind: "ghost", run: () => sgHide(it) });
        if (yt.url && !isTV()) out.push({ label: "Voir sur YouTube", kind: "secondary", href: yt.url, keep: true });
        if (sgHave(j)) out.push({ label: "Lire", kind: "accent", icon: IC.play, run: () => playId(j.videoId) });
        else if (sgBusy(j)) out.push({ label: "Fermer", kind: "secondary" });
        else out.push({ label: j && j.state === "error" ? "Réessayer" : "Télécharger", kind: "accent", icon: IC.download, keep: true, run: () => sgDownload(it) });
        return out;
      },
    });
  }

  /* ── Accueil : rangée « À télécharger pour toi » ── */
  const SG_TITLE = "À télécharger pour toi";
  const SG_SUB = "D'après ta musique : des clips que tu n'as pas encore";
  function sgRow() {
    if (SG.ok === false) return null;
    if (!SG.at) return { id: "sg", kind: "sg-wait", title: SG_TITLE, sub: SG_SUB, list: [] };
    const items = SG.items.slice(0, 20);
    if (!items.length) return SG.building ? { id: "sg", kind: "sg-wait", title: SG_TITLE, sub: "On cherche des clips pour toi dans ta musique…", list: [] } : null;
    return { id: "sg", kind: "sg", title: SG_TITLE, sub: SG_SUB, list: items, more: "sg", at: SG.at };
  }
  function sgHomeSync(force) {
    if (SG.ok === false) return;
    loadSg(force).then(() => {
      if (!viewActive() || S.tab !== "home" || S.page || S.q) return;
      const c = content(), old = c && c.querySelector('.clp-row[data-list="sg"]');
      const r = sgRow();
      if (!r) { if (old) old.remove(); return; }
      // Même liste que celle déjà affichée : on ne redessine pas (images, focus TV)
      if (old) { if (old.dataset.kind !== r.kind || old.dataset.at !== String(r.at || "")) replaceRow(r); }
      else {
        const anchor = c && (c.querySelector('.clp-row[data-list="new"]') || c.querySelector('.clp-row[data-list="vus"]') || c.querySelector(".clp-hero"));
        if (!anchor) return;
        const tmp = document.createElement("div");
        tmp.innerHTML = rowHtml(r);
        anchor.after(tmp.firstElementChild);
        bindRows(c);
      }
      clearTimeout(SG.homeT);
      if (SG.building && !SG.items.length) SG.homeT = setTimeout(() => sgHomeSync(true), 20000);
    }).catch(() => {
      const old = content() && content().querySelector('.clp-row[data-list="sg"][data-kind="sg-wait"]');
      if (old) old.remove();
    });
  }

  /* ── Onglet « À télécharger » ── */
  function sgIntroHtml() {
    return `<section class="clp-sgintro" aria-labelledby="clp-sgintro-t">
        <span class="clp-sgintro__ic" aria-hidden="true">${IC.download}</span>
        <div class="clp-sgintro__text">
          <h2 id="clp-sgintro-t">Des clips pour ta musique</h2>
          <p>D'après ce que tu écoutes : les clips officiels que tu n'as pas encore, même pour les artistes qui n'en ont aucun. Un clic, et ils arrivent dans ta bibliothèque en qualité maximale.</p>
          ${SG.building ? `<p class="clp-sgintro__live" role="status"><span class="clp-spin" aria-hidden="true"></span><span>${SG.pending && SG.pending <= 200 ? tr("Recherche en cours : encore {n} à vérifier…", { n: plural(SG.pending, "titre") }) : "Recherche en cours : de nouvelles suggestions arrivent au fil des minutes…"}</span></p>` : ""}
        </div>
      </section>`;
  }
  function renderSg(refresh) {
    S.cur = () => show("sg", { fromNav: true });
    const c = content();
    const before = SG.items.length;
    if (!refresh) c.innerHTML = skeleton("grid");
    loadSg(true).then(() => {
      if (S.tab !== "sg" || S.page || S.q || !viewActive()) return;
      if (SG.ok === false) { show("home"); return; }
      clearTimeout(SG.buildT);
      if (SG.building) SG.buildT = setTimeout(() => { if (S.tab === "sg" && !S.page && !S.q && viewActive() && !SG.dlg) renderSg(true); }, 20000);
      // Rafraîchissement pendant la recherche : on ne redessine que si des clips sont arrivés
      if (refresh && SG.items.length === before) {
        const old = c.querySelector(".clp-sgintro");
        if (old) { const t = document.createElement("div"); t.innerHTML = sgIntroHtml(); old.replaceWith(t.firstElementChild); }
        return;
      }
      const v = view(), y = v ? v.scrollTop : 0;
      const ae = document.activeElement, fid = ae && c.contains(ae) && ae.dataset ? ae.dataset.focusId : "";
      const items = SG.items;
      const lone = items.filter(it => it.no_clip_artist), rest = items.filter(it => !it.no_clip_artist);
      S.lists.sgLone = lone; S.lists.sgRest = rest;
      c.innerHTML = sgIntroHtml() + (!items.length
        ? stateHtml(SG.building
          ? { icon: "video", title: "On cherche des clips pour toi", text: "Les premières suggestions arrivent dans quelques minutes." }
          : { icon: "video", title: "Rien à télécharger pour l'instant", text: "Tu as déjà les clips de ta musique. Reviens quand tu auras ajouté de nouveaux titres." })
        : (lone.length ? `<h2 class="clp-h2">Tes artistes sans aucun clip</h2><p class="clp-h2__sub">Leur premier clip dans ta bibliothèque</p>
            <div class="clp-grid" role="list" data-list="sgLone" aria-label="Clips d'artistes qui n'en ont aucun">${lone.map((it, i) => sgCardHtml(it, i, "sgLone")).join("")}</div>` : "")
          + (rest.length ? `<h2 class="clp-h2">Il te manque ces clips</h2><p class="clp-h2__sub">Des titres de ta musique dont tu n'as pas encore le clip</p>
            <div class="clp-grid" role="list" data-list="sgRest" aria-label="Clips qui te manquent">${rest.map((it, i) => sgCardHtml(it, i, "sgRest")).join("")}</div>` : ""));
      initRoving(c);
      if (refresh && v) v.scrollTop = y;
      else if (!S.navShow) scrollToContent(false);
      if (fid) { const f = c.querySelector(`[data-focus-id="${CSS.escape(fid)}"]`); if (f) f.focus({ preventScroll: true }); }
    }).catch(() => { if (!refresh) showState({ kind: "error", title: "Suggestions indisponibles", text: "Le serveur n'a pas répondu.", action: "Réessayer" }, () => renderSg()); });
  }

  /* ── Page d'artiste : « À télécharger » (ses clips qui manquent) ── */
  function sgArtist(a, tries) {
    if (SG.ok === false) return;
    if (!viewActive() || S.page?.type !== "artist" || S.page.mk !== a.mk) return;
    tries = tries || 0;
    clearTimeout(SG.artistTimer);
    sgApi.list({ artist: a.name, limit: 100 }).then(d => {
      SG.ok = true;
      const box = content() && content().querySelector(`.clp-sgart[data-mk="${CSS.escape(a.mk)}"]`);
      if (!box) return;
      const items = ((d && d.items) || []).filter(it => it && it.key && it.yt && it.yt.id);
      items.forEach(it => SG.byKey.set(it.key, it));
      if (items.length) {
        const shownBefore = +(box.dataset.shown || 24), signature = items.map(it => it.yt.id).join("|") + !!d.building;
        const paint = shown => {
          box.dataset.shown = shown; box.dataset.signature = signature;
          S.lists.sgart = items;
          const focused = document.activeElement?.closest("[data-focus-id]")?.dataset.focusId;
          box.innerHTML = `<section class="clp-discovery"><div class="clp-discovery__head"><div><h2>À télécharger</h2><p>${tr("Les clips de {name} qui manquent à ta bibliothèque.", { name: E(a.name) })}</p></div><span class="clp-discovery__count">${plural(items.length, "clip")}</span></div><div class="clp-grid" role="list" data-list="sgart">${items.slice(0, shown).map((it, i) => sgCardHtml(it, i, "sgart")).join("")}</div>${shown < items.length ? '<button type="button" class="cv-btn cv-btn--secondary clp-discovery__more">Afficher davantage de clips</button>' : ""}${d.building ? '<p class="clp-sgart__wait" role="status">D’autres clips sont recherchés et apparaîtront ici automatiquement…</p>' : ""}</section>`;
          initRoving(box);
          if (focused) box.querySelector(`[data-focus-id="${CSS.escape(focused)}"]`)?.focus({ preventScroll: true });
          box.querySelector(".clp-discovery__more")?.addEventListener("click", () => paint(shown + 24));
        };
        if (box.dataset.signature !== signature) paint(shownBefore);
      } else if (d && d.building) {
        box.innerHTML = `<p class="clp-sgart__wait" role="status"><span class="clp-spin" aria-hidden="true"></span><span>${tr("On cherche d'autres clips de {name}…", { name: E(a.name) })}</span></p>`;
      } else box.innerHTML = "";
      if (d?.building) SG.artistTimer = setTimeout(() => sgArtist(a, tries + 1), 15000);
    }).catch(err => { if (isMissing(err)) SG.ok = false; });
  }

  /* ══ Télécharger un clip : même interface pour tous les comptes connectés ══ */
  let _dlTimer = 0, _dlJobId = null, _dlPending = false, _dlUi = null, _dlSearchSeq = 0;
  const fmtDur = s => { s = Math.max(0, Math.round(s || 0)); return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0"); };
  function openAdd(prefill) {
    const m = $("mv-add-modal");
    if (!m) return;
    if (!_dlUi) {
      const anchor = document.createComment("fenêtre clips : emplacement d'origine"), main = $("main");
      _dlUi = { anchor, opener: document.activeElement, mainInert: main?.inert, modalBefore: document.body.classList.contains("cv-modal-open") };
      m.before(anchor); document.body.append(m);
      if (main) main.inert = true;
      document.body.classList.add("cv-modal-open");
    }
    m.classList.remove("hidden");
    addTab("search");
    const a = $("mv-add-artist");
    $("mv-add-artists").innerHTML = S.artists.filter(x => !x.unknown).slice(0, 1000).map(x => `<option value="${E(x.name)}"></option>`).join("");
    if (_dlJobId != null) pollDl();
    if (S.isAdmin) loadAutoClips();
    if (typeof prefill === "string" && prefill.trim()) {
      $("mv-add-query").value=prefill.trim();ytSearch();setTimeout(()=>$("mv-add-query").focus(),30);
    } else if (a) setTimeout(() => a.focus(), 30);
  }
  function closeAdd() {
    const m = $("mv-add-modal"), ui = _dlUi;
    if (!m || !ui) return;
    _dlUi = null; _dlSearchSeq++; clearTimeout(_dlTimer);
    m.classList.add("hidden"); ui.anchor.replaceWith(m);
    if ($("main")) $("main").inert = !!ui.mainInert;
    if (!ui.modalBefore) document.body.classList.remove("cv-modal-open");
    if (ui.opener?.isConnected) ui.opener.focus({ preventScroll: true });
  }
  function paintAutoClips(status) {
    const panel = $("mv-add-auto"), toggle = $("mv-add-auto-toggle");
    panel.hidden = false; toggle.disabled = false;
    toggle.setAttribute("aria-checked", String(!!status.enabled)); toggle.textContent = status.enabled ? tr("Activé") : tr("Désactivé");
    $("mv-add-auto-status").textContent = status.enabled ? tr("Les nouvelles vidéos musicales des artistes de tes clips sont suivies automatiquement. {n} artistes enregistrés.", { n: fmtN(status.artists) }) : tr("Le suivi des nouvelles sorties est en pause.");
  }
  function loadAutoClips() {
    API.get("/api/music/clip-watch").then(paintAutoClips).catch(() => { $("mv-add-auto").hidden = true; });
  }
  function addTab(tab) {
    document.querySelectorAll(".mv-add-tab").forEach(b => { const selected = b.dataset.addtab === tab; b.classList.toggle("active", selected); b.setAttribute("aria-selected", String(selected)); });
    $("mv-add-search-pane").classList.toggle("hidden", tab !== "search");
    $("mv-add-link-pane").classList.toggle("hidden", tab !== "link");
  }
  function ytSearch() {
    const q = $("mv-add-query").value.trim();
    if (q.length < 2) return;
    const seq = ++_dlSearchSeq, artist = $("mv-add-artist").value.trim();
    const query = artist && !norm(q).includes(norm(artist)) ? artist + " " + q : q;
    const r = $("mv-add-results");
    r.innerHTML = `<p class="cvs-note cvs-note--info" role="status">Recherche YouTube…</p>`;
    const search=S.isAdmin?API.mvYtSearch(query):API.get("/api/youtube/search?q="+encodeURIComponent(query)).then(r=>r.results||[]);
    search.then(list => {
      if (seq !== _dlSearchSeq || !_dlUi) return;
      if (!Array.isArray(list) || !list.length) { r.innerHTML = `<p class="cvs-note" role="status">Aucun résultat.</p>`; return; }
      r.innerHTML = list.map((x, i) => {
        const have = x.have && x.have.id != null ? x.have : null;
        return `<div class="mv-yt${have ? " is-have" : ""}" data-i="${i}">
          <img src="${E(x.thumb)}" loading="lazy" alt="">
          <div class="mv-yt-info"><div class="mv-yt-title" data-no-tr>${E(x.title)}</div><div class="mv-yt-sub">${E(x.channel)} · ${fmtDur(x.duration)}</div>${have ? `<div class="mv-yt-have">${IC.check}<span>Déjà dans tes clips</span></div>` : ""}</div>
          <button type="button" class="mv-add-btn sm" ${x.live&&!have?"disabled":""}>${have ? "Lire" : x.live ? "En direct" : "Télécharger"}</button></div>`;
      }).join("");
      r.querySelectorAll(".mv-yt").forEach(el => el.querySelector("button").addEventListener("click", () => {
        const x = list[+el.dataset.i];
        if (x.have && x.have.id != null) { closeAdd(); playId(x.have.id); return; }
        download({ url: x.url, title: x.title, artist: $("mv-add-artist").value.trim() });
      }));
    }).catch(() => { if (seq === _dlSearchSeq && _dlUi) r.innerHTML = `<p class="cvs-note cvs-note--danger" role="alert">La recherche YouTube a échoué.</p>`; });
  }
  function download(body) {
    if (!body.url) { say("Mets un lien ou choisis un résultat", "error"); return; }
    try {
      const u=new URL(body.url),host=u.hostname.toLowerCase();
      if(!/^https?:$/.test(u.protocol)||!['youtube.com','youtu.be','youtube-nocookie.com'].some(h=>host===h||host.endsWith('.'+h))||!/(?:v=|youtu\.be\/|\/shorts\/|\/embed\/|\/live\/)[A-Za-z0-9_-]{11}/.test(body.url))throw new Error();
    } catch (_) { say("Colle un lien YouTube valide", "error");return; }
    if(_dlPending)return;
    _dlPending=true;
    // This authenticated route already queues the selected URL immediately for
    // every account, with the same duplicate protection as the admin downloader.
    API.post("/api/music/requests",body).then(r => {
      const p = $("mv-add-progress");
      if (r && r.exists && r.video) {
        const v = r.video;
        p.innerHTML = `<div class="cvs-note cvs-note--success mv-add-note" role="status"><span>${tr("Déjà dans tes clips : « {title} ». Pas de nouveau téléchargement.", { title: E(v.title || body.title || "") })}</span><button type="button" class="mv-add-btn sm" data-have="${E(v.id)}">Lire</button></div>`;
        const b = p.querySelector("[data-have]");
        if (b) b.addEventListener("click", () => { closeAdd(); playId(b.dataset.have); });
        return;
      }
      if(!r?.job?.id){p.innerHTML='<p class="cvs-note cvs-note--danger" role="alert">Le téléchargement n’a pas pu démarrer. Réessaie dans un instant.</p>';return;}
      _dlJobId=r.job.id;
      p.innerHTML = `<p class="cvs-note cvs-note--info" role="status">${r && r.already_queued ? "Ce clip est déjà en file de téléchargement." : "Téléchargement en cours…"}</p>`;
      pollDl();
    }).catch(() => { $("mv-add-progress").innerHTML = `<p class="cvs-note cvs-note--danger" role="alert">Le téléchargement n'a pas pu démarrer.</p>`; }).finally(()=>{_dlPending=false;});
  }
  function pollDl() {
    clearTimeout(_dlTimer);
    const status=_dlJobId!=null?API.get("/api/youtube/jobs").then(d=>{
      const j=(d.jobs||[]).find(j=>String(j.id)===String(_dlJobId));
      if(!j)return null;
      const busy=j.status==='queued'||j.status==='running';
      return {running:busy,pct:j.pct,phase:j.status==='done'?'terminé':j.status==='queued'?tr('En file d’attente'):j.phase,title:j.title,error:['error','cancelled'].includes(j.status)?(j.error||tr('Téléchargement interrompu')):''};
    }):Promise.resolve(null);
    status.then(s => {
      const p = $("mv-add-progress");
      if (!s || !p) return;
      if (s.error) { p.innerHTML = `<p class="cvs-note cvs-note--danger" role="alert">${tr("Échec : {error}", { error: E(s.error) })}</p>`; return; }
      if (s.running) {
        p.innerHTML = `<p class="cvs-note cvs-note--info cv-tnum" role="status">${E(s.phase)} ${s.pct || 0} % · ${E(s.title)}</p>`;
        _dlTimer = setTimeout(pollDl, 1200);
      } else if (s.phase === "terminé") {
        p.innerHTML = `<p class="cvs-note cvs-note--success" role="status">${tr("Ajouté : {title} est dans la bibliothèque.", { title: E(s.title || tr("le clip")) })}</p>`;
        load(true).then(() => { if (viewActive() && !S.page && !S.q) render(); }).catch(() => {});
      }
    }).catch(() => {});
  }

  /* ══ MENU ⋮ (popover sur ordinateur, feuille sur téléphone et TV) ══════ */
  let MN = null;
  function menuItems(c, ctx) {
    const a = c.linkArt || (c.art && !c.art.unknown ? c.art : null);
    const items = [
      { ic: IC.play, label: "Lire", act: () => { const l = ctx.list || [c]; const i = Math.max(0, l.findIndex(x => x.id === c.id)); play(l, i, ctx.name || ""); } },
      { ic: IC.next, label: "Lire ensuite", act: () => enqueue([c], true) },
      { ic: IC.queue, label: "Ajouter à la file d'attente", act: () => enqueue([c], false) },
      ...(window.CvVideoQueue ? [{ ic: IC.queue, label: "Ajouter à la file vidéo", act: () => window.CvVideoQueue.add({ kind: "clip", id: c.id, title: [c.artistLabel, c.title].filter(Boolean).join(" — ") }) }] : []),
      { ic: IC.playlist, label: "Ajouter à une playlist…", act: () => addToPlaylist(c) },
    ];
    if (a && !a.unknown) {
      items.push({ sep: true });
      if (!(S.page && S.page.type === "artist" && S.page.mk === a.mk)) items.push({ ic: IC.artist, label: tr("Voir l'artiste · {name}", { name: a.name }), act: () => openArtist(a.mk) });
      if (a.n > 1) items.push({ ic: IC.shuffle, label: tr("Mix de {name}", { name: a.name }), act: () => playShuffled(a.clips, a.name, c) });
    }
    if (ctx.playlistId) {
      items.push({ sep: true });
      items.push({ ic: IC.trash, label: "Retirer de la playlist", danger: true, act: () => {
        API.plRemove(ctx.playlistId, c.itemId || c.id).then(() => { say("Retiré de la playlist", "success"); openPlaylist(ctx.playlistId, { noPush: true, keepScroll: true }); })
          .catch(() => say("Impossible de retirer ce clip", "error"));
      } });
    }
    return items;
  }
  function openMenu(c, anchor, ctx, opts) {
    closeMenu();
    const items = menuItems(c, ctx || {});
    const sheet = isPhone() || isTV();
    const el = document.createElement("div");
    const list = items.map((it, i) => it.sep ? '<div class="cv-menu__sep" role="separator"></div>'
      : `<button type="button" role="menuitem" class="cv-menu__item${it.danger ? " cv-menu__item--danger" : ""}" data-i="${i}">${it.ic}<span>${E(it.label)}</span></button>`).join("");
    const head = `<div class="clp-menu__head" aria-hidden="true"><img src="${API.mvThumbUrl(c.id)}" alt=""><div class="clp-menu__t" data-no-tr><b>${E(c.title)}</b><span>${E(c.artistLabel)}</span></div></div>`;
    let veil = null;
    if (sheet) {
      el.className = "cv-sheet clp-menu";
      el.setAttribute("role", "dialog");
      el.setAttribute("aria-modal", "true");
      el.setAttribute("aria-label", tr("Actions : {title}", { title: c.title }));
      el.innerHTML = head + `<div role="menu" aria-label="${E(tr("Actions : {title}", { title: c.title }))}">${list}</div>`;
      veil = document.createElement("div");
      veil.className = "cv-veil clp-menu-veil";
      veil.addEventListener("click", () => closeMenu(true));
      document.body.appendChild(veil);
      document.body.classList.add("cv-modal-open");
    } else {
      el.className = "cv-menu clp-menu";
      el.setAttribute("role", "menu");
      el.setAttribute("aria-label", tr("Actions : {title}", { title: c.title }));
      el.innerHTML = head + list;
    }
    document.body.appendChild(el);
    if (!sheet) {
      const r = (anchor && anchor.getBoundingClientRect()) || { left: window.innerWidth / 2, right: window.innerWidth / 2, top: window.innerHeight / 2, bottom: window.innerHeight / 2 };
      const w = el.offsetWidth, h = el.offsetHeight;
      let x = r.right - w, y = r.bottom + 6;
      if (y + h > window.innerHeight - 8) y = Math.max(8, r.top - h - 6);
      x = Math.max(8, Math.min(x, window.innerWidth - w - 8));
      el.style.left = Math.round(x) + "px";
      el.style.top = Math.round(Math.max(8, Math.min(y, window.innerHeight - h - 8))) + "px";
    }
    const card = anchor && anchor.closest ? anchor.closest(".clp-card") : null;
    if (card) card.classList.add("is-menu-open");
    if (anchor && anchor.setAttribute) anchor.setAttribute("aria-expanded", "true");
    const prev = document.activeElement && document.activeElement !== document.body ? document.activeElement : anchor;
    MN = { el, veil, prev, card, anchor, sheet };
    el.addEventListener("click", e => {
      const b = e.target.closest("[data-i]");
      if (!b) return;
      e.stopPropagation();
      const it = items[+b.dataset.i];
      closeMenu(true);
      if (it && it.act) it.act();
    });
    document.addEventListener("keydown", menuKeys, true);
    setTimeout(() => {
      if (!MN || MN.el !== el) return;
      document.addEventListener("pointerdown", menuOutside, true);
      window.addEventListener("resize", menuDismiss);
      if (!sheet) { const v = view(); if (v) v.addEventListener("scroll", menuDismiss, { passive: true }); }
    }, 0);
    heroHold("menu", true);
    // Clavier / télécommande : 1er élément focalisé. Souris / tactile : le menu lui-même
    // (les flèches restent actives, sans anneau de focus inutile sur « Lire »).
    const first = el.querySelector(".cv-menu__item");
    if (opts && opts.kbd && first) first.focus({ preventScroll: true });
    else { el.tabIndex = -1; el.focus({ preventScroll: true }); }
  }
  function menuDismiss() { closeMenu(false); }
  let _skipOpen = null;    // 2e clic sur le même ⋮ : ferme le menu au lieu de le rouvrir
  function menuOutside(e) {
    if (!MN || MN.el.contains(e.target)) return;
    if (MN.anchor && MN.anchor.contains && MN.anchor.contains(e.target)) { _skipOpen = MN.anchor; setTimeout(() => { _skipOpen = null; }, 400); }
    closeMenu(false);
  }
  function closeMenu(restore) {
    if (!MN) return;
    const m = MN;
    MN = null;
    document.removeEventListener("keydown", menuKeys, true);
    document.removeEventListener("pointerdown", menuOutside, true);
    window.removeEventListener("resize", menuDismiss);
    const v = view();
    if (v) v.removeEventListener("scroll", menuDismiss);
    m.el.remove();
    if (m.veil) { m.veil.remove(); if (!document.querySelector(".cvs-dialog-veil, .clp-menu-veil")) document.body.classList.remove("cv-modal-open"); }
    if (m.card) m.card.classList.remove("is-menu-open");
    if (m.anchor && m.anchor.setAttribute) m.anchor.setAttribute("aria-expanded", "false");
    heroHold("menu", false);
    if (restore && m.prev && m.prev.isConnected) { try { m.prev.focus({ preventScroll: true }); } catch (_) {} }
  }
  function menuKeys(e) {
    if (!MN) return;
    const btns = [...MN.el.querySelectorAll(".cv-menu__item")];
    const i = btns.indexOf(document.activeElement);
    let t = null;
    if (e.key === "Escape" || e.key === "BrowserBack" || e.key === "GoBack" || e.key === "Tab" || (e.key === "Backspace" && i >= 0)) {
      e.preventDefault(); e.stopPropagation(); closeMenu(true); return;
    }
    if (e.key === "ArrowDown") t = btns[(i + 1) % btns.length];
    else if (e.key === "ArrowUp") t = btns[i < 0 ? btns.length - 1 : (i - 1 + btns.length) % btns.length];
    else if (e.key === "Home") t = btns[0];
    else if (e.key === "End") t = btns[btns.length - 1];
    else if (e.key === "ArrowLeft" || e.key === "ArrowRight") { e.preventDefault(); e.stopPropagation(); return; }
    if (t) { e.preventDefault(); e.stopPropagation(); t.focus(); }
  }

  /* ══ File d'attente de la page ═════════════════════════════════════════ */
  function renderQbar() {
    let bar = $("clp-qbar");
    if (!S.queue.length) { if (bar) bar.hidden = true; return; }
    const v = view();
    if (!bar && v) {
      bar = document.createElement("div");
      bar.id = "clp-qbar";
      bar.className = "clp-qbar";
      bar.setAttribute("role", "region");
      bar.setAttribute("aria-label", "File d'attente");
      v.appendChild(bar);
      bar.addEventListener("click", e => {
        const b = e.target.closest("[data-q]");
        if (!b) return;
        if (b.dataset.q === "play") playQueue();
        else { S.queue = []; renderQbar(); say("File d'attente vidée", "success"); }
      });
    }
    if (!bar) return;
    const n = S.queue.length;
    bar.innerHTML = `<div class="clp-qbar__thumbs" aria-hidden="true">${S.queue.slice(0, 4).map(c => `<img src="${API.mvThumbUrl(c.id)}" alt="">`).join("")}</div>
      <div class="clp-qbar__text"><b>${tr("File d'attente · {n}", { n: plural(n, "clip") })}</b><span>${E(S.queue[0].title)}${n > 1 ? tr(" puis {n}", { n: plural(n - 1, "autre") }) : ""}</span></div>
      <div class="clp-qbar__actions"><button type="button" class="cv-btn cv-btn--play cv-btn--sm" data-q="play">${IC.play}<span>Lire</span></button>
      <button type="button" class="cv-iconbtn cv-iconbtn--sm" data-q="clear" aria-label="Vider la file d'attente" title="Vider la file d'attente">${IC.close}</button></div>`;
    bar.hidden = false;
  }

  /* ══ Onglets, rendu, navigation ════════════════════════════════════════ */
  function setTab(tab) {
    S.tab = tab;
    document.querySelectorAll("#view-musicvideo [data-vtab]").forEach(b => {
      const on = b.dataset.vtab === tab;
      b.classList.toggle("active", on);
      b.setAttribute("aria-selected", on ? "true" : "false");
      b.tabIndex = on ? 0 : -1;
      // Barre d'onglets qui défile (téléphone) : l'onglet choisi reste visible
      if (on) {
        const tl = b.parentElement;
        if (tl && tl.scrollWidth > tl.clientWidth + 2) {
          const x = b.offsetLeft - tl.offsetLeft;
          if (x < tl.scrollLeft || x + b.offsetWidth > tl.scrollLeft + tl.clientWidth) tl.scrollTo({ left: Math.max(0, x - 16), behavior: reduced() ? "auto" : "smooth" });
        }
      }
    });
  }
  function show(tab, opts) {
    opts = opts || {};
    S.navShow = !!opts.fromNav;
    if (S.q && !opts.keepSearch) clearSearch(false);
    closeMenu(); stopCardPreview();
    S.page = null;
    setTab(tab);
    render();
    // Changement d'onglet en bas de page : on remonte juste sous la barre d'onglets
    if (!opts.fromNav) scrollToContent(false);
  }
  /* Haut du contenu calé sous la barre d'onglets collante (sa position « collée » ne
     sert pas : offsetTop d'un élément sticky suit le défilement). */
  function scrollToContent(force) {
    const v = view(), c = content(), bar = v && (v.querySelector(".cv-section-nav") || v.querySelector(".clp-bar"));
    if (!v || !c) return;
    const pt = parseFloat(getComputedStyle(v).paddingTop) || 0;
    const sticky = bar && getComputedStyle(bar).position === "sticky";
    // bas de la barre collée = marge haute de la vue + son décalage « top » + sa hauteur
    const below = sticky ? pt + (parseFloat(getComputedStyle(bar).top) || 0) + bar.offsetHeight + 12 : pt;
    const target = Math.max(0, c.offsetTop - below);
    if (force || v.scrollTop > target) v.scrollTop = target;
  }
  function render() {
    if (S.q) { renderSearch(); return; }
    const tab = S.tab;
    if (tab !== "home") stopHero();
    if (tab === "playlists") { renderPlaylists(); return; }
    if (tab === "requests") { renderRequests(); return; }
    if (tab === "sg") { renderSg(); return; }
    if (!S.ready) {
      content().innerHTML = skeleton(tab === "home" ? "home" : tab === "artists" ? "artists" : "grid");
      load().then(() => { if (S.tab === tab && !S.page && !S.q) render(); }).catch(() => { if (S.tab === tab && !S.page && !S.q) showLoadError(); });
      return;
    }
    if (tab === "home") renderHome();
    else if (tab === "all") renderAll();
    else if (tab === "artists") renderArtists();
  }
  function go(spec) {
    spec = String(spec || "");
    if (spec.indexOf("artist:") === 0) { openArtist(spec.slice(7)); return; }
    navInto(null);
    if (spec === "artists") { show("artists"); return; }
    if (spec === "sg") { show("sg"); scrollToContent(true); return; }
    if (spec.indexOf("all") === 0) {
      const p = spec.split(":");
      S.fGenre = ""; S.fDecade = 0; S.fKind = ""; S.sort = "recent";
      if (p[1] === "g") S.fGenre = p[2] || "";
      else if (p[1] === "d") S.fDecade = +p[2] || 0;
      else if (p[1] === "k") S.fKind = p[2] || "";
      show("all");
      scrollToContent(true);
    }
  }

  /* ── Clics (délégués : un écouteur pour toute la page) ──────────────────── */
  function listOf(el) {
    const host = el.closest("[data-list]");
    return host ? (S.lists[host.dataset.list] || []) : [];
  }
  function listName(el) {
    const host = el.closest("[data-list]");
    if (!host) return "";
    const id = host.dataset.list;
    const t = host.querySelector(".cv-row__title");
    if (t) return t.textContent;
    if (id === "artist" && S.page && S.page.mk) { const a = S.byMk.get(S.page.mk); return a ? a.name : ""; }
    if (id === "playlist" && S.page) return S.page.name || "Playlist";
    if (id === "search") return tr("Recherche « {q} »", { q: S.q });
    if (id === "all") return tr("Tous les clips");
    return "";
  }
  function ctxOf(el) {
    const ctx = { list: listOf(el), name: listName(el) };
    if (S.page && S.page.type === "playlist" && el.closest('[data-list="playlist"]')) ctx.playlistId = S.page.id;
    return ctx;
  }
  function onContentClick(e) {
    const t = e.target;
    const go1 = t.closest("[data-go]");
    if (go1) { e.preventDefault(); go(go1.dataset.go); return; }
    const req = t.closest("[data-req]");
    if (req) { reqAction(req.dataset.req, +req.dataset.rid, req.closest(".rq-row")); return; }
    const sgc = t.closest(".clp-sg");
    if (sgc) {
      const it = SG.byKey.get(sgc.dataset.sgk);
      if (t.closest(".clp-sg__btn")) { e.preventDefault(); e.stopPropagation(); if (it) sgPrimary(it); return; }
      if (t.closest(".cv-card__link")) { e.preventDefault(); if (it) sgOpen(it); return; }
    }
    const actEl = t.closest("[data-act]");
    if (actEl && !actEl.closest(".clp-hero")) {
      const act = actEl.dataset.act;
      if (act === "menu") {
        e.preventDefault(); e.stopPropagation();
        if (_skipOpen === actEl) { _skipOpen = null; return; }
        const card = actEl.closest(".clp-card"), c = card && S.byId.get(card.dataset.cid);
        const l = listOf(actEl);
        const cc = (l.find(x => x.id === (card && card.dataset.cid))) || c;
        if (cc) openMenu(cc, actEl, ctxOf(actEl), { kbd: e.detail === 0 });
        return;
      }
      onAction(act, actEl, e);
      return;
    }
    const plc = t.closest(".clp-plcard .cv-card__link");
    if (plc) { e.preventDefault(); openPlaylist(+plc.closest(".clp-plcard").dataset.pl); return; }
    const ac = t.closest(".clp-artist .cv-card__link");
    if (ac) { e.preventDefault(); openArtist(ac.closest(".clp-artist").dataset.mk); return; }
    const cl = t.closest(".clp-card .cv-card__link");
    if (cl) {
      e.preventDefault();
      const id = cl.closest(".clp-card").dataset.cid;
      const l = listOf(cl);
      const i = l.findIndex(x => x.id === id);
      if (i >= 0) play(l, i, listName(cl)); else if (S.byId.get(id)) play([S.byId.get(id)], 0, "");
      return;
    }
    const sort = t.closest("[data-sort]");
    if (sort) { S.sort = sort.dataset.sort; content().querySelectorAll("[data-sort]").forEach(b => { const on = b === sort; b.setAttribute("aria-selected", on ? "true" : "false"); b.tabIndex = on ? 0 : -1; }); fillAll(); return; }
    const asort = t.closest("[data-asort]");
    if (asort) { S.artSort = asort.dataset.asort; renderArtists(); const b = content().querySelector(`[data-asort="${S.artSort}"]`); if (b) b.focus({ preventScroll: true }); return; }
    const chip = t.closest(".clp-chips [data-f]");
    if (chip) {
      const [k, v] = chip.dataset.f.split(":");
      const on = chip.getAttribute("aria-pressed") !== "true";
      if (k === "g") S.fGenre = on ? v : "";
      else if (k === "d") S.fDecade = on ? +v : 0;
      else if (k === "k") S.fKind = on ? v : "";
      content().querySelectorAll(".clp-chips [data-f]").forEach(b => {
        const [bk, bv] = b.dataset.f.split(":");
        const p = bk === "g" ? S.fGenre === bv : bk === "d" ? String(S.fDecade) === bv : S.fKind === bv;
        b.setAttribute("aria-pressed", p ? "true" : "false");
      });
      fillAll();
    }
  }
  function onAction(act, el) {
    if (act === "back") goBack();
    else if (act === "request") openAdd();
    else if (act === "hist-clear") {
      histClear();
      const row = content().querySelector('.clp-row[data-list="vus"]');
      if (row) row.remove();
      say("Historique des clips effacé", "success");
    } else if (act === "reshuffle") {
      S.randSeed = (Math.random() * 1e9) | 0;
      const row = replaceRow({ id: "random", title: "Au hasard", sub: "Une sélection différente à chaque visite", list: diverse(S.all, rng(S.randSeed), 24), tool: { act: "reshuffle", label: "Mélanger", icon: IC.shuffle } });
      const b = row && row.querySelector('[data-act="reshuffle"]');
      if (b) b.focus({ preventScroll: true });
    } else if (act === "all-play") play(S.lists.all || [], 0, tr("Tous les clips"));
    else if (act === "all-shuffle") playShuffled(S.lists.all || [], tr("Tous les clips"));
    else if (act === "more") appendMore();
    else if (act === "artist-play") play(S.lists.artist || [], 0, listName(content().querySelector('[data-list="artist"]') || el));
    else if (act === "artist-shuffle") { const a = S.page && S.byMk.get(S.page.mk); playShuffled(S.lists.artist || [], a ? a.name : ""); }
    else if (act === "pl-play") play(S.lists.playlist || [], 0, (S.page && S.page.name) || "Playlist");
    else if (act === "pl-shuffle") playShuffled(S.lists.playlist || [], (S.page && S.page.name) || "Playlist");
    else if (act === "pl-rename" && S.page && typeof CvDialog !== "undefined") {
      const id = S.page.id;
      CvDialog.prompt({ title: "Renommer la playlist", value: S.page.name || "", confirmLabel: "Renommer", maxlength: 80 })
        .then(n => { if (n && n.trim()) API.plRename(id, n.trim()).then(() => openPlaylist(id, { noPush: true, keepScroll: true })).catch(() => say("Renommage impossible", "error")); });
    } else if (act === "pl-delete" && S.page && typeof CvDialog !== "undefined") {
      const id = S.page.id, name = S.page.name || "";
      CvDialog.confirm({ title: "Supprimer cette playlist ?", body: tr("« {name} » sera supprimée. Les clips restent dans la bibliothèque.", { name }), confirmLabel: "Supprimer", danger: true })
        .then(ok => { if (ok) API.plDelete(id).then(() => { say("Playlist supprimée", "success"); goBack(); }).catch(() => say("Suppression impossible", "error")); });
    }
  }

  /* ── Clavier ───────────────────────────────────────────────────────────── */
  let _lp = null;          // appui long OK (TV)
  function cardOf(el) { return el && el.closest ? el.closest(".clp-card") : null; }
  function openCardMenu(link) {
    const card = cardOf(link);
    if (!card) return;
    const c = (listOf(link).find(x => x.id === card.dataset.cid)) || S.byId.get(card.dataset.cid);
    if (c) openMenu(c, card.querySelector('[data-act="menu"]') || link, ctxOf(link), { kbd: true });
  }
  function onContentKey(e) {
    const t = e.target;
    const link = t.closest && t.closest(".cv-card__link");
    if (link && cardOf(link) && (e.key === "ContextMenu" || (e.key === "F10" && e.shiftKey))) { e.preventDefault(); openCardMenu(link); return; }
    // TV : appui long sur OK → menu ⋮ ; appui court → lecture
    if (link && cardOf(link) && isTV() && (e.key === "Enter" || e.key === " ")) {
      e.preventDefault();
      if (e.repeat || _lp) return;
      const key = e.key;
      _lp = { link, t: setTimeout(() => {
        if (!_lp || _lp.link !== link) return;
        _lp = null;
        // Le relâchement de la touche arrive dans le menu : on l'avale (Espace y cliquerait « Lire »)
        const swallow = ev => { if (ev.key === key) { ev.preventDefault(); ev.stopPropagation(); document.removeEventListener("keyup", swallow, true); } };
        document.addEventListener("keyup", swallow, true);
        setTimeout(() => document.removeEventListener("keyup", swallow, true), 4000);
        openCardMenu(link);
      }, 550) };
      return;
    }
    // Onglets du tri (segments) : ←/→
    const seg = t.closest && t.closest(".clp-tools .cv-seg");
    if (seg && (e.key === "ArrowLeft" || e.key === "ArrowRight") && !e.defaultPrevented) {
      const items = [...seg.querySelectorAll(".cv-seg__item")];
      const i = items.indexOf(t);
      if (i >= 0) { e.preventDefault(); const n = items[(i + (e.key === "ArrowLeft" ? -1 : 1) + items.length) % items.length]; n.focus(); n.click(); }
      return;
    }
    // Grilles : flèches en 2D (ordinateur ; la TV a sa navigation spatiale)
    if (!link || e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey) return;
    const grid = link.closest(".clp-grid, .clp-artist-grid");
    if (!grid || !/^(Arrow(Up|Down|Left|Right)|Home|End)$/.test(e.key)) return;
    const links = [...grid.querySelectorAll(":scope > .cv-card > .cv-card__link")];
    const i = links.indexOf(link);
    if (i < 0) return;
    let n = null;
    if (e.key === "ArrowRight") n = links[i + 1];
    else if (e.key === "ArrowLeft") n = links[i - 1];
    else if (e.key === "Home") n = links[0];
    else if (e.key === "End") n = links[links.length - 1];
    else {
      const r = link.getBoundingClientRect(), cx = r.left + r.width / 2;
      const down = e.key === "ArrowDown";
      let best = null, bd = Infinity;
      links.forEach(l => {
        const b = l.getBoundingClientRect();
        if (down ? b.top <= r.top + 4 : b.top >= r.top - 4) return;
        const dy = Math.abs(b.top - r.top), dx = Math.abs(b.left + b.width / 2 - cx);
        const d = dy * 4 + dx;
        if (d < bd) { bd = d; best = l; }
      });
      n = best;
    }
    if (!n) return;
    e.preventDefault();
    links.forEach(l => { l.tabIndex = l === n ? 0 : -1; });
    n.focus({ preventScroll: true });
    try { n.scrollIntoView({ block: "nearest", inline: "nearest", behavior: reduced() ? "auto" : "smooth" }); } catch (_) {}
    if (grid.dataset.list === "all" && links.indexOf(n) > links.length - 9) appendMore();
  }
  function onContentKeyUp(e) {
    if (!_lp || (e.key !== "Enter" && e.key !== " ")) return;
    const lp = _lp;
    _lp = null;
    clearTimeout(lp.t);
    if (lp.link.isConnected) lp.link.click();
  }
  function onFocusIn(e) {
    const link = e.target.closest && e.target.closest(".cv-card__link");
    if (!link) return;
    const grid = link.closest(".clp-grid, .clp-artist-grid");
    if (grid) grid.querySelectorAll(":scope > .cv-card > .cv-card__link").forEach(l => { l.tabIndex = l === link ? 0 : -1; });
    else if (typeof _rovingSet === "function" && link.closest(".cv-row__track")) _rovingSet(link);
  }

  /* ── Images : fondu au chargement, repli ─────────────────────────────── */
  function onImgLoad(e) {
    const im = e.target;
    if (!im.classList || !im.classList.contains("cv-card__img")) return;
    im.classList.add("is-loaded");
    const a = im.closest(".cv-card__art");
    if (a) a.classList.remove("is-loading");
  }
  function onImgError(e) {
    const im = e.target;
    if (!im.classList || !im.classList.contains("cv-card__img")) return;
    if (im.dataset.fb && !im._fb) { im._fb = 1; im.src = im.dataset.fb; return; }
    const card = im.closest(".clp-card");
    if (card && !im._retry) {          // vignette créée à la volée par le serveur : 2e essai
      im._retry = 1;
      const again = im.src + (im.src.indexOf("?") >= 0 ? "&" : "?") + "r=1";
      setTimeout(() => { if (im.isConnected) im.src = again; }, 1500);
      return;
    }
    const art = im.closest(".cv-card__art");
    if (art) {
      art.classList.remove("is-loading");
      if (card) { const c = S.byId.get(card.dataset.cid); art.insertAdjacentHTML("afterbegin", `<div class="cv-card__fallback clp-fb" style="--h:${hue(c ? c.title : "")}"><span data-no-tr>${E(c ? c.title : "")}</span></div>`); }
    }
    im.remove();
  }

  /* ══ Mise en place ═════════════════════════════════════════════════════ */
  function wire() {
    const c = content();
    if (!c) return false;
    c.addEventListener("click", onContentClick);
    c.addEventListener("keydown", onContentKey);
    document.addEventListener("keyup", onContentKeyUp, true);      // relâchement d'OK, où qu'il arrive
    document.addEventListener("keydown", () => { S.touched = true; }, { capture: true, once: true });
    c.addEventListener("focusin", onFocusIn);
    c.addEventListener("load", onImgLoad, true);
    c.addEventListener("error", onImgError, true);
    c.addEventListener("submit", e => {
      if (e.target.dataset.form === "plnew") { e.preventDefault(); const i = $("clp-plname"); plCreate(i ? i.value.trim() : ""); }
    });
    // Aperçu au survol (souris)
    c.addEventListener("pointerover", e => {
      if (e.pointerType && e.pointerType !== "mouse") return;
      const card = e.target.closest && e.target.closest(".clp-card");
      if (!card || card === CP.card || card === CP.pending) return;
      clearTimeout(CP.t);
      CP.pending = card;
      CP.t = setTimeout(() => { CP.pending = null; if (card.isConnected && card.matches(":hover") && !MN) startCardPreview(card); }, 650);
    }, { passive: true });
    c.addEventListener("pointerout", e => {
      if (e.pointerType && e.pointerType !== "mouse") return;
      const card = e.target.closest && e.target.closest(".clp-card");
      if (!card || (e.relatedTarget && card.contains(e.relatedTarget))) return;
      if (CP.pending === card) { clearTimeout(CP.t); CP.pending = null; }
      if (CP.card === card) stopCardPreview();
    }, { passive: true });
    // Onglets
    const tabs = [...document.querySelectorAll("#view-musicvideo [data-vtab]")];
    tabs.forEach(b => b.addEventListener("click", () => show(b.dataset.vtab)));
    const tl = document.querySelector("#view-musicvideo .clp-tabs");
    if (tl) {
      tl.addEventListener("keydown", e => {
        if (e.key !== "ArrowLeft" && e.key !== "ArrowRight" || e.defaultPrevented) return;
        const vis = tabs.filter(b => !b.hidden);
        const i = vis.indexOf(document.activeElement);
        if (i < 0) return;
        e.preventDefault();
        const n = vis[(i + (e.key === "ArrowLeft" ? -1 : 1) + vis.length) % vis.length];
        n.focus(); n.click();
      });
      // Onglets plus larges que l'écran : fondu du côté où il en reste (sections.css, data-fade)
      let raf = 0;
      const fade = () => {
        raf = 0;
        const max = tl.scrollWidth - tl.clientWidth;
        const l = tl.scrollLeft > 2, r = max > 2 && tl.scrollLeft < max - 2;
        if (l || r) tl.dataset.fade = l && r ? "both" : (r ? "end" : "start");
        else delete tl.dataset.fade;
      };
      const later = () => { if (!raf) raf = requestAnimationFrame(fade); };
      tl.addEventListener("scroll", later, { passive: true });
      window.addEventListener("resize", later);
      S.tabFade = later;
      setTimeout(fade, 300);
    }
    // En-tête
    const rq = $("mv-req-btn");
    if (rq) rq.addEventListener("click", () => openAdd());
    const ad = $("mv-add-btn");
    if (ad) ad.addEventListener("click", openAdd);
    // Téléchargement pour tous les comptes
    const mc = $("mv-add-close");
    if (mc) mc.addEventListener("click", closeAdd);
    $("mv-add-auto-toggle")?.addEventListener("click", () => {
      const toggle = $("mv-add-auto-toggle"); toggle.disabled = true;
      API.post("/api/music/clip-watch", { enabled: toggle.getAttribute("aria-checked") !== "true" }).then(paintAutoClips).catch(() => { toggle.disabled = false; say("Le suivi n’a pas pu être modifié", "error"); });
    });
    document.querySelectorAll(".mv-add-tab").forEach(b => b.addEventListener("click", () => addTab(b.dataset.addtab)));
    const ag = $("mv-add-go");
    if (ag) ag.addEventListener("click", ytSearch);
    const aq = $("mv-add-query");
    if (aq) aq.addEventListener("keydown", e => { if (e.key === "Enter") ytSearch(); });
    const lg = $("mv-add-link-go");
    if (lg) lg.addEventListener("click", () => download({ url: $("mv-add-link").value.trim(), artist: $("mv-add-artist").value.trim() }));
    const am = $("mv-add-modal");
    if (am) {
      // Un clic à côté garde la saisie ; seules la croix et Échap ferment la fenêtre.
      am.addEventListener("keydown", e => {
        if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); closeAdd(); }
        if (e.key === "Tab") {
          const buttons = [...am.querySelectorAll("button,input,[href]")].filter(el => !el.disabled && el.getClientRects().length);
          if (!buttons.length) return;
          const i = buttons.indexOf(document.activeElement);
          if (e.shiftKey && i <= 0) { e.preventDefault(); buttons.at(-1).focus(); }
          else if (!e.shiftKey && (i < 0 || i === buttons.length - 1)) { e.preventDefault(); buttons[0].focus(); }
        }
      });
    }
    // Lecteur : « Vus récemment », carte « En cours », pause des aperçus
    document.addEventListener("cv:clip-start", e => {
      const d = (e && e.detail) || {};
      if (d.id) { histAdd(d.id); setNow(d.id); }
    });
    const po = $("player-overlay");
    if (po && "MutationObserver" in window) {
      new MutationObserver(() => {
        if (playerActive()) {
          if (H.sound) setSound(false);
          heroHold("player", true);
          stopHeroVideo(); stopCardPreview(); closeMenu(false);
        } else {
          setNow("");
          heroHold("player", false);
          if (viewActive()) { refreshRecentRow(); schedulePreview(900); }
        }
      }).observe(po, { attributes: true, attributeFilter: ["class"] });
    }
    // La page quitte l'écran (autre section) : tout s'arrête
    const v = view();
    if (v && "MutationObserver" in window) {
      new MutationObserver(() => {
        if (viewActive()) return;
        closeAdd(); clearTimeout(SG.artistTimer);
        closeMenu(false); stopCardPreview();
        heroHold("view", true); stopHeroVideo();
      }).observe(v, { attributes: true, attributeFilter: ["class"] });
    }
    document.addEventListener("visibilitychange", () => {
      heroHold("hidden", document.hidden);
      if (document.hidden) { stopHeroVideo(); stopCardPreview(); }
      else if (viewActive()) schedulePreview(800);
    });
    window.addEventListener("hashchange", () => closeMenu(false));
    return true;
  }

  const Clips = {
    init() {
      if (!S.wired) { if (!wire()) return; S.wired = true; render(); }
      else {
        heroHold("view", false);
        if (S.tab === "home" && !S.page && !S.q) { refreshRecentRow(); schedulePreview(900); sgHomeSync(); }
      }
      if (S.tab !== "home") loadSg().catch(() => {});
      refreshStatus();
      renderQbar();
    },
    reload() { const before=catalogSignature();return load(true).then(() => {
      if(!viewActive())return;
      if(before===catalogSignature())return;
      const finishLive=window.CvLiveDom?.capture(document.getElementById('view-musicvideo'));
      try {
      if(S.q){renderSearch();return;}
      if(S.page?.type==="artist"){openArtist(S.page.mk,{noPush:true});return;}
      if(S.page?.type==="playlist"){openPlaylist(S.page.id,{noPush:true});return;}
      render();
      } finally {finishLive?.();}
    }); },
    openArtist: name => { const a = S.byKey.get(keyOf(name)); if (a) openArtist(a.mk); },
    play: id => { const c = S.byId.get(String(id)); if (c) play([c], 0, ""); },
    _state: S,
  };
  /* Recherche contextuelle (contrat CS1, app.js) : la page Clips « fournit » ses
     résultats au champ du haut — filtrage en place sur ordinateur, panneau ailleurs
     (et section « Clips » de la recherche « Tout » depuis l'accueil). */
  (window.CV_SEARCH = window.CV_SEARCH || {}).musicvideo = {
    label: "Clips",
    placeholder: tr("Rechercher un clip, un artiste…"),
    query(q, opts) {
      q = String(q || "").trim();
      const now = !!(opts && opts.now);
      clearTimeout(S.qT);
      S.qT = setTimeout(() => {
        runSearch(q);
        if (now && isTV()) { const f = content().querySelector(".clp-grid .cv-card__link, .clp-row .cv-card__link"); if (f) f.focus(); }
      }, now || !q ? 0 : 140);
    },
    value() { return S.q; },
    find(q, n) {
      return load().then(() => findClips(q).slice(0, n || 12).map(c => ({
        id: c.id, title: c.title, sub: [c.artistLabel, c.year || ""].filter(Boolean).join(" · "),
        img: API.mvThumbUrl(c.id), shape: "wide", badge: kindLabel(c.kind),
      })));
    },
    open(id) { const c = S.byId.get(String(id)); if (c) play([c], 0, ""); },
    empty: { label: "Télécharger ce clip", run: q => openAdd(q) },
  };
  window.Clips = Clips;
  window.MusicVideo = Clips;      // point d'entrée historique (app.js : setView → MusicVideo.init())
})();
