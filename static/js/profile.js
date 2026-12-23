/* ═══════════════════════════════════════════════════════════════════════════
   CinéVault — PROFILS, HISTORIQUE, COMMUNAUTÉ ET BILANS (contrat H1)

   • « Mon profil » (#view-profile › #pf-me) et le profil d'un membre de la famille
     (#view-community › #pf-member) : MÊME gabarit — couverture, avatar, chiffres
     clés, onglets Vue d'ensemble · Historique · Films · Séries (· Ma liste).
   • Historique = frise par jour (vignette, S · É, heure, « Vu N fois », « Marqué
     vu »), épisodes consécutifs d'une même série regroupés, pagination `before`.
   • Bilans = récit plein écran (#recap-modal) : diapositives à grands chiffres,
     images des titres, genres, habitudes, rythme, résumé à partager (image PNG).
     Clavier / télécommande : ← → , Espace (pause), Entrée, Échap / Retour.

   Données : /api/me|users/<id>/profile-full, …/history, /api/me/recap/<période>
   (design/CONTRATS_V3.md, H1). Styles : css/profile.css (jetons --cv-* seulement).
   Chargé APRÈS app.js et catalog.js : réutilise leurs globales (API, Auth, App,
   esc, cvsHue, cvsInitials, cvsState, cvsStateInto, cvsSkeleton, toast, setView,
   openMovieDetail, openSeriesDetail, _playInProgressItem, _cleanInProgress,
   _fmtDurFr, _catRenderGrid, openWorldMap, CvDialog…) et publie les noms appelés
   par app.js : initProfilePage, initCommunityPage, _showCommunityDetail,
   showRecap, cvProfileTab.
   ═══════════════════════════════════════════════════════════════════════════ */
