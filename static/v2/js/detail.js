// Fiches film et série.
import { api, image, invalidate, post } from "./api.js";
import { h, put, icon, img, posterCard, row, toast, fmtRuntime, fmtTime, year, watchHref, movieHref } from "./ui.js";

function backdrop(path) {
  return h("div", { class: "detail-bg", "aria-hidden": "true" }, img(image(path, "w1280"), "", { eager: true }));
}

function castBlock(cast) {
  if (!cast || !cast.length) return null;
  return h("section", { class: "section" }, h("h3", {}, "Distribution"),
    h("div", { class: "cast" }, cast.slice(0, 16).map((p) => h("div", { class: "person" },
      h("div", { class: "face" }, img(image(p.profile_path, "w185"), p.name)),
      h("b", {}, p.name), p.character ? h("small", {}, p.character) : null))));
}

function favButton(on, toggle) {
  const b = h("button", { class: `btn icon${on ? " on" : ""}`, "aria-pressed": on ? "true" : "false", title: "Ma liste" }, icon("heart"));
  b.addEventListener("click", async () => {
    const next = b.getAttribute("aria-pressed") !== "true";
    try {
      await toggle(next);
      b.classList.toggle("on", next);
      b.setAttribute("aria-pressed", next ? "true" : "false");
      toast(next ? "Ajouté à ta liste" : "Retiré de ta liste");
      invalidate("movies"); invalidate("series");
    } catch { toast("Impossible pour le moment."); }
  });
  return b;
}

export async function movieView(root, ctx) {
  const fp = ctx.params.get("path");
  const m = await api.movie(fp);
  const prog = await api.progress(fp).catch(() => null);
  const pos = prog && prog.position > 30 && (!prog.duration || prog.position < prog.duration * 0.95) ? prog.position : 0;
  const dur = (prog && prog.duration) || (m.runtime || 0) * 60;
  const watched = m.watch_status === "watched";

  const seenBtn = h("button", { class: `btn icon${watched ? " on" : ""}`, title: watched ? "Marquer non vu" : "Marquer vu", "aria-pressed": watched ? "true" : "false" }, icon("check"));
  seenBtn.addEventListener("click", async () => {
    const next = seenBtn.getAttribute("aria-pressed") !== "true";
    try {
      await api.watchStatus(fp, next ? "watched" : "unwatched");
      seenBtn.classList.toggle("on", next); seenBtn.setAttribute("aria-pressed", next ? "true" : "false");
      seenBtn.title = next ? "Marquer non vu" : "Marquer vu";
      invalidate("movies"); toast(next ? "Marqué comme vu" : "Marqué comme non vu");
    } catch { toast("Impossible pour le moment."); }
  });

  const facts = [
    ["Réalisation", m.director], ["Scénario", m.writer], ["Musique", m.composer],
    ["Genres", (m.genres || []).join(", ")], ["Sortie", m.release_date],
    ["Pays", (m.production_countries || []).slice(0, 3).join(", ")],
    ["Image", m.video_height ? `${m.video_height >= 2000 ? "4K" : m.video_height >= 1000 ? "1080p" : m.video_height + "p"}${m.video_codec ? " · " + m.video_codec.toUpperCase() : ""}` : ""],
  ].filter(([, v]) => v);

  put(root, backdrop(m.backdrop_path),
    h("div", { class: "detail" },
      h("div", { class: "poster" }, img(image(m.poster_path, "w500"), m.title, { eager: true })),
      h("div", {},
        h("h1", {}, m.title),
        h("div", { class: "meta" },
          m.year ? h("span", {}, m.year) : null,
          m.runtime ? h("span", { class: "dot" }, fmtRuntime(m.runtime)) : null,
          m.certification ? h("span", { class: "pill" }, m.certification) : null,
          m.vote_average ? h("span", { class: "dot" }, `★ ${Number(m.vote_average).toFixed(1)}`) : null),
        m.tagline ? h("div", { class: "tagline" }, m.tagline) : null,
        pos ? h("div", {}, h("div", { class: "progress-line" }, h("i", { style: { width: `${Math.min(100, (pos / (dur || 1)) * 100)}%` } })),
          h("small", { style: { color: "var(--text-3)" } }, `Arrêté à ${fmtTime(pos)}`)) : null,
        h("div", { class: "actions", style: { marginTop: "18px" } },
          m.missing ? h("span", { class: "btn", "aria-disabled": "true" }, "Fichier indisponible")
            : h("a", { class: "btn primary", href: watchHref(fp, pos, m.title) }, icon("play"), pos ? "Reprendre" : "Lecture"),
          pos && !m.missing ? h("a", { class: "btn", href: watchHref(fp, 0, m.title) }, "Depuis le début") : null,
          seenBtn,
          favButton(m.user_favorite ?? m.favorite, (v) => api.favorite(fp, v))),
        m.overview ? h("p", { class: "overview" }, m.overview) : null,
        facts.length ? h("dl", { class: "facts" }, facts.flatMap(([k, v]) => [h("dt", {}, k), h("dd", {}, v)])) : null)),
    castBlock(m.cast));

  const similar = (m.similar || []).filter((s) => s.in_library && s.file_path);
  if (similar.length) put(root, h("div", { class: "section" }, row("Dans la même veine", similar.map(posterCard))));
  if ((m.collection_movies || []).length) {
    const inLib = m.collection_movies.filter((c) => c.file_path && c.file_path !== fp);
    if (inLib.length) put(root, h("div", { class: "section" }, row(m.collection?.name || "Saga", inLib.map(posterCard))));
  }
  ctx.setTitle(m.title);
}

