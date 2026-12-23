/* TV directory: short-lived availability, curated order and bounded failure hints.
   A browser failure never becomes a permanent or shared blacklist. */
(function (global) {
  "use strict";
  const TTL = 45000, QUIET = 180000, TIMEOUT = 12000;
  const EMPTY = () => ({ channels: [], official: [], requested: [], summary: {}, legacy: false, loadedAt: 0 });
  let state = EMPTY(), account = "", request = null, sequence = 0, catalogRefresh = null;
  const failures = new Map(), revisionAttempts = new Set();
  const norm = value => String(value || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^a-z0-9]/g, "");
  const aliasKey = value => norm(String(value || "").replace(/\b(?:UHD|FHD|HD|SD|4K|\d{3,4}p(?:\d{2})?)\b/gi, ""));
  function identity() {
    try { return String((typeof Auth !== "undefined" && Auth.user && Auth.user.id) || localStorage.getItem("cv_token") || "local"); }
    catch (_) { return "local"; }
  }
  function selectAccount() {
    const next = identity();
    if (next !== account) { account = next; state = EMPTY(); request = null; sequence++; }
    return next;
  }
  function rank(ch) { const n = Number(ch && ch.rank); return ch && ch.rank != null && Number.isFinite(n) ? n : 10000; }
  function sort(channels) { return [...channels].sort((a, b) => rank(a) - rank(b) || String(a.name || "").localeCompare(String(b.name || ""), "fr")); }
  function country(ch) { return String(ch.group || ch.country || "Autres"); }
  const countryNames = ["canada", "france", "etatsunis", "belgique", "suisse"];
  function countryRank(value) {
    let name = norm(value);
    if (/^(canada|ca|quebec)$/.test(name)) name = "canada";
    if (/^(usa|us|unitedstates|etatsunis|unitedstatesofamerica)$/.test(name)) name = "etatsunis";
    if (/^(belgium|be)$/.test(name)) name = "belgique";
    if (/^(switzerland|ch)$/.test(name)) name = "suisse";
    const i = countryNames.indexOf(name); return i < 0 ? 100 : i;
  }
  function compareCountries(a, b) { return countryRank(a) - countryRank(b) || String(a).localeCompare(String(b), "fr"); }
  function safeUrl(value) {
    try { const u = new URL(String(value)); return /^https?:$/.test(u.protocol) && !u.username && !u.password ? u.href : ""; }
    catch (_) { return ""; }
  }
  function health(ch) { return String(ch.health && typeof ch.health === "object" ? ch.health.status : ch.health || "").toLowerCase(); }
  function checked(ch) {
    const value = ch.last_checked || (ch.health && ch.health.checked_at) || 0;
    if (typeof value === "number") return value < 1e12 ? value * 1000 : value;
    return Date.parse(value) || 0;
  }
  function available(ch, legacy) {
    if (!ch || ch.id == null || !ch.name) return false;
    const h = health(ch);
    if (/^(down|failed|unavailable|offline|error|blocked|dead|checking|pending)$/.test(h)) return false;
    if (ch.available === false || ch.playable === false) return false;
    return legacy || !h || /^(healthy|degraded|ok|up|available|online|reachable)$/.test(h);
  }
  function unique(items) {
    const ids = new Set();
    return (Array.isArray(items) ? items : []).filter(ch => {
      if (!ch || ch.id == null || ids.has(String(ch.id))) return false;
      ids.add(String(ch.id)); return true;
    });
  }
  function official(items) {
    return sort(unique(items).map(ch => ({ ...ch, official_url: safeUrl(ch.official_url),
      access_label: ch.access_label || tr(({ direct: "Gratuit", free: "Gratuit", account: "Compte gratuit", free_account: "Compte gratuit", subscription: "Abonnement requis", official_site: "Site officiel" }[ch.access]) || "Selon la plateforme") }))
      .filter(ch => ch.official_url && ch.name));
  }
  function visible() {
    const blocked = failures.get(account), now = Date.now();
    return state.channels.filter(ch => {
      const item = blocked && blocked.get(String(ch.id));
      if (!item) return true;
      if (item.until <= now || (!state.legacy && checked(ch) > item.at && /^(healthy|ok|up|available|online|reachable)$/.test(health(ch)))) {
        blocked.delete(String(ch.id)); return true;
      }
      return false;
    });
  }
  function requestedList(raw) {
    return unique(Array.isArray(raw) ? raw : raw && raw.channels).slice(0, 200).map(ch => ({
      id: String(ch.id).slice(0, 120), name: String(ch.name).slice(0, 180),
      status: String(ch.status || "").slice(0, 80),
      section: /^(subscription|archive)$/.test(ch.section) ? ch.section : "verify",
      label: String(ch.label || tr("Accès à vérifier")).slice(0, 120),
      aliases: Array.isArray(ch.aliases) ? ch.aliases.slice(0, 12).map(name => String(name).slice(0, 180)) : [],
      ...(ch.catalog_id ? { catalog_id: String(ch.catalog_id).slice(0, 120) } : {})
    }));
  }
  function restrictRequested(data, requested) {
    // A working third-party stream is not evidence of free access to a paid,
    // historical or official-player-only channel in the user's list.
    const excluded = new Map();
    requested.filter(ch => ch.status !== "free_direct").forEach(ch => {
      [ch.id, ch.catalog_id, ch.name, ...ch.aliases].filter(Boolean).forEach(name => excluded.set(aliasKey(name), ch));
    });
    const requestFor = ch => [ch.id, ch.catalog_id, ch.name].filter(Boolean).map(name => excluded.get(aliasKey(name))).find(Boolean);
    return { ...data, channels: unique(data.channels).filter(ch =>
      !requestFor(ch)), official: unique(data.official).map(ch => {
        const entry = requestFor(ch);
        if (entry && entry.section === "archive") return null;
        return entry && entry.section === "subscription" ? { ...ch, access: "subscription", access_label: entry.label } : ch;
      }).filter(Boolean) };
  }
  function get() {
    selectAccount();
    const channels = visible(), sites = [...state.official];
    const requested = state.requested.map(ch => {
      const direct = ch.section === "verify" && ch.status === "free_direct" && channels.find(c =>
        String(c.catalog_id || c.id) === String(ch.catalog_id || ch.id));
      const site = ch.section === "verify" && sites.find(c => String(c.id) === String(ch.catalog_id || ch.id) && c.access !== "subscription");
      return { ...ch, country: "Canada", availability: direct ? "direct" : site ? "official" : "listed",
        ...(direct || site ? { target_id: String((direct || site).id) } : {}),
        ...(!direct && ch.status === "free_direct" ? { label: tr("Direct momentanément indisponible") } : {}) };
    });
    const namesFor = (ch, kind) => requested.filter(row => row.availability === kind && row.target_id === String(ch.id))
      .flatMap(row => [row.name, ...row.aliases]);
    return { ...state, requested,
      channels: channels.map(ch => ({ ...ch, requested_names: namesFor(ch, "direct") })),
      official: sites.map(ch => ({ ...ch, requested_names: namesFor(ch, "official") })) };
  }
  function notify() { try { global.dispatchEvent(new CustomEvent("cv:livetv-change")); } catch (_) {} }
  async function json(path, body) {
    const controller = new AbortController(), timer = setTimeout(() => controller.abort(), TIMEOUT);
    try {
      const headers = typeof API !== "undefined" && API._headers ? API._headers() : {};
      const response = await fetch((typeof API !== "undefined" ? API.BASE || "" : "") + path, {
        method: body === undefined ? "GET" : "POST", headers, signal: controller.signal,
        ...(/^\/static\/data\/livetv-(curated|requested)\.json$/.test(path) ? { cache: "no-store" } : {}),
        ...(body === undefined ? {} : { body: JSON.stringify(body) })
      });
      if (!response.ok) { const error = new Error("TV " + response.status); error.status = response.status; throw error; }
      return await response.json();
    } finally { clearTimeout(timer); }
  }
  function mergeCurated(data, registry) {
    const curated = unique(registry && registry.channels), ids = new Map(), aliases = new Map(), embedded = new Set();
    curated.forEach(ch => {
      ids.set(String(ch.id), ch);
      [ch.name, ...(Array.isArray(ch.aliases) ? ch.aliases : [])].filter(Boolean).forEach(name => aliases.set(aliasKey(name), ch));
    });
    const knownFor = ch => ids.get(String(ch.id)) || aliases.get(aliasKey(ch.name));
    const merge = (ch, known) => known ? { ...ch, ...known, id: ch.id, catalog_id: known.id,
      group: ch.group || known.country, country: known.country || ch.country,
      // un logo vide dans la liste publiée n'efface pas celui du serveur ; langue = serveur
      logo: known.logo || ch.logo || "", language: ch.language || known.language || "",
      health: ch.health, last_checked: ch.last_checked, available: ch.available, playable: ch.playable,
      stream_url: ch.stream_url, curated: true } : ch;
    const channels = unique(data.channels).map(ch => {
      const known = knownFor(ch);
      if (known && known.access !== "direct") return null;
      if (available(ch, !!data.legacy)) { embedded.add(String(ch.id)); if (known) embedded.add(String(known.id)); }
      return merge(ch, known);
    }).filter(Boolean);
    const sites = unique(data.official).map(ch => {
      const known = knownFor(ch); return { ...ch, ...(known || {}), id: known ? known.id : ch.id };
    });
    curated.forEach(ch => { if (!embedded.has(String(ch.id))) sites.push(ch); });
    return { ...data, channels, official: sites.filter(ch => !embedded.has(String(ch.id))) };
  }
  async function legacyDirectory() {
    // A rejected login never enters this path: only the missing-route 404 does.
    const raw = await json("/api/livetv/channels");
    if (!Array.isArray(raw)) throw new Error(tr("TV indisponible"));
    return { channels: raw, official: [], summary: {}, legacy: true };
  }
  function refreshPublishedRevision(registry, owner) {
    if (!registry || typeof Auth === "undefined" || !Auth.isAdmin) return;
    const revision = String(registry.revision || registry.version || "").slice(0, 80);
    if (!revision) return;
    // The session key carries no bearer token, even if identity() had to use one.
    let hash = 2166136261;
    for (const c of owner) hash = Math.imul(hash ^ c.charCodeAt(0), 16777619);
    const key = "cv_livetv_catalog_revision_" + (hash >>> 0).toString(16), attempt = key + ":" + revision;
    if (revisionAttempts.has(attempt)) return;
    try { if (global.sessionStorage && sessionStorage.getItem(key) === revision) return; } catch (_) {}
    revisionAttempts.add(attempt);
    try { if (global.sessionStorage) sessionStorage.setItem(key, revision); } catch (_) {}
    // One best-effort refresh per account/revision/session. Errors leave the current
    // healthy list visible; the explicit Actualiser button remains available.
    setTimeout(() => { if (owner === identity() && Auth.isAdmin) refreshCatalog().catch(() => {}); }, 0);
  }
  function load(force) {
    const owner = selectAccount();
    if (request) return request;
    if (!force && state.loadedAt && Date.now() - state.loadedAt < TTL) return Promise.resolve(get());
    const seq = ++sequence;
    const pending = (async () => {
      let data;
      // Published metadata updates ranks/official embeds even while the running server
      // still has an older in-memory curated catalog. It never grants stream health.
      const directory = json("/api/livetv/directory");
      const registry = json("/static/data/livetv-curated.json").catch(() => null);
      const requested = json("/static/data/livetv-requested.json").catch(() => null);
      try { data = await directory; }
      catch (error) { if (error.status !== 404) throw error; data = await legacyDirectory(); }
      if (!data || typeof data !== "object") throw new Error(tr("Réponse TV invalide"));
      const published = await registry;
      data = mergeCurated(data, published);
      const names = requestedList(await requested || state.requested);
      data = restrictRequested(data, names);
      if (seq !== sequence || owner !== identity()) return get();
      const legacy = !!data.legacy;
      state = { channels: sort(unique(data.channels).filter(ch => available(ch, legacy))),
        official: official(data.official), requested: names, summary: data.summary || {}, legacy, loadedAt: Date.now() };
      notify(); refreshPublishedRevision(published, owner); return get();
    })();
    request = pending;
    pending.finally(() => { if (request === pending) request = null; }).catch(() => {});
    return pending;
  }
  function refreshCatalog() {
    const owner = selectAccount();
    if (typeof Auth === "undefined" || !Auth.isAdmin) return load(true);
    if (catalogRefresh && catalogRefresh.owner === owner) return catalogRefresh.promise;
    const pending = (async () => { await json("/api/livetv/refresh", {}); return load(true); })();
    const entry = { owner, promise: pending }; catalogRefresh = entry;
    pending.finally(() => { if (catalogRefresh === entry) catalogRefresh = null; }).catch(() => {});
    return pending;
  }
  function networkFailure(detail) {
    if (!detail || (typeof navigator !== "undefined" && navigator.onLine === false)) return false;
    const reason = String(detail.reason || "") + " " + String(detail.status || "");
    if (/media|codec|decode|bufferappend|bufferfull|interrupted|offline/i.test(reason)) return false;
    return /network|(?:manifest|level|frag|key)(?:load|empty)|timeout|http|forbidden|missing|\b(403|404|410|5\d\d)\b/i.test(reason);
  }
  async function report(id, detail) {
    selectAccount();
    if (id == null || !networkFailure(detail)) return false;
    let blocked = failures.get(account); if (!blocked) { blocked = new Map(); failures.set(account, blocked); }
    const now = Date.now(), old = blocked.get(String(id));
    if (old && now - old.at < 15000) return false;
    blocked.set(String(id), { at: now, until: now + QUIET }); notify();
    try { await json("/api/livetv/report/" + encodeURIComponent(id), { reason: String(detail.reason || detail.status || "network").slice(0, 160), kind: "network" }); }
    catch (_) { /* Old server or network: bounded quarantine stays on this account/device only. */ }
    return true;
  }
  global.CvLiveTvDirectory = { load, get, refreshCatalog, report, sort, country, compareCountries, rank, safeUrl, networkFailure, TTL };
})(window);
