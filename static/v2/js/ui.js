// Petits outils d'affichage : création d'éléments sûre (pas d'innerHTML avec des données),
// icônes, cartes, rangées.
import { image } from "./api.js";

export function h(tag, attrs = {}, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === null || v === undefined || v === false) continue;
    if (k === "class") el.className = v;
    else if (k === "style" && typeof v === "object") Object.assign(el.style, v);
    else if (k.startsWith("on") && typeof v === "function") el.addEventListener(k.slice(2), v);
    else if (k === "html") el.innerHTML = v; // réservé aux icônes SVG internes
    else el.setAttribute(k, v === true ? "" : String(v));
  }
  for (const c of children.flat(Infinity)) {
    if (c === null || c === undefined || c === false) continue;
    el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return el;
}

const P = {
  home: '<path d="M3 10.5 12 3l9 7.5V20a1 1 0 0 1-1 1h-5v-6H9v6H4a1 1 0 0 1-1-1z"/>',
  film: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M7 4v16M17 4v16M3 9h4M3 15h4M17 9h4M17 15h4"/>',
  tv: '<rect x="3" y="5" width="18" height="12" rx="2"/><path d="M8 21h8M12 17v4"/>',
  heart: '<path d="M12 20s-7-4.4-7-10a4 4 0 0 1 7-2.6A4 4 0 0 1 19 10c0 5.6-7 10-7 10z"/>',
  search: '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"/>',
  play: '<path d="M7 4.5v15a.8.8 0 0 0 1.2.7l12-7.5a.8.8 0 0 0 0-1.4l-12-7.5A.8.8 0 0 0 7 4.5z" fill="currentColor" stroke="none"/>',
  pause: '<rect x="6" y="4" width="4" height="16" rx="1" fill="currentColor" stroke="none"/><rect x="14" y="4" width="4" height="16" rx="1" fill="currentColor" stroke="none"/>',
  back: '<path d="M15 18 9 12l6-6"/>',
  next: '<path d="m9 18 6-6-6-6"/>',
  check: '<path d="m5 12 5 5 9-10"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  close: '<path d="M6 6l12 12M18 6 6 18"/>',
  full: '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
  vol: '<path d="M4 9v6h4l5 4V5L8 9z"/><path d="M16 9a4 4 0 0 1 0 6M18.5 6.5a8 8 0 0 1 0 11"/>',
  mute: '<path d="M4 9v6h4l5 4V5L8 9z"/><path d="m17 9 5 6M22 9l-5 6"/>',
  rew: '<path d="M11 7 6 12l5 5M18 7l-5 5 5 5"/>',
  fwd: '<path d="m13 7 5 5-5 5M6 7l5 5-5 5"/>',
  logout: '<path d="M15 4h4a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1h-4M10 17l5-5-5-5M15 12H3"/>',
  star: '<path d="m12 3 2.7 5.6 6.1.9-4.4 4.3 1 6.1L12 17l-5.4 2.9 1-6.1L3.2 9.5l6.1-.9z" fill="currentColor" stroke="none"/>',
  spark: '<path d="M12 3v4M12 17v4M3 12h4M17 12h4M6 6l2.5 2.5M15.5 15.5 18 18M6 18l2.5-2.5M15.5 8.5 18 6"/>',
  classic: '<path d="M4 5h16v11H4zM8 20h8"/>',
};
export function icon(name, cls = "") {
  return h("span", {
    class: `ic ${cls}`.trim(), "aria-hidden": "true", style: { display: "inline-grid" },
    html: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">${P[name] || ""}</svg>`,
  });
}

export function img(src, alt = "", { eager = false } = {}) {
  if (!src) return null;
  const el = h("img", { src, alt, loading: eager ? "eager" : "lazy", decoding: "async" });
  el.addEventListener("load", () => el.classList.add("ok"), { once: true });
  el.addEventListener("error", () => el.remove(), { once: true });
  return el;
}

export const fmtTime = (s) => {
  s = Math.max(0, Math.floor(s || 0));
  const hh = Math.floor(s / 3600), mm = Math.floor((s % 3600) / 60), ss = s % 60;
  return hh ? `${hh}:${String(mm).padStart(2, "0")}:${String(ss).padStart(2, "0")}` : `${mm}:${String(ss).padStart(2, "0")}`;
};
export const fmtRuntime = (min) => {
  min = Math.round(min || 0);
  if (!min) return "";
  const hh = Math.floor(min / 60), mm = min % 60;
  return hh ? `${hh} h ${String(mm).padStart(2, "0")}` : `${mm} min`;
};
export const year = (v) => (v ? String(v).slice(0, 4) : "");

