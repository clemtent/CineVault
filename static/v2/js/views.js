// Accueil, bibliothèques, recherche.
import { api, image } from "./api.js";
import { h, put, icon, img, posterCard, resumeCard, row, skeletonRows, fmtRuntime, year, movieHref, showHref, watchHref } from "./ui.js";

const byAdded = (a, b) => (b.added_at || 0) - (a.added_at || 0);

export async function homeView(root, ctx) {
  put(root, h("div", {}, skeletonRows(3)));
  const libs = ctx.libraries;
  const wantMovies = libs.has("movies"), wantSeries = libs.has("series");
  const [home, resume, movies, series] = await Promise.all([
    api.home().catch(() => ({})),
    api.inProgress().catch(() => []),
    wantMovies ? api.movies().catch(() => []) : [],
    wantSeries ? api.series().catch(() => []) : [],
  ]);
  root.replaceChildren();

  const featured = (home.featured && home.featured[0]) || [...movies].filter((m) => m.backdrop_path).sort(byAdded)[0];
  if (featured) put(root, heroBlock(featured));

  // « Reprendre » : films et épisodes (jamais la bibliothèque privée : /api/in-progress
  // ne la renvoie pas — elle reste dans sa propre section).
  const resumeItems = (Array.isArray(resume) ? resume : resume.items || []).filter((r) => r.type === "movie" || r.type === "episode");
  put(root, 
    row("Reprendre", resumeItems.slice(0, 20).map(resumeCard), { wide: true }),
    wantMovies ? row("Récemment ajoutés — Films", [...movies].sort(byAdded).slice(0, 24).map(posterCard), { href: "#/films?tri=ajout" }) : null,
    wantSeries ? row("Récemment ajoutés — Séries", [...series].sort(byAdded).slice(0, 24).map(posterCard), { href: "#/series?tri=ajout" }) : null,
    home.top10 && home.top10.length ? row("Les plus regardés", home.top10.slice(0, 15).map(posterCard)) : null,
    wantMovies ? row("Les mieux notés", [...movies].filter((m) => (m.vote_average || 0) >= 7.5).sort((a, b) => b.vote_average - a.vote_average).slice(0, 24).map(posterCard), { href: "#/films?tri=note" }) : null,
  );
  const genres = home.by_genre || {};
  for (const g of Object.keys(genres).slice(0, 6)) put(root, row(g, genres[g].slice(0, 20).map(posterCard), { href: `#/films?genre=${encodeURIComponent(g)}` }));
  if (!root.querySelector(".row") && !featured) put(root, h("div", { class: "empty" }, "Ta médiathèque est vide pour l'instant. Ajoute des dossiers dans la console du serveur."));
}

function heroBlock(m) {
  const isShow = !!m.show_key;
  const title = m.title || m.name;
  return h("section", { class: "hero" },
    img(image(m.backdrop_path, "w1280"), "", { eager: true }),
    h("div", { class: "hero-body" },
      h("div", { class: "hero-kicker" }, "À l'affiche"),
      h("h2", {}, title),
      h("div", { class: "meta" },
        h("span", {}, m.year || year(m.first_air_date)),
        m.runtime ? h("span", { class: "dot" }, fmtRuntime(m.runtime)) : null,
        m.vote_average ? h("span", { class: "dot" }, `★ ${Number(m.vote_average).toFixed(1)}`) : null,
        (m.genres || []).length ? h("span", { class: "dot" }, m.genres.slice(0, 2).join(", ")) : null),
      m.overview ? h("p", {}, m.overview) : null,
      h("div", { class: "actions" },
        isShow ? null : h("a", { class: "btn primary", href: watchHref(m.file_path, 0, title) }, icon("play"), "Lecture"),
        h("a", { class: "btn", href: isShow ? showHref(m.show_key) : movieHref(m.file_path) }, "Plus d'infos"))));
}

