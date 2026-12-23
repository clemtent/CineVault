(function () {
  "use strict";
  // Langue de l'interface (i18n.js) ; sans elle (pages de test), le français tel quel.
  const _tr = typeof window.tr === "function" ? window.tr
    : (text, vars) => String(text).replace(/\{(\w+)\}/g, (m, k) => vars && vars[k] != null ? String(vars[k]) : m);

  const parameters = { jam: "jam", list: "cvList", room: "cvRoom" };
  const filmParameter = "cvFilm";
  const invitationKeys = new Set([...Object.values(parameters), filmParameter]);

  function code(kind, text) {
    const value = String(text || "").trim();
    if (kind === "list") return /^[A-Za-z0-9_-]{1,64}$/.test(value) ? value : "";
    const normalized = value.replace(/\s+/g, "").toUpperCase();
    const length = kind === "jam" ? 6 : 8;
    return normalized.length === length && /^[A-Z0-9]+$/.test(normalized) ? normalized : "";
  }

  function from(kind, text, allowRaw = true) {
    const value = String(text || "").trim();
    const parameter = parameters[kind];
    if (!parameter || !value || value.length > 2048) return "";
    const raw = allowRaw ? code(kind, value) : "";
    if (raw) return raw;
    try {
      const url = new URL(value, location.origin);
      const native = url.protocol === "cinevault:" && url.hostname === "invite";
      if (url.protocol !== "http:" && url.protocol !== "https:" && !native) return "";
      if (native) return url.pathname === `/${kind}` ? code(kind, url.searchParams.get("code")) : "";
      const landing = /^\/invitation\/(jam|room|list)\/([^/]+)\/?$/.exec(url.pathname);
      if (landing) return landing[1] === kind ? code(kind, decodeURIComponent(landing[2])) : "";
      const query = url.searchParams.get(parameter);
      const fragment = new URLSearchParams(url.hash.replace(/^#\/?\??/, "")).get(parameter);
      return code(kind, query || fragment);
    } catch (_) { return ""; }
  }

  function current(kind) { return from(kind, location.href, false); }

  function clear(kind, expected) {
    if (!expected || current(kind) !== expected) return;
    const url = new URL(location.href);
    const parameter = parameters[kind];
    url.searchParams.delete(parameter);
    const fragments = new URLSearchParams(url.hash.replace(/^#\/?\??/, ""));
    if (fragments.has(parameter)) url.hash = "";
    if (url.pathname.startsWith(`/invitation/${kind}/`)) url.pathname = "/";
    history.replaceState(history.state, "", url);
  }

  function withoutInvitationFragment(hash) {
    const prefix = hash.match(/^#\/?\??/)?.[0] || "";
    const parts = hash.slice(prefix.length).split("&");
    const remaining = parts.filter(part => !invitationKeys.has(new URLSearchParams(part).keys().next().value));
    if (remaining.length === parts.length) return hash;
    return remaining.some(Boolean) ? prefix + remaining.join("&") : "";
  }

  function newInviteUrl() {
    const url = new URL(location.href);
    if (/^\/invitation\/(jam|room|list)\/[^/]+\/?$/.test(url.pathname)) url.pathname = "/";
    for (const key of invitationKeys) url.searchParams.delete(key);
    url.searchParams.delete("cvWeb");
    url.hash = withoutInvitationFragment(url.hash);
    return url;
  }

  function activate(url, kind) {
    history.replaceState(history.state, "", url);
    if (shareDialog?.open) shareDialog.close();
    window.dispatchEvent(new CustomEvent("cv:invitation-open", { detail: { kind } }));
    return true;
  }

  function openFromDesktop(kind, invitationCode) {
    if (!Object.hasOwn(parameters, kind) || typeof invitationCode !== "string") return false;
    const normalized = code(kind, invitationCode);
    if (!normalized) return false;
    const url = newInviteUrl();
    if (kind === "jam") {
      url.hash = "jam=" + encodeURIComponent(normalized);
    } else {
      url.searchParams.set(parameters[kind], normalized);
    }
    return activate(url, kind);
  }

  function filmReference(value) {
    const ref = typeof value === "string" || typeof value === "number" ? String(value) : "";
    return /^(?:[1-9][0-9]{0,9}|p[0-9a-f]{32})$/.test(ref) && ref.trim() === ref ? ref : "";
  }

  function currentFilm() {
    const ids = new URL(location.href).searchParams.getAll(filmParameter);
    return ids.length === 1 ? filmReference(ids[0]) : "";
  }

  function clearFilm(expected) {
    if (!expected || currentFilm() !== expected) return;
    const url = new URL(location.href);
    url.searchParams.delete(filmParameter);
    url.searchParams.delete("cvWeb");
    history.replaceState(history.state, "", url);
  }

  function openFilmFromDesktop(value) {
    const ref = filmReference(value);
    if (!ref) return false;
    const url = newInviteUrl();
    url.searchParams.set(filmParameter, ref);
    return activate(url, "film");
  }

  async function copy(input, value) {
    input.value = value;
    const opener = document.activeElement;
    try {
      if (navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(value);
        return true;
      }
    } catch (_) {}

    input.focus({ preventScroll: true });
    input.select();
    input.setSelectionRange(0, value.length);
    try {
      if (document.execCommand("copy")) {
        opener?.focus({ preventScroll: true });
        return true;
      }
    } catch (_) {}
    return false;
  }

  let shareDialog;
  async function shareDetails(subject, opener, loadLinks) {
    if (shareDialog?.open) return;
    const dialog = document.createElement("dialog");
    dialog.className = "cv-video-social cv-video-social--share";
    dialog.setAttribute("aria-labelledby", "cv-share-details-title");
    dialog.innerHTML = `<header class="cv-video-social__header"><h2 id="cv-share-details-title">${_tr("Partager {subject}", { subject: _tr(subject) })}</h2>
      <button type="button" class="cv-btn cv-btn--ghost cv-share-details__close" aria-label="${_tr("Fermer")}">✕</button></header>
      <div class="cv-video-social__body" data-share-options aria-busy="true">${_tr("Chargement des liens…")}</div>
      <p class="cv-video-social__status" role="status"></p>`;
    shareDialog = dialog;
    dialog.querySelector("header button").onclick = () => dialog.close();
    dialog.addEventListener("close", () => {
      dialog.remove();
      if (shareDialog === dialog) shareDialog = null;
      if (opener?.isConnected) opener.focus({ preventScroll: true });
    }, { once: true });
    document.body.append(dialog);
    dialog.showModal();
    const entries = await loadLinks().catch(() => []);
    if (!dialog.open) return;
    const body = dialog.querySelector("[data-share-options]");
    const status = dialog.querySelector('[role="status"]');
    body.replaceChildren();
    body.setAttribute("aria-busy", "false");
    for (const [label, value] of entries) {
      if (!value) continue;
      const row = document.createElement("div");
      row.className = "cv-share-details__option";
      const field = document.createElement("label");
      field.textContent = _tr(label === "lien" ? "Lien CinéVault" : label[0].toUpperCase() + label.slice(1));
      const input = document.createElement("input");
      input.id = `cv-share-link-${body.childElementCount}`;
      input.readOnly = true;
      input.spellcheck = false;
      input.inputMode = "url";
      input.value = value;
      input.title = value;
      input.dir = "ltr";
      field.htmlFor = input.id;
      const button = document.createElement("button");
      button.type = "button";
      button.className = body.childElementCount ? "cv-btn cv-btn--secondary" : "cv-btn cv-btn--primary";
      button.textContent = _tr("Copier le {label}", { label: _tr(label) });
      button.onclick = async () => {
        const copied = await copy(input, value);
        if (!dialog.open) return;
        if (copied) input.scrollLeft = 0;
        status.textContent = copied ? _tr("Le {label} a été copié.", { label: _tr(label) }) : _tr("Copie le lien sélectionné.");
      };
      row.append(field, button, input);
      body.append(row);
    }
    if (!body.childElementCount) status.textContent = _tr("Aucun lien de partage disponible.");
  }

  function shareMovie(movie, opener) {
    return shareDetails("le film", opener, async () => {
      const id = filmReference(movie?.tmdb_id);
      const imdb = /^tt[0-9]+$/.test(movie?.imdb_id || "") ? `https://www.imdb.com/title/${movie.imdb_id}` : "";
      let links;
      try {
        if (id) links = await API.get(`/api/movie/${id}/share`);
        else if (movie?.file_path) links = await API.post("/api/movies/share", { path: movie.file_path });
      } catch (_) {}
      if (links?.web_url) return [["lien", links.web_url], ["lien Windows", links.windows_url]];
      return [imdb ? ["lien IMDb", imdb] : ["lien TMDB", id && `https://www.themoviedb.org/movie/${id}`]];
    });
  }

  function seriesTmdbId(series) {
    const id = filmReference(series?.tmdb_id);
    return id && !id.startsWith("p") ? id : "";
  }

  function localSeriesReference(key) {
    // FNV-1a 64 bits. Stable aussi en HTTP. Le catalogue du compte décide des accès.
    let hash = 0xcbf29ce484222325n;
    for (const byte of new TextEncoder().encode(key))
      hash = BigInt.asUintN(64, (hash ^ BigInt(byte)) * 0x100000001b3n);
    return "local-" + hash.toString(16).padStart(16, "0");
  }

  function seriesReference(series, catalog) {
    const id = seriesTmdbId(series);
    const ambiguous = id && catalog.filter(item => seriesTmdbId(item) === id).length > 1;
    return id && !ambiguous ? "tmdb-" + id : localSeriesReference(series.show_key);
  }

  function seriesSlug(name) {
    return (typeof name === "string" ? name : "").normalize("NFKD").replace(/\p{M}/gu, "")
      .toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "")
      .slice(0, 64).replace(/-$/, "") || "serie";
  }

  function resolveSeriesRoute(route, catalog) {
    // Les anciens liens encodaient toujours les barres obliques de la clé.
    const match = /^(tmdb-[1-9][0-9]{0,9}|local-[0-9a-f]{16})\/[a-z0-9-]{1,64}$/.exec(route);
    if (!match) return null;
    const reference = match[1];
    const matches = (catalog || []).filter(series => typeof series.show_key === "string" && series.show_key &&
      (reference.startsWith("local-") ? localSeriesReference(series.show_key) : "tmdb-" + seriesTmdbId(series)) === reference);
    return matches.length === 1 ? matches[0].show_key : "";
  }

  async function seriesShareOrigin() {
    const current = new URL(location.origin);
    try {
      const { public_url } = await API.get("/api/server/addresses");
      const address = new URL(public_url);
      if (address.username || address.password) return current.origin;
      const currentHasHttpsDomain = current.protocol === "https:" && current.hostname.includes(".") &&
        !/^[\d.]+$/.test(current.hostname) &&
        !current.hostname.endsWith(".localhost");
      if (address.protocol === "https:" || (address.protocol === "http:" && !currentHasHttpsDomain))
        return address.origin;
    } catch (_) {}
    return current.origin;
  }

  function shareSeries(series, opener, catalog = []) {
    return shareDetails("la série", opener, async () => {
      const entries = [];
      if (typeof series?.show_key === "string" && series.show_key) {
        const origin = await seriesShareOrigin();
        const url = new URL("/", origin);
        url.hash = "#/serie/" + seriesReference(series, catalog) + "/" + seriesSlug(series.name);
        entries.push(["lien", url.href]);
      }
      const id = seriesTmdbId(series);
      if (id) entries.push(["lien TMDB", `https://www.themoviedb.org/tv/${id}`]);
      return entries;
    });
  }

  window.CvInvitations = { from, current, clear, copy, openFromDesktop, openFilmFromDesktop, currentFilm, clearFilm, shareMovie, shareSeries, resolveSeriesRoute };
}());
