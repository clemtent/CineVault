/* Top 10 commun aux trois accueils : tendances TMDB, figées pour la semaine.
   Le cache ne contient que des métadonnées publiques ; la disponibilité est
   recalculée depuis le catalogue du compte à chaque actualisation. */
(function () {
  "use strict";
  const KEY = "cv_weekly_top10_v1", RETRY = 5 * 60 * 1000;
  const rows = new Set();
  let snapshot = null, pending = null, retryAt = 0, timer = 0, failed = false;

  function weekKey(date = new Date()) {
    const monday = new Date(date);
    monday.setHours(0, 0, 0, 0);
    monday.setDate(monday.getDate() - (monday.getDay() + 6) % 7);
    return [monday.getFullYear(), String(monday.getMonth() + 1).padStart(2, "0"), String(monday.getDate()).padStart(2, "0")].join("-");
  }

  function clean(list) {
    const ids = new Set();
    return (Array.isArray(list) ? list : []).filter(item => item && Number.isSafeInteger(+item.tmdb_id) && +item.tmdb_id > 0)
      .sort((a, b) => (+a.rank || 999) - (+b.rank || 999))
      .filter(item => !ids.has(+item.tmdb_id) && ids.add(+item.tmdb_id)).slice(0, 10)
      .map((item, i) => ({ rank: i + 1, tmdb_id: +item.tmdb_id,
        title: String(item.title || item.name || "").slice(0, 300), year: String(item.year || "").slice(0, 4),
        poster_path: String(item.poster_path || ""), backdrop_path: String(item.backdrop_path || ""),
        overview: String(item.overview || "").slice(0, 3000), vote_average: +item.vote_average || 0 }));
  }

  try {
    const saved = JSON.parse(localStorage.getItem(KEY) || "null");
    if (saved && /^\d{4}-\d{2}-\d{2}$/.test(saved.week) && saved.week <= weekKey()) {
      const movies = clean(saved.movies), shows = clean(saved.shows);
      if (movies.length === 10 && shows.length === 10) snapshot = { week: saved.week, movies, shows };
    }
  } catch (_) {}

  function items(kind) {
    if (!snapshot) return [];
    const show = kind === "show", app = window.App || {};
    const catalog = new Map();
    (show ? app.series || [] : app.movies || []).forEach(item => {
      if (!item || item.missing || (show ? !item.show_key || _isPseudoShow(item.show_key) : !item.file_path)) return;
      if (!catalog.has(+item.tmdb_id)) catalog.set(+item.tmdb_id, item);
    });
    return (show ? snapshot.shows : snapshot.movies).map(item => {
      const own = catalog.get(item.tmdb_id);
      if (!own) return { ...item, media_type: show ? "tv" : "movie", in_library: false, __rowType: "request" };
      return { ...item, ...own, rank: item.rank, in_library: true, __rowType: show ? "show" : "movie",
        poster_path: item.poster_path || own.poster_path, backdrop_path: item.backdrop_path || own.backdrop_path,
        ...(show ? { name: own.name || item.title, first_air_date: own.first_air_date || item.year } : {}) };
    });
  }

  function makeRow(kind) {
    const list = items(kind), current = snapshot && snapshot.week === weekKey();
    const sub = snapshot
      ? (current ? tr("Tendances TMDB de la semaine · disponibles ou à demander")
        : tr("Dernier classement disponible · semaine du {date} · disponibles ou à demander", {date: cvI18n.isEn
          ? new Date(snapshot.week + "T00:00:00").toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric" })
          : snapshot.week.split("-").reverse().join("/")}))
      : tr(failed ? "Classement indisponible · nouvelle tentative automatique" : "Chargement des tendances de la semaine…");
    const row = buildRow(kind === "show" ? "Top 10 des séries" : "Top 10 des films", list, kind, true, "", _goTrending, { sub });
    row.dataset.weeklyTop = kind;
    row.dataset.week = snapshot ? snapshot.week : "";
    if (!list.length && !failed) {
      row.setAttribute("aria-busy", "true");
      row.querySelector(".cv-row__track").innerHTML = Array.from({ length: 10 }, () => '<div class="cv-skel-card cv-skel" aria-hidden="true"></div>').join("");
    }
    return row;
  }

  function repaint() {
    window.dispatchEvent(new Event("cv:weekly-top10-change"));
    rows.forEach(record => {
      if (!record.node.isConnected) { rows.delete(record); return; }
      const next = makeRow(record.kind), old = record.node;
      const track = old.querySelector(".cv-row__track"), focused = old.contains(document.activeElement);
      const col = focused ? document.activeElement.closest("[data-nav-col]")?.dataset.navCol : null;
      old.replaceWith(next);
      record.node = next;
      next.querySelector(".cv-row__track").scrollLeft = track ? track.scrollLeft : 0;
      if (focused) (next.querySelector('[data-nav-col="' + (col || "0") + '"]') || next.querySelector("a,button"))?.focus({ preventScroll: true });
    });
    window.CvHome?.place();
  }

  function schedule() {
    clearTimeout(timer);
    if (document.hidden || !rows.size) return;
    const next = new Date();
    next.setHours(0, 0, 0, 0);
    next.setDate(next.getDate() + (7 - (next.getDay() + 6) % 7));
    const due = retryAt > Date.now() ? retryAt : snapshot && snapshot.week !== weekKey() ? Date.now() + 1000 : next.getTime();
    timer = setTimeout(() => { ensure(); }, Math.max(1000, Math.min(86400000, due - Date.now())));
  }

  function ensure() {
    if (pending) return pending;
    if (snapshot?.week === weekKey() || retryAt > Date.now()) { schedule(); return Promise.resolve(snapshot); }
    const week = weekKey();
    pending = (async () => {
      try {
        const result = await API.trending("week");
        const movies = clean(result.movies), shows = clean(result.shows);
        // Une panne partielle ne remplace jamais un vrai Top 10 par des titres locaux.
        if (movies.length !== 10 || shows.length !== 10) throw new Error("Classement hebdomadaire incomplet");
        snapshot = { week, movies, shows };
        failed = false; retryAt = 0;
        try { localStorage.setItem(KEY, JSON.stringify(snapshot)); } catch (_) {}
      } catch (error) {
        failed = true; retryAt = Date.now() + RETRY;
        console.warn("[Top 10] Tendances indisponibles, nouvelle tentative automatique.", error.message);
      } finally {
        pending = null;
        repaint();
        schedule();
      }
      return snapshot;
    })();
    return pending;
  }

  function createRow(kind) {
    rows.forEach(record => { if (!record.node.isConnected) rows.delete(record); });
    const node = makeRow(kind);
    rows.add({ kind, node });
    ensure();
    return node;
  }

  window.CvWeeklyTop10 = Object.freeze({ createRow, items, ensure,
    refreshLibrary() { repaint(); }, weekKey });
  window.addEventListener("focus", () => { if (rows.size) ensure(); });
  window.addEventListener("online", () => { if (rows.size) { retryAt = 0; ensure(); } });
  document.addEventListener("visibilitychange", () => { if (document.hidden) clearTimeout(timer); else if (rows.size) ensure(); });
})();
