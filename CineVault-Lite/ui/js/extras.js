/* extras.js — Chaînes CinéVault, Sagas, Clips musicaux, YouTube, Communauté & idées,
   Jam (écoute à plusieurs). Mêmes routes serveur que la grande application. */
"use strict";

const flatRow = r => { if (r) { r.querySelector(".row-head").style.padding = "0"; r.querySelector(".row-track").style.padding = "6px 0 14px"; } return r; };

/* ── Chaînes CinéVault (programmation continue, calée sur l'horloge) ─────── */
async function pageChannels(view) {
  view.innerHTML = loadingHtml;
  let d = {};
  try { d = await API.get("/api/channels"); } catch (_) {}
  const chans = d.channels || [];
  view.innerHTML = `<div class="page"><div class="page-head"><h1 class="page-title">Chaînes CinéVault</h1><span class="count">${chans.length} chaînes · des films en continu, comme à la télé</span></div><div id="chgrid"></div></div>`;
  if (!chans.length) { $("#chgrid", view).innerHTML = '<div class="empty">Aucune chaîne disponible.</div>'; return; }
  const grid = h('<div class="grid wide"></div>');
  chans.forEach(c => {
    const now = c.now_playing || {};
    const el = h(`<div class="card wide" tabindex="0" title="${esc(c.label)}">
      ${imgTag(API.img(now.backdrop_path || c.backdrop_path, "w780"), c.label)}
      <div class="cap"><span style="font-size:15px">${esc(c.emoji || "📺")} ${esc(c.label)}</span><small>En ce moment : ${esc(now.title || "—")}${c.next_title ? " · Ensuite : " + esc(c.next_title) : ""}</small></div>
      <span class="tagnew">EN DIRECT</span></div>`);
    el.onclick = () => openChannel(c);
    el.onkeydown = e => { if (e.key === "Enter") openChannel(c); };
    grid.appendChild(el);
  });
  $("#chgrid", view).appendChild(grid);
}
async function openChannel(c) {
  toast("Connexion à la chaîne…");
  let d = {};
  try { d = await API.get(`/api/channel/now${API.q({ kind: c.kind, value: c.value, genres: Array.isArray(c.genres) ? c.genres.join(",") : c.genres })}`); } catch (_) {}
  Player.playChannel(c, d.queue || [], d.offset || 0);
}

