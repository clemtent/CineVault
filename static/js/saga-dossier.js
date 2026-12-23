/* Dossier de collection : une sélection persistante, son vrai décor de film et
   des boîtiers reliés à la frise. Les fiches et demandes gardent leurs contrôleurs. */
(function () {
  "use strict";
  const selections = new Map(), details = new Map();
  let cleanup = null;
  const keyOf = e => [e.media_type || "movie", e.tmdb_id || e.title, e.season ?? ""].join(":");
  const picture = (p, size) => p ? esc(API.imageUrl(p, size || "w500")) : "";
  const icons = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" aria-hidden="true"><path d="M9 18V5l12-2v13M9 8l12-2"/><ellipse cx="5.5" cy="18.5" rx="3.5" ry="2.5"/><ellipse cx="17.5" cy="16.5" rx="3.5" ry="2.5"/></svg>';
  function leave() { cleanup?.(); cleanup = null; }
  async function metadata(e) {
    if (!e.tmdb_id || typeof API.tmdbDetail !== "function") return null;
    const key = (e.media_type === "tv" ? "tv:" : "movie:") + e.tmdb_id, hit = details.get(key);
    if (hit && Date.now() - hit.at < 300000) return hit.promise;
    const promise = Promise.resolve(API.tmdbDetail(e.media_type === "tv" ? "tv" : "movie", e.tmdb_id)).then(value => value && !Array.isArray(value) && !value.error ? value : null).catch(() => null);
    details.set(key, { at: Date.now(), promise }); while (details.size > 80) details.delete(details.keys().next().value);
    return promise;
  }
  function factsHtml(e, meta) {
    const d = meta || e, rows = [];
    if (d.director) rows.push([e.media_type === "tv" ? "Création" : "Réalisation", d.director]);
    const cast = (d.cast || []).slice(0, 3).map(a => typeof a === "string" ? a : a.name).filter(Boolean);
    if (cast.length) rows.push(["Avec", cast.join(", ")]);
    const genres = (d.genres || []).slice(0, 3).map(g => typeof g === "string" ? g : g.name).filter(Boolean).map(g => window.cvI18n ? cvI18n.translateText(g) : g);
    if (genres.length) rows.push(["Genres", genres.join(" · ")]);
    if (+d.runtime > 0 && e.media_type !== "tv") rows.push(["Durée", typeof fmtRuntime === "function" ? fmtRuntime(+d.runtime) : `${d.runtime} min`]);
    if (e.media_type === "tv" && +d.number_of_seasons) rows.push(["Saisons", d.number_of_seasons]);
    if (e.date && !rows.length) rows.push([e.upcoming ? "Sortie prévue" : "Sortie", typeof _uvDate === "function" ? _uvDate(e.date) : e.date]);
    return rows.map(([label,value]) => `<div><dt>${esc(label)}</dt><dd>${esc(String(value))}</dd></div>`).join("");
  }
  function brandHtml(title, cls) {
    return `<span class="${cls}"><img class="cv-card__title-logo" alt="" decoding="async"><span data-no-tr>${esc(title)}</span></span>`;
  }
  function mount(root, d, helpers) {
    leave();
    const page = root.querySelector(".uv-universe"); if (!page) return;
    page.classList.add("uv-dossier"); page.dataset.sagaTheme = helpers.theme;
    page.style.setProperty("--cv-saga-hue", String(helpers.hue));
    const body = page.querySelector(".uv-body"), controls = page.querySelector(".uv-controls"), back = page.querySelector("[data-uv-back]");
    const cards = [...body.querySelectorAll(".uv-entry")], byPos = new Map((d.entries || []).map(e => [String(e.position), e]));
    const shown = cards.map(card => byPos.get(card.dataset.pos)).filter(Boolean);
    let selected = null, selectedMeta = null, timer = 0, sceneTimer = 0, sceneRequest = 0, sceneIndex = 0, live = true, synopsisResize = null;
    const resizeObservers = [];
    const scene = document.createElement("div"); scene.className = "uv-dossier__scene"; scene.setAttribute("aria-hidden", "true"); scene.innerHTML = '<img alt="" decoding="async"><img alt="" decoding="async"><span></span>';
    const backWrap = document.createElement("div"); backWrap.className = "uv-dossier__back"; if (back) backWrap.append(back);
    const layout = document.createElement("div"); layout.className = "uv-dossier__layout";
    const years = document.createElement("nav"); years.className = "uv-dossier__years"; years.setAttribute("aria-label", d.order === "chronological" ? "Étapes de la chronologie" : "Films et séries par année de sortie");
    years.innerHTML = shown.map(e => `<button type="button" data-dossier-pos="${e.position}" aria-label="${esc(`${e.year || tr("À venir")}, ${e.title}`)}"><i aria-hidden="true"></i><span class="uv-dossier__year">${d.order === "chronological" ? tr("Étape {n}", {n: e.position}) : esc(String(e.year || tr("À venir")))}</span><span data-no-tr>${esc(e.title)}</span></button>`).join("");
    const main = document.createElement("div"); main.className = "uv-dossier__main";
    const heading = document.createElement("header"); heading.className = "uv-dossier__heading";
    const c = d.counts || {};
    heading.innerHTML = `<div><p class="uv-dossier__eyebrow">${tr("{k} · {n} titres", {k: tr(d.kind === "curated" ? "Univers de cinéma" : "Collection"), n: +c.total || d.entries?.length || 0})}</p><span class="uv-dossier__brand"><img class="cv-card__title-logo" alt="" decoding="async"><h1 data-no-tr>${esc(d.name)}</h1></span><p class="uv-dossier__summary">${tr("{lib} dans ta bibliothèque · {seen} vus", {lib: +c.in_library || 0, seen: +c.watched || 0})}${c.upcoming ? ` · ${tr("{n} à venir", {n: c.upcoming})}` : ""}</p></div><button type="button" class="uv-dossier__music" aria-label="${esc(tr("Ouvrir les bandes originales de {name}", {name: d.name}))}" aria-haspopup="dialog">${icons}<span>Bandes originales</span></button>`;
    heading.querySelector(".uv-dossier__music").addEventListener("click", () => window.CvSagaSoundtracks?.open(d));
    const feature = document.createElement("section"); feature.className = "uv-dossier__feature"; feature.setAttribute("aria-labelledby", "uv-dossier-selected-title");
    const score = document.createElement("div"); score.className = "uv-hero__content uv-dossier__score";
    main.append(heading); if (controls) main.append(controls); main.append(feature,body,score); layout.append(years,main);
    page.replaceChildren(scene,backWrap,layout);
    const collectionMark = { mcu:"marvel-studios.svg", starwars:"star-wars.svg" }[d.id], collectionBrand = heading.querySelector(".uv-dossier__brand");
    if (collectionMark) {
      const logo = collectionBrand.querySelector("img"); logo.src = "/static/assets/saga-marks/" + collectionMark;
      logo.addEventListener("load", () => { if (logo.naturalWidth) collectionBrand.classList.add("has-logo"); }, { once:true });
    } else {
      const clean = value => String(value || "").normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLowerCase().replace(/&/g," and ").replace(/[^a-z0-9]+/g," ").replace(/\b(and|et)\b/g,"").replace(/\s+/g," ").trim();
      const name = clean(d.name.replace(/\([^)]*\)/g,"")), seed = (d.entries || []).find(e => name.length > 4 && clean(e.title) === name);
      if (seed && typeof _cvLogoFor === "function") _cvLogoFor(collectionBrand,(seed.media_type === "tv" ? "tv:" : "movie:") + seed.tmdb_id,seed.logo_path || "");
    }
    function backdrop(e) {
      clearTimeout(sceneTimer); const request = ++sceneRequest;
      sceneTimer = setTimeout(() => {
        if (!live || !page.isConnected) return;
        const path = e.backdrop_path || d.backdrop_path || e.poster_path;
        if (!path) { scene.querySelectorAll("img").forEach(img => img.classList.remove("is-active")); return; }
        const pictures = scene.querySelectorAll("img"), nextIndex = 1 - sceneIndex, img = pictures[nextIndex];
        const url = API.imageUrl(path, innerWidth > 1800 ? "original" : "w1280");
        const show = () => {
          if (!live || !page.isConnected || request !== sceneRequest || !img.naturalWidth) return;
          pictures.forEach((picture,index) => picture.classList.toggle("is-active",index === nextIndex)); sceneIndex = nextIndex;
        };
        img.onload = show;
        img.onerror = () => {
          if (request !== sceneRequest) return;
          if (d.backdrop_path && path !== d.backdrop_path && !img.dataset.fallback) { img.dataset.fallback = "1"; img.src = API.imageUrl(d.backdrop_path,"w1280"); }
          else pictures.forEach(picture => picture.classList.remove("is-active"));
        };
        delete img.dataset.fallback;
        img.src = url; if (img.complete) show();
      }, helpers.reduced() ? 0 : 70);
    }
    function revealCard(e) {
      const card = cards.find(node => node.dataset.pos === String(e.position)), track = card?.closest(".uv-entries");
      if (track && card) track.scrollTo({ left:card.offsetLeft - track.offsetLeft - 12,behavior:helpers.reduced() ? "instant" : "smooth" });
    }
    function select(e, reveal = false) {
      if (!e) return;
      if (selected && keyOf(selected) === keyOf(e)) { if (reveal) revealCard(e); return; }
      selected = e; selectedMeta = null; selections.set(d.id,keyOf(e)); while (selections.size > 40) selections.delete(selections.keys().next().value);
      page.dataset.selectedKey = keyOf(e); feature.dataset.pos = String(e.position);
      cards.forEach(card => { const on = card.dataset.pos === String(e.position); card.classList.toggle("is-selected",on); const link = card.querySelector(".cv-card__link"); link.setAttribute("aria-current",on ? "true" : "false"); link.tabIndex = on ? 0 : -1; });
      years.querySelectorAll("button").forEach(button => { const on = button.dataset.dossierPos === String(e.position); button.classList.toggle("is-selected",on); button.tabIndex = on ? 0 : -1; if (on) button.setAttribute("aria-current","true"); else button.removeAttribute("aria-current"); });
      const year = years.querySelector(".is-selected");
      if (year) { if (years.scrollWidth > years.clientWidth + 1) years.scrollLeft = Math.max(0,year.offsetLeft - years.clientWidth / 2 + year.offsetWidth / 2); else if (year.offsetTop < years.scrollTop || year.offsetTop + year.offsetHeight > years.scrollTop + years.clientHeight) years.scrollTop = Math.max(0,year.offsetTop - years.clientHeight / 2); }
      const label = e.in_library && !e.upcoming ? e.progress > .02 && !e.finished ? "Reprendre" : e.watched ? "Revoir" : "Commencer" : "";
      feature.innerHTML = `<div class="uv-dossier__poster" data-no-tr>${e.poster_path ? `<img src="${picture(e.poster_path,"w500")}" alt="" decoding="async">` : `<span>${esc(e.title)}</span>`}</div><div class="uv-dossier__copy"><p class="uv-dossier__position">${String(shown.indexOf(e) + 1).padStart(2,"0")} / ${String(shown.length).padStart(2,"0")} · ${d.order === "chronological" ? tr("Chronologie") : tr("Ordre de sortie")}</p><h2 id="uv-dossier-selected-title">${brandHtml(e.title,"uv-dossier__film-brand")}</h2><p class="uv-dossier__meta">${esc([e.year,e.media_type === "tv" ? tr("Série") : tr("Film"),e.season ? tr("Saison {n}", {n: e.season}) : ""].filter(Boolean).join(" · "))}</p><div class="uv-dossier__actions"><div class="uv-entry__state">${_uvEntryState(e)}</div>${label ? `<button type="button" class="uv-dossier__play" data-dossier-play>${_CAT_IC.play}<span>${label}</span></button>` : ""}<button type="button" class="uv-dossier__details" data-dossier-details>Voir la fiche <span aria-hidden="true">↗</span></button></div><div class="uv-dossier__information"><div class="uv-dossier__synopsis"><p class="uv-dossier__overview" data-no-tr>${e.overview ? esc(e.overview) : esc(tr("Résumé indisponible."))}</p><button type="button" class="uv-dossier__more" data-dossier-more aria-expanded="false" hidden>Lire la suite</button></div><dl class="uv-dossier__facts">${factsHtml(e)}</dl></div></div>`;
      synopsisResize?.disconnect();
      const synopsis = feature.querySelector(".uv-dossier__overview"), more = feature.querySelector("[data-dossier-more]");
      synopsisResize = new ResizeObserver(() => { more.hidden = !feature.classList.contains("is-expanded") && synopsis.scrollHeight <= synopsis.clientHeight + 1; });
      feature.classList.remove("is-expanded"); synopsisResize.observe(synopsis);
      const logo = feature.querySelector(".uv-dossier__film-brand");
      if (e.tmdb_id && typeof _cvLogoFor === "function") _cvLogoFor(logo,(e.media_type === "tv" ? "tv:" : "movie:") + e.tmdb_id,e.logo_path || "");
      const poster = feature.querySelector(".uv-dossier__poster img");
      if (poster) { const tint = () => { if (selected === e && live) { delete page.dataset.tintReady; helpers.tint(poster,page); } }; if (poster.complete) tint(); else poster.addEventListener("load",tint,{once:true}); poster.addEventListener("error", () => { const parent = poster.parentElement; poster.remove(); if (parent) parent.textContent = e.title; },{once:true}); }
      backdrop(e);
      clearTimeout(timer);
      timer = setTimeout(async () => {
        if (!live || !page.isConnected || window.App?.view !== "sagas") return;
        const meta = await metadata(e);
        if (!live || !page.isConnected || selected !== e || !meta) return;
        selectedMeta = meta; feature.querySelector(".uv-dossier__facts").innerHTML = factsHtml(e,meta);
        if (!e.overview && meta.overview) feature.querySelector(".uv-dossier__overview").textContent = meta.overview;
      },180);
      if (reveal) revealCard(e);
    }
    feature.addEventListener("click", event => {
      if (!selected) return;
      const e = { ...selectedMeta,...selected,file_path:selected.file_path || selectedMeta?.file_path,show_key:selected.show_key || selectedMeta?.show_key };
      if (event.target.closest("[data-dossier-more]")) { const expanded = feature.classList.toggle("is-expanded"), button = feature.querySelector("[data-dossier-more]"); button.setAttribute("aria-expanded",String(expanded)); button.textContent = expanded ? "Réduire le résumé" : "Lire la suite"; }
      else if (event.target.closest("[data-dossier-play]")) _uvPlay(e);
      else if (event.target.closest("[data-dossier-details]")) _uvOpenEntry(e);
      else if (event.target.closest("[data-uv-ask]")) {
        const asked = selected, card = cards.find(card => card.dataset.pos === String(asked.position));
        _uvAsk(asked,event.target.closest("[data-uv-ask]"),card).then(() => { if (selected === asked) feature.querySelector(".uv-entry__state").innerHTML = _uvEntryState(asked); });
      }
    });
    years.addEventListener("click", event => { const button = event.target.closest("[data-dossier-pos]"); if (button) select(byPos.get(button.dataset.dossierPos),true); });
    years.addEventListener("keydown", event => {
      if (!["ArrowUp","ArrowDown","Home","End"].includes(event.key)) return;
      const buttons = [...years.querySelectorAll("button")], i = buttons.indexOf(event.target); if (i < 0) return;
      const next = event.key === "Home" ? 0 : event.key === "End" ? buttons.length - 1 : Math.max(0,Math.min(buttons.length - 1,i + (event.key === "ArrowDown" ? 1 : -1)));
      event.preventDefault(); buttons[next].focus(); buttons[next].click();
    });
    body.querySelectorAll(".uv-entries").forEach(track => {
      track.classList.add("uv-timeline","uv-dvd-shelf"); track.setAttribute("aria-label",d.order === "chronological" ? "DVD dans l’ordre chronologique" : "DVD dans l’ordre de sortie");
      const journey = document.createElement("div"); journey.className = "uv-journey uv-dossier__journey"; track.before(journey); journey.append(track);
      const stepper = document.createElement("div"); stepper.className = "uv-journey__controls"; stepper.innerHTML = `<button type="button" data-step="-1" aria-label="DVD précédents">${_CAT_IC.back}</button><button type="button" data-step="1" aria-label="DVD suivants">${_CAT_IC.back}</button>`; journey.prepend(stepper);
      const sync = () => { stepper.querySelector('[data-step="-1"]').disabled = track.scrollLeft <= 2; stepper.querySelector('[data-step="1"]').disabled = track.scrollLeft + track.clientWidth >= track.scrollWidth - 2; stepper.hidden = track.scrollWidth <= track.clientWidth + 2; };
      stepper.addEventListener("click", event => { const b = event.target.closest("[data-step]"); if (b) track.scrollBy({left:+b.dataset.step * track.clientWidth * .8,behavior:helpers.reduced() ? "instant" : "smooth"}); });
      track.addEventListener("scroll",sync,{passive:true}); const observer = new ResizeObserver(sync); observer.observe(track); resizeObservers.push(observer); requestAnimationFrame(sync);
      track.querySelectorAll(".uv-entry").forEach(card => {
        const e = byPos.get(card.dataset.pos), link = card.querySelector(".cv-card__link"), art = card.querySelector(".cv-card__art"); if (!e || !art || !link) return;
        const stage = document.createElement("span"); stage.className = "uv-dvd__stage"; art.before(stage);
        const box = document.createElement("span"); box.className = "uv-dvd__case"; art.classList.add("uv-dvd__front"); box.append(art);
        box.insertAdjacentHTML("beforeend",`<span class="uv-dvd__spine" data-no-tr><span>${esc(e.title)}</span><small>DVD</small></span><span class="uv-dvd__top"></span><span class="uv-dvd__back"></span>`);
        stage.append(box); stage.insertAdjacentHTML("beforeend",'<span class="uv-dvd__deck"></span><span class="uv-dvd__ledge"></span>');
        const caption = card.querySelector(".cv-card__title"); caption?.classList.add("uv-dvd__title");
        card.insertAdjacentHTML("afterbegin",`<span class="uv-entry__marker"><span>${d.order === "chronological" ? tr("Étape {n}", {n: e.position}) : esc(String(e.year || tr("À venir")))}</span><i aria-hidden="true"></i></span>`);
        if (e.in_library) card.insertAdjacentHTML("beforeend",`<span class="uv-entry__journey-progress" aria-hidden="true"><span style="--p:${e.watched ? 1 : Math.max(0,Math.min(1,+e.progress || 0))}"></span></span>`);
      });
      track.addEventListener("click",event => { const link = event.target.closest(".cv-card__link"); if (!link) return; event.preventDefault(); event.stopImmediatePropagation(); select(byPos.get(link.closest(".uv-entry").dataset.pos)); },true);
      track.addEventListener("focusin",event => { const link = event.target.closest(".cv-card__link"); if (link) select(byPos.get(link.closest(".uv-entry").dataset.pos)); });
      track.addEventListener("keydown",event => {
        if (!event.target.matches(".cv-card__link") || !["ArrowLeft","ArrowRight","Home","End"].includes(event.key)) return;
        const links = [...track.querySelectorAll(".cv-card__link")], i = links.indexOf(event.target);
        const next = event.key === "Home" ? 0 : event.key === "End" ? links.length - 1 : Math.max(0,Math.min(links.length - 1,i + (event.key === "ArrowRight" ? 1 : -1)));
        event.preventDefault(); event.stopImmediatePropagation(); links[next].focus({preventScroll:true}); select(byPos.get(links[next].closest(".uv-entry").dataset.pos),true);
      },true);
    });
    if (shown.length) select(shown.find(e => keyOf(e) === selections.get(d.id)) || shown.find(e => e.position === d.next_position) || shown[0]);
    else feature.hidden = true;
    cleanup = () => { live = false; clearTimeout(timer); clearTimeout(sceneTimer); synopsisResize?.disconnect(); resizeObservers.forEach(observer => observer.disconnect()); };
    window.CvSagaSoundtracks?.enter(root,d);
  }
  window.CvSagaDossier = Object.freeze({mount,leave});
})();
