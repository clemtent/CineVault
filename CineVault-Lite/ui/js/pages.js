/* pages.js — pages principales et fiches (films, séries, TMDB). */
"use strict";

const loadingHtml = '<div class="page"><div class="loading"><div class="spinner"></div></div></div>';

/* ── Accueil ─────────────────────────────────────────────────────────────── */
async function pageHome(view) {
  view.innerHTML = loadingHtml;
  const [home, prog, recs, trend] = await Promise.all([
    API.get("/api/home").catch(() => ({})),
    API.get("/api/in-progress").catch(() => []),
    API.get("/api/recommendations").catch(() => ({})),
    API.get("/api/trending").catch(() => ({})),
  ]);
  Store.loadSeries().catch(() => {});
  view.innerHTML = "";
  const featured = (home.featured || []).filter(m => m.backdrop_path);
  const hero = featured[Math.floor(Math.random() * Math.min(featured.length, 6))];
  if (hero) view.appendChild(heroBlock(hero));
  const rows = h(`<div class="rows${hero ? "" : " flat"}"></div>`);
  view.appendChild(rows);
  const add = r => { if (r) rows.appendChild(r); };
  const resume = Array.isArray(prog) ? prog : (prog.items || []);
  add(row("Reprendre", resume.map(cardResume)));
  add(row("Nouveaux épisodes", (home.new_episodes || []).map(e => {
    const el = h(`<div class="card wide" tabindex="0"><img src="${esc(API.img(e.still_path || e.backdrop_path, "w780"))}" loading="lazy" alt=""><div class="cap">${esc(e.show_name)}<small>${epCode(e.season_number, e.episode_number)} · ${esc(e.episode_title || "")}</small></div><span class="tagnew">NOUVEAU</span></div>`);
    el.onclick = () => openSeries(e.show_key, { name: e.show_name, backdrop_path: e.backdrop_path, poster_path: e.poster_path });
    return el;
  })));
  const fav = (Store.movies || []).filter(m => m.favorite);
  if (fav.length) add(row("Ma liste", fav.slice(0, 30).map(m => cardMovie(m)), { more: "#/mylist" }));
  add(row("Tendances cette semaine — Films", (trend.movies || []).slice(0, 10).map(t => cardTmdb(t, "movie"))));
  (recs.rows || []).slice(0, 3).forEach(r => add(row(r.title || ("Parce que tu as regardé " + (r.source || r.because || "")), (r.items || []).map(m => m.show_key ? cardSeries(m) : cardMovie(m)))));
  add(row("À la une", featured.slice(0, 20).map(m => cardMovie(m, { wide: true }))));
  const genres = home.genres || Object.entries(home.by_genre || {}).map(([name, items]) => ({ name, items }));
  genres.forEach(g => add(row(g.name, (g.items || []).map(m => cardMovie(m)), { more: "#/movies?g=" + encodeURIComponent(g.name) })));
  add(row("Tendances cette semaine — Séries", (trend.shows || []).slice(0, 10).map(t => cardTmdb(t, "tv"))));
  if (!rows.children.length) rows.appendChild(h('<div class="page"><div class="empty">Rien à afficher pour le moment.</div></div>'));
}
function heroBlock(m) {
  const logo = m.logo_path ? `<img class="hero-logo" src="${esc(API.img(m.logo_path, "w500"))}" alt="${esc(m.title)}">` : `<h1 class="hero-title">${esc(m.title)}</h1>`;
  const el = h(`<section class="hero">
    <img class="hero-img" src="${esc(API.img(m.backdrop_path, "w1280"))}" alt="">
    <div class="hero-body">${logo}
      <div class="hero-meta">${m.vote_average ? `<span class="match">${Math.round(m.vote_average * 10)} % apprécié</span>` : ""}${m.year ? `<span>${esc(m.year)}</span>` : ""}${m.certification ? `<span class="badge">${esc(m.certification)}</span>` : ""}${m.runtime ? `<span>${fmtMin(m.runtime)}</span>` : ""}</div>
      <p class="hero-text">${esc(m.overview || "")}</p>
      <div class="row-btns"><button class="btn btn-primary" data-a="play">${ICON.play} Lecture</button><button class="btn" data-a="info">${ICON.info} Plus d'infos</button><button class="btn" data-a="random">Au hasard</button></div>
    </div></section>`);
  $("[data-a=play]", el).onclick = () => Player.playMovie(m);
  $("[data-a=info]", el).onclick = () => openMovie(m.file_path, m);
  $("[data-a=random]", el).onclick = () => Store.loadMovies().then(surpriseMe);
  const logoImg = $(".hero-logo", el);
  if (logoImg) logoImg.onerror = () => logoImg.replaceWith(h(`<h1 class="hero-title">${esc(m.title)}</h1>`));
  return el;
}

