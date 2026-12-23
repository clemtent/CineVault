/* ui.js — petites briques d'interface partagées (cartes, rangées, grilles, fiche). */
"use strict";

const $ = (s, r) => (r || document).querySelector(s);
const $$ = (s, r) => Array.from((r || document).querySelectorAll(s));
const esc = s => String(s == null ? "" : s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const norm = s => String(s || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

const ICON = {
  play: '<svg viewBox="0 0 24 24"><path d="M8 5v14l11-7z"/></svg>',
  pause: '<svg viewBox="0 0 24 24"><path d="M6 5h4v14H6zm8 0h4v14h-4z"/></svg>',
  plus: '<svg viewBox="0 0 24 24"><path d="M11 5h2v6h6v2h-6v6h-2v-6H5v-2h6z"/></svg>',
  check: '<svg viewBox="0 0 24 24"><path d="M9 16.2 4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4z"/></svg>',
  eye: '<svg viewBox="0 0 24 24"><path d="M12 5c5 0 9 4.5 10 7-1 2.5-5 7-10 7S3 14.5 2 12c1-2.5 5-7 10-7zm0 3a4 4 0 1 0 0 8 4 4 0 0 0 0-8z"/></svg>',
  close: '<svg viewBox="0 0 24 24"><path d="M19 6.41 17.59 5 12 10.59 6.41 5 5 6.41 10.59 12 5 17.59 6.41 19 12 13.41 17.59 19 19 17.59 13.41 12z"/></svg>',
  left: '<svg viewBox="0 0 24 24"><path d="M15.4 7.4 14 6l-6 6 6 6 1.4-1.4L10.8 12z"/></svg>',
  right: '<svg viewBox="0 0 24 24"><path d="M8.6 16.6 10 18l6-6-6-6-1.4 1.4 4.6 4.6z"/></svg>',
  heart: '<svg viewBox="0 0 24 24"><path d="M12 21 10.6 19.7C5.4 15 2 12 2 8.4 2 5.4 4.4 3 7.4 3c1.7 0 3.4.8 4.6 2.1C13.2 3.8 14.9 3 16.6 3 19.6 3 22 5.4 22 8.4c0 3.6-3.4 6.6-8.6 11.3z"/></svg>',
  heartO: '<svg viewBox="0 0 24 24"><path d="M16.6 3c-1.7 0-3.4.8-4.6 2.1C10.8 3.8 9.1 3 7.4 3 4.4 3 2 5.4 2 8.4c0 3.6 3.4 6.6 8.6 11.3L12 21l1.4-1.3C18.6 15 22 12 22 8.4 22 5.4 19.6 3 16.6 3zm-4.5 15.2-.1.1-.1-.1C7.1 14 4 11.2 4 8.4 4 6.5 5.5 5 7.4 5c1.5 0 3 1 3.5 2.3h2.2C13.6 6 15.1 5 16.6 5 18.5 5 20 6.5 20 8.4c0 2.8-3.1 5.6-7.9 9.8z"/></svg>',
  vol: '<svg viewBox="0 0 24 24"><path d="M3 9v6h4l5 5V4L7 9H3zm13.5 3A4.5 4.5 0 0 0 14 8v8a4.5 4.5 0 0 0 2.5-4zM14 3.2v2.1a7 7 0 0 1 0 13.4v2.1a9 9 0 0 0 0-17.6z"/></svg>',
  mute: '<svg viewBox="0 0 24 24"><path d="M16.5 12A4.5 4.5 0 0 0 14 8v2.2l2.5 2.5V12zM19 12a7 7 0 0 1-.6 2.8l1.5 1.5A9 9 0 0 0 14 3.2v2.1A7 7 0 0 1 19 12zM4.3 3 3 4.3 7.7 9H3v6h4l5 5v-6.7l4.3 4.3a7 7 0 0 1-2.3 1.2v2.1a9 9 0 0 0 3.7-1.8l2 2 1.3-1.3L4.3 3zM12 4 9.9 6.1 12 8.2V4z"/></svg>',
  info: '<svg viewBox="0 0 24 24"><path d="M11 7h2v2h-2zm0 4h2v6h-2zm1-9a10 10 0 1 0 0 20 10 10 0 0 0 0-20zm0 18a8 8 0 1 1 0-16 8 8 0 0 1 0 16z"/></svg>',
  trailer: '<svg viewBox="0 0 24 24"><path d="M18 4l2 4h-3l-2-4h-2l2 4h-3l-2-4H8l2 4H7L5 4H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V4h-4z"/></svg>',
  trash: '<svg viewBox="0 0 24 24"><path d="M6 19a2 2 0 0 0 2 2h8a2 2 0 0 0 2-2V7H6v12zM19 4h-3.5l-1-1h-5l-1 1H5v2h14V4z"/></svg>',
  queue: '<svg viewBox="0 0 24 24"><path d="M3 6h12v2H3zm0 4h12v2H3zm0 4h8v2H3zm13-1v6l5-3z"/></svg>',
  radio: '<svg viewBox="0 0 24 24"><path d="M3.2 6.2 16.4 1l.7 1.9L8.6 6H20a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V8c0-.8.5-1.5 1.2-1.8zM7 18a3 3 0 1 0 0-6 3 3 0 0 0 0 6zm13-6V8H4v4h16z"/></svg>',
};

function fmtTime(s) {
  s = Math.max(0, Math.floor(Number(s) || 0));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), x = s % 60;
  return h ? `${h}:${String(m).padStart(2, "0")}:${String(x).padStart(2, "0")}` : `${m}:${String(x).padStart(2, "0")}`;
}
function fmtMin(m) {
  m = Math.round(Number(m) || 0);
  if (m <= 0) return "";
  if (m < 60) return m + " min";
  const h = Math.floor(m / 60), r = m % 60;
  return r ? `${h} h ${String(r).padStart(2, "0")}` : `${h} h`;
}
const epCode = (s, e) => `S${String(s || 0).padStart(2, "0")}E${String(e || 0).padStart(2, "0")}`;
function isNew(item) {
  const a = Number(item && item.added_at) || 0;
  return a > 0 && (Date.now() / 1000 - a) < 14 * 86400;
}
function initials(name) {
  return String(name || "?").split(/\s+/).filter(Boolean).slice(0, 2).map(w => w[0]).join("").toUpperCase() || "?";
}

let toastTimer = 0;
function toast(msg, ms) {
  const t = $("#toast");
  t.textContent = msg; t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, ms || 2600);
}