(function () {
  "use strict";

  /* ── Utilitaires ──────────────────────────────────────────────────────────── */
  const $ = id => document.getElementById(id);
  const E = v => esc(v == null ? "" : String(v));
  // Langue de l'interface : en anglais, mois/jours/heures à l'anglaise (le français est inchangé).
  const EN = !!(window.cvI18n && cvI18n.isEn);
  const LOC = window.cvI18n ? cvI18n.loc("fr-FR") : "fr-FR";
  const MOIS = EN ? ["January", "February", "March", "April", "May", "June", "July", "August",
                     "September", "October", "November", "December"]
    : ["janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août",
                "septembre", "octobre", "novembre", "décembre"];
  const MOIS_C = EN ? ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    : ["janv.", "févr.", "mars", "avr.", "mai", "juin", "juil.", "août", "sept.", "oct.", "nov.", "déc."];
  const JOURS = EN ? ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    : ["dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi"];
  const SEM = EN ? ["M", "T", "W", "T", "F", "S", "S"] : ["L", "M", "M", "J", "V", "S", "D"];                 // lundi → dimanche
  const nf = n => Math.round(+n || 0).toLocaleString(LOC);
  const nf1 = n => (Math.round((+n || 0) * 10) / 10).toLocaleString(LOC, { maximumFractionDigits: 1 });
  const hrs = h => ((+h || 0) >= 10 ? nf(h) : nf1(h));            // « 248 », « 4,5 »
  // le français met le singulier sous 2 ; l'anglais seulement pour 1. Libellé traduit (tr).
  const pl = (n, one, many) => tr(EN ? ((+n || 0) === 1 ? one : many) : ((+n || 0) >= 2 ? many : one));
  const pad2 = n => String(n).padStart(2, "0");
  const cap = s => (s ? s.charAt(0).toUpperCase() + s.slice(1) : "");
  const isTv = () => document.documentElement.classList.contains("tv");
  const sxe = (s, e) => tr("S{s} · É{e}", { s: +s || 0, e: +e || 0 });
  const nth = n => (n === 1 ? "1er" : String(n));
  function reduced() {
    try {
      return matchMedia("(prefers-reduced-motion: reduce)").matches
        || document.documentElement.classList.contains("cv-reduce-motion")
        || document.body.classList.contains("no-animations")
        || (typeof _Settings !== "undefined" && !!_Settings.noAnim);
    } catch (_) { return false; }
  }
  function img(p, size) {
    if (!p) return "";
    if (/^(\/static\/|https?:|blob:)/.test(p)) return p;
    return API.imageUrl(p, size);
  }
  const imgTag = (src, cls) => `<img${cls ? ` class="${cls}"` : ""} src="${E(src)}" alt="" loading="lazy" decoding="async" onerror="this.remove()">`;
  const ph = title => `<span class="pf-ph" style="--h:${cvsHue(title || "?")}" aria-hidden="true">${E(title || "")}</span>`;
  function dur(secs) {
    const m = Math.round((+secs || 0) / 60);
    if (m <= 0) return "";
    if (m < 60) return `${m} min`;
    if (EN) return m % 60 ? `${Math.floor(m / 60)}h ${m % 60}m` : `${m / 60}h`;
    return m % 60 ? `${Math.floor(m / 60)} h ${pad2(m % 60)}` : `${m / 60} h`;
  }
  const clock = ts => { const d = new Date(ts * 1000); return EN ? d.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" }) : `${d.getHours()} h ${pad2(d.getMinutes())}`; };
  const day0 = d => { const x = new Date(d); x.setHours(0, 0, 0, 0); return x; };
  const dayKey = ts => { const d = new Date(ts * 1000); return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`; };
  const dateLong = (d, withYear) => EN ? `${MOIS[d.getMonth()]} ${d.getDate()}${withYear ? ", " + d.getFullYear() : ""}`
    : `${nth(d.getDate())} ${MOIS[d.getMonth()]}${withYear ? " " + d.getFullYear() : ""}`;
  // « lundi 3 mars » / « Monday, March 3 »
  const dayDate = (d, withYear) => EN ? `${JOURS[d.getDay()]}, ${dateLong(d, withYear)}` : `${JOURS[d.getDay()]} ${dateLong(d, withYear)}`;
  function dayLabel(ts) {
    const d = new Date(ts * 1000), diff = Math.round((day0(new Date()) - day0(d)) / 864e5);
    if (diff === 0) return tr("Aujourd'hui");
    if (diff === 1) return tr("Hier");
    return cap(dayDate(d, d.getFullYear() !== new Date().getFullYear()));
  }
  function ago(ts) {
    if (!ts) return "";
    const s = Math.max(0, Date.now() / 1000 - ts);
    if (s < 3600) return tr("il y a {n} min", { n: Math.max(1, Math.round(s / 60)) });
    const diff = Math.round((day0(new Date()) - day0(new Date(ts * 1000))) / 864e5);
    if (diff <= 0) return tr("il y a {n} h", { n: Math.round(s / 3600) });
    if (diff === 1) return tr("hier");
    if (diff < 7) return tr("il y a {n} jours", { n: diff });
    const d = new Date(ts * 1000);
    return tr("le {date}", { date: dateLong(d, d.getFullYear() !== new Date().getFullYear()) });
  }
  /* Rang « ludique » tiré des heures (couverture du profil, kicker or) */
  function rankOf(h) {
    h = +h || 0;
    if (h >= 1000) return tr("Légende du canapé");
    if (h >= 400) return tr("Critique aguerri");
    if (h >= 150) return tr("Marathonien");
    if (h >= 50) return tr("Cinéphile");
    if (h >= 10) return tr("Spectateur");
    return tr("Nouveau venu");
  }

  /* ── Icônes (grille 24, trait 2 — §3.10) ─────────────────────────────────── */
  const svg = (d, fill) => `<svg viewBox="0 0 24 24" ${fill ? 'fill="currentColor"' : 'fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"'} aria-hidden="true">${d}</svg>`;
  const IC = {
    film:   svg('<rect x="2" y="3" width="20" height="18" rx="2"/><path d="M7 3v18M17 3v18M2 8h5M2 13h5M2 18h5M17 8h5M17 13h5M17 18h5"/>'),
    tv:     svg('<rect x="2" y="7" width="20" height="14" rx="2"/><path d="M17 2l-5 5-5-5"/>'),
    stack:  svg('<path d="M12 2 2 7l10 5 10-5-10-5z"/><path d="M2 17l10 5 10-5"/><path d="M2 12l10 5 10-5"/>'),
    clock:  svg('<circle cx="12" cy="12" r="10"/><path d="M12 6v6l4 2"/>'),
    flame:  svg('<path d="M8.5 14.5A2.5 2.5 0 0 0 11 12c0-1.38-.5-2-1-3-1.07-2.14-.22-4.05 2-6 .5 2.5 2 4.9 4 6.5 2 1.6 3 3.5 3 5.5a7 7 0 1 1-14 0c0-1.15.43-2.29 1-3a2.5 2.5 0 0 0 2.5 2.5z"/>'),
    cal:    svg('<rect x="3" y="4" width="18" height="18" rx="2"/><path d="M16 2v4M8 2v4M3 10h18"/>'),
    play:   svg('<path d="M8 5v14l11-7z"/>', true),
    check:  svg('<path d="M20 6 9 17l-5-5"/>'),
    edit:   svg('<path d="M12 20h9"/><path d="M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4z"/>'),
    image:  svg('<rect x="3" y="5" width="18" height="14" rx="2"/><circle cx="8.5" cy="10" r="1.5"/><path d="m21 16-5-5L5 19"/>'),
    logout: svg('<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><path d="m16 17 5-5-5-5"/><path d="M21 12H9"/>'),
    camera: svg('<path d="M23 19a2 2 0 0 1-2 2H3a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4l2-3h6l2 3h4a2 2 0 0 1 2 2z"/><circle cx="12" cy="13" r="4"/>'),
    next:   svg('<path d="m9 6 6 6-6 6"/>'),
    back:   svg('<path d="m15 18-6-6 6-6"/>'),
    close:  svg('<path d="M18 6 6 18M6 6l12 12"/>'),
    pause:  svg('<rect x="6" y="5" width="4" height="14" rx="1"/><rect x="14" y="5" width="4" height="14" rx="1"/>', true),
    share:  svg('<path d="M4 12v7a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-7"/><path d="m16 6-4-4-4 4"/><path d="M12 2v13"/>'),
    replay: svg('<path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5"/>'),
    globe:  svg('<circle cx="12" cy="12" r="10"/><path d="M2 12h20"/><path d="M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10z"/>'),
    moon:   svg('<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/>'),
    sun:    svg('<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/>'),
    sunset: svg('<path d="M17 18a5 5 0 0 0-10 0"/><path d="M12 2v7M4.22 10.22l1.42 1.42M1 18h2M21 18h2M18.36 11.64l1.42-1.42M23 22H1M8 6l4 4 4-4"/>'),
    coffee: svg('<path d="M18 8h1a4 4 0 0 1 0 8h-1"/><path d="M2 8h16v9a4 4 0 0 1-4 4H6a4 4 0 0 1-4-4z"/><path d="M6 1v3M10 1v3M14 1v3"/>'),
    spark:  svg('<path d="M12 3l1.9 5.8L20 11l-6.1 2.2L12 19l-1.9-5.8L4 11l6.1-2.2z"/>'),
    trend:  svg('<path d="m23 6-9.5 9.5-5-5L1 18"/><path d="M17 6h6v6"/>'),
  };

  /* ── Données ──────────────────────────────────────────────────────────────── */
  let meCache = null, meCacheAt = 0;
  async function myProfile(force) {
    if (!force && meCache && Date.now() - meCacheAt < 60000) return meCache;
    meCache = await API.profileFull(null);
    meCacheAt = Date.now();
    return meCache;
  }
  /* Couverture : celle choisie, sinon l'image du dernier titre vu (série ou film). */
  function coverOf(d) {
    const u = d.user || {};
    if (u.profile_backdrop) return u.profile_backdrop;
    const r = (d.recent || []).find(x => x.backdrop_path);
    if (r) return r.backdrop_path;
    const s = (d.top_series || []).find(x => x.backdrop_path);
    if (s) return s.backdrop_path;
    const m = (d.top_movies || []).find(x => x.backdrop_path);
    return m ? m.backdrop_path : "";
  }
  /* Membres visibles : jamais soi-même ; les comptes de test (emutest, « Test User »,
     lea_test…) seulement pour l'admin (WSEC-20). */
  function visibleMembers(users, me) {
    const isTest = u => /(^|[_\s-])(test|emu)|test($|[_\s-])/i.test(String(u.username || "")) || /\btest\b/i.test(String(u.display_name || ""));
    const admin = _isAdminUser();
    return (users || []).filter(u => u && (!me || u.id !== me.id) && (admin || !isTest(u)));
  }
  function avatarHtml(u, cls) {
    const name = u.display_name || u.username || "?";
    return u.avatar_url
      ? `<span class="cvs-avatar has-img ${cls || ""}" style="background-image:url('${E(u.avatar_url)}')" aria-hidden="true"></span>`
      : `<span class="cvs-avatar ${cls || ""}" style="--h:${cvsHue(u.username || name)}" aria-hidden="true">${E(cvsInitials(name))}</span>`;
  }

  /* ── Frise d'historique ───────────────────────────────────────────────────── */
  /* Jours → entrées ; les épisodes CONSÉCUTIFS d'une même série (même source) ne
     font qu'une entrée (« Monk · 3 épisodes · S1 · É3 à É5 »). */
  function groupHistory(items) {
    const days = [];
    let cur = null;
    for (const it of items || []) {
      const k = dayKey(it.watched_at);
      if (!cur || cur.key !== k) { cur = { key: k, ts: it.watched_at, entries: [], n: 0, secs: 0 }; days.push(cur); }
      cur.n++;
      if (it.source !== "manual") cur.secs += +it.duration || 0;
      const last = cur.entries[cur.entries.length - 1];
      const gk = it.kind === "episode" ? `${it.show_key || it.series_title}|${it.source}` : null;
      if (gk && last && last.gk === gk) last.items.push(it);
      else cur.entries.push({ gk, items: [it] });
    }
    return days;
  }
  function epRange(items) {
    const eps = items.map(i => [+i.season || 0, +i.episode || 0]).sort((a, b) => a[0] - b[0] || a[1] - b[1]);
    const a = eps[0], b = eps[eps.length - 1];
    if (a[0] === b[0]) return tr("S{s} · É{a} à É{b}", { s: a[0], a: a[1], b: b[1] });
    return tr("{a} à {b}", { a: sxe(a[0], a[1]), b: sxe(b[0], b[1]) });
  }
  function evHtml(entry, compact) {
    const items = entry.items, it = items[0], many = items.length > 1;
    const ep = it.kind === "episode";
    const artP = ep ? (it.still_path || it.backdrop_path) : it.backdrop_path;
    const art = artP ? img(artP, "w300") : (it.poster_path ? img(it.poster_path, "w185") : "");
    const title = it.title || it.series_title || "";
    const manual = it.source === "manual";
    let sub;
    if (ep && many) sub = tr("{n} épisodes · {range}", { n: nf(items.length), range: epRange(items) });
    else if (ep) sub = sxe(it.season, it.episode) + (it.episode_title ? ` — ${it.episode_title}` : "");
    else sub = [it.year || "", it.video ? tr("Vidéo") : tr("Film")].filter(Boolean).join(" · ");
    const t0 = clock(items[items.length - 1].watched_at), t1 = clock(it.watched_at);
    const when = many && t0 !== t1 ? `${t0} – ${t1}` : t1;
    const secs = manual ? 0 : items.reduce((a, x) => a + (+x.duration || 0), 0);
    const tags = [];
    if (!many && it.times >= 2) tags.push(`<span class="pf-tag pf-tag--times">${tr("Vu {n} fois", { n: nf(it.times) })}</span>`);
    if (manual) tags.push(`<span class="pf-tag pf-tag--manual">${IC.check}${tr("Marqué vu")}</span>`);
    const lines = many && !compact
      ? `<span class="pf-ev__eps">${items.slice(0, 4).map(x => `<span>${E(sxe(x.season, x.episode))}${x.episode_title ? ` — ${E(x.episode_title)}` : ""}</span>`).join("")}${items.length > 4 ? `<span class="pf-ev__more">${tr("et {n} autres", { n: nf(items.length - 4) })}</span>` : ""}</span>`
      : "";
    const can = ep ? !!it.show_key : (!!it.file_path && !it.video);
    const open = ep ? `data-open="show" data-sk="${E(it.show_key)}"` : `data-open="movie" data-fp="${E(it.file_path)}"`;
    const label = tr(manual ? "{title}, {sub}, marqué vu à {when}" : "{title}, {sub}, vu à {when}", { title, sub, when });
    return `<li class="pf-ev${manual ? " is-manual" : ""}${many ? " is-group" : ""}">
      <button type="button" class="pf-ev__btn" ${open}${can ? "" : " disabled"} aria-label="${E(label)}">
        <span class="pf-ev__art${artP ? "" : " is-poster"}">${ph(title)}${art ? imgTag(art) : ""}${many ? `<span class="pf-ev__n cv-tnum">${nf(items.length)}</span>` : ""}</span>
        <span class="pf-ev__body">
          <span class="pf-ev__title">${E(title)}</span>
          <span class="pf-ev__sub">${E(sub)}</span>
          ${lines}
          <span class="pf-ev__meta"><time class="cv-tnum" datetime="${new Date(it.watched_at * 1000).toISOString()}">${E(when)}</time>${secs ? `<span class="cv-tnum">${E(dur(secs))}</span>` : ""}${tags.join("")}</span>
        </span>
      </button>
    </li>`;
  }
  function timelineHtml(days, compact) {
    return days.map(d => {
      const sum = [trn(d.n, "{n} titre", "{n} titres", { n: nf(d.n) }), d.secs ? dur(d.secs) : ""].filter(Boolean).join(" · ");
      return `<section class="pf-tl__day">
        <h3 class="pf-tl__date"><span class="pf-tl__d">${E(dayLabel(d.ts))}</span><span class="pf-tl__sum cv-tnum">${E(sum)}</span></h3>
        <ol class="pf-tl__list">${d.entries.map(e => evHtml(e, compact)).join("")}</ol>
      </section>`;
    }).join("");
  }

  /* ── Cartes : film vu, série suivie, reprise ─────────────────────────────── */
  function posterHtml(m) {
    const u = m.poster_path ? img(m.poster_path, "w342") : "";
    const sub = [m.year || "", m.times >= 2 ? tr("vu {n} fois", { n: nf(m.times) }) : (m.marked ? tr("marqué vu") : ago(m.last_watched_at))].filter(Boolean).join(" · ");
    return `<button type="button" class="pf-poster" role="listitem" data-open="movie" data-fp="${E(m.file_path)}"${m.file_path ? "" : " disabled"} aria-label="${E(m.title)}${m.year ? " (" + m.year + ")" : ""}${m.times >= 2 ? `, ${tr("vu {n} fois", { n: m.times })}` : ""}">
      <span class="pf-poster__art">${ph(m.title)}${u ? imgTag(u) : ""}${m.times >= 2 ? `<span class="pf-poster__x cv-tnum" aria-hidden="true">×${nf(m.times)}</span>` : ""}</span>
      <span class="pf-poster__t">${E(m.title)}</span>
      <span class="pf-poster__s">${E(sub)}</span>
    </button>`;
  }
  function showHtml(s) {
    const artP = s.backdrop_path || "";
    const art = artP ? img(artP, "w780") : (s.poster_path ? img(s.poster_path, "w342") : "");
    const tot = +s.episodes_total || 0, seen = +s.episodes_watched || 0;
    const p = tot ? Math.min(1, seen / tot) : 0;
    const last = s.last ? `${sxe(s.last.season, s.last.episode)}${s.last.title ? " — " + s.last.title : ""}` : "";
    const status = s.completed
      ? `<span class="pf-status is-done">${IC.check}${tr("Terminée")}</span>`
      : (tot ? `<span class="pf-status">${tr("{n} %", { n: nf(Math.round(p * 100)) })}</span>` : "");
    return `<button type="button" class="pf-show" role="listitem" data-open="show" data-sk="${E(s.show_key)}"${s.show_key ? "" : " disabled"} aria-label="${E(s.series_title)}, ${tot ? trn(seen, "{n} épisode vu sur {t}", "{n} épisodes vus sur {t}", { n: nf(seen), t: nf(tot) }) : trn(seen, "{n} épisode vu", "{n} épisodes vus", { n: nf(seen) })}">
      <span class="pf-show__art${artP ? "" : " is-poster"}">${ph(s.series_title)}${art ? imgTag(art) : ""}<span class="pf-show__name">${E(s.series_title)}</span></span>
      <span class="pf-show__body">
        <span class="pf-show__row"><span class="pf-show__count cv-tnum"><b>${nf(seen)}</b>${tot ? ` / ${nf(tot)}` : ""} ${pl(tot || seen, "épisode", "épisodes")}</span>${status}</span>
        <span class="pf-bar${s.completed ? " is-done" : ""}" aria-hidden="true"><span style="--p:${p.toFixed(3)}"></span></span>
        ${last ? `<span class="pf-show__last"><span class="pf-show__k">${tr("Dernier")}</span> ${E(last)}</span>` : ""}
        <span class="pf-show__when">${E(cap(ago(s.last_watched_at)))}</span>
      </span>
    </button>`;
  }
  function resumeHtml(item, i) {
    const ep = item.type === "episode";
    const pct = item.pct != null ? Math.min(100, Math.round(item.pct))
      : (item.duration > 0 ? Math.min(100, Math.round((item.position || 0) / item.duration * 100)) : 0);
    const artP = item.still_path || item.backdrop_path || "";
    const art = artP ? img(artP, "w780") : (item.poster_path ? img(item.poster_path, "w342") : "");
    const title = ep ? (item.title || item.series_title || item.show_name || "") : (item.title || "");
    const left = item.duration > 0 ? Math.max(0, Math.round((item.duration - (item.position || 0)) / 60)) : 0;
    const sub = [ep ? sxe(item.season_number || 1, item.episode_number || 1) : (item.year || ""),
                 item.next_episode ? tr("Épisode suivant") : (left ? tr("reste {d}", { d: _fmtDurFr(left) }) : "")].filter(Boolean).join(" · ");
    return `<button type="button" class="pf-rc" data-ri="${i}" aria-label="${E(tr("Reprendre {title}", { title }))}${sub ? ", " + E(sub) : ""}">
      <span class="pf-rc__art${artP ? "" : " is-poster"}">${ph(title)}${art ? imgTag(art) : ""}<span class="pf-rc__play" aria-hidden="true">${IC.play}</span>${pct > 0 ? `<span class="pf-rc__bar" aria-hidden="true"><span style="--p:${(pct / 100).toFixed(3)}"></span></span>` : ""}</span>
      <span class="pf-rc__t">${E(title)}</span>
      ${sub ? `<span class="pf-rc__s cv-tnum">${E(sub)}</span>` : ""}
    </button>`;
  }
  function genresHtml(list) {
    if (!list || !list.length) return `<p class="pf-muted">${tr("Les genres apparaîtront après quelques visionnages.")}</p>`;
    const max = Math.max(...list.map(g => +g.count || 0)) || 1;
    return `<ol class="pf-genres">${list.slice(0, 6).map(g => `<li>
      <span class="pf-genres__n">${E(g.name)}</span>
      <span class="pf-genres__bar" aria-hidden="true"><span style="--p:${((+g.count || 0) / max).toFixed(3)}"></span></span>
      <span class="pf-genres__v cv-tnum">${trn(g.count, "{n} titre", "{n} titres", { n: nf(g.count) })}</span>
    </li>`).join("")}</ol>`;
  }

  /* ── Gabarit du profil (moi / membre) ────────────────────────────────────── */
  function heroHtml(d, ctx) {
    const u = d.user || {}, st = d.stats || {};
    const name = u.display_name || u.username || "";
    const cover = coverOf(d);
    const c = u.created_at ? new Date(u.created_at * 1000) : null;
    const meta = [`@${u.username || ""}`, c ? tr("membre depuis {date}", { date: `${MOIS[c.getMonth()]} ${c.getFullYear()}` }) : "",
                  st.last_activity_at ? tr("actif {when}", { when: ago(st.last_activity_at) }) : ""].filter(Boolean).join(" · ");
    const tag = ctx.self ? "button" : "span";
    const avatar = `<${tag}${ctx.self ? ` type="button" data-act="avatar" aria-label="${tr("Changer ma photo de profil")}" title="${tr("Changer ma photo")}"` : ""} class="pf-avatar${ctx.self ? " is-editable" : ""}" style="--h:${cvsHue(u.username || name)}">
        ${u.avatar_url ? `<img src="${E(u.avatar_url)}" alt="" decoding="async">` : `<span class="pf-avatar__ini">${E(cvsInitials(name))}</span>`}
        ${ctx.self ? `<span class="pf-avatar__cam" aria-hidden="true">${IC.camera}</span>` : ""}
      </${tag}>`;
    const live = ctx.live ? `<p class="pf-live"><span class="cvs-live-dot" aria-hidden="true"></span>${E(tr("Regarde {title}", { title: ctx.live.label }))}</p>` : "";
    const quote = u.favorite_quote ? `<blockquote class="pf-quote">${tr("« {quote} »", { quote: E(u.favorite_quote) })}${u.quote_author ? `<footer>${E(u.quote_author)}</footer>` : ""}</blockquote>` : "";
    const actions = ctx.self ? `<div class="pf-actions">
        <button type="button" class="cv-btn cv-btn--play" data-act="bilan">${IC.spark}<span>${tr("Mon bilan")}</span></button>
        <button type="button" class="cv-btn cv-btn--secondary" data-act="edit">${IC.edit}<span>${tr("Modifier")}</span></button>
        <button type="button" class="cv-btn cv-btn--secondary" data-act="cover">${IC.image}<span>${tr("Couverture")}</span></button>
        <button type="button" class="cv-btn cv-btn--ghost" data-act="logout" aria-label="${tr("Se déconnecter")}">${IC.logout}<span>${tr("Déconnexion")}</span></button>
      </div>` : "";
    return `<header class="pf-cover${cover ? "" : " is-bare"}">
      ${cover ? `<img class="pf-cover__img" src="${E(img(cover, "w1280"))}" alt="" decoding="async" onerror="this.remove()">` : ""}
      <div class="pf-cover__inner">
        ${avatar}
        <div class="pf-id">
          <p class="pf-kicker">${E(rankOf(st.total_hours))}</p>
          <h1 class="pf-name">${E(name)}</h1>
          <p class="pf-meta">${E(meta)}</p>
          ${u.bio ? `<p class="pf-bio">${E(u.bio)}</p>` : ""}
          ${live}${quote}
        </div>
        ${actions}
      </div>
    </header>`;
  }
  function statsHtml(st) {
    const t = [
      { ic: IC.film, n: nf(st.movies_count), l: pl(st.movies_count, "Film vu", "Films vus") },
      { ic: IC.tv, n: nf(st.episodes_count), l: pl(st.episodes_count, "Épisode vu", "Épisodes vus") },
      { ic: IC.stack, n: nf(st.series_count), l: pl(st.series_count, "Série", "Séries"),
        s: st.series_completed ? trn(st.series_completed, "{n} terminée", "{n} terminées", { n: nf(st.series_completed) }) : "" },
      { ic: IC.clock, n: tr("{n} h", { n: hrs(st.total_hours) }), l: tr("Temps passé"),
        s: st.marked_hours > 0 ? tr("dont {n} h marquées vues", { n: hrs(st.marked_hours) }) : (st.total_hours >= 24 ? tr("soit {n} jours", { n: nf1(st.total_hours / 24) }) : "") },
      { ic: IC.flame, n: nf(st.streak_days), l: pl(st.streak_days, "Jour d'affilée", "Jours d'affilée"),
        s: st.longest_streak ? trn(st.longest_streak, "record : {n} jour", "record : {n} jours", { n: nf(st.longest_streak) }) : "" },
      { ic: IC.cal, n: nf(st.days_active), l: pl(st.days_active, "Jour actif", "Jours actifs"),
        s: st.first_activity_at ? tr("depuis {date}", { date: `${MOIS[new Date(st.first_activity_at * 1000).getMonth()]} ${new Date(st.first_activity_at * 1000).getFullYear()}` }) : "" },
    ];
    return `<ul class="pf-stats" aria-label="${tr("Chiffres clés")}">${t.map(x => `<li class="pf-stat">
      <span class="pf-stat__ic">${x.ic}</span>
      <span class="pf-stat__n cv-tnum">${E(x.n)}</span>
      <span class="pf-stat__l">${E(x.l)}</span>
      ${x.s ? `<span class="pf-stat__s">${E(x.s)}</span>` : ""}
    </li>`).join("")}</ul>`;
  }
  const secHead = (title, go, label) => `<div class="pf-sec__head"><h2 class="pf-sec__title">${E(title)}</h2>${go ? `<button type="button" class="pf-link" data-go="${go}">${E(label)}${IC.next}</button>` : ""}</div>`;
  function bilansHtml() {
    const now = new Date();
    const tiles = [
      { p: "year", k: tr("Rétrospective"), t: String(now.getFullYear()), s: tr("Ton année en récit"), big: true },
      { p: "month", k: tr("Ce mois-ci"), t: cap(MOIS[now.getMonth()]) },
      { p: "week", k: tr("Semaine"), t: tr("7 derniers jours") },
      { p: "last4", k: "Express", t: tr("4 derniers jours") },
    ];
    return `<section class="pf-card pf-card--bilans" aria-labelledby="pf-bilans-h">
      <h2 class="pf-card__title" id="pf-bilans-h">${tr("Tes bilans")}</h2>
      <div class="pf-bilans">
        ${tiles.map(t => `<button type="button" class="pf-bilan${t.big ? " pf-bilan--big" : ""}" data-period="${t.p}">
          <span class="pf-bilan__k">${E(t.k)}</span><span class="pf-bilan__t">${E(t.t)}</span>${t.s ? `<span class="pf-bilan__s">${E(t.s)}</span>` : ""}
        </button>`).join("")}
        <button type="button" class="pf-bilan pf-bilan--globe" data-act="globe"><span class="pf-bilan__ic">${IC.globe}</span><span class="pf-bilan__t">${tr("Cinéma mondial")}</span><span class="pf-bilan__s">${tr("Les pays de tes films")}</span></button>
      </div>
    </section>`;
  }
  function overviewHtml(d, ctx) {
    const self = ctx.self;
    const recent = (d.recent || []).slice(0, 8);
    const series = (d.top_series || []).slice().sort((a, b) => (b.last_watched_at || 0) - (a.last_watched_at || 0)).slice(0, 4);
    const films = (d.top_movies || []).slice().sort((a, b) => (b.last_watched_at || 0) - (a.last_watched_at || 0)).slice(0, 14);
    const empty = cvsState({ icon: "film", title: self ? tr("Aucun visionnage pour l'instant") : tr("Pas encore d'activité"),
                             text: self ? tr("Tes films et tes épisodes apparaîtront ici, jour par jour.") : "" });
    return `<div class="pf-grid">
      <div class="pf-main">
        ${self ? `<section class="pf-sec" data-sec="resume">${secHead(EN ? "Continue watching" : "Reprendre")}<div class="pf-resume" data-resume>${cvsSkeleton("wide", 3)}</div></section>` : ""}
        <section class="pf-sec">
          ${secHead(tr("Activité récente"), recent.length ? "history" : "", tr("Tout l'historique"))}
          ${recent.length ? `<div class="pf-tl pf-tl--compact">${timelineHtml(groupHistory(recent), true)}</div>` : empty}
        </section>
        ${series.length ? `<section class="pf-sec">${secHead(self ? tr("Tes séries") : tr("Ses séries"), "series", tr("Toutes ({n})", { n: nf((d.top_series || []).length) }))}<div class="pf-shows" role="list">${series.map(showHtml).join("")}</div></section>` : ""}
        ${films.length ? `<section class="pf-sec">${secHead(tr("Films vus"), "films", tr("Tous ({n})", { n: nf((d.top_movies || []).length) }))}<div class="pf-posters pf-posters--row" role="list">${films.map(posterHtml).join("")}</div></section>` : ""}
      </div>
      <aside class="pf-aside">
        ${self ? bilansHtml() : `<section class="pf-card" data-common hidden></section>`}
        <section class="pf-card"><h2 class="pf-card__title">${tr("Genres préférés")}</h2>${genresHtml((d.stats || {}).top_genres)}</section>
        ${self ? `<section class="pf-card"><h2 class="pf-card__title">${tr("La famille")}</h2><div class="pf-family" data-family></div></section>` : ""}
      </aside>
    </div>`;
  }
  const TABS = [["overview", "Vue d'ensemble"], ["history", "Historique"], ["films", "Films"], ["series", "Séries"], ["list", "Ma liste"]];

  function renderProfile(root, d, ctx) {
    const st = d.stats || {};
    const tabs = TABS.filter(t => ctx.self || t[0] !== "list");
    const counts = { films: (d.top_movies || []).length, series: (d.top_series || []).length };
    const pid = ctx.pid;
    root._pf = { d, ctx, done: {} };
    root.innerHTML = `${heroHtml(d, ctx)}
      <div class="pf-body">
        ${statsHtml(st)}
        <div class="pf-tabbar"><div class="pf-tabs cvs-tabs" role="tablist" aria-label="${tr("Rubriques du profil")}">
          ${tabs.map(([k, l], i) => `<button type="button" role="tab" id="${pid}-t-${k}" aria-controls="${pid}-${k}" aria-selected="${i === 0}" tabindex="${i === 0 ? 0 : -1}" data-tab="${k}">${E(tr(l))}${counts[k] ? `<span class="pf-tabcount cv-tnum">${nf(counts[k])}</span>` : ""}</button>`).join("")}
        </div></div>
        <div class="pf-panels">
          ${tabs.map(([k], i) => `<section class="pf-panel" id="${pid}-${k}" role="tabpanel" aria-labelledby="${pid}-t-${k}" data-panel="${k}"${i === 0 ? "" : " hidden"}>${k === "overview" ? overviewHtml(d, ctx) : ""}</section>`).join("")}
        </div>
      </div>`;
    root._pf.done.overview = true;
    if (!root._pfBound) bindProfile(root);
    if (ctx.self) { fillResume(root); fillFamily(root); }
    else fillCommon(root, d);
  }
  function bindProfile(root) {
    root._pfBound = true;
    root.addEventListener("click", e => {
      const t = e.target;
      const tab = t.closest('[role="tab"][data-tab]');
      if (tab && root.contains(tab)) { selectTab(root, tab.dataset.tab, true); return; }
      const go = t.closest("[data-go]");
      if (go) { selectTab(root, go.dataset.go, true, true); return; }
      const per = t.closest("[data-period]");
      if (per && per.closest(".pf-bilans")) { showRecap(per.dataset.period); return; }
      const act = t.closest("[data-act]");
      if (act) { onAction(root, act.dataset.act, act); return; }
      const op = t.closest("[data-open]");
      if (op && !op.disabled) {
        if (op.dataset.open === "movie" && op.dataset.fp) openMovieDetail(op.dataset.fp);
        else if (op.dataset.open === "show" && op.dataset.sk) openSeriesDetail(op.dataset.sk);
      }
    });
    // Onglets : ←/→ (activation automatique, WAI-ARIA). Sur TV, tv-nav déplace déjà
    // le focus (événement déjà traité) : OK / Entrée active alors l'onglet.
    root.addEventListener("keydown", e => {
      if (e.defaultPrevented || (e.key !== "ArrowLeft" && e.key !== "ArrowRight")) return;
      const cur = e.target.closest && e.target.closest('[role="tab"]');
      if (!cur || !root.contains(cur)) return;
      const all = [...cur.parentElement.querySelectorAll('[role="tab"]')];
      const nx = all[(all.indexOf(cur) + (e.key === "ArrowRight" ? 1 : all.length - 1)) % all.length];
      if (nx) { e.preventDefault(); nx.focus(); selectTab(root, nx.dataset.tab, true); }
    });
  }
  function selectTab(root, k, user, reveal) {
    const S = root._pf; if (!S) return;
    const tabBtn = root.querySelector(`[role="tab"][data-tab="${k}"]`);
    if (!tabBtn) return;
    root._pfTab = k;
    root.querySelectorAll('[role="tab"][data-tab]').forEach(b => {
      const on = b === tabBtn;
      b.setAttribute("aria-selected", String(on));
      b.tabIndex = on ? 0 : -1;
    });
    root.querySelectorAll("[data-panel]").forEach(p => { p.hidden = p.dataset.panel !== k; });
    const panel = root.querySelector(`[data-panel="${k}"]`);
    if (panel && !S.done[k]) {
      S.done[k] = true;
      if (k === "history") historyPanel(panel, S.ctx);
      else if (k === "films") filmsPanel(panel, S.d);
      else if (k === "series") seriesPanel(panel, S.d);
      else if (k === "list") listPanel(panel);
    }
    if (reveal || user) {
      const bar = root.querySelector(".pf-tabbar");
      const view = root.closest(".view");
      if (bar && view && bar.getBoundingClientRect().top < 0) {
        try { bar.scrollIntoView({ block: "start", behavior: reduced() ? "auto" : "smooth" }); } catch (_) {}
      }
      if (reveal) try { tabBtn.focus({ preventScroll: true }); } catch (_) {}
    }
  }

  /* ── Panneaux ─────────────────────────────────────────────────────────────── */
  function chips(list, cur, attr, label) {
    return `<div class="pf-filters" role="group" aria-label="${E(label)}">${list.map(([k, l]) => `<button type="button" class="cv-chip" data-${attr}="${k}" aria-pressed="${k === cur}">${E(l)}</button>`).join("")}</div>`;
  }
  function historyPanel(panel, ctx) {
    const st = { kind: "all", items: [], next: null, seq: 0 };
    panel.innerHTML = `<div class="pf-panel__bar">
        ${chips([["all", tr("Tout")], ["movie", tr("Films")], ["episode", tr("Épisodes")]], "all", "kind", tr("Filtrer l'historique"))}
        <p class="pf-panel__count cv-tnum" data-count aria-live="polite"></p>
      </div>
      <div class="pf-tl" data-tl>${cvsSkeleton("rows", 6)}</div>
      <div class="pf-more"><button type="button" class="cv-btn cv-btn--secondary" data-more hidden>${tr("Afficher plus")}</button></div>`;
    const tl = panel.querySelector("[data-tl]"), more = panel.querySelector("[data-more]"), count = panel.querySelector("[data-count]");
    const noun = { all: ["{n} visionnage", "{n} visionnages"], movie: ["{n} film", "{n} films"], episode: ["{n} épisode", "{n} épisodes"] };
    let auto = 0;                     // pages chargées d'office (grosses saisons cochées d'un coup)
    async function load(reset) {
      const seq = ++st.seq;
      if (reset) { st.items = []; st.next = null; auto = 0; tl.innerHTML = cvsSkeleton("rows", 6); more.hidden = true; }
      more.disabled = true;
      try {
        const r = await API.history(ctx.uid, { limit: 60, before: reset ? null : st.next, kind: st.kind === "all" ? null : st.kind });
        if (seq !== st.seq) return;
        st.items = st.items.concat((r && r.items) || []);
        st.next = (r && r.next_before) || null;
        const total = (r && r.total) || st.items.length;
        count.textContent = trn(total, ...noun[st.kind], { n: nf(total) });
        const days = groupHistory(st.items);
        tl.innerHTML = st.items.length ? timelineHtml(days, false)
          : cvsState({ icon: "film", title: st.kind === "movie" ? tr("Aucun film dans l'historique") : st.kind === "episode" ? tr("Aucun épisode dans l'historique") : tr("L'historique est vide"),
                       text: ctx.self ? tr("Chaque film terminé, chaque épisode vu ou marqué « vu » s'ajoute ici.") : "" });
        more.hidden = !st.next;
        // Une page de 60 lignes peut tenir en 3 entrées (saison cochée d'un coup) :
        // on complète d'office jusqu'à une frise lisible (4 pages au plus).
        const entries = days.reduce((a, d) => a + d.entries.length, 0);
        if (st.next && entries < 14 && auto < 4) { auto++; setTimeout(() => load(false), 0); }
      } catch (e) {
        if (seq !== st.seq) return;
        if (!st.items.length) cvsStateInto(tl, { kind: "error", title: tr("Historique indisponible"), text: tr("Le serveur n'a pas répondu."), action: tr("Réessayer"), admin: String((e && e.message) || e) }, () => load(true));
        else toast(tr("La suite de l'historique n'a pas pu être chargée."), "error");
      } finally {
        if (seq === st.seq) more.disabled = false;
      }
    }
    panel.querySelector(".pf-filters").addEventListener("click", e => {
      const b = e.target.closest("[data-kind]");
      if (!b || b.dataset.kind === st.kind) return;
      st.kind = b.dataset.kind;
      panel.querySelectorAll("[data-kind]").forEach(x => x.setAttribute("aria-pressed", String(x === b)));
      load(true);
    });
    more.addEventListener("click", () => load(false));
    // Défilement infini (le bouton reste pour le clavier et la télécommande)
    if ("IntersectionObserver" in window) {
      const io = new IntersectionObserver(es => {
        if (!more.isConnected) { io.disconnect(); return; }
        if (es.some(x => x.isIntersecting) && st.next && !more.disabled && !more.hidden) load(false);
      }, { rootMargin: "600px 0px" });
      io.observe(more);
    }
    load(true);
  }
  function filmsPanel(panel, d) {
    const list = d.top_movies || [];
    if (!list.length) { panel.innerHTML = cvsState({ icon: "film", title: tr("Aucun film vu pour l'instant") }); return; }
    let sort = "recent";
    const rew = list.filter(m => m.times >= 2).length;
    panel.innerHTML = `<div class="pf-panel__bar">
        ${chips([["recent", tr("Récents")], ["times", tr("Plus revus")], ["az", "A → Z"]], sort, "sort", tr("Trier les films"))}
        <p class="pf-panel__count cv-tnum">${trn(list.length, "{n} film", "{n} films", { n: nf(list.length) })}${rew ? ` · ${trn(rew, "{n} revu", "{n} revus", { n: nf(rew) })}` : ""}</p>
      </div>
      <div class="pf-posters" role="list" data-grid></div>`;
    const grid = panel.querySelector("[data-grid]");
    const render = () => {
      const arr = list.slice();
      if (sort === "recent") arr.sort((a, b) => (b.last_watched_at || 0) - (a.last_watched_at || 0));
      else if (sort === "times") arr.sort((a, b) => b.times - a.times || (b.last_watched_at || 0) - (a.last_watched_at || 0));
      else arr.sort((a, b) => String(a.title).localeCompare(String(b.title), cvI18n.loc("fr"), { sensitivity: "base" }));
      grid.innerHTML = arr.map(posterHtml).join("");
    };
    panel.querySelector(".pf-filters").addEventListener("click", e => {
      const b = e.target.closest("[data-sort]"); if (!b) return;
      sort = b.dataset.sort;
      panel.querySelectorAll("[data-sort]").forEach(x => x.setAttribute("aria-pressed", String(x === b)));
      render();
    });
    render();
  }
  function seriesPanel(panel, d) {
    const list = d.top_series || [];
    if (!list.length) { panel.innerHTML = cvsState({ icon: "tv", title: tr("Aucune série vue pour l'instant") }); return; }
    let sort = "recent";
    const done = list.filter(s => s.completed).length;
    panel.innerHTML = `<div class="pf-panel__bar">
        ${chips([["recent", tr("Récentes")], ["most", tr("Plus vues")], ["progress", tr("En cours")], ["done", tr("Terminées")]], sort, "sort", tr("Trier les séries"))}
        <p class="pf-panel__count cv-tnum">${trn(list.length, "{n} série", "{n} séries", { n: nf(list.length) })}${done ? ` · ${trn(done, "{n} terminée", "{n} terminées", { n: nf(done) })}` : ""}</p>
      </div>
      <div class="pf-shows" role="list" data-grid></div>`;
    const grid = panel.querySelector("[data-grid]");
    const render = () => {
      let arr = list.slice();
      if (sort === "progress") arr = arr.filter(s => !s.completed);
      if (sort === "done") arr = arr.filter(s => s.completed);
      if (sort === "most") arr.sort((a, b) => b.episodes_watched - a.episodes_watched);
      else arr.sort((a, b) => (b.last_watched_at || 0) - (a.last_watched_at || 0));
      grid.innerHTML = arr.length ? arr.map(showHtml).join("")
        : cvsState({ icon: "tv", title: sort === "done" ? tr("Aucune série terminée") : tr("Aucune série en cours") });
    };
    panel.querySelector(".pf-filters").addEventListener("click", e => {
      const b = e.target.closest("[data-sort]"); if (!b) return;
      sort = b.dataset.sort;
      panel.querySelectorAll("[data-sort]").forEach(x => x.setAttribute("aria-pressed", String(x === b)));
      render();
    });
    render();
  }
  async function listPanel(panel) {
    panel.innerHTML = `<div class="pf-panel__bar"><p class="pf-panel__count cv-tnum" data-count></p><button type="button" class="pf-link" data-view="favorites">${tr("Ouvrir Ma liste")}${IC.next}</button></div><div data-grid>${cvsSkeleton("tiles", 8)}</div>`;
    panel.querySelector("[data-view]").addEventListener("click", () => setView("favorites"));
    const grid = panel.querySelector("[data-grid]");
    let fav;
    try { fav = await API.favorites(); }
    catch (_) { fav = { movies: (App.movies || []).filter(m => m.favorite), shows: (App.series || []).filter(s => s.favorite) }; }
    const items = [...(fav.movies || []).map(m => [m, "movie"]), ...(fav.shows || []).map(s => [s, "show"])]
      .sort((a, b) => (b[0].added_at || 0) - (a[0].added_at || 0));
    const n = items.length;
    panel.querySelector("[data-count]").textContent = n ? trn(n, "{n} titre à regarder", "{n} titres à regarder", { n: nf(n) }) : "";
    if (!n) {
      cvsStateInto(grid, { icon: "inbox", title: tr("Ta liste est vide"), text: tr("Ajoute des films et des séries avec le bouton + de leur fiche."), action: tr("Explorer les films") }, () => setView("movies"));
      return;
    }
    if (typeof _catRenderGrid === "function") _catRenderGrid(grid, items.map(x => x[0]), it => (items.find(y => y[0] === it) || [0, "movie"])[1]);
    else { grid.className = "cv-grid"; grid.innerHTML = ""; items.forEach(([it, t]) => grid.appendChild(t === "show" ? makeSeriesCard(it) : makeMovieCard(it))); }
  }

  /* ── Remplissages asynchrones ─────────────────────────────────────────────── */
  async function fillResume(root) {
    const box = root.querySelector("[data-resume]"); if (!box) return;
    let items;
    try { items = _cleanInProgress(await API.inProgress()) || []; }
    catch (_) { cvsStateInto(box, { kind: "error", title: tr("Reprise indisponible"), text: tr("Le serveur n'a pas répondu.") }); return; }
    if (!box.isConnected) return;
    if (!items.length) { const sec = box.closest(".pf-sec"); if (sec) sec.hidden = true; return; }
    box.innerHTML = items.slice(0, 10).map(resumeHtml).join("");
    box.querySelectorAll("[data-ri]").forEach(b => b.addEventListener("click", () => _playInProgressItem(items[+b.dataset.ri])));
  }
  async function fillFamily(root) {
    const box = root.querySelector("[data-family]"); if (!box) return;
    let users = [];
    try { users = visibleMembers(await API.users(), Auth.user); } catch (_) {}
    if (!box.isConnected) return;
    if (!users.length) { box.innerHTML = `<p class="pf-muted">${tr("Aucun autre membre pour l'instant.")}</p>`; return; }
    box.innerHTML = users.slice(0, 8).map(u => `<button type="button" class="pf-member" data-uid="${u.id}" aria-label="${E(tr("Profil de {name}", { name: u.display_name || u.username }))}">
        ${avatarHtml(u, "cvs-avatar--lg")}<span class="pf-member__n" data-no-tr>${E(u.display_name || u.username)}</span></button>`).join("")
      + (users.length > 8 ? `<button type="button" class="pf-member pf-member--more" data-uid=""><span class="cvs-avatar cvs-avatar--lg" aria-hidden="true">+${users.length - 8}</span><span class="pf-member__n">${tr("Tous")}</span></button>` : "");
    box.addEventListener("click", e => {
      const b = e.target.closest("[data-uid]"); if (!b) return;
      const u = users.find(x => String(x.id) === b.dataset.uid);
      setView("community");
      if (u) setTimeout(() => showMember(u.id, u), 0);
    });
  }
  async function fillCommon(root, d) {
    const box = root.querySelector("[data-common]"); if (!box) return;
    let me;
    try { me = await myProfile(); } catch (_) { return; }
    if (!box.isConnected || !me) return;
    const key = m => (m.tmdb_id ? "t" + m.tmdb_id : "n" + String(m.title || m.series_title || "").toLowerCase());
    const myF = new Set((me.top_movies || []).map(key)), myS = new Set((me.top_series || []).map(key));
    const films = (d.top_movies || []).filter(m => myF.has(key(m)));
    const series = (d.top_series || []).filter(s => myS.has(key(s)));
    const both = [...series.map(s => ({ t: s.series_title, p: s.poster_path, open: "show", k: s.show_key })),
                  ...films.map(m => ({ t: m.title, p: m.poster_path, open: "movie", k: m.file_path }))];
    const name = (d.user && (d.user.display_name || d.user.username)) || "";
    const fPart = films.length ? trn(films.length, "{n} film", "{n} films", { n: nf(films.length) }) : "";
    const sPart = series.length ? trn(series.length, "{n} série", "{n} séries", { n: nf(series.length) }) : "";
    box.innerHTML = `<h2 class="pf-card__title">${tr("En commun avec toi")}</h2>
      ${both.length ? `<p class="pf-card__text">${tr("{what} que vous avez vus tous les deux.", { what: fPart && sPart ? tr("{a} et {b}", { a: fPart, b: sPart }) : fPart + sPart })}</p>
        <div class="pf-minis" role="list">${both.slice(0, 8).map(x => `<button type="button" class="pf-mini" role="listitem" data-open="${x.open}" ${x.open === "show" ? `data-sk="${E(x.k)}"` : `data-fp="${E(x.k)}"`}${x.k ? "" : " disabled"} aria-label="${E(x.t)}"><span class="pf-mini__art">${ph(x.t)}${x.p ? imgTag(img(x.p, "w185")) : ""}</span></button>`).join("")}</div>`
      : `<p class="pf-muted">${tr("Rien en commun pour l'instant : c'est le moment de partager une séance avec {name} !", { name: E(name) })}</p>`}`;
    box.hidden = false;
  }

  /* ── Actions de « Mon profil » ────────────────────────────────────────────── */
  function onAction(root, act) {
    if (act === "bilan") { openBestRecap(); return; }
    if (act === "globe") { if (typeof openWorldMap === "function") openWorldMap(); return; }
    if (act === "edit") { openEdit(root); return; }
    if (act === "cover") { openCoverPicker(root); return; }
    if (act === "avatar") { const f = $("backdrop-file-input"); if (f) f.click(); return; }
    if (act === "logout") {
      (window.CvDialog ? CvDialog.confirm({ title: tr("Se déconnecter ?"), body: tr("Tu devras saisir à nouveau ton mot de passe sur cet appareil."), confirmLabel: tr("Se déconnecter") }) : Promise.resolve(true))
        .then(ok => { if (ok) Auth.logout(); });
    }
  }
  function setCover(root, path) {
    const hero = root.querySelector(".pf-cover"); if (!hero || !path) return;
    let im = hero.querySelector(".pf-cover__img");
    if (!im) { im = document.createElement("img"); im.className = "pf-cover__img"; im.alt = ""; hero.prepend(im); }
    im.src = img(path, "w1280");
    hero.classList.remove("is-bare");
  }
  /* Couverture : choix parmi les images des titres vus (le sélecteur #backdrop-picker). */
  function openCoverPicker(root) {
    const modal = $("backdrop-picker"), grid = $("backdrop-grid");
    if (!modal || !grid) return;
    const d = (root._pf || {}).d || {};
    const seen = new Set(), pool = [];
    const add = (p, t) => { if (p && !seen.has(p)) { seen.add(p); pool.push({ path: p, title: t || "" }); } };
    (d.recent || []).forEach(r => add(r.backdrop_path, r.series_title || r.title));
    (d.top_series || []).forEach(s => add(s.backdrop_path, s.series_title));
    (d.top_movies || []).forEach(m => add(m.backdrop_path, m.title));
    modal.classList.remove("hidden");
    const opener = document.activeElement;
    const close = () => { modal.classList.add("hidden"); if (opener && opener.isConnected) try { opener.focus({ preventScroll: true }); } catch (_) {} };
    const x = $("backdrop-close"); if (x) x.onclick = close;
    modal.onclick = e => { if (e.target === modal) close(); };
    modal.onkeydown = e => { if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); close(); } };
    if (!pool.length) { cvsStateInto(grid, { icon: "film", title: tr("Aucune image disponible"), text: tr("Regarde un film ou une série : son image pourra servir de couverture.") }); return; }
    grid.innerHTML = pool.slice(0, 24).map((p, i) => `<button type="button" class="pv-bd-opt" data-i="${i}" aria-label="${E(tr("Couverture : {title}", { title: p.title }))}">
        <img src="${E(img(p.path, "w300"))}" alt="" loading="lazy"><span>${E(p.title)}</span></button>`).join("");
    grid.onclick = async e => {
      const b = e.target.closest("[data-i]"); if (!b) return;
      const p = pool[+b.dataset.i]; if (!p) return;
      setCover(root, p.path); close();
      const cur = Auth.user || {};
      try {
        // Le serveur remet à vide les champs absents : on renvoie le profil tel quel.
        const r = await API.updateProfile({ display_name: cur.display_name || "", bio: cur.bio || "", favorite_quote: cur.favorite_quote || "", quote_author: cur.quote_author || "", profile_backdrop: p.path });
        if (r && r.user) Object.assign(Auth.user, r.user); else if (Auth.user) Auth.user.profile_backdrop = p.path;
        if (root._pf) root._pf.d.user.profile_backdrop = p.path;
        toast(tr("Couverture mise à jour"), "success");
      } catch (_) { toast(tr("La couverture n'a pas pu être enregistrée."), "error"); }
    };
    const first = grid.querySelector("button"); if (first) first.focus();
  }
  function openEdit(root) {
    const m = $("profile-edit-modal"); if (!m) return;
    const cur = Auth.user || {};
    const set = (id, v) => { const e = $(id); if (e) e.value = v || ""; };
    set("edit-display-name", cur.display_name); set("edit-bio", cur.bio);
    set("edit-quote", cur.favorite_quote); set("edit-quote-author", cur.quote_author);
    const opener = document.activeElement;
    m.classList.remove("hidden");
    const close = () => { m.classList.add("hidden"); if (opener && opener.isConnected) try { opener.focus({ preventScroll: true }); } catch (_) {} };
    m.onclick = e => { if (e.target === m) close(); };
    m.onkeydown = e => { if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); close(); } };
    const x = m.querySelector(".pv-modal-close"); if (x) x.onclick = close;
    const cancel = $("edit-cancel-btn"); if (cancel) cancel.onclick = close;
    const save = $("edit-save-btn");
    if (save) save.onclick = async () => {
      const v = id => ($(id) ? $(id).value : "").trim();
      save.disabled = true;
      try {
        const r = await API.updateProfile({ display_name: v("edit-display-name"), bio: v("edit-bio"),
          favorite_quote: v("edit-quote"), quote_author: v("edit-quote-author"),
          profile_backdrop: (Auth.user && Auth.user.profile_backdrop) || null });
        if (r && r.ok && r.user) Object.assign(Auth.user, r.user);
        close();
        initProfilePage();
      } catch (_) { toast(tr("Le profil n'a pas pu être enregistré. Réessaie dans un instant."), "error"); }
      finally { save.disabled = false; }
    };
    const first = $("edit-display-name"); if (first) setTimeout(() => first.focus(), 30);
  }
  /* Photo de profil : aperçu immédiat, envoi au serveur (le champ est en dehors du
     gabarit re-rendu, liaison unique). */
  function bindAvatarInput() {
    const input = $("backdrop-file-input");
    if (!input || input._pfBound) return;
    input._pfBound = true;
    input.addEventListener("change", async () => {
      const file = input.files && input.files[0];
      input.value = "";
      if (!file) return;
      const av = document.querySelector("#pf-me .pf-avatar");
      const show = url => { if (!av) return; av.querySelectorAll("img, .pf-avatar__ini").forEach(x => x.remove()); av.insertAdjacentHTML("afterbegin", `<img src="${E(url)}" alt="">`); };
      show(URL.createObjectURL(file));
      try {
        const fd = new FormData(); fd.append("file", file);
        const res = await fetch("/api/me/profile/avatar-upload", { method: "POST", headers: { "X-Auth-Token": API._tk() }, body: fd });
        const json = await res.json();
        if (json && json.ok && json.url) { show(json.url); if (Auth.user) Auth.user.avatar_url = json.url; toast(tr("Photo de profil mise à jour"), "success"); }
        else toast((json && json.error) || tr("La photo n'a pas pu être envoyée."), "error");
      } catch (_) { toast(tr("La photo n'a pas pu être envoyée."), "error"); }
    });
  }

  /* ═══ MON PROFIL ════════════════════════════════════════════════════════════ */
  let meSeq = 0, pendingTab = null;
  function skeletonHtml(user) {
    const name = (user && (user.display_name || user.username)) || "";
    return `<header class="pf-cover is-bare"><div class="pf-cover__inner">
        <span class="pf-avatar" style="--h:${cvsHue((user && user.username) || name)}"><span class="pf-avatar__ini">${E(cvsInitials(name || "?"))}</span></span>
        <div class="pf-id"><p class="pf-kicker"><span class="cv-skel pf-skel pf-skel--s"></span></p><h1 class="pf-name">${E(name) || '<span class="cv-skel pf-skel"></span>'}</h1><p class="pf-meta"><span class="cv-skel pf-skel pf-skel--m"></span></p></div>
      </div></header>
      <div class="pf-body"><ul class="pf-stats" aria-hidden="true">${Array.from({ length: 6 }, () => `<li class="pf-stat"><span class="cv-skel pf-skel pf-skel--n"></span><span class="cv-skel pf-skel pf-skel--m"></span></li>`).join("")}</ul>
      ${cvsSkeleton("rows", 4)}</div>`;
  }
  async function initProfilePage() {
    if (typeof Auth === "undefined" || !Auth.user) return;
    const root = $("pf-me"); if (!root) return;
    bindAvatarInput();
    const seq = ++meSeq;
    if (!root._pf) root.innerHTML = skeletonHtml(Auth.user);
    let d;
    try { d = await myProfile(true); }
    catch (e) {
      if (seq !== meSeq) return;
      cvsStateInto(root, { kind: "error", title: tr("Profil indisponible"), text: tr("Tes chiffres n'ont pas pu être chargés."), action: tr("Réessayer"), admin: String((e && e.message) || e) }, initProfilePage);
      return;
    }
    if (seq !== meSeq) return;
    const keep = pendingTab || root._pfTab || "overview";
    pendingTab = null;
    renderProfile(root, d, { self: true, uid: null, pid: "pfm" });
    if (keep !== "overview") selectTab(root, keep);
  }
  /* navigateTo('profile', onglet) — app.js : l'onglet demandé, dès que le profil est là */
  function cvProfileTab(tab) {
    const root = $("pf-me");
    if (root && root._pf && root.querySelector(`[role="tab"][data-tab="${tab}"]`)) selectTab(root, tab, true, true);
    else pendingTab = tab;
  }

  /* ═══ COMMUNAUTÉ ════════════════════════════════════════════════════════════ */
  let commSeq = 0, memSeq = 0, memNav = false;
  async function initCommunityPage() {
    const grid = $("community-grid"), detail = $("community-detail"), head = $("community-head"), view = $("view-community");
    if (!grid) return;
    const seq = ++commSeq;
    memSeq++;
    memNav = false;
    if (view) view.classList.remove("is-member");
    if (detail) detail.classList.add("hidden");
    if (head) head.classList.remove("hidden");
    grid.style.display = "";
    grid.innerHTML = cvsSkeleton("people", 6);
    let users;
    try { users = await API.users(); }
    catch (e) {
      cvsStateInto(grid, { kind: "error", title: tr("Communauté indisponible"), text: tr("La liste des membres n'a pas pu être chargée."), action: tr("Réessayer"), admin: String((e && e.message) || e) }, initCommunityPage);
      return;
    }
    if (seq !== commSeq) return;
    const members = visibleMembers(users, Auth.user);
    if (!members.length) { cvsStateInto(grid, { icon: "users", title: tr("Aucun autre membre pour l'instant"), text: tr("Les comptes de la famille apparaîtront ici.") }); return; }
    const sub = $("comm-sub"); if (sub) sub.textContent = trn(members.length, "{n} membre et ce qu'ils regardent.", "{n} membres et ce qu'ils regardent.");
    // Présence « en train de regarder » (opt-in côté serveur, sans soi-même)
    const watching = {};
    try { const w = await _withTimeout(API.nowWatching(), 2500); ((w && w.watching) || []).forEach(x => { watching[x.username] = x; }); } catch (_) {}
    if (seq !== commSeq) return;
    grid.innerHTML = members.map(u => {
      const name = u.display_name || u.username;
      const w = watching[u.username];
      const status = w
        ? `<span class="community-card-now is-live"><span class="cvs-live-dot" aria-hidden="true"></span>${E(tr("Regarde {title}", { title: w.label }))}</span>`
        : `<span class="community-card-now" data-recent></span>`;
      return `<button type="button" class="community-card" role="listitem" data-uid="${u.id}" aria-label="${E(tr("Profil de {name}", { name }))}">
        ${avatarHtml(u, "cvs-avatar--lg community-card-avatar")}
        <span class="community-card-name" data-no-tr>${E(name)}</span>
        <span class="community-card-username">@${E(u.username)}</span>
        ${status}
        <span class="community-card-stats cv-tnum" data-stats><span class="cv-skel cvs-skel-line"></span></span>
      </button>`;
    }).join("");
    grid.querySelectorAll(".community-card").forEach(card => {
      const u = members.find(x => String(x.id) === card.dataset.uid);
      card.addEventListener("click", () => showMember(u.id, u, watching[u.username]));
    });
    // Chiffres (dédoublonnés côté serveur) et dernier titre vu : en parallèle
    members.forEach(u => {
      _withTimeout(API.userStats(u.id), 6000).then(r => {
        if (seq !== commSeq) return;
        const card = grid.querySelector(`.community-card[data-uid="${u.id}"]`); if (!card) return;
        const st = (r && r.stats) || null;
        const box = card.querySelector("[data-stats]");
        const n = (v, one, many) => `<span><b>${nf(v)}</b> ${pl(v, one, many)}</span>`;
        if (box) box.innerHTML = st ? `${n(st.movies_count, "film", "films")}${n(st.episodes_count, "épisode", "épisodes")}<span><b>${hrs(st.total_hours)}</b> h</span>` : "";
        const rec = card.querySelector("[data-recent]");
        const last = st && (st.recent || []).find(x => x && (x.series_title || x.title));
        if (rec) rec.textContent = last ? tr("Vu récemment : {title}", { title: last.series_title || last.title }) : (u.bio || tr("Pas encore d'activité"));
      }).catch(() => {});
    });
  }
  function memberGrid() {
    const view = $("view-community"), grid = $("community-grid"), detail = $("community-detail"), head = $("community-head");
    memSeq++;
    if (view) view.classList.remove("is-member");
    if (detail) detail.classList.add("hidden");
    if (grid) grid.style.display = "";
    if (head) head.classList.remove("hidden");
    if (view) view.scrollTop = 0;
  }
  async function showMember(uid, user, live) {
    const view = $("view-community"), grid = $("community-grid"), detail = $("community-detail"), head = $("community-head");
    const root = $("pf-member");
    if (!detail || !root) return;
    const seq = ++memSeq;
    if (grid) grid.style.display = "none";
    if (head) head.classList.add("hidden");
    detail.classList.remove("hidden");
    if (view) { view.classList.add("is-member"); view.scrollTop = 0; }
    root._pf = null;
    root.innerHTML = skeletonHtml(user);
    // Retour du navigateur / touche Retour = revenir à la grille (sous-page empilée)
    if (!memNav && window.navPush && !window._navApplying) {
      window.navPush(() => { memNav = false; memberGrid(); });
      memNav = true;
    }
    let d;
    try { d = await API.profileFull(uid); }
    catch (e) {
      if (seq !== memSeq) return;
      cvsStateInto(root, { kind: "error", title: tr("Profil indisponible"), text: tr("Les chiffres de ce membre n'ont pas pu être chargés."), action: tr("Réessayer"), admin: String((e && e.message) || e) }, () => showMember(uid, user, live));
      return;
    }
    if (seq !== memSeq) return;
    renderProfile(root, d, { self: false, uid, pid: "pfo", live });
    // La carte cliquée vient de disparaître : le focus va au 1er onglet (clavier, TV).
    // Retour = flèche de la barre du haut, bouton Retour du navigateur ou télécommande.
    const first = root.querySelector('[role="tab"]');
    if (first) try { first.focus({ preventScroll: true }); } catch (_) {}
  }

  /* ═══ BILAN EN RÉCIT ════════════════════════════════════════════════════════
     Diapositives au format 9:16 (plein écran sur téléphone, carte centrée
     ailleurs) ; barres de progression façon « story » (7 s par diapositive,
     pause au maintien, Espace ou bouton) ; aucune lecture automatique quand le
     mouvement est réduit. Une entrée d'historique : Retour ferme le récit. */
  const PER = {
    last4: { chip: "4 jours", mine: "tes 4 derniers jours", of: "de ces 4 jours", prev: "aux 4 jours précédents", same: "les 4 jours précédents", word: "ces 4 derniers jours" },
    week:  { chip: "7 jours", mine: "ta semaine", of: "de la semaine", prev: "à la semaine précédente", same: "la semaine précédente", word: "ces 7 derniers jours" },
    month: { chip: "Mois", mine: "ton mois", of: "du mois", prev: "au mois dernier", same: "le mois dernier", word: "ce mois-ci" },
    year:  { chip: "Année", mine: "ton année", of: "de l'année", prev: "à l'an dernier", same: "l'an dernier", word: "cette année" },
  };
  const DAYPART = {
    soiree:     [IC.sunset, "Tu es du soir", "La soirée, c'est séance."],
    nuit:       [IC.moon, "Tu es un oiseau de nuit", "Les meilleures histoires se regardent tard."],
    matin:      [IC.coffee, "Tu es du matin", "Un épisode avec le café ?"],
    apres_midi: [IC.sun, "Tu es de l'après-midi", "Séance de l'après-midi, ta spécialité."],
  };
  const ST = { d: null, slides: [], i: 0, paused: false, nav: false, opener: null, holdT: 0, held: false, swallow: false };

  async function showRecap(period) {
    if (!PER[period]) period = "month";
    let d;
    try { d = await API.myRecap(period); }
    catch (_) { toast(tr("Le bilan n'a pas pu être chargé. Réessaie dans un instant."), "error"); return; }
    if (!d || !d.has_data) { toast(tr("Pas encore assez d'activité pour le bilan « {period} ».", { period: tr(PER[period].chip) })); return; }
    try { if (typeof _recapKey === "function") localStorage.setItem(_recapKey(), String(Math.floor(Date.now() / 1000))); } catch (_) {}
    openStory(d);
  }
  /* « Mon bilan » : le mois en cours, sinon l'année, sinon la semaine. */
  async function openBestRecap() {
    for (const p of ["month", "year", "week", "last4"]) {
      let d;
      try { d = await API.myRecap(p); }
      catch (_) { toast(tr("Le bilan n'a pas pu être chargé. Réessaie dans un instant."), "error"); return; }
      if (d && d.has_data) { openStory(d); return; }
    }
    toast(tr("Pas encore de bilan : regarde un film ou quelques épisodes, il se remplira tout seul."));
  }

  /* ── Diapositives ─────────────────────────────────────────────────────────── */
  function chartHtml(d) {
    let bars;
    if (d.period === "year") bars = (d.by_month || []).map(x => ({ v: +x.minutes || 0, l: MOIS_C[x.month - 1], lab: cap(MOIS[x.month - 1]) }));
    else bars = (d.by_day || []).map(x => {
      const dt = new Date(x.day + "T12:00:00");
      return { v: +x.minutes || 0, l: d.period === "month" ? String(dt.getDate()) : cap(JOURS[dt.getDay()]).slice(0, 3), lab: dayDate(dt) };
    });
    if (!bars.length || !bars.some(b => b.v)) return "";
    const max = Math.max(...bars.map(b => b.v)) || 1;
    const peak = bars.reduce((a, b, i) => (b.v > bars[a].v ? i : a), 0);
    const lbl = i => bars.length <= 12 || i === 0 || i === bars.length - 1 || i === peak;
    return `<div class="bl-chart" role="img" aria-label="${E(tr(d.period === "year" ? "Temps par mois ; le plus : {top}, {d}" : "Temps par jour ; le plus : {top}, {d}", { top: bars[peak].lab, d: dur(bars[peak].v * 60) }))}">
      ${bars.map((b, i) => `<span class="bl-chart__col${i === peak ? " is-peak" : ""}" style="--p:${Math.max(b.v ? .04 : 0, b.v / max).toFixed(3)};--i:${i}"><span class="bl-chart__bar"></span><span class="bl-chart__l">${lbl(i) ? E(b.l) : ""}</span></span>`).join("")}
    </div>`;
  }
  function weekHtml(d) {
    const w = (d.weekday_minutes || []).map(v => +v || 0);
    if (w.length !== 7 || !w.some(Boolean)) return "";
    const max = Math.max(...w) || 1, best = w.indexOf(max);
    return `<div class="bl-week" role="img" aria-label="${E(tr("Temps par jour de la semaine ; le plus : {day}", { day: cap(JOURS[(best + 1) % 7]) }))}">${w.map((v, i) => `<span class="bl-week__col${i === best ? " is-peak" : ""}" style="--p:${Math.max(v ? .05 : 0, v / max).toFixed(3)};--i:${i}"><span class="bl-week__bar"></span><span class="bl-week__l">${SEM[i]}</span></span>`).join("")}</div>`;
  }
  function buildSlides(d) {
    const u = Object.assign({}, d.user || {}, (typeof Auth !== "undefined" && Auth.user) || {});
    const name = u.display_name || u.username || "";
    const P = PER[d.period] || PER.month;
    const S = [];
    const tops = d.top_series || [], films = d.top_movies || [], genres = d.top_genres || [];
    const posters = [...new Set([...tops.map(s => s.poster), ...films.map(m => m.poster_path), d.binge && d.binge.poster].filter(Boolean))];
    const since = new Date((d.since || Date.now() / 1000) * 1000);
    const intro = d.period === "month" ? tr("ton mois de {month}", { month: MOIS[since.getMonth()] }) : d.period === "year" ? tr("ton année {year}", { year: since.getFullYear() }) : tr(P.mine);
    const word = tr(P.word);

    // 1. Ouverture : mosaïque d'affiches
    // Mosaïque 5 × 6 : les affiches mélangées (tirage déterministe), passe après passe
    const tiles = [];
    if (posters.length >= 3) {
      let seed = 7;
      const rnd = () => (seed = (seed * 9301 + 49297) % 233280) / 233280;
      while (tiles.length < 30) {
        const pass = posters.slice();
        for (let k = pass.length - 1; k > 0; k--) { const j = Math.floor(rnd() * (k + 1)); [pass[k], pass[j]] = [pass[j], pass[k]]; }
        tiles.push(...pass);
      }
      tiles.length = 30;
    }
    S.push({ key: "open", label: tr("Ouverture"), art: d.hero_backdrop, dur: 6000, html: `
      ${tiles.length ? `<div class="bl-mosaic" aria-hidden="true">${tiles.map(p => `<img src="${E(img(p, "w342"))}" alt="" decoding="async" onerror="this.style.visibility='hidden'">`).join("")}</div>`
        : (d.hero_backdrop ? `<div class="bl-art" aria-hidden="true"><img src="${E(img(d.hero_backdrop, "w1280"))}" alt=""></div>` : `<div class="bl-glow" aria-hidden="true"></div>`)}
      <div class="bl-shade" aria-hidden="true"></div>
      <div class="bl-content bl-content--end">
        <p class="bl-kicker">${E(tr("Ton bilan · {label}", { label: d.label }))}</p>
        <h2 class="bl-display">${E(name)},<br>${E(tr("voici {what}", { what: intro }))}</h2>
        <p class="bl-lead">${trn(d.plays_count, "{n} titre terminé, {h} h d'histoires. On rembobine ?", "{n} titres terminés, {h} h d'histoires. On rembobine ?", { n: nf(d.plays_count), h: hrs(d.total_hours) })}</p>
        <p class="bl-hint">${isTv() ? tr("OK ou → pour continuer") : tr("Touchez à droite ou appuyez sur → pour continuer")}</p>
      </div>` });

    // 2. Temps passé
    const mins = +d.total_minutes || 0;
    const fun = mins >= 2880 ? tr("Plus de {n} jours entiers, non-stop.", { n: nf(Math.floor(mins / 1440)) }) : mins >= 1440 ? tr("Plus d'une journée entière, non-stop.") : mins >= 220 ? tr("L'équivalent de {n} films de cinéma.", { n: nf(Math.round(mins / 110)) }) : "";
    const prev = +d.prev_total_hours || 0, cur = +d.total_hours || 0;
    let delta = "";
    if (prev > 0 && cur > 0) {
      const pct = Math.round((cur / prev - 1) * 100);
      delta = pct === 0 ? tr("Autant que {period}", { period: tr(P.same) }) : tr("{sign}{n} % par rapport {period}", { sign: pct > 0 ? "+" : "−", n: nf(Math.abs(pct)), period: tr(P.prev) });
    }
    S.push({ key: "time", label: tr("Temps passé"), art: d.hero_backdrop, dur: 7500, html: `
      <div class="bl-glow" aria-hidden="true"></div>
      <div class="bl-content">
        <p class="bl-kicker">${tr("Temps passé devant l'écran")}</p>
        <p class="bl-big cv-tnum"><span data-count="${cur}" data-dec="${cur < 10 ? 1 : 0}">${hrs(cur)}</span><span class="bl-big__u">h</span></p>
        <p class="bl-lead">${tr("de films et de séries {period}, soit {minutes}.", { period: E(word), minutes: `<b>${nf(mins)} minutes</b>` })}</p>
        ${fun ? `<p class="bl-note">${E(fun)}</p>` : ""}
        ${delta ? `<p class="bl-delta${delta.startsWith("−") ? " is-down" : ""}">${IC.trend}<span>${E(delta)}</span></p>` : ""}
        ${chartHtml(d)}
      </div>` });

    // 3. Films
    if (d.movies_count > 0) {
      const rew = films.filter(m => m.times >= 2);
      const most = rew.slice().sort((a, b) => b.times - a.times)[0];
      S.push({ key: "films", label: tr("Films"), art: (films.find(m => m.backdrop_path) || {}).backdrop_path, dur: 7500, html: `
        <div class="bl-content">
          <p class="bl-kicker">${tr("Tes films")}</p>
          <p class="bl-big bl-big--m cv-tnum"><span data-count="${d.movies_count}">${nf(d.movies_count)}</span></p>
          <p class="bl-lead">${pl(d.movies_count, "film vu", "films vus")} ${E(word)}${rew.length ? trn(rew.length, ", dont {n} revu", ", dont {n} revus", { n: nf(rew.length) }) : ""}.</p>
          <ul class="bl-posters">${films.slice(0, 6).map((m, i) => `<li style="--i:${i}"><span class="bl-posters__art">${ph(m.title)}${m.poster_path ? imgTag(img(m.poster_path, "w342")) : ""}${m.times >= 2 ? `<span class="bl-x cv-tnum">×${nf(m.times)}</span>` : ""}</span><span class="bl-posters__t">${E(m.title)}</span></li>`).join("")}</ul>
          ${most ? `<p class="bl-note">${tr("Le plus revu : {title}, {n} fois.", { title: `<b>${E(most.title)}</b>`, n: nf(most.times) })}</p>` : ""}
        </div>` });
    }

    // 4. Série n°1
    const s1 = tops[0];
    if (s1) {
      const share = d.episodes_count ? Math.round(s1.count / d.episodes_count * 100) : 0;
      S.push({ key: "top", label: tr("Ta série numéro un"), art: s1.backdrop_path || s1.poster, dur: 7000, html: `
        ${s1.backdrop_path ? `<div class="bl-art" aria-hidden="true"><img src="${E(img(s1.backdrop_path, "w1280"))}" alt=""></div>` : `<div class="bl-glow bl-glow--gold" aria-hidden="true"></div>`}
        <div class="bl-shade" aria-hidden="true"></div>
        <div class="bl-content bl-content--end">
          ${s1.poster ? `<span class="bl-cover-poster">${imgTag(img(s1.poster, "w342"))}</span>` : ""}
          <p class="bl-kicker">${E(tr("Ta série {period}", { period: tr(P.of) }))}</p>
          <h2 class="bl-title">${E(s1.title)}</h2>
          <p class="bl-lead"><b>${nf(s1.count)} ${pl(s1.count, "épisode", "épisodes")}</b>${share >= 20 && tops.length > 1 ? ` · ${tr("{n} % de tes épisodes", { n: nf(share) })}` : ""}${s1.plays > s1.count ? ` · ${tr("certains revus")}` : ""}</p>
        </div>` });
    }

    // 5. Classement des séries
    if (tops.length >= 2) {
      S.push({ key: "series", label: tr("Tes séries"), art: (tops[1] || {}).backdrop_path, dur: 7500, html: `
        <div class="bl-glow" aria-hidden="true"></div>
        <div class="bl-content">
          <p class="bl-kicker">${tr("Tes séries")}</p>
          <h2 class="bl-h"><span class="cv-tnum" data-count="${d.episodes_count}">${nf(d.episodes_count)}</span> ${pl(d.episodes_count, "épisode", "épisodes")}<br>${trn(d.series_count, "dans {n} série", "dans {n} séries", { n: nf(d.series_count) })}</h2>
          <ol class="bl-rank">${tops.slice(0, 5).map((s, i) => `<li style="--i:${i}"><span class="bl-rank__n cv-tnum">${i + 1}</span><span class="bl-rank__art">${ph(s.title)}${s.poster ? imgTag(img(s.poster, "w185")) : ""}</span><span class="bl-rank__t">${E(s.title)}</span><span class="bl-rank__v cv-tnum">${tr("{n} ép.", { n: nf(s.count) })}</span></li>`).join("")}</ol>
          ${d.new_series ? `<p class="bl-note">${trn(d.new_series, "{n} nouvelle série découverte", "{n} nouvelles séries découvertes", { n: nf(d.new_series) })} ${E(word)}.</p>` : ""}
        </div>` });
    }

    // 6. Genres
    if (genres.length) {
      const gmax = Math.max(...genres.map(g => +g.count || 0)) || 1;
      S.push({ key: "genres", label: tr("Tes genres"), art: "", dur: 7000, html: `
        <div class="bl-glow bl-glow--gold" aria-hidden="true"></div>
        <div class="bl-content">
          <p class="bl-kicker">${tr("Tes genres")}</p>
          <h2 class="bl-h">${E(tr("Ton genre {period} :", { period: tr(P.of) }))}<br><em>${E(genres[0].name)}</em></h2>
          <ol class="bl-gbars">${genres.slice(0, 5).map((g, i) => `<li style="--p:${((+g.count || 0) / gmax).toFixed(3)};--i:${i}"><span class="bl-gbars__n">${E(g.name)}</span><span class="bl-gbars__v cv-tnum">${tr("{n} %", { n: nf(g.pct) })}</span><span class="bl-gbars__bar"><i></i></span></li>`).join("")}</ol>
          <p class="bl-note">${tr("Part des titres regardés {period} dans chaque genre.", { period: E(word) })}</p>
        </div>` });
    }

    // 7. Habitudes
    const dp = d.dayparts || {};
    const dpk = Object.keys(DAYPART).sort((a, b) => (dp[b] || 0) - (dp[a] || 0))[0];
    if ((d.plays_count || 0) >= 2 && dpk && dp[dpk]) {
      const [ic, t, s] = DAYPART[dpk];
      S.push({ key: "habits", label: tr("Tes habitudes"), art: "", dur: 7000, html: `
        <div class="bl-glow" aria-hidden="true"></div>
        <div class="bl-content">
          <span class="bl-persona" aria-hidden="true">${ic}</span>
          <p class="bl-kicker">${tr("Tes habitudes")}</p>
          <h2 class="bl-h">${E(tr(t))}</h2>
          <p class="bl-lead">${E(tr(s))}${d.peak_hour != null ? ` ${tr("C'est vers {hour} que tu lances le plus souvent un titre.", { hour: `<b>${EN ? `${(+d.peak_hour % 12) || 12} ${+d.peak_hour < 12 ? "AM" : "PM"}` : `${d.peak_hour} h`}</b>` })}` : ""}</p>
          ${weekHtml(d)}
          ${d.best_day ? `<p class="bl-note">${tr("Ton jour préféré : {day}.", { day: `<b>${E(d.best_day)}</b>` })}</p>` : ""}
        </div>` });
    }

    // 8. Rythme : jours actifs, série de jours, marathon
    if (d.days_active) {
      const b = d.binge;
      const bd = b ? new Date(b.day + "T12:00:00") : null;
      S.push({ key: "rhythm", label: tr("Ton rythme"), art: b ? (b.backdrop_path || b.poster) : "", dur: 7500, html: `
        <div class="bl-glow bl-glow--gold" aria-hidden="true"></div>
        <div class="bl-content">
          <p class="bl-kicker">${tr("Ton rythme")}</p>
          <div class="bl-duo">
            <div class="bl-duo__c"><span class="bl-num cv-tnum" data-count="${d.days_active}">${nf(d.days_active)}</span><span class="bl-duo__l">${trn(d.days_active, "jour actif sur {t}", "jours actifs sur {t}", { t: nf(d.period_days) })}</span></div>
            <div class="bl-duo__c"><span class="bl-num cv-tnum" data-count="${d.longest_streak}">${nf(d.longest_streak)}</span><span class="bl-duo__l">${trn(d.longest_streak, "jour d'affilée, ton record", "jours d'affilée, ton record")}</span></div>
          </div>
          ${b ? `<div class="bl-binge"><span class="bl-binge__art">${ph(b.title)}${b.poster ? imgTag(img(b.poster, "w342")) : ""}</span>
            <p class="bl-binge__txt"><span class="bl-binge__k">${tr("Ton plus gros marathon")}</span><b>${tr("{n} épisodes de {title}", { n: nf(b.count), title: E(b.title) })}</b><span>${E(tr("le {date}", { date: dayDate(bd) }))}</span></p></div>` : ""}
        </div>` });
    }

    // 9. Résumé à partager
    const g0 = genres[0], f0 = films[0];
    const cells = [[tr("Temps passé"), tr("{n} h", { n: hrs(d.total_hours) })], [pl(d.movies_count, "Film", "Films"), nf(d.movies_count)],
                   [pl(d.episodes_count, "Épisode", "Épisodes"), nf(d.episodes_count)], [pl(d.series_count, "Série", "Séries"), nf(d.series_count)],
                   [tr("Genre n°1"), g0 ? g0.name : "—"], [tr("Jour préféré"), d.best_day || "—"]];
    const av = u.avatar_url ? `<span class="bl-sum__av has-img" style="background-image:url('${E(u.avatar_url)}')" aria-hidden="true"></span>`
      : `<span class="bl-sum__av" style="--h:${cvsHue(u.username || name)}" aria-hidden="true">${E(cvsInitials(name || "?"))}</span>`;
    S.push({ key: "sum", label: tr("Ton résumé"), art: d.hero_backdrop, dur: 0, html: `
      <div class="bl-glow bl-glow--gold" aria-hidden="true"></div>
      <div class="bl-content bl-sum">
        <p class="bl-kicker">${E(tr("Ton bilan · {label}", { label: d.label }))}</p>
        <p class="bl-sum__who">${av}<span>${E(name)}</span></p>
        <dl class="bl-sum__grid">${cells.map(([k, v]) => `<div><dt>${E(k)}</dt><dd class="cv-tnum">${E(v)}</dd></div>`).join("")}</dl>
        <div class="bl-sum__tops">
          ${s1 ? `<div class="bl-sum__top"><span class="bl-sum__art">${ph(s1.title)}${s1.poster ? imgTag(img(s1.poster, "w185")) : ""}</span><span><span class="bl-sum__k">${tr("Série n°1")}</span><span class="bl-sum__t">${E(s1.title)}</span></span></div>` : ""}
          ${f0 ? `<div class="bl-sum__top"><span class="bl-sum__art">${ph(f0.title)}${f0.poster_path ? imgTag(img(f0.poster_path, "w185")) : ""}</span><span><span class="bl-sum__k">${tr("Film n°1")}</span><span class="bl-sum__t">${E(f0.title)}</span></span></div>` : ""}
        </div>
        <div class="bl-actions">
          <button type="button" class="cv-btn cv-btn--play" data-act="share">${IC.share}<span>${tr("Partager")}</span></button>
          <button type="button" class="cv-btn cv-btn--secondary" data-act="replay">${IC.replay}<span>${tr("Revoir")}</span></button>
        </div>
        <div class="bl-periods" role="group" aria-label="${tr("Autres bilans")}">${Object.keys(PER).map(p => `<button type="button" class="cv-chip" data-period="${p}" aria-pressed="${p === d.period}">${E(tr(PER[p].chip))}</button>`).join("")}</div>
      </div>` });
    return S;
  }

  /* ── Moteur du récit ──────────────────────────────────────────────────────── */
  function storyEl() { return $("recap-modal"); }
  function storyOpen() { const el = storyEl(); return !!(el && el.classList.contains("bl") && !el.classList.contains("hidden")); }
  function frameHtml(d, slides) {
    return `<div class="bl-bg" aria-hidden="true"><img class="bl-bg__img" alt=""></div>
      <button type="button" class="bl-side bl-side--prev" data-act="prev" tabindex="-1" aria-label="${tr("Diapositive précédente")}">${IC.back}</button>
      <div class="bl-frame">
        <div class="bl-stage" tabindex="0" aria-roledescription="${tr("récit")}">
          ${slides.map((s, i) => `<section class="bl-slide bl-slide--${s.key}" data-i="${i}" aria-label="${E(s.label)}" aria-hidden="true" inert>${s.html}</section>`).join("")}
        </div>
        <div class="bl-top">
          <div class="bl-segs" aria-hidden="true">${slides.map(() => `<span class="bl-seg"><i></i></span>`).join("")}</div>
          <div class="bl-bar">
            <span class="bl-brand"><img class="bl-brand__logo" src="/static/cinevault-mark.png" alt="">CinéVault</span>
            <button type="button" class="bl-ic" data-act="pause" aria-label="${tr("Mettre en pause")}" aria-pressed="false">${IC.pause}</button>
            <button type="button" class="bl-ic" data-act="close" aria-label="${tr("Fermer le bilan")}">${IC.close}</button>
          </div>
        </div>
        <p class="bl-sr cv-sr-only" aria-live="polite"></p>
      </div>
      <button type="button" class="bl-side bl-side--next" data-act="next" tabindex="-1" aria-label="${tr("Diapositive suivante")}">${IC.next}</button>`;
  }
  function openStory(d) {
    const el = storyEl(); if (!el) return;
    const wasOpen = storyOpen();
    ST.d = d; ST.slides = buildSlides(d); ST.i = 0;
    if (!wasOpen) ST.opener = document.activeElement;
    const still = reduced();
    ST.paused = still;
    el.className = "bl" + (still ? " is-static is-paused" : "") + (wasOpen ? " is-open" : "");
    el.setAttribute("role", "dialog");
    el.setAttribute("aria-modal", "true");
    el.setAttribute("aria-label", tr("Ton bilan · {label}", { label: d.label }));
    el.innerHTML = frameHtml(d, ST.slides);
    document.body.classList.add("cv-modal-open");
    ["main", "sidebar"].forEach(id => { const x = $(id); if (x) x.inert = true; });
    document.querySelectorAll(".cv-tabbar").forEach(x => { x.inert = true; });
    if (!wasOpen) requestAnimationFrame(() => el.classList.add("is-open"));
    bindStory(el);
    storyGo(0);
    if (!wasOpen && window.navPush && !window._navApplying) { window.navPush(() => closeStory(true)); ST.nav = true; }
    setTimeout(() => { const s = el.querySelector(".bl-stage"); if (s) try { s.focus({ preventScroll: true }); } catch (_) {} }, 40);
  }
  function closeStory(fromHistory) {
    if (ST.nav && !fromHistory && !window._navApplying && window.navBack) { ST.nav = false; window.navBack(); return; }
    ST.nav = false;
    const el = storyEl(); if (!el) return;
    clearTimeout(ST.holdT);
    el.classList.remove("is-open");
    ["main", "sidebar"].forEach(id => { const x = $(id); if (x) x.inert = false; });
    document.querySelectorAll(".cv-tabbar").forEach(x => { x.inert = false; });
    if (!document.querySelector(".cv-search-panel.so-visible, .cvs-dialog-veil")) document.body.classList.remove("cv-modal-open");
    setTimeout(() => { if (!el.classList.contains("is-open")) { el.classList.add("hidden"); el.innerHTML = ""; } }, reduced() ? 0 : 240);
    const op = ST.opener; ST.opener = null;
    if (op && op.isConnected && typeof op.focus === "function") try { op.focus({ preventScroll: true }); } catch (_) {}
  }
  function storyGo(i) {
    const el = storyEl(); if (!el || !ST.slides.length) return;
    const n = ST.slides.length;
    i = Math.max(0, Math.min(n - 1, i));
    ST.i = i;
    el.querySelectorAll(".bl-slide").forEach((s, k) => {
      const on = k === i;
      s.classList.toggle("is-active", on);
      s.classList.toggle("is-past", k < i);
      s.classList.remove("is-in");
      s.setAttribute("aria-hidden", on ? "false" : "true");
      s.inert = !on;
    });
    const segs = el.querySelectorAll(".bl-seg");
    segs.forEach((g, k) => { g.classList.toggle("is-done", k < i); g.classList.remove("is-cur"); });
    const s = ST.slides[i], seg = segs[i];
    if (seg) {
      seg.style.setProperty("--bl-dur", `${s.dur || 7000}ms`);
      seg.classList.toggle("is-final", !s.dur);
      void seg.offsetWidth;                     // relance l'animation de remplissage
      seg.classList.add("is-cur");
    }
    el.classList.toggle("is-first", i === 0);
    el.classList.toggle("is-last", i === n - 1);
    const bg = el.querySelector(".bl-bg__img");
    const src = s.art ? img(s.art, "w780") : "";
    if (bg && bg.dataset.src !== src) {
      bg.classList.remove("is-on");
      bg.dataset.src = src;
      if (src) { bg.onload = () => { if (bg.dataset.src === src) bg.classList.add("is-on"); }; bg.src = src; }
    }
    const sr = el.querySelector(".bl-sr");
    if (sr) sr.textContent = tr("{label}, {i} sur {n}", { label: s.label, i: i + 1, n });
    const stage = el.querySelector(".bl-stage");
    if (stage) stage.setAttribute("aria-label", tr("{label} ({i} sur {n})", { label: s.label, i: i + 1, n }));
    requestAnimationFrame(() => {
      const cur = el.querySelector(`.bl-slide[data-i="${i}"]`);
      if (cur) { cur.classList.add("is-in"); countUp(cur); }
    });
  }
  const storyNext = () => { if (ST.i < ST.slides.length - 1) storyGo(ST.i + 1); };
  const storyPrev = () => storyGo(ST.i - 1);
  function storyPause(on) {
    const el = storyEl(); if (!el) return;
    if (el.classList.contains("is-static")) return;          // mouvement réduit : jamais d'avance auto
    ST.paused = on == null ? !ST.paused : !!on;
    el.classList.toggle("is-paused", ST.paused);
    const b = el.querySelector('[data-act="pause"]');
    if (b) {
      b.setAttribute("aria-pressed", String(ST.paused));
      b.setAttribute("aria-label", ST.paused ? tr("Reprendre la lecture") : tr("Mettre en pause"));
      b.innerHTML = ST.paused ? IC.play : IC.pause;
    }
  }
  function countUp(root) {
    root.querySelectorAll("[data-count]").forEach(el => {
      if (el._done) return;
      el._done = true;
      const target = +el.dataset.count || 0, dec = +el.dataset.dec || 0;
      const fmt = v => (dec ? v.toLocaleString(LOC, { minimumFractionDigits: dec, maximumFractionDigits: dec }) : Math.round(v).toLocaleString(LOC));
      if (reduced() || !target) { el.textContent = fmt(target); return; }
      const t0 = performance.now(), D = 1100;
      const step = now => {
        const t = Math.min(1, (now - t0) / D);
        el.textContent = fmt(t < 1 ? target * (1 - Math.pow(1 - t, 3)) : target);
        if (t < 1) requestAnimationFrame(step);
      };
      requestAnimationFrame(step);
    });
  }
  function bindStory(el) {
    if (el._blBound) return;
    el._blBound = true;
    el.addEventListener("animationend", e => {
      if (!e.target.matches || !e.target.matches(".bl-seg.is-cur > i")) return;
      if (ST.paused || el.classList.contains("is-holding") || el.classList.contains("is-static")) return;
      if (e.target.parentElement.classList.contains("is-final")) return;
      storyNext();
    });
    el.addEventListener("click", e => {
      const t = e.target;
      const act = t.closest("[data-act]");
      if (act && el.contains(act)) {
        const a = act.dataset.act;
        if (a === "close") closeStory();
        else if (a === "pause") storyPause();
        else if (a === "next") storyNext();
        else if (a === "prev") storyPrev();
        else if (a === "replay") { storyGo(0); storyPause(false); }
        else if (a === "share") shareStory(act);
        return;
      }
      const per = t.closest("[data-period]");
      if (per && el.contains(per)) { if (ST.d && per.dataset.period !== ST.d.period) showRecap(per.dataset.period); return; }
      if (ST.swallow) { ST.swallow = false; return; }
      const stage = t.closest(".bl-stage");
      if (stage) {
        if (t.closest("button, a")) return;
        const r = stage.getBoundingClientRect();
        if (e.clientX - r.left < r.width * .3) storyPrev(); else storyNext();
        return;
      }
      if (!t.closest(".bl-frame, .bl-side")) closeStory();      // clic hors de la carte
    });
    // Maintenir le doigt / le clic = pause (comme une story)
    el.addEventListener("pointerdown", e => {
      if (!e.target.closest(".bl-stage") || e.target.closest("button, a")) return;
      clearTimeout(ST.holdT);
      ST.held = false;
      ST.holdT = setTimeout(() => { ST.held = true; el.classList.add("is-holding"); }, 260);
    });
    const release = () => {
      clearTimeout(ST.holdT);
      if (ST.held) { ST.held = false; ST.swallow = true; el.classList.remove("is-holding"); }
    };
    el.addEventListener("pointerup", release);
    el.addEventListener("pointercancel", release);
    el.addEventListener("pointerleave", release);
  }
  // Clavier et télécommande — écouteur en CAPTURE sur window, actif seulement quand le
  // récit est ouvert : ←/→ changent de diapositive même sur TV (tv-nav se contente de
  // déplacer le focus), Échap / Retour ferment, Espace met en pause.
  window.addEventListener("keydown", e => {
    if (!storyOpen() || e.altKey || e.ctrlKey || e.metaKey) return;
    const el = storyEl(), k = e.key, t = e.target;
    const stop = () => { e.preventDefault(); e.stopImmediatePropagation(); };
    const inField = t && /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName);
    const onBtn = t && t.closest && t.closest("button") && !(t.classList && t.classList.contains("bl-stage"));
    const inActions = t && t.closest && t.closest(".bl-actions, .bl-periods");
    if (k === "Escape" || k === "BrowserBack" || k === "GoBack" || e.keyCode === 461 || e.keyCode === 10009 || (k === "Backspace" && !inField)) { stop(); closeStory(); return; }
    if (k === "MediaTrackNext" || (!inActions && (k === "ArrowRight" || k === "PageDown"))) { stop(); storyNext(); return; }
    if (k === "MediaTrackPrevious" || (!inActions && (k === "ArrowLeft" || k === "PageUp"))) { stop(); storyPrev(); return; }
    if (k === "MediaPlayPause" || (k === " " && !onBtn)) { stop(); storyPause(); return; }
    if (k === "Enter" && t && t.classList && t.classList.contains("bl-stage")) { stop(); storyNext(); return; }
    if (k === "Tab") {
      const f = [...el.querySelectorAll('button:not([disabled]), [href], [tabindex="0"]')]
        .filter(x => x.tabIndex >= 0 && !x.closest("[inert]") && x.getClientRects().length);
      if (!f.length) return;
      const first = f[0], last = f[f.length - 1];
      if (!el.contains(document.activeElement)) { stop(); first.focus(); }
      else if (e.shiftKey && document.activeElement === first) { stop(); last.focus(); }
      else if (!e.shiftKey && document.activeElement === last) { stop(); first.focus(); }
    }
  }, true);
  document.addEventListener("visibilitychange", () => {
    const el = storyEl();
    if (el && storyOpen()) el.classList.toggle("is-holding", document.hidden);
  });

  /* ── Image à partager (PNG 1080 × 1920, couleurs lues dans les jetons) ─────── */
  const cssVar = n => getComputedStyle(document.documentElement).getPropertyValue(n).trim();
  function rgbOf(c) {
    const h = /^#([0-9a-f]{6})$/i.exec(c);
    if (h) return [0, 2, 4].map(i => parseInt(h[1].slice(i, i + 2), 16));
    const r = /rgba?\(([^)]+)\)/i.exec(c);
    return r ? r[1].split(/[,\s/]+/).slice(0, 3).map(x => +x || 0) : [0, 0, 0];
  }
  function loadImage(src) {
    return new Promise(res => {
      if (!src) { res(null); return; }
      const im = new Image();
      const t = setTimeout(() => res(null), 6000);
      im.onload = () => { clearTimeout(t); res(im); };
      im.onerror = () => { clearTimeout(t); res(null); };
      im.src = src;
    });
  }
  function rrect(g, x, y, w, h, r) {
    g.beginPath();
    if (g.roundRect) g.roundRect(x, y, w, h, r); else g.rect(x, y, w, h);
  }
  function drawCover(g, im, x, y, w, h, r) {
    const s = Math.max(w / im.width, h / im.height), sw = w / s, sh = h / s;
    g.save();
    if (r) { rrect(g, x, y, w, h, r); g.clip(); }
    g.drawImage(im, (im.width - sw) / 2, (im.height - sh) / 2, sw, sh, x, y, w, h);
    g.restore();
  }
  function fitText(g, s, max) {
    s = String(s || "");
    if (g.measureText(s).width <= max) return s;
    while (s.length > 1 && g.measureText(s + "…").width > max) s = s.slice(0, -1);
    return s + "…";
  }
  async function shareImage(d) {
    const W = 1080, H = 1920;
    const c = document.createElement("canvas"); c.width = W; c.height = H;
    const g = c.getContext("2d");
    const col = { bg: cssVar("--cv-bg"), s1: cssVar("--cv-surface-1"), t1: cssVar("--cv-text-1"), t2: cssVar("--cv-text-2"), gold: cssVar("--cv-gold"), acc: cssVar("--cv-accent") };
    const bg = rgbOf(col.bg).join(", ");
    const font = (w, px) => `${w} ${px}px Inter, "Segoe UI", system-ui, sans-serif`;
    const s1 = (d.top_series || [])[0], f1 = (d.top_movies || [])[0];
    const u = Object.assign({}, d.user || {}, (typeof Auth !== "undefined" && Auth.user) || {});
    const [hero, ps, pf] = await Promise.all([
      loadImage(d.hero_backdrop ? img(d.hero_backdrop, "w1280") : ""),
      loadImage(s1 && s1.poster ? img(s1.poster, "w342") : ""),
      loadImage(f1 && f1.poster_path ? img(f1.poster_path, "w342") : ""),
    ]);
    g.fillStyle = col.bg; g.fillRect(0, 0, W, H);
    if (hero) {
      drawCover(g, hero, 0, 0, W, 1080);
      // Un seul dégradé vertical (pas de marche) : haut assombri pour le titre, bas fondu
      const fade = g.createLinearGradient(0, 0, 0, 1080);
      fade.addColorStop(0, `rgba(${bg}, .82)`); fade.addColorStop(.3, `rgba(${bg}, .12)`);
      fade.addColorStop(.55, `rgba(${bg}, .35)`); fade.addColorStop(1, `rgba(${bg}, 1)`);
      g.fillStyle = fade; g.fillRect(0, 0, W, 1080);
    }
    const halo = g.createRadialGradient(W / 2, H, 60, W / 2, H, 900);
    halo.addColorStop(0, `rgba(${rgbOf(col.gold).join(", ")}, .22)`); halo.addColorStop(1, `rgba(${rgbOf(col.gold).join(", ")}, 0)`);
    g.fillStyle = halo; g.fillRect(0, H - 900, W, 900);
    g.textBaseline = "alphabetic";
    try { g.letterSpacing = "6px"; } catch (_) {}
    g.fillStyle = col.gold; g.font = font(700, 34); g.fillText(tr("MON BILAN CINÉVAULT"), 80, 140);
    try { g.letterSpacing = "0px"; } catch (_) {}
    g.fillStyle = col.t1; g.font = font(800, 72); g.fillText(fitText(g, d.label, W - 160), 80, 230);
    g.font = font(800, 250); g.fillText(tr("{n} h", { n: hrs(d.total_hours) }), 68, 920);
    g.fillStyle = col.t2; g.font = font(500, 44); g.fillText(tr("de films et de séries"), 84, 990);
    const cells = [[nf(d.movies_count), pl(d.movies_count, "film", "films")], [nf(d.episodes_count), pl(d.episodes_count, "épisode", "épisodes")],
                   [nf(d.series_count), pl(d.series_count, "série", "séries")], [nf(d.days_active), pl(d.days_active, "jour actif", "jours actifs")]];
    cells.forEach(([n, l], i) => {
      const x = 80 + (i % 2) * 470, y = 1060 + Math.floor(i / 2) * 225;
      g.fillStyle = col.s1; rrect(g, x, y, 450, 195, 28); g.fill();
      g.fillStyle = col.t1; g.font = font(800, 92); g.fillText(n, x + 36, y + 112);
      g.fillStyle = col.t2; g.font = font(600, 36); g.fillText(l, x + 36, y + 164);
    });
    let y = 1575;
    const line = (im, k, v) => {
      if (im) drawCover(g, im, 80, y - 78, 84, 126, 12);
      const x = im ? 196 : 80;
      try { g.letterSpacing = "4px"; } catch (_) {}
      g.fillStyle = col.gold; g.font = font(700, 28); g.fillText(k.toUpperCase(), x, y - 28);
      try { g.letterSpacing = "0px"; } catch (_) {}
      g.fillStyle = col.t1; g.font = font(700, 46); g.fillText(fitText(g, v, W - x - 80), x, y + 28);
      y += 150;
    };
    if (s1) line(ps, tr("Ma série n°1"), `${s1.title} · ${tr("{n} ép.", { n: nf(s1.count) })}`);
    else if ((d.top_genres || [])[0]) line(null, tr("Mon genre n°1"), d.top_genres[0].name);
    if (f1) line(pf, tr("Mon film n°1"), f1.title);
    g.fillStyle = col.t2; g.font = font(600, 32);
    g.fillText(fitText(g, `${u.display_name || u.username || ""} · CinéVault`, W - 160), 80, H - 56);
    return new Promise(res => c.toBlob(b => res(b), "image/png"));
  }
  function shareText(d) {
    const g = (d.top_genres || [])[0], s = (d.top_series || [])[0];
    return [tr("Mon bilan CinéVault — {label}", { label: d.label }),
            `${tr("{n} h", { n: hrs(d.total_hours) })} · ${trn(d.movies_count, "{n} film", "{n} films", { n: nf(d.movies_count) })} · ${trn(d.episodes_count, "{n} épisode", "{n} épisodes", { n: nf(d.episodes_count) })}`,
            s ? tr("Ma série : {title}", { title: s.title }) : "", g ? tr("Mon genre : {name}", { name: g.name }) : ""].filter(Boolean).join("\n");
  }
  async function shareStory(btn) {
    const d = ST.d; if (!d) return;
    storyPause(true);
    if (btn) btn.disabled = true;
    try {
      let blob = null;
      try { blob = await shareImage(d); } catch (_) {}
      const text = shareText(d);
      const fname = `${EN ? "cinevault-recap" : "bilan-cinevault"}-${d.period}-${new Date().toISOString().slice(0, 10)}.png`;
      const file = blob && typeof File === "function" ? new File([blob], fname, { type: "image/png" }) : null;
      if (file && navigator.canShare && navigator.canShare({ files: [file] })) {
        try { await navigator.share({ files: [file], title: tr("Mon bilan CinéVault"), text }); return; }
        catch (e) { if (e && e.name === "AbortError") return; }
      }
      if (blob) {
        const a = document.createElement("a");
        a.href = URL.createObjectURL(blob); a.download = fname;
        document.body.appendChild(a); a.click(); a.remove();
        setTimeout(() => URL.revokeObjectURL(a.href), 4000);
        toast(tr("Image du bilan enregistrée"), "success");
        return;
      }
      await navigator.clipboard.writeText(text);
      toast(tr("Bilan copié dans le presse-papiers"), "success");
    } catch (_) {
      toast(tr("Le partage n'est pas disponible sur cet appareil."), "error");
    } finally { if (btn) btn.disabled = false; }
  }

  /* ── Publication (noms appelés par app.js) ────────────────────────────────── */
  window.initProfilePage = initProfilePage;
  window.initCommunityPage = initCommunityPage;
  window._showCommunityDetail = showMember;
  window.showRecap = showRecap;
  window.cvProfileTab = cvProfileTab;
  window.CvProfile = { openStory, openBestRecap, closeStory, myProfile, shareImage };
})();
