/* ═══════════════════════════════════════════════════════════════════════════
   CinéVault — CATALOGUE v3 (lot W3) : Films, Séries, Ma liste, Sagas
   DESIGN_SYSTEM §4.3 (grille), §6.2 (carte affiche), §6.6 (chips), §6.8
   (grille de catalogue), §6.9 (billboard), §6.17 (états), contrat C7 (univers).

   Chargé JUSTE APRÈS app.js : il en réutilise les globales (App, $, esc, API,
   _norm, _matchAll, _movieByFp, _progressPctFor, _getProgress, playMovie,
   openMovieDetail, openSeriesDetail, openRqDetail, _seriesPlayTarget…) et
   REMPLACE les anciennes fonctions de catalogue du même nom (renderMovies,
   renderSeries, renderFavorites, makeMovieCard, makeSeriesCard,
   buildBillboard, _placeBillboard, buildMoviesFilterBar, buildSeriesFilterBar,
   _setGridHeader, _sortLibrary, filteredMovies…) : mêmes noms publics, donc
   tous les appelants existants continuent de marcher.

   Une SEULE source de vérité : App.filter. Tout ce qui la modifie (chips,
   feuille de filtres, menu des genres, « Voir tout » de l'accueil, fiche →
   genre, menu de la topbar…) finit par renderMovies()/renderSeries(), qui
   resynchronisent la barre de chips (CAT-06).
   ═══════════════════════════════════════════════════════════════════════════ */

/* ── État propre au catalogue ─────────────────────────────────────────────── */
const _CAT_SORTS = [["az", "A-Z"], ["recent", "Ajout récent"], ["rating", "Note"], ["year", "Année"], ["random", "Au hasard"]];
// Affichage de « Parcourir » : grille (défaut) ou mur d'affiches (option, CAT-02).
let _catViewMode = (() => { try { return localStorage.getItem("cv_cat_view") || "compact"; } catch (_) { return "compact"; } })();
let _catFavTab = "all";          // Ma liste : all | movie | show
const _CAT_TRACKS = [["vfq", "Audio québécois (VFQ)"], ["french_subtitles", "Sous-titres français intégrés"],
  ["dolby_vision", "Dolby Vision"], ["surround", "Son 5.1 ou plus"], ["4k_hdr", "4K HDR"]];
let _catTrackScan = null;
let _catTableTracks = false;
let _catTableSort = { key: "title", direction: 1 };
const _CAT_TABLE_COLUMNS = [["title", "Titre"], ["year", "Année"], ["runtime", "Durée"], ["rating", "Note"], ["genres", "Genres"],
  ["quality", "Définition"], ["audio", "Langues audio"], ["hdr", "HDR"], ["added", "Ajouté"], ["status", "Visionnage"]];
const _CAT_SERIES_COLUMNS = [["title", "Titre"], ["year", "Année"], ["seasons", "Saisons"], ["episodes", "Épisodes"], ["rating", "Note"],
  ["genres", "Genres"], ["added", "Ajouté"], ["status", "Visionnage"]];
const _catTableHidden = (() => {
  try { return new Set(JSON.parse(localStorage.getItem("cv_cat_table_hidden") || "[]")); }
  catch (_) { return new Set(); }
})();

function _catScanTracks(movies, flags) {
  const paths = movies.map(movie => movie.file_path).filter(Boolean);
  const signature = JSON.stringify([Auth.user?.id, flags, paths]);
  if (_catTrackScan?.signature === signature) return _catTrackScan;
  const scan = {signature, matches: new Set(), facets: new Map(),
    done: 0, total: paths.length, unavailable: 0, busy: !!paths.length, error: ""};
  _catTrackScan = scan;
  if (!paths.length) return scan;
  const current = () => _catTrackScan === scan && App.view === "movies" &&
    (flags.length || _catViewMode === "table" && _catTableTracks);
  const redraw = () => { if (current()) renderMovies(); };
  void (async () => {
    try {
      for (let offset = 0; offset < paths.length && current(); offset += 48) {
        const batch = paths.slice(offset, offset + 48);
        let cursor = 0;
        do {
          const result = await API.post("/api/movies/track-filter", {paths: batch, filters: flags, cursor});
          if (!current()) return;
          for (const path of result.matches) scan.matches.add(path);
          for (const [path, facets] of Object.entries(result.facets || {})) scan.facets.set(path, facets);
          cursor = result.next_cursor;
          scan.done = offset + (cursor ?? batch.length);
          scan.unavailable += result.unchecked || 0;
          scan.paused = Boolean(result.retry_after);
          redraw();
          if (scan.paused) await new Promise(resolve => setTimeout(resolve, result.retry_after * 1000));
        } while (cursor != null && current());
      }
    } catch (_) { scan.error = "Vérification des pistes interrompue."; }
    finally {
      scan.busy = false;
      if (!current() && _catTrackScan === scan && scan.done < scan.total) _catTrackScan = null;
      redraw();
    }
  })();
  return scan;
}

async function _catPins(method = "GET", value) {
  const userId = Auth.user?.id;
  if (userId == null) return [];
  const query = method === "DELETE" ? "?id=" + encodeURIComponent(value) : "";
  const response = await fetch(API.BASE + "/api/me/catalog-searches" + query, {
    method, headers: {...API._headers(), "X-CV-User-ID": String(userId)},
    body: method === "POST" ? JSON.stringify(value) : undefined,
  });
  const data = await response.json();
  if (!response.ok) throw new Error(data.error === "auth" ? tr("Connexion requise.") : data.error);
  return Auth.user?.id === userId ? data.searches : [];
}

function _catSaveSearch(type, name) {
  const filterKeys = ["genre", "search", "source", "decade", "year", "minRating", "watched", "quality", "tracks", "maxRuntime"];
  const filters = Object.fromEntries(filterKeys.map(key => [key, App.filter[key]]));
  return _catPins("POST", {name, kind: type, filters, sort: _librarySort});
}

async function _catPinnedMenu(type, anchor) {
  try {
    const items = (await _catPins()).filter(pin => pin.kind === type);
    if (!anchor.isConnected) return;
    if (!items.length) { toast("Aucune recherche épinglée. Ouvre les filtres pour en créer une."); return; }
    const menuItems = items.flatMap(pin => [
      {label: pin.name, pin},
      {label: tr("Retirer « {name} »", {name: pin.name}), pin, remove: true},
    ]);
    _catMenu(anchor, "Recherches épinglées", menuItems, async item => {
      if (item.remove) {
        try { await _catPins("DELETE", item.pin.id); toast("Recherche retirée."); }
        catch (_) { toast("Impossible de retirer la recherche.", "error"); }
        return;
      }
      _librarySort = item.pin.sort;
      setCatalogFilter(type, {
        genre: null, source: null, search: "", decade: 0, year: 0, minRating: 0,
        watched: "", quality: "", tracks: [], maxRuntime: 0, showAll: true, ...item.pin.filters,
      });
    });
  } catch (_) { toast("Recherches épinglées indisponibles.", "error"); }
}

/* ── Petits utilitaires ───────────────────────────────────────────────────── */
function _catYear(x) { return +(x && (x.year || (x.first_air_date ? String(x.first_air_date).slice(0, 4) : 0))) || 0; }
function _catTitle(x, type) { return type === "movie" ? (x.title || x.title_guess || x.filename || "") : (x.name || ""); }
function _catNum(n) { return Number(n || 0).toLocaleString(cvI18n.loc("fr-FR")); }
// « 12 films » / « 1 série » (nombre formaté + nom, au pluriel selon la langue).
function _catCount(type, n) {
  return type === "movie" ? trn(n, "{n} film", "{n} films", {n: _catNum(n)}) : trn(n, "{n} série", "{n} séries", {n: _catNum(n)});
}
// Texte de données (genre, source…) traduit seulement s'il est une clé connue.
function _catTx(s) { return window.cvI18n ? cvI18n.translateText(String(s == null ? "" : s)) : String(s == null ? "" : s); }
// Temps restant lisible : « 42 min », « 1 h 05 » (jamais un pourcentage, §6.3).
function _catRemain(sec) {
  const m = Math.max(1, Math.round((+sec || 0) / 60));
  return m < 60 ? tr("{m} min", {m}) : tr("{h} h {mm}", {h: Math.floor(m / 60), mm: String(m % 60).padStart(2, "0")});
}
// Ajouté il y a moins de 14 jours → badge NOUVEAU (§6.5).
function _catIsNew(x) {
  const t = Date.parse(String((x && x.cached_at) || "").replace(" ", "T"));
  return !!t && (Date.now() - t) < 14 * 864e5;
}
// Repli sans affiche : 2 teintes tirées du titre (§6.2 « Image absente »).
function _catHue(s) { let h = 0; for (const c of String(s || "")) h = (h * 31 + c.charCodeAt(0)) >>> 0; return h % 360; }
// Variables CSS du repli (formule du §6.2) : posées en style en ligne sur l'élément.
function _catFallbackVars(title, l1 = 26) {
  const h1 = _catHue(title), h2 = (h1 + 40) % 360;
  return `--cat-c1:hsl(${h1} 35% ${l1}%);--cat-c2:hsl(${h2} 35% 18%)`;
}
function _catGenres(list) {
  const cnt = new Map();
  (list || []).forEach(x => (x.genres || []).forEach(g => { const n = g && (g.name || g); if (n) cnt.set(n, (cnt.get(n) || 0) + 1); }));
  return [...cnt.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0], "fr"));   // par nombre de titres (CAT-03)
}
function _catDecadeOk(x, d) {
  if (!d) return true;
  const y = _catYear(x);
  if (!y) return false;
  return d === 1 ? y < 1990 : (y >= d && y < d + 10);
}
function _catSeries() { return (App.series || []).filter(s => s && !_isPseudoShow(s.show_key)); }
function _catReduced() {
  return document.body.classList.contains("no-animations") ||
         document.documentElement.classList.contains("cv-reduce-motion") ||
         (window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches);
}
function _catToast(msg, type, opts) { try { toast(msg, type || "", opts); } catch (_) {} }

const _CAT_IC = {
  check:   `<svg class="cv-chip__check" viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>`,
  chev:    `<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="6 9 12 15 18 9"/></svg>`,
  back:    `<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="15 18 9 12 15 6"/></svg>`,
  sliders: `<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M4 6h9M19 6h1M4 12h3M13 12h7M4 18h11M21 18h-1"/><circle cx="16" cy="6" r="2.2"/><circle cx="10" cy="12" r="2.2"/><circle cx="18" cy="18" r="2.2"/></svg>`,
  x:       `<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg>`,
  play:    `<svg viewBox="0 0 24 24" width="20" height="20" fill="currentColor" aria-hidden="true"><path d="M7 4.5v15a1 1 0 0 0 1.5.86l12.2-7.5a1 1 0 0 0 0-1.72L8.5 3.64A1 1 0 0 0 7 4.5z"/></svg>`,
  plus:    `<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>`,
  tick:    `<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>`,
  info:    `<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 11v6M12 7.5v.5"/></svg>`,
  grid:    `<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/></svg>`,
  wall:    `<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><rect x="3" y="3" width="4" height="6" rx="1"/><rect x="10" y="3" width="4" height="6" rx="1"/><rect x="17" y="3" width="4" height="6" rx="1"/><rect x="3" y="12" width="8" height="9" rx="1"/><rect x="14" y="12" width="7" height="9" rx="1"/></svg>`,
  sort:    `<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7 4v16M3 16l4 4 4-4M17 20V4M13 8l4-4 4 4"/></svg>`,
  search:  `<svg viewBox="0 0 24 24" width="48" height="48" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3"/></svg>`,
  film:    `<svg viewBox="0 0 24 24" width="48" height="48" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true"><rect x="2" y="3" width="20" height="18" rx="2"/><path d="M7 3v18M17 3v18M2 8h5M2 13h5M2 18h5M17 8h5M17 13h5M17 18h5"/></svg>`,
  list:    `<svg viewBox="0 0 24 24" width="48" height="48" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" aria-hidden="true"><path d="M12 8v8M8 12h8"/><rect x="2.5" y="2.5" width="19" height="19" rx="5"/></svg>`,
  layers:  `<svg viewBox="0 0 24 24" width="48" height="48" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round" aria-hidden="true"><path d="M12 3l9 5-9 5-9-5 9-5z"/><path d="M3 13l9 5 9-5"/></svg>`,
  cloudoff:`<svg viewBox="0 0 24 24" width="48" height="48" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" aria-hidden="true"><path d="M3 3l18 18M8.5 8.5A5 5 0 0 0 6 18h11M20.4 15.4A4 4 0 0 0 17 10h-1.3A7 7 0 0 0 11 5.3"/></svg>`,
  offline: `<svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M3 3l18 18M8.5 8.5A5 5 0 0 0 6 18h11M20.4 15.4A4 4 0 0 0 17 10h-1.3A7 7 0 0 0 11 5.3"/></svg>`,
  request: `<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 8v8M8 12h8"/></svg>`,
};

/* ═══════════════════════════════════════════════════════════════════════════
   FILTRES
   ═══════════════════════════════════════════════════════════════════════════ */
function _sortLibrary(list, type) {
  const arr = [...list];
  const azCmp = (a, b) => _norm(_catTitle(a, type)).localeCompare(_norm(_catTitle(b, type)), "fr");
  switch (_librarySort) {
    case "rating": arr.sort((a, b) => (b.vote_average || 0) - (a.vote_average || 0) || azCmp(a, b)); break;
    case "year":   arr.sort((a, b) => _catYear(b) - _catYear(a) || azCmp(a, b)); break;
    case "recent": arr.sort((a, b) => String(b.cached_at || "").localeCompare(String(a.cached_at || "")) || azCmp(a, b)); break;
    case "random": for (let i = arr.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [arr[i], arr[j]] = [arr[j], arr[i]]; } break;
    default:       arr.sort(azCmp);
  }
  return arr;
}

function _catMatches(x, type, f) {
  f = f || App.filter;
  if (f.genre && !(x.genres || []).some(g => (g.name || g) === f.genre)) return false;
  if (!_catDecadeOk(x, f.decade)) return false;
  if (f.year > 0 && _catYear(x) !== f.year) return false;
  if (f.minRating > 0 && (x.vote_average || 0) < f.minRating) return false;
  if (type === "movie") {
    if (f.source && x.source_name !== f.source) return false;
    if (f.quality && (x.quality || "") !== f.quality) return false;
    if (f.maxRuntime > 0 && (!(x.runtime > 0) || x.runtime >= f.maxRuntime)) return false;
    if (f.watched === "watched" && x.watch_status !== "watched") return false;
    if (f.watched === "unwatched" && x.watch_status === "watched") return false;
    if (f.watched === "inprogress" && !_progressPctFor(x.file_path)) return false;
  } else {
    if (f.watched === "watched" && !x.watched) return false;
    if (f.watched === "unwatched" && x.watched) return false;
    if (f.watched === "inprogress") return false;
  }
  return true;
}
function advFiltersActive() {
  const f = App.filter;
  return !!(f.year > 0 || f.minRating > 0 || f.quality || f.watched || f.decade || f.maxRuntime || f.tracks?.length);
}
function filteredMovies({withoutTracks = false} = {}) {
  const q = _norm((App.filter.search || "").trim());
  return (App.movies || []).filter(m => {
    if (q && !_matchAll(m.title, q) && !_matchAll(m.title_guess, q) && !_matchAll(m.filename, q)) return false;
    if (!withoutTracks && App.filter.tracks?.length && !_catTrackScan?.matches.has(m.file_path)) return false;
    return _catMatches(m, "movie");
  });
}
function filteredSeries() {
  const q = _norm((App.filter.search || "").trim());
  return _catSeries().filter(s => {
    if (q && !_matchAll(s.name, q) && !_matchAll(s.overview, q)) return false;
    return _catMatches(s, "show");
  });
}
// Nombre de filtres « avancés » (ceux de la feuille) actifs pour ce type.
function _catAdvCount(type) {
  const f = App.filter;
  let n = 0;
  if (f.decade) n++;
  if (f.year > 0) n++;
  if (f.minRating > 0) n++;
  if (f.watched && !(type !== "movie" && f.watched === "inprogress")) n++;
  if (type === "movie" && f.quality) n++;
  if (type === "movie" && f.maxRuntime) n++;
  if (type === "movie") n += f.tracks?.length || 0;
  return n;
}
// Point d'entrée UNIQUE pour changer un filtre (chips, feuille, menus, autres lots).
function setCatalogFilter(type, patch) {
  const f = App.filter;
  patch = Object.assign({}, patch || {});
  const keep = !!patch._keepScroll;
  delete patch._keepScroll;
  Object.assign(f, patch);
  if (!("trending" in patch)) f.trending = false;
  if (patch.genre) f.showAll = false;
  if (type === "movie") renderMovies(); else renderSeries();
  const v = $(type === "movie" ? "view-movies" : "view-series");
  if (v && !keep) v.scrollTop = 0;
}
window.setCatalogFilter = setCatalogFilter;
function _catClearFilters(type, keepGenre) {
  const patch = { decade: 0, year: 0, minRating: 0, watched: "", quality: "", source: null, search: "", tracks: [], maxRuntime: 0, _keepScroll: true };
  if (!keepGenre) patch.genre = null;
  setCatalogFilter(type, patch);
}
// Affichage de « Parcourir » : grille ou mur d'affiches (jamais pour un filtre ni une recherche).
function setCatalogView(mode) {
  _catViewMode = ["wall", "cinema", "table"].includes(mode) ? mode : "compact";
  try { localStorage.setItem("cv_cat_view", _catViewMode); } catch (_) {}
  if (App.view === "series") renderSeries(); else renderMovies();
}
window.setCatalogView = setCatalogView;