/* ── Sagas & univers ─────────────────────────────────────────────────────── */
async function pageSagas(view) {
  view.innerHTML = loadingHtml;
  let list = [];
  try { list = await API.get("/api/universes"); } catch (_) {}
  list = Array.isArray(list) ? list : [];
  view.innerHTML = `<div class="page"><div class="page-head"><h1 class="page-title">Sagas</h1>
    <select class="select" id="skind"><option value="">Toutes</option><option value="curated">Univers</option><option value="collection">Collections</option></select>
    <select class="select" id="shave"><option value="">Toutes</option><option value="lib">Avec des titres dans la bibliothèque</option></select>
    <input class="input" id="sfilter" placeholder="Filtrer" style="max-width:220px;padding:7px 12px"><span class="count" id="scount"></span></div><div id="sgrid"></div></div>`;
  const draw = () => {
    const k = $("#skind", view).value, lib = $("#shave", view).value, f = norm($("#sfilter", view).value);
    const items = list.filter(u => (!k || u.kind === k || (k === "collection" && u.kind !== "curated")) && (!lib || (u.counts && u.counts.in_library > 0)) && (!f || norm(u.name).includes(f)));
    $("#scount", view).textContent = `${items.length} sagas`;
    lazyGrid($("#sgrid", view), items, u => {
      const c = u.counts || {};
      const el = h(`<div class="card poster" tabindex="0" title="${esc(u.name)}">${imgTag(API.img(u.poster_path || u.backdrop_path, "w342"), u.name)}
        <div class="cap">${esc(u.name)}<small>${c.in_library || 0}/${c.total || 0} dans la bibliothèque${c.watched ? " · " + c.watched + " vus" : ""}</small></div></div>`);
      el.onclick = () => { location.hash = "#/saga?id=" + encodeURIComponent(u.id); };
      return el;
    });
  };
  ["#skind", "#shave"].forEach(s => { $(s, view).onchange = draw; });
  $("#sfilter", view).oninput = draw;
  draw();
}
async function pageSaga(view, params) {
  const id = params.get("id");
  const order = params.get("order") || "release";
  view.innerHTML = loadingHtml;
  let u = null;
  try { u = await API.get(`/api/universes/${encodeURIComponent(id)}?order=${encodeURIComponent(order)}`); } catch (_) {}
  if (!u) { view.innerHTML = '<div class="page"><div class="empty">Saga introuvable.</div></div>'; return; }
  const c = u.counts || {};
  const orders = u.orders || ["release"];
  const label = { release: "Ordre de sortie", chronological: "Ordre chronologique" };
  const next = (u.entries || []).find(e => e.position === u.next_position && e.in_library);
  view.innerHTML = "";
  const hero = h(`<section class="hero" style="height:56vh">
    <img class="hero-img" src="${esc(API.img(u.backdrop_path || u.poster_path, "w1280"))}" alt="">
    <div class="hero-body" style="padding-bottom:7vh"><h1 class="hero-title">${esc(u.logo_emoji || "")} ${esc(u.name)}</h1>
      <div class="hero-meta"><span>${c.total || 0} titres</span><span>${c.in_library || 0} dans la bibliothèque</span>${c.watched ? `<span class="match">${c.watched} vus</span>` : ""}${c.upcoming ? `<span>${c.upcoming} à venir</span>` : ""}</div>
      <div class="row-btns">${next ? `<button class="btn btn-primary" id="sgnext">${ICON.play} ${esc(next.title)}</button>` : ""}
        ${orders.length > 1 ? orders.map(o => `<a class="chip ${o === u.order ? "on" : ""}" href="#/saga?id=${encodeURIComponent(id)}&order=${o}">${esc(label[o] || o)}</a>`).join("") : ""}</div></div></section>`);
  view.appendChild(hero);
  const body = h('<div class="page" style="padding-top:20px"><div class="list" id="sglist"></div></div>');
  view.appendChild(body);
  let lastLabel = "";
  (u.entries || []).forEach(e => {
    if (e.label && e.label !== lastLabel) { lastLabel = e.label; $("#sglist", body).appendChild(h(`<h3 style="margin:18px 0 6px">${esc(e.label)}</h3>`)); }
    const pct = Math.round((e.progress || 0) * 100);
    const st = e.watched ? '<span class="status added">Vu ✓</span>' : e.in_library ? (pct ? `<span class="status accepted">${pct} %</span>` : '<span class="status">Disponible</span>') : e.upcoming ? '<span class="status pending">À venir</span>' : e.requested ? '<span class="status pending">Demandé</span>' : '<span class="status refused">Absent</span>';
    const row = h(`<div class="li" style="cursor:pointer"><span class="muted" style="width:26px;text-align:right">${e.position || ""}</span><img src="${esc(API.img(e.poster_path, "w154"))}" alt="" onerror="this.style.visibility='hidden'">
      <div class="grow"><div class="t">${esc(e.title)} <span class="muted">${e.year ? "(" + e.year + ")" : ""}</span></div><div class="muted" style="font-size:13px">${e.media_type === "tv" ? "Série" + (e.season ? " · Saison " + e.season : "") : "Film"}</div></div>${st}</div>`);
    row.onclick = () => {
      if (e.in_library && e.media_type === "tv" && e.show_key) openSeries(e.show_key, e);
      else if (e.in_library && e.file_path) openMovie(e.file_path, e);
      else if (!e.upcoming) openTmdb(e, e.media_type);
    };
    $("#sglist", body).appendChild(row);
  });
  const nb = $("#sgnext", hero);
  if (nb) nb.onclick = () => (next.media_type === "tv" && next.show_key ? openSeries(next.show_key, next) : Player.playMovie(next));
}

