(() => {
  "use strict";
  let index = new Map(), owner = "", revision = 0, refreshed = 0, pending = null;
  const session = () => localStorage.getItem("cv_token") || "";
  // Fin des aria-label posés par app.js (« …, déjà demandé ») : en anglais, mêmes
  // suffixes traduits (tr) ; en français, l'expression d'origine.
  const reEsc = s => String(s).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const ASKED = tr("déjà demandé"), ASK = tr("absent de la bibliothèque, à demander");
  const SUFFIX = window.cvI18n?.isEn
    ? new RegExp(", (?:" + [ASKED, ASK, tr("absent de ta bibliothèque, demander")].map(reEsc).join("|") + ")$", "i")
    : /, absent de (?:ta|la) bibliothèque, (?:à )?demander$|, déjà demandé$/i;
  const key = (id, type, season = 0, episode = 0) => [type === "tv" ? "tv" : "movie", Number(id) || 0, Number(season) || 0, Number(episode) || 0].join("/");
  function match(scope) {
    const [type, id, season] = scope.split("/");
    const exact = index.get(scope);
    if (exact) return exact;
    for (const broader of [key(id, type, season, 0), key(id, type)]) {
      const parent = index.get(broader);
      if (parent && parent !== "added") return parent;
    }
    return null;
  }
  function paint(root = document) {
    root.querySelectorAll("[data-rq-scope]").forEach(node => {
      const requested = !!match(node.dataset.rqScope);
      const label = requested ? tr("Déjà demandé") : node.dataset.rqFallback;
      if (node.textContent !== label) node.textContent = label;
      const button = node.hasAttribute("data-rq-action") && node.closest("button");
      if (button && !button.hasAttribute("aria-busy")) {
        button.disabled = requested;
        button.classList.toggle("rq-asked", requested);
        if (button.hasAttribute("data-mylist")) button.hidden = requested;
        if (requested) button.removeAttribute("aria-label");
      }
      const named = node.closest("[aria-label]");
      if (named && named !== button) {
        const aria = named.getAttribute("aria-label");
        const corrected = aria.replace(SUFFIX, requested ? ", " + ASKED : ", " + ASK);
        if (aria !== corrected) named.setAttribute("aria-label", corrected);
      }
    });
    root.querySelectorAll(".rq-card[data-rqd-tmdb]:not(.rq-card-inlib)").forEach(card => {
      const state = match(key(card.dataset.rqdTmdb, card.dataset.rqdType));
      let badge = card.querySelector(".rq-status-badge");
      if (!state) { badge?.remove(); return; }
      const detail = typeof RQ_STATUS === "undefined" ? null : RQ_STATUS[state];
      if (!detail) return;
      if (!badge) {
        badge = document.createElement("span");
        card.querySelector(".rq-card-poster")?.append(badge);
      }
      badge.className = "cv-badge rq-status-badge " + detail.cls;
      if (badge.textContent !== detail.label) badge.textContent = detail.label;
    });
  }
  function reset() {
    owner = session(); index = new Map(); pending = null; refreshed = 0; revision++;
    paint();
  }
  function status(id, type, season = 0, episode = 0) {
    return owner === session() && match(key(id, type, season, episode)) || null;
  }
  function label(id, type, fallback = "Demander", season = 0, episode = 0, action = false) {
    const safe = String(tr(fallback)).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'})[c]);
    return '<span data-rq-scope="' + key(id, type, season, episode) + '" data-rq-fallback="' + safe + '"' + (action ? ' data-rq-action' : '') + '>' +
      (status(id, type, season, episode) ? tr("Déjà demandé") : safe) + '</span>';
  }
  function replace(rows) {
    if (!Array.isArray(rows)) return;
    if (owner !== session()) reset();
    revision++;
    const next = new Map(rows.filter(row => row.tmdb_id > 0).map(row => [key(row.tmdb_id, row.media_type, row.season, row.episode), row.status]));
    refreshed = Date.now();
    if (next.size === index.size && Array.from(next).every(([id, state]) => index.get(id) === state)) return;
    index = next;
    paint();
  }
  async function refresh(force = false) {
    if (owner !== session()) reset();
    if (!owner || (!force && Date.now() - refreshed < 25000)) return;
    if (pending) return pending;
    const start = revision, who = owner;
    const request = API.get("/api/requests/status").then(data => {
      if (who === session() && start === revision) replace(data.requests);
    }).catch(() => {}).finally(() => { if (pending === request) pending = null; });
    pending = request;
    return request;
  }
  function record(row) {
    if (!row || !session()) return;
    if (owner !== session()) reset();
    revision++;
    if (row.tmdb_id > 0) index.set(key(row.tmdb_id, row.media_type, row.season, row.episode), row.status || "pending");
    paint();
  }
  document.addEventListener("cv:auth-changed", () => { if (owner !== session()) reset(); });
  document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
  window.addEventListener("focus", () => refresh());
  setInterval(() => { if (!document.hidden && document.querySelector("[data-rq-scope]")) refresh(); }, 30000);
  window.CvHouseholdRequests = { status, label, refresh, replace, record, paint };
})();