/* ═══════════════════════════════════════════════════════════════════════════
   BARRE DU CATALOGUE (§6.6), styles : css/catalog-cine.css
   [Accueil | Parcourir]  [Genres ▾]  [Filtres] | Tendances · Sagas · Trouve mon film · Épinglées
   Tout est groupé à gauche : rien ne part à l'autre bout d'un écran très large.
   ═══════════════════════════════════════════════════════════════════════════ */
function _catBuildBar(type) {
  const bar = $(type === "movie" ? "movies-filter-bar" : "series-filter-bar");
  if (!bar) return;
  const link = (act, label, extra = "") => `<button type="button" class="cvb-link" data-cat="${act}" ${extra}>${label}</button>`;
  bar.className = "cvb";
  bar.setAttribute("role", "toolbar");
  bar.setAttribute("aria-label", type === "movie" ? "Filtres des films" : "Filtres des séries");
  bar.innerHTML = `
    <div class="cvb-seg" role="tablist" aria-label="Affichage">
      <button type="button" role="tab" data-cat="home" aria-selected="true">Accueil</button>
      <button type="button" role="tab" data-cat="browse" aria-selected="false">Parcourir</button>
    </div>
    <button type="button" class="cvb-btn" data-cat="genres" aria-haspopup="menu" aria-expanded="false" aria-pressed="false">${_CAT_IC.grid}<span class="cvb-btn__label">Genres</span>${_CAT_IC.chev}</button>
    <button type="button" class="cvb-btn" data-cat="filters" aria-haspopup="dialog" aria-label="Filtres et tri" aria-pressed="false">${_CAT_IC.sliders}<span class="cvb-btn__label">Filtres</span><span class="cvb-count hidden"></span></button>
    <span class="cvb-sep" aria-hidden="true"></span>
    ${type === "movie" ? link("trend", "Tendances", 'aria-pressed="false"') : ""}
    ${link("sagas", "Sagas")}
    ${Auth.user ? link("pinned", "Épinglées", 'aria-haspopup="menu" aria-expanded="false"') : ""}`;
  if (!bar._catBound) {
    bar._catBound = true;
    bar.addEventListener("click", e => {
      const b = e.target.closest("button");
      if (!b || !bar.contains(b)) return;
      const t = bar._catType;
      const act = b.dataset.cat;
      // La barre est affichée au-dessus des sagas : tout autre choix ramène à Films / Séries.
      if (App.view === "sagas") {
        if (act === "sagas") { if (_uvCur) _uvShowList(); return; }
        setView(t === "movie" ? "movies" : "series");
      }
      if (act === "home") {
        setCatalogFilter(t, { genre: null, source: null, showAll: false, search: "", decade: 0, year: 0, minRating: 0, watched: "", quality: "", tracks: [], maxRuntime: 0 });
      } else if (act === "browse") {
        setCatalogFilter(t, { showAll: true, genre: null, source: null, search: "" });
      } else if (act === "trend") {
        if (App.filter.trending) setCatalogFilter(t, { trending: false });
        else setCatalogFilter(t, { trending: true, genre: null, source: null, showAll: false, search: "" });
      } else if (act === "sagas") {
        _uvPendingFrom = t;
        setView("sagas");
      } else if (act === "genres") {
        _catGenresMenu(t, b);
      } else if (act === "filters") {
        _catOpenFilters(t, b);
      } else if (act === "pinned") {
        void _catPinnedMenu(t, b);
      }
    });
    // ←/→ passent d'un élément de la barre à l'autre (une seule tabulation par zone, §7.2)
    bar.addEventListener("keydown", e => {
      if (e.defaultPrevented || (e.key !== "ArrowRight" && e.key !== "ArrowLeft")) return;
      const items = [...bar.querySelectorAll("button")].filter(x => x.offsetParent !== null);
      const i = items.indexOf(document.activeElement);
      if (i < 0) return;
      const n = items[i + (e.key === "ArrowRight" ? 1 : -1)];
      if (n) { e.preventDefault(); n.focus(); n.scrollIntoView({ block: "nearest", inline: "nearest" }); }
    });
    // Fond plein dès qu'on défile (barre transparente au repos).
    const view = bar.closest(".view");
    if (view && !view._catStuck) {
      view._catStuck = true;
      view.addEventListener("scroll", () => {
        const s = view.scrollTop > 8;
        if (s !== !!view._catIsStuck) { view._catIsStuck = s; view.querySelectorAll(".cvb").forEach(x => x.parentElement.classList.toggle("cvb-stuck", s)); }
      }, { passive: true });
    }
  }
  bar._catType = type;
  if (window.CvSectionChrome) CvSectionChrome.refresh(type);
  _catSyncBar(type);
}
function buildMoviesFilterBar() { _catBuildBar("movie"); }
function buildSeriesFilterBar() { _catBuildBar("show"); }
// Compat : ancien appel « synchroniser les chips des films » (accueil → Voir tout).
function _syncMoviesChip() { _catSyncBar("movie"); }

// Reflète App.filter dans la barre (aria-pressed / aria-selected) — appelé à chaque rendu.
function _catSyncBar(type) {
  const bar = $(type === "movie" ? "movies-filter-bar" : "series-filter-bar");
  if (!bar || !bar.querySelector(".cvb-seg")) return;
  const f = App.filter;
  const q = (f.search || "").trim();
  const browsing = !f.trending && (f.showAll || !!f.genre || !!q || !!f.source || _catAdvCount(type) > 0);
  const sagas = _uvFrom === type;
  bar.querySelectorAll(".cvb-seg button").forEach(b => {
    const on = !sagas && (b.dataset.cat === "browse" ? browsing : (!browsing && !f.trending));
    b.setAttribute("aria-selected", on ? "true" : "false");
  });
  bar.querySelector('[data-cat="sagas"]')?.setAttribute("aria-pressed", sagas ? "true" : "false");
  const trendChip = bar.querySelector('[data-cat="trend"]');
  if (trendChip) trendChip.setAttribute("aria-pressed", f.trending ? "true" : "false");
  // Le bouton « Genres » porte le nom du genre choisi.
  const gm = bar.querySelector('[data-cat="genres"]');
  if (gm) {
    gm.setAttribute("aria-pressed", f.genre ? "true" : "false");
    gm.querySelector(".cvb-btn__label").textContent = f.genre || "Genres";
  }
  const n = _catAdvCount(type);
  const fb = bar.querySelector('[data-cat="filters"]');
  if (fb) {
    fb.setAttribute("aria-pressed", n ? "true" : "false");
    const c = fb.querySelector(".cvb-count");
    c.textContent = n ? String(n) : "";
    c.classList.toggle("hidden", !n);
    fb.setAttribute("aria-label", n ? trn(n, "Filtres et tri, {n} actif", "Filtres et tri, {n} actifs") : "Filtres et tri");
  }
}

/* ── Menu flottant (genres, tri, menu contextuel) : popover ancré en desktop,
      feuille du bas en compact et sur TV (§6.14) ─────────────────────────── */
let _catMenuEl = null;
function _catCloseMenu(restoreFocus = true) {
  if (!_catMenuEl) return;
  const m = _catMenuEl; _catMenuEl = null;
  if (m._anchor) {
    m._anchor.setAttribute("aria-expanded", "false");
    if (restoreFocus && m._anchor.isConnected) { try { m._anchor.focus({ preventScroll: true }); } catch (_) {} }
  }
  document.removeEventListener("pointerdown", m._outside, true);
  document.removeEventListener("keydown", m._keys, true);
  window.removeEventListener("resize", m._resize);
  if (m._veil) { m._veil.remove(); document.body.classList.remove("cv-modal-open"); }
  m.remove();
}
function _catMenu(anchor, title, items, onPick, extra = "") {
  _catCloseMenu(false);
  const compact = window.matchMedia("(max-width: 599px)").matches || document.documentElement.classList.contains("tv");
  const m = document.createElement("div");
  m.className = "cat-menu" + (compact ? " cat-menu--sheet" : "") + (extra ? " " + extra : "");
  m.setAttribute("role", "menu");
  m.setAttribute("aria-label", title);
  m.innerHTML = (compact ? `<div class="cat-menu__grip" aria-hidden="true"></div><div class="cat-menu__title">${esc(title)}</div>` : "") +
    `<div class="cat-menu__list">` +
    items.map((it, i) => `<button type="button" class="cat-menu__item" role="${it.checked != null ? "menuitemradio" : "menuitem"}"${it.checked != null ? ` aria-checked="${it.checked ? "true" : "false"}"` : ""} data-i="${i}" tabindex="-1">
      <span class="cat-menu__label">${esc(it.label)}</span>${it.count != null ? `<span class="cat-menu__count cv-tnum">${_catNum(it.count)}</span>` : ""}${it.checked != null ? _CAT_IC.check : ""}</button>`).join("") +
    `</div>`;
  document.body.appendChild(m);
  if (compact) {
    const v = document.createElement("div");
    v.className = "cat-veil";
    document.body.insertBefore(v, m);
    v.addEventListener("click", () => _catCloseMenu());
    m._veil = v;
    document.body.classList.add("cv-modal-open");
  } else {
    const place = () => {
      const r = anchor.getBoundingClientRect();
      const w = m.offsetWidth;
      m.style.left = Math.max(12, Math.min(r.left, window.innerWidth - w - 12)) + "px";
      const below = window.innerHeight - r.bottom;
      if (below < 280 && r.top > below) { m.style.top = ""; m.style.bottom = (window.innerHeight - r.top + 6) + "px"; }
      else { m.style.bottom = ""; m.style.top = (r.bottom + 6) + "px"; }
    };
    place();
    m._resize = () => _catCloseMenu(false);
    window.addEventListener("resize", m._resize);
  }
  m._anchor = anchor;
  if (anchor) anchor.setAttribute("aria-expanded", "true");
  const btns = [...m.querySelectorAll(".cat-menu__item")];
  btns.forEach(b => b.addEventListener("click", () => { const it = items[+b.dataset.i]; _catCloseMenu(); onPick(it); }));
  m._outside = e => { if (!m.contains(e.target) && !(anchor && anchor.contains(e.target))) _catCloseMenu(false); };
  m._keys = e => {
    const i = btns.indexOf(document.activeElement);
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); _catCloseMenu(); }
    else if (e.key === "ArrowDown") { e.preventDefault(); (btns[i + 1] || btns[0]).focus(); }
    else if (e.key === "ArrowUp") { e.preventDefault(); (btns[i - 1] || btns[btns.length - 1]).focus(); }
    else if (e.key === "Home") { e.preventDefault(); btns[0].focus(); }
    else if (e.key === "End") { e.preventDefault(); btns[btns.length - 1].focus(); }
    else if (e.key === "Tab") { _catCloseMenu(false); }
    else if (e.key.length === 1 && /\S/.test(e.key) && !e.ctrlKey && !e.metaKey) {
      const k = _norm(e.key);
      const j = btns.findIndex((b, n) => n > i && _norm(b.textContent.trim()).startsWith(k));
      const h = j >= 0 ? j : btns.findIndex(b => _norm(b.textContent.trim()).startsWith(k));
      if (h >= 0) btns[h].focus();
    }
  };
  setTimeout(() => {
    document.addEventListener("pointerdown", m._outside, true);
    document.addEventListener("keydown", m._keys, true);
  }, 0);
  _catMenuEl = m;
  const cur = btns.find(b => b.getAttribute("aria-checked") === "true") || btns[0];
  if (cur) { cur.focus({ preventScroll: true }); cur.scrollIntoView({ block: "nearest" }); }
}
function _catGenresMenu(type, anchor) {
  // Le bouton peut être rogné par le défilement de la barre : on le ramène avant d'ancrer le menu.
  try { anchor.scrollIntoView({ block: "nearest", inline: "nearest" }); } catch (_) {}
  const list = type === "movie" ? App.movies : _catSeries();
  const items = [{ label: "Tous les genres", value: null, checked: !App.filter.genre, count: list.length }]
    .concat(_catGenres(list).map(([g, n]) => ({ label: g, value: g, count: n, checked: App.filter.genre === g })));
  _catMenu(anchor, "Genres", items, it => setCatalogFilter(type, { genre: it.value, source: null, showAll: !it.value }), "cvg");
}
function _catSortMenu(type, anchor) {
  const items = _CAT_SORTS.map(([k, l]) => ({ label: l, value: k, checked: _librarySort === k }));
  _catMenu(anchor, "Trier par", items, it => {
    _librarySort = it.value;
    if (window.BubbleWall) BubbleWall.invalidate();   // l'ordre change → rebâtir le mur
    if (type === "movie") renderMovies(); else renderSeries();
  });
}

/* ── Fenêtre « Filtres et tri » : centrée (≥ 720), feuille du bas (compact).
      Styles : css/catalog-cine.css. Le pied (Voir N films) reste toujours visible. ── */