/* ── Clips musicaux ──────────────────────────────────────────────────────── */
Music.pages.clips = async function (view, params) {
  const artist = params.get("a") || "";
  view.innerHTML = `<div class="page"><div class="page-head"><h1 class="page-title">${artist ? esc(artist) : "Clips musicaux"}</h1><input class="input" id="cvq" placeholder="Rechercher un clip" style="max-width:320px;padding:8px 12px"><span class="count" id="cvcount"></span></div>${Music.musicTabs("clips")}<div id="cvart"></div><div id="cvgrid">${loadingHtml}</div></div>`;
  const [vids, arts] = await Promise.all([
    API.get(`/api/music/videos${API.q({ artist })}`).catch(() => []),
    artist ? Promise.resolve([]) : API.get("/api/music/video-artists").catch(() => []),
  ]);
  const thumb = id => API.withTk(`/api/music/video/thumb/${encodeURIComponent(id)}`);
  if (arts && arts.length) {
    const r = flatRow(row("Artistes", arts.slice().sort((a, b) => (b.videos || 0) - (a.videos || 0)).slice(0, 40).map(a => {
      const el = h(`<div class="cell" style="width:clamp(200px,17vw,280px)"><div class="card wide" tabindex="0">${imgTag(thumb(a.sample), a.name)}<div class="cap">${esc(a.name)}<small>${a.videos} clip${a.videos > 1 ? "s" : ""}</small></div></div></div>`);
      el.querySelector(".card").onclick = () => { location.hash = "#/music/clips?a=" + encodeURIComponent(a.name); };
      return el;
    })));
    if (r) $("#cvart", view).appendChild(r);
  }
  let all = Array.isArray(vids) ? vids : [];
  const draw = list => {
    $("#cvcount", view).textContent = `${list.length} clips`;
    const g = lazyGrid($("#cvgrid", view), list, c => {
      const el = h(`<div class="card wide" tabindex="0" title="${esc(c.title)}">${imgTag(thumb(c.id), c.title)}<div class="cap">${esc(c.title)}<small>${esc(c.artist || "")}</small></div></div>`);
      el.onclick = () => Player.playClips(list, list.indexOf(c));
      return el;
    });
    if (g.classList) g.classList.add("wide");
  };
  draw(all);
  let t = 0;
  $("#cvq", view).oninput = e => {
    clearTimeout(t);
    const q = e.target.value.trim();
    t = setTimeout(async () => {
      if (q.length < 2) return draw(all);
      const res = await API.get(`/api/music/video-search?q=${encodeURIComponent(q)}`).catch(() => null);
      draw(Array.isArray(res) ? res : all.filter(c => norm(c.title + " " + c.artist).includes(norm(q))));
    }, 300);
  };
};

