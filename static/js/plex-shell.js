/* ═══════════════════════════════════════════════════════════════════════════
   Coque « médiathèque » (ordinateur ≥ 1200 px, hors TV / style Netflix) :
   • html.cv-plx           : posée quand le look plex-look.css s'applique ;
   • bouton « menu »       : cache / affiche la barre latérale (mémorisé) ;
   • onglets de section    : Films, Séries, Musique, Canal TV… une seule ligne,
     ils sont dans la barre du haut, à côté de la recherche.
   ═══════════════════════════════════════════════════════════════════════════ */
(() => {
  "use strict";
  const root = document.documentElement;
  const wide = matchMedia("(min-width: 1200px)");
  const RAIL_KEY = "cv_plx_rail_off";
  const TOPBAR = 64;
  const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches ||
    root.matches(".perf, .cv-reduce-motion") || document.body?.classList.contains("no-animations");

  function applies() {
    return wide.matches && !root.matches(".tv, .cv-rail-hidden, .cv-nx") && !!document.getElementById("views-wrap");
  }

  /* ── Barre latérale repliable ─────────────────────────────────────────── */
  let railButton = null;
  function railOff() { return root.classList.contains("cv-plx-rail-off"); }
  function syncRailButton() {
    if (!railButton) return;
    const off = railOff();
    railButton.setAttribute("aria-expanded", String(!off));
    railButton.setAttribute("aria-label", off ? "Afficher le menu" : "Masquer le menu");
    railButton.title = off ? "Afficher le menu" : "Masquer le menu";
  }
  /* Le contenu glisse avec le menu en FLIP : la mise en page change une seule fois, puis
     un transform (calculé par la carte graphique) rattrape l'écart — plus de saccade. */
  let railAnim = null;
  function setRail(off) {
    const main = document.getElementById("main");
    const animate = main && !reduced() && root.classList.contains("cv-plx") &&
      !document.body.classList.contains("cv-search-open");
    railAnim?.cancel();
    const before = animate ? main.getBoundingClientRect().left : 0;
    root.classList.toggle("cv-plx-rail-off", off);
    try { localStorage.setItem(RAIL_KEY, off ? "1" : "0"); } catch (_) {}
    syncRailButton();
    if (animate) {
      flag(root, "cv-tb-moving", true);             // les onglets (fixed) suivraient mal le transform
      const delta = before - main.getBoundingClientRect().left;
      if (Math.abs(delta) > 1) {
        railAnim = main.animate([{ transform: `translateX(${delta}px)` }, { transform: "none" }],
          { duration: 280, easing: "cubic-bezier(.2, .8, .2, 1)" });
        railAnim.onfinish = railAnim.oncancel = () => { railAnim = null; flag(root, "cv-tb-moving", false); schedule(); };
        return;
      }
    }
    flag(root, "cv-tb-moving", false);
    schedule();
  }
  function mountRailButton() {
    const left = document.querySelector("#topbar .topbar-left");
    if (!left || railButton) return;
    railButton = document.createElement("button");
    railButton.type = "button";
    railButton.className = "cv-plx-railbtn cv-topbar__btn";
    railButton.setAttribute("aria-controls", "sidebar");
    railButton.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="16" rx="3"/><path d="M9 4v16"/><path class="cv-plx-railbtn__chev" d="m15 10-2 2 2 2"/></svg>';
    railButton.addEventListener("click", () => setRail(!railOff()));
    left.prepend(railButton);
    syncRailButton();
  }
  try { if (localStorage.getItem(RAIL_KEY) === "1") root.classList.add("cv-plx-rail-off"); } catch (_) {}

  /* Recherche ouverte : son propre champ est masqué (celui du haut la pilote), le bouton
     Retour de la barre du haut la referme. */
  document.addEventListener("click", event => {
    if (!root.classList.contains("cv-plx") || !document.body.classList.contains("cv-search-open")) return;
    if (!event.target.closest("#hdr-back-btn")) return;
    if (typeof window._closeSearch !== "function") return;
    event.preventDefault();
    event.stopImmediatePropagation();
    window._closeSearch();
  }, true);

  /* ── Onglets de section dans la barre du haut ─────────────────────────────
     Une seule ligne. Les onglets gardent leur place dans le document (leur code
     reste le même) : ils sont posés par-dessus la barre du haut et la recherche
     leur fait de la place. Ce qui ne rentre pas passe dans « Plus ». */
  const BARS = {
    "view-movies": "#movies-filter-bar",
    "view-series": "#series-filter-bar",
    "view-sagas": "#movies-filter-bar, #series-filter-bar, .uv-kinds",   // barre Films / Séries, sinon les onglets des sagas
    "view-music": ".music-tabs",
    "view-canaltv": ".canaltv-modes",
    "view-livetv": ".livetv-modes",
    "view-musicvideo": ".clp-bar",
    "view-radio": "#radio-regions",
  };
  const GAP = 16, SEARCH_ROOM = 240, SEARCH_ICON = 44, MORE_ROOM = 96;
  let frame = 0, scrollFrame = 0, bar = null, more = null, over = [];
  // toggle(nom, état) ne réécrit pas l'attribut quand rien ne change : pas de boucle d'observation.
  const flag = (el, name, on) => el?.classList.toggle(name, on);
  const shown = el => el.getClientRects().length > 0;
  const barWatch = new MutationObserver(() => schedule());

  function off() {
    flag(root, "cv-tb", false);
    flag(root, "cv-tb-icon", false);
    if (more) more.hidden = true;
  }
  function undock() {
    barWatch.disconnect();
    if (bar) {
      flag(bar, "cv-tb-bar", false);
      bar.querySelectorAll(".cv-tb-over").forEach(el => flag(el, "cv-tb-over", false));
    }
    document.querySelectorAll(".cv-tb-host").forEach(el => flag(el, "cv-tb-host", false));
    over = [];
    bar = null;
  }
  function moreButton() {
    if (more) return more;
    more = document.createElement("button");
    more.type = "button";
    more.id = "cv-tb-more";
    more.hidden = true;
    more.setAttribute("aria-haspopup", "menu");
    more.setAttribute("aria-expanded", "false");
    more.addEventListener("click", () => {
      if (typeof _catMenu !== "function") return;
      const items = over.map(el => ({ label: el.textContent.trim(), el }));
      _catMenu(more, tr("Plus"), items, item => item.el.click());
    });
    document.body.appendChild(more);
    return more;
  }

  function layout() {
    const view = document.querySelector("#views-wrap > .view.active");
    const topbar = document.getElementById("topbar");
    const next = view && BARS[view.id] && topbar && applies() ? view.querySelector(BARS[view.id]) : null;
    if (next !== bar) {
      undock();
      bar = next;
      if (bar) barWatch.observe(bar, { childList: true, subtree: true, attributes: true, attributeFilter: ["hidden", "aria-selected", "aria-pressed"] });
    }
    if (!bar) { off(); return; }
    over.forEach(el => flag(el, "cv-tb-over", false));
    over = [];
    flag(bar, "cv-tb-bar", true);
    flag(bar.closest(".cv-section-nav") || view.querySelector(":scope > .cv-section-nav"), "cv-tb-host", true);
    // Testé avant d'allumer cv-tb : l'allumer puis l'éteindre relancerait l'observation sans fin.
    if (!shown(bar)) { off(); return; }                      // onglets masqués (fiche d'album…)
    flag(root, "cv-tb", true);

    const box = topbar.getBoundingClientRect();
    const left = [...topbar.querySelectorAll(".topbar-left > *")].filter(shown);
    const end = [...topbar.querySelectorAll(".topbar-right > :not(.topbar-center)")].filter(shown);
    const x = Math.round((left.length ? Math.max(...left.map(el => el.getBoundingClientRect().right)) : box.left + 24) + GAP);
    const limit = (end.length ? Math.min(...end.map(el => el.getBoundingClientRect().left)) : box.right - 24) - GAP;
    root.style.setProperty("--cv-tb-x", x + "px");
    root.style.setProperty("--cv-tb-h", topbar.offsetHeight + "px");

    const room = limit - x;
    let width = bar.getBoundingClientRect().width;
    const icon = width + GAP + SEARCH_ROOM > room;            // recherche réduite à sa loupe
    if (width + GAP + SEARCH_ICON > room) {
      // Les liens partent d'abord, puis les boutons ; « Accueil | Parcourir » et l'onglet choisi restent.
      const all = [...bar.querySelectorAll("button")].filter(el => shown(el) && !el.closest(".cvb-seg") && !el.matches('[aria-selected="true"], .active'));
      const links = all.filter(el => el.matches(".cvb-link"));
      const rest = all.filter(el => !el.matches(".cvb-link"));
      for (const el of [...links.reverse(), ...rest.reverse()]) {
        if (width + MORE_ROOM + GAP + SEARCH_ICON <= room) break;
        flag(el, "cv-tb-over", true);
        over.push(el);
        width = bar.getBoundingClientRect().width;
      }
      over.sort((a, b) => (a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING) ? -1 : 1);
    }
    let right = x + width;
    if (over.length) {
      const button = moreButton();
      const label = tr("Plus") + " ▾";
      if (button.textContent !== label) button.textContent = label;
      button.style.left = Math.round(right + 6) + "px";
      button.hidden = false;
      right += MORE_ROOM;
    } else if (more) more.hidden = true;
    const host = topbar.querySelector(".topbar-right");
    root.style.setProperty("--cv-tb-space", Math.max(0, Math.round(right + GAP - host.getBoundingClientRect().left)) + "px");
    flag(root, "cv-tb-icon", icon);
  }

  /* Fondus du menu quand sa liste dépasse (haut / bas). */
  function syncRailFades() {
    const list = document.querySelector("#sidebar .cv-rail__nav");
    if (!list) return;
    const more = list.scrollHeight - list.clientHeight > 2;
    list.toggleAttribute("data-fade-top", more && list.scrollTop > 2);
    list.toggleAttribute("data-fade-bottom", more && list.scrollTop + list.clientHeight < list.scrollHeight - 2);
  }

  function scrolled() {
    const view = document.querySelector("#views-wrap > .view.active");
    flag(root, "cv-plx-scrolled", !!view && view.scrollTop > 8);
  }

  function sync() {
    frame = 0;
    syncRailFades();
    if (railAnim) return;                          // on replace les onglets après le glissement
    const on = applies();
    flag(root, "cv-plx", on);
    if (on) mountRailButton();
    scrolled();
    layout();
  }

  function schedule() { if (!frame) frame = requestAnimationFrame(sync); }

  // Au défilement, rien à mesurer : seulement le fond de la barre et les fondus du menu.
  document.addEventListener("scroll", () => {
    if (!scrollFrame) scrollFrame = requestAnimationFrame(() => { scrollFrame = 0; scrolled(); syncRailFades(); });
  }, { capture: true, passive: true });
  window.addEventListener("resize", schedule, { passive: true });
  window.addEventListener("hashchange", schedule);
  wide.addEventListener?.("change", schedule);
  document.fonts?.ready.then(schedule);
  const watch = new MutationObserver(schedule);
  function observe() {
    watch.observe(root, { attributes: true, attributeFilter: ["class"] });
    if (document.body) watch.observe(document.body, { attributes: true, attributeFilter: ["class"] });
    const wrap = document.getElementById("views-wrap");
    // Seulement la classe des vues elles-mêmes (.active, .music-detail-open) : pas tout le sous-arbre.
    if (wrap) for (const view of wrap.children) watch.observe(view, { attributes: true, attributeFilter: ["class"] });
    // Le bouton Retour ou le logo apparaissent : les onglets se décalent.
    const left = document.querySelector("#topbar .topbar-left");
    if (left) watch.observe(left, { subtree: true, childList: true, attributes: true, attributeFilter: ["class", "hidden"] });
    schedule();
  }
  // Une page qui redessine ses onglets (Sagas) demande à les replacer.
  window.CvTopTabs = Object.freeze({ refresh: schedule });
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", observe, { once: true });
  else observe();
})();