function _catOpenFilters(type, anchor) {
  _catCloseMenu(false);
  const old = document.querySelector(".cvf");
  if (old && old._close) old._close(false);
  const isMovie = type === "movie";
  const list = isMovie ? App.movies : _catSeries();
  const QORDER = ["4K", "1440p", "1080p", "720p", "480p"];
  const quals = isMovie ? QORDER.filter(q => list.some(m => m.quality === q)) : [];
  // [valeur, libellé court, libellé complet pour les lecteurs d'écran]
  const groups = [
    { key: "sort", title: "Trier par", wide: true, opts: _CAT_SORTS },
    { key: "watched", title: "Visionnage", opts: [["", "Tous"], ["unwatched", "Non vus"]].concat(isMovie ? [["inprogress", "En cours"]] : []).concat([["watched", "Vus"]]) },
    { key: "minRating", title: "Note minimale", opts: [[0, "Toutes"], [6, "★ 6+", "6 et plus"], [7, "★ 7+", "7 et plus"], [8, "★ 8+", "8 et plus"]] },
    { key: "decade", title: "Époque", wide: true, opts: [[0, "Toutes"], [2020, "2020", "Années 2020"], [2010, "2010", "Années 2010"], [2000, "2000", "Années 2000"], [1990, "1990", "Années 1990"], [1, "Avant 90", "Avant 1990"]] },
  ];
  if (quals.length) groups.push({ key: "quality", title: "Qualité", wide: !isMovie, opts: [["", "Toutes"]].concat(quals.map(q => [q, q])) });
  if (isMovie) groups.push({ key: "maxRuntime", title: "Durée", opts: [[0, "Toutes"], [90, "< 90 min", "Moins de 90 min"], [120, "< 2 h", "Moins de 2 h"]] });
  const numeric = ["decade", "minRating", "maxRuntime"];
  const curOf = k => String(k === "sort" ? (_librarySort || "az") : (App.filter[k] || (numeric.includes(k) ? 0 : "")));
  const genres = _catGenres(list);
  const canList = !!(window.CvVideoLists && Auth.user);
  let saveOpen = false;
  const veil = document.createElement("div");
  veil.className = "cat-veil";
  const sh = document.createElement("div");
  sh.className = "cvf";
  sh.setAttribute("role", "dialog");
  sh.setAttribute("aria-modal", "true");
  sh.setAttribute("aria-labelledby", "cvf-t");
  const resultLabel = () => {
    if (isMovie && App.filter.tracks?.length) return tr("Voir les résultats");
    const n = isMovie ? filteredMovies().length : filteredSeries().length;
    return isMovie ? trn(n, "Voir {n} film", "Voir {n} films", { n: _catNum(n) }) : trn(n, "Voir {n} série", "Voir {n} séries", { n: _catNum(n) });
  };
  const render = () => {
    const scrolled = sh.querySelector(".cvf__body")?.scrollTop || 0;
    sh.innerHTML = `
      <div class="cvf__head">
        <h2 class="cvf__title" id="cvf-t">Filtres et tri</h2>
        <button type="button" class="cvf__x" data-x aria-label="Fermer">${_CAT_IC.x}</button>
      </div>
      <div class="cvf__body">
        <div class="cvf__grid">
          ${groups.map(g => `<section class="cvf__group${g.wide ? " cvf__group--wide" : ""}">
            <h3 class="cvf__label" id="cvf-g-${g.key}">${g.title}</h3>
            <div class="cvf__seg" role="radiogroup" aria-labelledby="cvf-g-${g.key}">
              ${g.opts.map(([v, l, full]) => `<button type="button" role="radio" data-k="${g.key}" data-v="${esc(String(v))}" aria-checked="${curOf(g.key) === String(v) ? "true" : "false"}"${full ? ` aria-label="${esc(full)}" title="${esc(full)}"` : ""}>${esc(l)}</button>`).join("")}
            </div></section>`).join("")}
          ${genres.length ? `<section class="cvf__group cvf__group--wide">
            <h3 class="cvf__label" id="cvf-g-genre">Genre</h3>
            <div class="cvf__chips" role="radiogroup" aria-labelledby="cvf-g-genre">
              ${[["", "Tous"]].concat(genres.map(([g]) => [g, g])).map(([v, l]) => `<button type="button" role="radio" data-g="${esc(v)}" aria-checked="${(App.filter.genre || "") === v ? "true" : "false"}">${esc(l)}</button>`).join("")}
            </div></section>` : ""}
          ${isMovie ? `<section class="cvf__group cvf__group--wide">
            <h3 class="cvf__label">Pistes et image</h3>
            <div class="cvf__chips">
              ${_CAT_TRACKS.map(([key, label]) => `<button type="button" data-track="${key}" aria-pressed="${!!App.filter.tracks?.includes(key)}">${label}</button>`).join("")}
            </div></section>` : ""}
        </div>
      </div>
      ${Auth.user ? `<form class="cvf__save${saveOpen ? "" : " hidden"}">
        <input name="name" maxlength="80" required placeholder="Nom de la recherche" aria-label="Nom de la recherche">
        <button type="submit" class="cvf__btn">Épingler</button>
        ${canList ? '<button type="button" class="cvf__btn" data-save>En faire une liste cinéma</button>' : ""}
      </form>` : ""}
      <div class="cvf__foot">
        <button type="button" class="cvf__btn cvf__btn--ghost" data-clear>Réinitialiser</button>
        ${Auth.user ? `<button type="button" class="cvf__btn cvf__btn--ghost" data-saveopen aria-expanded="${saveOpen}">Sauvegarder…</button>` : ""}
        <button type="button" class="cvf__apply" data-x>${resultLabel()}</button>
      </div>`;
    sh.querySelector(".cvf__body").scrollTop = scrolled;
    sh.querySelectorAll("[data-x]").forEach(b => b.addEventListener("click", () => close(true)));
    sh.querySelector("[data-saveopen]")?.addEventListener("click", e => {
      saveOpen = !saveOpen;
      e.currentTarget.setAttribute("aria-expanded", String(saveOpen));
      const form = sh.querySelector(".cvf__save");
      form.classList.toggle("hidden", !saveOpen);
      if (saveOpen) form.querySelector("input").focus();
    });
    sh.querySelector(".cvf__save")?.addEventListener("submit", async event => {
      event.preventDefault();
      const form = event.currentTarget;
      const button = form.querySelector('[type="submit"]');
      const name = new FormData(form).get("name").trim();
      if (!name) return;
      button.disabled = true;
      try { await _catSaveSearch(type, name); form.reset(); toast("Recherche épinglée."); }
      catch (error) { toast(error.message || "Impossible d’épingler la recherche.", "error"); }
      finally { button.disabled = false; }
    });
    sh.querySelectorAll("[data-track]").forEach(button => button.addEventListener("click", () => {
      const track = button.dataset.track;
      const flags = new Set(App.filter.tracks || []);
      if (flags.has(track)) flags.delete(track);
      else flags.add(track);
      button.setAttribute("aria-pressed", String(flags.has(track)));
      setCatalogFilter(type, { tracks: Array.from(flags).sort(), _keepScroll: true });
      sh.querySelector(".cvf__apply").textContent = resultLabel();
    }));
    sh.querySelector("[data-save]")?.addEventListener("click", () => {
      const f = App.filter;
      const decade = Number(f.decade) || 0;
      close(false);
      window.CvVideoLists.saveFilters({ kind: type, genre: f.genre, search: f.search, source: f.source,
        quality: f.quality, min_rating: f.minRating, watched: { watched: "seen", unwatched: "unseen", inprogress: "inprogress" }[f.watched],
        year_from: f.year || (decade > 1 ? decade : 0), year_to: f.year || (decade === 1 ? 1989 : decade ? decade + 9 : 0),
        sort: _librarySort === "az" ? "title" : _librarySort }, anchor);
    });
    sh.querySelector("[data-clear]").addEventListener("click", () => {
      _librarySort = "az";
      if (window.BubbleWall) BubbleWall.invalidate();
      _catClearFilters(type, false);
      setCatalogFilter(type, { showAll: true, _keepScroll: true });
      render(); focusFirst();
    });
    sh.querySelectorAll("[data-k]").forEach(b => b.addEventListener("click", () => {
      const k = b.dataset.k, raw = b.dataset.v;
      if (k === "sort") { _librarySort = raw || "az"; if (window.BubbleWall) BubbleWall.invalidate(); }
      else App.filter[k] = numeric.includes(k) ? Number(raw) : raw;
      setCatalogFilter(type, { _keepScroll: true });
      render();
      refocus(`[data-k="${k}"]`, "v", raw);
    }));
    sh.querySelectorAll("[data-g]").forEach(b => b.addEventListener("click", () => {
      const g = b.dataset.g;
      setCatalogFilter(type, { genre: g || null, source: null, showAll: !g, _keepScroll: true });
      render();
      refocus("[data-g]", "g", g);
    }));
  };
  const refocus = (selector, key, value) => [...sh.querySelectorAll(selector)].find(x => x.dataset[key] === value)?.focus({ preventScroll: true });
  const focusFirst = () => { const f = sh.querySelector('[aria-checked="true"]') || sh.querySelector("button"); if (f) f.focus({ preventScroll: true }); };
  const prevFocus = document.activeElement;
  function close(restore = true) {
    document.removeEventListener("keydown", onKey, true);
    document.body.classList.remove("cv-modal-open");
    sh.classList.add("is-leaving"); veil.classList.add("is-leaving");
    setTimeout(() => { sh.remove(); veil.remove(); }, 180);
    if (restore) { try { const t = (anchor && anchor.isConnected) ? anchor : prevFocus; if (t) t.focus({ preventScroll: true }); } catch (_) {} }
  }
  sh._close = close;
  function onKey(e) {
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); close(true); return; }
    if (e.key === "Tab") {           // focus piégé (§6.15)
      const f = [...sh.querySelectorAll("button:not(:disabled),input")].filter(x => x.offsetParent !== null);
      if (!f.length) return;
      if (e.shiftKey && document.activeElement === f[0]) { e.preventDefault(); f[f.length - 1].focus(); }
      else if (!e.shiftKey && document.activeElement === f[f.length - 1]) { e.preventDefault(); f[0].focus(); }
    }
  }
  veil.addEventListener("click", () => close(true));
  document.addEventListener("keydown", onKey, true);
  document.body.appendChild(veil);
  document.body.appendChild(sh);
  document.body.classList.add("cv-modal-open");
  render();
  focusFirst();
}

/* ── Filtres actifs = chips supprimables sous la barre (§6.6) ─────────────── */
function _catActiveRow(type) {
  const bar = $(type === "movie" ? "movies-filter-bar" : "series-filter-bar");
  if (!bar) return;
  let row = bar.nextElementSibling && bar.nextElementSibling.classList.contains("cat-active") ? bar.nextElementSibling : null;
  const f = App.filter, chips = [];
  if (!f.trending) {
    if (f.source)        chips.push([f.source, { source: null }]);
    if (f.decade)        chips.push([f.decade === 1 ? "Avant 1990" : tr("Années {d}", {d: f.decade}), { decade: 0 }]);
    if (f.year > 0)      chips.push([String(f.year), { year: 0 }]);
    if (f.minRating > 0) chips.push([tr("Note {n}+", {n: f.minRating}), { minRating: 0 }]);
    if (type === "movie" && f.quality) chips.push([f.quality, { quality: "" }]);
    const wl = { watched: "Vus", unwatched: "Non vus", inprogress: type === "movie" ? "En cours" : "" }[f.watched];
    if (wl) chips.push([wl, { watched: "" }]);
  }
  if (!chips.length) { if (row) row.remove(); return; }
  if (!row) {
    row = document.createElement("div");
    row.className = "cat-active";
    row.setAttribute("role", "group");
    row.setAttribute("aria-label", "Filtres actifs");
    bar.after(row);
    row.addEventListener("click", e => {
      const b = e.target.closest("button"); if (!b) return;
      if (b.hasAttribute("data-clear-all")) { _catClearFilters(row._type); return; }
      const p = row._patches[+b.dataset.i];
      if (p) setCatalogFilter(row._type, Object.assign({ _keepScroll: true }, p));
    });
  }
  row._type = type;
  row._patches = chips.map(c => c[1]);
  row.innerHTML = chips.map(([l], i) =>
    `<button type="button" class="cv-chip cv-chip--removable" data-i="${i}" aria-label="${esc(tr("Retirer le filtre {f}", {f: _catTx(l)}))}"><span>${esc(l)}</span>${_CAT_IC.x}</button>`).join("") +
    (chips.length > 1 ? `<button type="button" class="cat-link" data-clear-all>Tout effacer</button>` : "");
}

/* ── En-tête de grille : titre headline + compte + Trier ▾ + Grille/Mur (§6.8) ── */
function _setGridHeader(headerId, label, count, type, opts = {}) {
  const el = $(headerId);
  if (!el) return;
  el.className = "cat-head";
  const wallOk = !!opts.wallOk && !!window.BubbleWall;
  const sortLabel = (_CAT_SORTS.find(s => s[0] === _librarySort) || _CAT_SORTS[0])[1];
  el.innerHTML = `
    <div class="cat-head__text">
      <h2 class="cat-head__title">${esc(label)}</h2>
      <p class="cat-head__count cv-tnum">${_catCount(type, count)}</p>
      ${opts.scan ? `<p class="cat-track-status" role="status">${esc(opts.scan.error || (opts.scan.paused && opts.scan.busy ? "Vérification en pause pendant les lectures." : opts.scan.busy ? tr("Pistes vérifiées : {done} sur {total}", {done: opts.scan.done, total: opts.scan.total}) : opts.scan.unavailable ? tr("{n} titres non vérifiés", {n: opts.scan.unavailable}) : ""))}</p>` : ""}
    </div>
    <div class="cat-head__actions">
      <button type="button" class="cat-btn cat-btn--secondary cat-btn--sm${opts.table ? " hidden" : ""}" data-sort aria-haspopup="menu" aria-expanded="false">${_CAT_IC.sort}<span class="cat-btn__label">${esc(tr("Trier : {s}", {s: tr(sortLabel)}))}</span>${_CAT_IC.chev}</button>
      ${opts.scan?.error ? '<button type="button" class="cat-btn cat-btn--secondary cat-btn--sm" data-retry>Réessayer</button>' : ""}
      ${opts.table ? '<button type="button" class="cat-btn cat-btn--secondary cat-btn--sm" data-cols aria-haspopup="menu" aria-expanded="false">Colonnes</button>' : ""}
      ${opts.table && !opts.scan && type === "movie" ? '<button type="button" class="cat-btn cat-btn--secondary cat-btn--sm" data-pistes>Vérifier les pistes</button>' : ""}
      ${opts.layout ? `<div class="cv-seg cat-viewseg" role="group" aria-label="Affichage">
        <button type="button" class="cv-seg__item" data-v="compact" aria-checked="${!["cinema", "wall"].includes(_catViewMode) && !opts.table}" aria-pressed="${!["cinema", "wall"].includes(_catViewMode) && !opts.table}">Compacte</button>
        <button type="button" class="cv-seg__item" data-v="cinema" aria-checked="${_catViewMode === "cinema"}" aria-pressed="${_catViewMode === "cinema"}">Cinéma</button>
        ${opts.tableOk ? `<button type="button" class="cv-seg__item" data-v="table" aria-checked="${opts.table}" aria-pressed="${opts.table}">Tableau</button>` : ""}
        ${wallOk ? `<button type="button" class="cv-seg__item" data-v="wall" aria-checked="${_catViewMode === "wall"}" aria-pressed="${_catViewMode === "wall"}" title="Mur d'affiches" aria-label="Mur d'affiches">${_CAT_IC.wall}</button>` : ""}
      </div>` : ""}
    </div>`;
  el.classList.remove("hidden");
  el.querySelector("[data-sort]").addEventListener("click", e => _catSortMenu(type, e.currentTarget));
  el.querySelector("[data-retry]")?.addEventListener("click", () => { _catTrackScan = null; renderMovies(); });
  el.querySelector("[data-pistes]")?.addEventListener("click", () => { _catTableTracks = true; renderMovies(); });
  el.querySelector("[data-cols]")?.addEventListener("click", event => {
    const items = (type === "movie" ? _CAT_TABLE_COLUMNS : _CAT_SERIES_COLUMNS).slice(1).map(([key, label]) =>
      ({ label, key, checked: !_catTableHidden.has(key) }));
    _catMenu(event.currentTarget, "Colonnes visibles", items, item => {
      if (item.checked) _catTableHidden.add(item.key);
      else _catTableHidden.delete(item.key);
      try { localStorage.setItem("cv_cat_table_hidden", JSON.stringify([..._catTableHidden])); } catch (_) {}
      if (type === "movie") renderMovies(); else renderSeries();
      el.querySelector("[data-cols]")?.focus({preventScroll: true});
    });
  });
  el.querySelectorAll(".cat-viewseg [data-v]").forEach(b => b.addEventListener("click", () => setCatalogView(b.dataset.v)));
}

/* Mode « Tableau » : une ligne par film ou série avec son affiche, ses infos et ses actions.
   Les lignes arrivent par tranches de 60 (une grosse bibliothèque reste fluide). */
function _catTable(container, items, type, scan) {
  const isMovie = type === "movie";
  const keep = container.classList.contains("cat-grid--table") ? container._cvtShown || 0 : 0;
  _catResetGrid(container);
  // Langues et HDR ne sont connus qu'après « Vérifier les pistes » : pas de colonnes vides avant.
  const columns = (isMovie ? _CAT_TABLE_COLUMNS : _CAT_SERIES_COLUMNS).filter(([key]) => !_catTableHidden.has(key) && (scan || (key !== "audio" && key !== "hdr")));
  const locale = new Intl.Collator("fr", {numeric: true, sensitivity: "base"});
  const languages = new Intl.DisplayNames([cvI18n.loc("fr")], {type: "language"});
  const language = code => {
    if (code === "VFQ") return code;
    try { return languages.of(code) || code; } catch (_) { return code; }
  };
  const stamp = v => !v ? 0 : typeof v === "number" ? v * 1000 : (Date.parse(v) || 0);
  const genresOf = x => (x.genres || []).map(g => g && (g.name || g)).filter(Boolean).join(", ");
  const entries = items.map(item => {
    const base = {item, title: _catTitle(item, type), year: _catYear(item), rating: +item.vote_average || 0,
      genres: genresOf(item), added: stamp(item.added_at)};
    if (!isMovie) {
      const episodes = +item.episode_count || 0, seen = +item.watched_count || 0, watched = !!item.watched;
      const pct = !watched && episodes ? Math.min(100, Math.round(100 * seen / episodes)) : 0;
      return {...base, seasons: +item.number_of_seasons || 0, episodes, seen, watched, pct, status: watched ? 200 : pct, path: item.show_key};
    }
    const facets = scan?.facets.get(item.file_path);
    const watched = _isMovieWatched(item);
    const pct = watched ? 0 : _progressPctFor(item.file_path);
    return {...base, runtime: item.runtime || 0, quality: facets?.quality || item.quality || "",
      audio: [...new Set((facets?.audio || []).map(language))].join(", "), hdr: facets?.hdr || "",
      status: watched ? 200 : pct, watched, pct, path: item.file_path};
  });
  const key = _catTableSort.key;
  const order = _catTableSort.direction;
  const compare = (a, b) => {
    if (!a[key] || !b[key]) return Number(!a[key]) - Number(!b[key]);
    if (key === "quality") {
      const height = {SD: 360, "480p": 480, "720p": 720, "1080p": 1080, "1440p": 1440, "4K": 2160};
      return order * ((height[a[key]] || 0) - (height[b[key]] || 0));
    }
    if (typeof a[key] === "number") return order * (a[key] - b[key]);
    return order * locale.compare(a[key], b[key]);
  };
  entries.sort((a, b) => compare(a, b) || locale.compare(a.title, b.title));

  const dash = '<span class="cvt-none">—</span>';
  const duration = min => min >= 60 ? `${Math.floor(min / 60)} h ${String(min % 60).padStart(2, "0")}` : `${min} min`;
  const note = r => cvI18n.isEn ? r.toFixed(1) : r.toFixed(1).replace(".", ",");
  const day = t => new Date(t).toLocaleDateString(cvI18n.loc("fr-FR"), {day: "numeric", month: "short", year: "numeric"});
  const cell = (column, e) => {
    if (column === "year") return e.year ? String(e.year) : dash;
    if (column === "runtime") return e.runtime ? duration(e.runtime) : dash;
    if (column === "seasons" || column === "episodes") return e[column] ? _catNum(e[column]) : dash;
    if (column === "rating") return e.rating ? `<span class="cvt-note"><i aria-hidden="true">★</i> ${note(e.rating)}</span>` : dash;
    if (column === "genres") return e.genres ? esc(e.genres) : dash;
    if (column === "quality") return e.quality ? `<span class="cvt-tag${e.quality === "4K" ? " cvt-tag--gold" : ""}">${esc(e.quality)}</span>` : dash;
    if (column === "hdr") return e.hdr ? `<span class="cvt-tag">${esc(e.hdr)}</span>` : dash;
    if (column === "added") return e.added ? esc(day(e.added)) : dash;
    if (column === "status") {
      if (e.watched) return `<span class="cvt-seen">${_CAT_IC.tick}<span>Vu</span></span>`;
      if (!e.pct) return '<span class="cvt-none">Pas vu</span>';
      const p = isMovie ? _getProgress(e.path) : null;
      const text = !isMovie ? tr("{seen} sur {total} épisodes", {seen: e.seen, total: e.episodes})
        : p && p.duration > 0 ? tr("Reste {t}", {t: _catRemain(p.duration - p.position)}) : "En cours";
      return `<span class="cvt-progress" style="--p:${(e.pct / 100).toFixed(3)}" aria-hidden="true"></span>` +
        `<span class="cvt-remain">${esc(text)}</span>`;
    }
    return e[column] ? esc(String(e[column])) : dash;
  };
  const favButton = (e, i) => {
    const fav = !!e.item.favorite;
    return `<button type="button" class="cvt-act" data-row-act="fav" data-i="${i}" aria-pressed="${fav}" aria-label="${esc(tr(fav ? "Retirer de Ma liste" : "Ajouter à Ma liste"))}" title="Ma liste">${fav ? _CAT_IC.tick : _CAT_IC.plus}</button>`;
  };
  const row = (e, i) => {
    const m = e.item;
    const img = m.poster_path ? API.imageUrl(m.poster_path, "w185") : "";
    return `<tr data-i="${i}">${columns.map(([column]) => column === "title"
      ? `<th scope="row" data-c="title"><div class="cvt-film">
          <span class="cvt-poster" data-letter="${esc(e.title.charAt(0).toUpperCase())}">${img ? `<img src="${img}" alt="" loading="lazy" decoding="async">` : ""}</span>
          <span class="cvt-text">
            <button type="button" class="cvt-title" data-table-film="${i}" data-no-tr>${esc(e.title)}</button>
            <span class="cvt-sub">${_catIsNew(m) ? '<em class="cvt-new">Nouveau</em> ' : ""}<span data-no-tr>${esc(m.overview || "")}</span></span>
          </span></div></th>`
      : `<td data-c="${column}">${cell(column, e)}</td>`).join("")}<td data-c="actions"><div class="cvt-actions">
        <button type="button" class="cvt-act cvt-act--play" data-row-act="play" data-i="${i}" aria-label="${esc(tr("Lire {title}", {title: e.title}))}" title="Lecture">${_CAT_IC.play}</button>${favButton(e, i)}</div></td></tr>`;
  };

  container.classList.remove("cv-grid", "cards-grid");
  container.classList.add("cat-grid--table");
  container.removeAttribute("role");
  container.innerHTML = `<table class="cvt" aria-label="${isMovie ? "Catalogue des films" : "Catalogue des séries"}"><colgroup>${columns.map(([column]) => `<col data-c="${column}">`).join("")}<col data-c="actions"></colgroup>
    <thead><tr>${columns.map(([column, label]) =>
    `<th scope="col" data-c="${column}" aria-sort="${column === key ? (order === 1 ? "ascending" : "descending") : "none"}">
      <button type="button" data-table-sort="${column}">${tr(label)}${column === key ? (order === 1 ? " ↑" : " ↓") : ""}</button>
    </th>`).join("")}<th scope="col" data-c="actions"></th></tr></thead><tbody></tbody></table><div class="cvt-more" aria-hidden="true"></div>`;

  const body = container.querySelector("tbody"), more = container.querySelector(".cvt-more");
  let shown = 0;
  const append = count => {
    const next = entries.slice(shown, shown + count);
    if (!next.length) return;
    body.insertAdjacentHTML("beforeend", next.map((e, i) => row(e, shown + i)).join(""));
    shown += next.length;
    container._cvtShown = shown;
  };
  append(Math.max(60, keep));
  if (shown < entries.length && window.IntersectionObserver) {
    const io = new IntersectionObserver(seen => {
      if (!seen.some(s => s.isIntersecting)) return;
      append(60);
      io.unobserve(more);
      if (shown < entries.length) io.observe(more);   // encore visible : la tranche suivante suit
      else io.disconnect();
    }, {root: container.closest(".view"), rootMargin: "900px 0px"});
    io.observe(more);
    container._catIo = io;
  } else append(entries.length);

  body.addEventListener("error", e => { if (e.target.tagName === "IMG") e.target.remove(); }, true);
  container.querySelectorAll("[data-table-sort]").forEach(button => button.addEventListener("click", () => {
    const column = button.dataset.tableSort;
    // Note, date d'ajout, année : le plus grand d'abord au premier clic.
    const first = ["rating", "added", "year", "quality", "seasons", "episodes"].includes(column) ? -1 : 1;
    _catTableSort = {key: column, direction: key === column ? -order : first};
    _catTable(container, items, type, scan);
    container.querySelector(`[data-table-sort="${column}"]`)?.focus({preventScroll: true});
  }));
  const repaint = i => {
    const button = body.querySelector(`[data-row-act="fav"][data-i="${i}"]`);
    if (!button) return;
    const focused = document.activeElement === button;
    button.outerHTML = favButton(entries[i], i);
    if (focused) body.querySelector(`[data-row-act="fav"][data-i="${i}"]`)?.focus({preventScroll: true});
  };
  body.addEventListener("click", async event => {
    const act = event.target.closest("[data-row-act]");
    if (act) {
      const i = Number(act.dataset.i), e = entries[i];
      if (!e) return;
      if (act.dataset.rowAct === "play") {
        if (isMovie) playMovie(e.item); else _catPlaySeries(e.path);
        return;
      }
      const nv = !e.item.favorite;
      if (!isMovie) {                 // affiche son propre message et annule en cas d'échec
        if (await _toggleSeriesFavorite(e.path, nv, null)) e.item.favorite = nv;
        repaint(i);
        return;
      }
      e.item.favorite = nv;
      repaint(i);
      try { await API.toggleFavorite(e.path, nv); _catToast(nv ? "Ajouté à Ma liste" : "Retiré de Ma liste"); }
      catch (_) { e.item.favorite = !nv; repaint(i); _catToast("Impossible de modifier Ma liste", "error"); }
      return;
    }
    const line = event.target.closest("tr[data-i]");
    const entry = line && entries[Number(line.dataset.i)];
    if (!entry) return;
    if (isMovie) openMovieDetail(entry.path); else openSeriesDetail(entry.path);
  });
}

