/* more.js — pages d'acteurs, distribution, « Au hasard », Mes chaînes et guide des émissions. */
"use strict";

/* ── Distribution (fiches) et pages d'acteurs ────────────────────────────── */
function castHtml(cast) {
  return `<h3>Distribution</h3><div class="cast">${cast.slice(0, 16).map(c => `<button type="button" class="cast-p" data-actor="${esc(c.name)}">${c.profile_path ? `<img src="${esc(API.img(c.profile_path, "w185"))}" loading="lazy" alt="">` : '<div class="ph"></div>'}<span translate="no">${esc(c.name)}</span><small translate="no">${esc(c.character || "")}</small></button>`).join("")}</div>`;
}
document.addEventListener("click", e => {
  const b = e.target.closest("[data-actor]");
  if (!b) return;
  Modal.close();
  location.hash = "#/actor?n=" + encodeURIComponent(b.dataset.actor);
});

async function pageActor(view, params) {
  const name = params.get("n") || "";
  view.innerHTML = loadingHtml;
  const [bio, work] = await Promise.all([
    API.get(`/api/actor-detail?name=${encodeURIComponent(name)}`).catch(() => ({})),
    API.get(`/api/actor?name=${encodeURIComponent(name)}`).catch(() => ({})),
  ]);
  const born = bio.birthday ? new Date(bio.birthday + "T12:00:00").toLocaleDateString(cvI18n.loc("fr-CA"), { day: "numeric", month: "long", year: "numeric" }) : "";
  view.innerHTML = `<div class="page">
    <div class="actor-head">
      ${bio.profile_path ? `<img class="actor-photo" src="${esc(API.img(bio.profile_path, "w342"))}" alt="">` : `<div class="actor-photo ph">${esc(initials(name))}</div>`}
      <div class="actor-text"><h1 class="page-title" translate="no">${esc(bio.name || name)}</h1>
        ${born || bio.place_of_birth ? `<div class="muted" translate="no">${esc([born, bio.place_of_birth].filter(Boolean).join(" · "))}</div>` : ""}
        ${bio.biography ? `<p class="actor-bio" translate="no">${esc(bio.biography)}</p><button class="linkbtn" id="amore" hidden>Lire la suite</button>` : ""}
      </div></div>
    <div id="alib"></div><div id="aother"></div></div>`;
  const text = $(".actor-bio", view), more = $("#amore", view);
  if (text && text.scrollHeight > text.clientHeight + 2) {
    more.hidden = false;
    more.onclick = () => { const open = text.classList.toggle("open"); more.textContent = open ? "Réduire" : "Lire la suite"; };
  }
  const all = [
    ...(work.movies || []).map(m => Object.assign({ media_type: "movie" }, m)),
    ...(work.shows || []).map(s => Object.assign({ media_type: "tv", title: s.name }, s)),
  ];
  const section = (box, title, list) => {
    if (!list.length) return;
    box.appendChild(h(`<h2>${esc(title)}</h2>`));
    const grid = h('<div class="sim-grid"></div>');
    list.forEach(t => grid.appendChild(cardTmdb(t, t.media_type)));
    box.appendChild(grid);
  };
  section($("#alib", view), "Dans ta bibliothèque", all.filter(t => t.in_library));
  section($("#aother", view), "Pas encore dans la bibliothèque", all.filter(t => !t.in_library && t.poster_path).slice(0, 40));
  if (!all.length) $("#alib", view).innerHTML = '<div class="empty">Aucun titre connu pour cette personne.</div>';
}

/* ── « Au hasard » : un film pas encore vu ───────────────────────────────── */
function surpriseMe(list) {
  const unseen = (list || []).filter(m => m.watch_status !== "watched");
  const pool = unseen.length ? unseen : (list || []);
  if (!pool.length) return toast("Aucun titre.");
  const pick = pool[Math.floor(Math.random() * pool.length)];
  openMovie(pick.file_path, pick);
}

/* ── Mes chaînes (TV en direct), gardées avec le compte ──────────────────── */
const LiveFav = {
  ids: new Set(),
  account: null,
  async load() {
    const account = App.user && App.user.id;
    if (this.account !== account) { this.account = account; this.ids = new Set(); }
    try {
      const d = await API.get("/api/me/live-favorites?account=" + encodeURIComponent(account));
      this.ids = new Set((d.channels || []).map(String));
    } catch (_) {}
  },
  has(id) { return this.ids.has(String(id)); },
  async toggle(id) {
    const wanted = !this.has(id);
    await API.post("/api/me/live-favorites", { account: this.account, channel: String(id), favorite: wanted });
    if (wanted) this.ids.add(String(id)); else this.ids.delete(String(id));
    return wanted;
  },
};

const liveHour = t => new Date(t * 1000).toLocaleTimeString(cvI18n.loc("fr-CA"), { hour: "2-digit", minute: "2-digit" });

/* Guide des émissions : en cours + les trois suivantes, pour Mes chaînes (ou les 40 premières). */
async function drawLiveGuide(box, channels) {
  box.innerHTML = '<div class="loading" style="min-height:200px"><div class="spinner"></div></div>';
  if (!channels.length) { box.innerHTML = '<div class="empty">Aucune chaîne.</div>'; return; }
  const now = Math.floor(Date.now() / 1000);
  let programs = {};
  try {
    const d = await API.get(`/api/livetv/guide?start=${now - 3600}&hours=8&ids=${encodeURIComponent(channels.map(c => c.id).join(","))}`);
    programs = d.programs || {};
  } catch (_) { box.innerHTML = '<div class="empty">Le guide des émissions est indisponible.</div>'; return; }
  const list = h('<div class="list"></div>');
  channels.forEach(c => {
    const rows = (programs[c.id] || []).filter(p => p.end > now).slice(0, 4);
    const cur = rows.length && rows[0].start <= now ? rows.shift() : null;
    const pct = cur ? Math.round((now - cur.start) / Math.max(1, cur.end - cur.start) * 100) : 0;
    const el = h(`<div class="li guide-li" tabindex="0">
      <div class="guide-logo">${c.logo ? `<img src="${esc(c.logo)}" alt="" loading="lazy" onerror="this.remove()">` : ""}<span translate="no">${esc(c.name)}</span></div>
      <div class="grow">${cur ? `<div class="t" translate="no">${esc(cur.title)}</div><div class="guide-bar"><i style="width:${pct}%"></i></div><div class="muted guide-small">${liveHour(cur.start)} – ${liveHour(cur.end)}</div>` : '<div class="muted">Pas d\'horaire pour cette chaîne.</div>'}</div>
      <div class="guide-next">${rows.slice(0, 3).map(p => `<div><b>${liveHour(p.start)}</b> <span translate="no">${esc(p.title)}</span></div>`).join("")}</div></div>`);
    const play = () => Player.playLive(c);
    el.onclick = play;
    el.onkeydown = e => { if (e.key === "Enter") play(); };
    list.appendChild(el);
  });
  box.innerHTML = "";
  box.appendChild(list);
}
