/* File privée des vidéos à lire sur cet appareil. */
(() => {
  "use strict";
  const kinds = { movie: "Film", episode: "Épisode", clip: "Clip" };
  const keys = { up: "↑", down: "↓", remove: "×" };
  const labels = { up: "Monter", down: "Descendre", remove: "Retirer" };
  const icon = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true"><path d="M4 6h16M4 11h16M4 16h8m4-1 4 3-4 3z"/></svg>';
  const esc = value => String(value ?? "").replace(/[&<>"]/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"})[c]);
  let dialog, topButton, countBadge, active = false;

  function storageKey() { return `cv_video_queue_v1_${typeof Auth !== "undefined" ? Auth.user?.id ?? "guest" : "guest"}`; }
  function read() {
    try {
      const list = JSON.parse(localStorage.getItem(storageKey()) || "[]");
      if (Array.isArray(list)) return list.filter(entry => entry && Object.hasOwn(kinds, entry.kind) && (entry.path || entry.id)).slice(0, 100);
    } catch (_) {}
    return [];
  }
  function save(list) {
    try { localStorage.setItem(storageKey(), JSON.stringify(list)); } catch (_) { return false; }
    refresh();
    document.dispatchEvent(new CustomEvent("cv:video-queue-changed"));
    return true;
  }
  function add(media) {
    if (!media || !Object.hasOwn(kinds, media.kind) || !(media.path || media.id)) return false;
    const list = read();
    if (list.some(entry => entry.kind === media.kind && (media.kind === "clip" ? entry.id === String(media.id) : entry.path === media.path))) {
      if (typeof toast === "function") toast(tr("Ce titre est déjà dans la file vidéo"));
      return true;
    }
    if (list.length >= 100) { if (typeof toast === "function") toast(tr("La file vidéo est pleine"), "error"); return false; }
    const entry = { kind: media.kind, title: String(media.title || tr(kinds[media.kind])), path: media.path || "", id: media.id != null ? String(media.id) : "",
      showKey: media.showKey || "", series: media.series || "", season: Number(media.season) || 0, episode: Number(media.episode) || 0 };
    const ok = save([...list, entry]);
    if (typeof toast === "function") toast(ok ? tr("Ajouté à la file vidéo") : tr("Impossible de garder la file vidéo"), ok ? "success" : "error");
    return ok;
  }
  function play(index = 0) {
    if (typeof Player === "undefined" || window.CvVideoRooms?.following()) return false;
    const list = read(), entry = list[index];
    if (!entry) return false;
    let context = null;
    if (entry.kind === "episode") {
      const ep = { file_path: entry.path, title: entry.title, season_number: entry.season, episode_number: entry.episode };
      context = { seriesName: entry.series, showKey: entry.showKey, episodes: [ep], currentIndex: 0 };
      if (entry.showKey) context.detailsPending = API.seriesDetail(entry.showKey).catch(() => null);
    }
    const ok = entry.kind === "clip" ? Player.open(null, entry.title, 0, null, null, API.mvStreamUrl(entry.id)) : Player.open(entry.path, entry.title, 0, context);
    if (!ok) return false;
    active = true;
    list.splice(index, 1);
    save(list);
    if (dialog?.open) dialog.close();
    if (entry.kind === "clip") document.dispatchEvent(new CustomEvent("cv:clip-start", { detail: { id: entry.id, index: 0, total: 1, name: tr("File vidéo") } }));
    return true;
  }
  function act(action, index) {
    if (action === "play") return play(index);
    const list = read();
    if (!list[index] || !Object.hasOwn(keys, action)) return false;
    if (action === "remove") list.splice(index, 1);
    else {
      const next = index + (action === "up" ? -1 : 1);
      if (!list[next]) return false;
      [list[index], list[next]] = [list[next], list[index]];
    }
    return save(list);
  }
  function render() {
    const list = read();
    if (!list.length) return '<p class="cv-video-queue-empty">' + esc(tr("Ajoute un film, un épisode ou un clip depuis son menu pour préparer la suite.")) + '</p>';
    return '<ol class="cv-video-queue-list">' + list.map((entry, i) => {
      const title = esc(entry.title), description = entry.kind === "episode" ? `${esc(entry.series)} · S${esc(entry.season)} E${esc(entry.episode)}` : esc(tr(kinds[entry.kind]));
      const ops = Object.entries(keys).map(([action, key]) => `<button type="button" class="plx-seg__btn" data-video-queue-action="${action}" data-index="${i}"${((action === "up" && i === 0) || (action === "down" && i === list.length - 1)) ? " disabled" : ""} aria-label="${esc(tr(labels[action]))} ${title}">${key}</button>`).join("");
      return `<li><button type="button" class="cv-video-queue-title" data-video-queue-action="play" data-index="${i}" aria-label="${tr("Lire {title}", { title })}"${window.CvVideoRooms?.following() ? " disabled" : ""}><strong data-no-tr>${title}</strong><span data-no-tr>${description}</span></button><div class="cv-video-queue-actions">${ops}</div></li>`;
    }).join("") + '</ol>';
  }
  function refresh() {
    const count = read().length;
    if (topButton) {
      topButton.hidden = count === 0;
      topButton.title = tr("File vidéo · {n}", { n: count });
      topButton.setAttribute("aria-label", topButton.title);
    }
    if (countBadge) countBadge.textContent = count;
    if (dialog?.open) dialog.querySelector("[data-queue-body]").innerHTML = render();
  }
  function open() {
    if (!dialog) {
      dialog = document.createElement("dialog");
      dialog.className = "cv-dialog cv-video-queue-dialog";
      dialog.setAttribute("aria-labelledby", "cv-video-queue-title");
      dialog.innerHTML = '<h2 class="cv-dialog__title" id="cv-video-queue-title">' + esc(tr("File vidéo")) + '</h2><div data-queue-body></div><form method="dialog" class="cv-dialog__actions"><button class="cv-btn cv-btn--secondary">' + esc(tr("Fermer")) + '</button></form>';
      dialog.addEventListener("click", e => {
        const button = e.target.closest("[data-video-queue-action]");
        if (!button) return;
        const action = button.dataset.videoQueueAction, index = Number(button.dataset.index);
        if (act(action, index) && dialog.open) {
          const next = index + (action === "up" ? -1 : action === "down" ? 1 : 0);
          (dialog.querySelector(`[data-video-queue-action="play"][data-index="${next}"]`) || dialog.querySelector("form button"))?.focus();
        }
      });
      document.body.append(dialog);
    }
    if (!dialog.open) { dialog.showModal(); refresh(); }
  }
  const neighbor = document.getElementById("cv-video-rooms");
  if (neighbor) {
    const shortcuts = neighbor.parentElement.id === "uqp-shortcuts" ? neighbor.parentElement : null;
    topButton = document.createElement("button");
    topButton.type = "button";
    topButton.className = shortcuts ? "uqp-shortcut-btn" : "cv-topbar__btn";
    topButton.innerHTML = icon;
    topButton.setAttribute("aria-haspopup", "dialog");
    topButton.addEventListener("click", open);
    if (shortcuts) {
      topButton.insertAdjacentHTML("beforeend", '<span>' + esc(tr("File vidéo")) + '</span><span class="uqp-shortcut-count" aria-hidden="true"></span>');
      countBadge = topButton.querySelector(".uqp-shortcut-count");
      shortcuts.append(topButton);
    } else neighbor.after(topButton);
    refresh();
  }
  document.addEventListener("cv:auth-changed", () => { active = false; if (dialog?.open) dialog.close(); refresh(); });
  window.addEventListener("storage", e => { if (e.key === storageKey()) { refresh(); document.dispatchEvent(new CustomEvent("cv:video-queue-changed")); } });
  window.CvVideoQueue = { add, play, count: () => read().length, active: () => active, onOpen() { active = false; }, act, render, open, icon };
})();