/* ── Catalogues ──────────────────────────────────────────────────────────── */
async function pageCatalog(view, params, kind) {
  view.innerHTML = loadingHtml;
  let items;
  try { items = kind === "movies" ? await Store.loadMovies() : await Store.loadSeries(); }
  catch (e) { view.innerHTML = `<div class="page"><div class="empty">Impossible de charger le catalogue (${esc(e.message)}).</div></div>`; return; }
  const allGenres = new Map();
  items.forEach(x => genresOf(x).forEach(g => allGenres.set(g, (allGenres.get(g) || 0) + 1)));
  const genres = [...allGenres.entries()].sort((a, b) => b[1] - a[1]).map(([g]) => g);
  const g0 = params.get("g") || "";
  view.innerHTML = `<div class="page">
    <div class="page-head"><h1 class="page-title">${kind === "movies" ? "Films" : "Séries"}</h1>
      <select class="select" id="cgenre"><option value="">Tous les genres</option>${genres.map(g => `<option ${g === g0 ? "selected" : ""}>${esc(g)}</option>`).join("")}</select>
      <select class="select" id="csort"><option value="added">Ajoutés récemment</option><option value="title">Titre A → Z</option><option value="year">Année (récents)</option><option value="rating">Mieux notés</option></select>
      <select class="select" id="cseen"><option value="">Tous</option><option value="unseen">Non vus</option><option value="seen">Déjà vus</option></select>
      <input class="input" id="cfilter" placeholder="Filtrer" style="max-width:220px;padding:7px 12px">
      ${kind === "movies" ? '<button class="btn btn-sm" id="crandom">Au hasard</button>' : ""}<span class="count" id="ccount"></span></div>
    <div id="cgrid"></div></div>`;
  const sortEl = $("#csort", view);
  sortEl.value = Lite.pref("sort_" + kind, "added");
  let shown = [];
  const rnd = $("#crandom", view); if (rnd) rnd.onclick = () => surpriseMe(shown);
  const draw = () => {
    const g = $("#cgenre", view).value, f = norm($("#cfilter", view).value), seen = $("#cseen", view).value, s = sortEl.value;
    let list = items.filter(x => (!g || genresOf(x).includes(g)) && (!f || norm(x.title || x.name).includes(f)));
    if (seen) list = list.filter(x => kind === "movies" ? ((x.watch_status === "watched") === (seen === "seen")) : (!!x.watched === (seen === "seen")));
    const yr = x => Number(x.year || String(x.first_air_date || "").slice(0, 4)) || 0;
    const cmp = {
      added: (a, b) => (Number(b.added_at) || 0) - (Number(a.added_at) || 0),
      title: (a, b) => String(a.title || a.name).localeCompare(String(b.title || b.name), "fr"),
      year: (a, b) => yr(b) - yr(a),
      rating: (a, b) => (b.vote_average || 0) - (a.vote_average || 0),
    }[s];
    list = list.slice().sort(cmp);
    shown = list;
    $("#ccount", view).textContent = `${list.length} titre${list.length > 1 ? "s" : ""}`;
    lazyGrid($("#cgrid", view), list, x => kind === "movies" ? cardMovie(x) : cardSeries(x));
  };
  ["#cgenre", "#cseen"].forEach(s => { $(s, view).onchange = draw; });
  sortEl.onchange = () => { Lite.setPref("sort_" + kind, sortEl.value); draw(); };
  let t = 0; $("#cfilter", view).oninput = () => { clearTimeout(t); t = setTimeout(draw, 150); };
  draw();
}

async function pageMyList(view) {
  view.innerHTML = loadingHtml;
  const [movies, series] = await Promise.all([Store.loadMovies(true).catch(() => []), Store.loadSeries(true).catch(() => [])]);
  const fm = movies.filter(m => m.favorite), fs = series.filter(s => s.favorite);
  view.innerHTML = `<div class="page"><h1 class="page-title">Ma liste</h1><div id="lst"></div></div>`;
  const items = [...fs.map(s => ({ s })), ...fm.map(m => ({ m }))];
  if (!items.length) { $("#lst", view).innerHTML = '<div class="empty">Ta liste est vide. Ajoute des films et des séries avec le bouton « + ».</div>'; return; }
  lazyGrid($("#lst", view), items, x => x.m ? cardMovie(x.m) : cardSeries(x.s));
}