/* ── État vide / sans résultat (§6.17) ───────────────────────────────────── */
function _catEmpty(elId, type, kind) {
  const el = $(elId);
  if (!el) return;
  const notice = $((type === "movie" ? "movies" : "series") + "-load-error");
  if (!kind || (kind === "library" && notice && !notice.hidden)) { el.className = "cat-empty hidden"; el.innerHTML = ""; return; }
  el.className = "cat-empty";
  const q = (App.filter.search || "").trim();
  let ic = _CAT_IC.film, title, text, btn = "";
  if (kind === "search") {
    ic = _CAT_IC.search; title = tr("Aucun résultat pour « {q} »", {q: esc(q)});
    text = "Essaie le titre original, ou demande ce titre à l'administrateur.";
    btn = `<button type="button" class="cat-btn cat-btn--secondary" data-act="clear">Effacer la recherche</button>`;
  } else if (kind === "filter") {
    title = type === "movie" ? "Aucun film pour ces filtres" : "Aucune série pour ces filtres";
    text = "Retire un filtre ou élargis l'époque.";
    btn = `<button type="button" class="cat-btn cat-btn--secondary" data-act="clear">Effacer les filtres</button>`;
  } else {
    title = type === "movie" ? "Aucun film pour l'instant" : "Aucune série pour l'instant";
    text = (typeof _isAdminUser === "function" && _isAdminUser())
      ? "Lance un scan depuis Paramètres › Admin › Bibliothèque."
      : "La bibliothèque se remplit dès que de nouveaux titres arrivent sur le serveur.";
  }
  el.innerHTML = `<div class="cat-empty__icon">${ic}</div><h3 class="cat-empty__title">${title}</h3><p class="cat-empty__text">${text}</p>${btn}`;
  const b = el.querySelector('[data-act="clear"]');
  if (b) b.addEventListener("click", () => _catClearFilters(type));
}

/* ═══════════════════════════════════════════════════════════════════════════
   CARTE AFFICHE DE GRILLE `.cv-card--grid` (§6.2)
   Titre + méta TOUJOURS visibles sous l'affiche ; états lisibles sans survol :
   disque VU, barre « en cours » (2 % < p < 92 %, C4), NOUVEAU / INDISPONIBLE ;
   4K au survol et au focus seulement ; actions rapides après 600 ms de survol
   (souris) ; Maj+F10 / touche Menu = menu contextuel au clavier.
   ═══════════════════════════════════════════════════════════════════════════ */
function _catCardHtml(it, type, i = 0) {
  const isMovie = type === "movie";
  const key = isMovie ? it.file_path : it.show_key;
  const title = _catTitle(it, type);
  const year = _catYear(it) || "";
  const watched = isMovie ? _isMovieWatched(it) : !!it.watched;
  const pct = isMovie && !watched ? _progressPctFor(it.file_path) : 0;
  const p = pct ? _getProgress(it.file_path) : null;
  const remain = (p && p.duration > 0) ? _catRemain(p.duration - p.position) : "";
  const unavailable = !!it.missing;
  const img = it.poster_path ? API.imageUrl(it.poster_path, "w342") : "";
  const badgeA = unavailable
    ? `<span class="cv-badge cv-badge--unavailable cv-card__badge-a">${_CAT_IC.offline}Indisponible</span>`
    : (_catIsNew(it) ? `<span class="cv-badge cv-badge--new cv-card__badge-a">Nouveau</span>` : "");
  const badgeB = isMovie && it.quality === "4K" ? `<span class="cv-badge cv-badge--tech cv-card__badge-b">4K</span>` : "";
  const sub = isMovie ? tr("Film") : (it.number_of_seasons ? trn(it.number_of_seasons, "{n} saison", "{n} saisons") : tr("Série"));
  const meta = remain
    ? `<span class="cv-card__remain cv-tnum">${tr("Reste {t}", {t: remain})}</span>`
    : esc([year, sub].filter(Boolean).join(" · "));
  const aria = [title, year, isMovie ? tr("film") : tr("série"), watched ? tr("vu") : "", remain ? tr("en cours, reste {t}", {t: remain}) : "", unavailable ? tr("indisponible") : ""].filter(Boolean).join(", ");
  const href = isMovie ? `#/film/${encodeURIComponent(it.tmdb_id || key)}` : `#/serie/${encodeURIComponent(key)}`;
  const fav = !!it.favorite;
  return `<div class="cv-card cv-card--grid${unavailable ? " is-unavailable" : ""}${watched ? " is-watched" : ""}" role="listitem" data-type="${isMovie ? "movie" : "show"}" ${isMovie ? `data-fp="${esc(key)}"` : `data-show-key="${esc(key)}"`}>
  <a class="cv-card__link" href="${href}" aria-label="${esc(aria)}" data-focus-id="card-${esc(String(it.tmdb_id || key))}" tabindex="${i === 0 ? 0 : -1}" draggable="false">
    ${isMovie ? '<span class="cv-physical-poster">' : ''}
    <span class="cv-card__art" style="${_catFallbackVars(title)}">
      <span class="cv-card__fallback${img ? "" : " is-on"}" aria-hidden="true"><span class="cv-card__fallback-t" data-no-tr>${esc(title)}</span><span class="cv-card__fallback-c">C</span></span>
      ${img ? `<img class="cv-card__img" src="${img}" alt="" loading="lazy" decoding="async" draggable="false">` : ""}
      ${badgeA}${badgeB}
      <span class="cv-card__watched${watched ? " is-on" : ""}" aria-hidden="true">${_CAT_IC.tick}</span>
      <span class="cv-card__progress${pct ? " is-on" : ""}" style="--p:${(pct / 100).toFixed(3)}" aria-hidden="true"></span>
    </span>
    ${isMovie ? '</span>' : ''}
    <span class="cv-card__title" data-no-tr>${esc(title)}</span>
    <span class="cv-card__meta">${meta}</span>
  </a>
  <div class="cv-card__actions">
    <button type="button" class="cv-card__act cv-card__act--play" data-act="play" tabindex="-1" aria-label="${esc(tr("Lire {title}", {title}))}" title="Lecture">${_CAT_IC.play}</button>
    <button type="button" class="cv-card__act" data-act="fav" tabindex="-1" aria-pressed="${fav}" aria-label="${fav ? "Retirer de Ma liste" : "Ajouter à Ma liste"}" title="${fav ? "Dans Ma liste" : "Ma liste"}">${fav ? _CAT_IC.tick : _CAT_IC.plus}</button>
    ${isMovie ? `<button type="button" class="cv-card__act" data-act="watched" tabindex="-1" aria-pressed="${watched}" aria-label="${watched ? "Marquer non vu" : "Marquer vu"}" title="${watched ? "Vu" : "Marquer vu"}">${_CAT_IC.tick}</button>`
              : `<button type="button" class="cv-card__act" data-act="info" tabindex="-1" aria-label="Voir la fiche" title="Voir la fiche">${_CAT_IC.info}</button>`}
  </div>
</div>`;
}
// Retrouve l'objet catalogue d'une carte (film par chemin, série par clé).
function _catItemOf(card) {
  if (!card) return null;
  if (card._item) return card._item;
  if (card.dataset.type === "movie") return _movieByFp(card.dataset.fp) || null;
  const k = card.dataset.showKey;
  return (App.series || []).find(s => s.show_key === k) || null;
}
function _catOpenCard(card) {
  if (card.dataset.type === "movie") openMovieDetail(card.dataset.fp);
  else openSeriesDetail(card.dataset.showKey);
}
function _catOnCardClick(e, card) {
  const act = e.target.closest("[data-act]");
  e.preventDefault();
  if (!act) { _catOpenCard(card); return; }
  e.stopPropagation();
  _catCardAction(card, act.dataset.act, _catItemOf(card), act);
}
// Délégation : UN écouteur par grille (1 600 cartes sans 5 000 écouteurs).
function _catBindGrid(container) {
  if (!container || container._catBound) return;
  container._catBound = true;
  container.addEventListener("click", e => {
    if (container.classList.contains("bub-wall")) return;   // le mur a ses propres écouteurs
    const card = e.target.closest(".cv-card--grid");
    if (!card || !container.contains(card) || card._catOwn) return;
    _catOnCardClick(e, card);
  });
  container.addEventListener("keydown", e => _catGridKeys(e, container));
  container.addEventListener("focusin", e => {
    const link = e.target.closest(".cv-card__link");
    if (!link) return;
    container.querySelectorAll('.cv-card__link[tabindex="0"]').forEach(l => { if (l !== link) l.tabIndex = -1; });
    link.tabIndex = 0;
  });
  // Image : fondu à la fin du décodage ; échec → repli titré (jamais de pellicule grise)
  container.addEventListener("load", e => {
    if (e.target.classList && e.target.classList.contains("cv-card__img")) e.target.classList.add("is-loaded");
  }, true);
  container.addEventListener("error", e => _catImgError(e.target), true);
}
function _catImgError(img) {
  if (!img || !img.classList || !img.classList.contains("cv-card__img")) return;
  if (!img._retried) { img._retried = true; const again = img.src + (img.src.includes("?") ? "&" : "?") + "r=1"; setTimeout(() => { img.src = again; }, 1500); return; }
  const fb = img.parentNode && img.parentNode.querySelector(".cv-card__fallback");
  if (fb) fb.classList.add("is-on");
  img.remove();
}
// Navigation 2D stricte au clavier / à la télécommande (§7.4 « Grilles »).
function _catGridKeys(e, container) {
  const link = e.target.closest && e.target.closest(".cv-card__link");
  if (!link || !container.contains(link)) return;
  if (e.key === "ContextMenu" || (e.key === "F10" && e.shiftKey)) {
    e.preventDefault();
    _catCardContext(link.closest(".cv-card--grid"), link);
    return;
  }
  const keys = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: "up", ArrowDown: "down", Home: "home", End: "end" };
  if (!(e.key in keys)) return;
  const cols = Math.max(1, getComputedStyle(container).gridTemplateColumns.split(" ").filter(Boolean).length);
  const nearEnd = Math.max(12, cols);
  let links = [...container.querySelectorAll(".cv-card__link")];
  const canAppend = container._catItems && container._catN < container._catItems.length;
  // Mode TV : tv-nav.js (lot W1) a déjà déplacé le focus en phase de capture.
  if (e.defaultPrevented) {
    if (canAppend && links.indexOf(document.activeElement) >= links.length - nearEnd) _catAppendChunk(container);
    return;
  }
  // Bas de la partie rendue : on rend la tranche suivante avant de descendre.
  const i = links.indexOf(link);
  if (canAppend && (e.key === "End" || ((e.key === "ArrowDown" || e.key === "ArrowRight") && i >= links.length - nearEnd))) {
    _catAppendChunk(container);
    links = [...container.querySelectorAll(".cv-card__link")];
  }
  const k = keys[e.key];
  let j = i;
  if (k === "up") j = i - cols; else if (k === "down") j = i + cols;
  else if (k === "home") j = 0; else if (k === "end") j = links.length - 1;
  else j = i + k;
  if (k === "down" && j >= links.length && Math.floor(i / cols) < Math.floor((links.length - 1) / cols)) j = links.length - 1;
  if (j < 0 || j >= links.length || j === i) return;
  e.preventDefault();
  link.tabIndex = -1;
  links[j].tabIndex = 0;
  links[j].focus({ preventScroll: true });
  links[j].scrollIntoView({ block: "nearest" });
}
// Menu contextuel clavier (Maj+F10 / touche Menu) : mêmes actions que le survol.
function _catCardContext(card, anchor) {
  const it = _catItemOf(card); if (!it) return;
  const isMovie = card.dataset.type === "movie";
  const items = [{ label: "Lecture", act: "play" }, { label: it.favorite ? "Retirer de Ma liste" : "Ajouter à Ma liste", act: "fav" }];
  if (window.CvVideoLists && Auth.user) items.push({ label: "Ajouter à une liste cinéma", act: "video-list" });
  if (isMovie && window.CvVideoQueue && it.file_path && +it.missing !== 1) items.push({ label: "Ajouter à la file vidéo", act: "video-queue" });
  if (isMovie) items.push({ label: _isMovieWatched(it) ? "Marquer non vu" : "Marquer vu", act: "watched" });
  items.push({ label: "Voir la fiche", act: "info" });
  _catMenu(anchor, _catTitle(it, isMovie ? "movie" : "show"), items, x => _catCardAction(card, x.act, it, null));
}
async function _catCardAction(card, act, it, btn) {
  const isMovie = card.dataset.type === "movie";
  if (act === "info") { _catOpenCard(card); return; }
  if (act === "play") {
    if (isMovie) { if (it) playMovie(it); else _catOpenCard(card); }
    else _catPlaySeries(card.dataset.showKey);
    return;
  }
  if (!it) return;
  if (act === "video-queue" && isMovie) {
    window.CvVideoQueue?.add({ kind: "movie", path: it.file_path, title: _catTitle(it, "movie") });
    return;
  }
  if (act === "video-list") {
    const kind = isMovie ? "movie" : "show";
    window.CvVideoLists?.add(kind, isMovie ? it.file_path : card.dataset.showKey, _catTitle(it, kind), card.querySelector(".cv-card__link"));
    return;
  }
  if (act === "fav") {
    const nv = !it.favorite;
    if (isMovie) {
      it.favorite = nv; _catPaintCard(card, it);
      try {
        await API.toggleFavorite(it.file_path, nv);
        _catToast(nv ? "Ajouté à Ma liste" : "Retiré de Ma liste");
        if (App.view === "favorites") renderFavorites();
      } catch (_) { it.favorite = !nv; _catPaintCard(card, it); _catToast("Impossible de modifier Ma liste", "error"); }
    } else {
      const ok = await _toggleSeriesFavorite(card.dataset.showKey, nv, null);
      if (ok) it.favorite = nv;
      _catPaintCard(card, it);
    }
    return;
  }
  if (act === "watched" && isMovie) {
    const nv = !_isMovieWatched(it);
    try { await _setMovieWatched(it.file_path, nv); _catToast(nv ? "Marqué comme vu" : "Marqué non vu"); }
    catch (_) { _catToast("Impossible de modifier l'état « vu »", "error"); }
    _catPaintCard(card, it);
  }
}
// Repeint une carte de grille existante (vu, progression, Ma liste) sans la recréer.
function _catPaintCard(card, it) {
  if (!card || !it) return;
  const isMovie = card.dataset.type === "movie";
  const watched = isMovie ? _isMovieWatched(it) : !!it.watched;
  const pct = isMovie && !watched ? _progressPctFor(it.file_path) : 0;
  card.classList.toggle("is-watched", watched);
  const w = card.querySelector(".cv-card__watched"); if (w) w.classList.toggle("is-on", watched);
  const pr = card.querySelector(".cv-card__progress");
  if (pr) { pr.classList.toggle("is-on", pct > 0); pr.style.setProperty("--p", (pct / 100).toFixed(3)); }
  const meta = card.querySelector(".cv-card__meta");
  const p = pct ? _getProgress(it.file_path) : null;
  if (meta && isMovie) {
    meta.innerHTML = (p && p.duration > 0)
      ? `<span class="cv-card__remain cv-tnum">${tr("Reste {t}", {t: _catRemain(p.duration - p.position)})}</span>`
      : esc([_catYear(it) || "", tr("Film")].filter(Boolean).join(" · "));
  }
  const fav = card.querySelector('[data-act="fav"]');
  if (fav) {
    fav.setAttribute("aria-pressed", it.favorite ? "true" : "false");
    fav.setAttribute("aria-label", it.favorite ? "Retirer de Ma liste" : "Ajouter à Ma liste");
    fav.title = it.favorite ? "Dans Ma liste" : "Ma liste";
    fav.innerHTML = it.favorite ? _CAT_IC.tick : _CAT_IC.plus;
  }
  const wb = card.querySelector('[data-act="watched"]');
  if (wb) { wb.setAttribute("aria-pressed", watched ? "true" : "false"); wb.setAttribute("aria-label", watched ? "Marquer non vu" : "Marquer vu"); wb.title = watched ? "Vu" : "Marquer vu"; }
}
// Mise à jour SUR PLACE des cartes de grille (branchée sur _applyCardState / _applySeriesWatched).
function _catGridState(fp) {
  if (!fp) return;
  let cards;
  try { cards = document.querySelectorAll(`.cv-card--grid[data-fp="${CSS.escape(fp)}"]`); } catch (_) { return; }
  if (!cards.length) return;
  const m = _movieByFp(fp);
  cards.forEach(c => _catPaintCard(c, m || c._item));
}
function _catGridStateShow(showKey) {
  if (!showKey) return;
  let cards;
  try { cards = document.querySelectorAll(`.cv-card--grid[data-show-key="${CSS.escape(showKey)}"]`); } catch (_) { return; }
  const s = (App.series || []).find(x => x.show_key === showKey);
  cards.forEach(c => _catPaintCard(c, s || c._item));
}
(function _catHookState() {
  // On ENVELOPPE les fonctions d'état existantes (lot accueil / fiches) au lieu de
  // les réécrire : les cartes de grille suivent « vu » et la progression sur place.
  if (typeof window._applyCardState === "function" && !window._applyCardState._cat) {
    const orig = window._applyCardState;
    const wrapped = function (fp) { const r = orig.apply(this, arguments); try { _catGridState(fp); } catch (_) {} return r; };
    wrapped._cat = true;
    window._applyCardState = wrapped;
  }
  if (typeof window._applySeriesWatched === "function" && !window._applySeriesWatched._cat) {
    const orig = window._applySeriesWatched;
    const wrapped = function (showKey) { const r = orig.apply(this, arguments); try { _catGridStateShow(showKey); } catch (_) {} return r; };
    wrapped._cat = true;
    window._applySeriesWatched = wrapped;
  }
  window.addEventListener("cv:watched", e => { const fp = e && e.detail && e.detail.file_path; if (fp) _catGridState(fp); });
})();
// Les petites tranches laissent une occasion de repeindre entre les ajouts.
const _CAT_CHUNK = 48;
function _catResetGrid(container) {
  container._catIo?.disconnect();
  if (container._catFrame) cancelAnimationFrame(container._catFrame);
  container._catIo = null;
  container._catMore = null;
  container._catItems = null;
  container._catTf = null;
  container._catN = 0;
  container._catFrame = 0;
}
function _catRenderGrid(container, items, typeOf) {
  if (!container) return;
  container.classList.remove("bub-wall", "flt", "bub-focus", "cards-grid", "lib-mode", "hidden");
  container.classList.add("cv-grid");
  container.setAttribute("role", "list");
  // Actualisation en arrière-plan (library-updates → CvLiveDom) : on redessine au moins
  // autant de cartes qu'avant. Repartir de la 1re tranche raccourcissait la page et le
  // défilement retombait vers le haut.
  const keep = window.CvLiveDom?.active && container._catItems ? (container._catN || 0) : 0;
  _catResetGrid(container);
  container._catItems = items;
  container._catTf = typeof typeOf === "function" ? typeOf : () => typeOf;
  container.innerHTML = "";
  _catBindGrid(container);
  _catAppendChunk(container);
  while (container._catN < Math.min(keep, items.length)) _catAppendChunk(container);
}
function _catScheduleChunk(container, marker) {
  if (!marker || container._catMore !== marker || container._catFrame) return;
  container._catFrame = requestAnimationFrame(() => {
    container._catFrame = 0;
    if (marker.isConnected && container._catMore === marker && marker.parentElement === container) {
      _catAppendChunk(container);
    }
  });
}
function _catAppendChunk(c) {
  const items = c._catItems || [];
  const start = c._catN || 0;
  if (start >= items.length) return;
  if (c._catFrame) { cancelAnimationFrame(c._catFrame); c._catFrame = 0; }
  const end = Math.min(items.length, start + _CAT_CHUNK);
  if (c._catMore) {
    c._catIo?.unobserve(c._catMore);
    c._catMore.remove();
    c._catMore = null;
  }
  const previous = c.lastElementChild;
  c.insertAdjacentHTML("beforeend", items.slice(start, end).map((it, k) => _catCardHtml(it, c._catTf(it), start + k)).join(""));
  c._catN = end;
  // Le gestionnaire « load » couvre les images normales. Vérifier le cache
  // uniquement dans la tranche qui vient d'être ajoutée.
  for (let card = previous ? previous.nextElementSibling : c.firstElementChild; card; card = card.nextElementSibling) {
    const img = card.querySelector(".cv-card__img");
    if (img?.complete && img.naturalWidth) img.classList.add("is-loaded");
  }
  if (end < items.length) {
    const s = document.createElement("div");
    s.className = "cv-grid__more";
    s.setAttribute("aria-hidden", "true");
    c._catMore = s;
    c.appendChild(s);
    if ("IntersectionObserver" in window) {
      if (!c._catIo) {
        c._catIo = new IntersectionObserver(entries => {
          const current = c._catMore;
          if (entries.some(entry => entry.target === current && entry.isIntersecting)) _catScheduleChunk(c, current);
        }, { root: c.closest(".view"), rootMargin: "650px 0px" });
      }
      c._catIo.observe(s);
    } else _catScheduleChunk(c, s);
  }
}
// Cartes autonomes (profil, autres lots) : même rendu, écouteurs propres.
function _catMakeCard(it, type) {
  const t = document.createElement("div");
  t.innerHTML = _catCardHtml(it, type, 0);
  const card = t.firstElementChild;
  card._catOwn = true;
  card._item = it;
  card.addEventListener("click", e => _catOnCardClick(e, card));
  const img = card.querySelector(".cv-card__img");
  if (img) {
    img.addEventListener("load", () => img.classList.add("is-loaded"));
    img.addEventListener("error", () => _catImgError(img));
  }
  return card;
}
function makeMovieCard(m) { return _catMakeCard(m, "movie"); }
function makeSeriesCard(s) { return _catMakeCard(s, "show"); }

