// Cartes d'affiche : mêmes états que l'ancien site, lisibles SANS survol
// (Nouveau / Indisponible, 4K, Vu, barre « en cours » + temps restant, note), et au survol
// (souris) : actions rapides puis, après un court délai, une fenêtre d'aperçu.
import { api, image, invalidate } from "./api.js";
import { h, icon, img, toast, fmtRuntime, year, movieHref, showHref, watchHref } from "./ui.js";

// Progression des films (file_path → {position, duration}) : alimentée par « Reprendre ».
export const progress = new Map();
export async function loadProgress() {
  try {
    const list = await api.inProgress();
    progress.clear();
    for (const r of Array.isArray(list) ? list : list.items || []) {
      if (r.type === "movie" && r.file_path) progress.set(r.file_path, { position: r.position || 0, duration: r.duration || 0 });
    }
    return list;
  } catch { return []; }
}

const NEW_MS = 14 * 864e5;
export function isNew(x) {
  const t = x.added_at ? x.added_at * 1000 : Date.parse(String(x.cached_at || "").replace(" ", "T"));
  return !!t && Date.now() - t < NEW_MS;
}
const is4k = (x) => x.quality === "4K" || (x.height || x.video_height || 0) >= 2000;
const hue = (s) => { let v = 0; for (const c of String(s || "")) v = (v * 31 + c.charCodeAt(0)) >>> 0; return v % 360; };

export function posterCard(item) {
  const isShow = !!item.show_key;
  const title = item.title || item.name || "";
  const href = isShow ? showHref(item.show_key) : movieHref(item.file_path);
  const watched = isShow ? !!item.watched : item.watch_status === "watched";
  const p = !isShow && !watched ? progress.get(item.file_path) : null;
  const pct = p && p.duration ? (p.position / p.duration) * 100 : 0;
  const inProgress = pct > 2 && pct < 92;
  const remain = inProgress ? fmtRuntime((p.duration - p.position) / 60) : "";
  const unavailable = !!item.missing;
  const rating = item.vote_average ? Number(item.vote_average).toFixed(1).replace(".", ",") : "";
  const sub = remain ? `Reste ${remain}` : isShow
    ? [year(item.first_air_date), item.number_of_seasons ? `${item.number_of_seasons} saison${item.number_of_seasons > 1 ? "s" : ""}` : "Série"].filter(Boolean).join(" · ")
    : [item.year, fmtRuntime(item.runtime)].filter(Boolean).join(" · ");
  const h1 = hue(title);

  const art = h("div", { class: "art", style: { "--c1": `hsl(${h1} 32% 24%)`, "--c2": `hsl(${(h1 + 40) % 360} 32% 15%)` } },
    h("div", { class: "ph" }, title),
    img(image(item.poster_path, "w342"), ""),
    unavailable ? h("span", { class: "badge-a off" }, "Indisponible") : isNew(item) ? h("span", { class: "badge-a new" }, "Nouveau") : null,
    !isShow && is4k(item) ? h("span", { class: "badge-b" }, "4K") : null,
    watched ? h("span", { class: "seen", title: "Vu" }, icon("check")) : null,
    inProgress ? h("div", { class: "bar" }, h("i", { style: { width: `${pct}%` } })) : null);

  const card = h("div", { class: `card${unavailable ? " off" : ""}${watched ? " watched" : ""}`, role: "listitem" },
    h("a", { class: "card-link", href, "aria-label": [title, sub, watched ? "vu" : "", unavailable ? "indisponible" : ""].filter(Boolean).join(", ") },
      art,
      h("div", { class: "title" }, title),
      h("div", { class: "sub" }, h("span", {}, sub || " "), rating ? h("span", { class: "rate" }, icon("star"), rating) : null)),
    quickActions(item, isShow, title, watched));
  card._item = item;
  if (matchMedia("(hover: hover) and (pointer: fine)").matches) attachPreview(card, item);
  return card;
}

// ── Actions rapides (survol) ────────────────────────────────────────────────
function quickActions(item, isShow, title, watched) {
  const play = isShow
    ? h("a", { class: "qa play", href: showHref(item.show_key), tabindex: "-1", "aria-label": `Voir ${title}`, title: "Épisodes" }, icon("play"))
    : h("a", { class: "qa play", href: watchHref(item.file_path, progress.get(item.file_path)?.position || 0, title), tabindex: "-1", "aria-label": `Lire ${title}`, title: "Lecture" }, icon("play"));
  return h("div", { class: "qas" },
    item.missing ? null : play,
    favToggle(item, isShow, "qa"),
    isShow ? h("a", { class: "qa", href: showHref(item.show_key), tabindex: "-1", title: "Fiche", "aria-label": "Voir la fiche" }, icon("info"))
      : seenToggle(item, "qa", watched));
}

export function favToggle(item, isShow, cls) {
  const on = () => !!item.favorite;
  const b = h("button", { type: "button", class: `${cls}${on() ? " on" : ""}`, tabindex: cls === "qa" ? "-1" : null, "aria-pressed": String(on()), title: on() ? "Dans Ma liste" : "Ma liste", "aria-label": on() ? "Retirer de Ma liste" : "Ajouter à Ma liste" }, icon(on() ? "check" : "plus"));
  b.addEventListener("click", async (e) => {
    e.preventDefault(); e.stopPropagation();
    const next = !on();
    try {
      await (isShow ? api.showFavorite(item.show_key, next) : api.favorite(item.file_path, next));
      item.favorite = next;
      document.querySelectorAll(`.${cls}[data-k]`).length;
      b.classList.toggle("on", next); b.setAttribute("aria-pressed", String(next));
      b.replaceChildren(icon(next ? "check" : "plus"));
      b.title = next ? "Dans Ma liste" : "Ma liste";
      invalidate("movies"); invalidate("series");
      toast(next ? "Ajouté à Ma liste" : "Retiré de Ma liste");
    } catch { toast("Impossible pour le moment."); }
  });
  return b;
}

