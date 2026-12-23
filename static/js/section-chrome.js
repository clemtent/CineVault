/* Shared section chrome: existing controls and IDs keep their behavior. */
(function () {
  "use strict";
  const icon = path => '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + path + '</svg>';
  const icons = {
    film: icon('<rect x="3" y="3" width="18" height="18" rx="3"/><path d="M7 3v18M17 3v18M3 8h4M3 16h4M17 8h4M17 16h4"/>'),
    series: icon('<rect x="3" y="5" width="18" height="14" rx="3"/><path d="m9 2 3 3 3-3M9 22h6"/><path d="m10 9 5 3-5 3z"/>'),
    tv: icon('<rect x="3" y="5" width="18" height="14" rx="3"/><path d="m8 2 4 3 4-3M9 22h6"/>'),
    live: icon('<circle cx="12" cy="12" r="2"/><path d="M7.8 7.8a6 6 0 0 0 0 8.4M16.2 7.8a6 6 0 0 1 0 8.4M4.9 4.9a10 10 0 0 0 0 14.2M19.1 4.9a10 10 0 0 1 0 14.2"/>'),
    clips: icon('<rect x="3" y="5" width="18" height="14" rx="3"/><path d="m10 9 5 3-5 3zM7 2h10"/>'),
    music: icon('<path d="M9 18V5l12-2v13M9 8l12-2"/><ellipse cx="6" cy="18" rx="3" ry="3"/><ellipse cx="18" cy="16" rx="3" ry="3"/>'),
    heart: icon('<path d="M20.8 4.6a5.5 5.5 0 0 0-7.8 0L12 5.7l-1.1-1.1a5.5 5.5 0 0 0-7.8 7.8L12 21l8.8-8.6a5.5 5.5 0 0 0 0-7.8Z"/>'),
    layers: icon('<path d="m12 3 9 5-9 5-9-5zM3 12l9 5 9-5M3 17l9 5 9-5"/>'),
    grid: icon('<rect x="3" y="3" width="7" height="7" rx="2"/><rect x="14" y="3" width="7" height="7" rx="2"/><rect x="3" y="14" width="7" height="7" rx="2"/><rect x="14" y="14" width="7" height="7" rx="2"/>'),
    home: icon('<path d="m3 10 9-7 9 7v10H3zM9 20v-7h6v7"/>'),
    users: icon('<circle cx="9" cy="8" r="3"/><path d="M3 21v-2a6 6 0 0 1 12 0v2M17 5a3 3 0 0 1 0 6M21 21v-2a6 6 0 0 0-4-5"/>'),
    list: icon('<path d="M8 5h13M8 12h13M8 19h13M3 5h.01M3 12h.01M3 19h.01"/>'),
    send: icon('<path d="m22 2-7 20-4-9-9-4 20-7ZM11 13 22 2"/>'),
    settings: icon('<path d="M4 6h16M4 12h16M4 18h16"/><circle cx="8" cy="6" r="2"/><circle cx="16" cy="12" r="2"/><circle cx="10" cy="18" r="2"/>')
  };
  const sections = [
    ["movies", "film", "Films", "Des histoires pour toutes vos envies", "#movies-filter-bar"],
    ["series", "series", "Séries", "Votre prochain épisode vous attend", "#series-filter-bar"],
    ["sagas", "layers", "Sagas et univers", "Les grandes histoires, dans le bon ordre", null],
    ["canaltv", "tv", null, null, ".canaltv-modes"],
    ["livetv", "live", null, null, "#livetv-filters"],
    ["musicvideo", "clips", null, null, ".clp-bar"],
    ["favorites", "heart"], ["youtube", "clips"], ["radio", "live", null, null, "#radio-regions"],
    ["requests", "send"], ["suggestions", "list"], ["settings", "settings"], ["community", "users"]
  ];
  const wrappers = new Map();
  const catalogControllers = new Map();
  function wrapSection(entry) {
    const [name, kind, title, subtitle, barSelector] = entry;
    const view = document.getElementById("view-" + name);
    if (!view) return;
    let head = [...view.children].find(el => el.classList.contains("cv-page-head"));
    if (!head && !title) return;
    view.classList.add("cv-section-page");
    const nav = document.createElement("div");
    nav.className = "cv-section-nav cv-section-nav--" + name;
    if (!head) {
      head = document.createElement("header");
      head.className = "cv-page-head";
      const text = document.createElement("div"); text.className = "cv-page-head__text";
      const h = document.createElement("h1"); h.className = "cv-page-head__title"; h.textContent = title;
      const p = document.createElement("p"); p.className = "cv-page-head__sub"; p.textContent = subtitle;
      text.append(h, p); head.append(text);
      view.prepend(head);
    }
    view.insertBefore(nav, head);
    nav.append(head); head.classList.add("cv-section-nav__head");
    const badge = document.createElement("span");
    badge.className = "cv-section-nav__icon"; badge.setAttribute("aria-hidden", "true");
    badge.innerHTML = icons[kind] || icons.grid; head.prepend(badge);
    const bar = barSelector && view.querySelector(barSelector);
    if (bar) { bar.classList.add("cv-section-nav__bar"); nav.append(bar); }
    wrappers.set(name, nav);
  }
  function refresh(type) {
    const name = type === "movie" ? "movies" : type === "show" ? "series" : type;
    const nav = wrappers.get(name);
    if (!nav) return;
    if (name === "movies" || name === "series") {
      const list = typeof App !== "undefined" ? (name === "movies" ? App.movies : typeof _catSeries === "function" ? _catSeries() : App.series) : null;
      if (Array.isArray(list) && list.length) {
        const sub = nav.querySelector(".cv-page-head__sub");
        if (sub) sub.textContent = name === "movies"
          ? trn(list.length, "{n} film dans votre bibliothèque", "{n} films dans votre bibliothèque", {n: list.length.toLocaleString(cvI18n.loc("fr-FR"))})
          : trn(list.length, "{n} série dans votre bibliothèque", "{n} séries dans votre bibliothèque", {n: list.length.toLocaleString(cvI18n.loc("fr-FR"))});
      }
      const bar = nav.querySelector(".cvb");
      if (bar) bar.classList.add("cv-section-nav__bar");
      decorate(nav);
      const controller = catalogControllers.get(name);
      if (controller) controller.refresh();
    }
  }
  function decorate(root) {
    root.querySelectorAll("[data-cat], [data-vtab], [data-canal-mode]").forEach(button => {
      if (button.querySelector(".cv-section-tab-icon") || button.closest(".cvb")) return;
      const key = button.dataset.cat || button.dataset.vtab || button.dataset.canalMode;
      const choices = {home:"home",browse:"grid",all:"clips",artists:"users",playlists:"list",requests:"send",sg:"list",list:"tv",guide:"list",trend:"film",sagas:"layers"};
      if (!choices[key]) return;
      const span = document.createElement("span");
      span.className = "cv-section-tab-icon"; span.setAttribute("aria-hidden","true");
      span.innerHTML = icons[choices[key]];
      button.prepend(span);
    });
  }
  sections.forEach(wrapSection);
  const music = document.querySelector("#view-music .music-top");
  if (music) {
    music.parentElement.classList.add("cv-section-page");
    music.classList.add("cv-section-nav", "cv-section-nav--music");
    music.querySelector(".music-top-heading").classList.add("cv-section-nav__head");
    music.querySelector(".music-tabs").classList.add("cv-section-nav__bar");
    wrappers.set("music", music);
  }
  wrappers.forEach((nav, name) => { decorate(nav); refresh(name); });
  // La barre de section reste utilisable quand elle remplace la navigation générale.
  ["movies", "series", "music"].forEach(name => {
    const nav = wrappers.get(name); if (!nav || nav.querySelector(".cv-section-search")) return;
    const label = name === "movies" ? "Rechercher un film" : name === "series" ? "Rechercher une série" : "Rechercher dans la musique";
    const button = document.createElement("button"); button.type = "button"; button.className = "cv-section-search";
    button.setAttribute("aria-label",label); button.title = label; button.setAttribute("aria-controls","search-overlay");
    button.dataset.focusId = "section-search-" + name;
    button.innerHTML = icon('<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 4.5 4.5"/>');
    button.addEventListener("click",() => {
      if (typeof _openSearch !== "function") return;
      _openSearch({scope:name});
      // Laisser la barre générale sortir de son état inerte avant de focaliser son champ.
      requestAnimationFrame(() => requestAnimationFrame(() => {
        if (typeof _soIsOpen === "function" && !_soIsOpen()) return;
        const field = typeof _soField === "function" ? _soField() : document.getElementById("so-input");
        field?.focus({preventScroll:true});
      }));
    });
    nav.append(button);
  });
  const topbar = document.getElementById("topbar");
  function syncGlobalNavigation() {
    const docked = !!document.querySelector("#views-wrap > .view.active .cv-section-nav.is-docked");
    document.body.classList.toggle("cv-context-docked", docked);
    if (topbar) { topbar.inert = docked; if (docked) topbar.setAttribute("aria-hidden", "true"); else topbar.removeAttribute("aria-hidden"); }
  }
  function setupSectionDock(name) {
    const nav = wrappers.get(name); if (!nav) return;
    const view = nav.parentElement, desktop = matchMedia("(min-width: 720px)");
    const anchor = document.createElement("div");
    anchor.className = "cv-section-anchor"; anchor.setAttribute("aria-hidden", "true"); nav.before(anchor);
    const back = document.createElement("button"); back.type = "button";
    back.className = "cv-section-return"; back.innerHTML = icons.grid;
    back.setAttribute("aria-label", "Afficher la navigation générale"); back.title = "Navigation générale";
    nav.prepend(back);
    const sheen = document.createElement("span"), reflection = document.createElement("span");
    sheen.className = "cv-section-liquid-sheen"; sheen.setAttribute("aria-hidden", "true"); sheen.append(reflection); nav.append(sheen);
    let docked = false, frame = 0, animations = [], suppressedAt = null;
    const clearMotion = () => { animations.forEach(a => a.cancel()); animations = []; };
    function animateDock(before, groups, headerStart, collapsed) {
      const after = nav.getBoundingClientRect();
      const targets = groups.map(g => ({...g, after:g.element.getBoundingClientRect(), frames:[]}));
      const frames=[];
      for (let i=0;i<=32;i++) {
        const u=i/32,e=Math.exp(-7.8*u),raw=1-e*(Math.cos(8*u)+.975*Math.sin(8*u));
        const p=i===32?1:Math.max(0,Math.min(1.025,raw)),pulse=Math.sin(Math.PI*u)*Math.exp(-2*u);
        const tx=(before.left-after.left)*(1-p),ty=(before.top-after.top)*(1-p);
        const sx=(before.width/after.width+(1-before.width/after.width)*p)*(1+.018*pulse);
        const sy=(before.height/after.height+(1-before.height/after.height)*p)*(1-.045*pulse);
        frames.push({transform:`translate(${tx}px,${ty}px) scale(${sx},${sy})`,offset:u});
        // Counter-scale live controls: the glass flows while labels stay crisp.
        targets.forEach(g => {
          const x=g.rect.left+(g.after.left-g.rect.left)*p,y=g.rect.top+(g.after.top-g.rect.top)*p;
          const localX=g.after.left-after.left,localY=g.after.top-after.top;
          g.frames.push({transform:`translate(${(x-after.left-tx)/sx-localX}px,${(y-after.top-ty)/sy-localY}px) scale(${1/sx},${1/sy})`,offset:u});
        });
      }
      const options={duration:680,easing:"linear"};
      animations.push(nav.animate(frames,options));
      targets.forEach(g => animations.push(g.element.animate(g.frames,options)));
      animations.push(reflection.animate([{opacity:0,transform:"translateX(-90%)"},{opacity:.85,transform:"translateX(0)",offset:.45},{opacity:0,transform:"translateX(90%)"}],options));
      if (topbar) animations.push(topbar.animate(collapsed ? [
        {opacity:headerStart.opacity,transform:headerStart.transform},
        {opacity:0,transform:"translateY(-10px) scale(.985,.94)"}
      ] : [
        {opacity:headerStart.opacity,transform:"translateY(10px) scale(.985,.94)"},
        {opacity:1,transform:"translateY(0) scale(1)"}
      ],{duration:collapsed?420:620,easing:"cubic-bezier(.2,.75,.2,1)"}));
      const head=nav.querySelector('.cv-section-nav__head');
      if(!collapsed&&head)animations.push(head.animate([{opacity:0},{opacity:1}],{duration:360,delay:160,easing:'ease-out'}));
    }
    const reduced = () => document.documentElement.matches(".perf,.cv-reduce-motion") || document.body.classList.contains("no-animations") ||
      (matchMedia("(prefers-reduced-motion: reduce)").matches && document.querySelector('.cv-topnav')?.dataset.motion !== 'liquid');
    function sync() {
      frame = 0;
      const active = view.classList.contains("active"), top = view.scrollTop;
      if (!active) suppressedAt = null;
      if (suppressedAt !== null && Math.abs(top - suppressedAt) > 96) suppressedAt = null;
      const enabled = desktop.matches && active && !document.documentElement.classList.contains("tv") &&
        !document.querySelector(".cv-navigation-island") &&
        !view.classList.contains("music-detail-open") && !document.body.matches(".cv-modal-open,.cv-search-open,.cv-actor-open");
      const next = enabled && suppressedAt === null && top > 64 && anchor.getBoundingClientRect().top < (docked ? 112 : 88);
      if (next === docked) { if (reduced()) clearMotion(); return; }
      const before = nav.getBoundingClientRect();
      const groups=[...nav.querySelectorAll('.cvb,.music-tabs')]
        .map(element => ({element,rect:element.getBoundingClientRect()}));
      const headerStyle=topbar&&getComputedStyle(topbar);
      const headerStart={opacity:headerStyle?.opacity||'0',transform:headerStyle?.transform||'none'};
      clearMotion();
      if (next) anchor.style.height = (nav.offsetHeight + (parseFloat(getComputedStyle(nav).marginBottom) || 0)) + "px";
      nav.classList.toggle("is-docked", next);
      if (!next) anchor.style.removeProperty("height");
      docked = next;
      syncGlobalNavigation();
      if (enabled && !reduced()) {
        animateDock(before, groups, headerStart, next);
      }
      // Switching positioning must never advance the page or change its scroll.
      view.scrollTop = top;
    }
    function schedule() { if (!frame) frame = requestAnimationFrame(sync); }
    back.addEventListener("click", () => {
      suppressedAt = view.scrollTop; schedule();
      requestAnimationFrame(() => requestAnimationFrame(() => {
        const current = topbar?.querySelector('.cv-topnav__link[aria-current="page"]');
        current?.focus({preventScroll:true});
      }));
    });
    view.addEventListener("scroll", schedule, {passive:true});
    // A running FLIP contains the old viewport's geometry; let responsive CSS
    // take over immediately rather than carrying that offset into the new size.
    window.addEventListener("resize", () => { clearMotion(); schedule(); }, {passive:true});
    const observer = new MutationObserver(schedule);
    observer.observe(view, {attributes:true, attributeFilter:["class"]});
    observer.observe(document.documentElement, {attributes:true, attributeFilter:["class"]});
    observer.observe(document.body, {attributes:true, attributeFilter:["class"]});
    document.fonts?.ready.then(schedule);
    catalogControllers.set(name, {refresh:schedule}); schedule();
  }
  ["movies", "series", "music"].forEach(setupSectionDock);
  // Catalogue controls are rebuilt after filters/data load; observe that small region only.
  ["movies", "series"].forEach(name => {
    const bar = document.getElementById(name + "-filter-bar");
    if (bar) new MutationObserver(() => {
      const nav = wrappers.get(name);
      if (nav) refresh(name);
    }).observe(bar, {childList:true});
  });
  window.CvSectionChrome = {refresh};
})();