// Lecture directe d'une série (billboard, actions rapides) : même règle que la fiche (C5).
async function _catPlaySeries(showKey) {
  if (!showKey) return;
  const current = _beginOpening("", showKey);
  let d;
  d = await _withTimeout(API.seriesDetail(showKey), 5000);
  if (!current()) return;
  if (!d) { _endOpening(); openSeriesDetail(showKey); return; }
  let ip = null, nx = null;
  try {
    const all = ((await _withTimeout(API.inProgress(), 900)) || []).filter(x => x.type === "episode" && x.show_key === showKey);
    ip = all.find(x => !x.next_episode) || null;
    nx = all.find(x => x.next_episode) || null;
  } catch (_) {}
  if (!current()) return;
  const tgt = _seriesPlayTarget(d, ip, nx);
  const ep = tgt.ep;
  if (!ep || !ep.file_path) { _endOpening(); openSeriesDetail(showKey); return; }
  const label = `${d.name} — ${_sxex(ep.season_number, ep.episode_number)} — ${ep.title || ""}`;
  const progress = await _withTimeout(API.seriesProgress(ep.file_path), 1500);
  if (!current()) return;
  App._explicitResume = !!tgt.resuming;
  Player.open(ep.file_path, label, _resumeStart(progress), _buildEpCtx(d, ep.file_path));
}

/* ═══════════════════════════════════════════════════════════════════════════
   RENDUS FILMS / SÉRIES
   Accueil = billboard + rangées ; Parcourir, genre, filtres ou recherche =
   VRAIE grille filtrée et triée (CAT-02). Le mur d'affiches n'est qu'une
   option de « Parcourir » sans filtre.
   ═══════════════════════════════════════════════════════════════════════════ */
const _catLandingCache = new Map();
function _catRender(type, options = {}) {
  const isMovie = type === "movie";
  const pre = isMovie ? "movies" : "series";
  const ipEl = $(`${pre}-in-progress`);
  const rowsWrap = $(`${pre}-rows`);
  const gridWrap = $(`${pre}-grid`);
  if (!rowsWrap || !gridWrap) return;
  const f = App.filter;
  // Returning to an unchanged landing page keeps its cards and scroll positions.
  // Explicit renders (scan, watched state, filters) still rebuild it normally.
  const state = { items: isMovie ? App.movies : App.series,
    episodes: App.homeData?.new_episodes || App._homeNewEps,
    top: isMovie ? App._top10Movies : App._top10Shows, day: new Date().toDateString() };
  state.count = state.items?.length;
  const cached = _catLandingCache.get(type);
  if (options.reuse && cached && rowsWrap.firstElementChild && gridWrap.classList.contains('hidden') &&
      !f.search && !f.genre && !f.showAll && !f.trending && !_catAdvCount(type) && !(isMovie && f.source) &&
      Object.keys(state).every(key => state[key] === cached[key]) &&
      state.items.every((item, i) => {
        const prev = cached.flags[i];
        return prev[0] === item.show_key && prev[1] === item.watched && prev[2] === item.watched_count &&
          prev[3] === item.episode_count && prev[4] === item.number_of_seasons && prev[5] === item.favorite;
      })) return;
  _catSyncBar(type);
  _catActiveRow(type);
  const q = (f.search || "").trim();
  const adv = _catAdvCount(type) > 0;
  const hasFilter = !!(q || f.genre || adv || (isMovie && f.source));
  if (hasFilter || f.showAll) {
    _placeBillboard(pre, [], type === "movie" ? "movie" : "show", false);   // masqué en mode grille
    rowsWrap.innerHTML = "";
    if (ipEl) ipEl.style.display = "none";        // « Reprendre » vit sur l'accueil du catalogue
    const all = isMovie ? App.movies : _catSeries();
    const tableOk = !document.documentElement.classList.contains("tv") && matchMedia("(min-width: 850px)").matches;
    const table = tableOk && _catViewMode === "table";
    const scan = isMovie && (f.tracks?.length || table && _catTableTracks)
      ? _catScanTracks(filteredMovies({withoutTracks: true}), f.tracks || []) : null;
    if (isMovie && !scan) _catTrackScan = null;
    const list = _sortLibrary(isMovie ? filteredMovies() : filteredSeries(), type);
    const label = q ? tr("Résultats pour « {q} »", {q})
      : f.genre ? f.genre
      : f.source ? f.source
      : (isMovie ? "Tous les films" : "Toutes les séries");
    const pure = f.showAll && !hasFilter;
    _setGridHeader(`${pre}-lib-header`, label, list.length, type, {layout: true, scan, table, tableOk, wallOk: pure && list.length > 0 });
    _catEmpty(`${pre}-empty`, type, list.length || scan?.busy || scan?.error ? null : (!all.length ? "library" : q ? "search" : "filter"));
    gridWrap.classList.toggle("cat-grid--cinema", _catViewMode === "cinema");
    gridWrap.classList.toggle("cat-grid--compact", _catViewMode !== "cinema");
    gridWrap.classList.toggle("cat-grid--table", table);
    gridWrap.classList.remove("hidden");
    if (!list.length) { _catResetGrid(gridWrap); gridWrap.innerHTML = ""; gridWrap.classList.add("hidden"); return; }
    if (table) {
      _catTable(gridWrap, list, isMovie ? "movie" : "show", scan);
    } else if (pure && _catViewMode === "wall" && window.BubbleWall) {
      _catResetGrid(gridWrap);
      gridWrap.classList.remove("cv-grid", "lib-mode");
      gridWrap.removeAttribute("role");
      gridWrap.classList.add("cards-grid");            // habillage bubbles.css
      BubbleWall.mount(gridWrap, list.filter(x => x.poster_path), isMovie ? "movie" : "show", null);
    } else {
      _catRenderGrid(gridWrap, list, isMovie ? "movie" : "show");
    }
  } else {
    if (isMovie) _catTrackScan = null;
    if (ipEl) ipEl.style.display = "";
    gridWrap.classList.add("hidden");
    _catResetGrid(gridWrap);
    gridWrap.innerHTML = "";
    _catEmpty(`${pre}-empty`, type, (isMovie ? App.movies : _catSeries()).length ? null : "library");
    const hdr = $(`${pre}-lib-header`); if (hdr) hdr.classList.add("hidden");
    if (isMovie) buildMoviesRows(rowsWrap); else buildSeriesRows(rowsWrap);
    // Only the series landing uses options.reuse. Its mutable flags can be
    // compared directly on return without allocating catalogue-sized strings.
    if (!isMovie) {
      state.flags = state.items.map(item => [item.show_key, item.watched, item.watched_count,
        item.episode_count, item.number_of_seasons, item.favorite]);
      _catLandingCache.set(type, state);
    }
  }
}
function renderMovies() {
  const ipEl = $("movies-in-progress");
  if (App.filter.trending) {
    const grid = $("movies-grid");
    if (grid) _catResetGrid(grid);
    _catSyncBar("movie"); _catActiveRow("movie"); _catEmpty("movies-empty", "movie", null);
    if (ipEl) ipEl.style.display = "none";
    renderTrendingPage();
    return;
  }
  _catRender("movie");
}
function renderSeries(options) {
  _catRender("show", options);
}

/* ═══════════════════════════════════════════════════════════════════════════
   MA LISTE (C6 — films ET séries, par compte) : en-tête de page + onglets
   Tout · Films · Séries + vraie grille. Plus de rangée « Reprendre » hors
   sujet ni de bannière en double (CAT-07, FAV-01, COPY-01).
   ═══════════════════════════════════════════════════════════════════════════ */