export function seenToggle(item, cls, watched) {
  let on = watched;
  const b = h("button", { type: "button", class: `${cls}${on ? " on" : ""}`, tabindex: cls === "qa" ? "-1" : null, "aria-pressed": String(on), title: on ? "Vu" : "Marquer vu", "aria-label": on ? "Marquer non vu" : "Marquer vu" }, icon("check"));
  b.addEventListener("click", async (e) => {
    e.preventDefault(); e.stopPropagation();
    try {
      await api.watchStatus(item.file_path, on ? "unwatched" : "watched");
      on = !on; item.watch_status = on ? "watched" : "unwatched";
      b.classList.toggle("on", on); b.setAttribute("aria-pressed", String(on));
      b.title = on ? "Vu" : "Marquer vu";
      invalidate("movies");
      toast(on ? "Marqué comme vu" : "Marqué comme non vu");
    } catch { toast("Impossible pour le moment."); }
  });
  return b;
}

// ── Aperçu au survol ────────────────────────────────────────────────────────
let pv = null, pvTimer = 0, pvHide = 0, pvCard = null;
function closePreview() {
  clearTimeout(pvTimer); clearTimeout(pvHide);
  if (pv) { const el = pv; el.classList.remove("open"); setTimeout(() => el.remove(), 140); }
  pv = null; pvCard = null;
}
window.addEventListener("hashchange", closePreview);
window.addEventListener("scroll", closePreview, true);

function attachPreview(card, item) {
  card.addEventListener("mouseenter", () => {
    clearTimeout(pvHide);
    if (pvCard === card) return;
    clearTimeout(pvTimer);
    pvTimer = setTimeout(() => openPreview(card, item), 600);
  });
  card.addEventListener("mouseleave", () => {
    clearTimeout(pvTimer);
    pvHide = setTimeout(() => { if (pvCard === card) closePreview(); }, 160);
  });
}

function openPreview(card, item) {
  closePreview();
  const isShow = !!item.show_key;
  const title = item.title || item.name || "";
  const watched = isShow ? !!item.watched : item.watch_status === "watched";
  const p = !isShow ? progress.get(item.file_path) : null;
  const meta = [
    isShow ? year(item.first_air_date) : item.year,
    isShow ? (item.number_of_seasons ? `${item.number_of_seasons} saison${item.number_of_seasons > 1 ? "s" : ""}` : "") : fmtRuntime(item.runtime),
  ].filter(Boolean);
  const play = isShow
    ? h("a", { class: "btn primary sm", href: showHref(item.show_key) }, icon("play"), "Épisodes")
    : item.missing ? null : h("a", { class: "btn primary sm", href: watchHref(item.file_path, p?.position || 0, title) }, icon("play"), p && p.position > 30 ? "Reprendre" : "Lecture");
  const el = h("div", { class: "pv", role: "dialog", "aria-label": `Aperçu : ${title}` },
    h("div", { class: "pv-art" }, img(image(item.backdrop_path || item.poster_path, "w780"), "", { eager: true }),
      isNew(item) ? h("span", { class: "badge-a new" }, "Nouveau") : null),
    h("div", { class: "pv-body" },
      h("b", { class: "pv-title" }, title),
      h("div", { class: "meta" },
        meta.map((m, i) => h("span", { class: i ? "dot" : "" }, m)),
        item.vote_average ? h("span", { class: "dot" }, `★ ${Number(item.vote_average).toFixed(1).replace(".", ",")}`) : null,
        !isShow && is4k(item) ? h("span", { class: "pill" }, "4K") : null,
        watched ? h("span", { class: "pill seen-pill" }, "Vu") : null),
      (item.genres || []).length ? h("div", { class: "pv-genres" }, item.genres.slice(0, 3).join(" · ")) : null,
      item.overview ? h("p", { class: "pv-ov" }, item.overview) : null,
      h("div", { class: "actions" },
        play,
        favToggle(item, isShow, "btn icon sm"),
        isShow ? null : seenToggle(item, "btn icon sm", watched),
        h("a", { class: "btn icon sm", href: isShow ? showHref(item.show_key) : movieHref(item.file_path), title: "Fiche", "aria-label": "Voir la fiche" }, icon("info")))));
  document.body.append(el);
  // Placement : centré sur la carte, gardé dans l'écran.
  const r = card.getBoundingClientRect();
  const w = Math.min(340, Math.max(280, r.width * 1.9));
  el.style.width = `${w}px`;
  const left = Math.max(12, Math.min(window.innerWidth - w - 12, r.left + r.width / 2 - w / 2));
  const top = Math.max(12, Math.min(window.innerHeight - el.offsetHeight - 12, r.top - 24));
  el.style.left = `${left}px`; el.style.top = `${top}px`;
  el.addEventListener("mouseenter", () => clearTimeout(pvHide));
  el.addEventListener("mouseleave", () => { pvHide = setTimeout(closePreview, 160); });
  pv = el; pvCard = card;
  requestAnimationFrame(() => el.classList.add("open"));
}