/* ── Fiche film ──────────────────────────────────────────────────────────── */
async function openMovie(path, hint) {
  if (!path) return;
  const base = Object.assign({}, Store.movie(path) || {}, hint || {});
  Modal.open(h(`<div>${detailSkeleton(base)}</div>`));
  let d = {};
  try { d = await API.get(`/api/movies/detail?path=${encodeURIComponent(path)}`); } catch (_) { d = base; }
  if ($("#modal").hidden) return;
  const m = Object.assign({}, base, d);
  const prog = await API.get(`/api/movies/progress?path=${encodeURIComponent(path)}`, { timeout: 5000 }).catch(() => null);
  const resume = prog && !prog.finished && prog.position > 20 ? prog.position : 0;
  const year = m.year || String(m.release_date || "").slice(0, 4);
  const genres = genresOf(m);
  const el = h(`<div>
    <button class="m-close" data-close>${ICON.close}</button>
    <div class="m-hero"><img class="bd" src="${esc(API.img(m.backdrop_path || m.poster_path, "w1280"))}" alt="">
      <div class="m-hero-body">${m.logo_path ? `<img class="m-logo" src="${esc(API.img(m.logo_path, "w500"))}" alt="${esc(m.title)}">` : `<h2 class="m-title">${esc(m.title)}</h2>`}
        ${resume && m.runtime ? `<div class="m-progress"><i style="width:${Math.min(100, resume / (m.runtime * 60) * 100)}%"></i></div>` : ""}
        <div class="row-btns">
          <button class="btn btn-primary" data-a="play">${ICON.play} ${resume ? "Reprendre à " + fmtTime(resume) : "Lecture"}</button>
          ${resume ? `<button class="btn" data-a="restart">Depuis le début</button>` : ""}
          <button class="btn-round ${m.favorite ? "on" : ""}" data-a="fav" title="Ma liste">${m.favorite ? ICON.check : ICON.plus}</button>
          <button class="btn-round ${m.watch_status === "watched" ? "on" : ""}" data-a="seen" title="Marquer comme vu">${ICON.eye}</button>
          <button class="btn-round" data-a="trailer" title="Bande-annonce">${ICON.trailer}</button>
        </div></div></div>
    <div class="m-body"><div class="m-cols"><div>
      <div class="m-meta">${m.vote_average || m.tmdb_vote ? `<span class="match">${Math.round((m.tmdb_vote || m.vote_average) * 10)} % apprécié</span>` : ""}${year ? `<span>${esc(year)}</span>` : ""}${m.certification ? `<span class="badge">${esc(m.certification)}</span>` : ""}${m.runtime ? `<span>${fmtMin(m.runtime)}</span>` : ""}${m.quality ? `<span class="badge">${esc(m.quality)}</span>` : ""}</div>
      ${m.tagline ? `<p class="m-tagline">${esc(m.tagline)}</p>` : ""}
      <p class="m-overview">${esc(m.overview || "Pas de résumé.")}</p></div>
      <div class="m-side">
        ${(m.cast || []).length ? `<div><span>Distribution : </span><b>${esc(m.cast.slice(0, 5).map(c => c.name).join(", "))}</b></div>` : ""}
        ${genres.length ? `<div><span>Genres : </span><b>${esc(genres.join(", "))}</b></div>` : ""}
        ${m.director ? `<div><span>Réalisation : </span><b>${esc(m.director)}</b></div>` : ""}
        ${m.original_title && m.original_title !== m.title ? `<div><span>Titre original : </span><b>${esc(m.original_title)}</b></div>` : ""}
      </div></div>
      ${(m.cast || []).length ? `<div class="m-section">${castHtml(m.cast)}</div>` : ""}
      <div class="m-section" id="msim"></div>
    </div></div>`);
  $("[data-a=play]", el).onclick = () => Player.playMovie(m, resume);
  const rs = $("[data-a=restart]", el); if (rs) rs.onclick = () => Player.playMovie(m, 0);
  $("[data-a=fav]", el).onclick = async e => {
    const b = e.currentTarget; const on = !b.classList.contains("on");
    b.classList.toggle("on", on); b.innerHTML = on ? ICON.check : ICON.plus;
    await API.post("/api/movies/favorite", { file_path: path, favorite: on }).catch(() => toast("Échec"));
    const sm = Store.movie(path); if (sm) sm.favorite = on;
    toast(on ? "Ajouté à Ma liste" : "Retiré de Ma liste");
  };
  $("[data-a=seen]", el).onclick = async e => {
    const b = e.currentTarget; const on = !b.classList.contains("on");
    b.classList.toggle("on", on);
    await API.post("/api/movies/watch-status", { file_path: path, status: on ? "watched" : "" }).catch(() => toast("Échec"));
    const sm = Store.movie(path); if (sm) sm.watch_status = on ? "watched" : "";
    toast(on ? "Marqué comme vu" : "Marqué comme non vu");
  };
  $("[data-a=trailer]", el).onclick = () => playTrailer(m.tmdb_id, "movie", m.title);
  const lg = $(".m-logo", el); if (lg) lg.onerror = () => lg.replaceWith(h(`<h2 class="m-title">${esc(m.title)}</h2>`));
  const box = $("#modalbox"); box.innerHTML = ""; box.appendChild(el);
  const sim = (m.similar || []).filter(s => s.poster_path);
  if (sim.length) {
    const sec = $("#msim", el);
    sec.innerHTML = "<h3>Titres similaires</h3>";
    const g = h('<div class="sim-grid"></div>');
    sim.slice(0, 12).forEach(s => g.appendChild(cardTmdb(Object.assign({ media_type: "movie" }, s), "movie")));
    sec.appendChild(g);
  }
}
function detailSkeleton(b) {
  return `<button class="m-close" data-close>${ICON.close}</button><div class="m-hero">${b.backdrop_path ? `<img class="bd" src="${esc(API.img(b.backdrop_path, "w1280"))}" alt="">` : ""}<div class="m-hero-body"><h2 class="m-title">${esc(b.title || b.name || "")}</h2></div></div><div class="m-body"><div class="loading" style="min-height:200px"><div class="spinner"></div></div></div>`;
}
async function playTrailer(tmdbId, type, title) {
  if (!tmdbId) return toast("Pas de bande-annonce connue");
  toast("Recherche de la bande-annonce…");
  let d = null;
  try { d = await API.get(`/api/trailer${API.q({ tmdb_id: tmdbId, type, title })}`); } catch (_) {}
  const keys = [d && d.key, ...((d && d.candidates) || [])].filter(k => /^[A-Za-z0-9_-]{11}$/.test(String(k || "")));
  for (const k of keys.slice(0, 3)) {
    let ok = null;
    try { const r = await API.get(`/api/yt-stream/${k}`, { raw: true, timeout: 50000 }); ok = r.status === 200 && r.data && r.data.ok === true; } catch (_) {}
    if (ok === false) continue;
    Player.playUrl(API.withTk(`/api/trailer-proxy/${k}`), title, "Bande-annonce");
    return;
  }
  toast("Bande-annonce indisponible");
}