// ── Bibliothèque ────────────────────────────────────────────────────────────
const SORTS = {
  titre: { label: "Titre", fn: (a, b) => sortTitle(a).localeCompare(sortTitle(b), "fr") },
  ajout: { label: "Date d'ajout", fn: byAdded },
  annee: { label: "Année", fn: (a, b) => (yearOf(b) || 0) - (yearOf(a) || 0) },
  note: { label: "Note", fn: (a, b) => (b.vote_average || 0) - (a.vote_average || 0) },
};
// Tri façon bibliothèque : on ignore la ponctuation de tête (« "Hurlevent" », « (S)ex List »)
// et les articles (Le, La, Les, L', The, A, An).
const sortTitle = (x) => (x.title || x.name || "")
  .replace(/^[^\p{L}\p{N}]+/u, "")
  .replace(/^(le |la |les |l['’]|the |a |an )/i, "")
  .replace(/^[^\p{L}\p{N}]+/u, "")
  .trim();
const yearOf = (x) => Number(x.year || year(x.first_air_date)) || 0;
const letterOf = (x) => {
  const c = sortTitle(x).normalize("NFD").replace(/[̀-ͯ]/g, "").charAt(0).toUpperCase();
  return /[A-Z]/.test(c) ? c : "#";
};

export async function libraryView(root, ctx, kind) {
  const isShow = kind === "series";
  const title = isShow ? "Séries" : "Films";
  const params = ctx.params;
  let sort = SORTS[params.get("tri")] ? params.get("tri") : "titre";
  let genre = params.get("genre") || "";
  let filter = params.get("vu") || "tous";
  put(root, h("div", { class: "page-head" }, h("h1", {}, title)), h("div", { class: "grid" }, Array.from({ length: 18 }, () => h("div", { class: "skel", style: { aspectRatio: "2/3" } }))));
  const all = await (isShow ? api.series() : api.movies());
  root.replaceChildren();

  const genres = [...new Set(all.flatMap((x) => x.genres || []))].sort((a, b) => a.localeCompare(b, "fr"));
  const grid = h("div", { class: "grid" });
  const count = h("span", { class: "count-line" });
  const az = h("nav", { class: "az", "aria-label": "Aller à la lettre" });
  const PAGE = 120;
  let list = [], shown = 0;

  const syncUrl = () => {
    const p = new URLSearchParams();
    if (sort !== "titre") p.set("tri", sort);
    if (genre) p.set("genre", genre);
    if (filter !== "tous") p.set("vu", filter);
    history.replaceState(null, "", `#/${kind === "series" ? "series" : "films"}${p.toString() ? "?" + p : ""}`);
  };
  const more = () => {
    const slice = list.slice(shown, shown + PAGE);
    grid.append(...slice.map((x) => { const c = posterCard(x); c.dataset.letter = letterOf(x); return c; }));
    shown += slice.length;
  };
  const render = () => {
    const seen = (x) => (isShow ? x.watched : x.watch_status === "watched");
    list = all.filter((x) => (!genre || (x.genres || []).includes(genre)) &&
      (filter === "tous" || (filter === "nonvus" ? !seen(x) : seen(x))));
    list.sort(SORTS[sort].fn);
    grid.replaceChildren(); shown = 0; more();
    count.textContent = `${list.length} ${isShow ? "série" : "film"}${list.length > 1 ? "s" : ""}`;
    az.hidden = sort !== "titre";
    syncUrl();
  };
  const jump = (L) => {
    const idx = list.findIndex((x) => letterOf(x) === L);
    if (idx < 0) return;
    while (shown <= idx) more();
    grid.children[idx]?.scrollIntoView({ block: "start", behavior: "smooth" });
    grid.children[idx]?.focus({ preventScroll: true });
  };
  for (const L of ["#", ..."ABCDEFGHIJKLMNOPQRSTUVWXYZ"]) az.append(h("button", { onclick: () => jump(L), "aria-label": `Lettre ${L}` }, L));

  const sortSel = h("select", { class: "select", "aria-label": "Trier par", onchange: (e) => { sort = e.target.value; render(); } },
    Object.entries(SORTS).map(([k, v]) => h("option", { value: k, selected: k === sort }, v.label)));
  const genreSel = h("select", { class: "select", "aria-label": "Genre", onchange: (e) => { genre = e.target.value; render(); } },
    h("option", { value: "" }, "Tous les genres"), genres.map((g) => h("option", { value: g, selected: g === genre }, g)));
  const seg = h("div", { class: "seg", role: "group", "aria-label": "Filtre" },
    [["tous", "Tous"], ["nonvus", "Non vus"], ["vus", "Vus"]].map(([k, l]) => h("button", {
      class: k === filter ? "on" : "", "aria-pressed": k === filter ? "true" : "false",
      onclick: (e) => { filter = k; seg.querySelectorAll("button").forEach((b) => { b.classList.toggle("on", b === e.currentTarget); b.setAttribute("aria-pressed", b === e.currentTarget ? "true" : "false"); }); render(); },
    }, l)));

  const sentinel = h("div", { style: { height: "1px" } });
  new IntersectionObserver((es) => { if (es.some((e) => e.isIntersecting) && shown < list.length) more(); }, { rootMargin: "800px" }).observe(sentinel);

  put(root, 
    h("div", { class: "page-head" }, h("h1", {}, title)),
    h("div", { class: "toolbar" }, seg, sortSel, genreSel, count),
    h("div", { class: "lib-layout" }, h("div", {}, grid, sentinel), az));
  render();
  if (!all.length) grid.replaceWith(h("div", { class: "empty" }, "Rien ici pour l'instant."));
}

// ── Recherche ───────────────────────────────────────────────────────────────
const norm = (s) => (s || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
export async function searchView(root, ctx) {
  const query = (ctx.params.get("q") || "").trim();
  put(root, h("div", { class: "page-head" }, h("h1", {}, query ? `Résultats pour « ${query} »` : "Recherche")));
  if (!query) { put(root, h("div", { class: "empty" }, "Tape un titre, un genre ou une année dans la barre de recherche.")); return; }
  const [movies, series] = await Promise.all([
    ctx.libraries.has("movies") ? api.movies().catch(() => []) : [],
    ctx.libraries.has("series") ? api.series().catch(() => []) : [],
  ]);
  const terms = norm(query).split(/\s+/).filter(Boolean);
  const hay = (x) => norm([x.title, x.name, x.original_title, x.year, year(x.first_air_date), ...(x.genres || [])].join(" "));
  const match = (x) => terms.every((t) => hay(x).includes(t));
  const score = (x) => (norm(x.title || x.name).startsWith(norm(query)) ? 2 : 0) + (x.vote_average || 0) / 10;
  const m = movies.filter(match).sort((a, b) => score(b) - score(a));
  const s = series.filter(match).sort((a, b) => score(b) - score(a));
  if (!m.length && !s.length) { put(root, h("div", { class: "empty" }, "Aucun résultat.")); return; }
  if (s.length) put(root, h("section", { class: "row" }, h("div", { class: "row-head" }, h("h3", {}, `Séries (${s.length})`)), h("div", { class: "grid" }, s.slice(0, 60).map(posterCard))));
  if (m.length) put(root, h("section", { class: "row" }, h("div", { class: "row-head" }, h("h3", {}, `Films (${m.length})`)), h("div", { class: "grid" }, m.slice(0, 120).map(posterCard))));
}

// ── Ma liste (favoris) ─────────────────────────────────────────────────────
export async function listView(root, ctx) {
  put(root, h("div", { class: "page-head" }, h("h1", {}, "Ma liste")));
  const [movies, series] = await Promise.all([
    ctx.libraries.has("movies") ? api.movies().catch(() => []) : [],
    ctx.libraries.has("series") ? api.series().catch(() => []) : [],
  ]);
  const fav = [...series.filter((x) => x.favorite), ...movies.filter((x) => x.favorite)].sort(byAdded);
  put(root, fav.length ? h("div", { class: "grid" }, fav.map(posterCard))
    : h("div", { class: "empty" }, "Ajoute des films et des séries à ta liste avec le bouton ♥ de leur fiche."));
}
