/* Suivi personnel d'un film ou de son disque depuis la fiche et le lecteur. */
window.CvStorageWatch = (() => {
  const controls = new WeakMap();
  const endpoint = "/api/movies/storage";
  function each(callback) {
    document.querySelectorAll("[data-cv-storage-watch]").forEach(slot => callback(controls.get(slot), slot));
  }
  function refreshVisible() {
    if (document.hidden) return;
    each((control, slot) => { if (slot.getClientRects().length) control.refresh(); });
  }
  document.addEventListener("cv:library-change", e => {
    if (e.detail?.domains?.includes("movies")) refreshVisible();
  });
  document.addEventListener("cv:auth-changed", () => each(control => control.reset()));
  window.addEventListener("storage", e => {
    if (e.key === "cv_token") each(control => control.reset());
  });
  document.addEventListener("visibilitychange", refreshVisible);
  window.setInterval(refreshVisible, 12000);

  function mount(host, path, options = {}) {
    const slot = document.createElement("span");
    slot.dataset.cvStorageWatch = "";
    host.append(slot);
    const button = document.createElement("button");
    button.type = "button";
    button.className = options.buttonClass || "cv-btn cv-btn--secondary";
    button.hidden = true;
    const feedback = document.createElement("span");
    feedback.setAttribute("role", "status");
    slot.append(button, feedback);
    let state, generation = 0, loading = false, saving = false;
    const current = () => slot.isConnected && (!options.current || options.current());
    function render(data) {
      if (state?.state !== data.state || state?.watching !== data.watching) feedback.textContent = "";
      state = data;
      const label = data.label || "";
      const description = {
        offline: tr("{label} indisponible.", { label }),
        empty: tr("{label} · Aucun film de la bibliothèque n’y est accessible.", { label }),
        file: tr("{label} accessible. Le fichier de ce film est indisponible.", { label }),
        unmonitored: tr("L’emplacement de ce film ne fait pas partie des dossiers surveillés.")
      }[data.state];
      options.describe?.(description || "");
      button.hidden = !data.can_watch;
      button.setAttribute("aria-pressed", String(!!data.watching));
      button.textContent = data.watching ? tr("Annuler l’alerte") :
        data.scope === "file" ? tr("Préviens-moi quand le film revient") : tr("Préviens-moi quand il revient");
      if (data.state === "available") options.available?.();
    }
    async function refresh() {
      if (!current() || loading || saving) return;
      const version = ++generation;
      loading = true;
      try {
        const data = await API.get(endpoint + "?path=" + encodeURIComponent(path));
        if (current() && version === generation) render(data);
      } catch (_) { /* Le diagnostic de lecture reste visible hors connexion. */ }
      finally { if (version === generation) loading = false; }
    }
    function reset() {
      if (!current()) return;
      generation++;
      loading = saving = false;
      button.disabled = false;
      feedback.textContent = "";
      render({});
      if (slot.getClientRects().length) refresh();
    }
    button.addEventListener("click", async () => {
      if (!state?.can_watch || saving || !current()) return;
      const version = ++generation;
      const watch = !state.watching;
      loading = false;
      saving = button.disabled = true;
      feedback.textContent = "";
      try {
        const data = await API.post(endpoint, {path, watch, scope: state.scope});
        if (!current() || version !== generation) return;
        render(data);
        if (data.can_watch && data.watching === watch)
          feedback.textContent = watch ? tr("Alerte activée.") : tr("Alerte annulée.");
        each((control, other) => { if (other !== slot && other.getClientRects().length) control.refresh(); });
      } catch (_) {
        if (current() && version === generation) feedback.textContent = tr("Alerte non modifiée. Réessaie.");
      } finally {
        if (version === generation) saving = button.disabled = false;
      }
    });
    controls.set(slot, {refresh, reset});
    return refresh();
  }
  return {mount};
})();