/* ── Fiche série ─────────────────────────────────────────────────────────── */
async function openSeries(key, hint) {
  if (!key) return;
  const base = Object.assign({}, Store.show(key) || {}, hint || {});
  Modal.open(h(`<div>${detailSkeleton(base)}</div>`));
  let d;
  try { d = await API.get(`/api/series/detail?key=${encodeURIComponent(key)}`); }
  catch (e) { $("#modalbox .m-body").innerHTML = `<div class="empty">Impossible de charger la série.</div>`; return; }
  if ($("#modal").hidden) return;
  const eps = (d.episodes || []).filter(e => e.file_path && !e.missing).sort((a, b) => (a.season_number - b.season_number) || (a.episode_number - b.episode_number));
  const seasons = [...new Set(eps.map(e => e.season_number))].sort((a, b) => a - b);
  const nu = d.next_up;
  const nuEp = nu && eps.find(e => e.file_path === nu.file_path);
  const startEp = nuEp || eps[0];
  const resume = nu && nu.in_progress && !nu.finished ? nu.position : 0;
  const showInfo = { show_key: key, name: d.name };
  const genres = genresOf(d);
  const creators = (d.creators || []).map(c => c.name || c).filter(Boolean);
  const playLabel = !startEp ? "Lecture" : resume ? `Reprendre ${epCode(startEp.season_number, startEp.episode_number)}` : (nuEp && nuEp !== eps[0] ? `Lire ${epCode(startEp.season_number, startEp.episode_number)}` : "Lecture");
  const el = h(`<div>
    <button class="m-close" data-close>${ICON.close}</button>
    <div class="m-hero"><img class="bd" src="${esc(API.img(d.backdrop_path || d.poster_path, "w1280"))}" alt="">
      <div class="m-hero-body">${d.logo_path ? `<img class="m-logo" src="${esc(API.img(d.logo_path, "w500"))}" alt="${esc(d.name)}">` : `<h2 class="m-title">${esc(d.name)}</h2>`}
        <div class="row-btns">
          ${startEp ? `<button class="btn btn-primary" data-a="play">${ICON.play} ${playLabel}</button>` : ""}
          <button class="btn-round ${d.favorite ? "on" : ""}" data-a="fav" title="Ma liste">${d.favorite ? ICON.check : ICON.plus}</button>
          <button class="btn-round" data-a="trailer" title="Bande-annonce">${ICON.trailer}</button>
        </div></div></div>
    <div class="m-body"><div class="m-cols"><div>
      <div class="m-meta">${d.vote_average ? `<span class="match">${Math.round(d.vote_average * 10)} % apprécié</span>` : ""}${d.first_air_date ? `<span>${esc(String(d.first_air_date).slice(0, 4))}</span>` : ""}<span>${seasons.length} saison${seasons.length > 1 ? "s" : ""}</span><span>${eps.length} épisodes</span></div>
      ${startEp && (resume || nuEp) ? `<div class="m-sub">${resume ? "Reprendre" : "Prochain"} : ${epCode(startEp.season_number, startEp.episode_number)} · ${esc(startEp.title || "")}</div>` : ""}
      <p class="m-overview">${esc(d.overview || "Pas de résumé.")}</p></div>
      <div class="m-side">
        ${genres.length ? `<div><span>Genres : </span><b>${esc(genres.join(", "))}</b></div>` : ""}
        ${creators.length ? `<div><span>Créée par : </span><b>${esc(creators.join(", "))}</b></div>` : ""}
      </div></div>
      <div class="m-section"><div class="ep-head"><h3 style="margin:0">Épisodes</h3>
        <div class="row-btns">${seasons.length > 1 ? `<select class="select" id="sseason">${seasons.map(s => `<option value="${s}">Saison ${s}</option>`).join("")}</select>` : `<span class="muted">Saison ${seasons[0] || 1}</span>`}<button class="btn btn-sm" id="sseenall">Saison vue</button></div></div>
        <div id="seps"></div></div>
      <div class="m-section" id="scast" hidden></div>
    </div></div>`);
  const drawSeason = s => {
    const list = eps.filter(e => e.season_number === s);
    const box = $("#seps", el); box.innerHTML = "";
    list.forEach(e => {
      const pct = e.progress_pct || (e.duration && e.position ? Math.round(e.position / e.duration * 100) : 0);
      const seen = e.watched || e.watch_status === "watched" || e.finished;
      const r = h(`<div class="ep ${nuEp && e.file_path === nuEp.file_path ? "current" : ""}">
        <div class="ep-n">${e.episode_number}</div>
        <div class="ep-img">${e.still_path ? `<img src="${esc(API.img(e.still_path, "w300"))}" loading="lazy" alt="">` : ""}${pct && !seen ? `<div class="bar"><i style="width:${pct}%"></i></div>` : ""}</div>
        <div><div class="ep-title"><div>${esc(e.title || "Épisode " + e.episode_number)}${seen ? '<span class="ep-seen">✓ Vu</span>' : ""}</div><span>${e.runtime ? fmtMin(e.runtime) : e.duration ? fmtMin(e.duration / 60) : ""}</span></div><div class="ep-text">${esc(e.overview || "")}</div></div></div>`);
      r.onclick = () => Player.playEpisode(e, showInfo, (!seen && e.position > 20) ? e.position : 0);
      box.appendChild(r);
    });
  };
  const sel = $("#sseason", el);
  const s0 = startEp ? startEp.season_number : seasons[0];
  if (sel) { sel.value = s0; sel.onchange = () => drawSeason(Number(sel.value)); }
  drawSeason(s0);
  $("#sseenall", el).onclick = async () => {
    const s = sel ? Number(sel.value) : s0;
    const paths = eps.filter(e => e.season_number === s).map(e => e.file_path);
    const r = await API.post("/api/watched/batch", { file_paths: paths, watched: true }).catch(() => null);
    toast(r && r.ok ? `Saison ${s} marquée comme vue` : "Échec");
    if (r && r.ok) openSeries(key, hint);
  };
  const pb = $("[data-a=play]", el); if (pb) pb.onclick = () => Player.playEpisode(startEp, showInfo, resume);
  $("[data-a=fav]", el).onclick = async e => {
    const b = e.currentTarget; const on = !b.classList.contains("on");
    b.classList.toggle("on", on); b.innerHTML = on ? ICON.check : ICON.plus;
    await API.post("/api/series/favorite", { show_key: key, favorite: on }).catch(() => toast("Échec"));
    const ss = Store.show(key); if (ss) ss.favorite = on;
    toast(on ? "Ajoutée à Ma liste" : "Retirée de Ma liste");
  };
  $("[data-a=trailer]", el).onclick = () => playTrailer(d.tmdb_id, "tv", d.name);
  const lg = $(".m-logo", el); if (lg) lg.onerror = () => lg.replaceWith(h(`<h2 class="m-title">${esc(d.name)}</h2>`));
  const box = $("#modalbox"); box.innerHTML = ""; box.appendChild(el);
  if (d.tmdb_id) API.get(`/api/series/cast?tmdb_id=${d.tmdb_id}`).then(c => {
    const sec = $("#scast", el);
    if (c && (c.cast || []).length) { sec.innerHTML = castHtml(c.cast); sec.hidden = false; }
  }).catch(() => {});
}

