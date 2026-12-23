(() => {
  "use strict";
  window.CvPlaylistExport = {
    async history(id, afterRestore) {
      if (!Number.isSafeInteger(Number(id)) || document.querySelector("dialog[open]")) return;
      const dialog = document.createElement("dialog");
      dialog.className = "cv-workspace";
      dialog.setAttribute("aria-label", tr("Historique de la playlist"));
      dialog.innerHTML = `<div class="cv-workspace__header">
        <strong>${tr("Historique de la playlist")}</strong><button type="button" aria-label="${tr("Fermer")}">×</button>
        </div><div class="cv-workspace__list"><p role="status">${tr("Chargement…")}</p><div data-versions></div></div>`;
      const status = dialog.querySelector("[role=status]");
      const results = dialog.querySelector("[data-versions]");
      const route = `/api/music/playlist/${Number(id)}/history`;
      const actions = { add: tr("Avant un ajout"), remove: tr("Avant un retrait"),
        rename: tr("Avant un changement de nom"), restore: tr("Avant une restauration") };
      // Le français d'origine dit toujours « titres » (même pour 1) : on le garde tel quel.
      const trackCount = n => cvI18n.isEn ? trn(n, "{n} titre", "{n} titres") : `${n} titres`;
      dialog.querySelector(".cv-workspace__header button").onclick = () => dialog.close();
      dialog.addEventListener("close", () => dialog.remove(), { once: true });
      document.body.append(dialog);
      dialog.showModal();

      async function render(message) {
        const versions = await API.get(route);
        if (!dialog.open) return;
        results.replaceChildren();
        for (const version of Array.isArray(versions) ? versions : []) {
          const row = document.createElement("details");
          const summary = document.createElement("summary");
          const date = new Date(Number(version.created) * 1e3).toLocaleString(cvI18n.loc("fr-CA"));
          summary.textContent = `${actions[version.action] || tr("Ancienne version")} · ${date} · ${trackCount(version.count)}`;
          row.append(summary);
          for (const [mode, label] of [["missing", tr("Rétablir les titres retirés")], ["restore", tr("Restaurer cette version")]]) {
            const button = document.createElement("button");
            button.type = "button";
            button.className = "cv-workspace__result";
            button.textContent = label;
            button.onclick = async () => {
              [...results.querySelectorAll("button")].forEach(control => { control.disabled = true; });
              try {
                const result = await API.post(`${route}/${Number(version.id)}`, { mode });
                if (!result?.ok) throw new Error();
                afterRestore?.();
                await render(mode === "missing" ? tr("{n} titre(s) rétabli(s).", { n: result.restored }) : tr("Ordre rétabli."));
              } catch (_) {
                status.textContent = tr("La restauration a échoué.");
                [...results.querySelectorAll("button")].forEach(control => { control.disabled = false; });
              }
            };
            row.append(button);
          }
          results.append(row);
        }
        status.textContent = message || (results.children.length ? tr("Les versions précédentes sont conservées.") : tr("Aucune modification enregistrée."));
      }
      try { await render(); } catch (_) { status.textContent = tr("Impossible de charger l’historique."); }
    },
    open(id, name) {
      if (!Number.isSafeInteger(Number(id)) || document.querySelector("dialog[open]")) return;
      const dialog = document.createElement("dialog");
      dialog.className = "cv-workspace";
      dialog.setAttribute("aria-label", tr("Exporter la playlist"));
      dialog.innerHTML = `<div class="cv-workspace__header">
        <strong>${tr("Exporter la playlist")}</strong><button type="button" aria-label="${tr("Fermer")}">×</button>
        </div><div class="cv-workspace__list">
        <button type="button" class="cv-workspace__result" data-format="csv"><span>${tr("Tableau CSV")}</span><small>${tr("Titres et fichiers manquants")}</small></button>
        <button type="button" class="cv-workspace__result" data-format="m3u"><span>${tr("Playlist M3U")}</span><small>${tr("Pour les appareils qui accèdent aux fichiers")}</small></button>
        <p aria-live="polite" role="status"></p></div>`;
      const status = dialog.querySelector("[role=status]");
      const buttons = [...dialog.querySelectorAll("button[data-format]")];
      const controller = new AbortController();
      dialog.querySelector(".cv-workspace__header button").onclick = () => dialog.close();
      dialog.addEventListener("close", () => { controller.abort(); dialog.remove(); }, { once: true });
      for (const button of buttons) {
        button.onclick = async () => {
          const fmt = button.dataset.format;
          buttons.forEach(control => { control.disabled = true; });
          status.textContent = tr("Vérification des fichiers…");
          try {
            const response = await fetch(`${API.BASE}/api/music/playlist/${Number(id)}/export?format=${fmt}`,
              { headers: API._headers(), signal: controller.signal });
            if (!response.ok) throw new Error();
            const url = URL.createObjectURL(await response.blob());
            const link = document.createElement("a");
            const basename = String(name || "CinéVault").replace(/[<>:"/\\|?*\u0000-\u001f]/g, " ").trim();
            link.href = url;
            link.download = `${basename || "CinéVault"}.${fmt}`;
            dialog.append(link);
            link.click();
            link.remove();
            setTimeout(() => URL.revokeObjectURL(url), 3000);
            const missing = Number(response.headers.get("X-CineVault-Missing")) || 0;
            status.textContent = missing ? trn(missing, "Export prêt · {n} fichier manquant", "Export prêt · {n} fichiers manquants")
              : tr("Export prêt · tous les fichiers retrouvés");
          } catch (_) {
            if (!controller.signal.aborted) status.textContent = tr("L’export a échoué. Réessaie dans un instant.");
          } finally {
            buttons.forEach(control => { control.disabled = false; });
          }
        };
      }
      document.body.append(dialog);
      dialog.showModal();
    },
  };
})();
