/* radio.js — RADIO EN DIRECT (contrat R2, design/CONTRATS_V3.md).
   Page #/radio : régions (Montréal d'abord), langue, styles, recherche (champ du haut,
   contrat CS1 : CV_SEARCH.radio, en fin de fichier) ; grille de
   stations avec logo, « ce qui joue » en direct ; lecteur en bas de l'écran (flux
   direct, HLS via hls.js, relais serveur en secours) ; jusqu'à 3 radios ÉPINGLÉES,
   affichées sur l'accueil (« Tes radios ») pour ne pas revenir ici à chaque fois.
   Dépend de app.js (API, esc, toast, cvsInitials, _cvsChip, App, setView). */
(function () {
  "use strict";

  const IC = {
    play: '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M8 5.5v13a1 1 0 0 0 1.5.86l10.5-6.5a1 1 0 0 0 0-1.72L9.5 4.64A1 1 0 0 0 8 5.5z"/></svg>',
    pause: '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><rect x="6.5" y="5" width="4" height="14" rx="1.2"/><rect x="13.5" y="5" width="4" height="14" rx="1.2"/></svg>',
    close: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18"/></svg>',
    pin: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 3.5h6l-1 5.5 3.2 3.2V14H6.8v-1.8L10 9z"/><path d="M12 14v6.5"/></svg>',
    pinOn: '<svg viewBox="0 0 24 24" fill="currentColor" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 3.5h6l-1 5.5 3.2 3.2V14H6.8v-1.8L10 9z"/><path d="M12 14v6.5" fill="none"/></svg>',
    note: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/></svg>',
    vol: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M11 5 6 9H3v6h3l5 4z"/><path d="M15.5 8.5a5 5 0 0 1 0 7M18.5 5.5a9 9 0 0 1 0 13"/></svg>',
    link: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M14 4h6v6M20 4l-9 9M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5"/></svg>',
    radio: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2.5" y="8" width="19" height="13" rx="2.5"/><path d="M7 8l10-5"/><circle cx="8.5" cy="14.5" r="2.6"/><path d="M14.5 12.5h4M14.5 16.5h4"/></svg>',
    chev: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 6l6 6-6 6"/></svg>',
    shuffle: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M16 3h5v5"/><path d="M4 20 21 3"/><path d="M21 16v5h-5"/><path d="M15 15l6 6"/><path d="M4 4l5 5"/></svg>',
  };
  const EQ = '<span class="rd-eq" aria-hidden="true"><i></i><i></i><i></i><i></i></span>';
  const MAX_PINS = 3;
  // Libellé propre à la radio quand le même mot français a un autre sens ailleurs
  // (le dictionnaire anglais est commun à tout le site : « Connexion… », « Français »).
  const byLang = (fr, en) => (window.cvI18n && cvI18n.isEn ? en : fr);
  const LANGS = [["", "Toutes les langues"], ["fr", byLang("Français", "French")], ["en", "English"]];

  const $ = id => document.getElementById(id);
  const _esc = s => (typeof esc === "function" ? esc(s) : String(s == null ? "" : s)
    .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;"));
  const _toast = (m, t) => { try { if (typeof toast === "function") toast(m, t || ""); } catch (_) {} };
  const _ls = {
    get(k, d) { try { const v = localStorage.getItem(k); return v == null ? d : v; } catch (_) { return d; } },
    set(k, v) { try { localStorage.setItem(k, v); } catch (_) {} },
  };

  const R = {
    data: null, byId: new Map(), loadedAt: 0, loading: null,
    region: _ls.get("cv_radio_region", "montreal"), genre: "", lang: "", q: "",
    pins: [], pinsLoaded: false,
    cur: null, audio: null, hls: null, state: "idle", triedRelay: false, pausedAt: 0,
    now: {}, nowTimer: null, gridTimer: null, homeTimer: null, view: "",
  };

  /* ── données ─────────────────────────────────────────────────────────────── */
  function ensureData(force) {
    if (R.data && !force && Date.now() - R.loadedAt < 10 * 60 * 1000) return Promise.resolve(R.data);
    if (R.loading) return R.loading;
    R.loading = API.get("/api/radio/stations").then(d => {
      if (!d || !d.ok) throw new Error("annuaire");
      R.data = d; R.loadedAt = Date.now();
      R.byId = new Map((d.stations || []).map(s => [s.id, s]));
      if (!(d.regions || []).some(r => r.id === R.region && r.count)) R.region = "montreal";
      return d;
    }).finally(() => { R.loading = null; });
    return R.loading;
  }
  function loadPins() {
    return API.get("/api/radio/pins").then(d => {
      R.pins = (d && d.pins) || []; R.pinsLoaded = true; return R.pins;
    }).catch(() => { R.pinsLoaded = true; return R.pins; });
  }
  const st = id => R.byId.get(id) || null;

  /* ── rendu : briques ─────────────────────────────────────────────────────── */
  function hue(name) { let h = 0; for (const c of String(name || "")) h = (h * 31 + c.charCodeAt(0)) % 360; return h; }
  function logoHtml(s, cls) {
    const ini = typeof cvsInitials === "function" ? cvsInitials(s.name) : String(s.name || "?").slice(0, 2);
    return `<span class="rd-logo ${cls || ""}" style="--h:${hue(s.name)}">` +
      `<img src="${_esc(s.logo)}" alt="" loading="lazy" decoding="async" onerror="this.hidden=true;this.nextElementSibling.hidden=false">` +
      `<span class="rd-logo__ph" hidden>${_esc(ini)}</span></span>`;
  }
  function subLine(s) {
    return [s.freq, s.city, s.genre_label].filter(Boolean).join(" · ");
  }
  function nowText(n) {
    if (!n || !n.ok) return "";
    if (n.artist && n.title) return `${n.artist} — ${n.title}`;
    return n.title || n.program || "";
  }
  function isPinned(id) { return R.pins.indexOf(id) >= 0; }
  function isCur(id) { return !!(R.cur && R.cur.id === id); }
  function playingNow(id) { return isCur(id) && (R.state === "playing" || R.state === "loading"); }

  function cardHtml(s, big) {
    const n = nowText(R.now[s.id]);
    const on = isPinned(s.id);
    const cur = isCur(s.id);
    return `<div class="rd-card${big ? " rd-card--big" : ""}${cur ? " is-current" : ""}${playingNow(s.id) ? " is-playing" : ""}" role="listitem" data-rid="${_esc(s.id)}">` +
      `<button type="button" class="rd-card__main" data-act="play" aria-label="${tr("Écouter {name} en direct", { name: _esc(s.name) })}">` +
        `<span class="rd-card__art">${logoHtml(s)}` +
          `<span class="rd-card__play" aria-hidden="true">${playingNow(s.id) ? EQ : IC.play}</span>` +
          (s.lang === "en" && (s.region === "montreal" || s.region === "quebec") ? '<span class="rd-card__lang" aria-hidden="true">EN</span>' : "") +
        `</span>` +
        `<span class="rd-card__name" data-no-tr>${_esc(s.name)}</span>` +
        `<span class="rd-card__sub">${_esc(subLine(s) || tr("En direct"))}</span>` +
        `<span class="rd-card__now" data-now="${_esc(s.id)}" data-no-tr${n ? "" : " hidden"}>${IC.note}<span>${_esc(n)}</span></span>` +
      `</button>` +
      `<button type="button" class="rd-card__pin${on ? " is-on" : ""}" data-act="pin" aria-pressed="${on ? "true" : "false"}" ` +
        `aria-label="${tr(on ? "Retirer de l'accueil : {name}" : "Épingler à l'accueil : {name}", { name: _esc(s.name) })}" title="${on ? "Retirer de l'accueil" : "Épingler à l'accueil"}">${on ? IC.pinOn : IC.pin}</button>` +
    `</div>`;
  }

  /* ── page Radio ──────────────────────────────────────────────────────────── */
  /* Recherche : chaque mot doit toucher le nom, la ville, la fréquence ou le style ; le nom
     qui COMMENCE par la recherche passe devant (« ckoi » → CKOI d'abord). */
  const fold = s => String(s || "").toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  function searchStations(q) {
    const nq = fold(String(q || "").trim()), toks = nq.split(/\s+/).filter(Boolean);
    if (!toks.length) return [];
    const rank = s => { const n = fold(s.name); return n.indexOf(nq) === 0 ? 0 : n.indexOf(nq) > 0 ? 1 : 2; };
    return ((R.data && R.data.stations) || [])
      .filter(s => { const h = fold([s.name, s.city, s.freq, s.genre_label].filter(Boolean).join(" ")); return toks.every(t => h.indexOf(t) >= 0); })
      .map((s, i) => ({ s, i, r: rank(s) })).sort((a, b) => a.r - b.r || a.i - b.i).map(x => x.s);
  }
  function filtered() {
    const all = (R.data && R.data.stations) || [];
    if ((R.q || "").trim()) return searchStations(R.q);
    return all.filter(s => (R.region === "all" || s.region === R.region)
      && (!R.genre || (s.genres || []).indexOf(R.genre) >= 0)
      && (!R.lang || s.lang === R.lang));
  }

  function renderRegions() {
    const bar = $("radio-regions"); if (!bar || !R.data) return;
    const regs = (R.data.regions || []).filter(r => r.count);
    const total = (R.data.stations || []).length;
    bar.innerHTML = regs.map(r =>
      `<button type="button" class="cv-seg__item" role="tab" data-region="${r.id}" aria-selected="${R.region === r.id && !R.q ? "true" : "false"}">${_esc(r.label)}<span class="rd-count">${r.count}</span></button>`
    ).join("") + `<button type="button" class="cv-seg__item" role="tab" data-region="all" aria-selected="${R.region === "all" && !R.q ? "true" : "false"}">Toutes<span class="rd-count">${total}</span></button>`;
    // Téléphone : la région choisie reste visible dans la bande qui défile
    const on = bar.querySelector('[aria-selected="true"]');
    if (on && bar.scrollWidth > bar.clientWidth) bar.scrollLeft = Math.max(0, on.offsetLeft - bar.offsetLeft - 16);
  }

  function renderFilters() {
    const bar = $("radio-filters"); if (!bar || !R.data) return;
    if (R.q) { bar.innerHTML = ""; bar.hidden = true; return; }
    bar.hidden = false;
    const inRegion = (R.data.stations || []).filter(s => R.region === "all" || s.region === R.region);
    const langs = new Set(inRegion.map(s => s.lang).filter(Boolean));
    const gcount = {};
    inRegion.forEach(s => (s.genres || []).forEach(g => { gcount[g] = (gcount[g] || 0) + 1; }));
    const chip = (attr, key, label, on, count) => (typeof _cvsChip === "function")
      ? _cvsChip(key, label, count, on, attr)
      : `<button type="button" class="cv-chip" ${attr}="${key}" aria-pressed="${on}">${_esc(label)}</button>`;
    let html = "";
    if (langs.size > 1) {
      html += LANGS.map(([k, lab]) => chip("data-lang", k || "*", lab, (R.lang || "") === k, null)).join("");
      html += '<span class="rd-filters__sep" aria-hidden="true"></span>';
    }
    html += chip("data-genre", "*", "Tous les styles", !R.genre, null);
    html += (R.data.genres || []).filter(g => gcount[g.id]).map(g => chip("data-genre", g.id, g.label, R.genre === g.id, gcount[g.id])).join("");
    bar.innerHTML = html;
  }

  function renderHero() {
    const box = $("radio-hero"); if (!box) return;
    const s = R.cur;
    if (!s) { box.hidden = true; box.innerHTML = ""; return; }
    const n = R.now[s.id] || {};
    const txt = nowText(n);
    const art = n.artwork || "";
    const playing = R.state === "playing" || R.state === "loading";
    const pinned = isPinned(s.id);
    box.hidden = false;
    box.classList.toggle("is-playing", playing);
    box.classList.toggle("is-loading", R.state === "loading");
    box.innerHTML =
      `<div class="rd-hero__bg" style="background-image:url('${_esc(art || s.logo)}')" aria-hidden="true"></div>` +
      `<div class="rd-hero__logo">${logoHtml(s, "rd-logo--hero")}</div>` +
      `<div class="rd-hero__meta">` +
        `<span class="rd-hero__live">${playing ? EQ : '<span class="cvs-live-dot"></span>'}${R.state === "loading" ? byLang("Connexion…", "Connecting…") : (R.state === "error" ? "Hors d'atteinte" : "En direct")}</span>` +
        `<h2 class="rd-hero__station" data-no-tr>${_esc(s.name)}</h2>` +
        (n.title
          ? `<p class="rd-hero__track" data-no-tr><span class="rd-hero__title">${_esc(n.title)}</span>${n.artist ? `<span class="rd-hero__artist">${_esc(n.artist)}</span>` : ""}</p>`
          : `<p class="rd-hero__track" data-no-tr><span class="rd-hero__artist">${_esc(txt || (s.has_now ? tr("À l'antenne en ce moment") : tr("Écoute en direct")))}</span></p>`) +
        `<p class="rd-hero__sub">${_esc(subLine(s))}</p>` +
      `</div>` +
      (art ? `<img class="rd-hero__cover" src="${_esc(art)}" alt="" decoding="async">` : "") +
      `<div class="rd-hero__actions">` +
        `<button type="button" class="rd-hero__play" data-act="toggle" aria-label="${playing ? "Pause" : "Écouter"}">${playing ? IC.pause : IC.play}</button>` +
        `<button type="button" class="cv-iconbtn rd-hero__pin${pinned ? " is-on" : ""}" data-act="pin" data-rid="${_esc(s.id)}" aria-pressed="${pinned}" title="${pinned ? "Retirer de l'accueil" : "Épingler à l'accueil"}" aria-label="${pinned ? "Retirer de l'accueil" : "Épingler à l'accueil"}">${pinned ? IC.pinOn : IC.pin}</button>` +
        `<button type="button" class="cv-iconbtn rd-hero__full" data-act="open-fs" title="Plein écran" aria-label="Plein écran">${TICON.expand}</button>` +
        (s.homepage ? `<a class="cv-iconbtn" href="${_esc(s.homepage)}" target="_blank" rel="noopener noreferrer" title="Site de la radio" aria-label="Site de la radio">${IC.link}</a>` : "") +
      `</div>`;
  }

  function renderPinsSection() {
    const box = $("radio-pins"); if (!box || !R.data) return;
    const pins = R.pins.map(st).filter(Boolean);
    let slots = pins.map(s =>
      `<div class="rd-slot is-filled${isCur(s.id) ? " is-current" : ""}" data-rid="${_esc(s.id)}">` +
        `<button type="button" class="rd-slot__main" data-act="play" aria-label="${tr("Écouter {name}", { name: _esc(s.name) })}">${logoHtml(s, "rd-logo--slot")}` +
          `<span class="rd-slot__meta"><span class="rd-slot__name" data-no-tr>${_esc(s.name)}</span><span class="rd-slot__sub">${_esc(subLine(s))}</span></span>` +
          `<span class="rd-slot__play" aria-hidden="true">${playingNow(s.id) ? EQ : IC.play}</span></button>` +
        `<button type="button" class="rd-slot__x" data-act="pin" aria-label="${tr("Retirer {name} de l'accueil", { name: _esc(s.name) })}" title="Retirer de l'accueil">${IC.close}</button>` +
      `</div>`).join("");
    for (let i = pins.length; i < MAX_PINS; i++) {
      slots += `<div class="rd-slot is-empty" aria-hidden="true"><span class="rd-slot__hint">${IC.pin}<span>Emplacement libre</span></span></div>`;
    }
    box.innerHTML =
      `<div class="cvs-section-head rd-pins__head"><h2 class="cvs-section-title" id="radio-pins-h">Sur ton accueil <span class="cvs-section-count">${pins.length}/${MAX_PINS}</span></h2>` +
      `<p class="rd-pins__note">${tr("Épingle jusqu'à {n} radios ({icon}) : elles t'attendent sur l'accueil, prêtes à jouer.", { n: MAX_PINS, icon: IC.pin })}</p></div>` +
      `<div class="rd-pins__grid">${slots}</div>`;
  }

  function renderBody() {
    const body = $("radio-body"); if (!body) return;
    if (!R.data) { body.innerHTML = '<div class="rd-grid rd-grid--skel">' + '<div class="rd-skel"></div>'.repeat(12) + "</div>"; return; }
    const list = filtered();
    const regionLabel = R.region === "all" ? tr("Toutes les radios")
      : ((R.data.regions || []).find(r => r.id === R.region) || {}).label || "";
    if (!list.length) {
      body.innerHTML = `<div class="cv-empty rd-empty"><div class="cv-empty__icon">${IC.radio}</div>` +
        `<h3 class="cv-empty__title">${R.q ? tr("Aucune radio pour « {q} »", { q: _esc(R.q) }) : tr("Aucune radio avec ces filtres")}</h3>` +
        `<p class="cv-empty__body">Essaie un autre nom, une autre ville ou un autre style.</p></div>`;
      return;
    }
    let html = "";
    if (R.q) {
      html += `<div class="cvs-section-head"><h2 class="cvs-section-title">Résultats <span class="cvs-section-count">${list.length}</span></h2></div>`;
      html += `<div class="rd-grid" role="list">${list.map(s => cardHtml(s)).join("")}</div>`;
      body.innerHTML = html; return;
    }
    const featured = (!R.genre && !R.lang) ? list.filter(s => s.featured) : [];
    if (featured.length) {
      html += `<div class="cvs-section-head"><h2 class="cvs-section-title">${tr("Les incontournables")}${R.region === "all" ? "" : " · " + _esc(regionLabel)}</h2>` +
        `<button type="button" class="cvs-more-link" data-act="shuffle">${IC.shuffle}<span>Au hasard</span></button></div>`;
      html += `<div class="rd-row" role="list">${featured.map(s => cardHtml(s, true)).join("")}</div>`;
    }
    const rest = featured.length ? list.filter(s => !s.featured) : list;
    if (rest.length) {
      html += `<div class="cvs-section-head"><h2 class="cvs-section-title">${featured.length ? "Toutes les autres" : _esc(regionLabel)} <span class="cvs-section-count">${rest.length}</span></h2>` +
        (featured.length ? "" : `<button type="button" class="cvs-more-link" data-act="shuffle">${IC.shuffle}<span>Au hasard</span></button>`) + `</div>`;
      html += `<div class="rd-grid" role="list">${rest.map(s => cardHtml(s)).join("")}</div>`;
    }
    body.innerHTML = html;
  }

  function renderPage() {
    renderHero(); renderPinsSection(); renderRegions(); renderFilters(); renderBody();
    const sub = $("radio-sub");
    if (sub && R.data) {
      const n = (R.data.stations || []).length;
      sub.textContent = tr("{n} radios en direct — Montréal, Québec, Canada, France et États-Unis. Le morceau en cours s'affiche quand la radio le partage.", { n });
    }
  }

  /* Rafraîchit l'état « en lecture » partout sans tout reconstruire. */
  function paintState() {
    document.querySelectorAll(".rd-card[data-rid]").forEach(el => {
      const id = el.dataset.rid;
      el.classList.toggle("is-current", isCur(id));
      el.classList.toggle("is-playing", playingNow(id));
      const p = el.querySelector(".rd-card__play");
      if (p) p.innerHTML = playingNow(id) ? EQ : IC.play;
    });
    document.querySelectorAll(".rd-slot[data-rid], .rd-hcard[data-rid]").forEach(el => {
      const id = el.dataset.rid;
      el.classList.toggle("is-current", isCur(id));
      el.classList.toggle("is-playing", playingNow(id));
      const p = el.querySelector(".rd-slot__play, .rd-hcard__play");
      if (p) p.innerHTML = playingNow(id) ? (el.classList.contains("rd-hcard") ? IC.pause : EQ) : IC.play;
      const b = el.querySelector(".rd-hcard__play");
      if (b) b.setAttribute("aria-label", tr(playingNow(id) ? "Pause : {name}" : "Écouter {name}", { name: (st(id) || {}).name || "" }));
    });
    if (R.view === "radio") renderHero();
    renderBar();
    if (FS.open) fsPaint();
  }
  function paintNow(id) {
    const txt = nowText(R.now[id]);
    document.querySelectorAll(`[data-now="${CSS.escape(id)}"]`).forEach(el => {
      const span = el.querySelector("span"); if (span) span.textContent = txt;
      el.hidden = !txt;
    });
    if (isCur(id)) { if (R.view === "radio") renderHero(); renderBar(); mediaMeta(); if (FS.open) fsPaintNow(); }
  }

  /* ── « Tes radios » sur l'accueil ────────────────────────────────────────── */
  function renderHome() {
    const box = $("home-radios"); if (!box) return;
    const pins = R.pins.map(st).filter(Boolean);
    if (!pins.length) { box.hidden = true; box.innerHTML = ""; return; }
    box.hidden = false;
    box.innerHTML =
      `<div class="cv-row__head rd-home__head"><h2 class="cv-row__title rd-home__title">${IC.radio}<span>Tes radios</span></h2>` +
      `<a class="cvs-more-link" href="#/radio" data-act="open-radio"><span>Toutes les radios</span>${IC.chev}</a></div>` +
      `<div class="rd-home__grid" role="list">` + pins.map(s => {
        const txt = nowText(R.now[s.id]);
        return `<div class="rd-hcard${isCur(s.id) ? " is-current" : ""}${playingNow(s.id) ? " is-playing" : ""}" role="listitem" data-rid="${_esc(s.id)}">` +
          `<button type="button" class="rd-hcard__main" data-act="play" aria-label="${tr("Écouter {name} en direct", { name: _esc(s.name) })}">${logoHtml(s, "rd-logo--home")}` +
            `<span class="rd-hcard__meta"><span class="rd-hcard__live"><span class="cvs-live-dot"></span>En direct</span>` +
            `<span class="rd-hcard__name" data-no-tr>${_esc(s.name)}</span>` +
            `<span class="rd-hcard__now" data-now="${_esc(s.id)}" data-no-tr${txt ? "" : " hidden"}>${IC.note}<span>${_esc(txt)}</span></span>` +
            `<span class="rd-hcard__sub">${_esc(subLine(s))}</span></span></button>` +
          `<button type="button" class="rd-hcard__play" data-act="toggle-id" aria-label="${tr(playingNow(s.id) ? "Pause : {name}" : "Écouter : {name}", { name: _esc(s.name) })}">${playingNow(s.id) ? IC.pause : IC.play}</button>` +
        `</div>`;
      }).join("") + `</div>`;
  }

  /* ── lecteur ─────────────────────────────────────────────────────────────── */
  function ensureAudio() {
    if (R.audio) return R.audio;
    const a = document.createElement("audio");
    a.id = "radio-audio"; a.preload = "none";
    // CORS : indispensable pour ANALYSER le son (visualiseur réel). Presque tous les serveurs
    // radio l'autorisent ; ceux qui refusent échouent tout de suite → relais (même origine).
    a.crossOrigin = "anonymous";
    a.volume = Math.min(1, Math.max(0, parseFloat(_ls.get("cv_radio_vol", "1")) || 1));
    a.addEventListener("playing", () => { R.state = "playing"; vzResume(); paintState(); msState("playing"); });
    a.addEventListener("waiting", () => { if (R.cur && !a.paused) { R.state = "loading"; paintState(); } });
    a.addEventListener("pause", () => {
      if (Date.now() - (R._tearAt || 0) < 800) return;       // pause « technique » d'un changement de radio
      if (R.cur && R.state !== "error") { R.state = "paused"; R.pausedAt = Date.now(); paintState(); msState("paused"); }
    });
    a.addEventListener("error", () => {
      if (!R.cur || !a.getAttribute("src")) return;
      if (!R.cur.hls && !R.triedRelay) { attach(R.cur, true); return; }
      fail();
    });
    document.body.appendChild(a);
    R.audio = a;
    return a;
  }
  /* ── Analyse du VRAI son (Web Audio) : alimente le visualiseur plein écran et les petits
     égaliseurs. Le graphe n'est créé qu'une fois (createMediaElementSource est définitif) et
     le contexte est relancé à chaque lecture (geste de l'utilisateur) : sinon, silence. */
  const VZ = { ctx: null, src: null, an: null, data: null, okAt: 0, raf: 0, last: 0, avg: {} };
  function vzEnsure() {
    if (VZ.an) return VZ.an;
    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC || !R.audio) return null;
    try {
      VZ.ctx = new AC();
      VZ.src = VZ.ctx.createMediaElementSource(R.audio);
      VZ.an = VZ.ctx.createAnalyser();
      VZ.an.fftSize = 2048;
      VZ.an.smoothingTimeConstant = 0.6;
      VZ.an.minDecibels = -90;          // plage large : une radio « forte » reste au milieu
      VZ.an.maxDecibels = -12;
      VZ.src.connect(VZ.an);
      VZ.an.connect(VZ.ctx.destination);
      VZ.data = new Uint8Array(VZ.an.frequencyBinCount);
    } catch (_) { VZ.an = null; }
    return VZ.an;
  }
  function vzResume() {
    vzEnsure();
    if (VZ.ctx && VZ.ctx.state === "suspended") { try { VZ.ctx.resume(); } catch (_) {} }
    vzLoop();
  }
  /* N bandes (échelle logarithmique 40 Hz → 14 kHz), 0..1 ; null si pas de signal analysable. */
  function vzBands(n) {
    if (!VZ.an || !VZ.data || !R.audio || R.audio.paused) return null;
    VZ.an.getByteFrequencyData(VZ.data);
    const bins = VZ.data.length, nyq = (VZ.ctx ? VZ.ctx.sampleRate : 44100) / 2;
    const out = new Array(n);
    // Moyenne récente PAR BANDE (~1 s) : on montre l'écart à cette moyenne → les barres
    // sautent sur la grosse caisse, la caisse claire, les attaques, au lieu de rester en haut.
    const avg = VZ.avg[n] || (VZ.avg[n] = new Float32Array(n).fill(0.5));
    let sum = 0;
    for (let i = 0; i < n; i++) {
      const f0 = 40 * Math.pow(350, i / n), f1 = 40 * Math.pow(350, (i + 1) / n);
      const b0 = Math.max(1, Math.floor(f0 / nyq * bins)), b1 = Math.max(b0 + 1, Math.ceil(f1 / nyq * bins));
      let acc = 0;
      for (let b = b0; b < b1 && b < bins; b++) acc += VZ.data[b];
      const v = acc / Math.max(1, Math.min(b1, bins) - b0) / 255;
      sum += v;
      avg[i] = avg[i] * 0.965 + v * 0.035;
      const punch = Math.max(0, v - avg[i] * 0.82) * 3.2;       // transitoires
      const body = Math.max(0, v - 0.25) * 0.45;                 // un peu du niveau, pour la forme
      out[i] = Math.min(1, punch + body);
    }
    if (sum > 0.02) VZ.okAt = Date.now();
    return Date.now() - VZ.okAt < 2500 ? out : null;   // 2,5 s de silence total = pas d'analyse possible
  }
  /* Petits égaliseurs (mini-lecteur, cartes, bandeau) : 4 barres = basses → aigus, en direct. */
  function vzLoop() {
    if (VZ.raf) return;
    const tick = now => {
      VZ.raf = 0;
      if (!R.audio || R.audio.paused || !R.cur) { document.body.classList.remove("rd-live-eq"); return; }
      VZ.raf = requestAnimationFrame(tick);
      if (document.hidden || now - VZ.last < 70) return;
      VZ.last = now;
      const b = vzBands(16);
      if (!b) { document.body.classList.remove("rd-live-eq"); return; }
      const g = (a, z) => { let m = 0; for (let i = a; i < z; i++) m = Math.max(m, b[i]); return m; };
      const st = document.body.style;
      st.setProperty("--rd-l1", (0.15 + 0.85 * g(0, 3)).toFixed(2));
      st.setProperty("--rd-l2", (0.15 + 0.85 * g(3, 7)).toFixed(2));
      st.setProperty("--rd-l3", (0.15 + 0.85 * g(7, 11)).toFixed(2));
      st.setProperty("--rd-l4", (0.15 + 0.85 * g(11, 16)).toFixed(2));
      document.body.classList.add("rd-live-eq");
    };
    VZ.raf = requestAnimationFrame(tick);
  }

  function teardown() {
    R._tearAt = Date.now();
    if (R.hls) { try { R.hls.destroy(); } catch (_) {} R.hls = null; }
    const a = R.audio;
    if (a) { try { a.pause(); } catch (_) {} a.removeAttribute("src"); try { a.load(); } catch (_) {} }
  }
  function attach(s, viaRelay) {
    const a = ensureAudio();
    if (R.hls) { try { R.hls.destroy(); } catch (_) {} R.hls = null; }
    R._hlsRetry = false;
    if (s.hls) {
      if (window.Hls && Hls.isSupported()) {
        const h = new Hls({ enableWorker: true, lowLatencyMode: false, backBufferLength: 30, maxBufferLength: 30 });
        R.hls = h;
        h.on(Hls.Events.ERROR, (_e, data) => {
          if (!data || !data.fatal) return;
          if (data.type === Hls.ErrorTypes.NETWORK_ERROR && !R._hlsRetry) { R._hlsRetry = true; try { h.startLoad(); } catch (_) {} return; }
          if (data.type === Hls.ErrorTypes.MEDIA_ERROR && !R._hlsMedia) { R._hlsMedia = true; try { h.recoverMediaError(); } catch (_) {} return; }
          fail();
        });
        h.loadSource(s.stream);
        h.attachMedia(a);
      } else if (a.canPlayType("application/vnd.apple.mpegurl")) {
        a.src = s.stream;
      } else { fail(); return; }
    } else {
      let url = s.stream;
      if (viaRelay || (location.protocol === "https:" && /^http:/i.test(url))) { url = s.relay; R.triedRelay = true; }
      a.src = url;
    }
    const p = a.play();
    if (p && p.catch) p.catch(err => {
      if (err && err.name === "NotAllowedError") { R.state = "paused"; paintState(); }
    });
  }
  function fail() {
    const s = R.cur; if (!s) return;
    R.state = "error";
    teardown();
    paintState();
    _toast(tr("{name} ne répond pas pour le moment. Essaie une autre radio.", { name: s.name }), "error");
  }
  function pauseOthers() {
    const ma = $("music-audio");
    if (ma && !ma.paused) { try { ma.pause(); } catch (_) {} }
    document.querySelectorAll("video").forEach(v => { if (!v.paused && !v.muted) { try { v.pause(); } catch (_) {} } });
  }

  function play(id) {
    const s = st(id); if (!s) return;
    if (isCur(id) && R.state !== "error" && R.state !== "idle") { resume(); return; }
    teardown();
    R.cur = s; R.triedRelay = false; R._hlsMedia = false; R.state = "loading";
    _ls.set("cv_radio_last", id);
    pauseOthers();
    attach(s, false);
    vzResume();
    showBar();
    paintState();
    renderHome();
    if (R.view === "radio") renderPinsSection();
    mediaMeta(); mediaHandlers();
    fetchNow(id, true);
    clearInterval(R.nowTimer);
    R.nowTimer = setInterval(() => { if (R.cur && !document.hidden) fetchNow(R.cur.id); }, 20000);
  }
  function resume() {
    if (!R.cur) return;
    pauseOthers();
    vzResume();
    // Direct : après une pause, on repart du DIRECT (pas d'un tampon vieux de 10 min).
    if (R.state === "error" || R.state === "idle" || Date.now() - R.pausedAt > 8000 || !R.audio || !R.audio.getAttribute("src") && !R.hls) {
      teardown(); R.state = "loading"; R.triedRelay = false; attach(R.cur, false);
    } else {
      R.state = "loading";
      if (R.hls) { try { R.hls.startLoad(); } catch (_) {} }   // pause() avait coupé le chargement HLS
      const p = R.audio.play(); if (p && p.catch) p.catch(() => {});
    }
    paintState();
  }
  function pause() { if (R.audio && R.cur) { try { R.audio.pause(); } catch (_) {} if (R.hls) { try { R.hls.stopLoad(); } catch (_) {} } } }
  function toggle() {
    if (!R.cur) return;
    if (R.state === "playing" || R.state === "loading") pause(); else resume();
  }
  function stop() {
    if (FS.open) closeFs();
    teardown();
    R.cur = null; R.state = "idle";
    clearInterval(R.nowTimer); R.nowTimer = null;
    hideBar();
    paintState();
    renderHome();
    if (R.view === "radio") renderPage();
    try { if ("mediaSession" in navigator) navigator.mediaSession.playbackState = "none"; } catch (_) {}
  }
  function shuffle() {
    const pool = filtered().filter(s => s.featured).concat(filtered());
    const cands = pool.filter(s => !isCur(s.id));
    if (!cands.length) return;
    play(cands[Math.floor(Math.random() * Math.min(cands.length, 40))].id);
  }

  /* ── ce qui joue ─────────────────────────────────────────────────────────── */
  function fetchNow(id, force) {
    const s = st(id); if (!s || !s.has_now) return Promise.resolve(null);
    const old = R.now[id];
    if (!force && old && Date.now() - (old._t || 0) < 12000) return Promise.resolve(old);
    return API.get("/api/radio/now/" + encodeURIComponent(id)).then(n => {
      if (!n) return null;
      n._t = Date.now();
      const changed = nowText(old) !== nowText(n) || (old || {}).artwork !== n.artwork;
      R.now[id] = n;
      if (changed) paintNow(id);
      return n;
    }).catch(() => null);
  }
  function fetchBatch(ids) {
    ids = ids.filter(id => { const s = st(id); return s && s.has_now; });
    const chunks = [];
    for (let i = 0; i < ids.length; i += 12) chunks.push(ids.slice(i, i + 12));
    return Promise.all(chunks.map(c => API.get("/api/radio/now?ids=" + c.map(encodeURIComponent).join(",")).then(d => {
      const items = (d && d.items) || {};
      Object.keys(items).forEach(id => {
        const n = items[id]; n._t = Date.now();
        const changed = nowText(R.now[id]) !== nowText(n);
        R.now[id] = n;
        if (changed) paintNow(id);
      });
    }).catch(() => {})));
  }
  function pollGrid() {
    if (R.view !== "radio" || document.hidden || !R.data) return;
    const ids = [];
    document.querySelectorAll("#view-radio .rd-card[data-rid]").forEach(el => { if (ids.length < 24) ids.push(el.dataset.rid); });
    R.pins.forEach(id => { if (ids.indexOf(id) < 0) ids.push(id); });
    fetchBatch(ids);
  }
  function pollHome() {
    if (R.view !== "home" || document.hidden || !R.pins.length) return;
    fetchBatch(R.pins.slice());
  }

  /* ── barre du bas ────────────────────────────────────────────────────────── */
  function ensureBar() {
    let bar = $("radio-bar");
    if (bar) return bar;
    bar = document.createElement("div");
    bar.id = "radio-bar"; bar.className = "rd-bar"; bar.hidden = true;
    bar.setAttribute("role", "region"); bar.setAttribute("aria-label", "Radio en cours");
    document.body.appendChild(bar);
    bar.addEventListener("click", onClick);
    bar.addEventListener("input", e => {
      if (e.target && e.target.classList.contains("rd-bar__vol")) {
        const v = Math.min(1, Math.max(0, parseFloat(e.target.value) || 0));
        ensureAudio().volume = v; _ls.set("cv_radio_vol", String(v));
        e.target.style.setProperty("--p", Math.round(v * 100) + "%");
      }
    });
    return bar;
  }
  function renderBar() {
    const bar = $("radio-bar"); if (!bar) return;
    const s = R.cur;
    if (!s) { bar.hidden = true; return; }
    const n = R.now[s.id] || {};
    const txt = nowText(n);
    const playing = R.state === "playing" || R.state === "loading";
    const pinned = isPinned(s.id);
    // Construite UNE fois par radio : les mises à jour ne touchent que les morceaux qui
    // changent (sinon le curseur de volume sauterait sous le doigt à chaque « ce qui joue »).
    if (bar.dataset.rid !== s.id) {
      const vol = R.audio ? R.audio.volume : 1;
      bar.dataset.rid = s.id;
      bar.innerHTML =
        `<button type="button" class="rd-bar__open" data-act="open-fs" aria-label="Ouvrir la radio en plein écran">` +
          `<span class="rd-bar__art"></span>` +
          `<span class="rd-bar__meta"><span class="rd-bar__name"><span class="rd-bar__ind"></span><span data-no-tr>${_esc(s.name)}</span></span>` +
          `<span class="rd-bar__now" aria-live="polite" data-no-tr></span></span>` +
        `</button>` +
        `<div class="rd-bar__ctrls">` +
          `<button type="button" class="rd-bar__btn rd-bar__pin" data-act="pin" data-rid="${_esc(s.id)}"></button>` +
          `<button type="button" class="rd-bar__btn rd-bar__play" data-act="toggle"></button>` +
          `<label class="rd-bar__volwrap" title="Volume">${IC.vol}<input class="rd-bar__vol" type="range" min="0" max="1" step="0.05" value="${vol}" style="--p:${Math.round(vol * 100)}%" aria-label="Volume de la radio"></label>` +
          `<button type="button" class="rd-bar__btn rd-bar__full" data-act="open-fs" aria-label="Plein écran" title="Plein écran">${TICON.expand}</button>` +
          `<button type="button" class="rd-bar__btn" data-act="stop" aria-label="Arrêter la radio" title="Arrêter">${IC.close}</button>` +
        `</div>`;
    }
    const art = bar.querySelector(".rd-bar__art");
    const artKey = n.artwork || "logo";
    if (art && art.dataset.k !== artKey) {
      art.dataset.k = artKey;
      art.innerHTML = n.artwork ? `<img class="rd-bar__cover" src="${_esc(n.artwork)}" alt="" decoding="async">` : logoHtml(s, "rd-logo--bar");
    }
    const ind = bar.querySelector(".rd-bar__ind");
    if (ind) ind.innerHTML = R.state === "playing" ? EQ : '<span class="cvs-live-dot"></span>';
    const now = bar.querySelector(".rd-bar__now");
    if (now) now.textContent = R.state === "loading" ? byLang("Connexion…", "Connecting…") : (R.state === "error" ? tr("Hors d'atteinte — réessaie") : (txt || tr("En direct")));
    const pb = bar.querySelector(".rd-bar__pin");
    if (pb) {
      const lab = pinned ? "Retirer de l'accueil" : "Épingler à l'accueil";
      pb.classList.toggle("is-on", pinned); pb.setAttribute("aria-pressed", pinned ? "true" : "false");
      pb.title = lab; pb.setAttribute("aria-label", lab); pb.innerHTML = pinned ? IC.pinOn : IC.pin;
    }
    const pl = bar.querySelector(".rd-bar__play");
    if (pl) { pl.innerHTML = playing ? IC.pause : IC.play; pl.setAttribute("aria-label", playing ? "Pause" : "Écouter"); }
    bar.classList.toggle("is-playing", playing);
    bar.hidden = false;
    window.CvTrackPresentation?.render(document, "radioBar", txt ? s.id + "|" + txt : null);
  }
  function showBar() { ensureBar(); document.body.classList.add("has-radio-bar"); renderBar(); }
  function hideBar() { const b = $("radio-bar"); if (b) { b.hidden = true; b.dataset.rid = ""; } document.body.classList.remove("has-radio-bar"); }

  /* ── contrôles système (clavier multimédia, écran verrouillé) ────────────── */
  function mediaMeta() {
    if (!("mediaSession" in navigator) || !R.cur || typeof MediaMetadata === "undefined") return;
    const s = R.cur, n = R.now[s.id] || {};
    const art = n.artwork || (location.origin + s.logo);
    try {
      navigator.mediaSession.metadata = new MediaMetadata({
        title: n.title || s.name,
        artist: n.title ? (n.artist || s.name) : (n.program || tr("En direct")),
        album: tr("{name} · En direct", { name: s.name }),
        artwork: [{ src: art, sizes: "256x256", type: n.artwork ? "image/jpeg" : "image/png" }],
      });
    } catch (_) {}
  }
  function mediaHandlers() {
    if (!("mediaSession" in navigator)) return;
    const ms = navigator.mediaSession;
    const set = (a, f) => { try { ms.setActionHandler(a, f); } catch (_) {} };
    set("play", () => resume());
    set("pause", () => pause());
    set("stop", () => stop());
    set("previoustrack", () => zap(-1)); set("nexttrack", () => zap(1)); set("seekto", null);
    set("seekbackward", null); set("seekforward", null);
  }
  function msState(s) { try { if ("mediaSession" in navigator && R.cur) navigator.mediaSession.playbackState = s; } catch (_) {} }

  /* ── épingles ────────────────────────────────────────────────────────────── */
  function togglePin(id) {
    const s = st(id); if (!s) return;
    let next = R.pins.slice();
    const on = next.indexOf(id) >= 0;
    if (on) next = next.filter(x => x !== id);
    else {
      if (next.length >= MAX_PINS) {
        _toast(tr("Tu as déjà {n} radios sur l'accueil : retires-en une d'abord.", { n: MAX_PINS }), "");
        const box = $("radio-pins"); if (box && R.view === "radio") { box.scrollIntoView({ behavior: "smooth", block: "center" }); box.classList.add("is-flash"); setTimeout(() => box.classList.remove("is-flash"), 1200); }
        return;
      }
      next.push(id);
    }
    const prev = R.pins;
    R.pins = next; afterPins();
    API.post("/api/radio/pins", { pins: next }).then(d => {
      if (d && d.ok) { R.pins = d.pins || next; afterPins(); _toast(tr(on ? "{name} retirée de l'accueil" : "{name} épinglée sur l'accueil", { name: s.name }), "success"); }
      else throw new Error((d && d.error) || "refus");
    }).catch(() => { R.pins = prev; afterPins(); _toast("Impossible d'enregistrer les radios de l'accueil.", "error"); });
  }
  function afterPins() {
    if (R.view === "radio") { renderPinsSection(); renderHero();
      document.querySelectorAll("#view-radio .rd-card[data-rid]").forEach(el => {
        const b = el.querySelector(".rd-card__pin"); if (!b) return;
        const on = isPinned(el.dataset.rid), nm = (st(el.dataset.rid) || {}).name || "";
        b.classList.toggle("is-on", on); b.setAttribute("aria-pressed", on ? "true" : "false"); b.innerHTML = on ? IC.pinOn : IC.pin;
        b.title = tr(on ? "Retirer de l'accueil" : "Épingler à l'accueil"); b.setAttribute("aria-label", tr(on ? "Retirer de l'accueil : {name}" : "Épingler à l'accueil : {name}", { name: nm }));
      });
    }
    renderHome(); renderBar();
    if (FS.open) { fsPaint(); fsStations(); }
  }

  /* ── événements ──────────────────────────────────────────────────────────── */
  function onClick(e) {
    const btn = e.target.closest("[data-act]"); if (!btn) return;
    const act = btn.dataset.act;
    const holder = btn.closest("[data-rid]");
    const id = btn.dataset.rid || (holder && holder.dataset.rid);
    if (act === "play" && id) { e.preventDefault(); if (isCur(id) && R.state !== "error" && R.state !== "idle") toggle(); else play(id); }
    else if (act === "toggle-id" && id) { e.preventDefault(); if (isCur(id)) toggle(); else play(id); }
    else if (act === "toggle") { e.preventDefault(); toggle(); }
    else if (act === "pin" && id) { e.preventDefault(); e.stopPropagation(); togglePin(id); }
    else if (act === "stop") { e.preventDefault(); stop(); }
    else if (act === "open-fs") { e.preventDefault(); openFs(); }
    else if (act === "shuffle") { e.preventDefault(); shuffle(); }
    else if (act === "open-radio") {
      e.preventDefault();
      if (typeof setView === "function") setView("radio"); else location.hash = "#/radio";
    }
  }

  let _bound = false;
  function bindPage() {
    if (_bound) return; _bound = true;
    const view = $("view-radio");
    if (view) view.addEventListener("click", onClick);
    const home = $("home-radios");
    if (home) home.addEventListener("click", onClick);
    const regs = $("radio-regions");
    if (regs) regs.addEventListener("click", e => {
      const b = e.target.closest("[data-region]"); if (!b) return;
      const hadQ = !!R.q;
      R.region = b.dataset.region; R.genre = ""; R.lang = ""; R.q = "";
      // Le champ du haut suit : une région choisie remplace la recherche (contrat CS1)
      if (hadQ && typeof window.cvSearchSync === "function") window.cvSearchSync("radio", "");
      _ls.set("cv_radio_region", R.region);
      renderRegions(); renderFilters(); renderBody(); pollGrid();
    });
    const fil = $("radio-filters");
    if (fil) fil.addEventListener("click", e => {
      const g = e.target.closest("[data-genre]"), l = e.target.closest("[data-lang]");
      if (g) R.genre = g.dataset.genre === "*" ? "" : g.dataset.genre;
      else if (l) R.lang = l.dataset.lang === "*" ? "" : l.dataset.lang;
      else return;
      renderFilters(); renderBody(); pollGrid();
    });
    // La musique (ou une vidéo avec le son) démarre → la radio se tait.
    const ma = $("music-audio");
    if (ma) ma.addEventListener("play", () => { if (R.cur) stop(); });
    document.addEventListener("play", e => {
      const t2 = e.target;
      if (!R.cur || t2 === R.audio || !t2 || t2.muted || t2.id === "music-audio") return;
      if (t2.tagName === "VIDEO" && (R.state === "playing" || R.state === "loading")) pause();
    }, true);
    document.addEventListener("visibilitychange", () => { if (!document.hidden) { if (R.view === "radio") pollGrid(); if (R.view === "home") pollHome(); } });
  }

  /* Appelé par setView (app.js) à chaque changement de section. */
  function onView(key) {
    R.view = key;
    bindPage();
    clearInterval(R.gridTimer); R.gridTimer = null;
    clearInterval(R.homeTimer); R.homeTimer = null;
    if (key === "radio") {
      renderPage();
      Promise.all([ensureData(), R.pinsLoaded ? R.pins : loadPins()]).then(() => {
        if (R.view !== "radio") return;
        renderPage(); pollGrid();
      }).catch(() => {
        const body = $("radio-body");
        if (body) body.innerHTML = `<div class="cv-empty rd-empty"><div class="cv-empty__icon">${IC.radio}</div><h3 class="cv-empty__title">Radios indisponibles</h3><p class="cv-empty__body">Le serveur ne répond pas. Réessaie dans un instant.</p></div>`;
      });
      R.gridTimer = setInterval(pollGrid, 40000);
    } else if (key === "home") {
      const go = () => { renderHome(); pollHome(); };
      if (R.pinsLoaded && (R.data || !R.pins.length)) go();
      else loadPins().then(p => (p && p.length ? ensureData() : null)).then(go).catch(() => {});
      R.homeTimer = setInterval(pollHome, 30000);
    }
  }

  /* ── PLEIN ÉCRAN « En écoute » (contrat R3) ──────────────────────────────────
     Ouvert depuis le mini-lecteur, la carte « En écoute » de la page Radio ou l'accueil.
     Fond = pochette floutée + couleur d'ambiance (accent calculé par le serveur),
     grande pochette, émission, titre, progression du morceau (quand la radio la donne),
     visualiseur SIMULÉ (aucune analyse du flux : les flux d'autres sites ne le permettent
     pas), ◀ ▶ = radio précédente / suivante, minuterie de sommeil, « Déjà joué »,
     « Ajouter à ma musique », horloge, mode ambiance (commandes masquées après 6 s). */
  const FS = {
    open: false, el: null, builtFor: "", tab: "history", hist: null, histFor: "", histAt: 0,
    histExpanded: "",
    histTimer: 0, tick: 0, idle: 0, sleepAt: 0, sleepTimer: 0, fadeTimer: 0, requested: new Set(),
    raf: 0, lastKey: "", wake: null, wakeReq: false, prevFocus: null, vizCol: "", bound: false, mutedVol: 0,
  };
  const TICON = {
    chevDown: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9l6 6 6-6"/></svg>',
    expand: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/></svg>',
    compress: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 4v5H4M15 4v5h5M9 20v-5H4M15 20v-5h5"/></svg>',
    prev: '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M6 5.5h2v13H6zM20 6.2v11.6a.8.8 0 0 1-1.2.7L9.5 12.7a.8.8 0 0 1 0-1.4l9.3-5.8a.8.8 0 0 1 1.2.7z"/></svg>',
    next: '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M16 5.5h2v13h-2zM4 6.2v11.6a.8.8 0 0 0 1.2.7l9.3-5.8a.8.8 0 0 0 0-1.4L5.2 5.5A.8.8 0 0 0 4 6.2z"/></svg>',
    copy: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15V6a2 2 0 0 1 2-2h8"/></svg>',
    heart: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 20s-7-4.4-7-10a4 4 0 0 1 7-2.6A4 4 0 0 1 19 10c0 5.6-7 10-7 10z"/></svg>',
    check: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7"/></svg>',
    moon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 14.5A8 8 0 1 1 9.5 4a6.5 6.5 0 0 0 10.5 10.5z"/></svg>',
    lib: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/></svg>',
    plus: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>',
  };
  const trackKey = (a, t) => String(a || "").toLowerCase().trim() + "|" + String(t || "").toLowerCase().trim();
  function fmtTime(sec) {
    sec = Math.max(0, Math.floor(sec || 0));
    return Math.floor(sec / 60) + ":" + String(sec % 60).padStart(2, "0");
  }
  function agoText(at) {
    if (!at) return "";
    const d = Math.max(0, Date.now() / 1000 - at);
    if (d < 90) return tr("à l'instant");
    if (d < 3600) return tr("il y a {n} min", { n: Math.round(d / 60) });
    try { return tr("à {time}", { time: new Date(at * 1000).toLocaleTimeString(cvI18n.loc("fr-CA"), { hour: "2-digit", minute: "2-digit" }) }); }
    catch (_) { return ""; }
  }

  /* Liste de zapping : les radios de la RÉGION de la radio en cours, dans l'ordre du
     serveur (incontournables d'abord). */
  function zapList() {
    const s = R.cur; if (!s || !R.data) return [];
    return (R.data.stations || []).filter(x => x.region === s.region);
  }
  function zap(step) {
    const list = zapList(); if (!R.cur || list.length < 2) return;
    const i = list.findIndex(x => x.id === R.cur.id);
    const next = list[((i < 0 ? 0 : i) + step + list.length) % list.length];
    if (next) play(next.id);
  }

  function ensureFs() {
    let el = $("radio-fs");
    if (el) return el;
    el = document.createElement("div");
    el.id = "radio-fs"; el.className = "rfs"; el.hidden = true; el.tabIndex = -1;
    el.setAttribute("role", "dialog"); el.setAttribute("aria-modal", "true");
    document.body.appendChild(el);
    el.addEventListener("click", fsClick);
    el.addEventListener("input", e => {
      const v = e.target && e.target.closest(".rfs__vol input"); if (!v) return;
      const x = Math.min(1, Math.max(0, parseFloat(v.value) || 0));
      ensureAudio().volume = x; _ls.set("cv_radio_vol", String(x));
      v.style.setProperty("--p", Math.round(x * 100) + "%");
      const bv = document.querySelector(".rd-bar__vol");
      if (bv) { bv.value = x; bv.style.setProperty("--p", Math.round(x * 100) + "%"); }
    });
    ["pointermove", "pointerdown", "wheel", "touchstart", "keydown"].forEach(t =>
      el.addEventListener(t, fsIdleReset, { passive: true }));
    if (!FS.bound) {
      FS.bound = true;
      document.addEventListener("keydown", fsKey, true);
      document.addEventListener("focusin", e => {
        if (FS.open && FS.el && !FS.el.contains(e.target)) {
          const b = FS.el.querySelector(".rfs__play"); if (b) b.focus({ preventScroll: true });
        }
      });
      document.addEventListener("fullscreenchange", () => {
        const b = FS.el && FS.el.querySelector('[data-fs="full"]');
        if (b) {
          const on = !!document.fullscreenElement;
          b.innerHTML = on ? TICON.compress : TICON.expand;
          b.setAttribute("aria-label", on ? "Quitter le plein écran" : "Plein écran");
        }
      });
    }
    return el;
  }

  function openFs() {
    if (!R.cur) return;
    ensureData().catch(() => {});
    const el = ensureFs();
    FS.el = el; FS.prevFocus = document.activeElement;
    if (!FS.open) {
      FS.open = true;
      fsBuild();
      el.hidden = false;
      void el.offsetWidth;
      el.classList.add("is-open");
      document.body.classList.add("rfs-open");
      fsLoadHistory(true);
      clearInterval(FS.histTimer); FS.histTimer = setInterval(() => fsLoadHistory(false), 45000);
      clearInterval(FS.tick); FS.tick = setInterval(fsTick, 1000);
      fsTick(); fsIdleReset();
      fetchNow(R.cur.id, true);
    }
    setTimeout(() => { const b = el.querySelector(".rfs__play"); if (b) b.focus({ preventScroll: true }); }, 80);
  }
  function closeFs() {
    const el = FS.el; if (!el || !FS.open) return;
    FS.open = false;
    el.classList.remove("is-open", "is-idle");
    document.body.classList.remove("rfs-open");
    clearInterval(FS.histTimer); clearInterval(FS.tick); clearTimeout(FS.idle);
    fsVizStop(); fsWake(false);
    if (document.fullscreenElement) { try { document.exitFullscreen(); } catch (_) {} }
    setTimeout(() => { if (!FS.open) el.hidden = true; }, 280);
    try { if (FS.prevFocus && document.contains(FS.prevFocus)) FS.prevFocus.focus({ preventScroll: true }); } catch (_) {}
  }

  function fsBuild() {
    const s = R.cur, el = FS.el; if (!s || !el) return;
    fsVizStop();                                  // l'ancien canevas disparaît avec le DOM
    FS.builtFor = s.id; FS.lastKey = ""; FS.hist = null; FS.histFor = ""; FS.histExpanded = "";
    el.setAttribute("aria-label", tr("Radio en plein écran : {name}", { name: s.name }));
    el.style.setProperty("--acc", s.accent || "");
    el.innerHTML =
      `<div class="rfs__bg" aria-hidden="true"><div class="rfs__bgimg"></div><div class="rfs__bgimg"></div><div class="rfs__glow"></div><div class="rfs__grain"></div></div>` +
      `<header class="rfs__top">` +
        `<button type="button" class="rfs__ibtn" data-fs="close" aria-label="${byLang("Réduire", "Minimize")}" title="Réduire (Échap)">${TICON.chevDown}</button>` +
        `<div class="rfs__src">${logoHtml(s, "rfs__srclogo")}<span class="rfs__srctxt"><b data-no-tr>${_esc(s.name)}</b><span>${_esc(subLine(s) || tr("En direct"))}</span></span></div>` +
        `<div class="rfs__topr"><span class="rfs__clock" aria-hidden="true"></span>` +
          `<button type="button" class="rfs__ibtn rfs__ibtn--txt" data-fs="page" title="Toutes les radios">${IC.radio}<span>Toutes les radios</span></button>` +
          `<button type="button" class="rfs__ibtn" data-fs="full" aria-label="Plein écran" title="Plein écran (F)">${document.fullscreenElement ? TICON.compress : TICON.expand}</button></div>` +
      `</header>` +
      `<div class="rfs__body">` +
        `<section class="rfs__stage" aria-label="En écoute">` +
          `<div class="rfs__art" data-fs="art" title="Lecture / pause">` +
            `<img class="rfs__cover" alt="" decoding="async"><img class="rfs__cover" alt="" decoding="async">` +
            `<span class="rfs__badge">${logoHtml(s, "rfs__badgelogo")}</span></div>` +
          `<div class="rfs__meta" aria-live="polite">` +
            `<div class="rfs__live"></div>` +
            `<h2 class="rfs__title" data-no-tr></h2>` +
            `<p class="rfs__artist" data-no-tr></p>` +
            `<div class="rfs__progress" hidden><div class="rfs__track"><i></i></div><span class="rfs__t rfs__t1">0:00</span><span class="rfs__t rfs__t2">0:00</span></div>` +
          `</div>` +
          `<canvas class="rfs__viz" aria-hidden="true"></canvas>` +
          `<div class="rfs__controls">` +
            `<button type="button" class="rfs__cbtn" data-fs="prev" aria-label="Radio précédente" title="Radio précédente">${TICON.prev}</button>` +
            `<button type="button" class="rfs__play" data-fs="toggle" aria-label="Pause"></button>` +
            `<button type="button" class="rfs__cbtn" data-fs="next" aria-label="Radio suivante" title="Radio suivante">${TICON.next}</button>` +
          `</div>` +
          `<div class="rfs__actions">` +
            `<button type="button" class="rfs__chip rfs__lib" data-fs="lib" hidden></button>` +
            `<button type="button" class="rfs__chip" data-fs="copy" hidden>${TICON.copy}<span>Copier</span></button>` +
            `<button type="button" class="rfs__chip rfs__pin" data-fs="pin"></button>` +
            `<span class="rfs__sleepwrap"><button type="button" class="rfs__chip rfs__sleep" data-fs="sleep" aria-haspopup="menu" aria-expanded="false"></button>` +
              `<span class="rfs__menu" role="menu" aria-label="Minuterie de sommeil" hidden>` +
                [15, 30, 45, 60, 90].map(m => `<button type="button" role="menuitem" data-sleep="${m}">${m} min</button>`).join("") +
                `<button type="button" role="menuitem" data-sleep="0" class="rfs__menuoff">Désactiver</button></span></span>` +
            `<label class="rfs__vol" title="Volume">${IC.vol}<input type="range" min="0" max="1" step="0.05" aria-label="Volume de la radio"></label>` +
          `</div>` +
        `</section>` +
        `<aside class="rfs__side">` +
          `<div class="rfs__tabs" role="tablist" aria-label="Autour de la radio">` +
            `<button type="button" role="tab" data-fstab="history">Déjà joué</button>` +
            `<button type="button" role="tab" data-fstab="stations">Autres radios</button>` +
          `</div>` +
          `<div class="rfs__panel" role="tabpanel" data-panel="history"></div>` +
          `<div class="rfs__panel" role="tabpanel" data-panel="stations" hidden></div>` +
        `</aside>` +
      `</div>`;
    const vol = el.querySelector(".rfs__vol input");
    if (vol) { const v = R.audio ? R.audio.volume : 1; vol.value = v; vol.style.setProperty("--p", Math.round(v * 100) + "%"); }
    fsTabs(); fsStations(); fsRenderHistory();
    fsPaintNow(true);
  }

  function fsSwap(url) {
    const el = FS.el; if (!el) return;
    const pairs = [el.querySelectorAll(".rfs__cover"), el.querySelectorAll(".rfs__bgimg")];
    const im = new Image();
    im.decoding = "async";
    im.onload = () => {
      if (!FS.open || el.dataset.art !== url) return;
      pairs.forEach(([a, b]) => {
        if (!a || !b) return;
        const on = a.classList.contains("is-on") ? a : (b.classList.contains("is-on") ? b : null);
        const off = on === a ? b : a;
        if (off.tagName === "IMG") off.src = url; else off.style.backgroundImage = `url("${url}")`;
        off.classList.add("is-on");
        if (on) on.classList.remove("is-on");
      });
    };
    im.onerror = () => {
      const s = R.cur;
      if (s && url !== s.logo) { el.dataset.art = s.logo; fsSwap(s.logo); }
    };
    im.src = url;
  }

  function fsPaint() {
    const el = FS.el; if (!FS.open || !el || !R.cur) return;
    if (FS.builtFor !== R.cur.id) { fsBuild(); fsLoadHistory(true); return; }
    const playing = R.state === "playing" || R.state === "loading";
    const n = R.now[R.cur.id] || {};
    el.classList.toggle("is-playing", R.state === "playing");
    el.classList.toggle("is-loading", R.state === "loading");
    const b = el.querySelector(".rfs__play");
    if (b) { b.innerHTML = playing ? IC.pause : IC.play; b.setAttribute("aria-label", playing ? "Pause" : "Écouter"); }
    const live = el.querySelector(".rfs__live");
    if (live) {
      const lab = R.state === "loading" ? byLang("Connexion…", "Connecting…") : R.state === "error" ? "Hors d'atteinte" : R.state === "paused" ? "En pause" : "En direct";
      live.innerHTML = (R.state === "playing" ? EQ : '<span class="cvs-live-dot"></span>') + `<span>${lab}</span>` +
        (n.program && n.title ? `<span class="rfs__prog" data-no-tr>${_esc(n.program)}</span>` : "");
    }
    const pin = el.querySelector(".rfs__pin");
    if (pin) {
      const on = isPinned(R.cur.id);
      pin.classList.toggle("is-on", on);
      pin.setAttribute("aria-pressed", on ? "true" : "false");
      pin.innerHTML = (on ? IC.pinOn : IC.pin) + `<span>${on ? "Sur l'accueil" : "Épingler"}</span>`;
    }
    fsSleepLabel();
    if (playing) fsVizStart(); else fsVizStop();
    fsWake(playing);
    el.querySelectorAll(".rfs__st").forEach(x => x.classList.toggle("is-cur", x.dataset.fsplay === R.cur.id));
  }

  function fsPaintNow(force) {
    const el = FS.el; if (!FS.open || !el || !R.cur) return;
    const s = R.cur, n = R.now[s.id] || {};
    const acc = n.accent || s.accent || "";
    el.style.setProperty("--acc", acc);
    FS.vizCol = acc;
    const art = n.artwork || s.logo;
    if (force || el.dataset.art !== art) { el.dataset.art = art; fsSwap(art); }
    el.classList.toggle("has-cover", !!n.artwork);
    const t = el.querySelector(".rfs__title"), a = el.querySelector(".rfs__artist");
    if (t) t.textContent = n.title || n.program || s.name;
    if (a) a.textContent = n.title ? (n.artist || "") : (n.program ? s.name : (s.has_now ? tr("À l'antenne en ce moment") : tr("Écoute en direct")));
    const lib = el.querySelector(".rfs__lib");
    if (lib) {
      const g = grabState(n.artist, n.title);
      const libTrack = n.library || (g && g.status === "done" ? g.track : null);
      lib.classList.toggle("is-busy", !!(g && (g.status === "queued" || g.status === "running")));
      lib.style.setProperty("--grab", ((g && g.pct) || 0) + "%");
      if (!n.title || !n.artist) { lib.hidden = true; }
      else if (libTrack) { lib.hidden = false; lib.disabled = false; lib.dataset.mode = "play"; lib.innerHTML = TICON.lib + "<span>Écouter dans ma musique</span>"; }
      else if (g && g.status !== "error") { lib.hidden = false; lib.disabled = true; lib.dataset.mode = "busy"; lib.innerHTML = TICON.heart + `<span>${_esc(grabLabel(g))}</span>`; }
      else { lib.hidden = false; lib.disabled = false; lib.dataset.mode = "add"; lib.innerHTML = TICON.heart + `<span>${g ? "Réessayer" : "Ajouter à ma musique"}</span>`; }
    }
    const cp = el.querySelector('[data-fs="copy"]'); if (cp) cp.hidden = !n.title;
    const key = trackKey(n.artist, n.title) + "|" + (n.program || "");
    if (key !== FS.lastKey) {
      const changed = FS.lastKey !== "";
      FS.lastKey = key;
      if (changed) {
        if (!window.CvTrackPresentation) { el.classList.remove("is-new"); void el.offsetWidth; el.classList.add("is-new"); }
        setTimeout(() => fsLoadHistory(true), 2500);
      }
    }
    window.CvTrackPresentation?.render(document, "radioFull", s.id + "|" + key);
    fsTick();
    fsPaint();
  }

  function fsTick() {
    const el = FS.el; if (!FS.open || !el) return;
    const c = el.querySelector(".rfs__clock");
    if (c) { try { c.textContent = new Date().toLocaleTimeString(cvI18n.loc("fr-CA"), { hour: "2-digit", minute: "2-digit" }); } catch (_) {} }
    const n = (R.cur && R.now[R.cur.id]) || {};
    const pr = el.querySelector(".rfs__progress");
    if (pr) {
      const ok = !!(n.title && n.started_at > 0 && n.duration > 0);
      pr.hidden = !ok;
      if (ok) {
        const now = Date.now() / 1000;
        const pos = Math.min(n.duration, Math.max(0, now - n.started_at));
        pr.querySelector("i").style.width = (pos / n.duration * 100).toFixed(2) + "%";
        pr.querySelector(".rfs__t1").textContent = fmtTime(pos);
        pr.querySelector(".rfs__t2").textContent = fmtTime(n.duration);
        // Morceau fini : on redemande tout de suite ce qui joue (sans attendre les 20 s)
        if (now > n.started_at + n.duration + 4 && Date.now() - (n._t || 0) > 10000) fetchNow(R.cur.id, true);
      }
    }
    fsSleepLabel();
  }

  function fsTabs() {
    const el = FS.el; if (!el) return;
    el.querySelectorAll("[data-fstab]").forEach(b => b.setAttribute("aria-selected", b.dataset.fstab === FS.tab ? "true" : "false"));
    el.querySelectorAll("[data-panel]").forEach(p => { p.hidden = p.dataset.panel !== FS.tab; });
  }
  function fsStations() {
    const p = FS.el && FS.el.querySelector('[data-panel="stations"]'); if (!p || !R.cur) return;
    const list = [], seen = new Set();
    R.pins.map(st).filter(Boolean).forEach(s => { list.push(s); seen.add(s.id); });
    zapList().forEach(s => { if (!seen.has(s.id)) { list.push(s); seen.add(s.id); } });
    p.innerHTML = `<div class="rfs__sgrid">` + list.slice(0, 72).map(s =>
      `<button type="button" class="rfs__st${isCur(s.id) ? " is-cur" : ""}" data-fsplay="${_esc(s.id)}" aria-label="${tr("Écouter {name}", { name: _esc(s.name) })}">` +
        `<span class="rfs__stlogo">${logoHtml(s)}${isPinned(s.id) ? `<i class="rfs__stpin">${IC.pinOn}</i>` : ""}</span>` +
        `<span class="rfs__stname" data-no-tr>${_esc(s.name)}</span></button>`).join("") + `</div>`;
  }
  function fsLoadHistory(force) {
    if (!FS.open || !R.cur) return;
    const id = R.cur.id, s = st(id);
    if (!force && FS.histFor === id && Date.now() - FS.histAt < 40000) return;
    if (!s || !s.has_now) { FS.hist = []; FS.histFor = id; fsRenderHistory(); return; }
    API.get("/api/radio/history/" + encodeURIComponent(id)).then(d => {
      if (!FS.open || !R.cur || R.cur.id !== id) return;
      FS.hist = (d && d.items) || []; FS.histFor = id; FS.histAt = Date.now();
      fsRenderHistory();
    }).catch(() => { if (FS.histFor !== id) { FS.hist = []; FS.histFor = id; fsRenderHistory(); } });
  }
  function fsRenderHistory() {
    const p = FS.el && FS.el.querySelector('[data-panel="history"]'); if (!p || !R.cur) return;
    const items = FS.hist;
    if (items === null) { p.innerHTML = '<div class="rfs__hskel">' + '<span></span>'.repeat(5) + "</div>"; return; }
    if (!items.length) {
      p.innerHTML = `<div class="rfs__empty">${IC.note}<p>${R.cur.has_now ? "Les prochains titres joués s'afficheront ici." : "Cette radio ne partage pas le nom de ses titres."}</p></div>`;
      return;
    }
    const active = p.contains(document.activeElement) ? document.activeElement.dataset : null;
    const top = p.scrollTop;
    const canMusic = window.CvLibraries?.allowed().has("music") ?? true;
    p.innerHTML = `<ol class="rfs__hist">` + items.map((it, i) => {
      const matchKey = trackKey(it.artist, it.title);
      const g = canMusic ? grabState(it.artist, it.title) : null;
      const editions = canMusic ? historyEditions(it, g) : [];
      const busy = !!(g && (g.status === "queued" || g.status === "running"));
      const expanded = canMusic && matchKey === FS.histExpanded;
      return `<li class="rfs__hrow">` +
        `<span class="rfs__hart">${it.artwork ? `<img src="${_esc(it.artwork)}" alt="" loading="lazy" decoding="async">` : IC.note}</span>` +
        `<span class="rfs__hmeta"><b data-no-tr>${_esc(it.title)}</b><span data-no-tr>${_esc(it.artist)}</span>` +
        (editions.length ? `<span class="rfs__havailable">${editions.length > 1 ? tr("{n} éditions dans ta musique", { n: editions.length }) : tr("Dans ta musique")}</span>` : "") +
        `</span>` +
        `<span class="rfs__hwhen">${_esc(agoText(it.at))}</span>` +
        (canMusic ? `<span class="rfs__hbuttons">` +
          (editions.length
            ? `<button type="button" class="rfs__hbtn is-lib" data-hact="play" data-hi="${i}" title="Écouter dans ma musique" aria-label="${tr("Écouter {title} dans ma musique", { title: _esc(it.title) })}">${IC.play}</button>`
            : busy ? `<span class="rfs__hbtn is-busy" role="status" title="${_esc(grabLabel(g))}" aria-label="${_esc(grabLabel(g))}" style="--grab:${(g.pct || 0)}%"><i></i></span>` : "") +
          `<button type="button" class="rfs__htext" data-hact="expand" data-hi="${i}" aria-expanded="${expanded}" aria-controls="rfs-editions-${i}" aria-label="${tr("Retrouver {title}", { title: _esc(it.title) })}">Retrouver</button></span>` : "") +
        (expanded ? historyEditionActions(it, editions, g, i) : canMusic ? `<div id="rfs-editions-${i}" hidden></div>` : "") +
      `</li>`;
    }).join("") + `</ol>`;
    p.scrollTop = top;
    if (active?.hact) {
      const match = [...p.querySelectorAll("[data-hact]")].find(button =>
        button.dataset.hact === active.hact && button.dataset.hi === active.hi && button.dataset.he === active.he);
      match?.focus({preventScroll: true});
    }
  }

  function historyEditions(item, grab) {
    if (item.library_editions?.length) return item.library_editions;
    const track = item.library || (grab?.status === "done" ? grab.track : null);
    return track ? [track] : [];
  }

  function historyEditionActions(item, editions, grab, index) {
    const block = `<div id="rfs-editions-${index}" class="rfs__heditions">`;
    const button = (action, label, edition = "") =>
      `<button type="button" class="rfs__htext" data-hact="${action}" data-hi="${index}" data-he="${edition}">${label}</button>`;
    if (!editions.length) {
      const busy = grab && ["queued", "running"].includes(grab.status);
      return block + `<div class="rfs__hedition"><p role="status">${_esc(busy ? grabLabel(grab) : tr("Titre introuvable dans ta musique."))}</p>` +
        `<div class="rfs__hedition-actions">${button("search", "Chercher dans ma musique")}` +
        (item.artist && !busy ? button("add", grab?.status === "error" ? "Réessayer la demande" : "Demander l’ajout") : "") +
        `</div></div></div>`;
    }
    return block + editions.map((track, i) => `<div class="rfs__hedition">
      <strong data-no-tr>${_esc(track.album || track.title)}${track.year ? " · " + _esc(track.year) : ""}</strong>
      ${track.title && track.title !== item.title ? `<p data-no-tr>${_esc(track.title)}</p>` : ""}
      <div class="rfs__hedition-actions">
        ${button("play", "Écouter", i)}
        ${track.album_key ? button("album", "Ouvrir l’album", i) : button("search", "Chercher dans ma musique", i)}
        ${button("playlist", "Ajouter à une playlist", i)}
      </div></div>`).join("") + `</div>`;
  }

  function searchLibrary(item) {
    if (typeof _openSearch !== "function" || typeof _soField !== "function") return;
    closeFs();
    _openSearch({scope: "music", focus: true});
    const field = _soField();
    field.value = [item.artist, item.title].filter(Boolean).join(" ");
    field.dispatchEvent(new Event("input", {bubbles: true}));
  }

  function openLibraryAlbum(track) {
    if (!track?.album_key || !window.Music?._openAlbum) return;
    closeFs();
    if (typeof setView === "function") setView("music");
    Music._openAlbum(track.album_key, track, false);
  }

  /* « Ajouter à ma musique » : l'AUDIO du titre est cherché sur YouTube (audio officiel),
     téléchargé, étiqueté et rangé dans la bibliothèque musique (contrat R4). États par titre :
     {status: queued|running|done|error, pct, phase, track}. */
  const GRAB = new Map();
  let grabUser = null;
  const getGrabUser = () => typeof Auth === "undefined" ? null : Auth.user?.id;
  document.addEventListener("cv:auth-changed", () => {
    const id = getGrabUser();
    if (id === grabUser) return;
    grabUser = id;
    GRAB.clear();
    FS.requested.clear();
    FS.histExpanded = "";
    if (FS.open) fsLoadHistory(true);
  });

  function grabState(artist, title) { return GRAB.get(trackKey(artist, title)) || null; }
  function grabLabel(g) {
    if (!g) return "";
    if (g.status === "done") return tr("Dans ta musique");
    if (g.status === "error") return tr("Réessayer");
    if (g.status === "queued") return tr("En attente…");
    if (/conversion|étiquette/i.test(g.phase || "")) return tr("Finition…");
    if ((g.pct || 0) > 0) return tr("Téléchargement {pct} %", { pct: Math.round(g.pct) });
    return tr("Recherche…");
  }
  function requestTrack(artist, title) {
    const k = trackKey(artist, title);
    const cur = GRAB.get(k);
    if (!artist || !title || (cur && cur.status !== "error")) return;
    const owner = getGrabUser();
    GRAB.set(k, { status: "queued", pct: 0, phase: "", track: null });
    FS.requested.add(k);
    fsPaintNow(); fsRenderHistory();
    API.post("/api/music/grab", { artist, title, station: R.cur ? R.cur.name : "" }).then(d => {
      if (owner !== getGrabUser()) return;
      if (!d || !d.ok) throw new Error((d && d.error) || "refus");
      if (d.exists && d.track) {
        GRAB.set(k, { status: "done", pct: 100, phase: "", track: d.track });
        _toast(tr("« {title} » est déjà dans ta musique.", { title }), "success");
      } else if (d.job) {
        GRAB.set(k, { status: d.job.status, pct: d.job.pct || 0, phase: d.job.phase || "", track: null, id: d.job.id });
        _toast(tr("« {title} » : recherche de l'audio et téléchargement…", { title }), "");
        pollGrab(k, d.job.id, owner);
      }
      fsPaintNow(); fsRenderHistory();
    }).catch(err => {
      if (owner !== getGrabUser()) return;
      GRAB.set(k, { status: "error", pct: 0, phase: "", track: null });
      FS.requested.delete(k); fsPaintNow(); fsRenderHistory();
      _toast(/404/.test(String(err && err.message)) ? "Mise à jour du serveur nécessaire (redémarre server.py)."
        : "Impossible d'ajouter ce titre pour le moment.", "error");
    });
  }
  function pollGrab(k, id, owner) {
    setTimeout(() => {
      if (owner !== getGrabUser()) return;
      API.get("/api/music/grab/" + encodeURIComponent(id)).then(d => {
        if (owner !== getGrabUser()) return;
        const j = d && d.job; if (!j) throw new Error("tâche perdue");
        const g = { status: j.status, pct: j.pct || 0, phase: j.phase || "", track: j.track || null, id };
        GRAB.set(k, g);
        if (g.status === "done") {
          const t = g.track || {};
          _toast(tr("« {title} » est dans ta musique.", { title: t.title || tr("Le titre") }), "success");
        } else if (g.status === "error" || g.status === "cancelled") {
          g.status = "error";
          _toast(tr("Téléchargement impossible : {error}.", { error: j.error || tr("titre introuvable") }), "error");
        } else pollGrab(k, id, owner);
        fsPaintNow(); fsRenderHistory();
      }).catch(() => { if (owner === getGrabUser()) pollGrab(k, id, owner); });
    }, 2000);
  }
  function playLibrary(track) {
    if (!track || !window.Music || typeof Music.play !== "function") { _toast(tr("Musique indisponible pour le moment."), "error"); return; }
    closeFs();
    try { Music.play([track], 0); } catch (_) { _toast(tr("Impossible de lancer ce titre."), "error"); }
  }
  function copyTrack() {
    const n = (R.cur && R.now[R.cur.id]) || {};
    if (!n.title) return;
    const txt = n.artist ? `${n.artist} — ${n.title}` : n.title;
    const ok = () => _toast(tr("Copié : {text}", { text: txt }), "success");
    if (navigator.clipboard && window.isSecureContext) { navigator.clipboard.writeText(txt).then(ok).catch(() => legacyCopy(txt, ok)); }
    else legacyCopy(txt, ok);
  }
  function legacyCopy(txt, ok) {
    try {
      const ta = document.createElement("textarea");
      ta.value = txt; ta.setAttribute("readonly", ""); ta.style.position = "fixed"; ta.style.opacity = "0";
      (FS.el || document.body).appendChild(ta); ta.select(); document.execCommand("copy"); ta.remove(); ok();
    } catch (_) { _toast("Copie impossible sur cet appareil.", "error"); }
  }

  /* Minuterie de sommeil : elle continue même le plein écran fermé ; fondu de 10 s puis arrêt. */
  function setSleep(min) {
    clearInterval(FS.sleepTimer); clearInterval(FS.fadeTimer); FS.fadeTimer = 0;
    FS.sleepAt = min > 0 ? Date.now() + min * 60000 : 0;
    if (FS.sleepAt) {
      FS.sleepTimer = setInterval(checkSleep, 5000);
      _toast(tr("La radio s'arrêtera dans {n} min.", { n: min }), "success");
    } else _toast("Minuterie désactivée.", "");
    fsSleepLabel();
  }
  function checkSleep() {
    if (!FS.sleepAt) { clearInterval(FS.sleepTimer); return; }
    if (!R.cur) { FS.sleepAt = 0; clearInterval(FS.sleepTimer); fsSleepLabel(); return; }
    if (Date.now() < FS.sleepAt || FS.fadeTimer) return;
    clearInterval(FS.sleepTimer);
    const a = ensureAudio(), base = a.volume;
    let k = 0;
    FS.fadeTimer = setInterval(() => {
      k += 1;
      a.volume = Math.max(0, base * (1 - k / 50));
      if (k >= 50) {
        clearInterval(FS.fadeTimer); FS.fadeTimer = 0; FS.sleepAt = 0;
        stop();
        a.volume = base;
        _toast("Bonne nuit : la radio s'est arrêtée.", "");
      }
    }, 200);
  }
  function fsSleepLabel() {
    const b = FS.el && FS.el.querySelector(".rfs__sleep"); if (!b) return;
    const left = FS.sleepAt ? Math.max(0, Math.ceil((FS.sleepAt - Date.now()) / 60000)) : 0;
    b.classList.toggle("is-on", !!FS.sleepAt);
    b.innerHTML = TICON.moon + `<span>${FS.sleepAt ? tr("Arrêt dans {n} min", { n: left }) : tr("Minuterie")}</span>`;
  }

  /* Visualiseur simulé : barres qui ondulent au rythme d'un pouls, couleur d'ambiance. */
  function fsVizStart() {
    if (FS.raf || !FS.open || !FS.el) return;
    const cv = FS.el.querySelector(".rfs__viz"); if (!cv) return;
    const reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    const ctx = cv.getContext("2d"); if (!ctx) return;
    const N = 56, vals = new Float32Array(N), seed = Array.from({ length: N }, (_, i) => Math.abs(Math.sin(i * 12.9898) * 43758.5453) % 1);
    const t0 = performance.now();
    const draw = now => {
      FS.raf = requestAnimationFrame(draw);
      if (document.hidden || !FS.open) return;
      const dpr = Math.min(2, window.devicePixelRatio || 1);
      const w = cv.clientWidth, h = cv.clientHeight; if (!w || !h) return;
      if (cv.width !== Math.round(w * dpr) || cv.height !== Math.round(h * dpr)) { cv.width = Math.round(w * dpr); cv.height = Math.round(h * dpr); }
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, w, h);
      const t = (now - t0) / 1000, beat = Math.pow(Math.max(0, Math.sin(t * Math.PI * 2 * 1.02)), 8);
      const col = FS.vizCol || getComputedStyle(FS.el).getPropertyValue("--cv-accent").trim() || "#5ec8ff";
      const gap = 3, bw = Math.max(2, (w - gap * (N - 1)) / N);
      // VRAI son quand il est analysable (Web Audio) ; sinon animation de secours
      const real = vzBands(N);
      FS.el.classList.toggle("is-live-viz", !!real);
      for (let i = 0; i < N; i++) {
        let target;
        if (real) {
          target = Math.max(0.05, real[i]);
        } else {
          const env = 1 - Math.abs(i - N * 0.38) / N * 1.1;
          const wave = 0.5 + 0.5 * Math.sin(t * (1.6 + seed[i] * 1.8) + i * 0.45) * Math.sin(t * 0.9 + i * 0.13 + seed[i] * 6);
          target = reduce ? 0.35 + 0.25 * env : Math.max(0.06, Math.min(1, (0.18 + 0.62 * wave) * Math.max(0.25, env) + beat * 0.35 * Math.max(0, env)));
        }
        vals[i] += (target - vals[i]) * (real ? (target > vals[i] ? 0.55 : 0.16) : 0.22);
        const bh = Math.max(3, vals[i] * h);
        const x = i * (bw + gap), y = (h - bh) / 2;
        ctx.globalAlpha = 0.35 + 0.6 * vals[i];
        ctx.fillStyle = col;
        ctx.beginPath();
        if (ctx.roundRect) ctx.roundRect(x, y, bw, bh, Math.min(bw / 2, 3)); else ctx.rect(x, y, bw, bh);
        ctx.fill();
      }
      ctx.globalAlpha = 1;
      if (reduce && !real) { cancelAnimationFrame(FS.raf); FS.raf = 0; }
    };
    FS.raf = requestAnimationFrame(draw);
  }
  function fsVizStop() { if (FS.raf) { cancelAnimationFrame(FS.raf); FS.raf = 0; } }

  function fsWake(on) {
    if (!("wakeLock" in navigator)) return;
    if (on && FS.open) {
      if (FS.wake || FS.wakeReq) return;
      FS.wakeReq = true;
      navigator.wakeLock.request("screen").then(l => {
        FS.wake = l; FS.wakeReq = false;
        l.addEventListener("release", () => { FS.wake = null; });
        if (!FS.open) { try { l.release(); } catch (_) {} }
      }).catch(() => { FS.wakeReq = false; });
    } else if (FS.wake) { try { FS.wake.release(); } catch (_) {} FS.wake = null; }
  }

  function fsIdleReset() {
    if (!FS.open || !FS.el) return;
    FS.el.classList.remove("is-idle");
    clearTimeout(FS.idle);
    FS.idle = setTimeout(() => {
      if (!FS.open || R.state !== "playing") return;
      if (FS.el.querySelector(".rfs__menu:not([hidden])")) return;
      FS.el.classList.add("is-idle");
    }, 6000);
  }

  function fsToggleFull() {
    const el = FS.el; if (!el) return;
    try {
      // Toute la page (pas seulement le calque) : les messages (« Copié »…) restent visibles
      const root = document.documentElement;
      if (document.fullscreenElement) document.exitFullscreen();
      else if (root.requestFullscreen) root.requestFullscreen().catch(() => {});
    } catch (_) {}
  }

  function fsClick(e) {
    const menu = FS.el.querySelector(".rfs__menu");
    const sl = e.target.closest("[data-sleep]");
    if (sl) { setSleep(parseInt(sl.dataset.sleep, 10) || 0); if (menu) menu.hidden = true; fsMenuState(); return; }
    if (menu && !menu.hidden && !e.target.closest(".rfs__sleepwrap")) { menu.hidden = true; fsMenuState(); }
    const tab = e.target.closest("[data-fstab]");
    if (tab) { FS.tab = tab.dataset.fstab; fsTabs(); if (FS.tab === "stations") fsStations(); return; }
    const sp = e.target.closest("[data-fsplay]");
    if (sp) { play(sp.dataset.fsplay); return; }
    const h = e.target.closest("[data-hact]");
    if (h) {
      const it = (FS.hist || [])[+h.dataset.hi]; if (!it) return;
      if (window.CvLibraries?.denied("music")) return;
      const edition = historyEditions(it, grabState(it.artist, it.title))[Number(h.dataset.he) || 0];
      switch (h.dataset.hact) {
        case "expand": {
          const key = trackKey(it.artist, it.title);
          FS.histExpanded = FS.histExpanded === key ? "" : key;
          fsRenderHistory();
          break;
        }
        case "play": if (edition) playLibrary(edition); break;
        case "album": openLibraryAlbum(edition); break;
        case "playlist":
          if (edition?.id && window.PlaylistPicker) {
            closeFs();
            PlaylistPicker.open(edition.id, "music");
          }
          break;
        case "search": searchLibrary(it); break;
        case "add": requestTrack(it.artist, it.title); break;
      }
      return;
    }
    const b = e.target.closest("[data-fs]"); if (!b) return;
    const n = (R.cur && R.now[R.cur.id]) || {};
    switch (b.dataset.fs) {
      case "close": closeFs(); break;
      case "page": closeFs(); if (typeof setView === "function") setView("radio"); else location.hash = "#/radio"; break;
      case "full": fsToggleFull(); break;
      case "toggle": case "art": toggle(); break;
      case "prev": zap(-1); break;
      case "next": zap(1); break;
      case "pin": if (R.cur) togglePin(R.cur.id); break;
      case "copy": copyTrack(); break;
      case "lib": {
        const g = grabState(n.artist, n.title);
        if (b.dataset.mode === "play") playLibrary(n.library || (g && g.track));
        else if (b.dataset.mode === "add") requestTrack(n.artist, n.title);
        break;
      }
      case "sleep": if (menu) { menu.hidden = !menu.hidden; fsMenuState(); if (!menu.hidden) { const f = menu.querySelector("button"); if (f) f.focus(); } } break;
    }
  }
  function fsMenuState() {
    const m = FS.el && FS.el.querySelector(".rfs__menu"), b = FS.el && FS.el.querySelector(".rfs__sleep");
    if (m && b) b.setAttribute("aria-expanded", m.hidden ? "false" : "true");
  }

  function fsKey(e) {
    if (!FS.open || !FS.el) return;
    const t = e.target || {}, tag = t.tagName || "";
    const inField = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT";
    const tv = document.documentElement.classList.contains("tv");
    fsIdleReset();
    switch (e.key) {
      case "Escape": case "GoBack": case "BrowserBack": {
        const m = FS.el.querySelector(".rfs__menu:not([hidden])");
        e.preventDefault(); e.stopPropagation();
        if (m) { m.hidden = true; fsMenuState(); return; }
        if (!document.fullscreenElement) closeFs();
        return;
      }
      case " ": case "k": case "K":
        if (inField || (tag === "BUTTON" && e.key === " ")) return;
        e.preventDefault(); toggle(); return;
      case "MediaPlayPause": e.preventDefault(); toggle(); return;
      case "MediaTrackNext": e.preventDefault(); zap(1); return;
      case "MediaTrackPrevious": e.preventDefault(); zap(-1); return;
      case "f": case "F": if (inField) return; e.preventDefault(); fsToggleFull(); return;
      case "m": case "M": {
        if (inField) return;
        const a = ensureAudio();
        if (a.volume > 0) { FS.mutedVol = a.volume; a.volume = 0; } else a.volume = FS.mutedVol || 1;
        const v = FS.el.querySelector(".rfs__vol input"); if (v) { v.value = a.volume; v.style.setProperty("--p", Math.round(a.volume * 100) + "%"); }
        return;
      }
      case "ArrowLeft": case "ArrowRight": {
        if (inField) return;
        // TV : les flèches déplacent le focus entre les boutons, sauf sur la pochette
        if (tv && tag === "BUTTON" && !t.classList.contains("rfs__play")) return;
        if (!tv && tag === "BUTTON" && t.closest(".rfs__side, .rfs__actions, .rfs__menu")) return;
        e.preventDefault(); e.stopPropagation(); zap(e.key === "ArrowRight" ? 1 : -1); return;
      }
      case "ArrowUp": case "ArrowDown": {
        if (tv || inField || t.closest && t.closest(".rfs__side, .rfs__menu")) return;
        e.preventDefault();
        const a = ensureAudio();
        a.volume = Math.min(1, Math.max(0, a.volume + (e.key === "ArrowUp" ? 0.05 : -0.05)));
        _ls.set("cv_radio_vol", String(a.volume));
        const v = FS.el.querySelector(".rfs__vol input"); if (v) { v.value = a.volume; v.style.setProperty("--p", Math.round(a.volume * 100) + "%"); }
        return;
      }
      case "Tab": {
        const f = Array.from(FS.el.querySelectorAll("button:not([disabled]):not([hidden]), input, [href]")).filter(x => x.offsetParent !== null);
        if (!f.length) return;
        const i = f.indexOf(document.activeElement);
        if (e.shiftKey && i <= 0) { e.preventDefault(); f[f.length - 1].focus(); }
        else if (!e.shiftKey && i === f.length - 1) { e.preventDefault(); f[0].focus(); }
        return;
      }
      case "ContextMenu": if (tv && R.cur) { e.preventDefault(); togglePin(R.cur.id); } return;
    }
  }

  /* Recherche contextuelle (contrat CS1, app.js) : la page Radio « fournit » ses stations au
     champ du haut — filtrage en place sur ordinateur, panneau de recherche ailleurs (et
     section « Radio » de la recherche « Tout »). */
  (window.CV_SEARCH = window.CV_SEARCH || {}).radio = {
    label: "Radio",
    placeholder: tr("Rechercher une radio, une ville…"),
    query(q, opts) {
      q = String(q || "").trim();
      clearTimeout(R.qT);
      R.qT = setTimeout(() => {
        if (q === R.q) return;
        R.q = q;
        if (R.view === "radio") { renderRegions(); renderFilters(); renderBody(); pollGrid(); }
      }, (opts && opts.now) || !q ? 0 : 140);
    },
    value() { return R.q || ""; },
    find(q, n) {
      return ensureData().then(() => searchStations(q).slice(0, n || 12).map(s => ({
        id: s.id, title: s.name, sub: subLine(s) || tr("En direct"), img: s.logo || "", shape: "square",
        badge: playingNow(s.id) ? tr("En écoute") : "",
      })));
    },
    open(id) { if (st(id)) play(id); },
  };

  window.Radio = { onView, play, pause, resume, stop, toggle, togglePin, ensureData, openFs, closeFs, zap, get current() { return R.cur; } };
})();
