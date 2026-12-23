(() => {
  "use strict";
  const el = id => document.getElementById("personal-" + id);
  const labels = { photo: "Photo", video: tr("Vidéo"), audio: "Audio", document: "Document" };
  const date = new Intl.DateTimeFormat(cvI18n.loc("fr-CA"), { dateStyle: "medium" });
  const number = new Intl.NumberFormat(cvI18n.loc("fr-CA"), { maximumFractionDigits: 1 });
  let libraries = [], selected = "", offset = 0, generation = 0, visit = 0, timer;
  let active = false, bound = false;
  const token = () => typeof Auth !== "undefined" ? Auth.token : null;
  function release() {
    const host = el("media");
    host.querySelectorAll("video,audio").forEach(player => {
      player.pause();
      player.removeAttribute("src");
      player.load();
    });
    host.replaceChildren();
    el("download").removeAttribute("href");
  }
  function closePreview() {
    if (el("preview").open) el("preview").close();
    release();
  }
  function resetList() {
    ++generation;
    offset = 0;
    closePreview();
    el("grid").replaceChildren();
    el("status").textContent = "";
    el("more").hidden = true;
  }
  function preview(item) {
    closePreview();
    el("caption").setAttribute("data-no-tr", "");   // nom de fichier : jamais traduit
    el("caption").textContent = item.name || item.title;
    const tag = { photo: "img", video: "video", audio: "audio" }[item.category];
    if (tag) {
      const media = document.createElement(tag);
      if (tag === "img") media.alt = item.title;
      else { media.controls = true; media.preload = "metadata"; }
      media.addEventListener("error", () => {
        if (media.isConnected) el("media").textContent = tr("Ce format ne peut pas être lu ici. Tu peux télécharger le fichier.");
      }, { once: true });
      media.src = item.url;
      el("media").append(media);
    }
    el("download").href = item.url;
    el("download").download = item.name || "";
    el("preview").showModal();
  }
  function card(item) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "personal-card";
    button.setAttribute("data-no-tr", "");   // noms de fichiers ; le reste est déjà traduit
    const art = document.createElement("span");
    art.className = "personal-art";
    art.textContent = String(item.extension || labels[item.category] || tr("Fichier")).replace(/^\./, "").toUpperCase();
    if (item.category === "photo") {
      const image = document.createElement("img");
      image.alt = "";
      image.loading = "lazy";
      image.decoding = "async";
      image.src = item.url;
      image.addEventListener("error", () => image.remove(), { once: true });
      art.append(image);
    }
    const name = document.createElement("strong");
    name.textContent = item.title || item.name;
    button.title = [item.folder, item.name].filter(Boolean).join(" / ");
    const meta = document.createElement("small");
    const bytes = Number(item.size) || 0;
    const size = bytes >= 1e9 ? tr("{n} Go", { n: number.format(bytes / 1e9) }) : bytes >= 1e6 ? tr("{n} Mo", { n: number.format(bytes / 1e6) }) : tr("{n} ko", { n: number.format(bytes / 1000) });
    meta.textContent = [labels[item.category], item.modified ? date.format(new Date(item.modified * 1000)) : "", size].filter(Boolean).join(" · ");
    button.append(art, name, meta);
    button.addEventListener("click", () => preview(item));
    return button;
  }
  async function load(append = false) {
    if (!active) return;
    clearTimeout(timer);
    if (!append) resetList();
    if (!selected) {
      el("status").textContent = tr("Aucune bibliothèque personnelle accessible à ce compte.");
      return;
    }
    const seq = ++generation, session = token(), id = selected;
    el("more").disabled = true;
    el("status").textContent = tr("Chargement…");
    const params = new URLSearchParams({ limit: "48", offset: String(offset), q: el("search").value.trim(), sort: el("sort").value, category: el("category").value });
    try {
      const data = await API.get("/api/libraries/" + encodeURIComponent(id) + "/items?" + params);
      if (seq !== generation || session !== token()) return;
      const rows = data.items || [];
      const fragment = document.createDocumentFragment();
      for (const item of rows) fragment.append(card(item));
      el("grid").append(fragment);
      offset += rows.length;
      el("status").textContent = data.total ? trn(data.total, "{o} sur {n} fichier", "{o} sur {n} fichiers", { o: offset }) : tr("Aucun fichier pour cette sélection.");
      el("more").hidden = rows.length === 0 || offset >= data.total;
    } catch (error) {
      if (seq !== generation || session !== token()) return;
      if (/^(403|404)\b/.test(String(error.message))) resetList();
      el("status").textContent = tr("Impossible de charger les fichiers. Actualise la bibliothèque pour réessayer.");
    } finally {
      if (seq === generation) el("more").disabled = false;
    }
  }
  function sync(rows) {
    libraries = rows.filter(row => row.custom && row.enabled !== false && row.present !== false);
    const before = selected;
    selected = libraries.some(row => row.id === selected) ? selected : (libraries[0]?.id || "");
    el("library").replaceChildren(...libraries.map(row => {
      const option = new Option(row.label, row.id, false, row.id === selected);
      option.setAttribute("data-no-tr", "");   // nom choisi par l'admin
      return option;
    }));
    document.querySelectorAll("[data-personal-link]").forEach(link => link.classList.toggle("cv-lib-hidden", !libraries.length));
    if (active && before !== selected) load();
  }
  function bind() {
    if (bound) return;
    bound = true;
    el("library").addEventListener("change", () => { selected = el("library").value; load(); });
    for (const id of ["category", "sort"]) el(id).addEventListener("change", () => load());
    el("search").addEventListener("input", () => { resetList(); clearTimeout(timer); timer = setTimeout(() => load(), 180); });
    el("refresh").addEventListener("click", open);
    el("more").addEventListener("click", () => load(true));
    el("preview").addEventListener("close", () => { if (!el("preview").open) release(); });
  }
  async function open() {
    bind();
    active = true;
    const seq = ++visit, session = token(), start = generation;
    el("status").textContent = tr("Chargement…");
    try {
      const result = await API.get("/api/libraries");
      if (seq !== visit || session !== token()) return;
      sync(result.libraries || []);
      if (generation === start) load();
    } catch (_) {
      if (seq === visit && session === token()) { resetList(); el("status").textContent = tr("Bibliothèques indisponibles. Réessaie dans un instant."); }
    }
  }
  function leave() {
    active = false;
    ++visit;
    clearTimeout(timer);
    resetList();
  }
  function reset() {
    const reopen = active && Boolean(token()) && Boolean(Auth.user);
    leave();
    el("search").value = "";
    el("category").value = "";
    el("sort").value = "date";
    sync([]);
    if (reopen) open();
  }
  window.CvPersonalLibraries = { open, leave, reset, sync };
})();
