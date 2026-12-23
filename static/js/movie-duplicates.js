/* Read-only comparison of physical film copies in the administration panel. */
(() => {
  const settings = document.querySelector('[data-set-id="library"]');
  if (!settings) return;
  const panel = document.createElement("details");
  panel.className = "cv-film-editions cv-movie-duplicates";
  panel.innerHTML = '<summary>Comparer les doublons de films</summary>' +
    '<form class="cat-pin-form"><label>Titre du film<input name="q" type="search" maxlength="120"></label>' +
    '<button type="submit" class="cv-btn cv-btn--secondary">Rechercher</button></form>' +
    '<p role="status"></p><div data-groups></div><button type="button" class="cv-btn cv-btn--secondary" hidden>Afficher la suite</button>';
  settings.append(panel);
  const form = panel.querySelector("form");
  const status = panel.querySelector('[role="status"]');
  const output = panel.querySelector("[data-groups]");
  const more = panel.querySelector("button[hidden]");
  let generation = 0;
  let nextOffset = null;
  let query = "";

  function line(element, type, text) {
    const node = document.createElement(type);
    node.textContent = text;
    element.append(node);
    return node;
  }

  function trackLabel(track) {
    const language = track.vfq ? "VFQ" : track.french ? tr("Français") : track.lang;
    return [language && language !== "und" ? language : "", track.original ? tr("VO") : "",
      track.title, track.channel_layout, track.codec, track.forced ? tr("forcé") : ""].filter(Boolean).join(" · ");
  }

  function copyGroup(group) {
    const item = document.createElement("details");
    item.className = "cv-movie-duplicates__group";
    line(item, "summary", [group.title, group.year || "", group.copies + " copies"].filter(Boolean).join(" · "));
    const content = document.createElement("div");
    content.setAttribute("aria-live", "polite");
    item.append(content);
    item.addEventListener("toggle", async () => {
      if (!item.open || content.hasChildNodes()) return;
      const user = Auth.user?.id;
      content.textContent = "Lecture des métadonnées…";
      try {
        const result = await API.movieLocation(group.path);
        if (!content.isConnected || user !== Auth.user?.id || !_isAdminUser()) return;
        content.textContent = "";
        if (!result.versions?.length) { content.textContent = "Aucune copie accessible."; return; }
        const copies = document.createElement("ul");
        for (const version of result.versions) {
          const copy = document.createElement("li");
          line(copy, "strong", version.filename || version.file_path);
          line(copy, "span", [version.quality, version.hdr, version.codec?.toUpperCase(), version.size].filter(Boolean).join(" · "));
          line(copy, "span", [version.disk, version.folder].filter(Boolean).join(" · "));
          const audio = (version.audio || []).map(trackLabel).filter(Boolean).join(" / ");
          const subtitles = (version.subtitles || []).map(trackLabel).filter(Boolean).join(" / ");
          if (audio) line(copy, "span", "Audio · " + audio);
          if (subtitles) line(copy, "span", tr("Sous-titres intégrés · {list}", {list: subtitles}));
          if (version.metadata_status === "unavailable") line(copy, "span", "Pistes indisponibles.");
          copies.append(copy);
        }
        content.append(copies);
      } catch (_) {
        if (content.isConnected && user === Auth.user?.id) {
          content.textContent = "";
          toast("Impossible de charger les copies. Referme le groupe pour réessayer.", "error");
        }
      }
    });
    return item;
  }

  async function load(reset) {
    if (!_isAdminUser()) return;
    const user = Auth.user?.id;
    const sequence = ++generation;
    const offset = reset ? 0 : nextOffset;
    if (offset == null) return;
    if (reset) {
      query = form.elements.q.value.trim();
      output.replaceChildren();
    }
    status.textContent = "Recherche des copies…";
    more.hidden = true;
    try {
      const data = await API.get("/api/admin/movie-duplicates?" + new URLSearchParams({q: query, offset}));
      if (sequence !== generation || user !== Auth.user?.id || !_isAdminUser()) return;
      nextOffset = data.next_offset;
      output.append(...data.groups.map(copyGroup));
      status.textContent = !output.childElementCount && nextOffset == null ? "Aucun doublon trouvé." : "";
      more.hidden = nextOffset == null;
    } catch (_) {
      if (sequence === generation) status.textContent = "Comparaison indisponible. Réessaie la recherche.";
    }
  }

  panel.addEventListener("toggle", () => { if (panel.open) void load(true); });
  form.addEventListener("submit", event => { event.preventDefault(); void load(true); });
  more.addEventListener("click", () => { void load(false); });
  window.addEventListener("cv:auth-expired", () => { generation++; panel.open = false; output.replaceChildren(); });
})();
