/* ═══════════════════════════════════════════════════════════════════════════
   APERÇU AU SURVOL (desktop, souris) — la « mini-fiche » des grands services.
   Après ~½ s de survol d'une carte (rangée, grille, Reprendre, nouvel épisode),
   une carte agrandie s'ouvre PAR-DESSUS : image 16:9, logo ou titre, boutons
   (Lecture, Ma liste, Vu, Plus d'infos), année, classification, durée, qualité,
   note, genres, résumé, et pour une série l'épisode à reprendre / suivant.
   - données immédiates = catalogue déjà chargé ; la fiche (logo, classification,
     épisode suivant) complète l'aperçu dès qu'elle arrive (mise en cache) ;
   - jamais au clavier / au D-pad / au tactile / sur TV (les actions rapides des
     cartes restent là pour eux) ;
   - se ferme en quittant carte + aperçu, au défilement, à la navigation.
   ═══════════════════════════════════════════════════════════════════════════ */
(function () {
  "use strict";
  const MQ = window.matchMedia("(hover: hover) and (pointer: fine) and (min-width: 1024px)");
  const INTENT_MS = 480;       // intention de survol avant l'ouverture
  const GRACE_MS = 160;        // temps pour passer de la carte à l'aperçu
  const docEl = document.documentElement;
  let el = null, openT = 0, hideT = 0, pendingCard = null, cur = null, seq = 0;
  const detailCache = new Map();   // "m:<fp>" | "s:<show_key>" → Promise<fiche|null>

  const on = () => MQ.matches && !docEl.classList.contains("tv");
  const syncFlag = () => docEl.classList.toggle("cv-pv-on", on());
  syncFlag();
  try { MQ.addEventListener("change", syncFlag); } catch (_) { try { MQ.addListener(syncFlag); } catch (_) {} }

  const _e = s => (typeof esc === "function" ? esc(s) : String(s == null ? "" : s));
  const _img = (p, s) => (p && typeof API !== "undefined" && API.imageUrl) ? API.imageUrl(p, s) : "";
  const _dur = m => (typeof _fmtDurFr === "function" ? _fmtDurFr(m) : (m ? m + " min" : ""));
  const _note = v => (typeof _fmtNote === "function" ? _fmtNote(v) : String(v));
  const _code = (s, e) => tr("S{s} · É{e}", { s: s || 1, e: e || 1 });
  const _genres = g => (g || []).map(x => (x && x.name) || x).filter(Boolean);
  const _cert = c => c ? (/^\d+$/.test(String(c)) ? c + "+" : String(c)) : "";
  const _reduced = () => (typeof _heroReduced === "function" ? _heroReduced()
    : window.matchMedia("(prefers-reduced-motion: reduce)").matches);

  const IC = {
    play: '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M7 4.5v15a1 1 0 0 0 1.5.86l12.5-7.5a1 1 0 0 0 0-1.72L8.5 3.64A1 1 0 0 0 7 4.5z"/></svg>',
    plus: '<svg class="cv-pv__ic-off" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>',
    check: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7"/></svg>',
    eye: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M1.5 12s3.8-7 10.5-7 10.5 7 10.5 7-3.8 7-10.5 7S1.5 12 1.5 12z"/><circle cx="12" cy="12" r="3"/></svg>',
    down: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9l6 6 6-6"/></svg>',
    info: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 11v6M12 7v1"/></svg>',
    close: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg>',
    restart: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/></svg>',
  };

  /* ── Carte → modèle d'aperçu ─────────────────────────────────────────── */
  function _showOf(k) { return k ? (App.series || []).find(s => s.show_key === k) || null : null; }
  function resolve(card) {
    if (!card || card.classList.contains("cv-card--more") || card.classList.contains("is-skeleton") || card.classList.contains("cv-resume-main")) return null;
    const t = card.dataset.type;
    let item = null, kind = null, extra = {};
    if (card.classList.contains("cv-card--grid")) {
      if (t !== "movie" && t !== "show") return null;
      item = typeof _catItemOf === "function" ? _catItemOf(card) : null;
      kind = t;
    } else {
      item = card._cvItem || null;
      if (!item) return null;
      if (t === "movie" || t === "show") kind = t;
      else if (t === "inprogress") {
        if (item.type === "youtube") return null;
        kind = item.type === "episode" ? "show" : "movie";
        extra = { resume: true };
      } else if (t === "episode") { kind = "show"; extra = { newEp: true }; }
      else return null;
    }
    if (!item) return null;
    if (kind === "movie") {
      const lm = item.file_path && typeof _movieByFp === "function" ? _movieByFp(item.file_path) : null;
      const m = lm ? Object.assign({}, item, lm) : Object.assign({}, item);
      if (item.certification != null && m.certification == null) m.certification = item.certification;
      if (!m.file_path) return null;                     // titre absent de la biblio : sa carte suffit
      return { card, kind, item, m, ...extra };
    }
    const sk = item.show_key;
    if (!sk) return null;
    const s = Object.assign({}, _showOf(sk) || {}, extra.resume || extra.newEp ? {} : item);
    s.show_key = sk;
    if (!s.name) s.name = item.show_name || item.name || item.title || "";
    return { card, kind, item, m: s, ...extra };
  }

  /* ── Rendu ────────────────────────────────────────────────────────────── */
  function qualityOf(m) {
    const h = +m.height || 0, q = String(m.quality || "");
    if (q === "4K" || h >= 1600) return "4K";
    if (/1080/.test(q) || h >= 1000) return "HD";
    if (/720/.test(q) || h >= 700) return "HD";
    return q ? "SD" : "";
  }
  function metaHtml(ctx) {
    const { m, kind } = ctx;
    const parts = [];
    const rank = (typeof _homeTopRank !== "undefined" && _homeTopRank)
      ? _homeTopRank.get(kind === "movie" ? m.file_path : "show:" + m.show_key) : 0;
    const isNew = typeof _isRecent === "function" && _isRecent(m);
    if (ctx.newEp) parts.push(`<span class="cv-pv__pill cv-pv__pill--ep">${tr("Nouvel épisode")}</span>`);
    else if (isNew) parts.push(`<span class="cv-pv__pill cv-pv__pill--new">${tr("Nouveau")}</span>`);
    else if (rank) parts.push(`<span class="cv-pv__pill cv-pv__pill--top">Top ${rank}</span>`);
    const year = kind === "movie" ? (m.year || "") : String(m.first_air_date || "").slice(0, 4);
    if (year) parts.push(`<span class="cv-tnum">${_e(year)}</span>`);
    parts.push(`<span class="cv-pv__cert" data-pv-cert${m.certification ? "" : " hidden"}>${_e(_cert(m.certification))}</span>`);
    if (kind === "movie") {
      if (m.runtime) parts.push(`<span class="cv-tnum">${_e(_dur(m.runtime))}</span>`);
    } else {
      const n = +m.number_of_seasons || 0, ne = +m.episode_count || 0;
      if (n) parts.push(`<span>${trn(n, "{n} saison", "{n} saisons")}</span>`);
      else if (ne) parts.push(`<span>${trn(ne, "{n} épisode", "{n} épisodes")}</span>`);
    }
    const q = kind === "movie" ? qualityOf(m) : "";
    if (q) parts.push(`<span class="cv-pv__q${q === "4K" ? " is-4k" : ""}">${q}</span>`);
    if (+m.vote_average > 0) parts.push(`<span class="cv-pv__rating cv-tnum"><i aria-hidden="true">★</i> ${_e(_note(m.vote_average))}</span>`);
    return parts.join("");
  }
  function stateHtml(ctx) {
    const { m, kind, item } = ctx;
    if (kind === "movie") {
      // carte « Reprendre » : sa propre position (la plus fraîche) ; sinon la progression du compte
      const it = ctx.item || {};
      const p = ctx.resume && +it.duration > 0
        ? { position: +it.position || 0, duration: +it.duration, pct: Math.min(100, (+it.position || 0) / +it.duration * 100), finished: false }
        : (typeof _getProgress === "function" ? _getProgress(m.file_path) : null);
      const watched = typeof _isMovieWatched === "function" && _isMovieWatched(m);
      if (watched) return `<div class="cv-pv__state is-done">${IC.check}<span>${tr("Déjà vu")}</span></div>`;
      if (p && !p.finished && p.pct >= 2) {
        const rem = typeof _fmtRemain === "function" ? _fmtRemain((p.duration || 0) - (p.position || 0)) : "";
        return `<div class="cv-pv__state"><span class="cv-pv__bar" style="--p:${(p.pct / 100).toFixed(3)}"><i></i></span><span class="cv-tnum">${_e(rem || tr("En cours"))}</span></div>`;
      }
      return "";
    }
    // Série : épisode de la carte (Reprendre / nouvel épisode) tout de suite, sinon
    // l'épisode suivant de la fiche quand elle arrive.
    if (ctx.resume || ctx.newEp) {
      const code = _code(item.season_number, item.episode_number);
      const t = item.episode_title ? " — " + item.episode_title : "";
      const lbl = ctx.newEp ? tr("Nouveau") : (item.next_episode ? tr("Épisode suivant") : tr("Reprendre"));
      const pct = !item.next_episode && !ctx.newEp ? Math.round(item.pct || 0) : 0;
      const rem = pct && typeof _fmtRemain === "function" ? _fmtRemain((item.duration || 0) - (item.position || 0)) : "";
      return `<div class="cv-pv__ep"><b>${_e(lbl)} · ${_e(code)}</b><span data-no-tr>${_e(t.replace(/^ — /, ""))}</span>${
        pct ? `<span class="cv-pv__epbar"><span class="cv-pv__bar" style="--p:${(pct / 100).toFixed(3)}"><i></i></span><span class="cv-tnum">${_e(rem)}</span></span>` : ""}</div>`;
    }
    const wc = +m.watched_count || 0, ec = +m.episode_count || 0;
    return `<div class="cv-pv__ep" data-pv-next${wc ? "" : " hidden"}>${wc && ec
      ? `<b>${tr("{a} / {b} épisodes vus", { a: wc, b: ec })}</b><span class="cv-pv__epbar"><span class="cv-pv__bar" style="--p:${Math.min(1, wc / ec).toFixed(3)}"><i></i></span></span>` : ""}</div>`;
  }
  function html(ctx) {
    const { m, kind } = ctx;
    const title = kind === "movie" ? (m.title || m.title_guess || "") : (m.name || "");
    const back = kind === "movie" ? m.backdrop_path
      : ((ctx.resume || ctx.newEp) && ctx.item.still_path) || m.backdrop_path;
    const img = _img(back || m.poster_path, "w780");
    const fav = typeof _isFavorite === "function"
      ? _isFavorite(kind === "show" ? { ...m, media_type: "tv", file_path: "" } : m) : !!m.favorite;
    const watched = kind === "movie" && typeof _isMovieWatched === "function" && _isMovieWatched(m);
    const genres = _genres(m.genres).slice(0, 3);
    const ov = String(m.overview || "").trim();
    const playLbl = ctx.resume ? (ctx.item.next_episode ? tr("Lecture") : tr("Reprendre"))
      : (kind === "show" ? tr("Lecture") : (watched ? tr("Revoir") : tr("Lecture")));
    return `
      <div class="cv-pv__media${img ? "" : " is-empty"}">
        ${img ? `<img class="cv-pv__img" src="${img}" alt="" decoding="async">` : ""}
        <div class="cv-pv__scrim" aria-hidden="true"></div>
        <div class="cv-pv__brand"><img class="cv-pv__logo" alt="" hidden><div class="cv-pv__title" data-no-tr>${_e(title)}</div></div>
      </div>
      <div class="cv-pv__body">
        <div class="cv-pv__actions">
          <button type="button" class="cv-pv__btn cv-pv__btn--play" data-pv="play" aria-label="${_e(playLbl)}" title="${_e(playLbl)}">${IC.play}<span>${_e(playLbl)}</span></button>
          <button type="button" class="cv-pv__btn" data-pv="list" aria-pressed="${fav}" title="${fav ? tr("Dans Ma liste") : tr("Ajouter à Ma liste")}" aria-label="${tr("Ma liste")}">${IC.plus}<span class="cv-pv__ic-on">${IC.check}</span></button>
          ${kind === "movie" ? `<button type="button" class="cv-pv__btn cv-pv__btn--watched" data-pv="watched" aria-pressed="${watched}" title="${watched ? tr("Vu — marquer non vu") : tr("Marquer comme vu")}" aria-label="${tr("Vu")}">${IC.eye}</button>` : ""}
          ${ctx.resume && !ctx.item.next_episode ? `<button type="button" class="cv-pv__btn" data-pv="restart" title="${tr("Recommencer")}" aria-label="${tr("Recommencer")}">${IC.restart}</button>` : ""}
          ${ctx.resume ? `<button type="button" class="cv-pv__btn" data-pv="remove" title="${tr("Retirer de « Reprendre »")}" aria-label="${tr("Retirer de « Reprendre »")}">${IC.close}</button>` : ""}
          <span class="cv-pv__spacer"></span>
          <button type="button" class="cv-pv__btn" data-pv="info" title="${tr("Plus d'infos")}" aria-label="${tr("Plus d'infos")}">${IC.info}</button>
        </div>
        <div class="cv-pv__meta">${metaHtml(ctx)}</div>
        ${stateHtml(ctx)}
        ${genres.length ? `<div class="cv-pv__genres">${genres.map(g => `<span>${_e(g)}</span>`).join("")}</div>` : ""}
        ${ov ? `<p class="cv-pv__ov" data-no-tr>${_e(ov)}</p>` : ""}
      </div>`;
  }

  /* ── Fiche (logo, classification, épisode suivant) : chargée une fois ─── */
  function detailOf(ctx) {
    const key = (ctx.kind === "movie" ? "m:" + ctx.m.file_path : "s:" + ctx.m.show_key);
    if (!detailCache.has(key)) {
      const p = (ctx.kind === "movie" ? API.movieDetail(ctx.m.file_path) : API.seriesDetail(ctx.m.show_key))
        .then(d => d || null).catch(() => { detailCache.delete(key); return null; });
      detailCache.set(key, p);
      if (detailCache.size > 120) detailCache.delete(detailCache.keys().next().value);
    }
    return detailCache.get(key);
  }
  function enrich(ctx, mySeq) {
    detailOf(ctx).then(d => {
      if (!d || mySeq !== seq || !el) return;
      const cert = el.querySelector("[data-pv-cert]");
      const c = d.certification || d.content_rating || "";
      if (cert && c) { cert.textContent = _cert(c); cert.hidden = false; }
      const logo = el.querySelector(".cv-pv__logo");
      if (logo && d.logo_path) {
        if(typeof _cvLogoRemember === "function") _cvLogoRemember(ctx.card.dataset.logoKey,d.logo_path);
        if(typeof _cvLogoApply === "function") _cvLogoApply(ctx.card,d.logo_path);
        logo.onload = () => { if (mySeq !== seq) return; logo.hidden = false; el.classList.add("has-logo"); };
        logo.src = _img(d.logo_path, "w500");
      }
      const ov = el.querySelector(".cv-pv__ov");
      const full = String(d.overview || "").trim();
      if (full && (!ov || full.length > ov.textContent.length + 10)) {
        if (ov) ov.textContent = full;
        else el.querySelector(".cv-pv__body").insertAdjacentHTML("beforeend", `<p class="cv-pv__ov" data-no-tr>${_e(full)}</p>`);
      }
      if (ctx.kind === "show" && !ctx.resume && !ctx.newEp) {
        const nu = d.next_up;
        const box = el.querySelector("[data-pv-next]");
        const play = el.querySelector('[data-pv="play"]');
        if (nu && nu.file_path && box) {
          const lbl = nu.in_progress ? tr("Reprendre") : (nu.next_episode ? tr("Épisode suivant") : tr("Commencer"));
          const pct = nu.in_progress && nu.duration ? Math.min(1, nu.position / nu.duration) : 0;
          box.innerHTML = `<b>${_e(lbl)} · ${_e(_code(nu.season, nu.episode))}</b><span data-no-tr>${_e(nu.title || "")}</span>${
            pct ? `<span class="cv-pv__epbar"><span class="cv-pv__bar" style="--p:${pct.toFixed(3)}"><i></i></span></span>` : ""}`;
          box.hidden = false;
          if (play) { play.querySelector("span").textContent = nu.in_progress ? tr("Reprendre") : (nu.next_episode ? tr("Suivant") : tr("Lecture"));
                      play.title = `${lbl} ${_code(nu.season, nu.episode)}`; }
        } else if (d.episodes && d.episodes.length && box && !nu) {
          const all = d.episodes.filter(e => e.file_path);
          const seen = all.filter(e => e.watched || e.watch_status === "watched").length;
          if (seen && seen >= all.length) { box.innerHTML = `<b>${tr("Série terminée")}</b><span>${tr("Tout est vu — de quoi la revoir.")}</span>`; box.hidden = false;
            if (play) play.querySelector("span").textContent = tr("Revoir"); }
        }
      }
      place(ctx.card, true);
    });
  }

  /* ── Placement : centré sur la carte, tenu dans la fenêtre ────────────── */
  function place(card, keepAnim) {
    if (!el || !card) return;
    const art = card.querySelector(".cv-card__art") || card;
    const r = art.getBoundingClientRect();
    const landscape = r.width > r.height;
    const vw = document.documentElement.clientWidth, vh = window.innerHeight;
    const W = Math.round(Math.min(vw - 32, Math.max(ctxWidth(), Math.min(landscape ? 560 : 460, r.width * (landscape ? 1.32 : 1.9)))));
    el.style.width = W + "px";
    const styles = getComputedStyle(docEl);
    const navW = parseFloat(styles.getPropertyValue("--cv-nav-w")) || 0;
    const header = document.getElementById("topbar")?.getBoundingClientRect();
    const player = document.getElementById("music-bar")?.getBoundingClientRect();
    const topLimit = Math.max(12, header?.height ? header.bottom + 12 : 12);
    const bottomLimit = player?.height && player.top > topLimit + 260 ? Math.min(vh - 12, player.top - 12) : vh - 12;
    el.style.maxHeight = Math.max(260, bottomLimit - topLimit) + "px";
    const H = el.offsetHeight;
    const minL = navW + 12, maxL = vw - W - 12;
    let left = r.left + r.width / 2 - W / 2;
    left = Math.max(minL, Math.min(maxL, left));
    const mediaH = W * 9 / 16;
    let top = r.top + r.height / 2 - mediaH / 2 - (landscape ? 0 : mediaH * 0.08);
    top = Math.max(topLimit, Math.min(bottomLimit - H, top));
    el.style.left = Math.round(left) + "px";
    el.style.top = Math.round(Math.max(8, top)) + "px";
    if (!keepAnim) {
      // grandit DEPUIS la carte
      const ox = r.left + r.width / 2 - left, oy = r.top + r.height / 2 - top;
      el.style.transformOrigin = `${Math.round(ox)}px ${Math.round(oy)}px`;
    }
  }
  function ctxWidth() { return cur?.resume ? 480 : 420; }

  function ensureEl() {
    if (el) return el;
    el = document.createElement("div");
    el.id = "cv-preview";
    el.className = "cv-pv";
    el.setAttribute("aria-hidden", "true");      // doublon souris des actions accessibles de la carte
    document.body.appendChild(el);
    el.addEventListener("pointerleave", e => { if (!cur || (e.relatedTarget && cur.card.contains(e.relatedTarget))) return; scheduleHide(); });
    el.addEventListener("pointerenter", () => clearTimeout(hideT));
    el.addEventListener("click", onClick);
    el.addEventListener("wheel", () => { if (el.scrollHeight <= el.clientHeight + 1) hide(); }, { passive: true });
    return el;
  }

  function topmost(card) {
    const art = card.querySelector(".cv-card__art") || card;
    const r = art.getBoundingClientRect();
    if (r.width < 40 || r.bottom < 0 || r.top > window.innerHeight) return false;
    const x = Math.min(window.innerWidth - 2, Math.max(1, r.left + r.width / 2));
    const y = Math.min(window.innerHeight - 2, Math.max(1, r.top + r.height / 2));
    const hit = document.elementFromPoint(x, y);
    return !!hit && (card.contains(hit) || (el && el.contains(hit)));
  }

  function show(card) {
    if (!on() || !card.isConnected) return;
    const ctx = resolve(card);
    if (!ctx || !topmost(card)) return;
    const mySeq = ++seq;
    ensureEl();
    if (cur && cur.card) cur.card.classList.remove("is-previewed");
    cur = ctx;
    el.classList.remove("is-open", "has-logo", "is-closing");
    el.classList.toggle("is-reduced", _reduced());
    el.innerHTML = html(ctx);
    el.style.visibility = "hidden";
    el.style.display = "block";
    place(card, false);
    el.style.visibility = "";
    card.classList.add("is-previewed");
    // image : fondu à la fin du chargement (jamais un cadre gris qui clignote)
    const im = el.querySelector(".cv-pv__img");
    if (im) {
      const ok = () => im.classList.add("is-loaded");
      if (im.complete && im.naturalWidth) ok(); else { im.onload = ok; im.onerror = () => { im.remove(); el.querySelector(".cv-pv__media").classList.add("is-empty"); }; }
    }
    requestAnimationFrame(() => { if (mySeq === seq && el) el.classList.add("is-open"); });
    enrich(ctx, mySeq);
  }

  function hide(immediate) {
    clearTimeout(openT); clearTimeout(hideT);
    pendingCard = null;
    if (!el || !cur) return;
    seq++;
    if (cur.card) cur.card.classList.remove("is-previewed");
    cur = null;
    if (immediate || _reduced()) { el.classList.remove("is-open"); el.style.display = "none"; return; }
    el.classList.remove("is-open");
    el.classList.add("is-closing");
    const mine = seq;
    setTimeout(() => { if (mine === seq && el && !cur) { el.style.display = "none"; el.classList.remove("is-closing"); } }, 180);
  }
  function scheduleHide() {
    clearTimeout(hideT);
    hideT = setTimeout(() => hide(false), GRACE_MS);
  }

  /* ── Actions ─────────────────────────────────────────────────────────── */
  async function onClick(e) {
    if (!cur) return;
    const ctx = cur;
    const b = e.target.closest("[data-pv]");
    const act = b ? b.dataset.pv : "info";
    e.preventDefault(); e.stopPropagation();
    const { m, kind, item, card } = ctx;
    try {
      if (act === "info") {
        hide(true);
        if (kind === "movie") openMovieDetail(m.file_path); else openSeriesDetail(m.show_key);
      } else if (act === "play") {
        hide(true);
        if (ctx.resume) _playInProgressItem(item);
        else if (ctx.newEp) card.click();                            // la carte « nouvel épisode » lance l'épisode
        else if (kind === "movie") playMovie(_movieByFp(m.file_path) || m);
        else _playShowSmart(m.show_key);
      } else if (act === "restart") {
        hide(true);
        _playInProgressItem(item, true);
      } else if (act === "remove") {
        hide(true);
        _hideFromResume(item.file_path, item.show_key || "", card);
      } else if (act === "list") {
        const target = kind === "show" ? Object.assign(_showOf(m.show_key) || m, { media_type: "tv" }) : (_movieByFp(m.file_path) || m);
        await _toggleFavoriteItem(target, b);
        // la carte d'origine suit (son propre bouton « Ma liste »)
        const cb = card.querySelector('[data-act="list"], [data-act="fav"]');
        if (cb) cb.setAttribute("aria-pressed", b.getAttribute("aria-pressed"));
      } else if (act === "watched") {
        const lm = _movieByFp(m.file_path);
        const was = _isMovieWatched(lm || m);
        b.setAttribute("aria-pressed", String(!was));
        try { await _setMovieWatched(m.file_path, !was); }
        catch (_) { b.setAttribute("aria-pressed", String(was)); toast(tr("Impossible de modifier l'état « vu »"), "error"); return; }
        if (!lm) m.watch_status = was ? "unwatched" : "watched";
        b.title = !was ? tr("Vu — marquer non vu") : tr("Marquer comme vu");
        toast(was ? tr("Marqué non vu") : tr("Marqué comme vu"), "success");
      }
    } catch (_) {}
  }

  /* ── Écouteurs globaux (délégués : une seule paire pour toutes les cartes) ── */
  document.addEventListener("pointerover", e => {
    if (e.pointerType && e.pointerType !== "mouse") return;
    if (!on()) return;
    const card = e.target.closest ? e.target.closest(".cv-card") : null;
    if (!card || (el && el.contains(e.target))) return;
    if (cur && cur.card === card) { clearTimeout(hideT); return; }
    if (pendingCard === card) return;
    clearTimeout(openT);
    pendingCard = card;
    // Un aperçu déjà ouvert passe à la carte voisine plus vite (balayage d'une rangée)
    const delay = cur ? 260 : INTENT_MS;
    openT = setTimeout(() => {
      pendingCard = null;
      if (card.matches(":hover")) show(card);
    }, delay);
  }, { passive: true });
  document.addEventListener("pointerout", e => {
    if (e.pointerType && e.pointerType !== "mouse") return;
    const card = e.target.closest ? e.target.closest(".cv-card") : null;
    if (!card) return;
    const to = e.relatedTarget;
    if (to && (card.contains(to) || (el && el.contains(to)))) return;
    if (pendingCard === card) { clearTimeout(openT); pendingCard = null; }
    if (cur && cur.card === card) scheduleHide();
  }, { passive: true });
  // Défilement (page ou rangée), navigation, clavier, fenêtre : l'aperçu disparaît
  // (seul un défilement qui DÉPLACE la carte compte : un élément animé ailleurs ne ferme rien)
  window.addEventListener("scroll", e => {
    const c = (cur && cur.card) || pendingCard;
    if (!c) return;
    const t = e.target;
    if (t === document || t === window || t === document.documentElement || t === document.body || (t && t.contains && t.contains(c))) hide(true);
  }, { capture: true, passive: true });
  window.addEventListener("hashchange", () => hide(true));
  window.addEventListener("popstate", () => hide(true));
  window.addEventListener("resize", () => hide(true));
  window.addEventListener("blur", () => hide(true));
  document.addEventListener("keydown", () => { if (cur) hide(true); }, true);
  document.addEventListener("pointerdown", e => { if (cur && el && !el.contains(e.target)) hide(true); }, true);
  document.addEventListener("visibilitychange", () => { if (document.hidden) hide(true); });

  window.CvPreview = { hide: () => hide(true) };
})();