/* ── Fiche TMDB (titre absent de la bibliothèque → demande) ─────────────── */
function openTmdb(t, kind) {
  const type = kind === "tv" ? "tv" : "movie";
  const title = t.title || t.name || "";
  const el = h(`<div>
    <button class="m-close" data-close>${ICON.close}</button>
    <div class="m-hero"><img class="bd" src="${esc(API.img(t.backdrop_path || t.poster_path, "w1280"))}" alt=""><div class="m-hero-body"><h2 class="m-title">${esc(title)}</h2>
      <div class="row-btns"><button class="btn btn-gold" data-a="req">${ICON.plus} Demander ${type === "tv" ? "cette série" : "ce film"}</button><button class="btn" data-a="trailer">${ICON.trailer} Bande-annonce</button></div></div></div>
    <div class="m-body"><div class="m-meta">${t.year ? `<span>${esc(t.year)}</span>` : ""}${t.vote_average ? `<span class="match">${Math.round(t.vote_average * 10)} % apprécié</span>` : ""}<span class="badge">Pas encore dans la bibliothèque</span></div>
      <p class="m-overview">${esc(t.overview || "")}</p></div></div>`);
  $("[data-a=req]", el).onclick = () => sendRequest(t, type);
  $("[data-a=trailer]", el).onclick = () => playTrailer(t.tmdb_id, type, title);
  Modal.open(el);
}
async function sendRequest(t, type) {
  const body = { tmdb_id: t.tmdb_id, media_type: type, title: t.title || t.name, year: Number(t.year) || 0, poster_path: t.poster_path || "", overview: t.overview || "", original_title: t.original_title || "" };
  const r = await API.post("/api/requests", body, { raw: true }).catch(() => null);
  if (!r) return toast("Serveur injoignable");
  if (r.status >= 200 && r.status < 300 && r.data && r.data.ok) toast("Demande envoyée ✓");
  else toast((r.data && r.data.error) || "La demande n'a pas pu être envoyée");
}

/* ── Recherche ───────────────────────────────────────────────────────────── */
async function pageSearch(view, params) {
  const q = (params.get("q") || "").trim();
  $("#searchinput").value = q;
  view.innerHTML = `<div class="page"><h1 class="page-title">Résultats pour « ${esc(q)} »</h1><div id="sres">${loadingHtml}</div></div>`;
  if (q.length < 2) { $("#sres", view).innerHTML = '<div class="empty">Tape au moins 2 caractères.</div>'; return; }
  const nq = norm(q);
  const [movies, series, music, live] = await Promise.all([
    Store.loadMovies().catch(() => []), Store.loadSeries().catch(() => []),
    API.get(`/api/music/search?q=${encodeURIComponent(q)}`).catch(() => ({})),
    Pages.liveChannels().catch(() => []),
  ]);
  const match = s => norm(s).includes(nq);
  const fm = movies.filter(m => match(m.title) || match(m.original_title) || genresOf(m).some(match)).slice(0, 60);
  const fs = series.filter(s => match(s.name)).slice(0, 40);
  const fl = live.filter(c => match(c.name)).slice(0, 20);
  const box = $("#sres", view); box.innerHTML = "";
  const add = (title, cards) => { const r = row(title, cards); if (r) { r.querySelector(".row-head").style.padding = "0"; r.querySelector(".row-track").style.padding = "6px 0 14px"; box.appendChild(r); } };
  add("Films", fm.map(m => cardMovie(m)));
  add("Séries", fs.map(s => cardSeries(s)));
  add("Artistes", (music.artists || []).map(Music.cardArtist));
  add("Albums", (music.albums || []).map(Music.cardAlbum));
  if ((music.tracks || []).length) { box.appendChild(h("<h2>Titres</h2>")); box.appendChild(Music.trackTable(music.tracks.slice(0, 15))); }
  add("TV en direct", fl.map(Pages.cardChannel));
  if (!box.children.length) {
    box.innerHTML = `<div class="empty">Aucun résultat dans la bibliothèque.</div><div class="row-btns" style="justify-content:center"><a class="btn btn-gold" href="#/requests?q=${encodeURIComponent(q)}">Chercher « ${esc(q)} » pour le demander</a></div>`;
  }
}