function renderFavorites(fromServer = null) {
  // Rendu immédiat depuis le catalogue (drapeaux `favorite` par compte, C6), puis
  // réalignement sur GET /api/favorites (ordre « ajouté récemment », titres absents
  // du catalogue chargé).
  const movies = fromServer ? fromServer.movies : (App.movies || []).filter(m => m.favorite);
  const shows  = fromServer ? fromServer.shows  : (App.series || []).filter(s => s.favorite);
  if (!fromServer) _refreshFavoritesFromServer();
  const n = movies.length + shows.length;
  const countEl = $("fav-count");
  if (countEl) {
    const parts = [];
    if (movies.length) parts.push(_catCount("movie", movies.length));
    if (shows.length)  parts.push(_catCount("show", shows.length));
    countEl.textContent = n === 0 ? tr("Les films et séries que tu gardes pour plus tard.") : trn(n, "{n} titre · {parts}", "{n} titres · {parts}", {n: _catNum(n), parts: parts.join(", ")});
  }
  const tabs = $("fav-tabs");
  if (tabs) {
    if (!tabs._catBound) {
      tabs._catBound = true;
      tabs.addEventListener("click", e => {
        const b = e.target.closest("[data-tab]"); if (!b) return;
        _catFavTab = b.dataset.tab;
        renderFavorites(tabs._last || null);
      });
      tabs.addEventListener("keydown", e => {
        if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return;
        const bs = [...tabs.querySelectorAll("[data-tab]")];
        const i = bs.indexOf(document.activeElement);
        const nx = bs[(i + (e.key === "ArrowRight" ? 1 : bs.length - 1)) % bs.length];
        if (nx) { e.preventDefault(); nx.focus(); nx.click(); }
      });
    }
    tabs._last = fromServer;
    tabs.classList.toggle("hidden", n === 0);
    tabs.querySelectorAll("[data-tab]").forEach(b => {
      const on = b.dataset.tab === _catFavTab;
      b.setAttribute("aria-selected", on ? "true" : "false");
      b.tabIndex = on ? 0 : -1;
      const c = b.querySelector(".cat-tabcount");
      if (c) c.textContent = _catNum(b.dataset.tab === "movie" ? movies.length : b.dataset.tab === "show" ? shows.length : n);
    });
  }
  const items = [];
  if (_catFavTab !== "show")  movies.forEach(m => items.push([m, "movie"]));
  if (_catFavTab !== "movie") shows.forEach(s => items.push([s, "show"]));
  const grid = $("favorites-grid");
  const empty = $("favorites-empty");
  if (grid) {
    if (items.length) {
      _catRenderGrid(grid, items.map(x => x[0]), it => (items.find(y => y[0] === it) || [0, "movie"])[1]);
    } else { _catResetGrid(grid); grid.innerHTML = ""; grid.classList.add("hidden"); }
  }
  if (empty) {
    if (items.length) { empty.className = "cat-empty hidden"; empty.innerHTML = ""; }
    else {
      empty.className = "cat-empty";
      const none = n === 0;
      empty.innerHTML = `<div class="cat-empty__icon">${_CAT_IC.list}</div>
        <h3 class="cat-empty__title">${none ? "Ta liste est vide" : (_catFavTab === "movie" ? "Aucun film dans ta liste" : "Aucune série dans ta liste")}</h3>
        <p class="cat-empty__text">Ajoute des films et des séries avec le bouton + de leur fiche, ou depuis une affiche.</p>
        <button type="button" class="cat-btn cat-btn--secondary" data-go="${_catFavTab === "show" ? "series" : "movies"}">${_catFavTab === "show" ? "Explorer les séries" : "Explorer les films"}</button>`;
      const b = empty.querySelector("[data-go]");
      if (b) b.addEventListener("click", () => setView(b.dataset.go));
    }
  }
  if (App.view === "favorites" && typeof _updateCountBadge === "function") _updateCountBadge();
}

/* ═══════════════════════════════════════════════════════════════════════════
   BILLBOARD DU CATALOGUE (§6.9) — même anatomie que l'Accueil :
   plein cadre, kicker OR, titre display, méta en texte, synopsis 3 lignes,
   [▶ Lecture | Reprendre · reste X] blanc + [+ Ma liste] + [ⓘ Plus d'infos],
   pagination en barres qui se remplissent en 8 s. Rotation en pause au
   survol, au focus, onglet caché, hors écran, fiche ouverte, mouvement réduit.
   Séries : bouton Lecture aussi (règle C5), plus seulement « Plus d'infos » (CAT-05).
   ═══════════════════════════════════════════════════════════════════════════ */
function _dailyShuffle(arr, salt) {
  let s = Number(new Date().toISOString().slice(0, 10).replace(/-/g, "")) + (salt || 0) * 7919;
  const rnd = () => (s = (s * 1103515245 + 12345) % 2147483648) / 2147483648;
  const a = [...arr];
  for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(rnd() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; }
  return a;
}
/* Logo + classification d'un titre du billboard, lus UNE fois dans sa fiche. */
const _bbExtraCache = new Map();
function _bbExtra(it, isShow) {
  const k = isShow ? "s:" + it.show_key : "m:" + it.file_path;
  if (!_bbExtraCache.has(k)) {
    const p = (isShow ? API.seriesDetail(it.show_key) : API.movieDetail(it.file_path))
      .then(d => d ? { logo: d.logo_path || "", cert: String(d.certification || d.content_rating || "") } : null)
      .catch(() => { _bbExtraCache.delete(k); return null; });
    _bbExtraCache.set(k, p);
  }
  return _bbExtraCache.get(k);
}
function buildBillboard(pool, type) {
  const isShow = type === "show";
  const cands = pool.filter(x => x.backdrop_path && x.overview && (x.vote_average || 0) >= 6.5 && !x.missing);
  if (cands.length < 2) return null;
  // Pondération : les titres non vus d'abord (on met en avant ce qui reste à voir).
  const unseen = cands.filter(x => !(isShow ? x.watched : x.watch_status === "watched"));
  const items = _dailyShuffle(unseen.length >= 4 ? unseen : cands, isShow ? 11 : 4).slice(0, 6);
  const DUR = 8000;
  const bb = document.createElement("section");
  bb.className = "billb";
  bb.setAttribute("aria-roledescription", "carrousel");
  bb.setAttribute("aria-label", isShow ? "Séries à la une" : "Films à la une");
  bb.innerHTML = `
    <div class="billb__media" aria-hidden="true"><img class="billb__img is-on" alt="" decoding="async"><img class="billb__img" alt="" decoding="async"></div>
    <div class="billb__scrim" aria-hidden="true"></div>
    <div class="billb__content">
      <p class="billb__kicker">${isShow ? "À la une · Série" : "À la une · Film"}</p>
      <img class="billb__logo" alt="" decoding="async" hidden>
      <h2 class="billb__title" data-no-tr></h2>
      <p class="billb__meta cv-tnum"></p>
      <p class="billb__synopsis" data-no-tr></p>
      <div class="billb__actions">
        <button type="button" class="billb__btn billb__btn--play">${_CAT_IC.play}<span class="billb__play-label">Lecture</span></button>
        <button type="button" class="billb__icon billb__fav" aria-pressed="false" aria-label="Ajouter à Ma liste" title="Ma liste">${_CAT_IC.plus}</button>
        <button type="button" class="billb__btn billb__btn--secondary billb__info" aria-label="Plus d'infos">${_CAT_IC.info}<span class="billb__info-label">Plus d'infos</span></button>
      </div>
    </div>
    <div class="billb__pager" role="group" aria-label="Diapositives"></div>`;
  const imgs = [...bb.querySelectorAll(".billb__img")];
  const compact = () => window.matchMedia("(max-width: 599px)").matches;
  const imgUrl = it => compact() && it.poster_path ? API.imageUrl(it.poster_path, "w780") : API.imageUrl(it.backdrop_path, "w1280");
  let idx = 0, front = 0, elapsed = 0, lastTick = 0, hovering = false, inView = true;
  const pager = bb.querySelector(".billb__pager");
  if (items.length > 1) {
    items.forEach((it, i) => {
      const d = document.createElement("button");
      d.type = "button";
      d.className = "billb__dot";
      d.setAttribute("aria-label", tr("Diapo {i} sur {n} : {title}", {i: i + 1, n: items.length, title: isShow ? it.name : it.title}));
      d.innerHTML = `<span class="billb__dot-fill"></span>`;
      d.addEventListener("click", e => { e.stopPropagation(); show(i); });
      pager.appendChild(d);
    });
  }
  const cur = () => items[idx];
  const paintFav = it => {
    const b = bb.querySelector(".billb__fav");
    const on = !!it.favorite;
    b.setAttribute("aria-pressed", on ? "true" : "false");
    b.setAttribute("aria-label", on ? "Retirer de Ma liste" : "Ajouter à Ma liste");
    b.title = on ? "Dans Ma liste" : "Ma liste";
    b.innerHTML = on ? _CAT_IC.tick : _CAT_IC.plus;
  };
  const paint = (it, first) => {
    const url = imgUrl(it);
    if (first) { imgs[0].src = url; paintText(it); return; }
    // Le texte change EN MÊME TEMPS que l'image (jamais « Mary » sur l'image de
    // Baby Boss pendant le chargement) : on attend l'image, 1,5 s au plus.
    const back = imgs[1 - front];
    const myIdx = idx;
    let done = false;
    const swap = () => {
      if (done) return; done = true;
      back.onload = back.onerror = null;
      if (myIdx !== idx) return;                       // une autre diapo a pris la main
      back.classList.add("is-on"); imgs[front].classList.remove("is-on"); front = 1 - front;
      paintText(it);
    };
    back.src = url;
    if (back.complete && back.naturalWidth) swap();
    else { back.onload = swap; back.onerror = swap; setTimeout(swap, 1500); }
  };
  const paintText = it => {
    bb.querySelector(".billb__title").textContent = isShow ? (it.name || "") : (it.title || "");
    // Logo officiel du titre (fiche, mise en cache) à la place du texte quand il existe
    const logo = bb.querySelector(".billb__logo");
    logo.hidden = true; logo.removeAttribute("src"); bb.classList.remove("has-logo");
    const myIdx = idx;
    _bbExtra(it, isShow).then(x => {
      if (myIdx !== idx || !x) return;
      if (x.logo) {
        logo.onload = () => { if (myIdx !== idx) return; logo.hidden = false; bb.classList.add("has-logo"); };
        logo.src = API.imageUrl(x.logo, "w500");
      }
      if (x.cert && !bb.querySelector(".billb__cert")) {
        bb.querySelector(".billb__meta").insertAdjacentHTML("beforeend", ` <span class="billb__cert">${esc(/^\d+$/.test(x.cert) ? x.cert + "+" : x.cert)}</span>`);
      }
    });
    const meta = [];
    const y = _catYear(it);
    if (y) meta.push(String(y));
    if (it.vote_average > 0) meta.push(`<span class="billb__star" aria-hidden="true">★</span> ${cvI18n.isEn ? (+it.vote_average).toFixed(1) : (+it.vote_average).toFixed(1).replace(".", ",")}`);
    if (!isShow && it.runtime) meta.push(esc(fmtRuntime(it.runtime)));
    if (isShow && it.number_of_seasons) meta.push(trn(it.number_of_seasons, "{n} saison", "{n} saisons"));
    const g = (it.genres || []).slice(0, 2).map(x => esc(_catTx(x.name || x))).join(", ");
    if (g) meta.push(g);
    bb.querySelector(".billb__meta").innerHTML = meta.join(`<span class="billb__dotsep" aria-hidden="true"> · </span>`) +
      (!isShow && it.quality === "4K" ? ` <span class="cv-badge cv-badge--tech billb__tech">4K</span>` : "");
    bb.querySelector(".billb__synopsis").textContent = it.overview || "";
    // Lecture / Reprendre · reste X (films : progression du compte, C4)
    const lab = bb.querySelector(".billb__play-label");
    const pb = bb.querySelector(".billb__btn--play");
    const pct = !isShow ? _progressPctFor(it.file_path) : 0;
    const p = pct ? _getProgress(it.file_path) : null;
    const playTxt = (p && p.duration > 0) ? tr("Reprendre · reste {t}", {t: _catRemain(p.duration - p.position)}) : tr("Lecture");
    lab.textContent = playTxt;
    pb.setAttribute("aria-label", tr("{action} : {title}", {action: playTxt, title: isShow ? it.name : it.title}));
    paintFav(it);
    pager.querySelectorAll(".billb__dot").forEach((d, k) => {
      d.classList.toggle("is-active", k === idx);
      if (k === idx) d.setAttribute("aria-current", "true"); else d.removeAttribute("aria-current");
    });
    bb.classList.remove("is-switching");
    // Diapo suivante préchargée (comme le billboard d'accueil) : bascule sans attente
    const nx = items.length > 1 ? items[(idx + 1) % items.length] : null;
    if (nx) { const pi = new Image(); pi.decoding = "async"; pi.src = imgUrl(nx); }
  };
  function show(i, first) {
    idx = (i + items.length) % items.length;
    elapsed = 0;
    const it = cur();
    if (first) { paint(it, true); return; }
    bb.classList.add("is-switching");
    setTimeout(() => paint(it, false), 180);
  }
  const openIt = () => { const it = cur(); if (!it) return; isShow ? openSeriesDetail(it.show_key) : openMovieDetail(it.file_path); };
  bb.querySelector(".billb__btn--play").addEventListener("click", e => {
    e.stopPropagation(); const it = cur(); if (!it) return;
    if (isShow) _catPlaySeries(it.show_key); else playMovie(it);
  });
  bb.querySelector(".billb__info").addEventListener("click", e => { e.stopPropagation(); openIt(); });
  bb.querySelector(".billb__fav").addEventListener("click", async e => {
    e.stopPropagation();
    const it = cur(); if (!it) return;
    const nv = !it.favorite;
    if (isShow) { const ok = await _toggleSeriesFavorite(it.show_key, nv, null); if (ok) it.favorite = nv; paintFav(it); return; }
    it.favorite = nv; paintFav(it);
    try { await API.toggleFavorite(it.file_path, nv); _catToast(nv ? "Ajouté à Ma liste" : "Retiré de Ma liste"); }
    catch (_) { it.favorite = !nv; paintFav(it); _catToast("Impossible de modifier Ma liste", "error"); }
  });
  bb.querySelector(".billb__media").addEventListener("click", openIt);
  bb.addEventListener("pointerenter", () => { hovering = true; });
  bb.addEventListener("pointerleave", () => { hovering = false; });
  // ←/→ sur les boutons ne changent JAMAIS de diapo (§7.4) : rien à intercepter.
  if ("IntersectionObserver" in window) {
    const io = new IntersectionObserver(es => { es.forEach(x => { inView = x.intersectionRatio >= 0.5; }); }, { threshold: [0, 0.5, 1] });
    io.observe(bb);
    bb._io = io;
  }
  const paused = () => {
    if (hovering || bb.matches(":focus-within") || document.hidden || !inView || _catReduced()) return true;
    const ov = id => { const o = $(id); return o && !o.classList.contains("hidden"); };
    if (ov("detail-overlay") || ov("series-overlay") || ov("player-overlay") || document.body.classList.contains("cv-modal-open")) return true;
    return !bb.offsetParent;
  };
  if (items.length > 1) {
    lastTick = Date.now();
    const timer = setInterval(() => {
      if (!bb.isConnected) { clearInterval(timer); if (bb._io) bb._io.disconnect(); return; }
      const now = Date.now(), dt = now - lastTick; lastTick = now;
      const stop = paused();
      bb.classList.toggle("is-paused", stop);
      if (stop) return;
      elapsed += dt;
      const a = pager.querySelector(".billb__dot.is-active .billb__dot-fill");
      if (a) a.style.transform = `scaleX(${Math.min(1, elapsed / DUR).toFixed(3)})`;
      if (elapsed >= DUR) show(idx + 1);
    }, 100);
  }
  show(0, true);
  return bb;
}
// Insère / masque le billboard AU-DESSUS de « Reprendre la lecture ».
function _placeBillboard(viewId, pool, type, visible) {
  const bid = viewId + "-billboard";
  const old = document.getElementById(bid);
  const view = $("view-" + viewId);
  if (!visible) {
    if (old) old.style.display = "none";
    if (view) view.classList.remove("cat-has-billboard");
    return;
  }
  if(old&&window.CvLiveDom?.active){old.style.display="";view?.classList.add("cat-has-billboard");return;}
  if (old) old.remove();
  const bb = buildBillboard(pool, type);
  if (view) view.classList.toggle("cat-has-billboard", !!bb);
  if (!bb) return;
  bb.id = bid;
  if (view) view.insertBefore(bb, view.firstChild);
}

/* ═══════════════════════════════════════════════════════════════════════════
   SAGAS & UNIVERS (contrat C7) — « les sagas genre les Marvel, dans l'ordre,
   complète pour tous, films et séries reliés ».
   #/sagas : liste des univers en grandes cartes backdrop avec compteurs ;
   #/saga/:id : univers dans l'ordre de sortie OU chronologique, films ET
   séries, position, état (Vu, En cours, À demander, Demandé, À venir),
   clic → fiche locale ou fiche TMDB (demande).
   API : API.universes(), API.universe(id, order), API.universesFor(tmdb, type).
   ═══════════════════════════════════════════════════════════════════════════ */
let _uvFrom = null, _uvPendingFrom = null, _uvBarHome = null;   // sagas ouvertes depuis Films / Séries
let _uvList = null, _uvListTs = 0, _uvSeq = 0, _uvCur = null, _uvKind = "all", _uvFilter = "all", _uvQuery = "";
const _uvCache = new Map();   // "id|order" → {ts, data}

function _uvRoot() { return $("sagas-root"); }
function _uvHash(h) {
  if (!h || location.hash === h) return;
  if (typeof _cvReplaceHash === "function") { _cvReplaceHash(h); return; }
  try { history.replaceState(history.state, "", h); } catch (_) {}
}
function _uvErrorHtml(e, retry) {
  const missing = typeof _isMissingRoute === "function" && _isMissingRoute(e);
  return `<div class="cat-empty uv-error">
    <div class="cat-empty__icon">${_CAT_IC.cloudoff}</div>
    <h3 class="cat-empty__title">${missing ? "Les sagas arrivent avec la mise à jour du serveur" : "Impossible de charger les sagas"}</h3>
    <p class="cat-empty__text">${missing ? "Le serveur doit être relancé pour activer les univers (films et séries reliés)." : "Vérifie la connexion au serveur, puis réessaie."}</p>
    ${missing ? "" : `<button type="button" class="cat-btn cat-btn--secondary" data-retry="${retry}">Réessayer</button>`}
  </div>`;
}

