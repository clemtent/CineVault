/* Coffrets et frise : illustrations TMDB existantes, chargement à l'approche de
   l'écran, aucune requête par image ni animation permanente. */
(function () {
  "use strict";
  const covers = new Map(), pending = new Map(), queue = [];
  let running = 0, observer = null, generation = 0;
  const isTv = () => document.documentElement.classList.contains("tv");
  const reduced = () => document.documentElement.matches(".perf,.cv-reduce-motion") || document.body.classList.contains("no-animations") || matchMedia("(prefers-reduced-motion: reduce)").matches;
  const image = (p, size = "w342") => p ? esc(API.imageUrl(p, size)) : "";
  const hueOf = name => [...String(name)].reduce((h, c) => (h * 31 + c.codePointAt(0)) % 360, 83);
  const norm = value => String(value || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
  const themeOf = u => {
    const id = String(u.id);
    if ("wizarding middleearth pirates indy downton kaamelott got".split(" ").includes(id)) return "legend";
    if ("conjuring alienpredator evildead chucky twd dexter".split(" ").includes(id)) return "noir";
    if ("starwars startrek stargate tron matrix dune bladerunner".split(" ").includes(id)) return "cosmos";
    if ("toystory shrek despicable iceage httyd simpsons".split(" ").includes(id)) return "family";
    return "cinema";
  };
  const marks = { mcu: "marvel-studios.svg", starwars: "star-wars.svg" };
  const musicIcon = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 18V5l12-2v13M9 8l12-2"/><ellipse cx="5.5" cy="18.5" rx="3.5" ry="2.5"/><ellipse cx="17.5" cy="16.5" rx="3.5" ry="2.5"/></svg>';

  function card(u, index) {
    const c = u.counts || {}, total = +c.total || 0, lib = +c.in_library || 0, seen = +c.watched || 0;
    const art = image(u.poster_path, "w500"), backdrop = image(u.backdrop_path);
    return `<article class="uv-card uv-coffret" role="listitem" data-uv="${esc(u.id)}" data-saga-theme="${themeOf(u)}" style="--cv-saga-hue:${hueOf(u.name)}">
      <a class="uv-coffret__link" href="#/saga/${encodeURIComponent(u.id)}" tabindex="${index === 0 ? 0 : -1}" aria-keyshortcuts="Shift+ArrowLeft Shift+ArrowRight" aria-label="${esc(u.name)}, ${lib} sur ${total} disponibles, ${seen} vus, explorer la collection">
      <span class="uv-coffret__scene" aria-hidden="true">
        <span class="uv-coffret__deck"></span>
        <span class="uv-coffret__sleeves">${[0, 1, 2, 3, 4, 5].map(i => `<span class="uv-coffret__sleeve" data-sleeve="${i}" style="--sleeve:${i}"></span>`).join("")}</span>
        <span class="uv-coffret__box">
          <span class="uv-coffret__spine"><span>${esc(u.name)}</span><small>CINÉVAULT</small></span>
          <span class="uv-coffret__top"></span>
          <span class="uv-coffret__front">${art ? `<img src="${art}" alt="" loading="lazy" decoding="async">` : `<span class="uv-coffret__fallback">${esc(u.name)}</span>`}<span class="uv-coffret__seal">${u.kind === "curated" ? "ÉDITION UNIVERS" : "COLLECTION"}</span></span>
        </span>
        <span class="uv-coffret__explore">Explorer ${_CAT_IC.chev || "›"}</span>
        <span class="uv-coffret__contact"></span><span class="uv-coffret__shelf"><span></span></span><span class="uv-coffret__film-name"></span>
      </span></a>
      <div class="uv-coffret__caption">${backdrop ? `<img class="uv-coffret__caption-art" src="${backdrop}" alt="" loading="lazy" decoding="async">` : ""}<span class="uv-coffret__caption-head"><span class="uv-coffret__category">${u.kind === "curated" ? "Grand univers" : "Coffret de collection"}</span><span class="uv-coffret__index" aria-hidden="true">${String(index + 1).padStart(2, "0")}</span></span>
        <span class="uv-coffret__title-row"><a class="uv-coffret__brand" href="#/saga/${encodeURIComponent(u.id)}" tabindex="-1" aria-label="${esc(u.name)}"><img class="cv-card__boxlogo uv-coffret__logo${marks[u.id] ? " is-monochrome" : ""}" ${marks[u.id] ? `src="/static/assets/saga-marks/${marks[u.id]}"` : ""} alt="" decoding="async"><span class="uv-coffret__name">${esc(u.name)}</span></a><button class="uv-coffret__music" type="button" data-uv-music="${esc(u.id)}" aria-haspopup="dialog" aria-controls="cv-saga-score" aria-label="Bandes-son de ${esc(u.name)} sur ton serveur" title="Bandes-son sur ton serveur">${musicIcon}</button></span>
        <span class="uv-coffret__meta"><strong>${lib}<span> / ${total}</span></strong> titre${lib > 1 ? "s" : ""} disponible${lib > 1 ? "s" : ""}${c.upcoming ? `<span class="uv-coffret__upcoming">${c.upcoming} à venir</span>` : ""}</span>
        <span class="uv-coffret__progress" aria-hidden="true"><span style="--p:${total ? Math.min(1, seen / total) : 0}"></span></span>
        <span class="uv-coffret__caption-foot"><span class="uv-coffret__watched">${seen ? `${seen} titre${seen > 1 ? "s" : ""} vu${seen > 1 ? "s" : ""}` : "À découvrir"}</span><span class="uv-coffret__open" aria-hidden="true">Explorer <span>↗</span></span></span>
      </div>
    </article>`;
  }

  function applyTint(img, target) {
    const read = () => {
      if (!img.naturalWidth || !target.isConnected || target.dataset.tintReady) return;
      try {
        const canvas = document.createElement("canvas"); canvas.width = canvas.height = 16;
        const ctx = canvas.getContext("2d", { willReadFrequently: true });
        ctx.drawImage(img, 0, 0, 16, 16);
        const pixels = ctx.getImageData(0, 0, 16, 16).data, bins = Array.from({ length: 24 }, () => 0);
        for (let i = 0; i < pixels.length; i += 4) {
          const r = pixels[i] / 255, g = pixels[i + 1] / 255, b = pixels[i + 2] / 255;
          const high = Math.max(r, g, b), low = Math.min(r, g, b), d = high - low;
          if (d < .12 || high < .2 || high > .97) continue;
          let h = high === r ? ((g - b) / d + 6) % 6 : high === g ? (b - r) / d + 2 : (r - g) / d + 4;
          bins[Math.floor(h * 4) % 24] += d * (1 - Math.abs(high - .6));
        }
        const best = Math.max(...bins);
        if (best > 0) target.style.setProperty("--cv-saga-hue", String(bins.indexOf(best) * 15 + 7));
        target.dataset.tintReady = "true";
      } catch (_) { /* Un hébergeur sans CORS garde la teinte déterministe du titre. */ }
    };
    if (img.complete) read(); else img.addEventListener("load", read, { once: true });
  }

  function entriesFor(u) {
    if (covers.has(u.id)) return Promise.resolve(covers.get(u.id));
    if (pending.has(u.id)) return pending.get(u.id);
    const task = new Promise(resolve => { queue.push({ u, resolve }); pump(); });
    pending.set(u.id, task);
    return task;
  }
  async function pump() {
    if (running >= 3 || !queue.length) return;
    const { u, resolve } = queue.shift(); running++;
    try {
      const key = u.id + "|release", cached = typeof _uvCache !== "undefined" && _uvCache.get(key);
      const d = cached && Date.now() - cached.ts < 60000 ? cached.data : await API.universe(u.id, "release");
      if (!cached && typeof _uvCache !== "undefined") _uvCache.set(key, { ts: Date.now(), data: d });
      const used = new Set(), list = (d.entries || []).filter(e => e.poster_path && !used.has(e.poster_path) && used.add(e.poster_path))
        .slice(0, 8).map(e => ({ title: e.title, poster_path: e.poster_path, tmdb_id: e.tmdb_id, media_type: e.media_type, logo_path: e.logo_path || "" }));
      covers.set(u.id, list); resolve(list);
    } catch (_) { resolve([]); }
    finally { pending.delete(u.id); running--; pump(); }
  }

  function mountList(root, list) {
    window.CvSagaDossier?.leave();
    if (isTv()) return;
    root.classList.add("cv-saga-collection");
    const token = ++generation, byId = new Map(list.map(u => [String(u.id), u]));
    observer?.disconnect();
    const load = node => {
      if (!node.isConnected || token !== generation) return;
      node.classList.add("is-revealed");
      const u = byId.get(node.dataset.uv); if (!u) return;
      const img = node.querySelector(".uv-coffret__front img"); if (img) applyTint(img, node);
      const brand = node.querySelector(".uv-coffret__brand"), logo = brand?.querySelector("img");
      if (logo?.getAttribute("src")) {
        const ok = () => { if (logo.naturalWidth) brand.classList.add("has-logo"); };
        logo.addEventListener("load", ok, { once: true }); logo.addEventListener("error", () => brand.classList.remove("has-logo"), { once: true }); if (logo.complete) ok();
      }
      const fill = entries => {
        if (!node.isConnected || token !== generation) return;
        const jackets=entries.filter(entry=>entry.poster_path!==u.poster_path).slice(0,6);
        node.querySelector(".uv-coffret__box").dataset.filmTitle=u.name;
        node.querySelectorAll("[data-sleeve]").forEach((slot, i) => {
          const entry = jackets[i];
          if (!entry) { slot.hidden = true; return; }
          slot.dataset.filmTitle=entry.title||u.name;
          slot.innerHTML = `<span class="uv-coffret__sleeve-front"><img class="uv-coffret__sleeve-art" src="${image(entry.poster_path, "w500")}" alt="" loading="lazy" decoding="async"></span><span class="uv-coffret__sleeve-top"></span><span class="uv-coffret__sleeve-edge"><span>${esc(entry.title || "")}</span></span>`;
          slot.querySelector(".uv-coffret__sleeve-art").addEventListener("error", e => { e.target.remove(); slot.classList.add("is-art-missing"); }, { once: true });
        });
        // Un vrai logo-titre uniquement quand il désigne bien cette franchise.
        // Les univers regroupant plusieurs franchises gardent leur propre nom.
        const brandNames = { wizarding: "Harry Potter", middleearth: "Seigneur des anneaux", spiderman_sony: "Spider-Man", spiderverse: "Spider-Man" };
        const name = norm(brandNames[u.id] || u.name.replace(/\([^)]*\)/g, "")).replace(/\b(collection|saga|univers|universe)\b/g, "").trim();
        const seed = entries.find(e => name.length >= 4 && (norm(e.title).includes(name) || name.includes(norm(e.title))));
        if (!marks[u.id] && seed?.tmdb_id && typeof _cvLogoFor === "function") _cvLogoFor(brand, (seed.media_type === "tv" ? "tv:" : "movie:") + seed.tmdb_id, seed.logo_path);
      };
      if(covers.has(u.id))fill(covers.get(u.id));else entriesFor(u).then(fill);
    };
    const cards = root.querySelectorAll(".uv-coffret");
    cards.forEach(node=>{
      const scene=node.querySelector(".uv-coffret__scene"),label=node.querySelector(".uv-coffret__film-name");
      let selected=null;
      const select=caseNode=>{
        if(selected===caseNode)return;
        selected?.classList.remove("is-pulled");selected=caseNode;selected?.classList.add("is-pulled");
        label.textContent=selected?.dataset.filmTitle||"";
      };
      // Zones fixes : la jaquette sortie ne modifie pas la cible sous la souris.
      scene.addEventListener("pointermove",event=>{
        if(event.pointerType!=="mouse")return;
        const box=scene.getBoundingClientRect(),x=(event.clientX-box.left)/box.width,y=(event.clientY-box.top)/box.height;
        if(x<.05||x>.98||y<.12||y>.85){select(null);return;}
        const sleeves=[...scene.querySelectorAll("[data-sleeve]:not([hidden])")];
        select(x<=.42?scene.querySelector(".uv-coffret__box"):sleeves[Math.min(sleeves.length-1,Math.max(0,Math.ceil((x-.60)/.075)))]||scene.querySelector(".uv-coffret__box"));
      },{passive:true});
      scene.addEventListener("pointerleave",()=>select(null));
      node.querySelector(".uv-coffret__link").addEventListener("keydown",event=>{
        if(!event.shiftKey||!["ArrowLeft","ArrowRight"].includes(event.key))return;
        const cases=[scene.querySelector(".uv-coffret__box"),...scene.querySelectorAll("[data-sleeve]:not([hidden])")];
        event.preventDefault();event.stopPropagation();select(cases[Math.max(0,Math.min(cases.length-1,cases.indexOf(selected)+(event.key==="ArrowRight"?1:-1)))]);
      });
      node.addEventListener("focusout",event=>{if(!node.contains(event.relatedTarget))select(null);});
    });
    if (typeof IntersectionObserver === "function") {
      observer = new IntersectionObserver(records => records.forEach(r => { if (r.isIntersecting) { observer.unobserve(r.target); load(r.target); } }),
        { root: root.closest(".view"), rootMargin: "160px" });
      cards.forEach(node => {if(covers.has(node.dataset.uv))load(node);else observer.observe(node);});
    } else cards.forEach(load);
    root.querySelectorAll(".uv-coffret img:not(.uv-coffret__logo)").forEach(img => img.addEventListener("error", () => img.remove(), { once: true }));
    window.CvSagaSoundtracks?.mountList(root, list);
  }

  function mountUniverse(root, d) {
    if (isTv()) return;
    observer?.disconnect(); generation++;
    root.classList.add("cv-saga-collection");
    if (window.CvSagaDossier) { window.CvSagaDossier.mount(root,d,{hue:hueOf(d.name),theme:themeOf(d),tint:applyTint,reduced}); return; }
    const page = root.querySelector(".uv-universe");
    page.style.setProperty("--cv-saga-hue", String(hueOf(d.name)));
    page.dataset.sagaTheme = themeOf(d);
    const img = page.querySelector(".uv-hero__img"); if (img) applyTint(img, page);
    const byPos = new Map((d.entries || []).map(e => [String(e.position), e]));
    root.querySelectorAll(".uv-entries").forEach(track => {
      track.classList.add("uv-timeline");
      track.setAttribute("aria-label", d.order === "chronological" ? "Parcours chronologique" : "Parcours par ordre de sortie");
      const journey = document.createElement("div"); journey.className = "uv-journey";
      track.before(journey); journey.append(track);
      const controls = document.createElement("div"); controls.className = "uv-journey__controls";
      controls.innerHTML = `<button type="button" data-step="-1" aria-label="Titres précédents">${_CAT_IC.back}</button><button type="button" data-step="1" aria-label="Titres suivants">${_CAT_IC.back}</button>`;
      journey.prepend(controls);
      const sync = () => {
        controls.querySelector('[data-step="-1"]').disabled = track.scrollLeft <= 2;
        controls.querySelector('[data-step="1"]').disabled = track.scrollLeft + track.clientWidth >= track.scrollWidth - 2;
        controls.hidden = track.scrollWidth <= track.clientWidth + 2;
      };
      controls.addEventListener("click", event => {
        const b = event.target.closest("[data-step]"); if (!b) return;
        track.scrollBy({ left: +b.dataset.step * track.clientWidth * .8, behavior: reduced() ? "instant" : "smooth" });
      });
      track.addEventListener("scroll", sync, { passive: true });
      const resize = new ResizeObserver(() => { if (!track.isConnected) resize.disconnect(); else sync(); }); resize.observe(track);
      requestAnimationFrame(sync);
      track.querySelectorAll(".uv-entry").forEach(card => {
        const e = byPos.get(card.dataset.pos); if (!e) return;
        const title = card.querySelector(".cv-card__title");
        if (title && e.tmdb_id && typeof _cvLogoFor === "function") {
          const brand = document.createElement("span"); brand.className = "uv-entry__brand";
          title.before(brand); brand.innerHTML = '<img class="cv-card__title-logo" alt="" loading="lazy" decoding="async">'; brand.append(title);
          _cvLogoFor(brand, (e.media_type === "tv" ? "tv:" : "movie:") + e.tmdb_id, e.logo_path || "");
        }
        const next = e.position === d.next_position;
        card.classList.toggle("is-next", next);
        card.insertAdjacentHTML("afterbegin", `<span class="uv-entry__marker"><span>${d.order === "chronological" ? "Étape " + e.position : esc(String(e.year || "À venir"))}</span><i aria-hidden="true"></i></span>`);
        if (e.in_library) card.insertAdjacentHTML("beforeend", `<span class="uv-entry__journey-progress" aria-hidden="true"><span style="--p:${e.watched ? 1 : Math.max(0, Math.min(1, +e.progress || 0))}"></span></span>`);
        if (next && e.in_library && !e.upcoming) card.insertAdjacentHTML("beforeend", `<button type="button" class="uv-entry__resume" data-uv-entry-play>${_CAT_IC.play}<span>${e.progress > .02 ? "Reprendre" : "Commencer"}</span></button>`);
      });
      track.addEventListener("keydown", event => {
        if (!event.target.matches(".cv-card__link") || !["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
        const links = [...track.querySelectorAll(".cv-card__link")], i = links.indexOf(event.target);
        const n = event.key === "Home" ? 0 : event.key === "End" ? links.length - 1 : Math.max(0, Math.min(links.length - 1, i + (event.key === "ArrowRight" ? 1 : -1)));
        event.preventDefault(); event.stopImmediatePropagation();
        event.target.tabIndex = -1; links[n].tabIndex = 0; links[n].focus({ preventScroll: true });
        links[n].scrollIntoView({ block: "nearest", inline: "nearest", behavior: reduced() ? "instant" : "smooth" });
      }, true);
    });
    window.CvSagaSoundtracks?.enter(root, d);
  }
  window.CvSagaCollection = Object.freeze({ card, mountList, mountUniverse });
})();