/* ── Radio ───────────────────────────────────────────────────────────────── */
const Pages = {
  _radio: null, _live: null,
  async radioCatalog() { if (!this._radio) this._radio = await API.get("/api/radio/stations"); return this._radio; },
  async liveChannels() { if (!this._live) { const d = await API.get("/api/livetv/channels"); this._live = Array.isArray(d) ? d : (d.channels || []); } return this._live; },
  cardStation(s) {
    const logo = API.withTk(s.logo || `/api/radio/logo/${encodeURIComponent(s.id)}`);
    const el = h(`<div class="card station" tabindex="0" data-sid="${esc(s.id)}" title="${esc(s.name)}">
      <img src="${esc(logo)}" alt="" loading="lazy" onerror="this.outerHTML='<div class=&quot;initials&quot; style=&quot;background:${esc(s.accent || "#333")}&quot;>${esc(initials(s.name))}</div>'">
      <div class="sname">${esc(s.name)}</div><div class="snow">${esc([s.freq, s.city].filter(Boolean).join(" · "))}</div></div>`);
    el.onclick = () => Music.playStation(s);
    if (Music.station && Music.station.id === s.id) el.classList.add("playing");
    return el;
  },
  cardChannel(c) {
    const el = h(`<div class="card station" tabindex="0" title="${esc(c.name)}">
      ${c.logo ? `<img src="${esc(c.logo)}" alt="" loading="lazy" onerror="this.outerHTML='<div class=&quot;initials&quot; style=&quot;background:#333&quot;>${esc(initials(c.name))}</div>'">` : `<div class="initials" style="background:#333">${esc(initials(c.name))}</div>`}
      <div class="sname" translate="no">${esc(c.name)}</div><div class="snow" translate="no">${esc((c.current_program && c.current_program.title) || c.category || "")}</div>
      <button type="button" class="fav-star ${LiveFav.has(c.id) ? "on" : ""}" title="Mes chaînes" aria-label="Mes chaînes" aria-pressed="${LiveFav.has(c.id)}">★</button></div>`);
    el.onclick = () => Player.playLive(c);
    $(".fav-star", el).onclick = async e => {
      e.stopPropagation();
      const star = e.currentTarget;
      try {
        const on = await LiveFav.toggle(c.id);
        star.classList.toggle("on", on); star.setAttribute("aria-pressed", on);
        toast(on ? "Ajoutée à Mes chaînes" : "Retirée de Mes chaînes");
        el.dispatchEvent(new CustomEvent("cv:fav", { bubbles: true }));
      } catch (_) { toast("Échec"); }
    };
    return el;
  },
};

async function pageRadio(view) {
  view.innerHTML = loadingHtml;
  let cat;
  try { cat = await Pages.radioCatalog(); } catch (_) { view.innerHTML = '<div class="page"><div class="empty">Radios indisponibles.</div></div>'; return; }
  const st = cat.stations || [];
  const regions = cat.regions || [], genres = cat.genres || [];
  view.innerHTML = `<div class="page"><div class="page-head"><h1 class="page-title">Radio</h1>
    <select class="select" id="rregion"><option value="">Toutes les régions</option>${regions.map(r => `<option value="${esc(r.id)}">${esc(r.label)} (${r.count})</option>`).join("")}</select>
    <select class="select" id="rgenre"><option value="">Tous les styles</option>${genres.map(g => `<option value="${esc(g.id)}">${esc(g.label)} (${g.count})</option>`).join("")}</select>
    <input class="input" id="rfilter" placeholder="Rechercher une radio" style="max-width:240px;padding:7px 12px"></div>
    <div id="rfeat"></div><div id="rgrid"></div></div>`;
  const feat = st.filter(s => s.featured);
  const fr = row("Les incontournables", feat.map(s => Pages.cardStation(s)));
  if (fr) { fr.querySelector(".row-head").style.padding = "0"; fr.querySelector(".row-track").style.padding = "6px 0 14px"; $("#rfeat", view).appendChild(fr); }
  const draw = () => {
    const r = $("#rregion", view).value, g = $("#rgenre", view).value, f = norm($("#rfilter", view).value);
    const list = st.filter(s => (!r || s.region === r) && (!g || s.genre === g || (s.genres || []).includes(g)) && (!f || norm(s.name).includes(f) || norm(s.city).includes(f)));
    const grid = lazyGrid($("#rgrid", view), list, s => Pages.cardStation(s), 120);
    if (grid.classList) grid.classList.add("square");
  };
  ["#rregion", "#rgenre"].forEach(s => { $(s, view).onchange = draw; });
  $("#rfilter", view).oninput = draw;
  draw();
}

/* ── TV en direct ────────────────────────────────────────────────────────── */
async function pageLive(view) {
  view.innerHTML = loadingHtml;
  let ch;
  try { [ch] = await Promise.all([Pages.liveChannels(), LiveFav.load()]); } catch (_) { view.innerHTML = '<div class="page"><div class="empty">TV en direct indisponible.</div></div>'; return; }
  ch = ch.filter(c => c.health !== "dead" && c.health !== "down").sort((a, b) => (a.rank || 999) - (b.rank || 999));
  const groups = new Map();
  ch.forEach(c => { const g = c.category || c.group || "Autres"; if (!groups.has(g)) groups.set(g, []); groups.get(g).push(c); });
  let mode = Lite.pref("liveView", "channels");
  view.innerHTML = `<div class="page"><div class="page-head"><h1 class="page-title">TV en direct</h1>
    <button class="chip" data-mode="channels">Chaînes</button><button class="chip" data-mode="guide">Guide des émissions</button>
    <input class="input" id="lfilter" placeholder="Rechercher une chaîne" style="max-width:260px;padding:7px 12px"><span class="count">${ch.length} chaînes</span></div><div id="lrows"></div></div>`;
  const addRow = (box, title, list, full) => {
    const r = row(title, list.slice(0, 24).map(Pages.cardChannel));
    if (!r) return;
    r.querySelector(".row-head").style.padding = "0"; r.querySelector(".row-track").style.padding = "6px 0 14px";
    if (list.length > 24) {
      const more = h('<button class="row-more">Tout voir ›</button>');
      more.onclick = () => { box.innerHTML = `<h2>${esc(full)}</h2>`; const sub = h("<div></div>"); box.appendChild(sub); lazyGrid(sub, list, Pages.cardChannel).classList.add("square"); window.scrollTo(0, 0); };
      r.querySelector(".row-head").appendChild(more);
    }
    box.appendChild(r);
  };
  const draw = () => {
    const f = norm($("#lfilter", view).value);
    const box = $("#lrows", view); box.innerHTML = "";
    $$("[data-mode]", view).forEach(b => b.classList.toggle("on", b.dataset.mode === mode));
    const mine = ch.filter(c => LiveFav.has(c.id));
    if (mode === "guide") {
      const list = f ? ch.filter(c => norm(c.name).includes(f)).slice(0, 40) : (mine.length ? mine.slice(0, 60) : ch.slice(0, 40));
      return void drawLiveGuide(box, list);
    }
    if (f) { lazyGrid(box, ch.filter(c => norm(c.name).includes(f)), Pages.cardChannel).classList.add("square"); return; }
    addRow(box, "Mes chaînes", mine, "Mes chaînes");
    // 24 chaînes par rangée au plus (PC modestes) ; « Tout voir » ouvre la catégorie entière.
    groups.forEach((list, g) => addRow(box, `${g} (${list.length})`, list, g));
  };
  $$("[data-mode]", view).forEach(b => { b.onclick = () => { mode = b.dataset.mode; Lite.setPref("liveView", mode); draw(); }; });
  // Une étoile changée : la rangée « Mes chaînes » suit, sans bouger la page.
  $("#lrows", view).addEventListener("cv:fav", () => { const y = window.scrollY; if (mode === "channels" && !$("#lfilter", view).value) { draw(); window.scrollTo(0, y); } });
  let t = 0; $("#lfilter", view).oninput = () => { clearTimeout(t); t = setTimeout(draw, 200); };
  draw();
}