function h(html) {
  const t = document.createElement("template");
  t.innerHTML = html.trim();
  return t.content.firstElementChild;
}

/* Image avec repli texte si elle ne charge pas. */
function imgTag(src, alt, cls) {
  if (!src) return `<div class="noimg">${esc(alt)}</div>`;
  return `<img src="${esc(src)}" alt="${esc(alt)}" loading="lazy" decoding="async"${cls ? ` class="${cls}"` : ""} onerror="this.outerHTML='<div class=&quot;noimg&quot;>'+this.alt.replace(/[<>&]/g,'')+'</div>'">`;
}

/* ── Cartes ───────────────────────────────────────────────────────────────── */
function cardMovie(m, opts) {
  const o = opts || {};
  const el = h(`<div class="card ${o.wide ? "wide" : "poster"}" tabindex="0" title="${esc(m.title)}">
    ${imgTag(o.wide ? API.img(m.backdrop_path || m.poster_path, "w780") : API.img(m.poster_path || m.backdrop_path, "w342"), m.title)}
    ${o.wide ? `<div class="cap">${esc(m.title)}${m.year ? `<small>${esc(m.year)}</small>` : ""}</div>` : ""}
    ${isNew(m) ? '<span class="tagnew">NOUVEAU</span>' : ""}
    ${m.watch_status === "watched" ? `<span class="tagseen">${ICON.check}</span>` : ""}
  </div>`);
  el.addEventListener("click", () => openMovie(m.file_path, m));
  el.addEventListener("keydown", e => { if (e.key === "Enter") openMovie(m.file_path, m); });
  return el;
}
function cardSeries(s, opts) {
  const o = opts || {};
  const name = s.name || s.show_name || s.title;
  const el = h(`<div class="card ${o.wide ? "wide" : "poster"}" tabindex="0" title="${esc(name)}">
    ${imgTag(o.wide ? API.img(s.backdrop_path || s.poster_path, "w780") : API.img(s.poster_path || s.backdrop_path, "w342"), name)}
    ${o.wide ? `<div class="cap">${esc(name)}</div>` : ""}
    ${isNew(s) ? '<span class="tagnew">NOUVEAU</span>' : ""}
  </div>`);
  el.addEventListener("click", () => openSeries(s.show_key, s));
  el.addEventListener("keydown", e => { if (e.key === "Enter") openSeries(s.show_key, s); });
  return el;
}
/* « Reprendre » : vignette large + barre de progression, lecture directe. */
function cardResume(it) {
  const isEp = it.type === "episode";
  const pct = Math.max(2, Math.min(100, Number(it.pct) || (it.duration ? it.position * 100 / it.duration : 0)));
  const sub = isEp ? `${epCode(it.season_number, it.episode_number)} · ${it.episode_title || ""}` : (it.year || "");
  const el = h(`<div class="card wide" tabindex="0" title="${esc(it.title)}">
    ${imgTag(API.img(it.backdrop_path || it.poster_path, "w780"), it.title)}
    <div class="cap">${esc(it.title)}<small>${esc(sub)}</small></div>
    ${it.next_episode ? "" : `<div class="bar"><i style="width:${pct}%"></i></div>`}
  </div>`);
  const go = () => {
    const resume = (it.finished || it.next_episode) ? 0 : (it.position || 0);
    if (isEp) Player.playEpisode({ file_path: it.file_path, title: it.episode_title, season_number: it.season_number, episode_number: it.episode_number }, { show_key: it.show_key, name: it.title }, resume);
    else Player.playMovie({ file_path: it.file_path, title: it.title, year: it.year }, resume);
  };
  el.addEventListener("click", go);
  el.addEventListener("keydown", e => { if (e.key === "Enter") go(); });
  return el;
}
/* Entrée TMDB hors bibliothèque (tendances, similaires) : fiche de demande. */
function cardTmdb(t, kind) {
  const el = h(`<div class="card poster" tabindex="0" title="${esc(t.title || t.name)}">
    ${imgTag(API.img(t.poster_path, "w342"), t.title || t.name)}
    ${t.rank ? `<span class="rank">${t.rank}</span>` : ""}
  </div>`);
  el.addEventListener("click", () => {
    if (t.in_library && t.file_path) openMovie(t.file_path, t);
    else if (t.in_library && t.show_key) openSeries(t.show_key, t);
    else openTmdb(t, kind || t.media_type);
  });
  return el;
}