/* ── Jam : écouter à plusieurs, synchronisé ──────────────────────────────── */
const Jam = {
  state: null, v: 0, poll: 0, beat: 0, view: null,
  get active() { return !!this.state; },
  async call(path, body) {
    const r = await API.post("/api/jam/" + path, body || {}, { raw: true }).catch(() => null);
    if (!r) { toast("Serveur injoignable"); return null; }
    if (r.data && r.data.ok === false) { toast(r.data.error || "Action refusée"); return null; }
    if (r.data && r.data.jam) this.apply(r.data.jam);
    return r.data;
  },
  async create() { const d = await this.call("create"); if (d && d.jam) this.attach(d.jam); },
  async join(code) { const d = await this.call("join", { code }); if (d && d.jam) this.attach(d.jam); },
  async leave() { await API.post("/api/jam/leave", {}).catch(() => {}); this.detach(); toast("Tu as quitté le Jam"); },
  attach(jam) {
    Music.setJam(this.handler);
    this.apply(jam);
    clearInterval(this.poll); this.poll = setInterval(() => this.refresh(), 1000);
    clearInterval(this.beat); this.beat = setInterval(() => this.heartbeat(), 3000);
  },
  detach() {
    clearInterval(this.poll); clearInterval(this.beat);
    this.state = null; this.v = 0;
    Music.setJam(null);
    this.render();
  },
  apply(jam) {
    if (!jam) return;
    this.state = jam; this.v = jam.v;
    Music.jamApply(jam);
    this.render();
  },
  async refresh() {
    const d = await API.get(`/api/jam/state?v=${this.v}`).catch(() => null);
    if (!d || !this.state) return;
    if (d.changed === false) { Music.jamSync(d); return; }
    if (!d.jam) { this.detach(); toast("Le Jam est terminé"); return; }
    this.apply(d.jam);
  },
  heartbeat() {
    if (!this.state || !this.state.is_host) return;
    const a = Music.audio;
    API.post("/api/jam/tick", { v: this.v, position_ms: Math.round((a.currentTime || 0) * 1000), idx: Music.idx, playing: !a.paused }).catch(() => {});
  },
  handler: {
    setQueue(list, idx) { return Jam.call("queue/set", { tracks: list.slice(0, 500), idx }); },
    add(t, mode) { return Jam.call("queue/add", { tracks: [t], mode }).then(d => { if (d) toast("Ajouté au Jam"); }); },
    control(action, pos) { return Jam.call("control", { action, position_ms: pos }); },
    next(auto) {
      const s = Jam.state;
      if (!s) return;
      if (auto && !s.is_host) return;                 // fin de titre : c'est l'hôte qui enchaîne
      if (s.idx < (s.queue || []).length - 1) return Jam.call("control", { action: "next" });
      if (auto && s.is_host) {                        // file finie : l'hôte prolonge avec la radio
        const last = (s.queue || [])[s.idx];
        API.get(`/api/music/radio${API.q({ id: last && last.id, limit: 12, exclude: (s.queue || []).slice(-80).map(t => t.id).join(",") })}`)
          .then(more => { if (more && more.length) Jam.call("queue/add", { tracks: more, mode: "end" }).then(() => Jam.call("control", { action: "next" })); }).catch(() => {});
      }
    },
  },
  render() {
    const view = this.view;
    if (!view || !document.body.contains(view)) return;
    const s = this.state;
    const box = $("#jambox", view);
    if (!box) return;
    if (!s) {
      box.innerHTML = `<div class="panel"><h3>Écouter à plusieurs</h3><p class="muted" style="margin-top:0">Tout le monde entend la même musique au même moment, chacun sur son appareil. Chacun peut ajouter des titres, mettre en pause ou passer au suivant.</p>
        <div class="row-btns"><button class="btn btn-gold" id="jcreate">Lancer un Jam</button><input class="input" id="jcode" placeholder="Code (6 lettres)" style="max-width:180px;text-transform:uppercase"><button class="btn" id="jjoin">Rejoindre</button></div></div>`;
      $("#jcreate", box).onclick = () => this.create();
      $("#jjoin", box).onclick = () => { const c = $("#jcode", box).value.trim(); if (c) this.join(c); };
      return;
    }
    const cur = (s.queue || [])[s.idx];
    const chatOpen = document.activeElement && document.activeElement.id === "jchat";
    const draft = chatOpen ? document.activeElement.value : "";
    box.innerHTML = `<div class="panel" style="max-width:none"><div class="page-head" style="margin-bottom:10px"><h3 style="margin:0">Jam <span style="color:var(--accent);letter-spacing:.15em">${esc(s.code)}</span></h3><span class="muted">${s.listeners} à l'écoute${s.is_host ? " · tu es l'hôte" : ""}</span><button class="btn btn-sm" id="jleave" style="margin-left:auto">Quitter</button></div>
      <div class="chips">${(s.members || []).map(m => `<span class="chip" style="border-color:${esc(m.color)};${m.online ? "" : "opacity:.5"}">${m.host ? "👑 " : ""}${esc(m.name)}${m.me ? " (toi)" : ""}</span>`).join("")}</div>
      <p class="muted" style="margin-bottom:0">Donne le code <b style="color:var(--accent)">${esc(s.code)}</b> pour qu'on te rejoigne. Lance n'importe quel album, mix ou titre : il part dans le Jam.</p></div>
      <div class="m-cols" style="grid-template-columns:1.4fr 1fr;gap:20px">
        <div><h3>${cur ? "En lecture : " + esc(cur.title) + ' <span class="muted" style="font-weight:400">— ' + esc(cur.artist || "") + "</span>" : "La file est vide"}</h3><div id="jqueue"></div></div>
        <div class="panel" style="max-width:none"><h3>Discussion</h3><div id="jmsgs" style="max-height:320px;overflow-y:auto;margin-bottom:10px">${(s.chat || []).map(c => c.sys ? `<div class="muted" style="font-size:12px;margin:4px 0">${esc(c.text)}</div>` : `<div style="margin:6px 0"><b>${esc(c.name)}</b> ${esc(c.text)}</div>`).join("") || '<div class="muted">Aucun message.</div>'}</div>
          <div class="row-btns"><input class="input" id="jchat" placeholder="Écrire un message" style="flex:1"><button class="btn" id="jsend">Envoyer</button></div></div></div>`;
    const upcoming = (s.queue || []).slice(s.idx + 1);
    $("#jqueue", box).appendChild(upcoming.length ? Music.trackTable(upcoming) : h('<div class="muted">Rien à suivre : ajoute des titres (bouton « Lire ensuite » sur un titre) ou lance un album.</div>'));
    $("#jleave", box).onclick = () => this.leave();
    const send = () => { const t = $("#jchat", box).value.trim(); if (t) this.call("chat", { text: t }); };
    $("#jsend", box).onclick = send;
    const inp = $("#jchat", box);
    inp.onkeydown = e => { if (e.key === "Enter") send(); };
    if (chatOpen) { inp.value = draft; inp.focus(); }
    const msgs = $("#jmsgs", box); msgs.scrollTop = msgs.scrollHeight;
  },
};
Music.pages.jam = async function (view) {
  view.innerHTML = `<div class="page">${Music.musicTabs("jam")}<h1 class="page-title">Jam</h1><div id="jambox">${loadingHtml}</div></div>`;
  Jam.view = view;
  if (!Jam.state) {
    const d = await API.get("/api/jam/state").catch(() => null);
    if (d && d.jam) { Jam.attach(d.jam); return; }
  }
  Jam.render();
};