export async function showView(root, ctx) {
  const key = ctx.params.get("key");
  const s = await api.show(key);
  const seasons = [...new Set((s.episodes || []).map((e) => e.season_number))].sort((a, b) => a - b);
  const next = s.next_up;
  let current = Number(ctx.params.get("saison")) || (next && next.season) || seasons[0];
  const epList = h("div", { class: "episodes" });
  const seasonBar = h("div", { class: "seasons", role: "tablist" });

  const renderSeason = () => {
    seasonBar.replaceChildren(...seasons.map((n) => h("button", {
      class: `btn${n === current ? " on" : ""}`, role: "tab", "aria-selected": n === current ? "true" : "false",
      onclick: () => { current = n; renderSeason(); history.replaceState(null, "", `#/serie?key=${encodeURIComponent(key)}&saison=${n}`); },
    }, n === 0 ? "Bonus" : `Saison ${n}`)));
    const eps = (s.episodes || []).filter((e) => e.season_number === current).sort((a, b) => a.episode_number - b.episode_number);
    epList.replaceChildren(...eps.map((e) => {
      const pct = e.watched ? 100 : (e.progress_pct || 0);
      const start = !e.watched && e.watch_position > 30 ? e.watch_position : 0;
      const label = `${e.episode_number}. ${e.title || `Épisode ${e.episode_number}`}`;
      return h(e.missing ? "div" : "a", {
        class: `ep${e.missing ? " missing" : ""}`, href: e.missing ? null : watchHref(e.file_path, start, `${s.name} — S${e.season_number}É${e.episode_number}`, true),
        "aria-label": label,
      },
        h("div", { class: "thumb" }, img(image(e.still_path || s.backdrop_path, "w300"), ""),
          pct ? h("div", { class: "card" }, h("div", { class: "bar", style: { position: "absolute" } }, h("i", { style: { width: `${pct}%` } }))) : null,
          e.watched ? h("span", { class: "card" }, h("span", { class: "seen", style: { position: "absolute" } }, icon("check"))) : null),
        h("div", {}, h("h4", {}, label), e.overview ? h("p", {}, e.overview) : null),
        h("div", { class: "dur" }, fmtRuntime(e.runtime || (e.duration || 0) / 60)));
    }));
  };

  const nextLabel = next ? `${next.in_progress ? "Reprendre" : "Lecture"} S${next.season} · É${next.episode}` : "";
  const seenAll = h("button", { class: `btn icon${s.watched ? " on" : ""}`, title: s.watched ? "Marquer non vue" : "Marquer vue", "aria-pressed": s.watched ? "true" : "false" }, icon("check"));
  seenAll.addEventListener("click", async () => {
    const val = seenAll.getAttribute("aria-pressed") !== "true";
    try {
      await post("/api/series/watch-status", { show_key: key, status: val ? "watched" : "unwatched" });
      invalidate("series"); toast(val ? "Série marquée vue" : "Série marquée non vue");
      ctx.reload();
    } catch { toast("Impossible pour le moment."); }
  });

  put(root, backdrop(s.backdrop_path),
    h("div", { class: "detail" },
      h("div", { class: "poster" }, img(image(s.poster_path, "w500"), s.name, { eager: true })),
      h("div", {},
        h("h1", {}, s.name),
        h("div", { class: "meta" },
          s.first_air_date ? h("span", {}, year(s.first_air_date)) : null,
          seasons.filter((n) => n > 0).length ? h("span", { class: "dot" }, `${seasons.filter((n) => n > 0).length} saison${seasons.filter((n) => n > 0).length > 1 ? "s" : ""}`) : null,
          s.episode_count ? h("span", { class: "dot" }, `${s.watched_count || 0}/${s.episode_count} épisodes vus`) : null,
          s.vote_average ? h("span", { class: "dot" }, `★ ${Number(s.vote_average).toFixed(1)}`) : null),
        h("div", { class: "actions", style: { marginTop: "18px" } },
          next && next.file_path ? h("a", { class: "btn primary", href: watchHref(next.file_path, next.in_progress ? next.position : 0, `${s.name} — S${next.season}É${next.episode}`, true) }, icon("play"), nextLabel) : null,
          seenAll, favButton(s.favorite, (v) => api.showFavorite(key, v))),
        s.overview ? h("p", { class: "overview" }, s.overview) : null,
        (s.genres || []).length ? h("dl", { class: "facts" }, h("dt", {}, "Genres"), h("dd", {}, s.genres.join(", ")),
          (s.creators || []).length ? [h("dt", {}, "Création"), h("dd", {}, s.creators.map((c) => c.name).join(", "))] : null) : null)),
    h("section", { class: "section" }, h("h3", {}, "Épisodes"), seasonBar, epList));
  renderSeason();
  ctx.setTitle(s.name);
}