/* ── Rangées ──────────────────────────────────────────────────────────────── */
function row(title, cards, opts) {
  const o = opts || {};
  const list = (cards || []).filter(Boolean);
  if (!list.length) return null;
  const wrap = h(`<section class="row">
    <div class="row-head"><h2 class="row-title">${esc(title)}</h2>${o.more ? `<a class="row-more" href="${esc(o.more)}">Tout voir ›</a>` : ""}</div>
    <div class="row-wrap"><button class="row-arrow l" aria-label="Précédent">${ICON.left}</button><div class="row-track"></div><button class="row-arrow r" aria-label="Suivant">${ICON.right}</button></div>
  </section>`);
  const track = $(".row-track", wrap);
  list.forEach(c => track.appendChild(c));
  $(".row-arrow.l", wrap).onclick = () => track.scrollBy({ left: -track.clientWidth * 0.85 });
  $(".row-arrow.r", wrap).onclick = () => track.scrollBy({ left: track.clientWidth * 0.85 });
  return wrap;
}

/* Grille rendue par paquets (milliers de titres sans figer un petit PC). */
function lazyGrid(container, items, render, step) {
  const n = step || 80;
  let i = 0, io = null;
  container.innerHTML = "";
  const grid = h('<div class="grid"></div>');
  const sentinel = h('<div class="sentinel"></div>');
  container.append(grid, sentinel);
  const more = () => {
    const frag = document.createDocumentFragment();
    for (let k = 0; k < n && i < items.length; k++, i++) frag.appendChild(render(items[i]));
    grid.appendChild(frag);
    if (i >= items.length && io) { io.disconnect(); sentinel.remove(); }
  };
  more();
  if (i < items.length) {
    io = new IntersectionObserver(es => { if (es.some(e => e.isIntersecting)) more(); }, { rootMargin: "900px" });
    io.observe(sentinel);
  }
  if (!items.length) grid.replaceWith(h('<div class="empty">Aucun titre.</div>'));
  return grid;
}

/* ── Fiche en surimpression ───────────────────────────────────────────────── */
const Modal = {
  open(content) {
    const box = $("#modalbox");
    box.innerHTML = "";
    box.appendChild(content);
    $("#modal").hidden = false;
    $("#modal").scrollTop = 0;
    document.body.style.overflow = "hidden";
  },
  close() {
    $("#modal").hidden = true;
    $("#modalbox").innerHTML = "";
    document.body.style.overflow = "";
  },
  get isOpen() { return !$("#modal").hidden; },
};
document.addEventListener("click", e => { if (e.target.matches("[data-close]")) Modal.close(); });

/* ── Données de la bibliothèque (chargées une fois, rafraîchies à la demande) ── */
const Store = {
  movies: null, series: null, _pm: null, _ps: null,
  async loadMovies(force) {
    if (this.movies && !force) return this.movies;
    if (!this._pm || force) this._pm = API.get("/api/movies").then(d => (this.movies = Array.isArray(d) ? d : (d.movies || []))).finally(() => { this._pm = null; });
    return this._pm;
  },
  async loadSeries(force) {
    if (this.series && !force) return this.series;
    if (!this._ps || force) this._ps = API.get("/api/series").then(d => (this.series = Array.isArray(d) ? d : (d.series || []))).finally(() => { this._ps = null; });
    return this._ps;
  },
  movie(path) { return (this.movies || []).find(m => m.file_path === path); },
  show(key) { return (this.series || []).find(s => s.show_key === key); },
  clear() { this.movies = null; this.series = null; },
};

function genresOf(x) {
  let g = x && x.genres;
  if (typeof g === "string") { try { g = JSON.parse(g); } catch (_) { g = []; } }
  return (Array.isArray(g) ? g : []).map(v => (v && v.name) || v).filter(Boolean);
}