/* ── YouTube ─────────────────────────────────────────────────────────────── */
async function pageYoutube(view) {
  view.innerHTML = `<div class="page"><div class="page-head"><h1 class="page-title">YouTube</h1><input class="input" id="ytq" placeholder="Rechercher sur YouTube ou coller un lien" style="max-width:420px;padding:8px 12px"><button class="btn btn-gold" id="ytgo">Rechercher</button></div>
    <div id="ytres"></div><div id="ytjobs"></div><div id="ytlib">${loadingHtml}</div></div>`;
  const thumb = v => API.withTk(`/api/youtube-downloads/thumb?path=${encodeURIComponent(v.file_path)}`);
  let vids = [];
  try { const d = await API.get("/api/youtube-downloads"); vids = Array.isArray(d) ? d : (d.videos || []); } catch (_) {}
  vids.sort((a, b) => (b.published_at || b.modified || 0) - (a.published_at || a.modified || 0));
  const lib = $("#ytlib", view); lib.innerHTML = "";
  const card = (v, list) => {
    const el = h(`<div class="card wide" tabindex="0" title="${esc(v.title)}">${imgTag(thumb(v), v.title)}<div class="cap">${esc(v.title)}<small>${esc(v.channel || "")}${v.duration ? " · " + fmtTime(v.duration) : ""}</small></div></div>`);
    el.onclick = () => Player.playYoutube(v, list);
    return el;
  };
  if (!vids.length) lib.innerHTML = '<div class="empty">Aucune vidéo téléchargée pour l\'instant.</div>';
  else {
    lib.appendChild(flatRow(row("Ajouts récents", vids.slice(0, 20).map(v => card(v, vids)))));
    const byCh = new Map();
    vids.forEach(v => { const c = v.channel || "Autres"; if (!byCh.has(c)) byCh.set(c, []); byCh.get(c).push(v); });
    [...byCh.entries()].sort((a, b) => b[1].length - a[1].length).forEach(([c, list]) => { const r = flatRow(row(`${c} (${list.length})`, list.map(v => card(v, list)))); if (r) lib.appendChild(r); });
  }
  const search = async () => {
    const q = $("#ytq", view).value.trim();
    const box = $("#ytres", view);
    if (q.length < 2) { box.innerHTML = ""; return; }
    box.innerHTML = '<div class="loading" style="min-height:120px"><div class="spinner"></div></div>';
    const r = await API.get(`/api/youtube/search?q=${encodeURIComponent(q)}`, { raw: true }).catch(() => null);
    const res = (r && r.data && r.data.results) || [];
    if (!res.length) { box.innerHTML = `<div class="muted" style="margin-bottom:20px">${esc((r && r.data && r.data.error) || "Aucun résultat.")}</div>`; return; }
    box.innerHTML = "<h2>Résultats YouTube</h2>";
    const l = h('<div class="list" style="margin-bottom:26px"></div>');
    res.slice(0, 15).forEach(it => {
      const have = vids.find(v => v.yt_id && v.yt_id === it.id);
      const li = h(`<div class="li"><img src="${esc(it.thumb || "")}" alt="" style="width:120px;aspect-ratio:16/9" onerror="this.style.visibility='hidden'"><div class="grow"><div class="t">${esc(it.title)}</div><div class="muted" style="font-size:13px">${esc(it.channel || "")}${it.duration ? " · " + fmtTime(it.duration) : ""}${it.live ? " · EN DIRECT" : ""}</div></div>${have ? '<span class="status added">Déjà là</span>' : '<button class="btn btn-sm btn-gold">Télécharger</button>'}</div>`);
      const b = $("button", li);
      if (b) b.onclick = async () => {
        b.disabled = true;
        const d = await API.post("/api/youtube/download", { url: it.url, title: it.title, channel: it.channel }, { raw: true }).catch(() => null);
        if (d && d.status < 300 && d.data && d.data.ok !== false) { b.textContent = "En file ✓"; loadJobs(); } else { b.disabled = false; toast((d && d.data && d.data.error) || "Téléchargement refusé"); }
      };
      l.appendChild(li);
    });
    box.appendChild(l);
  };
  $("#ytgo", view).onclick = search;
  $("#ytq", view).onkeydown = e => { if (e.key === "Enter") search(); };
  const loadJobs = async () => {
    if (!document.body.contains(view) || !location.hash.startsWith("#/youtube")) return;
    const r = await API.get("/api/youtube/jobs", { raw: true }).catch(() => null);
    const jobs = ((r && r.data && r.data.jobs) || []).filter(j => ["queued", "running", "downloading", "pending"].includes(j.status));
    const box = $("#ytjobs", view);
    if (!box) return;
    box.innerHTML = jobs.length ? `<h2>Téléchargements en cours</h2><div class="list" style="margin-bottom:26px">${jobs.map(j => `<div class="li"><div class="grow"><div class="t">${esc(j.title || j.url || "")}</div><div class="muted" style="font-size:13px">${esc(j.phase || j.status)}${j.pct ? " · " + Math.round(j.pct) + " %" : ""}</div></div></div>`).join("")}</div>` : "";
    if (jobs.length) setTimeout(loadJobs, 4000);
  };
  loadJobs();
}

