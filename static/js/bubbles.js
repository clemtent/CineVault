/* ═══════════════════════════════════════════════════════════════════════════
   CinéVault — MUR DE BULLES « LIQUID GLASS »  (2026-07)
   Bibliothèque Films/Séries en mosaïque dense : des centaines de petites
   affiches (bulles) qui flottent, réagissent à la souris (effet magnétique),
   et au survol s'ouvrent en LENTILLE DE VERRE LIQUIDE (blur, réfraction,
   lumière qui suit le curseur, tilt 3D, infos + actions).
   Monté par renderMovies/renderSeries via window.BubbleWall.mount(...).
   Performance : délégation d'événements, content-visibility, lazy images,
   transformations GPU uniquement, rAF throttlé, une seule lentille partagée.
═══════════════════════════════════════════════════════════════════════════ */
(function () {
  "use strict";

  const LENS_W  = 316;    // largeur de la lentille (px réels → texte net)
  const DWELL   = 110;    // ms de survol avant ouverture de la lentille (quasi immédiat)
  const R_MAG   = 130;    // rayon (px) de l'effet magnétique autour du curseur
  const F_MAG   = 6;      // force de poussée max (px) — subtil, pas chaotique
  const coarse  = window.matchMedia && matchMedia("(pointer: coarse)").matches;

  const wallState = new WeakMap();
  const mounted   = new Set();

  let lens = null, lensTilt = null;
  let curSt = null, hoverEl = null, hoverKey = null, overTile = null;
  let dwellT = null, hideT = null, magRaf = null, lastMX = 0, lastMY = 0;

  const _esc = (s) => (typeof esc === "function" ? esc(s) : String(s == null ? "" : s));

  /* ── État « vu » + progression PAR COMPTE sur les bulles (CAT-04 / vu-06) ─────
     Lus au RENDU (film : watch_status ; série : `watched` = toutes les cases vues,
     calculé par le serveur) et remis à jour SUR PLACE (BubbleWall.refresh, événement
     « cv:watched ») sans reconstruire le mur. Barre = _progressPctFor (app.js) :
     seulement un film entamé et pas terminé. Hooks design : `.bub-watched` (porte
     aussi `.card-watched`), `.bub-progress > i`, `.bub.bub-is-watched`. Styles
     fonctionnels minimaux en :where() (spécificité nulle, écrasables). */
  /* Styles : catalog.css (lot W3) les habille avec les jetons v3. On garde ici un
     socle à spécificité nulle, en jetons uniquement, au cas où la feuille manquerait. */
  (function injectCss() {
    if (document.getElementById("bub-state-css")) return;
    const st = document.createElement("style");
    st.id = "bub-state-css";
    st.textContent =
      ":where(.bub .bub-watched){position:absolute;right:5px;bottom:5px;width:18px;height:18px;border-radius:50%;background:var(--cv-watched);color:var(--cv-watched-ink);display:flex;align-items:center;justify-content:center;pointer-events:none;z-index:2}" +
      ":where(.bub-progress){position:absolute;left:5px;right:5px;bottom:5px;height:3px;border-radius:2px;background:var(--cv-progress-track-on-image);overflow:hidden;pointer-events:none;z-index:2}" +
      ":where(.bub-progress > i){display:block;height:100%;background:var(--cv-accent)}";
    (document.head || document.documentElement).appendChild(st);
  })();
  function isWatched(it) { return !!it && (it.watched === true || it.watch_status === "watched"); }
  function progressPct(type, it) {
    if (type !== "movie" || !it || !it.file_path || typeof _progressPctFor !== "function") return 0;
    try { return +_progressPctFor(it.file_path) || 0; } catch (_) { return 0; }
  }
  function applyTileState(type, el, it) {
    const w = isWatched(it);
    const pct = w ? 0 : progressPct(type, it);
    const sig = (w ? "w" : "-") + pct;
    if (el.dataset.cs === sig) return;           // rien n'a changé → aucune écriture DOM
    el.dataset.cs = sig;
    el.classList.toggle("bub-is-watched", w);
    let badge = el.querySelector(".bub-watched");
    if (w && !badge) {
      badge = document.createElement("span");
      badge.className = "bub-watched card-watched";
      badge.title = tr("Vu"); badge.setAttribute("aria-hidden", "true");
      badge.innerHTML = '<svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><polyline points="20 6 9 17 4 12"/></svg>';
      el.appendChild(badge);
    } else if (!w && badge) badge.remove();
    let bar = el.querySelector(".bub-progress");
    if (pct > 0) {
      if (!bar) { bar = document.createElement("div"); bar.className = "bub-progress"; bar.appendChild(document.createElement("i")); el.appendChild(bar); }
      bar.firstChild.style.width = pct + "%";
    } else if (bar) bar.remove();
  }
  function syncStates(st) {
    if (!st || !st.tiles) return;
    for (const el of st.tiles) { const it = st.byKey.get(el.dataset.k); if (it) applyTileState(st.type, el, it); }
  }

  /* ── Lentille de verre (créée une fois, partagée) ─────────────────────────*/
  function ensureLens() {
    if (lens) return;
    lens = document.createElement("div");
    lens.id = "bub-lens";
    lens.className = "bl-hidden";
    lens.innerHTML = `
      <div class="bl-tilt">
        <div class="bl-poster"><img class="bl-img" alt="" decoding="async" /><div class="bl-badges"></div></div>
        <div class="bl-info">
          <div class="bl-title" data-no-tr></div>
          <div class="bl-meta"></div>
          <div class="bl-genres"></div>
          <div class="bl-desc" data-no-tr></div>
          <div class="bl-actions">
            <button class="bl-play"><svg viewBox="0 0 24 24" fill="currentColor" width="15" height="15"><polygon points="6,4 20,12 6,20"/></svg> ${tr("Lire")}</button>
            <button class="bl-fav" title="${tr("Ma liste")}"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" width="15" height="15"><line x1="12" y1="5" x2="12" y2="19"/><line x1="5" y1="12" x2="19" y2="12"/></svg></button>
            <button class="bl-more" title="${tr("Détails")}"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" width="15" height="15"><circle cx="12" cy="12" r="9"/><path d="M12 11v6M12 7.5v.5"/></svg></button>
          </div>
        </div>
        <div class="bl-light"></div>
        <div class="bl-sheen"></div>
      </div>`;
    document.body.appendChild(lens);
    lensTilt = lens.querySelector(".bl-tilt");
    lens.addEventListener("mouseenter", () => clearTimeout(hideT));
    lens.addEventListener("mouseleave", scheduleHide);
    lens.addEventListener("mousemove", onLensMove);
    window.addEventListener("scroll", () => { if (lens && !lens.classList.contains("bl-hidden")) hideNow(); }, true);
    window.addEventListener("resize", () => { mounted.forEach(c => { const s = wallState.get(c); if (s) s.centers = null; }); hideNow(); });
  }

  /* lumière + tilt 3D qui suivent le curseur sur la lentille */
  function onLensMove(e) {
    if (!lensTilt) return;
    const r = lensTilt.getBoundingClientRect();
    if (!r.width) return;
    const px = (e.clientX - r.left) / r.width - 0.5;
    const py = (e.clientY - r.top) / r.height - 0.5;
    lensTilt.style.transform = `rotateX(${(-py * 8).toFixed(2)}deg) rotateY(${(px * 11).toFixed(2)}deg) scale(1.012)`;
    lens.style.setProperty("--lx", ((px + 0.5) * 100).toFixed(1) + "%");
    lens.style.setProperty("--ly", ((py + 0.5) * 100).toFixed(1) + "%");
  }

  function scheduleHide() { clearTimeout(hideT); hideT = setTimeout(hideLens, 190); }

  function hideLens() {
    if (!lens || lens.classList.contains("bl-hidden")) return;
    lens.classList.add("bl-out");
    setTimeout(hideNow, 230);
  }
  function hideNow() {
    clearTimeout(dwellT); clearTimeout(hideT);
    if (lens) { lens.classList.add("bl-hidden"); lens.classList.remove("bl-out", "bl-deploy", "bl-anim"); if (lensTilt) lensTilt.style.transform = ""; }
    if (hoverEl) hoverEl.classList.remove("bub-under");
    if (curSt) {
      curSt.container.classList.remove("bub-focus");
      // filet : aucune tuile ne doit rester masquée (sinon elle apparaît noire)
      curSt.container.querySelectorAll(".bub-under").forEach(e => e.classList.remove("bub-under"));
    }
    hoverEl = null; hoverKey = null;
  }

  function deployThen(fn) {
    if (!lens) { fn(); return; }
    lens.classList.add("bl-deploy");
    setTimeout(() => { hideNow(); try { fn(); } catch (_) {} }, 190);
  }

  function openIt(st, key, it) {
    deployThen(() => {
      if (st.type === "movie") { if (typeof openMovieDetail === "function") openMovieDetail(key); }
      else if (typeof openSeriesDetail === "function") openSeriesDetail(key);
    });
  }

  /* ── Ouverture de la lentille sur une bulle (FLIP : part de la tuile) ─────*/
  function showLens(st, tile) {
    ensureLens();
    const key = tile.dataset.k;
    const it = st.byKey.get(key);
    if (!it) return;
    if (hoverEl && hoverEl !== tile) hoverEl.classList.remove("bub-under");   // nettoie la tuile précédente (sinon elle reste noire)
    curSt = st; hoverEl = tile; hoverKey = key;

    /* contenu — affiche INSTANTANÉE : on réutilise l'image déjà chargée de la
       tuile (aucune attente), puis on remplace par la HD dès qu'elle est prête */
    const blImg = lens.querySelector(".bl-img");
    const tImg  = tile.querySelector(".bub-img");
    blImg.style.visibility = "";
    blImg.onerror = function () { blImg.style.visibility = "hidden"; };   // le fond verre du tilt prend le relais
    blImg.src = (tImg && tImg.style.display !== "none" && (tImg.currentSrc || tImg.src)) || API.imageUrl(it.poster_path, "w154") || "";
    const hiUrl = API.imageUrl(it.poster_path, "w500");
    if (hiUrl) {
      const hi = new Image();
      hi.onload = () => { if (hoverKey === key) blImg.src = hiUrl; };
      hi.src = hiUrl;
    }
    lens.querySelector(".bl-title").textContent = st.type === "movie" ? (it.title || it.title_guess || "") : (it.name || "");
    const year = it.year || (it.first_air_date ? String(it.first_air_date).slice(0, 4) : "");
    const dur  = st.type === "movie"
      ? (it.runtime && typeof fmtRuntime === "function" ? fmtRuntime(it.runtime) : "")
      : (it.number_of_seasons ? trn(it.number_of_seasons, "{n} saison", "{n} saisons") : "");
    const note = it.vote_average > 0 ? "★ " + (+it.vote_average).toFixed(1) : "";
    lens.querySelector(".bl-meta").textContent = [year, dur].filter(Boolean).join("  ·  ");
    lens.querySelector(".bl-genres").innerHTML = (Array.isArray(it.genres) ? it.genres.slice(0, 3) : [])
      .map(g => `<span class="bl-g">${_esc(g.name || g)}</span>`).join("");
    lens.querySelector(".bl-desc").textContent = it.overview || "";

    /* badges (note, qualité, HDR/Atmos, favori, vu) — on ne montre la qualité
       QUE si elle est réellement HD/4K : « SD » = juste « pas de tag résolution
       dans le nom de fichier » (défaut serveur, faux pour la plupart) → masqué. */
    const fp = String(it.file_path || "");
    const badges = [];
    if (note) badges.push(`<span class="bl-b gold">${note}</span>`);
    if (it.quality && /^(4K|2160p|1080p|720p)$/i.test(it.quality)) badges.push(`<span class="bl-b hd">${_esc(it.quality)}</span>`);
    if (/\bhdr\b|dolby.?vision|\bdovi\b/i.test(fp)) badges.push(`<span class="bl-b">HDR</span>`);
    if (/atmos|truehd|\bdts.?hd\b/i.test(fp)) badges.push(`<span class="bl-b">ATMOS</span>`);
    if (it.favorite) badges.push(`<span class="bl-b pink">♥</span>`);
    if (isWatched(it)) badges.push(`<span class="bl-b ok">✓ ${tr("Vu")}</span>`);
    else {
      const pct = progressPct(st.type, it);
      if (pct > 0) badges.push(`<span class="bl-b">${tr("{n} %", { n: pct })}</span>`);
    }
    lens.querySelector(".bl-badges").innerHTML = badges.join("");

    /* actions */
    const favBtn = lens.querySelector(".bl-fav");
    favBtn.style.display = st.type === "movie" ? "" : "none";
    favBtn.classList.toggle("on", !!it.favorite);
    favBtn.onclick = async (e) => {
      e.stopPropagation();
      if (st.type !== "movie" || !it.file_path) return;
      const nv = !it.favorite;
      it.favorite = nv;
      favBtn.classList.toggle("on", nv);
      try {
        await API.toggleFavorite(it.file_path, nv);
        if (typeof toast === "function") toast(nv ? tr("Ajouté à Ma liste") : tr("Retiré de Ma liste"));
      } catch (_) {
        // Refus (session expirée, réseau…) : on annule la bascule optimiste.
        it.favorite = !nv;
        favBtn.classList.toggle("on", !nv);
        if (typeof toast === "function") toast(tr("Impossible de modifier Ma liste"), "error");
      }
    };
    lens.querySelector(".bl-play").onclick = (e) => {
      e.stopPropagation();
      deployThen(() => {
        if (st.type === "movie") { if (typeof playMovie === "function") playMovie(it); }
        else if (typeof openSeriesDetail === "function") openSeriesDetail(key);
      });
    };
    lens.querySelector(".bl-more").onclick   = (e) => { e.stopPropagation(); openIt(st, key, it); };
    lens.querySelector(".bl-poster").onclick = () => openIt(st, key, it);
    lens.querySelector(".bl-title").onclick  = () => openIt(st, key, it);

    /* position (clampée au viewport) + FLIP depuis la tuile */
    const rect = tile.getBoundingClientRect();
    lens.classList.remove("bl-hidden", "bl-out", "bl-deploy", "bl-anim");
    lens.style.visibility = "hidden";
    lens.style.width = Math.min(LENS_W, window.innerWidth * 0.72) + "px";
    const h = lens.offsetHeight || 480;
    const w = lens.offsetWidth || LENS_W;
    let x = rect.left + rect.width / 2 - w / 2;
    let y = rect.top + rect.height / 2 - h / 2;
    x = Math.max(10, Math.min(x, window.innerWidth - w - 10));
    y = Math.max(10, Math.min(y, window.innerHeight - h - 10));
    lens.style.left = x + "px";
    lens.style.top  = y + "px";
    const dx = (rect.left + rect.width / 2) - (x + w / 2);
    const dy = (rect.top + rect.height / 2) - (y + h / 2);
    const s  = Math.max(0.12, rect.width / w);
    lens.style.transition = "none";
    lens.style.transform  = `translate(${dx.toFixed(1)}px, ${dy.toFixed(1)}px) scale(${s.toFixed(3)})`;
    lens.style.opacity    = "0.35";
    lens.style.visibility = "";
    void lens.offsetWidth;                       // reflow → la transition rejoue
    lens.style.transition = "";
    lens.style.transform  = "";
    lens.style.opacity    = "";
    lens.classList.add("bl-anim");               // rejoue les entrées de texte/badges
    /* filet : quoi qu'il arrive la lentille finit posée */
    setTimeout(() => { if (lens && !lens.classList.contains("bl-hidden")) { lens.style.transform = ""; lens.style.opacity = ""; } }, 650);

    tile.classList.add("bub-under");
    st.container.classList.add("bub-focus");
  }

  /* ── Effet MAGNÉTIQUE : les bulles proches du curseur s'écartent (liquide) ─*/
  function processMag() {
    magRaf = null;
    const st = curMagSt; if (!st || coarse) return;
    // PERF : sur une grande grille (biblio complète), itérer ~1180 centres à CHAQUE
    // frame de souris fait ramer. L'effet magnétique est réservé aux petits ensembles
    // (rangées d'accueil) ; au-delà de 300 tuiles on le désactive.
    if (st.tiles && st.tiles.length > 300) return;
    if (!st.centers) cacheCenters(st);
    const rect = st.container.getBoundingClientRect();
    const mx = lastMX - rect.left, my = lastMY - rect.top;
    const R2 = R_MAG * R_MAG;
    for (const c of st.centers) {
      const dx = c.x - mx, dy = c.y - my;
      const d2 = dx * dx + dy * dy;
      if (d2 < R2 && c.el !== hoverEl && c.el !== overTile) {   // jamais la bulle survolée
        const d = Math.sqrt(d2) || 1;
        const t = 1 - d / R_MAG;
        c.el.style.setProperty("--px", (dx / d * F_MAG * t).toFixed(1) + "px");
        c.el.style.setProperty("--py", (dy / d * F_MAG * t).toFixed(1) + "px");
        st.pushed.add(c.el);
      } else if (st.pushed.has(c.el)) {
        c.el.style.setProperty("--px", "0px");
        c.el.style.setProperty("--py", "0px");
        st.pushed.delete(c.el);
      }
    }
  }
  let curMagSt = null;
  function cacheCenters(st) {
    st.centers = st.tiles.map(el => ({ el, x: el.offsetLeft + el.offsetWidth / 2, y: el.offsetTop + el.offsetHeight / 2 }));
  }
  function resetMag(st) {
    if (!st) return;
    st.pushed.forEach(el => { el.style.setProperty("--px", "0px"); el.style.setProperty("--py", "0px"); });
    st.pushed.clear();
  }

  /* ── Délégation d'événements (une seule fois par conteneur) ───────────────*/
  function bindWall(container) {
    if (container.__bubBound) return;
    container.__bubBound = true;
    container.addEventListener("mouseover", (e) => {
      const st = wallState.get(container); if (!st) return;
      const b = e.target.closest(".bub");
      if (!b || !container.contains(b)) return;
      if (e.relatedTarget && b.contains(e.relatedTarget)) return;
      overTile = b;
      b.style.setProperty("--px", "0px");             // la bulle survolée revient au centre (pas de poussée)
      b.style.setProperty("--py", "0px");
      st.pushed.delete(b);
      clearTimeout(hideT); clearTimeout(dwellT);
      const itPre = st.byKey.get(b.dataset.k);        // précharge la HD tout de suite
      if (itPre && itPre.poster_path) { const p = new Image(); p.src = API.imageUrl(itPre.poster_path, "w500"); }
      dwellT = setTimeout(() => showLens(st, b), DWELL);
    });
    container.addEventListener("mouseout", (e) => {
      const b = e.target.closest(".bub");
      if (!b) return;
      if (e.relatedTarget && (b.contains(e.relatedTarget) || (lens && lens.contains(e.relatedTarget)))) return;
      if (overTile === b) overTile = null;
      clearTimeout(dwellT);
      scheduleHide();
    });
    container.addEventListener("keydown", (e) => {
      const st = wallState.get(container); if (!st) return;
      const b = e.target.closest && e.target.closest(".bub");
      if (!b || !container.contains(b)) return;
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); b.click(); return; }
      if (e.defaultPrevented) return;                 // mode TV : tv-nav.js a déjà déplacé le focus
      const d = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: "up", ArrowDown: "down" }[e.key];
      if (d == null) return;
      const tiles = st.tiles.filter(t => t.isConnected);
      const i = tiles.indexOf(b);
      let j = i + (typeof d === "number" ? d : 0);
      if (typeof d === "string") {
        // voisin le plus proche verticalement (mosaïque « dense » : pas de colonnes fixes)
        const r = b.getBoundingClientRect(), cx = r.left + r.width / 2;
        let best = -1, bestD = Infinity;
        tiles.forEach((t, k) => {
          const q = t.getBoundingClientRect();
          const dy = d === "down" ? q.top - r.bottom : r.top - q.bottom;
          if (dy < -2) return;
          const dist = dy * 4 + Math.abs(q.left + q.width / 2 - cx);
          if (dist < bestD) { bestD = dist; best = k; }
        });
        j = best;
      }
      if (j < 0 || j >= tiles.length || j === i) return;
      e.preventDefault();
      b.tabIndex = -1; tiles[j].tabIndex = 0; tiles[j].focus(); tiles[j].scrollIntoView({ block: "nearest" });
    });
    container.addEventListener("click", (e) => {
      const st = wallState.get(container); if (!st) return;
      const b = e.target.closest(".bub");
      if (!b) return;
      const it = st.byKey.get(b.dataset.k);
      if (!it) return;
      if (st.type === "movie") { if (typeof openMovieDetail === "function") openMovieDetail(b.dataset.k); }
      else if (typeof openSeriesDetail === "function") openSeriesDetail(b.dataset.k);
    });
    if (!coarse) {
      container.addEventListener("mousemove", (e) => {
        const st = wallState.get(container); if (!st) return;
        curMagSt = st; lastMX = e.clientX; lastMY = e.clientY;
        if (!magRaf) magRaf = requestAnimationFrame(processMag);
      });
      container.addEventListener("mouseleave", () => resetMag(wallState.get(container)));
    }
  }

  /* ── Construction du mur ──────────────────────────────────────────────────*/
  function build(container, items, type) {
    container.classList.add("bub-wall");
    container.innerHTML = "";
    const frag = document.createDocumentFragment();
    const tiles = [];
    const byKey = new Map();
    const elByKey = new Map();          // clé → bulle (mise à jour ciblée, BubbleWall.refresh)
    items.forEach((it, i) => {
      const key = type === "movie" ? it.file_path : it.show_key;
      if (!key || !it.poster_path) return;
      byKey.set(key, it);
      const el = document.createElement("div");
      const big = (i % 23 === 7) || (i % 31 === 19);      // quelques grandes tuiles → mosaïque
      el.className = "bub" + (big ? " b2" : "");
      el.dataset.k = key;
      // Accessibilité : tuile = lien focalisable, nommée par son titre (roving tabindex).
      el.setAttribute("role", "link");
      el.tabIndex = tiles.length === 0 ? 0 : -1;
      const ttl = type === "movie" ? (it.title || it.title_guess || "") : (it.name || "");
      const yr = it.year || (it.first_air_date ? String(it.first_air_date).slice(0, 4) : "");
      el.setAttribute("aria-label", [ttl, yr, isWatched(it) ? tr("vu") : ""].filter(Boolean).join(", "));
      /* désalignement organique + flottement propre à chaque bulle */
      el.style.setProperty("--orot", (((i * 2654435761) % 100) / 100 * 2.2 - 1.1).toFixed(2) + "deg");
      el.style.setProperty("--fd",   (6 + ((i * 40503) % 35) / 10) + "s");
      el.style.setProperty("--fdel", "-" + ((i * 9301) % 6000) + "ms");
      el.style.setProperty("--d",    Math.min(i * 3, 720) + "ms");
      const img = document.createElement("img");
      img.className = "bub-img";
      img.loading = "lazy"; img.decoding = "async"; img.alt = "";
      img.onerror = function () { el.classList.add("noimg"); img.style.display = "none"; };  // poster manquant → tuile propre
      img.src = API.imageUrl(it.poster_path, big ? "w342" : "w154");
      el.appendChild(img);
      applyTileState(type, el, it);
      elByKey.set(key, el);
      frag.appendChild(el);
      tiles.push(el);
    });
    container.appendChild(frag);
    bindWall(container);
    mounted.add(container);
    return { container, type, tiles, byKey, elByKey, centers: null, pushed: new Set(), sig: "" };
  }

  /* ── Filtre (recherche / genre / filtres avancés) : les résultats restent
     nets, le reste s'estompe et recule — réorganisation « liquide ». ───────*/
  function applyFilter(st, matched) {
    const partial = matched && matched.size > 0 && matched.size < st.tiles.length;
    const none    = matched && matched.size === 0;
    st.container.classList.toggle("flt", !!(partial || none));
    if (partial || none) {
      for (const el of st.tiles) el.classList.toggle("on", matched.has(el.dataset.k));
    } else {
      for (const el of st.tiles) el.classList.remove("on");
    }
    if (hoverKey && st.byKey && !st.byKey.has(hoverKey)) hideNow();
  }

  /* ── API publique ─────────────────────────────────────────────────────────*/
  window.BubbleWall = {
    _invalid: false,
    invalidate() { this._invalid = true; },
    mount(container, items, type, matchedKeys) {
      if (!container) return;
      const sort = (typeof _librarySort !== "undefined") ? _librarySort : "az";
      const sig  = type + "|" + sort + "|" + items.length;
      let st = wallState.get(container);
      const needBuild = this._invalid || !st || st.sig !== sig ||
                        container.childElementCount === 0 || !container.classList.contains("bub-wall");
      this._invalid = false;
      if (needBuild) {
        hideNow();
        st = build(container, items, type);
        st.sig = sig;
        wallState.set(container, st);
      } else {
        // Mur réutilisé : les objets ont pu changer (catalogue rechargé) et leur état
        // « vu » / progression aussi → on rafraîchit sur place (écritures DOM
        // seulement là où quelque chose a changé).
        items.forEach(it => { const k = type === "movie" ? it.file_path : it.show_key; if (k && st.byKey.has(k)) st.byKey.set(k, it); });
        syncStates(st);
      }
      applyFilter(st, matchedKeys || null);
    },
    // Remet à jour une bulle (film : file_path ; série : show_key) ou toutes.
    refresh(key) {
      mounted.forEach(c => {
        const st = wallState.get(c);
        if (!st || !c.isConnected) return;
        if (!key) { syncStates(st); return; }
        const it = st.byKey.get(key);
        if (!it) return;
        const el = st.elByKey && st.elByKey.get(key);
        if (el) applyTileState(st.type, el, it);
      });
    },
  };
  // Titre terminé au retour du lecteur (app.js, cache-07) → bulle à jour.
  window.addEventListener("cv:watched", e => {
    const fp = e && e.detail && e.detail.file_path;
    window.BubbleWall.refresh(fp || null);
  });
})();
