/* app.js — démarrage, connexion au serveur, compte, navigation. */
"use strict";

const App = {
  user: null,
  isAdmin: false,

  async boot() {
    const view = $("#view");
    view.innerHTML = '<div class="center-msg"><div><img src="img/cinevault-logo.png" alt="" style="height:54px;margin:0 auto 26px"><div class="spinner" style="margin:0 auto"></div></div></div>';
    requestAnimationFrame(() => Lite.window("show"));
    let st;
    try { st = await Lite.load(true); }
    catch (_) { view.innerHTML = '<div class="center-msg">Le relais local de l\'application ne répond pas. Relance CinéVault Lite.</div>'; return; }
    if (!st.reachable) return this.connectScreen("Le serveur CinéVault ne répond pas à l'adresse enregistrée.");
    if (!st.token) return this.loginScreen();
    const r = await API.get("/api/auth/me", { raw: true, timeout: 9000 }).catch(() => null);
    if (r && r.status === 401) return this.loginScreen();
    if (!r || !r.data || r.data.ok !== true) return this.connectScreen("Le serveur répond mal ou est injoignable pour le moment.");
    this.setUser(r.data.user, r.data.is_admin);
    this.start();
  },

  setUser(u, admin) {
    this.user = u || {};
    this.isAdmin = !!admin;
    const name = this.user.display_name || this.user.username || "";
    const av = $("#avatar");
    av.textContent = initials(name);
    av.style.backgroundColor = this.user.avatar_color || "var(--accent)";
    if (this.user.avatar_url) { av.style.backgroundImage = `url("${API.withTk(this.user.avatar_url)}")`; av.textContent = ""; }
    $("#menuname").textContent = name;
  },

  start() {
    $("#topbar").hidden = false;
    this.learnAddress();
    Store.loadMovies().catch(() => {});
    if (!this._routed) {
      this._routed = true;
      window.addEventListener("hashchange", () => this.route());
    }
    if (!location.hash || location.hash === "#/" || location.hash.startsWith("#/login")) location.hash = "#/home";
    else this.route();
  },

  /* La box change d'IP publique de temps en temps : on la réapprend du serveur. */
  async learnAddress() {
    try {
      const d = await API.get("/api/server/addresses");
      const ip = d && d.ok && String(d.public_ip || "").trim();
      if (ip && /^\d{1,3}(\.\d{1,3}){3}$/.test(ip)) {
        const r = await Lite.call("learn-ip", { ip });
        if (r && r.changed) Lite.load().catch(() => {});
      }
    } catch (_) {}
  },

  /* ── Écrans d'accueil ───────────────────────────────────────────────────── */
  loginScreen(err) {
    $("#topbar").hidden = true;
    Player.close(); Modal.close();
    const view = $("#view");
    view.innerHTML = `<div class="auth"><form class="auth-box" id="loginform" autocomplete="on">
      <img class="logo" src="img/cinevault-logo.png" alt="CinéVault">
      <h1>S'identifier</h1>
      ${err ? `<div class="auth-err">${esc(err)}</div>` : ""}
      <div class="field"><input class="input" id="luser" name="username" placeholder="Nom d'utilisateur" autocomplete="username" required></div>
      <div class="field"><input class="input" id="lpass" name="password" type="password" placeholder="Mot de passe" autocomplete="current-password" required></div>
      <button class="btn btn-gold" type="submit">S'identifier</button>
      <div class="auth-foot">Serveur : ${esc((Lite.state && Lite.state.base) || "—")} · <button type="button" class="linkbtn" id="lchange">Changer</button></div>
    </form></div>`;
    $("#luser").focus();
    $("#lchange").onclick = () => this.connectScreen();
    $("#loginform").onsubmit = async e => {
      e.preventDefault();
      const btn = $("#loginform button[type=submit]");
      btn.disabled = true; btn.textContent = "Connexion…";
      const r = await API.post("/api/auth/login", { username: $("#luser").value.trim(), password: $("#lpass").value }, { raw: true }).catch(() => null);
      if (!r) return this.loginScreen("Serveur injoignable.");
      if (r.status !== 200 || !r.data || !r.data.ok) return this.loginScreen((r.data && r.data.error) || "Identifiant ou mot de passe incorrect.");
      await Lite.setToken(r.data.token);
      const me = await API.get("/api/auth/me").catch(() => null);
      this.setUser((me && me.user) || r.data.user, me && me.is_admin);
      location.hash = "#/home";
      this.start();
    };
  },

  connectScreen(err) {
    $("#topbar").hidden = true;
    Player.close(); Modal.close();
    const st = Lite.state || {};
    const view = $("#view");
    view.innerHTML = `<div class="auth"><form class="auth-box" id="connform">
      <img class="logo" src="img/cinevault-logo.png" alt="CinéVault">
      <h1>Serveur de la maison</h1>
      ${err ? `<div class="auth-err">${esc(err)}</div>` : ""}
      <div class="field"><label>Adresse publique — IP et port, ou URL https complète (une IP seule utilise le port 5174)</label><input class="input" id="cpub" value="${esc(st.public_url || "")}" placeholder="198.51.100.45:5174"></div>
      <div class="field"><label>Adresse locale (facultatif, réseau de la maison)</label><input class="input" id="cloc" value="${esc(st.local_url || "")}" placeholder="192.168.1.50:5174"></div>
      <button class="btn btn-gold" type="submit">Enregistrer et se connecter</button>
      <button class="btn" type="button" id="cretry">Réessayer</button>
      <div class="auth-foot">Le serveur CinéVault doit être allumé et joignable depuis Internet pour un accès hors de la maison.</div>
    </form></div>`;
    $("#cretry").onclick = () => this.boot();
    $("#connform").onsubmit = async e => {
      e.preventDefault();
      const btn = $("#connform button[type=submit]");
      btn.disabled = true; btn.textContent = "Test de connexion…";
      const r = await Lite.call("connect", { public_url: $("#cpub").value, local_url: $("#cloc").value }).catch(() => null);
      if (!r || !r.ok) return this.connectScreen((r && r.error) || "Aucune réponse.");
      Lite.state = Object.assign(Lite.state || {}, r);
      this.boot();
    };
  },

  async logout() {
    try { await API.post("/api/auth/logout", {}); } catch (_) {}
    await Lite.setToken("");
    Music.stop(); Store.clear();
    this.user = null;
    location.hash = "#/login";
    this.loginScreen();
  },

  /* ── Navigation ─────────────────────────────────────────────────────────── */
  route() {
    if (!this.user) return;
    const hash = location.hash.replace(/^#/, "") || "/home";
    const [path, qs] = hash.split("?");
    const params = new URLSearchParams(qs || "");
    Modal.close();
    $("#profilemenu").hidden = true;
    $("#moremenu").hidden = true;
    let key = path.split("/")[1] || "home";
    if (["youtube", "requests", "community"].includes(key) || /^\/music\/(clips|jam)/.test(path)) key = "more";
    if (key === "saga") key = "sagas";
    $$("#mainnav a, #mainnav button").forEach(a => a.classList.toggle("active", a.dataset.nav === key));
    const view = $("#view");
    window.scrollTo(0, 0);
    const routes = {
      "/home": () => pageHome(view),
      "/movies": () => pageCatalog(view, params, "movies"),
      "/series": () => pageCatalog(view, params, "series"),
      "/mylist": () => pageMyList(view),
      "/search": () => pageSearch(view, params),
      "/music": () => Music.pages.home(view),
      "/music/library": () => Music.pages.library(view, params),
      "/music/album": () => Music.pages.album(view, params),
      "/music/artist": () => Music.pages.artist(view, params),
      "/music/mix": () => Music.pages.mix(view, params),
      "/music/liked": () => Music.pages.liked(view),
      "/music/playlist": () => Music.pages.playlist(view, params),
      "/radio": () => pageRadio(view),
      "/live": () => pageLive(view),
      "/requests": () => pageRequests(view, params),
      "/profile": () => pageProfile(view),
      "/settings": () => pageSettings(view),
      "/channels": () => pageChannels(view),
      "/sagas": () => pageSagas(view),
      "/saga": () => pageSaga(view, params),
      "/music/clips": () => Music.pages.clips(view, params),
      "/music/jam": () => Music.pages.jam(view),
      "/youtube": () => pageYoutube(view),
      "/community": () => pageCommunity(view),
      "/actor": () => pageActor(view, params),
    };
    const fn = routes[path] || routes["/home"];
    Promise.resolve(fn()).catch(e => {
      console.error(e);
      view.innerHTML = `<div class="page"><div class="empty">Cette page n'a pas pu être chargée (${esc(e.message || e)}).</div></div>`;
    });
  },
};

/* ── Événements globaux ──────────────────────────────────────────────────── */
window.addEventListener("scroll", () => { $("#topbar").classList.toggle("solid", window.scrollY > 30); }, { passive: true });
$("#profilebtn").onclick = e => { e.stopPropagation(); $("#profilemenu").hidden = !$("#profilemenu").hidden; };
document.addEventListener("click", e => {
  if (!e.target.closest("#profilemenu")) $("#profilemenu").hidden = true;
  if (!e.target.closest("#moremenu") && !e.target.closest("#morebtn")) $("#moremenu").hidden = true;
});
$("#morebtn").onclick = e => {
  const m = $("#moremenu"), r = e.currentTarget.getBoundingClientRect();
  m.style.left = Math.max(8, r.left - 10) + "px";
  m.hidden = !m.hidden;
};
$("#logoutbtn").onclick = () => App.logout();
let searchTimer = 0;
$("#searchform").onsubmit = e => { e.preventDefault(); const q = $("#searchinput").value.trim(); if (q) location.hash = "#/search?q=" + encodeURIComponent(q); };
$("#searchinput").oninput = () => {
  clearTimeout(searchTimer);
  const q = $("#searchinput").value.trim();
  if (q.length >= 2) searchTimer = setTimeout(() => { location.hash = "#/search?q=" + encodeURIComponent(q); }, 450);
};
document.addEventListener("keydown", e => {
  if (Player.open) return;
  if (e.key === "Escape" && Modal.isOpen) { Modal.close(); return; }
  if (e.key === "F11") { e.preventDefault(); Lite.window("toggle"); return; }
  if (e.target.matches("input,textarea,select")) return;
  if (e.key === "/") { e.preventDefault(); $("#searchinput").focus(); }
  else if (e.key === " " && $("#audio").src) { e.preventDefault(); Music.toggle(); }
});
window.addEventListener("cv:auth-expired", () => { Lite.setToken(""); App.user = null; App.loginScreen("Ta session a expiré — reconnecte-toi."); });
window.addEventListener("cv:progress-changed", () => {
  const p = (location.hash || "").split("?")[0];
  if (p === "#/home" || p === "" || p === "#/") pageHome($("#view"));
});

App.boot();