function initSagasPage() {
  const root = _uvRoot();
  if (!root) return;
  if (_uvCur && root.dataset.mode === "universe") { _uvHash("#/saga/" + encodeURIComponent(_uvCur.id)); return; }
  _uvShowList();
}
window.initSagasPage = initSagasPage;

async function _uvShowList() {
  const root = _uvRoot();
  if (!root) return;
  _uvCur = null;
  window.CvSagaSoundtracks?.leave();
  root.dataset.mode = "list";
  _uvHash("#/sagas");
  const seq = ++_uvSeq;
  if (!_uvList) {
    root.innerHTML = `<div class="uv-page">${_uvListHead(null)}<div class="uv-grid" aria-busy="true">${Array.from({ length: 8 }, () => `<div class="uv-card uv-card--skel cv-skel"></div>`).join("")}</div></div>`;
  }
  if (!_uvList || Date.now() - _uvListTs > 60000) {
    try {
      const d = await API.universes();
      if (seq !== _uvSeq) return;
      const fresh=Array.isArray(d) ? d : (d && d.universes) || [];
      if(root.querySelector('.uv-grid')&&!root.querySelector('.uv-universe')&&JSON.stringify(_uvList)===JSON.stringify(fresh)){_uvListTs=Date.now();return;}
      _uvList = fresh;
      _uvListTs = Date.now();
    } catch (e) {
      if (seq !== _uvSeq) return;
      if (!_uvList) {
        root.innerHTML = `<div class="uv-page">${_uvListHead(null)}${_uvErrorHtml(e, "list")}</div>`;
        const r = root.querySelector("[data-retry]"); if (r) r.addEventListener("click", _uvShowList);
        return;
      }
    }
  }
  _uvRenderList();
}
function _uvListHead(list) {
  return `<header class="cv-page-head uv-head">
    <div class="cv-page-head__text">
      <h1 class="cv-page-head__title">Sagas et univers</h1>
      <p class="cv-page-head__sub">Les grandes histoires, dans le bon ordre.</p>
    </div>
  </header>`;
}
function _uvCardHtml(u, i) {
  const c = u.counts || {};
  const total = c.total || 0, lib = c.in_library || 0, seen = c.watched || 0, up = c.upcoming || 0;
  const pctW = total ? Math.min(1, seen / total) : 0;
  const pctL = total ? Math.min(1, lib / total) : 0;
  const img = u.backdrop_path ? API.imageUrl(u.backdrop_path, "w780") : (u.poster_path ? API.imageUrl(u.poster_path, "w780") : "");
  const done = total > 0 && seen >= total;
  return `<a class="uv-card" role="listitem" href="#/saga/${encodeURIComponent(u.id)}" data-uv="${esc(u.id)}" tabindex="${i === 0 ? 0 : -1}" style="${_catFallbackVars(u.name)}"
      aria-label="${esc(tr("{name}, {lib} sur {total} dans ta bibliothèque, {seen} vus", {name: u.name, lib, total, seen}) + (up ? tr(", {n} à venir", {n: up}) : ""))}">
    ${img ? `<img class="uv-card__img" src="${img}" alt="" loading="lazy" decoding="async">` : ""}
    <span class="uv-card__scrim" aria-hidden="true"></span>
    ${up ? `<span class="cv-badge cv-badge--tech uv-card__badge">${tr("{n} à venir", {n: up})}</span>` : ""}
    ${done ? `<span class="cv-badge cv-badge--watched-text uv-card__badge uv-card__badge--done">Tout vu</span>` : ""}
    <span class="uv-card__body">
      <span class="uv-card__kicker">${u.kind === "curated" ? "Univers" : "Saga"}</span>
      <span class="uv-card__name" data-no-tr>${esc(u.name)}</span>
      <span class="uv-card__meta cv-tnum"><b>${lib}</b>${trn(seen, " / {total} dans ta biblio · {n} vu", " / {total} dans ta biblio · {n} vus", {total})}</span>
      <span class="uv-card__bar" aria-hidden="true"><span class="uv-card__bar-lib" style="--p:${pctL.toFixed(3)}"></span><span class="uv-card__bar-seen" style="--p:${pctW.toFixed(3)}"></span></span>
    </span>
  </a>`;
}
function _uvRenderList() {
  const root = _uvRoot();
  if (!root || !_uvList) return;
  if (window.CvSagaCollection && !document.documentElement.classList.contains("tv")) { window.CvSagaCollection.render(root, _uvList); return; }
  const q = _norm(_uvQuery.trim());
  const pass = u => (!q || _norm(u.name).includes(q));
  const kindOk = u => _uvKind === "all" || (_uvKind === "curated") === (u.kind === "curated");
  const list = _uvList.filter(u => kindOk(u) && pass(u));
  const owned = u => ((u.counts && u.counts.in_library) || 0) > 0;
  const section = (id, title, items) => items.length ? `<section class="uv-section uv-section--${id}" aria-labelledby="uv-s-${id}">
      <div class="uv-section__head"><h2 class="uv-section__title" id="uv-s-${id}">${title}</h2><span class="uv-section__count cv-tnum">${_catNum(items.length)}</span></div>
      <div class="uv-grid" role="list">${items.map(_uvCardHtml).join("")}</div>
    </section>` : "";
  const body = section("mine", "Tes sagas", list.filter(owned)) + section("discover", "À découvrir", list.filter(u => !owned(u)));
  root.innerHTML = `<div class="uv-page">
    ${_uvListHead(_uvList)}
    <div class="uv-toolbar">
      <div class="cv-seg uv-kinds" role="tablist" aria-label="Type de saga">
        ${[["all", "Tout"], ["curated", "Grands univers"], ["collection", "Sagas"]].map(([k, l]) => `<button type="button" class="cv-seg__item" role="tab" data-kind="${k}" aria-selected="${_uvKind === k}" tabindex="${_uvKind === k ? 0 : -1}">${l}</button>`).join("")}
      </div>
      <label class="uv-search cv-focus-field">
        <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3"/></svg>
        <input type="search" class="uv-search__input" placeholder="Chercher une saga…" value="${esc(_uvQuery)}" aria-label="Chercher une saga" autocomplete="off">
      </label>
    </div>
    ${body || `<div class="cat-empty"><div class="cat-empty__icon">${_CAT_IC.layers}</div><h3 class="cat-empty__title">${q ? tr("Aucune saga pour « {q} »", {q: esc(_uvQuery)}) : tr("Aucune saga pour l'instant")}</h3><p class="cat-empty__text">${q ? "Essaie un autre nom (Marvel, Star Wars, Harry Potter…)." : "Les sagas apparaissent dès que des films d'une même collection sont dans la bibliothèque."}</p></div>`}
  </div>`;
  root.querySelectorAll("[data-kind]").forEach(b => b.addEventListener("click", () => { _uvKind = b.dataset.kind; _uvRenderList(); const nb = _uvRoot().querySelector(`[data-kind="${_uvKind}"]`); if (nb) nb.focus(); }));
  const inp = root.querySelector(".uv-search__input");
  if (inp) {
    let t = null;
    inp.addEventListener("input", () => {
      clearTimeout(t);
      t = setTimeout(() => {
        _uvQuery = inp.value;
        const pos = inp.selectionStart;
        _uvRenderList();
        const ni = _uvRoot().querySelector(".uv-search__input");
        if (ni) { ni.focus(); try { ni.setSelectionRange(pos, pos); } catch (_) {} }
      }, 160);
    });
  }
  root.querySelectorAll(".uv-grid").forEach(g => _uvBindCardGrid(g));
}
function _uvBindCardGrid(g) {
  g.addEventListener("click", e => {
    if (e.target.closest("[data-uv-music]")) return;
    const a = e.target.closest(".uv-card[data-uv]"); if (!a) return;
    e.preventDefault();
    openUniverse(a.dataset.uv);
  });
  g.addEventListener("keydown", e => {
    if (e.defaultPrevented) return;
    if (e.target.closest("[data-uv-music]")) return;
    const a = e.target.closest(".uv-card"); if (!a) return;
    const keys = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: "up", ArrowDown: "down" };
    if (!(e.key in keys)) return;
    const cards = [...g.querySelectorAll(".uv-card")];
    const i = cards.indexOf(a);
    const cols = Math.max(1, getComputedStyle(g).gridTemplateColumns.split(" ").filter(Boolean).length);
    const k = keys[e.key];
    const j = k === "up" ? i - cols : k === "down" ? i + cols : i + k;
    if (j < 0 || j >= cards.length) return;
    const from = a.querySelector(".uv-tile__link") || a, to = cards[j].querySelector(".uv-tile__link") || cards[j];
    e.preventDefault(); from.tabIndex = -1; to.tabIndex = 0; to.focus(); cards[j].scrollIntoView({ block: "nearest" });
  });
  g.addEventListener("error", e => { if (e.target.classList && e.target.classList.contains("uv-card__img")) e.target.remove(); }, true);
}

/* Ouvre un univers : window.openUniverse(id, order = "release") — appelable par
   les autres lots (fiche « Fait partie de … », chaînes saga…). */
async function openUniverse(id, order = "release", _afterClose = false) {
  if (!id) return;
  // Une fiche ouverte par-dessus (bouton « Fait partie de ») : on la ferme d'abord,
  // puis on ATTEND que le navigateur ait vraiment reculé. La fiche est adossée à une
  // entrée d'historique (#/film/…) et sa fermeture fait un history.back() ASYNCHRONE :
  // pousser #/saga/… tout de suite était défait par ce recul, et l'on retombait sur la
  // LISTE des sagas au lieu de l'univers demandé (bug vécu le 27/09).
  if (!_afterClose) {
    const ov = [$("detail-overlay"), $("series-overlay")].find(o => o && !o.classList.contains("hidden"));
    if (ov) {
      const isMovie = ov.id === "detail-overlay";
      let willPop = false;
      try { willPop = !window._navApplying && (isMovie ? (typeof _movieDetailNav !== "undefined" && _movieDetailNav)
                                                       : (typeof _seriesDetailNav !== "undefined" && _seriesDetailNav)); } catch (_) {}
      let fired = false, timer = 0;
      const go = () => {
        if (fired) return;
        fired = true; clearTimeout(timer); window.removeEventListener("popstate", onPop);
        openUniverse(id, order, true);
      };
      // après le routeur (qui applique la fermeture sur ce même popstate)
      const onPop = () => setTimeout(go, 0);
      if (willPop) {
        window.addEventListener("popstate", onPop);
        timer = setTimeout(go, 600);        // filet : popstate jamais reçu
      }
      try { (isMovie ? closeMovieDetail : closeSeriesDetail)(); } catch (_) {}
      if (!willPop) go();                   // fiche sans entrée d'historique : fermeture immédiate
      return;
    }
  }
  // Panneau de recherche ouvert (lot W1) : il masquerait l'univers → on le referme.
  try { if (document.querySelector(".cv-search-panel.so-visible") && typeof _closeSearch === "function") _closeSearch(); } catch (_) {}
  if (App.view !== "sagas") setView("sagas");
  const root = _uvRoot();
  if (!root) return;
  const prevMode = root.dataset.mode, prevCur = _uvCur;
  // Historique : Retour ramène à la liste des sagas (ou à l'univers précédent).
  const hash = "#/saga/" + encodeURIComponent(id);
  if (window.navPush && !window._navApplying && (prevMode === "list" || (prevCur && prevCur.id !== id))) {
    const back = prevCur && prevCur.id !== id ? () => openUniverse(prevCur.id, prevCur.order) : () => _uvShowList();
    window.navPush(back, { hash, kind: "saga" });
  } else _uvHash(hash);
  root.dataset.mode = "universe";
  const seq = ++_uvSeq;
  const known = (_uvList || []).find(u => u.id === id);
  window.CvSagaSoundtracks?.prepare(id);
  if (!prevCur || prevCur.id !== id) {
    _uvFilter = "all";
    root.innerHTML = `<div class="uv-universe">${_uvHeroHtml(known ? Object.assign({ order }, known) : { id, name: "", counts: {} }, true)}
      <div class="uv-body"><div class="cv-grid uv-entries" aria-busy="true">${Array.from({ length: 12 }, () => `<div class="uv-entry-skel"><span class="cv-skel uv-entry-skel__art"></span><span class="cv-skel uv-entry-skel__l1"></span><span class="cv-skel uv-entry-skel__l2"></span></div>`).join("")}</div></div></div>`;
    const v = $("view-sagas"); if (v) v.scrollTop = 0;
  } else {
    const ents = root.querySelector(".uv-entries"); if (ents) ents.setAttribute("aria-busy", "true");
  }
  const ck = id + "|" + order;
  let data = null;
  const hit = _uvCache.get(ck);
  if (hit && Date.now() - hit.ts < 60000) data = hit.data;
  else {
    try { data = await API.universe(id, order); _uvCache.set(ck, { ts: Date.now(), data }); }
    catch (e) {
      if (seq !== _uvSeq) return;
      // Lien retour DANS la barre d'outils (gouttière), pas collé au rail
      root.innerHTML = `<div class="uv-page"><div class="uv-toolbar">${_uvBackHtml()}</div>${_uvErrorHtml(e, "universe")}</div>`;
      const r = root.querySelector("[data-retry]"); if (r) r.addEventListener("click", () => openUniverse(id, order));
      _uvBindBack(root);
      return;
    }
  }
  if (seq !== _uvSeq || !data) return;
  if(_uvCur && JSON.stringify(_uvCur)===JSON.stringify(data)){
    root.querySelectorAll('[aria-busy="true"]').forEach(n=>n.removeAttribute('aria-busy'));
    return;
  }
  _uvCur = data;
  _uvRenderUniverse();
}
window.openUniverse = openUniverse;