/* ── Communauté & idées ──────────────────────────────────────────────────── */
const SUG_STATUS = { new: "Nouvelle", planned: "Prévue", done: "Faite ✓", rejected: "Refusée" };
async function pageCommunity(view) {
  view.innerHTML = loadingHtml;
  const [watching, users, sug] = await Promise.all([
    API.get("/api/now-watching").catch(() => ({})),
    API.get("/api/users").catch(() => []),
    API.get("/api/suggestions").catch(() => ({})),
  ]);
  const w = (watching && watching.watching) || [];
  view.innerHTML = `<div class="page"><h1 class="page-title">Communauté</h1>
    <h2>En ce moment</h2><div id="cmnow"></div>
    <h2 style="margin-top:30px">Membres</h2><div id="cmusers"></div>
    <h2 style="margin-top:30px">Boîte à idées</h2>
    <div class="panel" style="max-width:none"><h3>Une idée pour améliorer CinéVault ?</h3><div class="row-btns"><input class="input" id="sgtext" placeholder="Ton idée…" style="flex:1;max-width:700px"><button class="btn btn-gold" id="sggo">Envoyer</button></div></div>
    <div id="cmsug"></div></div>`;
  $("#cmnow", view).innerHTML = w.length ? `<div class="list">${w.map(x => `<div class="li"><img src="${esc(API.img(x.poster, "w154"))}" alt="" onerror="this.style.visibility='hidden'"><div class="grow"><div class="t">${esc(x.username)}</div><div class="muted" style="font-size:13px">regarde ${esc(x.label)}${x.duration ? " · " + fmtTime(x.position) + " / " + fmtTime(x.duration) : ""}</div></div><span class="muted" style="font-size:13px">${x.minutes_ago ? "il y a " + x.minutes_ago + " min" : "maintenant"}</span></div>`).join("")}</div>` : '<div class="muted">Personne ne regarde quelque chose en ce moment.</div>';
  const ul = Array.isArray(users) ? users : [];
  const ubox = $("#cmusers", view);
  if (!ul.length) ubox.innerHTML = '<div class="muted">Liste des membres indisponible.</div>';
  else {
    const g = h('<div class="chips"></div>');
    ul.forEach(u => {
      const b = h(`<button class="chip" style="display:flex;gap:8px;align-items:center;padding:6px 14px 6px 6px"><span class="avatar" style="width:28px;height:28px;font-size:12px;background-color:${esc(u.avatar_color || "#E8B84B")}">${esc(initials(u.display_name || u.username))}</span>${esc(u.display_name || u.username)}</button>`);
      b.onclick = () => openMember(u);
      g.appendChild(b);
    });
    ubox.appendChild(g);
  }
  const drawSug = data => {
    const list = (data && data.suggestions) || [];
    const box = $("#cmsug", view);
    box.innerHTML = list.length ? "" : '<div class="muted">Aucune idée envoyée pour l\'instant.</div>';
    const l = h('<div class="list"></div>'); box.appendChild(l);
    list.forEach(s => {
      const st = String(s.status || "new");
      const li = h(`<div class="li"><div class="grow"><div class="t">${esc(s.text)}</div><div class="muted" style="font-size:13px">${esc(s.username || "")}${s.admin_note ? " · Réponse : " + esc(s.admin_note) : ""}</div></div>
        ${data.is_admin ? `<select class="select">${Object.entries(SUG_STATUS).map(([k, v]) => `<option value="${k}" ${k === st ? "selected" : ""}>${v}</option>`).join("")}</select>` : `<span class="status ${st === "done" ? "added" : st === "planned" ? "accepted" : st === "rejected" ? "refused" : "pending"}">${esc(SUG_STATUS[st] || st)}</span>`}
        <button class="m-icon" title="Supprimer">${ICON.trash}</button></div>`);
      const sel = $("select", li);
      if (sel) sel.onchange = () => API.post(`/api/suggestions/${s.id}`, { status: sel.value }).then(() => toast("Statut mis à jour")).catch(() => toast("Échec"));
      $("button.m-icon", li).onclick = () => API.del(`/api/suggestions/${s.id}`).then(() => li.remove()).catch(() => toast("Échec"));
      l.appendChild(li);
    });
  };
  drawSug(sug);
  $("#sggo", view).onclick = async () => {
    const text = $("#sgtext", view).value.trim();
    if (!text) return;
    const r = await API.post("/api/suggestions", { text }, { raw: true }).catch(() => null);
    if (r && r.data && r.data.ok) { toast("Merci pour ton idée !"); $("#sgtext", view).value = ""; drawSug(await API.get("/api/suggestions").catch(() => ({}))); }
    else toast((r && r.data && r.data.error) || "Envoi impossible");
  };
}
async function openMember(u) {
  Modal.open(h(`<div><button class="m-close" data-close>${ICON.close}</button><div class="m-body" style="padding-top:40px"><div class="loading" style="min-height:160px"><div class="spinner"></div></div></div></div>`));
  const full = await API.get(`/api/users/${u.id}/profile-full`).catch(() => null) || await API.get(`/api/users/${u.id}/stats`).catch(() => null) || {};
  const s = full.stats || {};
  const recent = full.recent || full.top_movies || [];
  const box = $("#modalbox .m-body");
  if (!box) return;
  box.innerHTML = `<div class="page-head"><span class="avatar" style="width:56px;height:56px;font-size:22px;background-color:${esc(u.avatar_color || "#E8B84B")}">${esc(initials(u.display_name || u.username))}</span><h2 style="margin:0">${esc(u.display_name || u.username)}</h2></div>
    ${u.bio ? `<p class="muted">${esc(u.bio)}</p>` : ""}
    <div class="stats">${[[s.movies_watched ?? s.movies, "films vus"], [s.episodes_watched ?? s.episodes, "épisodes vus"], [s.series_watched ?? s.series, "séries"]].filter(([v]) => v !== undefined && v !== null).map(([v, l]) => `<div class="stat"><b>${esc(v)}</b><span>${l}</span></div>`).join("")}</div>
    ${recent.length ? `<h3>Récemment</h3><div class="sim-grid">${recent.slice(0, 12).map(r => `<div class="card poster">${imgTag(API.img(r.poster_path, "w342"), r.title || r.name || "")}</div>`).join("")}</div>` : ""}`;
}
