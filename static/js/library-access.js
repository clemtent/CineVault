/* Accès aux bibliothèques par compte + bibliothèque privée « Autre ».
   - apply()      : masque dans tous les menus les bibliothèques que le compte n'a pas le droit d'ouvrir ;
                    affiche la section « Autre » (menu Plus) seulement si le compte y a droit.
   - onView()     : page « Autre » = Accueil (Reprendre, ajoutées récemment, à découvrir, déjà vues),
                    Bibliothèque (filtre par nom, statut, durée, tri) et Déjà vues. Entièrement à part :
                    jamais dans Reprendre / l'accueil / la recherche du reste de l'appli.
   - loadAdminPanel() : Paramètres → Comptes et accès (l'admin coche, compte par compte, ce qui est permis).
   Le serveur fait foi : même si un menu restait visible, l'API répond 403 pour une bibliothèque retirée. */
(function () {
  "use strict";
  const $ = id => document.getElementById(id);
  const esc = s => String(s == null ? "" : s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const norm = s => String(s || "").normalize("NFKD").replace(/[̀-ͯ]/g, "").toLowerCase();

  // bibliothèque → vues (data-view) qui lui appartiennent
  const VIEWS = { movies: ["movies"], series: ["series"], music: ["music"], clips: ["musicvideo"], youtube: ["youtube"], other: ["other"] };
  const ALL = Object.keys(VIEWS);
  const PRIVATE = new Set(["other"]);
  const VIEW_LIBRARY = new Map(ALL.flatMap(id => VIEWS[id].map(view => [view, id])));
  const HEADINGS = { musicvideo: "mv-h", youtube: "yt-h", other: "ot-h" };
  let session = { token: null };
  const originalLabels = new WeakMap();

  const sessionToken = () => typeof Auth !== "undefined" && Auth.user ? Auth.token : null;
  function label(view, fallback) {
    return session.labels?.get(VIEW_LIBRARY.get(view)) || fallback;
  }

  function setLabel(node, value) {
    if (!node) return;
    if (!originalLabels.has(node)) originalLabels.set(node, node.textContent);
    const next = value || originalLabels.get(node);
    if (node.textContent !== next) node.textContent = next;
  }

  function allowed() {
    if (session.labels) return new Set(session.labels.keys());
    const list = typeof Auth !== "undefined" && Auth.user && Array.isArray(Auth.libraries) ? Auth.libraries : null;
    if (list) return new Set(list);
    // Réponse d'un ancien serveur (sans droits) : tout le public, jamais le privé.
    return new Set(ALL.filter(l => !PRIVATE.has(l)));
  }
  function denied(view) {
    const library = VIEW_LIBRARY.get(view);
    return !!library && !allowed().has(library);
  }
  function apply() {
    const ok = allowed();
    ALL.forEach(lib => {
      const hide = !ok.has(lib);
      VIEWS[lib].forEach(view => {
        const name = label(view);
        document.querySelectorAll(`[data-view="${view}"]`).forEach(el => {
          el.classList.toggle("cv-lib-hidden", hide);
          const text = el.querySelector(".cv-rail__label, .cv-tabbar__label, .cv-more-sheet__row > span:first-of-type")
            || (el.matches(".cv-topnav__item, .cv-topnav__link")
              ? Array.from(el.childNodes).find(node => node.nodeType === Node.TEXT_NODE && node.textContent.trim())
              : null);
          if (text) setLabel(text, name);
        });
        if (HEADINGS[view]) setLabel($(HEADINGS[view]), name);
      });
      document.querySelectorAll(`[data-lib-group="${lib}"]`).forEach(el => el.classList.toggle("cv-lib-hidden", hide));
    });
    document.body.classList.toggle("cv-lib-no-movies", !ok.has("movies"));
    document.body.classList.toggle("cv-lib-no-series", !ok.has("series"));
    try {
      const view = App.view;
      const name = label(view);
      const heading = $("view-title");
      if (name && heading) {
        heading.textContent = name;
        document.title = `${name} · CinéVault`;
      }
    } catch (_) {}
    // Retiré pendant qu'on y était → retour à l'accueil.
    try { if (typeof App !== "undefined" && App.view && denied(App.view) && typeof setView === "function") setView("home"); } catch (_) {}
    if (ok.has("other")) load(false).catch(() => {});   // racines connues tôt (présence masquée pour ces vidéos)
  }

  function refresh() {
    const token = sessionToken();
    if (session.token !== token) { session = { token }; window.CvPersonalLibraries?.reset(); }
    const request = session;
    if (!token || document.hidden || request.pending || Date.now() - (request.checkedAt || 0) < 30000) return;
    request.checkedAt = Date.now();
    request.pending = API.get("/api/libraries").then(result => {
      if (request !== session || token !== sessionToken() || !Array.isArray(result?.libraries)) return;
      window.CvPersonalLibraries?.sync(result.libraries);
      const next = new Map();
      for (const row of result.libraries) {
        if (!row || !ALL.includes(row.id) || typeof row.label !== "string" || !row.label.trim()) continue;
        next.set(row.id, row.label.trim());
      }
      if (request.labels?.size === next.size && Array.from(next).every(([id, name]) => request.labels.get(id) === name)) return;
      const previous = allowed();
      request.labels = next;
      apply();
      if (ALL.some(id => previous.has(id) !== next.has(id))) {
        // Actualise la page et ses raccourcis si les catégories disponibles changent.
        App._homeStale = true;
        if (App.view === "home") loadHome();
        if (next.has("movies") && !previous.has("movies")) loadMovies();
        if (next.has("series") && !previous.has("series")) loadSeries();
      }
    }).catch(() => {}).finally(() => { request.pending = null; });
  }

  /* ── « Autre » ───────────────────────────────────────────────────────────────────────────────── */
  const PAGE = 60;
  const S = { items: [], roots: [], loaded: false, loading: null, probing: false, tab: "home", q: "", sort: "recent",
              status: "all", dur: "any", shown: PAGE, bound: false, pollT: 0, pollN: 0, watchT: 0, discover: null };
  const PLAY = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M8 5v14l11-7z"/></svg>';
  const CHECK = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg>';
  const DOTS = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><circle cx="5" cy="12" r="1.8"/><circle cx="12" cy="12" r="1.8"/><circle cx="19" cy="12" r="1.8"/></svg>';
  const EN = !!window.cvI18n?.isEn, LOC = window.cvI18n ? cvI18n.loc("fr-FR") : "fr-FR";
  const num = n => n.toLocaleString(LOC);
  const title = v => v.display_title || v.title || tr("Vidéo");
  const thumb = fp => API.withTk(`/api/other/thumb?path=${encodeURIComponent(fp)}`);
  const fmtSize = n => n >= 1e9 ? tr("{n} Go", { n: EN ? (n / 1e9).toFixed(1) : (n / 1e9).toFixed(1).replace(".", ",") }) : tr("{n} Mo", { n: Math.max(1, Math.round(n / 1e6)) });
  const fmtDate = ts => { try { return new Date(ts * 1000).toLocaleDateString(LOC, { day: "numeric", month: "short", year: "numeric" }); } catch (_) { return ""; } };
  // Pluriel : règle française d'origine (n > 1), règle anglaise (n === 1) en anglais.
  const plural = (n, one, many) => tr(EN ? (n === 1 ? one : many) : (n > 1 ? many : one));
  function fmtDur(sec) {
    sec = Math.round(Number(sec) || 0);
    if (sec <= 0) return "";
    const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = sec % 60;
    return h ? `${h}:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}` : `${m}:${String(s).padStart(2, "0")}`;
  }
  function fmtLong(sec) {                                   // « 3 h 20 », « 45 min »
    sec = Math.round(Number(sec) || 0);
    const h = Math.floor(sec / 3600), m = Math.round((sec % 3600) / 60);
    if (EN && h) return m ? `${h}h ${m}m` : `${h}h`;
    return h ? `${h} h ${String(m).padStart(2, "0")}` : `${Math.max(1, m)} min`;
  }
  const left = v => v.duration > 0 && v.position > 0 ? Math.max(0, v.duration - v.position) : 0;

  function isPrivate(path) {
    const p = String(path || "").toLowerCase().replace(/\//g, "\\");
    return S.roots.some(r => { const x = String(r).toLowerCase().replace(/\//g, "\\").replace(/\\+$/, ""); return p === x || p.startsWith(x + "\\"); });
  }

  function load(force, silent) {
    if (S.loading) return S.loading;
    if (S.loaded && !force) return Promise.resolve();
    S.loading = API.get("/api/other/list").then(r => {
      S.items = (r && r.items) || [];
      S.roots = (r && r.roots) || [];
      S.probing = !!(r && r.probing);
      S.loaded = true;
      // Les durées se calculent en tâche de fond au premier passage : on relit jusqu'à ce que tout soit connu.
      clearTimeout(S.pollT);
      if (S.probing && S.pollN < 20) { S.pollN++; S.pollT = setTimeout(() => load(true, true).then(() => { if (App.view === "other") render(); }).catch(() => {}), 5000); }
      else S.pollN = 0;
    }).finally(() => { S.loading = null; });
    return S.loading;
  }

  /* ── dérivés ─── */
  const byRecent = (a, b) => b.modified - a.modified;
  const resumeList = () => S.items.filter(v => v.position > 0).sort((a, b) => b.last_played - a.last_played);
  const seenList = () => S.items.filter(v => v.seen).sort((a, b) => b.watched_at - a.watched_at);
  function discoverList() {
    if (!S.discover || S.discover.n !== S.items.length) {
      const pool = S.items.filter(v => !v.seen && !(v.position > 0));
      for (let i = pool.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [pool[i], pool[j]] = [pool[j], pool[i]]; }
      S.discover = { n: S.items.length, ids: pool.slice(0, 14).map(v => v.file_path) };
    }
    const map = new Map(S.items.map(v => [v.file_path, v]));
    return S.discover.ids.map(id => map.get(id)).filter(Boolean);
  }
  function visible() {
    const toks = norm(S.q).split(/\s+/).filter(Boolean);
    let list = S.tab === "seen" ? seenList() : S.items.slice();
    if (S.tab === "library") {
      if (S.status === "new") list = list.filter(v => !v.seen && !(v.position > 0));
      else if (S.status === "progress") list = list.filter(v => v.position > 0);
      else if (S.status === "seen") list = list.filter(v => v.seen);
      if (S.dur !== "any") list = list.filter(v => v.duration > 0 && (S.dur === "short" ? v.duration < 600 : S.dur === "mid" ? v.duration >= 600 && v.duration <= 1800 : v.duration > 1800));
    }
    if (toks.length) list = list.filter(v => { const h = norm([v.title, v.display_title, v.folder, v.site].join(" ")); return toks.every(t => h.includes(t)); });
    const sort = S.sort;
    if (sort === "name") list.sort((a, b) => title(a).localeCompare(title(b), cvI18n.loc("fr"), { numeric: true }));
    else if (sort === "duration") list.sort((a, b) => b.duration - a.duration);
    else if (sort === "size") list.sort((a, b) => b.size - a.size);
    else if (sort === "seenat" && S.tab === "seen") list.sort((a, b) => b.watched_at - a.watched_at);
    else if (sort === "recent" || sort === "seenat") list.sort(byRecent);
    return list;
  }

  /* ── cartes ─── */
  function metaOf(v, resume) {
    if (resume) {
      const l = left(v);
      return [tr("Reprendre à {t}", { t: fmtDur(v.position) }), l ? tr("il reste {d}", { d: fmtLong(l) }) : ""].filter(Boolean).join(" · ");
    }
    return [v.site, fmtSize(v.size), v.seen && v.watched_at ? tr("vue le {date}", { date: fmtDate(v.watched_at) }) : ""].filter(Boolean).join(" · ");
  }
  function card(v, opts) {
    opts = opts || {};
    const pct = v.position > 0 ? Math.max(2, Math.min(100, v.pct || 0)) : 0;
    const dur = fmtDur(v.duration);
    return `<div class="yt-card ot-card${v.seen ? " is-seen" : ""}" data-fp="${esc(v.file_path)}" role="listitem">
      <button type="button" class="yt-card-btn" aria-label="${esc(tr(v.position > 0 ? "Reprendre {title}" : "Lire {title}", { title: title(v) }))}${dur ? ", " + dur : ""}">
        <span class="yt-thumb-wrap">
          <img class="yt-thumb loading" src="${esc(thumb(v.file_path))}" alt="" loading="lazy" decoding="async" />
          <span class="yt-play-btn" aria-hidden="true">${PLAY}</span>
          ${v.seen ? `<span class="ot-badge ot-badge--seen" title="${tr("Déjà vue")}">${CHECK}<span>${tr("Vue")}</span></span>` : ""}
          ${v.quality ? `<span class="ot-badge ot-badge--q">${esc(v.quality)}</span>` : ""}
          ${dur ? `<span class="ot-dur">${dur}</span>` : ""}
          <span class="yt-progress"${pct ? "" : " hidden"}><span class="yt-progress__fill" style="--p:${(pct / 100).toFixed(3)}"></span></span>
        </span>
        <span class="yt-card-body"><span class="yt-card-title" data-no-tr title="${esc(v.title)}">${esc(title(v))}</span><span class="yt-card-meta">${esc(metaOf(v, opts.resume))}</span></span>
      </button>
      <button type="button" class="ot-more-btn" data-ot-more aria-haspopup="menu" aria-label="${esc(tr("Actions pour {title}", { title: title(v) }))}">${DOTS}</button>
    </div>`;
  }
  function shelf(label, list, opts) {
    opts = opts || {};
    if (!list.length) return "";
    return `<section class="cvs-shelf ot-shelf">
      <div class="cvs-section-head"><h2 class="cvs-section-title">${esc(label)}<span class="cvs-section-count cv-tnum">${list.length}</span></h2>
        ${opts.more ? `<button type="button" class="cv-btn cv-btn--ghost cv-btn--sm" data-ot-go="${opts.more}">${tr("Tout voir")}</button>` : ""}</div>
      <div class="yt-channel-row ot-row" role="list">${list.map(v => card(v, opts)).join("")}</div>
    </section>`;
  }

  /* ── rendu ─── */
  function renderHome(host) {
    const total = S.items.reduce((n, v) => n + (v.duration || 0), 0), seen = S.items.filter(v => v.seen).length, res = resumeList();
    const stats = [
      [num(S.items.length), plural(S.items.length, "vidéo", "vidéos")],
      total > 0 && !S.probing ? [fmtLong(total), tr("de contenu")] : null,      // total fiable seulement quand toutes les durées sont lues
      [String(seen), plural(seen, "déjà vue", "déjà vues")],
      [String(res.length), tr("en cours")],
    ].filter(Boolean);
    const recent = S.items.slice().sort(byRecent).slice(0, 14);
    const seenL = seenList();
    host.innerHTML = `<div class="ot-stats" role="list">${stats.map(([n, l]) => `<span class="ot-stat" role="listitem"><strong class="cv-tnum">${esc(n)}</strong> ${esc(l)}</span>`).join("")}</div>`
      + shelf(EN ? "Continue watching" : "Reprendre", res.slice(0, 14), { resume: true })   // rangée (pas le bouton)
      + shelf(tr("Ajoutées récemment"), recent)
      + shelf(tr("À découvrir"), discoverList())
      + shelf(tr("Déjà vues"), seenL.slice(0, 14), { more: "seen" })
      + (!S.items.length ? `<p class="ot-empty">${tr("Aucune vidéo dans cette bibliothèque pour l'instant.")}</p>` : "")
      + (S.items.length && !res.length && !seenL.length ? `<p class="ot-hint">${tr("Rien à reprendre pour l'instant : ce que tu commences apparaîtra ici, et seulement ici.")}</p>` : "");
    bindThumbs(host);
  }
  function chip(group, val, label, cur) { return `<button type="button" class="cv-seg__item ot-chip" role="radio" aria-checked="${cur === val}" aria-selected="${cur === val}" data-ot-${group}="${val}">${label}</button>`; }
  function renderBar() {
    const bar = $("ot-bar"); if (!bar) return;
    bar.hidden = S.tab === "home";
    const chips = $("ot-chips");
    if (chips) chips.innerHTML = S.tab !== "library" ? "" :
      `<div class="cv-seg ot-seg" role="radiogroup" aria-label="${tr("Statut")}">${chip("status", "all", tr("Toutes"), S.status)}${chip("status", "new", tr("Non vues"), S.status)}${chip("status", "progress", tr("En cours"), S.status)}${chip("status", "seen", tr("Vues"), S.status)}</div>`
      + `<div class="cv-seg ot-seg" role="radiogroup" aria-label="${tr("Durée")}">${chip("dur", "any", tr("Toutes durées"), S.dur)}${chip("dur", "short", tr("Moins de 10 min"), S.dur)}${chip("dur", "mid", tr("10 à 30 min"), S.dur)}${chip("dur", "long", tr("Plus de 30 min"), S.dur)}</div>`;
    const sort = $("ot-sort");
    if (sort) {
      const seenOpt = sort.querySelector('option[value="seenat"]');
      if (seenOpt) seenOpt.hidden = S.tab !== "seen";
      if (sort.value !== S.sort) sort.value = S.sort;
    }
  }
  function renderGrid(host) {
    const list = visible();
    if (!list.length) {
      host.innerHTML = `<p class="ot-empty">${S.q || S.status !== "all" || S.dur !== "any" ? tr("Aucune vidéo ne correspond à ce filtre.") : S.tab === "seen" ? tr("Tu n'as encore terminé aucune vidéo ici.") : tr("Aucune vidéo dans cette bibliothèque pour l'instant.")}</p>`;
      return;
    }
    const part = list.slice(0, S.shown);
    host.innerHTML = part.map(v => card(v)).join("") + (list.length > part.length ? `<button type="button" class="cv-btn cv-btn--secondary ot-more">${tr("Afficher plus ({n})", { n: num(list.length - part.length) })}</button>` : "");
    bindThumbs(host);
  }
  function bindThumbs(host) {
    host.querySelectorAll(".yt-thumb").forEach(img => {
      img.addEventListener("load", () => img.classList.replace("loading", "loaded"));
      img.addEventListener("error", () => { const ph = document.createElement("span"); ph.className = "yt-thumb-placeholder"; ph.innerHTML = `<span>${tr("Aperçu indisponible")}</span>`; img.replaceWith(ph); });
    });
  }
  function render() {
    const home = $("ot-home"), grid = $("ot-grid"), count = $("ot-count");
    if (!home || !grid) return;
    document.querySelectorAll("[data-ot-tab]").forEach(b => { const on = b.dataset.otTab === S.tab; b.classList.toggle("active", on); b.setAttribute("aria-selected", String(on)); });
    const seenN = $("ot-seen-n"); if (seenN) seenN.textContent = S.items.some(v => v.seen) ? String(S.items.filter(v => v.seen).length) : "";
    renderBar();
    home.hidden = S.tab !== "home"; grid.hidden = S.tab === "home";
    if (S.tab === "home") renderHome(home); else renderGrid(grid);
    if (count) {
      const shown = S.tab === "home" ? null : visible().length;
      count.textContent = !S.items.length ? tr("Bibliothèque privée")
        : S.tab === "home" ? tr("Bibliothèque privée · {n}", { n: trn(S.items.length, "{n} vidéo", "{n} vidéos", { n: num(S.items.length) }) })
        : shown !== S.items.length && S.tab === "library"
          ? trn(shown, "{n} vidéo sur {t}", "{n} vidéos sur {t}", { n: num(shown), t: num(S.items.length) })
          : trn(shown, "{n} vidéo", "{n} vidéos", { n: num(shown) });
    }
  }

  /* ── actions ─── */
  function find(fp) { return S.items.find(x => x.file_path === fp); }
  function play(v, fromStart) {
    const start = !fromStart && v.position > 0 ? v.position : 0;
    Player.open(v.file_path, title(v), start);
    // Au retour (lecteur refermé) : la position, le « vu » et les rangées sont relus.
    clearInterval(S.watchT);
    let opened = false, n = 0;
    S.watchT = setInterval(() => {
      n++;
      const open = !!(Player.activity && Player.activity());
      if (open) { opened = true; return; }
      if (opened) {
        clearInterval(S.watchT);
        setTimeout(() => { if (App.view === "other") load(true).then(render).catch(() => {}); }, 700);
        return;
      }
      if (n > 14) clearInterval(S.watchT);          // le lecteur ne s'est pas ouvert
    }, 1500);
  }
  async function setWatched(fps, watched) {
    try { await API.post("/api/other/watched", { paths: fps, watched }); }
    catch (_) { if (typeof toast === "function") toast(tr("Impossible de modifier cet état"), "error"); return; }
    await load(true).catch(() => {});
    render();
    if (typeof toast === "function") toast(watched ? tr("Marquée comme vue") : tr("Marquée comme non vue"), "ok");
  }
  async function clearResume(fp) {
    try { await API.post("/api/other/resume-clear", { path: fp }); } catch (_) { return; }
    await load(true).catch(() => {}); render();
    if (typeof toast === "function") toast(tr("Retirée de Reprendre"), "ok");
  }
  function closeMenu() { const m = document.querySelector(".ot-menu"); if (m) m.remove(); }
  function openMenu(btn) {
    closeMenu();
    const cardEl = btn.closest(".yt-card"), v = cardEl && find(cardEl.dataset.fp);
    if (!v) return;
    const items = [
      v.position > 0 ? ["resume", tr("Reprendre à {t}", { t: fmtDur(v.position) })] : null,
      ["play", v.position > 0 ? tr("Recommencer depuis le début") : tr("Lire")],
      v.seen ? ["unseen", tr("Marquer comme non vue")] : ["seen", tr("Marquer comme vue")],
      v.position > 0 ? ["clear", tr("Retirer de Reprendre")] : null,
    ].filter(Boolean);
    const menu = document.createElement("div");
    menu.className = "ot-menu"; menu.setAttribute("role", "menu");
    menu.innerHTML = items.map(([k, l]) => `<button type="button" role="menuitem" data-ot-act="${k}">${esc(l)}</button>`).join("");
    document.body.appendChild(menu);
    const r = btn.getBoundingClientRect();
    menu.style.top = Math.min(innerHeight - menu.offsetHeight - 8, r.bottom + 4) + "px";
    menu.style.left = Math.max(8, Math.min(innerWidth - menu.offsetWidth - 8, r.right - menu.offsetWidth)) + "px";
    menu.addEventListener("click", e => {
      const b = e.target.closest("[data-ot-act]"); if (!b) return;
      closeMenu();
      const act = b.dataset.otAct;
      if (act === "resume") play(v, false); else if (act === "play") play(v, true);
      else if (act === "seen") setWatched([v.file_path], true); else if (act === "unseen") setWatched([v.file_path], false);
      else if (act === "clear") clearResume(v.file_path);
    });
    setTimeout(() => document.addEventListener("click", closeMenu, { once: true }), 0);
    (menu.querySelector("button") || {}).focus && menu.querySelector("button").focus();
  }

  function bind() {
    if (S.bound) return;
    S.bound = true;
    const root = $("view-other"); if (!root) return;
    const search = $("ot-search"), sort = $("ot-sort");
    let t = 0;
    if (search) search.addEventListener("input", () => { clearTimeout(t); t = setTimeout(() => { S.q = search.value.trim(); S.shown = PAGE; if (S.tab === "home" && S.q) S.tab = "library"; render(); }, 120); });
    if (sort) sort.addEventListener("change", () => { S.sort = sort.value; S.shown = PAGE; render(); });
    document.addEventListener("keydown", e => { if (e.key === "Escape") closeMenu(); });
    root.addEventListener("click", e => {
      const tabBtn = e.target.closest("[data-ot-tab]");
      if (tabBtn) { S.tab = tabBtn.dataset.otTab; S.shown = PAGE; if (S.tab === "seen") S.sort = "seenat"; else if (S.sort === "seenat") S.sort = "recent"; render(); return; }
      const go = e.target.closest("[data-ot-go]");
      if (go) { S.tab = go.dataset.otGo; S.sort = S.tab === "seen" ? "seenat" : S.sort; S.shown = PAGE; render(); window.scrollTo({ top: 0, behavior: "smooth" }); return; }
      const st = e.target.closest("[data-ot-status]");
      if (st) { S.status = st.dataset.otStatus; S.shown = PAGE; render(); return; }
      const du = e.target.closest("[data-ot-dur]");
      if (du) { S.dur = du.dataset.otDur; S.shown = PAGE; render(); return; }
      if (e.target.closest(".ot-more")) { S.shown += PAGE; render(); return; }
      const more = e.target.closest("[data-ot-more]");
      if (more) { e.stopPropagation(); openMenu(more); return; }
      const cardEl = e.target.closest(".yt-card-btn");
      if (cardEl) { const v = find(cardEl.closest(".yt-card").dataset.fp); if (v) play(v, false); }
    });
    const rnd = $("ot-random");
    if (rnd) rnd.addEventListener("click", () => {
      const pool = S.items.filter(v => !v.seen && !(v.position > 0));
      const list = pool.length ? pool : S.items;
      if (list.length) play(list[Math.floor(Math.random() * list.length)], true);
    });
  }

  function onView() {
    bind();
    const home = $("ot-home");
    if (home && !S.loaded) home.innerHTML = typeof cvsSkeleton === "function" ? cvsSkeleton("wide", 6) : "";
    S.discover = null;
    load(true).then(render).catch(e => {
      if (home) { home.hidden = false; home.innerHTML = `<p class="ot-empty">${tr("La bibliothèque n'a pas pu être chargée ({error}).", { error: esc(e && e.message || e) })}</p>`; }
    });
  }

  /* ── Admin : Paramètres → Comptes et accès ───────────────────────────────────────────────────── */
  function initials(name) { return String(name || "?").trim().split(/\s+/).slice(0, 2).map(w => w[0] || "").join("").toUpperCase() || "?"; }

  function renderAdmin(host, data) {
    const libs = data.libraries || [];
    host.innerHTML = (data.users || []).map(u => `
      <div class="acc-user" data-uid="${u.id}">
        <div class="acc-user__head">
          <span class="acc-avatar" style="background:${esc(u.avatar_color || "#64c8ff")}" aria-hidden="true">${esc(initials(u.display_name || u.username))}</span>
          <span class="acc-user__who"><strong>${esc(u.display_name || u.username)}</strong><small>${esc(u.username)}${u.is_admin ? " · " + tr("administrateur") : ""}</small></span>
        </div>
        <div class="acc-libs" role="group" aria-label="${esc(tr("Bibliothèques de {name}", { name: u.display_name || u.username }))}">
          ${libs.map(l => `<label class="acc-lib${l.private ? " is-private" : ""}">
            <span class="acc-lib__name">${esc(l.label)}${l.private ? ` <small>${tr("privée")}</small>` : ""}</span>
            <input type="checkbox" role="switch" class="cv-switch" data-uid="${u.id}" data-lib="${esc(l.id)}"
              ${u.access && u.access[l.id] ? "checked" : ""} ${u.is_admin ? "disabled" : ""}
              aria-label="${esc(tr("{library} pour {name}", { library: l.label, name: u.display_name || u.username }))}" />
          </label>`).join("")}
        </div>
      </div>`).join("") || `<p class="ot-empty">${tr("Aucun compte.")}</p>`;
  }

  async function loadAdminPanel() {
    const host = $("adm-access");
    if (!host) return;
    if (!host.dataset.bound) {
      host.dataset.bound = "1";
      host.addEventListener("change", async e => {
        const el = e.target.closest("input[data-lib]");
        if (!el) return;
        const want = el.checked;
        el.disabled = true;
        try {
          const r = await API.post("/api/admin/library-access", { user_id: +el.dataset.uid, library: el.dataset.lib, allowed: want });
          if (r && r.error) throw new Error(r.reason || r.error);
          if (typeof toast === "function") toast(want ? tr("Accès accordé") : tr("Accès retiré"), "ok");
        } catch (err) {
          el.checked = !want;
          if (typeof toast === "function") toast(tr("Impossible de modifier cet accès"), "error");
        } finally { el.disabled = false; }
      });
    }
    if (!host.childElementCount) host.innerHTML = typeof cvsSkeleton === "function" ? cvsSkeleton("list", 4) : "";
    try { renderAdmin(host, await API.get("/api/admin/library-access")); }
    catch (_) { host.innerHTML = `<p class="ot-empty">${tr("Les comptes n'ont pas pu être chargés.")}</p>`; }
  }

  window.CvLibraries = { apply, denied, onView, isPrivate, label, loadAdminPanel, allowed };
  document.addEventListener("cv:auth-changed", () => {
    if (session.token !== sessionToken()) { session = { token: sessionToken() }; window.CvPersonalLibraries?.reset(); }
    apply();
    refresh();
  });
  document.addEventListener("visibilitychange", refresh);
  window.addEventListener("focus", refresh);
  setInterval(refresh, 30000);
})();
