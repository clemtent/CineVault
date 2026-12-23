function _uvEntryState(e) {
  if (e.upcoming) return `<span class="uv-state uv-state--soon">À venir${e.date ? ` · ${esc(_uvDate(e.date))}` : ""}</span>`;
  if (e.in_library) {
    if (e.watched) return `<span class="uv-state uv-state--seen">${_CAT_IC.tick}Vu</span>`;
    if (e.progress > 0.02 && !e.finished) return `<span class="uv-state uv-state--progress">En cours · ${Math.round(e.progress * 100)} %</span>`;
    return `<span class="uv-state uv-state--lib">Dans ta biblio</span>`;
  }
  const blocked = ["pending", "accepted", "not_found", "added"].includes(e.requested);
  return `<button type="button" class="uv-ask" data-uv-ask ${blocked ? "disabled" : ""}>${_CAT_IC.request}${blocked ? "Déjà demandé" : (e.requested === "refused" ? "Redemander" : "Demander")}</button>`;
}
function _uvDate(iso) {
  if (typeof _fmtDate === "function") { const s = _fmtDate(String(iso).slice(0, 10)); if (s) return s; }
  return String(iso).slice(0, 10);
}
function _uvEntryHtml(e, i) {
  const title = e.title || "";
  const img = e.poster_path ? API.imageUrl(e.poster_path, "w342") : "";
  const pct = e.in_library && !e.watched && e.progress > 0.02 && !e.finished ? Math.min(0.92, e.progress) : 0;
  const kind = e.media_type === "tv" ? "Série" : "Film";
  const meta = [e.year || "", kind].filter(Boolean).join(" · ");
  const label = e.label ? String(e.label) : "";
  const st = e.upcoming ? "à venir" : e.in_library ? (e.watched ? "vu" : pct ? "en cours" : "dans ta bibliothèque") : (e.requested === "pending" || e.requested === "accepted" ? "demandé" : "absent de la bibliothèque");
  return `<div class="cv-card cv-card--grid uv-entry${e.in_library ? " is-owned" : " is-missing"}${e.upcoming ? " is-upcoming" : ""}${e.watched ? " is-watched" : ""}" role="listitem" data-pos="${e.position}">
  <a class="cv-card__link" href="#" aria-label="${esc(`N° ${e.position}, ${title}, ${meta}${label ? ", " + label : ""}, ${st}`)}" tabindex="${i === 0 ? 0 : -1}" draggable="false">
    <span class="cv-card__art" style="${_catFallbackVars(title)}">
      <span class="cv-card__fallback${img ? "" : " is-on"}" aria-hidden="true"><span class="cv-card__fallback-t">${esc(title)}</span><span class="cv-card__fallback-c">C</span></span>
      ${img ? `<img class="cv-card__img" src="${img}" alt="" loading="lazy" decoding="async" draggable="false">` : ""}
      <span class="uv-entry__pos cv-tnum" aria-hidden="true">${e.position}</span>
      ${e.upcoming ? `<span class="cv-badge cv-badge--tech cv-card__badge-b uv-entry__soon">À venir</span>` : ""}
      <span class="cv-card__watched${e.watched ? " is-on" : ""}" aria-hidden="true">${_CAT_IC.tick}</span>
      <span class="cv-card__progress${pct ? " is-on" : ""}" style="--p:${pct.toFixed(3)}" aria-hidden="true"></span>
    </span>
    <span class="cv-card__title">${esc(title)}</span>
    <span class="cv-card__meta">${esc(meta)}${label && label!==kind ? `<span class="uv-entry__label"> · ${esc(label)}</span>` : ""}</span>
  </a>
  <div class="uv-entry__state">${_uvEntryState(e)}</div>
</div>`;
}
