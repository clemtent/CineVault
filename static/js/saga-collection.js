/* Sagas et univers : une grande vedette avec la suite à regarder, les sagas commencées,
   puis des murs d'affiches filtrables et triables. Seule la vedette demande le détail de
   sa saga (mis en cache, réutilisé à l'ouverture). La TV garde sa grille. */
(function () {
  "use strict";
  const isTv = () => document.documentElement.classList.contains("tv");
  const image = (p, size) => p ? esc(API.imageUrl(p, size)) : "";
  const marks = { mcu: "marvel-studios.svg", starwars: "star-wars.svg" };
  const icon = (d, extra = "") => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" ${extra}>${d}</svg>`;
  const IC = {
    music: icon('<path d="M9 18V5l12-2v13M9 8l12-2"/><ellipse cx="5.5" cy="18.5" rx="3.5" ry="2.5"/><ellipse cx="17.5" cy="16.5" rx="3.5" ry="2.5"/>'),
    check: icon('<path d="M20 6L9 17l-5-5"/>'),
    play: icon('<path d="M7 4.8v14.4a1 1 0 0 0 1.5.86l11.3-7.2a1 1 0 0 0 0-1.72L8.5 3.94A1 1 0 0 0 7 4.8z" fill="currentColor" stroke="none"/>'),
    list: icon('<path d="M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01"/>'),
    left: icon('<path d="M15 6l-6 6 6 6"/>'),
    right: icon('<path d="M9 6l6 6-6 6"/>'),
    sort: icon('<path d="M7 4v16M7 20l-3-3M7 20l3-3M17 20V4M17 4l-3 3M17 4l3 3"/>'),
    search: icon('<circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3"/>'),
  };

  const SORT_KEY = "cv_uv_sort";
  const SORTS = { owned: "Les mieux fournies", name: "De A à Z", seen: "Les plus vues", size: "Les plus longues" };
  const KINDS = [["all", "Tout"], ["curated", "Grands univers"], ["collection", "Sagas"]];
  const STATUSES = [["all", "Toutes"], ["started", "En cours"], ["full", "Complètes"], ["part", "À compléter"]];
  let status = "all", sort = "owned", featured = 0, seq = 0, list = [];
  try { const s = localStorage.getItem(SORT_KEY); if (SORTS[s]) sort = s; } catch (_) {}

  const stat = u => { const c = u.counts || {}; return { total: +c.total || 0, lib: +c.in_library || 0, seen: +c.watched || 0, up: +c.upcoming || 0 }; };
  const isStarted = u => { const s = stat(u); return s.seen > 0 && s.seen < s.lib; };
  const isFull = u => { const s = stat(u); return s.total > 0 && s.lib >= s.total; };
  const SORTERS = {
    owned: null,   // l'ordre du serveur : ceux qu'on possède le plus d'abord
    name: (a, b) => a.name.localeCompare(b.name, cvI18n.loc("fr-FR")),
    seen: (a, b) => stat(b).seen - stat(a).seen,
    size: (a, b) => stat(b).total - stat(a).total,
  };
  const ratio = (n, total) => total ? Math.min(1, n / total).toFixed(3) : "0";
  const bar = s => `<span class="uv-tile__bar"><span style="--p:${ratio(s.lib, s.total)}"></span><i style="--p:${ratio(s.seen, s.total)}"></i></span>`;
  const countText = s => s.lib ? tr("{lib} sur {total} dans ta bibliothèque", { lib: s.lib, total: s.total }) : trn(s.total, "{n} titre au total", "{n} titres au total");
  const seenText = s => s.lib && s.seen >= s.lib ? tr("Tout vu") : s.seen ? trn(s.seen, "{n} vu", "{n} vus") : "";
  const nameHtml = u => marks[u.id]
    ? `<img class="uv-tile__mark" src="/static/assets/saga-marks/${marks[u.id]}" alt="" decoding="async"><span data-no-tr>${esc(u.name)}</span>`
    : `<span data-no-tr>${esc(u.name)}</span>`;

  /* ── Tuiles ───────────────────────────────────────────────────────────── */
  function tile(u, index, shape) {
    const s = stat(u);
    const src = shape === "poster" ? (image(u.poster_path, "w342") || image(u.backdrop_path, "w500"))
                                   : (image(u.backdrop_path, "w780") || image(u.poster_path, "w500"));
    const seen = seenText(s), soon = s.up ? tr("{n} à venir", { n: s.up }) : "";
    const pill = s.lib ? `<span class="uv-tile__pill cv-tnum${isFull(u) ? " is-full" : ""}">${isFull(u) ? IC.check : ""}${s.lib}/${s.total}</span>` : "";
    return `<article class="uv-card uv-tile uv-tile--${shape}${s.lib ? "" : " uv-tile--discover"}" role="listitem" data-uv="${esc(u.id)}" style="--i:${Math.min(index, 14)};${_catFallbackVars(u.name)}">
      <a class="uv-tile__link" href="#/saga/${encodeURIComponent(u.id)}" tabindex="${index === 0 ? 0 : -1}" aria-label="${esc([u.name, countText(s), seen, soon].filter(Boolean).join(", "))}">
        <span class="uv-tile__art" aria-hidden="true">
          ${src ? `<img class="uv-tile__img" src="${src}" alt="" loading="lazy" decoding="async">` : ""}
          <span class="uv-tile__shade"></span>${pill}
          <span class="uv-tile__name${marks[u.id] ? " has-mark" : ""}${shape === "poster" && src ? " is-hidden" : ""}">${nameHtml(u)}</span>
          ${s.lib ? bar(s) : ""}
        </span>
        <span class="uv-tile__info" aria-hidden="true">
          <span class="uv-tile__title" data-no-tr>${esc(u.name)}</span>
          <span class="uv-tile__meta cv-tnum">${esc([countText(s), seen || soon].filter(Boolean).join(" · "))}</span>
        </span>
      </a>
      <button type="button" class="uv-tile__music" data-uv-music="${esc(u.id)}" aria-haspopup="dialog" aria-controls="cv-saga-score" aria-label="${esc(tr("Bandes-son de {name} sur ton serveur", { name: u.name }))}" title="${esc(tr("Bandes originales"))}">${IC.music}</button>
    </article>`;
  }
  function section(id, title, items, shape) {
    if (!items.length) return "";
    return `<section class="uv-section uv-section--${id}" aria-labelledby="uv-s-${id}">
      <div class="uv-section__head"><h2 class="uv-section__title" id="uv-s-${id}">${tr(title)}</h2><span class="uv-section__count cv-tnum">${_catNum(items.length)}</span></div>
      <div class="uv-grid uv-grid--${shape}" role="list">${items.map((u, i) => tile(u, i, shape)).join("")}</div>
    </section>`;
  }

  /* ── La vedette ───────────────────────────────────────────────────────── */
  function featureList() {
    const owned = list.filter(u => stat(u).lib > 0);
    const started = owned.filter(isStarted).sort((a, b) => stat(b).seen - stat(a).seen);
    const rest = owned.filter(u => !isStarted(u))
      .sort((a, b) => (b.kind === "curated") - (a.kind === "curated") || stat(b).lib - stat(a).lib);
    const pool = [...started, ...rest];
    return (pool.length ? pool : list).filter(u => u.backdrop_path).slice(0, 6);
  }

  function renderFeature(page) {
    const host = page.querySelector(".uv-feature");
    const pool = featureList();
    if (!pool.length) { host.innerHTML = ""; host.hidden = true; return; }
    featured = ((featured % pool.length) + pool.length) % pool.length;
    const u = pool[featured], s = stat(u), ticket = ++seq;
    const kicker = isStarted(u) ? "Ta saga en cours" : u.kind === "curated" ? "Grand univers" : "Saga";
    host.hidden = false;
    host.style.cssText = _catFallbackVars(u.name, 20);
    host.dataset.uv = u.id;
    host.innerHTML = `
      <img class="uv-feature__img" src="${image(u.backdrop_path, "w1280")}" alt="" decoding="async">
      <div class="uv-feature__shade" aria-hidden="true"></div>
      <div class="uv-feature__body">
        <p class="uv-feature__kicker">${tr(kicker)}</p>
        <h2 class="uv-feature__title${marks[u.id] ? " has-mark" : ""}">${nameHtml(u)}</h2>
        <p class="uv-feature__meta cv-tnum">${esc([countText(s), seenText(s), s.up ? tr("{n} à venir", { n: s.up }) : ""].filter(Boolean).join("  ·  "))}</p>
        ${bar(s)}
        <p class="uv-feature__next">&nbsp;</p>
        <div class="uv-feature__actions">
          <button type="button" class="uv-feature__btn uv-feature__btn--play" data-feat="play" hidden></button>
          <button type="button" class="uv-feature__btn" data-feat="open">${IC.list}<span>${tr("Voir la saga")}</span></button>
          <button type="button" class="uv-feature__btn uv-feature__btn--icon" data-uv-music="${esc(u.id)}" aria-haspopup="dialog" aria-controls="cv-saga-score" aria-label="${esc(tr("Bandes-son de {name} sur ton serveur", { name: u.name }))}" title="${esc(tr("Bandes originales"))}">${IC.music}</button>
        </div>
      </div>
      <div class="uv-feature__strip" role="list" aria-label="${esc(tr("La suite de la saga"))}"></div>
      ${pool.length > 1 ? `<div class="uv-feature__pager">
        <button type="button" data-feat="prev" aria-label="${esc(tr("Saga précédente"))}">${IC.left}</button>
        ${pool.map((p, i) => `<button type="button" class="uv-feature__dot" data-feat="go" data-i="${i}" aria-label="${esc(p.name)}" aria-pressed="${i === featured}"></button>`).join("")}
        <button type="button" data-feat="next" aria-label="${esc(tr("Saga suivante"))}">${IC.right}</button>
      </div>` : ""}`;
    host.querySelector(".uv-feature__img").addEventListener("error", e => e.target.remove(), { once: true });
    host.querySelector(".uv-tile__mark")?.addEventListener("error", e => { e.target.parentElement.classList.remove("has-mark"); e.target.remove(); }, { once: true });
    host.onclick = e => {
      const b = e.target.closest("[data-feat]");
      if (!b) return;
      const act = b.dataset.feat;
      if (act === "open") openUniverse(u.id);
      else if (act === "play") _uvPlay(host._next);
      else if (act === "entry") { const x = host._entries?.[+b.dataset.i]; if (x) _uvOpenEntry(x); }
      else {
        featured = act === "go" ? +b.dataset.i : featured + (act === "next" ? 1 : -1);
        renderFeature(page);
        window.CvSagaSoundtracks?.mountList(host, list);
        const again = act === "go" ? host.querySelector(`[data-feat="go"][data-i="${featured}"]`) : host.querySelector(`[data-feat="${act}"]`);
        again?.focus({ preventScroll: true });
      }
    };
    fillFeature(host, u, ticket);
  }

  /* Le détail de la saga en vedette : « Ensuite », le bouton Lecture et les affiches de la suite. */
  async function fillFeature(host, u, ticket) {
    const key = u.id + "|release";
    let d = _uvCache.get(key);
    d = d && Date.now() - d.ts < 60000 ? d.data : null;
    if (!d) {
      try { d = await API.universe(u.id, "release"); _uvCache.set(key, { ts: Date.now(), data: d }); }
      catch (_) { return; }
    }
    if (ticket !== seq || !host.isConnected) return;
    const entries = (d.entries || []).filter(x => !x.upcoming);
    const next = _uvNext(d);
    host._next = next;
    const from = next ? Math.max(0, entries.findIndex(x => x.position === next.position)) : 0;
    host._entries = entries.slice(Math.min(from, Math.max(0, entries.length - 6))).slice(0, 6);
    const line = host.querySelector(".uv-feature__next");
    line.innerHTML = next ? `${tr("Ensuite : N° {pos}", { pos: next.position })} · <b data-no-tr>${esc(next.title)}</b>${next.year ? ` <span>(${esc(String(next.year))})</span>` : ""}` : "";
    const play = host.querySelector('[data-feat="play"]');
    if (next) {
      const started = stat(u).seen > 0 || (next.progress > 0.02 && !next.finished);
      play.innerHTML = `${IC.play}<span>${tr(started ? "Continuer" : "Commencer")}</span>`;
      play.hidden = false;
    }
    host.querySelector(".uv-feature__strip").innerHTML = host._entries.map((x, i) => `
      <button type="button" role="listitem" class="uv-feature__entry${x.in_library ? "" : " is-missing"}${next && x.position === next.position ? " is-next" : ""}" data-feat="entry" data-i="${i}" style="${_catFallbackVars(x.title || "")}" aria-label="${esc(tr("N° {pos} · {title}", { pos: x.position, title: x.title }))}" title="${esc(x.title || "")}">
        ${x.poster_path ? `<img src="${image(x.poster_path, "w185")}" alt="" loading="lazy" decoding="async">` : `<span data-no-tr>${esc(x.title || "")}</span>`}
        ${x.watched ? `<i aria-hidden="true">${IC.check}</i>` : ""}
      </button>`).join("");
  }

  /* ── La page ──────────────────────────────────────────────────────────── */
  function results(page) {
    const q = _norm(_uvQuery.trim());
    const filtering = !!q || status !== "all" || _uvKind !== "all";
    const pass = u => (!q || _norm(u.name).includes(q))
      && (_uvKind === "all" || (_uvKind === "curated") === (u.kind === "curated"))
      && (status === "all" || (status === "started" && isStarted(u)) || (status === "full" && isFull(u)) || (status === "part" && stat(u).lib > 0 && !isFull(u)));
    let items = list.filter(pass);
    if (SORTERS[sort]) items = [...items].sort(SORTERS[sort]);
    const owned = items.filter(u => stat(u).lib > 0), other = items.filter(u => !stat(u).lib);
    const started = filtering ? [] : list.filter(isStarted).sort((a, b) => stat(b).seen - stat(a).seen).slice(0, 12);

    page.querySelector(".uv-feature").hidden = filtering || !page.querySelector(".uv-feature").firstElementChild;
    page.querySelector(".uv-started").innerHTML = started.length > 1 ? section("started", "Tu as commencé", started, "wide") : "";
    const body = section("universes", "Grands univers", owned.filter(u => u.kind === "curated"), "wide")
      + section("mine", "Tes sagas", owned.filter(u => u.kind !== "curated"), "poster")
      + section("discover", "À découvrir", other, "poster");
    page.querySelector(".uv-results").innerHTML = body || `<div class="cat-empty"><div class="cat-empty__icon">${_CAT_IC.layers}</div>
      <h3 class="cat-empty__title">${q ? tr("Aucune saga pour « {q} »", { q: esc(_uvQuery) }) : status !== "all" || _uvKind !== "all" ? tr("Aucune saga ici pour l'instant") : tr("Aucune saga pour l'instant")}</h3>
      <p class="cat-empty__text">${q ? tr("Essaie un autre nom (Marvel, Star Wars, Harry Potter…).") : tr("Les sagas apparaissent dès que des films d'une même collection sont dans la bibliothèque.")}</p></div>`;

    page.querySelectorAll(".uv-grid").forEach(g => _uvBindCardGrid(g));
    page.querySelectorAll(".uv-tile__img, .uv-tile__mark").forEach(img => img.addEventListener("error", () => {
      const name = img.closest(".uv-tile__name");
      if (name) name.classList.remove("has-mark");
      else img.closest(".uv-tile__art")?.querySelector(".uv-tile__name")?.classList.remove("is-hidden");
      img.remove();
    }, { once: true }));
    window.CvSagaSoundtracks?.mountList(page, list);
  }

  function shell(root) {
    root.innerHTML = `<div class="uv-page uv-wall">
      <div class="cv-seg uv-kinds" role="tablist" aria-label="${esc(tr("Type de saga"))}">
        ${KINDS.map(([k, l]) => `<button type="button" class="cv-seg__item" role="tab" data-kind="${k}">${tr(l)}</button>`).join("")}
      </div>
      <section class="uv-feature" aria-roledescription="carousel" aria-label="${esc(tr("Sagas à la une"))}" hidden></section>
      <header class="uv-tools">
        <div class="uv-tools__title"><h1>${tr("Sagas et univers")}</h1><p class="cv-tnum"></p></div>
        <div class="uv-status" role="group" aria-label="${esc(tr("Afficher"))}">
          ${STATUSES.map(([k, l]) => `<button type="button" class="cv-chip" data-status="${k}">${tr(l)}</button>`).join("")}
        </div>
        <button type="button" class="uv-sort" aria-haspopup="menu" aria-expanded="false">${IC.sort}<span></span></button>
        <label class="uv-search cv-focus-field">${IC.search}<input type="search" class="uv-search__input" placeholder="${esc(tr("Chercher une saga…"))}" value="${esc(_uvQuery)}" aria-label="${esc(tr("Chercher une saga"))}" autocomplete="off"></label>
      </header>
      <div class="uv-started"></div>
      <div class="uv-results"></div>
    </div>`;
    const page = root.firstElementChild;
    page.querySelector(".uv-kinds").addEventListener("click", e => {
      const b = e.target.closest("[data-kind]");
      if (!b) return;
      _uvKind = b.dataset.kind;
      sync(page); results(page);
      document.getElementById("view-sagas")?.scrollTo({ top: 0 });
    });
    page.querySelector(".uv-status").addEventListener("click", e => {
      const b = e.target.closest("[data-status]");
      if (!b) return;
      status = b.dataset.status;
      sync(page); results(page);
    });
    page.querySelector(".uv-sort").addEventListener("click", e => {
      const items = Object.entries(SORTS).map(([k, l]) => ({ label: tr(l), checked: k === sort, k }));
      _catMenu(e.currentTarget, tr("Trier"), items, it => {
        sort = it.k;
        try { localStorage.setItem(SORT_KEY, sort); } catch (_) {}
        sync(page); results(page);
      });
    });
    let t = 0;
    page.querySelector(".uv-search__input").addEventListener("input", e => {
      clearTimeout(t);
      const value = e.target.value;
      t = setTimeout(() => { _uvQuery = value; results(page); }, 160);
    });
    return page;
  }

  function sync(page) {
    page.querySelectorAll("[data-kind]").forEach(b => {
      const on = b.dataset.kind === _uvKind;
      b.setAttribute("aria-selected", String(on));
      b.tabIndex = on ? 0 : -1;
    });
    page.querySelectorAll("[data-status]").forEach(b => b.setAttribute("aria-pressed", String(b.dataset.status === status)));
    page.querySelector(".uv-sort span").textContent = tr(SORTS[sort]);
    const owned = list.filter(u => stat(u).lib > 0).length, going = list.filter(isStarted).length;
    page.querySelector(".uv-tools__title p").textContent =
      [trn(owned, "{n} saga chez toi", "{n} sagas chez toi"), going ? tr("{n} en cours", { n: going }) : ""].filter(Boolean).join(" · ");
  }

  function render(root, items) {
    list = items;
    let page = root.querySelector(":scope > .uv-wall");
    if (!page) page = shell(root);
    sync(page);
    renderFeature(page);
    results(page);
    window.CvTopTabs?.refresh();
  }

  function mountUniverse(root, d) {
    if (isTv()) return;
    const page = root.querySelector(".uv-universe");
    if (!page) return;
    page.classList.add("uv-cine");
    window.CvSagaSoundtracks?.enter(root, d);
    window.CvTopTabs?.refresh();
  }

  window.CvSagaCollection = Object.freeze({ render, mountUniverse });
})();