/* ── Demandes ────────────────────────────────────────────────────────────── */
const REQ_LABEL = { pending: "En attente", accepted: "Acceptée", added: "Ajoutée ✓", refused: "Refusée", rejected: "Refusée", not_found: "Introuvable", cancelled: "Annulée" };
async function pageRequests(view, params) {
  const q0 = params.get("q") || "";
  view.innerHTML = `<div class="page"><h1 class="page-title">Demandes</h1>
    <div class="panel" style="max-width:none"><h3>Demander un film ou une série</h3><div class="row-btns"><input class="input" id="rq" placeholder="Titre du film, de la série, nom d'un acteur…" style="max-width:520px" value="${esc(q0)}"><button class="btn btn-gold" id="rqgo">Rechercher</button></div><div id="rqres" style="margin-top:16px"></div></div>
    <h2>Mes demandes</h2><div id="rlist">${loadingHtml}</div></div>`;
  const search = async () => {
    const q = $("#rq", view).value.trim();
    const box = $("#rqres", view);
    if (q.length < 2) { box.innerHTML = ""; return; }
    box.innerHTML = '<div class="loading" style="min-height:120px"><div class="spinner"></div></div>';
    let d = {};
    try { d = await API.get(`/api/tmdb/search?q=${encodeURIComponent(q)}`); } catch (_) {}
    const res = (d.results || []).slice(0, 24);
    if (!res.length) { box.innerHTML = '<div class="muted">Aucun résultat.</div>'; return; }
    box.innerHTML = "";
    const g = h('<div class="sim-grid"></div>');
    res.forEach(t => {
      const c = cardTmdb(Object.assign({}, t, { in_library: t.in_library }), t.media_type);
      if (t.in_library) c.appendChild(h('<span class="tagnew" style="background:#1d5a2a">DÉJÀ LÀ</span>'));
      g.appendChild(c);
    });
    box.appendChild(g);
  };
  $("#rqgo", view).onclick = search;
  $("#rq", view).onkeydown = e => { if (e.key === "Enter") search(); };
  if (q0) search();
  let d = {};
  try { d = await API.get("/api/requests"); } catch (_) {}
  const list = d.requests || [];
  const box = $("#rlist", view);
  if (!list.length) { box.innerHTML = '<div class="empty">Aucune demande pour l\'instant.</div>'; return; }
  box.innerHTML = ""; const l = h('<div class="list"></div>'); box.appendChild(l);
  list.forEach(r => {
    const st = String(r.status || "pending");
    const it = h(`<div class="li"><img src="${esc(API.img(r.poster_path, "w154"))}" alt="" onerror="this.style.visibility='hidden'"><div class="grow"><div class="t">${esc(r.title)}${r.year ? ` <span class="muted">(${r.year})</span>` : ""}</div><div class="muted" style="font-size:13px">${r.media_type === "tv" ? "Série" : "Film"}${r.season ? " · Saison " + r.season : ""}${d.is_admin && r.username ? " · par " + esc(r.username) : ""}</div></div><span class="status ${esc(st)}">${esc(REQ_LABEL[st] || st)}</span><button class="m-icon" title="Retirer la demande">${ICON.trash}</button></div>`);
    $("button", it).onclick = async () => {
      const ok = await API.del(`/api/requests/${r.id}`).then(() => true).catch(() => false);
      if (ok) { it.remove(); toast("Demande retirée"); } else toast("Échec");
    };
    l.appendChild(it);
  });
}

