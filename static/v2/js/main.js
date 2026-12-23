// Point d'entrée : connexion, coque (barre latérale + barre du haut) et routes.
import { api, AuthError, setToken, token, invalidate } from "./api.js";
import { h, icon, toast } from "./ui.js";
import { homeView, libraryView, searchView, listView } from "./views.js";
import { movieView, showView } from "./detail.js";
import { settingsView } from "./settings.js";
import { openPlayer } from "./player.js";

const app = document.getElementById("app");
let state = { user: null, libraries: new Set(), shell: null, main: null, lastPage: "#/", player: null };

const ROUTES = {
  "": homeView,
  films: (r, c) => libraryView(r, c, "movies"),
  series: (r, c) => libraryView(r, c, "series"),
  liste: listView,
  recherche: searchView,
  film: movieView,
  serie: showView,
  reglages: settingsView,
};
const TITLES = { "": "Accueil", films: "Films", series: "Séries", liste: "Ma liste", recherche: "Recherche", reglages: "Réglages" };

function parseHash() {
  const raw = location.hash.replace(/^#\/?/, "");
  const [path, query = ""] = raw.split("?");
  return { name: path.split("/")[0], params: new URLSearchParams(query) };
}

// ── Connexion ───────────────────────────────────────────────────────────────
function loginScreen(message = "") {
  state.shell = null;
  const err = h("div", { class: "err", role: "alert" }, message);
  const user = h("input", { name: "username", autocomplete: "username", required: true, autofocus: true });
  const pass = h("input", { name: "password", type: "password", autocomplete: "current-password", required: true });
  const submit = h("button", { class: "btn primary", type: "submit" }, "Se connecter");
  const form = h("form", {},
    h("div", { class: "brand" }, h("img", { src: "/static/cinevault-mark.png", alt: "" }), h("span", {}, "Ciné", h("b", {}, "Vault"))),
    h("label", {}, "Nom d'utilisateur", user), h("label", {}, "Mot de passe", pass), err, submit);
  form.addEventListener("submit", async (e) => {
    e.preventDefault();
    submit.disabled = true; err.textContent = "";
    try {
      const r = await api.login(user.value.trim(), pass.value);
      if (!r || !r.token) throw new Error("Identifiants refusés.");
      setToken(r.token);
      await boot();
    } catch (ex) {
      err.textContent = ex instanceof AuthError || /401|403|invalid|incorrect/i.test(ex.message) ? "Nom d'utilisateur ou mot de passe incorrect." : (ex.message || "Connexion impossible.");
      submit.disabled = false;
    }
  });
  app.replaceChildren(h("main", { class: "login" }, form));
  document.title = "Connexion · CinéVault";
}

async function logout() {
  await api.logout();
  setToken("");
  invalidate("");
  loginScreen();
}

// ── Coque ───────────────────────────────────────────────────────────────────
function navLink(href, label, ic, extra = {}) {
  return h("a", { class: `nav-link ${extra.cls || ""}`.trim(), href, "data-route": extra.route ?? href.replace(/^#\/?/, "").split("?")[0] }, icon(ic), h("span", {}, label));
}

function buildShell() {
  const libs = state.libraries;
  const search = h("input", { type: "search", placeholder: "Rechercher un film, une série…", "aria-label": "Rechercher", enterkeyhint: "search" });
  let searchTimer = 0;
  search.addEventListener("input", () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => {
      const v = search.value.trim();
      if (v) location.hash = `#/recherche?q=${encodeURIComponent(v)}`;
    }, 280);
  });
  search.addEventListener("keydown", (e) => { if (e.key === "Escape") { search.value = ""; search.blur(); } });

  const initials = (state.user.display_name || state.user.username || "?").trim().charAt(0).toUpperCase();
  const menu = h("div", { class: "menu", hidden: true, role: "menu" },
    h("div", { class: "who" }, h("b", {}, state.user.display_name || state.user.username), h("small", {}, state.user.username)),
    h("a", { href: "#/reglages", role: "menuitem" }, icon("gear"), "Réglages"),
    h("a", { href: "/", role: "menuitem" }, icon("classic"), "Ancienne interface"),
    h("button", { role: "menuitem", onclick: () => logout() }, icon("logout"), "Déconnexion"));
  const avatarBtn = h("button", { class: "icon-btn", "aria-label": "Menu du compte", "aria-haspopup": "menu", "aria-expanded": "false" },
    h("span", { class: "avatar", style: { background: state.user.avatar_color || "" } }, initials));
  avatarBtn.addEventListener("click", (e) => {
    e.stopPropagation();
    menu.hidden = !menu.hidden;
    avatarBtn.setAttribute("aria-expanded", menu.hidden ? "false" : "true");
  });
  document.addEventListener("click", (e) => { if (!menu.hidden && !menu.contains(e.target)) { menu.hidden = true; avatarBtn.setAttribute("aria-expanded", "false"); } });

  const side = h("nav", { class: "side", "aria-label": "Navigation" },
    h("a", { class: "brand", href: "#/" }, h("img", { src: "/static/cinevault-mark.png", alt: "" }), h("span", {}, "Ciné", h("b", {}, "Vault"))),
    navLink("#/", "Accueil", "home", { route: "" }),
    h("div", { class: "side-label" }, "Bibliothèques"),
    libs.has("movies") ? navLink("#/films", "Films", "film") : null,
    libs.has("series") ? navLink("#/series", "Séries", "tv") : null,
    navLink("#/liste", "Ma liste", "heart"),
    navLink("#/recherche", "Recherche", "search", { cls: "secondary" }),
    h("div", { class: "side-label" }, "Plus"),
    navLink("#/reglages?onglet=plus", "CinéVault Plus", "spark", { cls: "secondary", route: "plus" }),
    navLink("#/reglages", "Réglages", "gear"),
    h("div", { class: "side-foot" }, "Nouvelle interface · aperçu"));
  const main = h("main", { class: "main", id: "main", tabindex: "-1" });
  const top = h("header", { class: "top" },
    h("label", { class: "search" }, icon("search"), search),
    h("div", { class: "top-actions" }, avatarBtn), menu);
  state.shell = h("div", { class: "shell" }, side, top, main);
  state.main = main;
  state.search = search;
  app.replaceChildren(state.shell);
}

function markActive(name, params) {
  const route = name === "reglages" && params.get("onglet") === "plus" ? "plus" : name;
  state.shell.querySelectorAll(".nav-link[data-route]").forEach((a) => {
    const on = a.dataset.route === route;
    a.classList.toggle("active", on);
    if (on) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
  });
}

// ── Routeur ─────────────────────────────────────────────────────────────────
let renderSeq = 0;
async function route() {
  if (!state.shell) return;
  const { name, params } = parseHash();
  if (name === "lecture") {
    if (state.player) return;
    state.player = openPlayer({
      params,
      onClose: () => { state.player = null; invalidate("home"); history.length > 1 ? history.back() : (location.hash = state.lastPage); },
    });
    return;
  }
  if (state.player) { const p = state.player; state.player = null; p.close(); }
  const view = ROUTES[name] ? ROUTES[name] : null;
  state.lastPage = location.hash || "#/";
  if (name !== "recherche" && state.search) state.search.value = "";
  else if (state.search && document.activeElement !== state.search) state.search.value = params.get("q") || "";
  markActive(name, params);
  const seq = ++renderSeq;
  const page = h("div", { class: "page" });
  state.main.replaceChildren(page);
  state.main.scrollTop = 0;
  document.title = TITLES[name] ? `${TITLES[name]} · CinéVault` : "CinéVault";
  if (!view) { page.append(h("div", { class: "empty" }, "Cette page n'existe pas."), h("a", { class: "btn", href: "#/" }, "Accueil")); return; }
  const ctx = {
    params, user: state.user, libraries: state.libraries, logout,
    setTitle: (t) => { if (seq === renderSeq) document.title = `${t} · CinéVault`; },
    reload: () => route(),
  };
  try {
    await view(page, ctx);
  } catch (e) {
    if (seq !== renderSeq) return;
    if (e instanceof AuthError) { setToken(""); loginScreen("Ta session a expiré. Reconnecte-toi."); return; }
    page.replaceChildren(h("div", { class: "empty" }, e.status === 403 ? "Tu n'as pas accès à cette bibliothèque." : "Impossible de charger cette page."),
      h("div", { style: { textAlign: "center" } }, h("button", { class: "btn", onclick: () => route() }, "Réessayer")));
  }
}

async function boot() {
  if (!token()) { loginScreen(); return; }
  try {
    const me = await api.me();
    const user = me.user || me;
    if (!user || !user.username) throw new AuthError("auth");
    state.user = user;
    // La bibliothèque privée (« other ») n'apparaît jamais dans cette interface : ni
    // menu, ni accueil, ni recherche, ni « Reprendre ».
    state.libraries = new Set((me.libraries || user.libraries || ["movies", "series"]).filter((l) => l !== "other"));
  } catch (e) {
    if (e instanceof AuthError) { setToken(""); loginScreen(); return; }
    app.replaceChildren(h("div", { class: "login" }, h("div", { class: "empty" }, "Le serveur ne répond pas.", h("br"), h("button", { class: "btn", style: { marginTop: "14px" }, onclick: () => boot() }, "Réessayer"))));
    return;
  }
  buildShell();
  route();
}

window.addEventListener("hashchange", route);
window.addEventListener("keydown", (e) => {
  if (e.key === "/" && state.search && !state.player && document.activeElement?.tagName !== "INPUT") { e.preventDefault(); state.search.focus(); }
});
boot().catch(() => toast("Erreur au démarrage."));