export const movieHref = (fp) => `#/film?path=${encodeURIComponent(fp)}`;
export const showHref = (key) => `#/serie?key=${encodeURIComponent(key)}`;
export const watchHref = (fp, t = 0, title = "", episode = false) =>
  `#/lecture?path=${encodeURIComponent(fp)}${t > 0 ? `&t=${Math.floor(t)}` : ""}${episode ? "&ep=1" : ""}${title ? `&title=${encodeURIComponent(title)}` : ""}`;

/** Carte d'affiche (film ou série). */
export function posterCard(item) {
  const isShow = !!item.show_key;
  const title = item.title || item.name || "";
  const href = isShow ? showHref(item.show_key) : movieHref(item.file_path);
  const sub = isShow
    ? [year(item.first_air_date), item.number_of_seasons ? `${item.number_of_seasons} saison${item.number_of_seasons > 1 ? "s" : ""}` : ""].filter(Boolean).join(" · ")
    : [item.year, fmtRuntime(item.runtime)].filter(Boolean).join(" · ");
  const seen = isShow ? item.watched : item.watch_status === "watched";
  const art = h("div", { class: "art" },
    h("div", { class: "ph" }, title),
    img(image(item.poster_path, "w342"), ""),
    seen ? h("span", { class: "seen", title: "Vu" }, icon("check")) : (item.quality === "4K" || (item.height || 0) >= 2000) ? h("span", { class: "badge" }, "4K") : null,
  );
  return h("a", { class: "card", href, "aria-label": `${title}${sub ? `, ${sub}` : ""}` },
    art, h("div", { class: "title" }, title), h("div", { class: "sub" }, sub || " "));
}

/** Carte large « Reprendre » avec barre de progression. */
export function resumeCard(item) {
  const isEp = item.type === "episode";
  const title = item.title || "";
  const left = fmtRuntime(((item.duration || 0) - (item.position || 0)) / 60);
  const sub = isEp
    ? `S${item.season_number} · É${item.episode_number}${item.episode_title ? ` — ${item.episode_title}` : ""}`
    : (left ? `Reste ${left}` : "");
  const pct = item.duration ? Math.min(100, (item.position / item.duration) * 100) : 0;
  const href = watchHref(item.file_path, item.position, isEp ? `${title} — S${item.season_number}É${item.episode_number}` : title, isEp);
  return h("a", { class: "card wide", href, "aria-label": `Reprendre ${title}` },
    h("div", { class: "art" },
      h("div", { class: "ph" }, title),
      img(image(item.still_path || item.backdrop_path || item.poster_path, "w780"), ""),
      h("div", { class: "play" }, h("span", {}, icon("play"))),
      h("div", { class: "bar" }, h("i", { style: { width: `${pct}%` } }))),
    h("div", { class: "title" }, title), h("div", { class: "sub" }, sub));
}

/** Rangée horizontale avec flèches au survol. */
export function row(title, cards, { href = "", wide = false } = {}) {
  if (!cards.length) return null;
  const track = h("div", { class: `row-track${wide ? " wide" : ""}`, role: "list" }, cards);
  const prev = h("button", { class: "row-arrow prev", "aria-label": "Précédent", hidden: true, onclick: () => track.scrollBy({ left: -track.clientWidth * .85, behavior: "smooth" }) }, icon("back"));
  const next = h("button", { class: "row-arrow next", "aria-label": "Suivant", onclick: () => track.scrollBy({ left: track.clientWidth * .85, behavior: "smooth" }) }, icon("next"));
  const sync = () => {
    prev.hidden = track.scrollLeft < 8;
    next.hidden = track.scrollLeft + track.clientWidth >= track.scrollWidth - 8;
  };
  track.addEventListener("scroll", sync, { passive: true });
  requestAnimationFrame(sync);
  return h("section", { class: "row" },
    h("div", { class: "row-head" }, h("h3", {}, title), href ? h("a", { href }, "Tout voir") : null),
    h("div", { class: "row-wrap" }, prev, track, next));
}

export function toast(text, ms = 2600) {
  const el = h("div", { class: "toast", role: "status" }, text);
  document.body.append(el);
  setTimeout(() => el.remove(), ms);
}

export function skeletonRows(n = 3) {
  return Array.from({ length: n }, () => h("div", { class: "row" },
    h("div", { class: "skel", style: { width: "180px", height: "18px", marginBottom: "12px" } }),
    h("div", { class: "row-track" }, Array.from({ length: 8 }, () => h("div", { class: "skel", style: { aspectRatio: "2/3" } })))));
}

/** append qui ignore null/undefined/false (les rangées vides renvoient null). */
export function put(parent, ...kids) {
  for (const k of kids.flat(Infinity)) if (k !== null && k !== undefined && k !== false) parent.append(k);
  return parent;
}