/* ── Profil ──────────────────────────────────────────────────────────────── */
async function pageProfile(view) {
  view.innerHTML = loadingHtml;
  const [full, hist] = await Promise.all([
    API.get("/api/me/profile-full").catch(() => null),
    API.get("/api/me/history?limit=40").catch(() => null),
  ]);
  const u = (full && full.user) || App.user || {};
  const s = (full && full.stats) || await API.get("/api/me/stats").then(d => d.stats || d).catch(() => ({}));
  const stat = (v, l) => v !== undefined && v !== null && v !== "" ? `<div class="stat"><b>${esc(v)}</b><span>${esc(l)}</span></div>` : "";
  const hours = s.total_hours || (s.total_minutes ? Math.round(s.total_minutes / 60) : (s.watch_seconds ? Math.round(s.watch_seconds / 3600) : undefined));
  view.innerHTML = `<div class="page"><div class="page-head"><span class="avatar" style="width:64px;height:64px;font-size:26px;background-color:${esc(u.avatar_color || "#4fc3ff")}">${esc(initials(u.display_name || u.username))}</span><h1 class="page-title">${esc(u.display_name || u.username || "Profil")}</h1></div>
    <div class="stats">${stat(s.movies_watched ?? s.movies, "films vus")}${stat(s.episodes_watched ?? s.episodes, "épisodes vus")}${stat(s.series_watched ?? s.series, "séries")}${stat(hours, "heures de visionnage")}</div>
    <h2>Historique</h2><div id="phist"></div></div>`;
  const items = (hist && hist.items) || (full && full.recent) || [];
  const box = $("#phist", view);
  if (!items.length) { box.innerHTML = '<div class="empty">Aucun visionnage récent.</div>'; return; }
  const l = h('<div class="list"></div>'); box.appendChild(l);
  items.forEach(it => {
    const when = it.watched_at || it.updated_at || it.at;
    const date = when ? new Date((Number(when) > 1e11 ? Number(when) : Number(when) * 1000) || when).toLocaleDateString("fr-CA", { day: "numeric", month: "long", year: "numeric" }) : "";
    const sub = it.season_number ? `${epCode(it.season_number, it.episode_number)} · ${it.episode_title || ""}` : (it.year || "");
    const row = h(`<div class="li" style="cursor:pointer"><img src="${esc(API.img(it.poster_path, "w154"))}" alt="" onerror="this.style.visibility='hidden'"><div class="grow"><div class="t">${esc(it.title || it.show_name || "")}</div><div class="muted" style="font-size:13px">${esc(sub)}</div></div><span class="muted" style="font-size:13px">${esc(date)}</span></div>`);
    row.onclick = () => { if (it.show_key) openSeries(it.show_key, it); else if (it.file_path) openMovie(it.file_path, it); };
    l.appendChild(row);
  });
}

/* ── Paramètres ──────────────────────────────────────────────────────────── */
async function pageSettings(view) {
  const st = Lite.state || {};
  const sel = (id, val, opts) => `<select class="select" id="${id}">${opts.map(([v, l]) => `<option value="${esc(v)}" ${String(val) === String(v) ? "selected" : ""}>${esc(l)}</option>`).join("")}</select>`;
  const chk = (id, val) => `<input type="checkbox" id="${id}" ${val ? "checked" : ""} style="width:20px;height:20px;accent-color:#E8B84B">`;
  view.innerHTML = `<div class="page"><h1 class="page-title">Paramètres</h1>
    <div class="panel"><h3>Serveur CinéVault</h3>
      <div class="field"><label>Adresse publique (hors de la maison) — IP:port ou URL https</label><input class="input" id="spub" value="${esc(st.public_url || "")}"></div>
      <div class="field"><label>Adresse locale (réseau de la maison, facultatif)</label><input class="input" id="sloc" value="${esc(st.local_url || "")}"></div>
      <div class="row-btns"><button class="btn btn-gold" id="ssave">Enregistrer et tester</button><span class="muted" id="sstate">Connecté à : ${esc(st.base || "—")}</span></div></div>
    <div class="panel"><h3>Lecture</h3>
      <div class="switch"><span>Qualité vidéo par défaut</span>${sel("pquality", Lite.pref("quality", "native"), [["native", "Originale (recommandé)"], ["1080p", "1080p"], ["720p", "720p (PC lent / connexion faible)"], ["480p", "480p (très économe)"]])}</div>
      <div class="switch"><span>Épisode suivant automatique</span>${chk("pautonext", Lite.pref("autoNext", true))}</div>
      <div class="switch"><span>Plein écran au lancement d'une vidéo</span>${chk("pautofull", Lite.pref("autoFullscreen", false))}</div>
      <div class="switch"><span>Sous-titres préférés</span>${sel("psublang", Lite.pref("subLang", ""), [["", "Automatique (forcés seulement)"], ["off", "Désactivés"], ["Français", "Français"], ["English", "Anglais"], ["Anglais", "Anglais (libellé FR)"]])}</div>
      <div class="switch"><span>Musique : continuer avec des titres similaires</span>${chk("pmauto", Lite.pref("musicAutoplay", true))}</div></div>
    <div class="panel"><h3>Langue / Language</h3><div class="switch"><span translate="no">Français · English</span>${sel("plang", cvI18n.pref, [["", "Automatique"], ["fr", "Français"], ["en", "English"]])}</div></div>
    <div class="panel"><h3>Compte</h3><div class="switch"><span>${esc((App.user && (App.user.display_name || App.user.username)) || "")}</span><button class="btn" id="slogout">Se déconnecter</button></div></div>
    <div class="panel"><h3>À propos</h3><p class="muted" style="margin:0">CinéVault Lite ${esc(st.version || "")} — application Rust (Tauri) pour ${st.platform === "macos" ? "macOS" : st.platform === "windows" ? "Windows" : esc(st.platform || "")}. Version légère : aucun effet de verre ni animation lourde.</p></div></div>`;
  $("#ssave", view).onclick = async () => {
    $("#sstate", view).textContent = "Test en cours…";
    const r = await Lite.call("connect", { public_url: $("#spub", view).value, local_url: $("#sloc", view).value }).catch(() => null);
    if (r) Lite.state = Object.assign(Lite.state || {}, r, { prefs: (Lite.state || {}).prefs });
    $("#sstate", view).textContent = r && r.ok ? `Connecté à : ${r.base}` : ((r && r.error) || "Échec");
    if (r && r.ok) { Store.clear(); Pages._radio = null; Pages._live = null; }
  };
  $("#pquality", view).onchange = e => Lite.setPref("quality", e.target.value);
  $("#pautonext", view).onchange = e => Lite.setPref("autoNext", e.target.checked);
  $("#pautofull", view).onchange = e => Lite.setPref("autoFullscreen", e.target.checked);
  $("#psublang", view).onchange = e => Lite.setPref("subLang", e.target.value);
  $("#pmauto", view).onchange = e => Lite.setPref("musicAutoplay", e.target.checked);
  $("#slogout", view).onclick = () => App.logout();
  $("#plang", view).onchange = e => cvI18n.setLang(e.target.value);
}
