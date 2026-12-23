/* Explorateur : une sélection indépendante de la lecture, les données des vrais
   résultats et un seul chargement de fiche à la fois, sans précharger le catalogue. */
(function () {
  "use strict";
  const root = document.getElementById("search-overlay"), results = document.getElementById("so-results"), pane = document.getElementById("so-preview");
  if (!root || !results || !pane) return;
  const records = new Map(), details = new Map(), waiting = new Map();
  const enabled = () => !document.documentElement.classList.contains("tv");
  const mobile = () => matchMedia("(max-width: 899px)").matches;
  const icon = path => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${path}</svg>`;
  const icons = {
    all: icon('<rect x="3" y="3" width="7" height="7" rx="2"/><rect x="14" y="3" width="7" height="7" rx="2"/><rect x="3" y="14" width="7" height="7" rx="2"/><rect x="14" y="14" width="7" height="7" rx="2"/>'),
    movies: icon('<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M7 4v16M17 4v16M3 9h4m-4 6h4m10-6h4m-4 6h4"/>'),
    series: icon('<rect x="3" y="7" width="18" height="14" rx="3"/><path d="m8 2 4 5 4-5"/>'),
    people: icon('<circle cx="12" cy="8" r="4"/><path d="M4 21v-2a8 8 0 0 1 16 0v2"/>'),
    sagas: icon('<path d="m12 3 9 5-9 5-9-5z"/><path d="m3 13 9 5 9-5"/>'),
    music: icon('<path d="M9 18V5l12-2v13M9 8l12-2"/><ellipse cx="5.5" cy="18.5" rx="3.5" ry="2.5"/><ellipse cx="17.5" cy="16.5" rx="3.5" ry="2.5"/>'),
    musicvideo: icon('<rect x="3" y="4" width="18" height="16" rx="3"/><path d="m10 8 6 4-6 4z"/>'),
    radio: icon('<rect x="3" y="9" width="18" height="12" rx="3"/><path d="m5 9 12-7M6 13h4m-4 4h4"/><circle cx="16" cy="15" r="2"/>'),
    livetv: icon('<rect x="2" y="4" width="20" height="14" rx="2"/><path d="M8 22h8m-4-4v4"/>'),
    youtube: icon('<rect x="2" y="5" width="20" height="14" rx="4"/><path d="m10 9 5 3-5 3z"/>'),
  };
  const labels = { movie: "Film", show: "Série", person: "Artiste & cinéma" };
  let selected = "", scope = "all", query = "", epoch = 0, timer = 0, hover = 0, refreshQueued = false, account = null, pinned = false;
  const musicTrack = r => r?.type === 'prov' && r.provider === 'music' && String(r.key).startsWith('t:');
  function playMusic(record, toggle = false) {
    const provider = window.CV_SEARCH?.music;
    if (!musicTrack(record) || !provider?.play) return false;
    _soSaveRecent(query);
    if (toggle && provider.toggle) provider.toggle(record.key); else provider.play(record.key);
    syncPlayback();return true;
  }
  function syncPlayback() {
    if (!root.classList.contains('so-visible')) return;
    const provider = window.CV_SEARCH?.music;
    results.querySelectorAll('[data-music-track]').forEach(b => {
      const on = !!provider?.isPlaying?.(records.get(b.dataset.preview)?.key);
      b.classList.toggle('is-music-playing',on);
      const icon=b.querySelector('.cv-music-result-play');if(icon)icon.innerHTML=on?'<span class="cv-search-equalizer"><i></i><i></i><i></i></span>':_SO_IC.play;
    });
    const record=records.get(selected),action=pane.querySelector('[data-preview-open="music-play"]');
    if(musicTrack(record)&&action){const on=!!provider?.isPlaying?.(record.key);action.innerHTML=(on?'<span aria-hidden="true">Ⅱ</span>':_SO_IC.play)+(on?'Pause':'Lire ce titre');action.setAttribute('aria-label',tr(on?'Mettre en pause {title}':'Lire {title}',{title:record.item.title}));pane.dataset.musicPlaying=String(on);}
  }

  function placeholder(message) {
    pane.innerHTML = `<div class="cv-explorer__idle">${icons.all}<p class="cv-explorer__eyebrow">APERÇU RAPIDE</p><h2>Une envie, une découverte.</h2><p>${esc(message || "Choisis un résultat pour retrouver ses informations et tes options de lecture ici.")}</p></div>`;
  }
  function reset() {
    epoch++; clearTimeout(timer); clearTimeout(hover); records.clear(); selected = "";pinned=false;delete pane.dataset.musicPlaying;
    root.classList.remove("has-preview", "is-preview-open");
    placeholder();
  }
  function begin(nextScope, q) {
    const user = String(typeof Auth !== "undefined" ? Auth.user?.id || "" : "");
    if (account !== user) { details.clear(); account = user; }
    reset(); scope = nextScope; query = q;
    root.dataset.explorerScope=nextScope;
    document.getElementById("so-results-title").textContent = q ? "Résultats de recherche" : "À découvrir";
    results.scrollTop = 0;
    root.querySelector(".cv-search-panel__chips")?.setAttribute("aria-orientation", enabled() && matchMedia("(min-width: 1100px)").matches ? "vertical" : "horizontal");
  }
  function register(type, item, key, provider) {
    if (!enabled()) return "";
    const id = [type, provider || "", key].join(":");
    records.set(id, { type, item, key, provider });
    return `data-preview="${esc(id)}"${musicTrack({type,key,provider})?' data-music-track="true"':''} aria-describedby="so-preview-hint"`;
  }
  function artwork(record, data) {
    if (record.type === "prov") return record.item.img || "";
    const p = record.type === "person" ? data.profile_path : data.backdrop_path || data.poster_path;
    return p ? API.imageUrl(p, record.type === "person" ? "w500" : "w780") : "";
  }
  function paint(record, extra, loading, failed) {
    const active = pane.contains(document.activeElement) ? document.activeElement : null;
    const restore = active?.hasAttribute("data-preview-close") ? "[data-preview-close]" : active?.hasAttribute("data-preview-open") ? `[data-preview-open="${active.dataset.previewOpen}"]` : "";
    const d = { ...record.item, ...(extra || {}) }, t = record.type;
    const track = musicTrack(record);
    pane.classList.toggle('is-music-track',track);
    const local = t === "movie" || t === "show", f = local ? _soItemInfo(d, t) : null;
    const title = f ? f.title : d.title || d.name || tr("Sans titre");
    const label = labels[t] || (window.CV_SEARCH?.[record.provider]?.label || "Bibliothèque");
    const isArtist = t === "person" || (t === "prov" && String(record.key).startsWith("a:"));
    const square = t === "prov" && d.shape !== "wide";
    const img = artwork(record, d);
    const bits = f ? [f.year, t === "movie" && d.runtime ? fmtRuntime(d.runtime) : "", t === "show" && d.number_of_seasons ? trn(d.number_of_seasons, "{n} saison", "{n} saisons") : "", +d.vote_average > 0 ? `★ ${(+d.vote_average).toLocaleString(cvI18n.loc("fr-FR"), { maximumFractionDigits: 1 })}` : ""].filter(Boolean) : [track&&d.artist?d.artist.replace(/,\s*/g,' · '):d.sub, d.badge].filter(Boolean);
    const genres = (Array.isArray(d.genres) ? d.genres : []).map(g => typeof g === "string" ? g : g.name).filter(Boolean).map(g => cvI18n.translateText(g));
    const synopsis = d.overview || d.biography || (t === "person" ? _soKnownFor(d.known_for) : "");
    const primary = t === "movie" ? (f.watched ? "Revoir" : f.pct > 0 ? "Reprendre" : "Lecture") : t === "show" ? "Voir les épisodes" : isArtist ? "Découvrir l’artiste" : record.provider === "sagas" ? "Voir la saga" : record.provider === "radio" ? "Écouter la radio" : record.provider === "music" ? "Écouter" : "Regarder";
    const status = d.missing ? "Fichier indisponible" : f ? f.watched ? "Déjà vu" : f.left || "Dans ta bibliothèque" : isArtist ? "Artiste" : label;
    pane.innerHTML = `<div class="cv-explorer__preview-card">
      <div class="cv-explorer__preview-bar"><span class="cv-explorer__eyebrow">APERÇU RAPIDE</span><button type="button" data-preview-close aria-label="Fermer l’aperçu">${_SO_IC.x}</button></div>
      <div class="cv-explorer__art${isArtist ? " is-portrait" : square ? " is-square" : ""}">${img ? `<img src="${esc(img)}" alt="" decoding="async">` : `<span class="cv-explorer__monogram">${esc(_soInitials(title))}</span>`}<span class="cv-explorer__kind">${esc(label)}</span></div>
      <div class="cv-explorer__copy"><p class="cv-explorer__availability${f?.watched ? " is-watched" : ""}">${_SO_IC.check}${esc(status)}</p>
        <h2 id="so-preview-title" data-no-tr>${esc(title)}</h2>
        ${bits.length ? `<p class="cv-explorer__meta">${bits.map(esc).join('<span aria-hidden="true">·</span>')}</p>` : ""}
        ${genres.length ? `<p class="cv-explorer__genres">${esc(genres.join(" · "))}</p>` : ""}
        ${synopsis ? `<p class="cv-explorer__synopsis" data-no-tr>${esc(synopsis)}</p>` : `<p class="cv-explorer__synopsis cv-explorer__muted" data-no-tr>${tr(loading ? "Chargement des informations…" : t === "person" ? "Ouvre sa page pour retrouver sa filmographie." : "Retrouve ce résultat dans ta bibliothèque.")}</p>`}
        ${failed ? '<p class="cv-explorer__muted">Aperçu de la bibliothèque · fiche complète momentanément indisponible.</p>' : ""}
        ${f?.pct > 0 ? `<div class="cv-explorer__progress" role="progressbar" aria-label="Progression du film" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${Math.round(f.pct)}"><span style="--p:${Math.max(0, Math.min(1, f.pct / 100))}"></span></div>` : ""}
        <div class="cv-explorer__actions"><button type="button" class="cv-sr-btn cv-sr-btn--play" data-preview-open="${track ? 'music-play' : t === "movie" ? "play" : "info"}">${isArtist || t === "show" || record.provider === "sagas" ? _SO_IC.chev : _SO_IC.play}${esc(primary)}</button>
          ${track && d.artistName ? `<button type="button" class="cv-sr-btn" data-preview-artist="${esc(d.artistName)}">${icons.people}Voir l’artiste</button>` : ''}
          ${t === "movie" ? `<button type="button" class="cv-sr-btn" data-preview-open="info">${_SO_IC.info}Voir la fiche</button>` : ""}</div>
        <p class="cv-explorer__footer">${track ? 'Clique sur un autre titre pour changer de morceau.' : local ? "Ta progression et ta bibliothèque, au même endroit." : isArtist ? "Ses titres et sa page artiste à portée de main." : record.provider === "sagas" ? "Tous ses films et séries, dans le bon ordre." : "La lecture démarre uniquement avec le bouton ci-dessus."}</p>
      </div></div>`;
    if(track){pane.querySelector('.cv-explorer__synopsis').textContent=d.album||tr('Dans ta bibliothèque musicale');pane.querySelector('.cv-explorer__availability').innerHTML=icons.music+'Titre de ta bibliothèque';syncPlayback();}
    if (restore) pane.querySelector(restore)?.focus({ preventScroll: true });
  }
  function mark(id) {
    results.querySelectorAll("[data-preview]").forEach(b => {
      const on = b.dataset.preview === id;
      b.classList.toggle("is-preview-selected", on);
      if (on) b.setAttribute("aria-current", "true"); else b.removeAttribute("aria-current");
    });
  }
  function choose(button, explicit) {
    if (!enabled() || !button?.dataset.preview) return false;
    if (!records.has(button.dataset.preview)) return true;
    const id = button.dataset.preview, record = records.get(id);
    if(explicit){pinned=true;clearTimeout(hover);}
    if (explicit && mobile() && !musicTrack(record)) {
      root.classList.add("is-preview-open");
      requestAnimationFrame(() => pane.querySelector("[data-preview-close]")?.focus({ preventScroll: true }));
    }
    if (selected === id) {if(explicit)playMusic(record);return true;}
    selected = id; mark(id); root.classList.add("has-preview");
    clearTimeout(timer); const stamp = ++epoch;
    const cached = details.get(id), fresh = cached && Date.now() - cached.at < 120000;
    const fetchDetail = record.type === "movie" ? () => API.movieDetail(record.key) : record.type === "show" ? () => API.seriesDetail(record.key) : null;
    paint(record, fresh ? cached.data : null, !!fetchDetail && !fresh);
    if(explicit)playMusic(record);
    if (!fetchDetail || fresh) return true;
    // La sélection rapide n'envoie pas une requête par carte traversée.
    timer = setTimeout(async () => {
      if (stamp !== epoch || !root.classList.contains("so-visible")) return;
      // Une fiche au maximum en vol ; pendant son chargement, seule la dernière
      // sélection est retenue. Les anciennes réponses ne repeignent jamais l'aperçu.
      while (waiting.size && !waiting.has(id)) {
        await Promise.race([...waiting.values()].map(p => p.catch(() => null)));
        if (stamp !== epoch || !root.classList.contains("so-visible")) return;
      }
      if (!waiting.has(id)) waiting.set(id, Promise.resolve().then(fetchDetail).then(data => {
        if (!data || typeof data !== "object" || Array.isArray(data) || data.error) throw Error("Fiche indisponible");
        // Le cache ne contient aucune progression ni donnée de compte : celles-ci
        // viennent toujours du résultat et de l'état actuel de la bibliothèque.
        data = Object.fromEntries(["overview", "runtime", "genres", "number_of_seasons", "vote_average", "backdrop_path", "poster_path"].filter(k => data[k] != null).map(k => [k, data[k]]));
        details.delete(id); details.set(id, { data, at: Date.now() });
        while (details.size > 24) details.delete(details.keys().next().value);
        return data;
      }).finally(() => waiting.delete(id)));
      waiting.get(id).then(data => {
        if (stamp === epoch && selected === id && root.classList.contains("so-visible")) paint(record, data);
      }, () => { if (stamp === epoch && selected === id) paint(record, null, false, true); });
    }, 220);
    return true;
  }
  function refresh() {
    refreshQueued = false;
    if (!enabled() || !root.classList.contains("so-visible")) return;
    const cards = [...results.querySelectorAll("[data-preview]")];
    const counts = new Map();
    cards.forEach(b => { const r = records.get(b.dataset.preview); if (!r) return; const k = r.type === "movie" ? "movies" : r.type === "show" ? "series" : r.type === "person" ? "people" : r.provider; counts.set(k, (counts.get(k) || 0) + 1); });
    root.querySelectorAll(".cv-search-panel__chips > button[data-scope]").forEach(b => {
      if (!b.querySelector(".cv-explorer__category-icon")) {
        const s = document.createElement("span"); s.className = "cv-explorer__category-icon"; s.innerHTML = icons[b.dataset.scope] || icons.all; b.prepend(s);
      }
      let c = b.querySelector(".cv-explorer__count");
      if (!c) { c = document.createElement("span"); c.className = "cv-explorer__count"; b.append(c); }
      const key = b.dataset.scope, n = key === "all" ? cards.length : counts.get(key);
      c.textContent = n != null && n > 0 && (scope === "all" || key === scope) ? String(n) : "";
      c.setAttribute("aria-label", n ? trn(n, "{n} résultat affiché", "{n} résultats affichés") : "");
    });
    if (cards.some(b => b.dataset.preview === selected)) { mark(selected); return; }
    selected = ""; clearTimeout(timer); epoch++;
    if (cards.length) choose(scope==='music'?cards.find(b=>b.hasAttribute('data-music-track'))||cards[0]:cards[0], false);
    else { root.classList.remove("has-preview", "is-preview-open"); placeholder(query ? "Les résultats de ta recherche et leur aperçu apparaîtront ici." : null); }
  }
  new MutationObserver(() => { if (!refreshQueued) { refreshQueued = true; queueMicrotask(refresh); } }).observe(results, { childList: true, subtree: true });
  results.addEventListener("pointerover", e => {
    if (e.pointerType !== "mouse" || mobile() || pinned) return;
    const b = e.target.closest("[data-preview]"); if (!b || b.contains(e.relatedTarget)) return;
    clearTimeout(hover); hover = setTimeout(() => choose(b, false), 130);
  });
  results.addEventListener("pointerleave", () => clearTimeout(hover));
  results.addEventListener("focusin", e => { if (!mobile()&&!pinned) choose(e.target.closest("[data-preview]"), false); });
  results.addEventListener("dblclick", e => {
    const b = e.target.closest("[data-preview]"); if (enabled() && b) { e.preventDefault();if(!musicTrack(records.get(b.dataset.preview)))_soActivateResult(b); }
  });
  results.addEventListener("keydown", e => {
    const b = e.target.closest("[data-preview]");
    if (enabled() && b && e.key === "Enter") { e.preventDefault(); e.stopPropagation();if(musicTrack(records.get(b.dataset.preview)))choose(b,true);else _soActivateResult(b); }
  }, true);
  function closePreview() {
    root.classList.remove("is-preview-open");
    const b = [...results.querySelectorAll("[data-preview]")].find(el => el.dataset.preview === selected);
    b?.focus({ preventScroll: true });
  }
  pane.addEventListener("click", e => {
    const artist=e.target.closest('[data-preview-artist]');if(artist){_soOpenProv('music','a:'+artist.dataset.previewArtist);return;}
    if (e.target.closest("[data-preview-close]")) { closePreview(); return; }
    const action = e.target.closest("[data-preview-open]");
    const b = [...results.querySelectorAll("[data-preview]")].find(el => el.dataset.preview === selected);
    if (action && b) {if(action.dataset.previewOpen==='music-play'&&playMusic(records.get(selected),true))return;_soActivateResult(b, action.dataset.previewOpen);}
  });
  pane.addEventListener("error", e => {
    if (e.target.tagName !== "IMG") return;
    const title = pane.querySelector("#so-preview-title")?.textContent || "";
    e.target.outerHTML = `<span class="cv-explorer__monogram">${esc(_soInitials(title))}</span>`;
  }, true);
  root.addEventListener("keydown", e => {
    if (e.key === "Escape" && root.classList.contains("is-preview-open")) { e.preventDefault(); e.stopImmediatePropagation(); closePreview(); }
  }, true);
  // Empêcher Tab de se perdre derrière la fiche mobile qui occupe l'écran.
  pane.addEventListener("keydown", e => {
    if (e.key !== "Tab" || !mobile() || !root.classList.contains("is-preview-open")) return;
    const buttons = [...pane.querySelectorAll("button")], first = buttons[0], last = buttons.at(-1);
    if (e.shiftKey && e.target === first) { e.preventDefault(); last?.focus(); }
    else if (!e.shiftKey && e.target === last) { e.preventDefault(); first?.focus(); }
  });
  const hint = document.createElement("span"); hint.id = "so-preview-hint"; hint.className = "cv-sr-only";
  hint.textContent = "Cliquer pour l’aperçu. Entrée ou double-clic pour ouvrir."; root.append(hint);
  for(const event of ['play','pause','ended','loadedmetadata'])document.getElementById('music-audio')?.addEventListener(event,syncPlayback);
  window.addEventListener('cv:music-playback',syncPlayback);
  window.CvSearchExplorer = { enabled, begin, register, reset, choose };
  placeholder();
})();
