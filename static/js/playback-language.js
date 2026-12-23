/* Paramètres → Lecture → « Langue par défaut » : langue de l'audio quand un film ou un épisode en propose
   plusieurs. Enregistrée sur le COMPTE (valable sur tous les appareils) ; français tant qu'on n'a rien choisi.
   C'est le serveur qui l'applique (piste par défaut, HLS, Cast…) : une piste choisie à la main gagne toujours. */
(function () {
  "use strict";
  const $ = id => document.getElementById(id);
  let loadedFor = null;

  function headers() { return typeof API !== "undefined" && API._headers ? API._headers() : { "Content-Type": "application/json" }; }

  async function load() {
    const sel = $("set-audio-lang");
    const uid = typeof Auth !== "undefined" && Auth.user ? Auth.user.id : null;
    if (!sel || !uid || loadedFor === uid) return;
    try {
      const r = await fetch("/api/me/preferences", { headers: headers(), cache: "no-store" });
      if (!r.ok) return;
      const d = await r.json();
      if (d && d.playback_audio_language) { sel.value = d.playback_audio_language; loadedFor = uid; }
    } catch (_) {}
  }

  function bind() {
    const sel = $("set-audio-lang");
    if (!sel || sel.dataset.bound) return;
    sel.dataset.bound = "1";
    sel.addEventListener("change", async () => {
      const want = sel.value;
      try {
        const r = await fetch("/api/me/preferences", { method: "PATCH", headers: headers(), body: JSON.stringify({ playback_audio_language: want }) });
        if (!r.ok) throw new Error(String(r.status));
        if (typeof toast === "function") toast(tr("Langue par défaut enregistrée"), "ok");
      } catch (_) {
        loadedFor = null; load();                       // on remet ce que le serveur a vraiment
        if (typeof toast === "function") toast(tr("Impossible d'enregistrer cette langue"), "error");
      }
    });
  }

  function init() { bind(); load(); }
  document.addEventListener("cv:auth-changed", () => { loadedFor = null; init(); });
  document.addEventListener("DOMContentLoaded", init);
  window.addEventListener("hashchange", () => { if (/parametres/.test(location.hash)) init(); });
  init();
})();
