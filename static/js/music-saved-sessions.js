/* Sauvegarde et reprise explicites de la file musicale sur le compte. */
(() => {
  "use strict";
  const endpoint = "/api/music/saved-sessions";
  const trackId = /^[A-Za-z0-9_-]{1,160}$/;
  const icon = '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 4h14v16l-7-4-7 4zM9 8h6m-6 4h6"/></svg>';
  let dialog, scope = 0, busy = false;
  const owner = () => typeof Auth !== "undefined" ? Auth.user?.id ?? null : null;

  function snapshot(music = window.Music) {
    if (!music?.track || !music.audio || !Array.isArray(music.queue) || music.qi < 0) return null;
    const ids = music.queue.map(track => String(track?.id ?? ""));
    if (!trackId.test(ids[music.qi] || "") || ids[music.qi] !== String(music.track.id)) return null;
    const saved = ids.filter(id => trackId.test(id));
    if (saved.length > 2500) return { error: tr("Cette file dépasse la limite de 2 500 titres.") };
    if (saved.length !== ids.length) return { error: tr("La file contient des morceaux locaux indisponibles sur le serveur.") };
    const position = Number(music.audio.currentTime) || 0;
    return { track_ids: saved, track_index: music.qi, position: music.audio.ended ? 0 : Math.max(0, position),
      shuffle: !!music.shuffle, repeat: [0, 1, 2].includes(music.repeat) ? music.repeat : 0 };
  }
  function formatTime(seconds) {
    const t = Math.max(0, Math.floor(seconds || 0));
    const min = Math.floor(t / 60), sec = String(t % 60).padStart(2, "0");
    return `${min}:${sec}`;
  }
  function status(text) { dialog.querySelector("[data-session-status]").textContent = text; }
  function locked(value) {
    busy = value;
    dialog.querySelectorAll("button:not([data-session-close]), input").forEach(control => { control.disabled = value; });
  }
  function valid(id, user) { return scope === id && dialog?.open && owner() === user; }
  function control(label, action) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "cv-btn cv-btn--secondary cv-btn--sm";
    button.textContent = tr(label);
    button.dataset.sessionAction = action;
    return button;
  }
  function render(sessions) {
    const list = dialog.querySelector("[data-session-list]");
    list.replaceChildren();
    const form = dialog.querySelector("[data-session-create]");
    form.hidden = !window.Music?.track;
    const caption = dialog.querySelector("[data-session-caption]");
    caption.textContent = window.Music?.track ? `${Music.track.title || tr("Morceau en cours")} · ${formatTime(Music.audio?.currentTime)}` : "";
    for (const session of sessions) {
      const row = document.createElement("li"), title = document.createElement("strong"), meta = document.createElement("small"),
        detail = document.createElement("div"), buttons = document.createElement("div");
      title.setAttribute("data-no-tr", ""); title.textContent = session.name;
      meta.textContent = trn(session.count, "{n} titre · titre {index} à {time} · {date}", "{n} titres · titre {index} à {time} · {date}",
        { index: session.track_index + 1, time: formatTime(session.position), date: new Date(session.updated_at).toLocaleDateString(cvI18n.loc("fr-CA")) });
      detail.append(title, meta);
      buttons.className = "cv-music-session-actions";
      const resume = control("Reprendre", "resume"), remove = control("Supprimer", "delete");
      resume.onclick = () => operate("resume", session);
      remove.onclick = () => {
        if (remove.dataset.confirm === "true") operate("delete", session);
        else { remove.dataset.confirm = "true"; remove.textContent = tr("Confirmer"); status(tr("Supprimer « {name} » de tes séances ?", { name: session.name })); }
      };
      buttons.append(resume);
      if (window.Music?.track) {
        const update = control("Actualiser la position et la file", "update");
        update.onclick = () => operate("update", session);
        buttons.append(update);
      }
      buttons.append(remove);
      row.append(detail, buttons); list.append(row);
    }
    if (!sessions.length) status(tr("Aucune séance enregistrée sur ce compte."));
  }
  async function load(id, user, note) {
    const response = await API.get(endpoint);
    if (!valid(id, user)) return;
    render(Array.isArray(response.sessions) ? response.sessions : []);
    if (note) status(note);
    else if (response.sessions?.length) status("");
  }
  async function operate(action, entry = {}) {
    if (busy || !dialog?.open) return;
    const id = scope, user = owner();
    if (user === null) { status(tr("Connecte-toi pour retrouver tes séances.")); return; }
    const name = action === "create" ? dialog.querySelector("[data-session-name]").value.trim() : entry.name;
    const needsQueue = action === "create" || action === "update";
    const saved = needsQueue ? snapshot() : null;
    if (needsQueue && (!saved || saved.error || !name)) { status(saved?.error || tr("Lance un morceau et donne un nom à la séance.")); return; }
    if (action === "resume" && (window.Jam?.active || window.Music?._jam?.())) { status(tr("Quitte le Jam avant de reprendre une séance personnelle.")); return; }
    locked(true);
    status(action === "resume" ? tr("Chargement de la séance…") : tr("Enregistrement…"));
    try {
      const path = `${endpoint}/${entry.id}`;
      if (action === "resume") {
        const data = await API.get(path);
        if (!valid(id, user)) return;
        if (window.Jam?.active || window.Music?._jam?.()) { status(tr("Quitte le Jam avant de reprendre une séance personnelle.")); return; }
        if (!data.tracks?.length || !data.tracks[data.track_index]) { status(tr("Les morceaux de cette séance ne sont plus disponibles.")); return; }
        const music = window.Music;
        if (!music) { status(tr("Le lecteur musical est indisponible.")); return; }
        if (!music.audio) music.init();
        music.shuffle = !!data.shuffle;
        music.repeat = data.repeat;
        music.audio.loop = data.repeat === 2;
        music.play(data.tracks, data.track_index, data.position, { savedSession: true });
        music._syncCtrls?.();
        dialog.close();
        if (typeof toast === "function") toast(data.missing ? trn(data.missing, "Séance reprise · {n} titre indisponible", "Séance reprise · {n} titres indisponibles") : tr("Séance reprise"));
        return;
      }
      if (action === "create") await API.post(endpoint, { name, ...saved });
      if (action === "update") await API.patch(path, { name, ...saved, version: entry.version });
      if (action === "delete") await API.del(`${path}?version=${entry.version}`);
      if (!valid(id, user)) return;
      await load(id, user, action === "delete" ? tr("Séance supprimée.") : tr("Séance enregistrée sur ton compte."));
    } catch (error) {
      if (!valid(id, user)) return;
      if (String(error.message).startsWith("409")) {
        try { await load(id, user, action === "create" ? tr("Le compte contient déjà 40 séances.") : tr("Cette séance a changé sur un autre appareil. La liste a été actualisée.")); }
        catch (_) { status(tr("Impossible d’actualiser les séances. Réessaie.")); }
      } else status(tr("L’opération a échoué. Réessaie."));
    } finally { if (valid(id, user)) locked(false); }
  }
  async function open() {
    if (!dialog) {
      dialog = document.createElement("dialog");
      dialog.className = "cv-dialog cv-music-sessions";
      dialog.setAttribute("aria-labelledby", "cv-music-sessions-title");
      dialog.innerHTML = `<header><h2 id="cv-music-sessions-title" class="cv-dialog__title">${tr("Séances musicales")}</h2><button type="button" class="cv-btn cv-btn--secondary cv-btn--sm" data-session-close>${tr("Fermer")}</button></header><form data-session-create><label>${tr("Enregistrer la file et sa position")}<input class="cv-input" type="text" maxlength="80" required data-session-name></label><button type="submit" class="cv-btn cv-btn--accent cv-btn--sm">${tr("Enregistrer")}</button><small data-session-caption data-no-tr></small></form><p data-session-status role="status"></p><ul data-session-list></ul>`;
      dialog.querySelector("[data-session-close]").onclick = () => dialog.close();
      dialog.querySelector("form").onsubmit = event => { event.preventDefault(); operate("create"); };
      dialog.addEventListener("close", () => { scope++; busy = false; });
    }
    if (dialog.open) return;
    const id = ++scope, user = owner();
    (document.fullscreenElement || document.body).append(dialog);
    dialog.querySelector("[data-session-list]").replaceChildren();
    const input = dialog.querySelector("[data-session-name]");
    input.value = (window.Music?.track?.title || "").slice(0, 80);
    dialog.querySelector("form").hidden = !window.Music?.track || user === null;
    dialog.showModal();
    if (user === null) { status(tr("Connecte-toi pour retrouver tes séances.")); return; }
    locked(true); status(tr("Chargement…"));
    try { await load(id, user); }
    catch (_) { if (valid(id, user)) status(tr("Impossible de charger les séances. Ferme et réessaie.")); }
    finally { if (valid(id, user)) locked(false); }
  }

  const jam = document.getElementById("jam-btn");
  if (jam) {
    const actions = document.createElement("div"), button = control("Séances", "open");
    actions.className = "cv-music-session-head-actions";
    button.innerHTML = `${icon}<span>${tr("Séances")}</span>`;
    button.setAttribute("aria-haspopup", "dialog");
    button.setAttribute("aria-label", tr("Séances musicales enregistrées"));
    button.onclick = open;
    jam.before(actions); actions.append(button, jam);
  }
  document.addEventListener("cv:auth-changed", () => { if (dialog?.open) dialog.close(); });
  window.CvMusicSavedSessions = { open };
})();