function _uvBackHtml() {
  return `<button type="button" class="cat-link uv-back" data-uv-back>${_CAT_IC.back}<span>Toutes les sagas</span></button>`;
}
function _uvBindBack(root) {
  const b = root.querySelector("[data-uv-back]");
  if (b) b.addEventListener("click", () => {
    // Destination explicite : une ancienne fiche artiste dans la pile globale
    // ne doit jamais être restaurée par « Toutes les sagas ». Seules les entrées
    // de saga sont dépilées, en attendant chaque vrai recul du navigateur.
    b.disabled = true;
    const show = () => {
      if (App.view !== "sagas") return;
      const stack = window._navStack;
      if (!window._navApplying && stack?.at(-1)?._cvKind === "saga" && typeof _cvUnwind === "function") {
        stack.pop(); if (typeof _renderHeaderBack === "function") _renderHeaderBack();
        _cvUnwind(show); return;
      }
      _uvShowList().then(() => {
        if (App.view !== "sagas" || root.dataset.mode !== "list") return;
        const view = $("view-sagas"); if (view) view.scrollTop = 0;
        root.querySelector(".uv-tile__link,.uv-search__input")?.focus({ preventScroll: true });
      });
    };
    show();
  });
}
function _uvNext(d) {
  if (!d || !d.entries) return null;
  const n = d.next_position ? d.entries.find(e => e.position === d.next_position) : null;
  return n || null;
}
function _uvHeroHtml(d, loading) {
  const c = d.counts || {};
  const total = c.total || 0, lib = c.in_library || 0, seen = c.watched || 0, up = c.upcoming || 0;
  const img = d.backdrop_path ? API.imageUrl(d.backdrop_path, "w1280") : "";
  const nx = loading ? null : _uvNext(d);
  const orders = d.orders || ["release"];
  const kicker = d.kind === "curated" ? "Univers de cinéma" : "Saga";
  let cta = "";
  if (nx) {
    const started = seen > 0 || (nx.progress > 0.02 && !nx.finished);
    cta = `<button type="button" class="billb__btn billb__btn--play uv-continue" data-uv-play>${_CAT_IC.play}<span>${tr(started ? "Continuer · N° {pos} {title}" : "Commencer · N° {pos} {title}", {pos: nx.position, title: esc(nx.title)})}</span></button>`;
  }
  return `<section class="uv-hero" style="${_catFallbackVars(d.name || "", 22)}">
    ${img ? `<img class="uv-hero__img" src="${img}" alt="" decoding="async">` : ""}
    <div class="uv-hero__scrim" aria-hidden="true"></div>
    <div class="uv-hero__content">
      ${_uvBackHtml()}
      <p class="uv-hero__kicker">${total + up ? trn(total + up, "{k} · {n} titre", "{k} · {n} titres", {k: tr(kicker), n: _catNum(total + up)}) : kicker}</p>
      <h1 class="uv-hero__title" data-no-tr>${esc(d.name || "") || "&nbsp;"}</h1>
      ${loading && !total ? `<p class="uv-hero__meta"><span class="cv-skel uv-skel-line"></span></p>` : `
      <p class="uv-hero__meta cv-tnum"><b>${lib} / ${total}</b> ${trn(lib, "possédé", "possédés")} · ${trn(seen, "{n} vu", "{n} vus")}${up ? ` · ${tr("{n} à venir", {n: up})}` : ""}</p>
      <div class="uv-hero__bar" role="img" aria-label="${esc(tr("{lib} sur {total} dans ta bibliothèque, {seen} vus", {lib, total, seen}))}"><span class="uv-hero__bar-lib" style="--p:${(total ? lib / total : 0).toFixed(3)}"></span><span class="uv-hero__bar-seen" style="--p:${(total ? seen / total : 0).toFixed(3)}"></span></div>`}
      ${cta ? `<div class="uv-hero__actions">${cta}</div>` : ""}
    </div>
  </section>
  ${loading ? "" : `<div class="uv-controls">
    ${orders.length > 1 ? `<div class="cv-seg uv-orders" role="tablist" aria-label="Ordre">
      ${orders.map(o => `<button type="button" class="cv-seg__item" role="tab" data-order="${o}" aria-selected="${(d.order || "release") === o}" tabindex="${(d.order || "release") === o ? 0 : -1}">${o === "chronological" ? "Chronologie" : "Ordre de sortie"}</button>`).join("")}
    </div>` : `<p class="uv-order-note">Ordre de sortie</p>`}
    <div class="uv-filters" role="radiogroup" aria-label="Afficher">
      ${[["all", "Tout"], ["lib", "Dans ma biblio"], ["missing", "Manquants"], ["unseen", "Pas encore vus"]].map(([k, l]) => `<button type="button" class="cv-chip" role="radio" data-uvf="${k}" aria-checked="${_uvFilter === k}">${_CAT_IC.check}<span>${l}</span></button>`).join("")}
    </div>
  </div>`}`;
}
function _uvEntryState(e) {
  if (e.upcoming) return `<span class="uv-state uv-state--soon">${e.date ? tr("À venir · {date}", {date: esc(_uvDate(e.date))}) : "À venir"}</span>`;
  if (e.in_library) {
    if (e.watched) return `<span class="uv-state uv-state--seen">${_CAT_IC.tick}Vu</span>`;
    if (e.progress > 0.02 && !e.finished) return `<span class="uv-state uv-state--progress">${tr("En cours · {p} %", {p: Math.round(e.progress * 100)})}</span>`;
    return `<span class="uv-state uv-state--lib">Dans ta biblio</span>`;
  }
  const blocked = CvHouseholdRequests.status(e.tmdb_id, e.media_type, e.season);
  return `<button type="button" class="uv-ask" data-uv-ask ${blocked ? "disabled" : ""}>${_CAT_IC.request}${CvHouseholdRequests.label(e.tmdb_id, e.media_type, e.requested === "refused" ? "Redemander" : "Demander", e.season, 0, true)}</button>`;
}
function _uvDate(iso) {
  if (typeof _fmtDate === "function") { const s = _fmtDate(String(iso).slice(0, 10)); if (s) return s; }
  return String(iso).slice(0, 10);
}
function _uvEntryHtml(e, i) {
  const title = e.title || "";
  const img = e.poster_path ? API.imageUrl(e.poster_path, "w342") : "";
  const pct = e.in_library && !e.watched && e.progress > 0.02 && !e.finished ? Math.min(0.92, e.progress) : 0;
  const kindFr = e.media_type === "tv" ? "Série" : "Film";
  const kind = tr(kindFr);
  const meta = [e.year || "", kind].filter(Boolean).join(" · ");
  const label = e.label ? String(e.label) : "";
  const st = tr(e.upcoming ? "à venir" : e.in_library ? (e.watched ? "vu" : pct ? "en cours" : "dans ta bibliothèque") : (e.requested === "pending" || e.requested === "accepted" ? "demandé" : "absent de la bibliothèque"));
  const rich = !document.documentElement.classList.contains("tv");
  const next = rich && _uvCur && _uvCur.next_position === e.position;
  const play = rich && e.in_library && !e.upcoming ? `<button type="button" class="uv-play" data-uv-entry-play aria-label="${esc(tr("Lecture : {title}", {title}))}">${_CAT_IC.play}</button>` : "";
  return `<div class="cv-card cv-card--grid uv-entry${e.in_library ? " is-owned" : " is-missing"}${e.upcoming ? " is-upcoming" : ""}${e.watched ? " is-watched" : ""}${next ? " is-next" : ""}" role="listitem" data-pos="${e.position}" style="--i:${Math.min(i, 12)}">
  <a class="cv-card__link" href="#" aria-label="${esc(tr("N° {pos}, {title}, {meta}{label}, {st}", {pos: e.position, title, meta, label: label ? ", " + label : "", st}))}" tabindex="${i === 0 ? 0 : -1}" draggable="false">
    <span class="cv-card__art" style="${_catFallbackVars(title)}">
      <span class="cv-card__fallback${img ? "" : " is-on"}" aria-hidden="true"><span class="cv-card__fallback-t" data-no-tr>${esc(title)}</span><span class="cv-card__fallback-c">C</span></span>
      ${img ? `<img class="cv-card__img" src="${img}" alt="" loading="lazy" decoding="async" draggable="false">` : ""}
      <span class="uv-entry__pos cv-tnum" aria-hidden="true">${e.position}</span>
      ${e.upcoming ? `<span class="cv-badge cv-badge--tech cv-card__badge-b uv-entry__soon">À venir</span>` : ""}
      <span class="cv-card__watched${e.watched ? " is-on" : ""}" aria-hidden="true">${_CAT_IC.tick}</span>
      <span class="cv-card__progress${pct ? " is-on" : ""}" style="--p:${pct.toFixed(3)}" aria-hidden="true"></span>
    </span>
    <span class="cv-card__title" data-no-tr>${esc(title)}</span>
    <span class="cv-card__meta">${next ? `<b class="uv-entry__next">À suivre</b> · ` : ""}${esc(meta)}${label && label!==kindFr ? `<span class="uv-entry__label"> · ${esc(label)}</span>` : ""}</span>
    ${rich && e.overview ? `<span class="uv-entry__overview" data-no-tr>${esc(e.overview)}</span>` : ""}
  </a>
  <div class="uv-entry__state">${_uvEntryState(e)}${play}</div>
</div>`;
}
function _uvGroupOf(e) { return e.label ? String(e.label).split(" · ")[0].trim() : ""; }
function _uvRenderUniverse() {
  const root = _uvRoot();
  const d = _uvCur;
  if (!root || !d) return;
  const pass = e => _uvFilter === "all" ? true
    : _uvFilter === "lib" ? e.in_library
    : _uvFilter === "missing" ? (!e.in_library && !e.upcoming)
    : (!e.watched && !e.upcoming);
  const entries = (d.entries || []).filter(pass);
  // Regroupement par étiquette en ordre de SORTIE seulement (« Phase 1 », « Phase 2 »…).
  // Une étiquette ne crée un intertitre que si elle forme un bloc : les « Phase N »
  // quand il y en a (les séries « Marvel Television » restent dans leur phase), sinon
  // les étiquettes d'un seul tenant d'au moins 2 titres. Chronologique = une seule grille.
  const keys = (d.entries || []).map(_uvGroupOf);
  const phaseMode = keys.some(k => /^phase\s*\d/i.test(k));
  const runs = {};
  keys.forEach((k, i) => { if (k && k !== keys[i - 1]) runs[k] = (runs[k] || 0) + 1; });
  const count = {};
  keys.forEach(k => { if (k) count[k] = (count[k] || 0) + 1; });
  const isHead = k => !!k && (phaseMode ? /^phase\s*\d/i.test(k) : (runs[k] === 1 && count[k] >= 2));
  const groups = [];
  entries.forEach(e => {
    const g = _uvGroupOf(e);
    if (!groups.length || (isHead(g) && groups[groups.length - 1].name !== g)) groups.push({ name: isHead(g) ? g : "", items: [] });
    groups[groups.length - 1].items.push(e);
  });
  const useGroups = (d.order || "release") === "release" && groups.filter(g => g.name).length >= 2;
  let n = 0;
  const gridOf = items => `<div class="cv-grid uv-entries" role="list">${items.map(e => _uvEntryHtml(e, n++)).join("")}</div>`;
  const body = !entries.length
    ? `<div class="cat-empty"><div class="cat-empty__icon">${_CAT_IC.layers}</div><h3 class="cat-empty__title">Rien à afficher</h3><p class="cat-empty__text">${_uvFilter === "missing" ? "Tu possèdes déjà tous les titres sortis de cette saga." : _uvFilter === "unseen" ? "Tu as tout vu. Chapeau !" : "Aucun titre pour ce filtre."}</p></div>`
    : useGroups
      ? groups.map(g => `<section class="uv-group">${g.name ? `<h2 class="uv-group__title">${esc(g.name)}<span class="uv-group__count cv-tnum">${g.items.length}</span></h2>` : ""}${gridOf(g.items)}</section>`).join("")
      : gridOf(entries);
  root.innerHTML = `<div class="uv-universe">${_uvHeroHtml(d, false)}<div class="uv-body">${body}</div></div>`;
  _uvBindBack(root);
  const play = root.querySelector("[data-uv-play]");
  if (play) play.addEventListener("click", () => _uvPlay(_uvNext(d)));
  root.querySelectorAll("[data-order]").forEach(b => b.addEventListener("click", () => {
    if ((d.order || "release") === b.dataset.order) return;
    openUniverse(d.id, b.dataset.order).then(() => { const nb = _uvRoot().querySelector(`[data-order="${b.dataset.order}"]`); if (nb) nb.focus(); });
  }));
  const ord = root.querySelector(".uv-orders");
  if (ord) ord.addEventListener("keydown", e => {
    if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return;
    const o = ord.querySelector('[aria-selected="false"]'); if (o) { e.preventDefault(); o.click(); }
  });
  root.querySelectorAll("[data-uvf]").forEach(b => b.addEventListener("click", () => {
    _uvFilter = b.dataset.uvf; _uvRenderUniverse();
    const nb = _uvRoot().querySelector(`[data-uvf="${_uvFilter}"]`); if (nb) nb.focus();
  }));
  root.querySelectorAll(".uv-entries").forEach(g => {
    g.addEventListener("click", e => {
      const card = e.target.closest(".uv-entry"); if (!card) return;
      const ent = (d.entries || []).find(x => String(x.position) === card.dataset.pos);
      if (!ent) return;
      if (e.target.closest("[data-uv-entry-play]")) { e.preventDefault(); _uvPlay(ent); return; }
      if (e.target.closest("[data-uv-ask]")) { e.preventDefault(); _uvAsk(ent, e.target.closest("[data-uv-ask]"), card); return; }
      if (e.target.closest(".uv-entry__state")) return;
      e.preventDefault();
      _uvOpenEntry(ent);
    });
    g.addEventListener("keydown", e => _catGridKeys(e, g));
    g.addEventListener("focusin", e => {
      const link = e.target.closest(".cv-card__link"); if (!link) return;
      root.querySelectorAll('.uv-entries .cv-card__link[tabindex="0"]').forEach(l => { if (l !== link) l.tabIndex = -1; });
      link.tabIndex = 0;
    });
    g.addEventListener("load", e => { if (e.target.classList && e.target.classList.contains("cv-card__img")) e.target.classList.add("is-loaded"); }, true);
    g.addEventListener("error", e => _catImgError(e.target), true);
  });
  window.CvSagaCollection?.mountUniverse(root, d);
}
function _uvOpenEntry(e) {
  if (e.in_library && e.media_type === "movie" && e.file_path) { openMovieDetail(e.file_path); return; }
  if (e.in_library && e.media_type === "tv" && e.show_key) { openSeriesDetail(e.show_key); return; }
  if (typeof openRqDetail === "function") openRqDetail(e.tmdb_id, e.media_type === "tv" ? "tv" : "movie");
}
function _uvPlay(e) {
  if (!e) return;
  if (e.media_type === "movie" && e.file_path) {
    const m = _movieByFp(e.file_path) || { file_path: e.file_path, title: e.title };
    playMovie(m);
  } else if (e.show_key) _catPlaySeries(e.show_key);
  else _uvOpenEntry(e);
}
async function _uvAsk(e, btn, card) {
  if (!btn || btn.disabled) return;
  btn.disabled = true;
  btn.setAttribute("aria-busy", "true");
  try {
    await API.requestCreate({
      tmdb_id: e.tmdb_id, media_type: e.media_type === "tv" ? "tv" : "movie", title: e.title,
      year: e.year || 0, poster_path: e.poster_path || "", overview: e.overview || "",
      season: e.season || 0, episode: 0,
    });
    e.requested = "pending";
    _uvCache.clear();
    _catToast("Demande envoyée — tu seras prévenu dès qu'il arrive");

  } catch (err) {
    if (/^409\b/.test(String(err && err.message))) { e.requested = "pending"; _catToast("Déjà demandé ou déjà dans la bibliothèque"); }
    else { btn.disabled = false; btn.removeAttribute("aria-busy"); _catToast("Impossible d'envoyer la demande", "error"); return; }
  }
  const slot = card && card.querySelector(".uv-entry__state");
  if (slot) slot.innerHTML = _uvEntryState(e);
}

/* ── Routes #/sagas et #/saga/:id, branchées sur le routeur de la coque (lot W1) :
      lien partageable, F5, Retour du navigateur. ─────────────────────────── */
/* Recherche : les sagas apparaissent avec les autres résultats. */
(window.CV_SEARCH = window.CV_SEARCH || {}).sagas = {
  label: "Sagas",
  placeholder: "Rechercher une saga, un univers…",
  async find(q, n) {
    if (!_uvList || Date.now() - _uvListTs > 60000) {
      const d = await API.universes();
      _uvList = Array.isArray(d) ? d : (d && d.universes) || [];
      _uvListTs = Date.now();
    }
    const norm = s => String(s || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
    const words = norm(q).split(/\s+/).filter(Boolean);
    return _uvList.filter(u => u && u.id && words.every(w => norm(u.name).includes(w)))
      .slice(0, n || 12).map(u => {
        const c = u.counts || {}, total = c.total || 0, img = u.backdrop_path || u.poster_path;
        return { id: u.id, title: u.name, shape: "square", img: img ? API.imageUrl(img, "w780") : "",
          sub: tr("{lib} sur {total} dans ta bibliothèque", { lib: c.in_library || 0, total }) };
      });
  },
  open(id) { openUniverse(id); },
};

(function _uvRoutes() {
  try {
    if (typeof _CV_ROUTES !== "undefined" && _CV_ROUTES && !_CV_ROUTES.sagas) {
      _CV_ROUTES.sagas = "sagas";
      if (typeof _CV_SLUGS !== "undefined" && _CV_SLUGS) _CV_SLUGS.sagas = "sagas";
    }
  } catch (_) {}
  if (window.cvRouter && typeof cvRouter.register === "function") {
    cvRouter.register("saga", id => { openUniverse(decodeURIComponent(id)); return true; });
  }
})();
/* « Sagas » ouvert depuis Films ou Séries reste dans la même page : la barre suit,
   le menu et le titre restent sur Films / Séries, seul le contenu change. */
function _uvEmbed(type) {
  const view = $("view-sagas");
  if (!view) return;
  if (_uvFrom && _uvFrom !== type) {                       // la barre retourne chez elle
    const old = _uvFrom;
    _uvFrom = null;
    if (_uvBarHome) _uvBarHome.parent.insertBefore(_uvBarHome.bar, _uvBarHome.next?.isConnected ? _uvBarHome.next : null);
    _uvBarHome = null;
    _catSyncBar(old);
  }
  const bar = type && $(type === "movie" ? "movies-filter-bar" : "series-filter-bar");
  let holder = view.querySelector(":scope > .uv-tabs");
  if (bar && !_uvFrom) {
    if (!holder) {
      holder = document.createElement("div");
      holder.className = "cv-section-nav uv-tabs";
      view.prepend(holder);
    }
    _uvBarHome = { bar, parent: bar.parentNode, next: bar.nextSibling };
    _uvFrom = type;
    holder.appendChild(bar);
    _catSyncBar(type);
  }
  if (holder) holder.hidden = !_uvFrom;
  view.classList.toggle("uv-embedded", !!_uvFrom);
}
// « Sagas » du menu de gauche alors qu'elles sont ouvertes sous Films / Séries : la page Sagas seule.
document.addEventListener("click", e => {
  if (!_uvFrom || App.view !== "sagas" || !e.target.closest?.('[data-view="sagas"]')) return;
  _uvEmbed(null);
  try { viewTitle.textContent = "Sagas"; document.title = `${tr("Sagas et univers")} · CinéVault`; _cvSyncNavState("sagas"); } catch (_) {}
}, true);
// La coque change de vue : titre « Sagas » et initialisation de la page.
(function _uvHookView() {
  if (typeof window.setView !== "function" || window.setView._uv) return;
  const orig = window.setView;
  const wrapped = function (key) {
    // Changement de vue (Retour du navigateur, raccourci…) : menus et feuille du
    // catalogue se ferment, ils ne restent jamais orphelins par-dessus une autre page.
    try { _catCloseMenu(false); const sh = document.querySelector(".cvf"); if (sh && sh._close) sh._close(false); } catch (_) {}
    const prev = App.view;
    const from = _uvPendingFrom;
    _uvPendingFrom = null;
    // La barre revient à sa page avant que celle-ci se redessine.
    if (key !== "sagas") _uvEmbed(null);
    const r = orig.apply(this, arguments);
    if (key === "sagas" && App.view === "sagas") {
      // Depuis la barre : intégré. Depuis le menu de gauche : la page Sagas seule.
      if (from) _uvEmbed(from);
      else if (prev !== "sagas" || !window._navApplying) _uvEmbed(null);
      const origin = _uvFrom === "movie" ? ["movies", "Films"] : _uvFrom === "show" ? ["series", "Séries"] : null;
      try {
        if (typeof viewTitle !== "undefined" && viewTitle) viewTitle.textContent = origin ? origin[1] : "Sagas";
        if (origin) { document.title = `${tr(origin[1])} · CinéVault`; _cvSyncNavState(origin[0]); }
      } catch (_) {}
      // Onglet « Sagas » touché alors qu'on y est déjà (dans un univers) → retour à la liste.
      if (prev === "sagas" && !window._navApplying && _uvCur) _uvShowList();
      else initSagasPage();
    }
    return r;
  };
  wrapped._uv = true;
  window.setView = wrapped;
})();
