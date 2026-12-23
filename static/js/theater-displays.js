(() => {
  "use strict";

  const theater = window.cinevaultDesktop?.theater;
  if (!theater) return;

  const player = typeof Player === "undefined" ? null : Player;
  const errors = {
    one_display: "Windows détecte un seul écran. Pour utiliser ta télé ou ton projecteur, sélectionne Étendre dans les paramètres d’affichage Windows.",
    same_display: "Choisis un écran différent de celui du catalogue.",
    window_unavailable: "L’écran sélectionné est indisponible.",
    server_unavailable: "Le catalogue CinéVault est indisponible.",
    busy: "Le changement d’écran est en cours.",
  };
  const icon = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="6" width="13" height="10" rx="2"/><path d="M6 20h5m-2.5-4v4M8 6V5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2h-5m3 0v3m-2 0h4"/></svg>';
  const svg = body => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${body}</svg>`;
  const chevron = svg('<path d="m7 10 5 5 5-5"/>');
  const playIcon = svg('<path d="m9 5 11 7-11 7z" fill="currentColor" stroke="none"/>');
  const pauseIcon = svg('<path d="M9 6v12m6-12v12" stroke-width="2.8"/>');
  const audioIcon = svg('<path d="M4 13v-2a8 8 0 0 1 16 0v2"/><rect x="4" y="12" width="4" height="7" rx="1.6"/><rect x="16" y="12" width="4" height="7" rx="1.6"/>');
  const subtitleIcon = svg('<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M7 12h4m2 0h4M7 15h2m2 0h6"/>');
  const rewindIcon = svg('<path d="M9 4 5 8l4 3V8a7 7 0 1 1-3 9"/><text x="12.8" y="15.9" text-anchor="middle" fill="currentColor" stroke="none" font-size="6.2" font-weight="700">10</text>');
  const forwardIcon = svg('<path d="m15 4 4 4-4 3V8a7 7 0 1 0 3 9"/><text x="11.2" y="15.9" text-anchor="middle" fill="currentColor" stroke="none" font-size="6.2" font-weight="700">10</text>');
  const previousIcon = svg('<path d="M6 5v14m13-13-10 6 10 6z" fill="currentColor"/>');
  const nextIcon = svg('<path d="M18 5v14M5 6l10 6-10 6z" fill="currentColor"/>');
  const musicIcon = svg('<path d="M9 17V6l11-2v11M9 9l11-2"/><ellipse cx="6.5" cy="18" rx="2.5" ry="1.8"/><ellipse cx="17.5" cy="16" rx="2.5" ry="1.8"/>');
  const filmIcon = svg('<rect x="3" y="5" width="18" height="14" rx="3"/><path d="m10 9 5 3-5 3z"/>');
  const heartIcon = svg('<path d="M20.8 8.7c0 4.1-8.8 9.3-8.8 9.3S3.2 12.8 3.2 8.7a4.2 4.2 0 0 1 8.8-.8 4.2 4.2 0 0 1 8.8.8Z"/>');
  const shuffleIcon = svg('<path d="M3 6h2c5 0 7 12 12 12h4m-4-4 4 4-4 4M3 18h2c5 0 7-12 12-12h4m-4-4 4 4-4 4"/>');
  const repeatIcon = svg('<path d="m17 2 4 4-4 4m4-4H7a4 4 0 0 0-4 4v1m4 11-4-4 4-4m-4 4h14a4 4 0 0 0 4-4v-1"/>');
  const volumeIcon = svg('<path d="M4 9h4l5-4v14l-5-4H4zM17 8a6 6 0 0 1 0 8m2-10a9 9 0 0 1 0 12"/>');
  const muteIcon = svg('<path d="M4 9h4l5-4v14l-5-4H4zm13 1 5 5m0-5-5 5"/>');
  const eqIcon = svg('<path d="M5 4v10m0 4v2M12 4v4m0 4v8m7-16v8m0 4v4M3 15h4m3-5h4m3 4h4"/>');
  const trackId = /^[a-zA-Z0-9_-]{1,192}$/;
  const imagePath = /^\/[a-zA-Z0-9_-]{1,180}\.(?:jpe?g|png|webp)$/i;
  let state = { role: theater.isCompanion ? "companion" : "single", active: false, displays: [] };
  let status = null, poll = null, lastStatus = "";
  let videoMedia = null, musicStatus = null, lastArtwork = "", lastMusicStatus = "";
  let musicFluid = null, loadingMusicFluid = false;
  let dragging = false, holdSeek = null, inputSession = null;
  let dialog = null, dismissTimer = 0;
  const artworkChannel = typeof BroadcastChannel === "function" ? new BroadcastChannel("cv-theater-artwork") : null;
  const musicChannel = typeof BroadcastChannel === "function" ? new BroadcastChannel("cv-theater-music") : null;

  const launch = document.createElement("button");
  const roomsButton = document.getElementById("cv-video-rooms");
  const profileShortcuts = roomsButton?.parentElement?.id === "uqp-shortcuts";
  launch.type = "button";
  launch.className = profileShortcuts ? "uqp-shortcut-btn" : "cv-topbar__btn";
  launch.setAttribute("aria-label", tr("Deux écrans"));
  launch.setAttribute("aria-haspopup", "dialog");
  launch.title = tr("Deux écrans");
  launch.innerHTML = profileShortcuts ? icon + "<span>" + tr("Deux écrans") + "</span>" : icon;
  roomsButton?.after(launch);
  launch.onclick = picker;

  const companion = document.createElement("section");
  companion.className = "cv-theater-controls";
  companion.setAttribute("aria-label", tr("Commandes du second écran"));
  companion.hidden = true;
  companion.innerHTML = `
    <div class="cv-theater-controls__music-bg" aria-hidden="true" hidden></div>
    <header class="cv-theater-controls__header">
      <button type="button" class="cv-theater-controls__expand" aria-expanded="true"
        aria-controls="cv-theater-transport" title="Replier les commandes"><span class="cv-theater-controls__screen-icon">${icon}</span><span>Deux écrans</span><span class="cv-theater-controls__fold-icon">${chevron}</span></button>
      <button type="button" class="cv-theater-controls__end">Réunir les écrans</button>
    </header>
    <div id="cv-theater-transport" class="cv-theater-controls__body">
      <div class="cv-theater-controls__music-tabs" role="group" aria-label="Contenu sur le second écran" hidden>
        <button type="button" data-music-view="cover" aria-pressed="true">Pochette</button>
        <button type="button" data-music-view="lyrics" aria-pressed="false">Paroles</button>
        <button type="button" data-music-view="queue" aria-pressed="false">File</button>
      </div>
      <div class="cv-theater-controls__identity">
        <div class="cv-theater-controls__art" aria-hidden="true">
          <img alt="" decoding="async" hidden>
          <span data-art-film>${filmIcon}</span><span data-art-music hidden>${musicIcon}</span>
        </div>
        <div class="cv-theater-controls__media">
          <p class="cv-theater-controls__title" data-no-tr></p>
          <p class="cv-theater-controls__detail" data-no-tr hidden></p>
          <span class="cv-theater-controls__state" role="status"><i aria-hidden="true"></i><span data-playback-state></span></span>
        </div>
      </div>
      <div class="cv-theater-controls__time">
        <span data-now aria-hidden="true"></span>
        <input type="range" min="0" max="0" step="0.1" value="0" aria-label="Position de lecture">
        <span data-end aria-hidden="true"></span>
      </div>
      <div class="cv-theater-controls__actions">
        <button type="button" data-music-action="shuffle" aria-pressed="false" aria-label="Mélanger" title="Mélanger" hidden>${shuffleIcon}</button>
        <button type="button" data-back aria-label="Reculer de 10 secondes" title="Reculer de 10 secondes"><span data-video-icon>${rewindIcon}</span><span data-music-icon>${previousIcon}</span></button>
        <button type="button" data-toggle><span class="cv-theater-controls__play-icon">${playIcon}</span><span class="cv-theater-controls__pause-icon">${pauseIcon}</span><span data-toggle-label>Lire</span></button>
        <button type="button" data-forward aria-label="Avancer de 10 secondes" title="Avancer de 10 secondes"><span data-video-icon>${forwardIcon}</span><span data-music-icon>${nextIcon}</span></button>
        <button type="button" data-music-action="repeat" aria-pressed="false" aria-label="Répéter" title="Répéter" hidden>${repeatIcon}<span data-repeat-mode aria-hidden="true" hidden>1</span></button>
      </div>
      <div class="cv-theater-controls__tracks">
        <label><span class="cv-theater-controls__track-label">${audioIcon} Audio</span><span class="cv-theater-controls__track-field"><select data-audio></select>${chevron}</span></label>
        <label><span class="cv-theater-controls__track-label">${subtitleIcon} Sous-titres</span><span class="cv-theater-controls__track-field"><select data-subtitle></select>${chevron}</span></label>
      </div>
      <div class="cv-theater-controls__music" hidden>
        <div class="cv-theater-controls__volume" role="group" aria-label="Volume">
          <button type="button" data-music-action="mute" aria-pressed="false" aria-label="Sourdine" title="Couper le son"><span data-volume-icon>${volumeIcon}</span><span data-mute-icon hidden>${muteIcon}</span></button>
          <div class="cv-theater-controls__volume-adjust">
            <input type="range" data-music-volume min="0" max="100" step="1" aria-label="Volume de la musique">
            <output data-volume-level aria-hidden="true"></output>
          </div>
        </div>
        <div class="cv-theater-controls__music-options" role="group" aria-label="Options musicales">
          <button type="button" data-music-action="like" aria-pressed="false" aria-label="J’aime ce morceau" title="J’aime ce morceau">${heartIcon}</button>
          <button type="button" data-theater-eq aria-haspopup="dialog" aria-label="Égaliseur musical" title="Égaliseur musical">${eqIcon}</button>
        </div>
        <label class="cv-theater-controls__track-field" data-queue-field hidden>
          <select data-music-queue data-no-tr aria-label="${tr("Morceau de la file musicale")}"></select>${chevron}
        </label>
      </div>
      <p class="cv-theater-controls__message" role="status" hidden></p>
    </div>`;
  document.body.append(companion);

  const standby = document.createElement("div");
  standby.className = "cv-theater-standby";
  standby.hidden = true;
  standby.innerHTML = `${icon}<p>Choisis un titre depuis le catalogue</p>`;
  document.body.append(standby);

  const title = companion.querySelector(".cv-theater-controls__title");
  const mediaDetail = companion.querySelector(".cv-theater-controls__detail");
  const mediaArt = companion.querySelector(".cv-theater-controls__art");
  const mediaImage = mediaArt.querySelector("img");
  const musicBackground = companion.querySelector(".cv-theater-controls__music-bg");
  const filmFallback = mediaArt.querySelector("[data-art-film]");
  const musicFallback = mediaArt.querySelector("[data-art-music]");
  const playbackState = companion.querySelector("[data-playback-state]");
  const statePill = playbackState.parentElement;
  const time = companion.querySelector(".cv-theater-controls__time");
  const message = companion.querySelector(".cv-theater-controls__message");
  const now = time.querySelector("[data-now]");
  const end = time.querySelector("[data-end]");
  const slider = time.querySelector("input");
  const toggle = companion.querySelector("[data-toggle]");
  const toggleLabel = toggle.querySelector("[data-toggle-label]");
  const back = companion.querySelector("[data-back]");
  const forward = companion.querySelector("[data-forward]");
  const audio = companion.querySelector("[data-audio]");
  const subtitle = companion.querySelector("[data-subtitle]");
  const collapse = companion.querySelector(".cv-theater-controls__expand");
  const close = companion.querySelector(".cv-theater-controls__end");
  const transport = companion.querySelector(".cv-theater-controls__body");
  const actions = companion.querySelector(".cv-theater-controls__actions");
  const tracks = companion.querySelector(".cv-theater-controls__tracks");
  const musicTabs = companion.querySelector(".cv-theater-controls__music-tabs");
  const musicOptions = companion.querySelector(".cv-theater-controls__music");
  const volumeGroup = musicOptions.querySelector(".cv-theater-controls__volume");
  const volume = volumeGroup.querySelector("[data-music-volume]");
  const volumeLevel = volumeGroup.querySelector("[data-volume-level]");
  const mute = volumeGroup.querySelector('[data-music-action="mute"]');
  const loudspeaker = mute.querySelector("[data-volume-icon]");
  const mutedSpeaker = mute.querySelector("[data-mute-icon]");
  const like = musicOptions.querySelector('[data-music-action="like"]');
  const shuffle = actions.querySelector('[data-music-action="shuffle"]');
  const repeat = actions.querySelector('[data-music-action="repeat"]');
  const queueField = musicOptions.querySelector("[data-queue-field]");
  const musicQueue = queueField.querySelector("select");

  function clock(seconds) {
    const s = Math.floor(Math.max(0, Number(seconds) || 0));
    const hours = Math.floor(s / 3600), minutes = Math.floor(s / 60) % 60;
    const pad = value => String(value).padStart(2, "0");
    return hours ? `${hours}:${pad(minutes)}:${pad(s % 60)}` : `${minutes}:${pad(s % 60)}`;
  }

  function announce(text) {
    clearTimeout(dismissTimer);
    if (state.role !== "companion") {
      if (typeof toast === "function") toast(text, "warning");
      return;
    }
    transport.hidden = false;
    companion.classList.toggle("is-folded", transport.hidden);
    collapse.setAttribute("aria-expanded", "true");
    message.hidden = false;
    message.textContent = text;
    dismissTimer = setTimeout(() => { message.hidden = true; }, 6500);
  }

  function chooseTrack(select, tracks, fallback) {
    const items = Array.isArray(tracks) ? tracks : [];
    const options = items.length ? items : [{ id: "", label: fallback, selected: true }];
    const key = JSON.stringify(options.map(t => [t.id, t.label]));
    if (key !== select.dataset.options) {
      select.replaceChildren(...options.map(track => new Option(track.label, String(track.id))));
      select.dataset.options = key;
    }
    const selected = options.find(track => track.selected);
    if (selected && select.value !== String(selected.id) && document.activeElement !== select) {
      select.value = String(selected.id);
    }
    select.disabled = items.length < 2;
  }

  function updateTime() {
    const value = Number(slider.value);
    const duration = Number(slider.max);
    const positionText = clock(value);
    const durationText = clock(duration);
    const progress = duration > 0 ? Math.min(100, Math.max(0, value * 100 / duration)) : 0;
    slider.style.setProperty("--cv-theater-progress", progress + "%");
    time.style.setProperty("--cv-theater-progress", progress + "%");
    if (now.textContent !== positionText) now.textContent = positionText;
    if (end.textContent !== durationText) end.textContent = durationText;
    slider.setAttribute("aria-valuetext", tr("{a} sur {b}", { a: positionText, b: durationText }));
  }

  function musicNow() { return !status?.active && musicStatus?.active ? musicStatus : null; }

  function artworkUrl(reference, music) {
    if (typeof API !== "undefined" && reference) {
      if (music && trackId.test(reference.ref || "")) return API.musicCoverUrl(reference.ref);
      if (reference.kind === "clip" && trackId.test(reference.ref || "")) return API.mvThumbUrl(reference.ref);
      if (imagePath.test(reference.ref || "")) return API.imageUrl(reference.ref, reference.kind === "poster" ? "w342" : "w780");
    }
    return "";
  }

  function clearMusicArtwork(release = false) {
    if (!musicBackground.hidden) {
      musicBackground.hidden = true;
      musicBackground.style.removeProperty("--cv-theater-music-cover");
      companion.style.removeProperty("--fs-accent");
      if (!release) musicFluid?.setCover("");
    }
    if (release && musicFluid) {
      musicFluid.destroy();
      musicFluid = null;
    }
  }

  function updateMusicFluid() {
    if (musicBackground.hidden) return;
    const music = window.Music;
    const reduced = !!music?._lyricReduced?.() || document.documentElement.classList.contains("perf");
    const followSystem = music?._lyricMotionMode?.() === "auto";
    musicBackground.dataset.reducedMotion = String(reduced);
    musicBackground.dataset.playing = String(!transport.hidden && !document.hidden && !!musicNow()?.playing);
    musicFluid?.setReducedMotion(reduced, followSystem);
    musicFluid?.update();
  }

  function showMusicFluid() {
    if (musicBackground.hidden || !window.CvMusicFluid) return;
    if (!musicFluid) {
      musicFluid = window.CvMusicFluid.mount(musicBackground, {
        getActive: () => !companion.hidden && !transport.hidden && !musicBackground.hidden,
        getPlaying: () => !!musicNow()?.playing,
        getLevel: () => Math.min(1, Math.max(0, Number(musicNow()?.ambientLevel) || 0)),
        maxSize: 384,
      });
    }
    updateMusicFluid();
    musicFluid.setCover(mediaImage);
  }

  function applyMusicArtwork() {
    if (companion.hidden || mediaImage.hidden || !musicNow()) return;
    const url = mediaImage.currentSrc;
    if (!url) return;
    let accent = "";
    try { accent = window.Music?._coverAccent?.(mediaImage); } catch (_) {}
    if (accent) companion.style.setProperty("--fs-accent", accent);
    musicBackground.style.setProperty("--cv-theater-music-cover", `url(${JSON.stringify(url)})`);
    musicBackground.hidden = false;
    updateMusicFluid();
    if (window.CvMusicFluid) showMusicFluid();
    else if (!loadingMusicFluid && window.CvMusicVisuals?.loadFluid) {
      loadingMusicFluid = true;
      window.CvMusicVisuals.loadFluid().then(loaded => {
        loadingMusicFluid = false;
        if (loaded) showMusicFluid();
      });
    }
  }

  function renderImage(reference, music) {
    const src = artworkUrl(reference, music);
    mediaArt.dataset.kind = music ? "music" : reference?.kind || "wide";
    filmFallback.hidden = !!music;
    musicFallback.hidden = !music;
    if (!music) clearMusicArtwork(true);
    if (mediaImage.getAttribute("src") === (src || null)) {
      if (music && musicBackground.hidden) applyMusicArtwork();
      return;
    }
    clearMusicArtwork();
    mediaImage.hidden = true;
    if (src) mediaImage.src = src;
    else mediaImage.removeAttribute("src");
  }

  mediaImage.addEventListener("load", () => {
    if (!mediaImage.getAttribute("src") || !mediaImage.complete || !mediaImage.naturalWidth) return;
    mediaImage.hidden = false;
    if (mediaArt.dataset.kind === "music") applyMusicArtwork();
  });
  mediaImage.addEventListener("error", () => {
    mediaImage.hidden = true;
    clearMusicArtwork();
  });
  document.addEventListener("visibilitychange", updateMusicFluid);
  window.addEventListener("cv:music-pip-preference-change", updateMusicFluid);

  function renderMusic(music) {
    musicOptions.hidden = musicTabs.hidden = shuffle.hidden = repeat.hidden = !music;
    if (!music) {
      delete volumeGroup.dataset.volumeOpen;
      return;
    }
    updateMusicFluid();
    const percent = Math.max(0, Math.min(100, Math.round((Number(music.volume) || 0) * 100)));
    if (document.activeElement !== volume) volume.value = String(percent);
    displayVolume();
    const repeatLabel = music.repeat === 2 ? tr("Répéter le morceau") : music.repeat === 1 ? tr("Répéter la file") : tr("Répéter");
    repeat.title = repeatLabel;
    repeat.setAttribute("aria-label", repeatLabel);
    repeat.querySelector("[data-repeat-mode]").hidden = music.repeat !== 2;
    shuffle.setAttribute("aria-pressed", String(!!music.shuffle));
    repeat.setAttribute("aria-pressed", String(music.repeat > 0));
    like.setAttribute("aria-pressed", String(!!music.liked));
    like.title = music.liked ? tr("Retirer des favoris") : tr("Ajouter aux favoris");
    for (const button of musicTabs.querySelectorAll("[data-music-view]")) {
      button.setAttribute("aria-pressed", String(button.dataset.musicView === music.tab));
    }
    const queue = (Array.isArray(music.queue) ? music.queue : []).filter(
      item => item && Number.isInteger(item.index) && item.index >= 0 && typeof item.title === "string"
    ).slice(0, 120);
    queueField.hidden = music.tab !== "queue" || queue.length < 2;
    if (queueField.hidden) return;
    const key = JSON.stringify(queue.map(item => [item.index, item.title, item.artist]));
    if (musicQueue.dataset.queue !== key) {
      musicQueue.replaceChildren(...queue.map(item =>
        new Option([item.title, item.artist].filter(Boolean).join(" · "), String(item.index))));
      musicQueue.dataset.queue = key;
    }
    if (document.activeElement !== musicQueue) musicQueue.value = String(music.queueIndex);
  }

  function skipLabels(music) {
    const previous = music ? tr("Morceau précédent") : tr("Reculer de 10 secondes");
    const next = music ? tr("Morceau suivant") : tr("Avancer de 10 secondes");
    back.setAttribute("aria-label", previous);
    back.title = previous;
    forward.setAttribute("aria-label", next);
    forward.title = next;
  }

  function render() {
    companion.hidden = state.role !== "companion";
    if (companion.hidden) {
      window.CvTrackPresentation?.render(document, "theater", null);
      delete volumeGroup.dataset.volumeOpen;
      clearMusicArtwork(true);
      return;
    }
    const music = musicNow();
    const current = music || status;
    const ready = !!current?.active;
    companion.dataset.ready = String(ready);
    const bounded = ready && current.duration > 0 && !current.live;
    const info = !music && ready && videoMedia?.session === current.session ? videoMedia : null;
    const mediaTitle = ready ? info?.title || current.title || tr("Lecture en cours") : tr("Choisis un titre dans le catalogue");
    if (title.textContent !== mediaTitle) {
      title.textContent = mediaTitle;
      title.title = ready ? mediaTitle : "";
    }
    const detail = music ? [music.artist, music.album].filter(Boolean).join(" · ") : info?.subtitle || "";
    if (mediaDetail.textContent !== detail) {
      mediaDetail.textContent = detail;
      mediaDetail.title = detail;
    }
    mediaDetail.hidden = !detail;
    companion.dataset.mediaKind = music ? "music" : "video";
    renderImage(music ? { ref: music.coverId || music.trackId } : info, music);
    window.CvTrackPresentation?.render(document, "theater", music?.trackId, music?.slideDirection);
    const playback = current?.loading ? "loading" : current?.playing ? "playing" : "paused";
    const stateLabel = current?.loading ? tr("Chargement") : current?.live && current?.playing ? tr("En direct") : current?.playing ? tr("En lecture") : tr("En pause");
    statePill.hidden = !ready;
    statePill.dataset.playback = playback;
    if (playbackState.textContent !== stateLabel) playbackState.textContent = stateLabel;
    toggle.dataset.playing = String(!!current?.playing);
    toggleLabel.textContent = current?.playing ? tr("Pause") : tr("Lire");
    toggle.disabled = !ready;
    slider.disabled = !bounded;
    back.disabled = music ? !music.canPrev : !bounded;
    forward.disabled = music ? !music.canNext : !bounded;
    skipLabels(music);
    time.hidden = !bounded;
    actions.hidden = !ready;
    tracks.hidden = !ready || !!music;
    renderMusic(music);
    const pos = Number(current?.position) || 0;
    if (inputSession !== current?.session) {
      dragging = false;
      holdSeek = null;
      inputSession = current?.session;
    }
    if (holdSeek && (performance.now() > holdSeek.until || Math.abs(pos - holdSeek.position) < 0.55)) holdSeek = null;
    if (bounded) {
      slider.max = String(current.duration);
      if (!dragging) slider.value = String(holdSeek?.position ?? pos);
      updateTime();
    }
    chooseTrack(audio, music ? null : status?.audio, tr("Par défaut"));
    chooseTrack(subtitle, music ? null : status?.subtitles, tr("Désactivés"));
  }

  async function command(name, value) {
    try {
      const result = await theater.command(name, value);
      if (result === true || result?.ok === true) return true;
    } catch (_) {}
    announce(tr("Le second écran n’a pas reçu la commande."));
    return false;
  }

  async function closeMode() {
    close.disabled = true;
    try {
      const result = await theater.close();
      if (!result?.ok) announce(tr(errors[result?.error] || "Le retour sur un écran a échoué."));
    } catch (_) {
      announce(tr("Le retour sur un écran a échoué."));
    } finally {
      close.disabled = false;
    }
  }

  function sendMusic(name, value, session = musicStatus?.session) {
    if (!musicChannel || !state.active) {
      announce(tr("La fenêtre de lecture n’est pas prête."));
      return false;
    }
    musicChannel.postMessage({ type: "command", name, value, session: session ?? null });
    return true;
  }

  function seek(value) {
    if (slider.disabled || !Number.isFinite(Number(value))) return;
    const music = musicNow();
    const current = music || status;
    const position = Math.max(0, Math.min(current.duration, Number(value)));
    holdSeek = { position, until: performance.now() + 1600 };
    const sent = music ? sendMusic("seek", position) : command("seek", { position, session: status.session });
    Promise.resolve(sent).then(ok => {
      if (!ok) holdSeek = null;
      render();
    });
    render();
  }

  toggle.onclick = () => {
    const music = musicNow();
    if (music) sendMusic(music.playing ? "pause" : "play");
    else command(status?.playing ? "pause" : "play");
  };
  back.onclick = () => musicNow() ? sendMusic("previous") : seek(Number(slider.value) - 10);
  forward.onclick = () => musicNow() ? sendMusic("next") : seek(Number(slider.value) + 10);
  slider.addEventListener("pointerdown", () => { dragging = true; });
  slider.addEventListener("pointerup", () => { dragging = false; });
  slider.addEventListener("pointercancel", () => { dragging = false; render(); });
  slider.addEventListener("input", updateTime);
  slider.addEventListener("change", () => seek(slider.value));
  function displayVolume() {
    volumeLevel.textContent = tr("{n} %", { n: volume.value });
    volume.style.setProperty("--cv-theater-progress", volume.value + "%");
    volume.setAttribute("aria-valuetext", volumeLevel.textContent);
    const muted = Number(volume.value) === 0;
    mute.setAttribute("aria-pressed", String(muted));
    mute.title = muted ? tr("Rétablir le son") : tr("Couper le son");
    loudspeaker.hidden = muted;
    mutedSpeaker.hidden = !muted;
  }
  volume.addEventListener("input", () => {
    displayVolume();
    if (musicNow()) sendMusic("volume", Number(volume.value) / 100);
  });
  volume.addEventListener("blur", render);
  musicQueue.addEventListener("change", () => {
    if (musicNow()) sendMusic("queue-index", Number(musicQueue.value));
  });
  companion.addEventListener("click", event => {
    const button = event.target.closest("[data-music-action]");
    if (!button || !musicNow()) return;
    if (button === mute && event.pointerType === "touch") volumeGroup.dataset.volumeOpen = "true";
    sendMusic(button.dataset.musicAction);
  });
  document.addEventListener("pointerdown", event => {
    if (volumeGroup.dataset.volumeOpen && !volumeGroup.contains(event.target)) {
      delete volumeGroup.dataset.volumeOpen;
    }
  });
  musicTabs.addEventListener("click", event => {
    const button = event.target.closest("[data-music-view]");
    if (button && musicNow()) sendMusic("view", button.dataset.musicView);
  });
  for (const [field, name] of [[audio, "audio"], [subtitle, "subtitle"]]) {
    let session = null;
    field.addEventListener("focus", () => { session = status?.session; });
    field.addEventListener("change", () => {
      if (session === status?.session && !field.disabled) command(name, { id: Number(field.value), session });
    });
    field.addEventListener("blur", render);
  }
  collapse.onclick = () => {
    transport.hidden = !transport.hidden;
    companion.classList.toggle("is-folded", transport.hidden);
    collapse.setAttribute("aria-expanded", String(!transport.hidden));
    collapse.title = transport.hidden ? tr("Afficher les commandes") : tr("Replier les commandes");
    updateMusicFluid();
  };
  musicOptions.querySelector("[data-theater-eq]").onclick = event => window.CvMusicEq?.open(event.currentTarget);
  close.onclick = closeMode;

  function catalogTrack(raw) {
    const id = String(raw?.id || "");
    if (!trackId.test(id) || raw.local === true) return null;
    const result = { id };
    for (const field of ["title","artist","album","album_artist","album_key","primary_artist",
      "genre"]) {
      if (typeof raw[field] === "string") result[field] = raw[field].slice(0, 300);
    }
    if (trackId.test(raw.cover_id || "")) result.cover_id = String(raw.cover_id);
    for (const field of ["has_cover","has_lrc"]) {
      if (raw[field] === true || raw[field] === 1) result[field] = true;
    }
    for (const field of ["duration","track_no","disc_no","year"]) {
      if (Number.isFinite(Number(raw[field])) && Number(raw[field]) >= 0 && Number(raw[field]) < 86400) {
        result[field] = Number(raw[field]);
      }
    }
    if (raw._announce_by_language && typeof raw._announce_by_language === "object") {
      result._announce_by_language = {};
      for (const lang of ["en","fr"]) if (typeof raw._announce_by_language[lang] === "string") {
        result._announce_by_language[lang] = raw._announce_by_language[lang].slice(0, 620);
      }
    }
    return result;
  }

  function prepareTracks(items, index) {
    if (!Array.isArray(items) || !Number.isSafeInteger(index) || index < 0 || index >= items.length) return null;
    const first = Math.max(0, index - 4500);
    const queue = [];
    let selected = -1;
    for (let i = first; i < Math.min(items.length, first + 5000); i++) {
      const track = catalogTrack(items[i]);
      if (!track) continue;
      if (i === index) selected = queue.length;
      queue.push(track);
    }
    return selected >= 0 ? { queue, index: selected } : null;
  }

  function companionMode() { return theater.isCompanion || state.role === "companion"; }

  function routeMusic(items, index = 0, startAt = 0, options = {}) {
    if (!companionMode()) return false;
    const prepared = prepareTracks(items, index);
    if (prepared) {
      sendMusic("open-music", { ...prepared,
        position: Math.min(86400, Math.max(0, Number(startAt) || 0)),
        options: { savedSession: options?.savedSession === true, finite: options?.finite === true }
      }, null);
    } else announce(tr("Ce morceau est indisponible sur le second écran."));
    return true;
  }

  function routeMusicCommand(name, value) {
    if (!companionMode()) return false;
    if (name === "queue-add") {
      const items = Array.isArray(value) ? value.slice(0, 5000).map(catalogTrack).filter(Boolean) : [];
      if (items.length) sendMusic(name, items, null);
    } else if (name === "view") {
      sendMusic(name, value, musicStatus?.session);
    } else if (musicNow() && ["play","pause","toggle","seek","volume","previous","next","shuffle","repeat","mute"].includes(name)) {
      sendMusic(name, value);
    }
    return true;
  }

  function beginMusic() {
    if (state.role !== "output" || !state.active) return;
    if (player?.theaterSnapshot?.().active) player.close();
    queueMicrotask(() => {
      const music = window.Music;
      if (state.role !== "output" || player?.theaterSnapshot?.().active || !music?.track) return;
      if (!music._fsOpen?.()) music.openFull("cover");
      snapshot();
    });
  }

  musicChannel?.addEventListener("message", ({data}) => {
    if (!data) return;
    if (state.role === "companion" && data.type === "state") {
      const next = data.status;
      if (next?.kind === "music" && typeof next.active === "boolean") {
        musicStatus = next;
        render();
      }
      return;
    }
    if (!state.active || state.role !== "output" || data.type !== "command") return;
    const { name, value, session } = data;
    if (name === "open-live" && trackId.test(value?.id || "") && typeof value.title === "string") {
      const url = typeof API !== "undefined" && API.liveTvStreamUrl(value.id);
      if (url) player?.open(null, value.title.slice(0, 240), 0, null, url);
      return;
    }
    const music = window.Music;
    if (!music) return;
    if (name === "open-music") {
      const tracks = prepareTracks(value?.queue, value?.index);
      if (!tracks) return;
      const start = Number(value.position);
      music.play(tracks.queue, tracks.index, Number.isFinite(start) && start > 0 ? Math.min(86400, start) : 0,
        { savedSession: value.options?.savedSession === true, finite: value.options?.finite === true });
    } else if (name === "queue-add" && Array.isArray(value)) {
      const items = value.slice(0, 5000).map(catalogTrack).filter(Boolean);
      if (items.length) music.cvTheaterApply?.(name, items);
    } else {
      const current = music.cvTheaterSnapshot?.();
      if (player?.theaterSnapshot?.().active || !current?.active || current.session !== session) return;
      if (["play","pause","toggle","previous","next","shuffle","repeat","like","mute","stop"].includes(name)
        || name === "view" && ["cover","lyrics","queue"].includes(value)
        || name === "volume" && typeof value === "number" && value >= 0 && value <= 1
        || name === "seek" && Number.isFinite(value) && value >= 0 && value <= 86400
        || name === "queue-index" && Number.isSafeInteger(value) && value >= 0 && value < 5000) {
        music.cvTheaterApply?.(name, value);
      }
    }
    snapshot();
  });

  artworkChannel?.addEventListener("message", ({data}) => {
    if (state.role !== "companion" || !data || !Number.isSafeInteger(data.session)) return;
    if (status?.active && data.session < status.session) return;
    const kinds = ["wide","poster","clip"];
    const kind = kinds.includes(data.kind) ? data.kind : "";
    const ref = typeof data.ref === "string" && (kind === "clip" ? trackId : imagePath).test(data.ref) ? data.ref : "";
    videoMedia = { session: data.session, kind, ref,
      title: typeof data.title === "string" ? data.title.slice(0, 240) : "",
      subtitle: typeof data.subtitle === "string" ? data.subtitle.slice(0, 240) : "" };
    render();
  });

  function snapshot() {
    if (state.role !== "output" || !state.active || !player?.theaterSnapshot) return;
    const data = player.theaterSnapshot();
    const media = data.active ? player.theaterMedia?.() : null;
    const artwork = media && { session: media.session, title: media.title, subtitle: media.subtitle, ...media.artwork };
    const artKey = JSON.stringify(artwork);
    if (artwork && artKey !== lastArtwork) artworkChannel?.postMessage(artwork);
    lastArtwork = artKey;
    const music = !data.active && window.Music?.cvTheaterSnapshot?.();
    const musicState = music ? { ...music,
      ambientLevel: music.playing ? window.CvMusicPulse?.sample(window.Music.audio) || 0 : 0,
    } : { kind: "music", active: false };
    const musicKey = JSON.stringify(musicState);
    if (musicKey !== lastMusicStatus) musicChannel?.postMessage({ type: "state", status: musicState });
    lastMusicStatus = musicKey;
    standby.hidden = data.active || musicState.active;
    const identity = JSON.stringify(data);
    if (identity !== lastStatus) {
      lastStatus = identity;
      theater.sendStatus(data);
    }
  }

  function update(next) {
    if (!next || typeof next.role !== "string") return;
    const previous = state.role;
    state = next;
    if (previous !== state.role) {
      status = state.status ?? null;
    } else if (state.status) status = state.status;
    document.documentElement.dataset.cvTheater = state.active ? state.role : "single";
    launch.hidden = state.role !== "single";
    if (state.active && state.role === "output") {
      if (previous !== "output") {
        if (player?.theaterSnapshot?.().active) player.expand();
        else if (window.Music?.cvTheaterSnapshot?.().active) beginMusic();
      }
      if (poll === null) poll = setInterval(snapshot, 400);
      snapshot();
    } else {
      clearInterval(poll);
      poll = null;
      lastStatus = "";
      lastArtwork = lastMusicStatus = "";
      standby.hidden = true;
    }
    render();
  }

  async function picker() {
    if (state.role === "companion") { await closeMode(); return; }
    if (dialog?.open || document.querySelector("dialog[open]")) return;
    dialog?.remove();
    dialog = document.createElement("dialog");
    const activeDialog = dialog;
    const opener = document.activeElement;
    dialog.className = "cv-theater-picker";
    dialog.setAttribute("aria-labelledby", "cv-theater-picker-title");
    dialog.setAttribute("aria-describedby", "cv-theater-picker-detail");
    dialog.innerHTML = `
      <header class="cv-theater-picker__header">
        <span class="cv-theater-picker__emblem">${icon}</span>
        <div>
          <h2 id="cv-theater-picker-title">Deux écrans</h2>
          <p id="cv-theater-picker-detail">Garde le catalogue ici et choisis où afficher le lecteur.</p>
        </div>
        <button type="button" class="cv-theater-picker__close" aria-label="Fermer" autofocus>
          ${svg('<path d="m6 6 12 12M18 6 6 18"/>')}
        </button>
      </header>
      <div class="cv-theater-picker__choices" role="group" aria-label="Écrans détectés"></div>
      <p class="cv-theater-picker__status" role="status">Détection des écrans…</p>`;
    const closeButton = activeDialog.querySelector(".cv-theater-picker__close");
    closeButton.onclick = () => activeDialog.close();
    activeDialog.addEventListener("keydown", event => {
      if (event.key !== "Escape") return;
      event.preventDefault();
      event.stopPropagation();
      activeDialog.close();
    });
    dialog.addEventListener("close", () => {
      activeDialog.remove();
      if (dialog === activeDialog) {
        dialog = null;
        if (opener instanceof HTMLElement && opener.isConnected) opener.focus({ preventScroll: true });
      }
    }, { once: true });
    document.body.append(dialog);
    dialog.showModal();
    const info = activeDialog.querySelector("[role=status]");
    const choices = activeDialog.querySelector(".cv-theater-picker__choices");
    const detail = activeDialog.querySelector("#cv-theater-picker-detail");
    const showStatus = (message, failed = false) => {
      info.textContent = message;
      info.toggleAttribute("data-error", failed);
    };
    try {
      const next = await theater.state();
      if (!activeDialog.open) return;
      update(next);
      showStatus("");
      if (next.active) {
        detail.textContent = tr("Le catalogue et le lecteur sont sur deux écrans.");
        const unite = document.createElement("button");
        unite.type = "button";
        unite.className = "cv-theater-picker__unite";
        unite.textContent = tr("Réunir les écrans");
        unite.onclick = async () => { await closeMode(); if (!state.active) activeDialog.close(); };
        choices.append(unite);
        return;
      }
      const displays = [...next.displays].sort((a, b) => Number(b.current) - Number(a.current));
      if (displays.length < 2) {
        detail.textContent = tr("Les écrans détectés par Windows s’affichent ici.");
        showStatus(tr(errors.one_display));
      }
      for (const display of displays) {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "cv-theater-picker__screen";
        button.toggleAttribute("data-current", display.current);
        button.disabled = display.current || displays.length < 2;
        const displayIcon = display.current
          ? '<path d="M7.5 7.5h3v2.5h-3zm6 0h3v2.5h-3zm-6 5h3V15h-3zm6 0h3V15h-3z"/>'
          : '<path d="m10.1 8.4 4.8 2.9-4.8 2.9z"/>';
        button.innerHTML = `
          <span class="cv-theater-picker__monitor">${svg('<rect x="3" y="4" width="18" height="14" rx="2"/><path d="M8 21h8m-4-3v3"/>' + displayIcon)}</span>
          <span class="cv-theater-picker__name"></span>
          <span class="cv-theater-picker__resolution"></span>
          <span class="cv-theater-picker__screen-role">${display.current ? tr("Catalogue") : tr("Afficher le lecteur")}
            ${display.current ? "" : svg('<path d="M5 12h14m-6-6 6 6-6 6"/>')}
          </span>`;
        button.querySelector(".cv-theater-picker__name").textContent = display.label;
        if (display.width > 0 && display.height > 0) {
          button.querySelector(".cv-theater-picker__resolution").textContent = `${display.width} × ${display.height}`;
        }
        button.onclick = async () => {
          const destinations = [...choices.querySelectorAll("button:not(:disabled)")];
          destinations.forEach(item => { item.disabled = true; });
          button.toggleAttribute("data-pending", true);
          closeButton.focus({ preventScroll: true });
          showStatus(tr("Préparation du second écran…"));
          let result;
          try { result = await theater.open(display.id); } catch (_) {}
          if (!activeDialog.open) return;
          if (result?.ok) { activeDialog.close(); return; }
          showStatus(tr(errors[result?.error] || "Impossible d’ouvrir le second écran."), true);
          button.removeAttribute("data-pending");
          destinations.forEach(item => { item.disabled = false; });
          if (document.activeElement === closeButton) button.focus({ preventScroll: true });
        };
        choices.append(button);
      }
    } catch (_) {
      if (activeDialog.open) showStatus(tr("Impossible de lire la liste des écrans."), true);
    }
  }

  function routePlayback(filePath, name, position, context, liveUrl, directUrl) {
    if (!theater.isCompanion && state.role !== "companion") return false;
    if (!state.active) {
      announce(tr("Le second écran est en cours de connexion."));
      return true;
    }
    if (liveUrl) {
      let id = "";
      try {
        const url = new URL(liveUrl, location.origin);
        const match = url.origin === location.origin && /^\/api\/livetv\/stream\/([^/]+)$/.exec(url.pathname);
        if (match) id = decodeURIComponent(match[1]);
      } catch (_) {}
      if (trackId.test(id)) sendMusic("open-live", { id, title: String(name || tr("En direct")).slice(0, 240) }, null);
      else announce(tr("Ouvre ce direct depuis la fenêtre qui affiche la vidéo."));
      return true;
    }
    const time = Math.max(0, Math.min(24 * 3600, Number(position) || 0));
    const title = String(name || "").slice(0, 240);
    if (directUrl) {
      const id = /\/api\/music\/video\/stream\/([^?&#/]+)/.exec(String(directUrl))?.[1];
      if (!id) announce(tr("Ouvre cette vidéo depuis la fenêtre qui affiche le film."));
      else {
        try { command("open-media", { kind: "clip", ref: decodeURIComponent(id), title, position: time }); }
        catch (_) { announce(tr("Ce clip n’est pas disponible sur le second écran.")); }
      }
      return true;
    }
    if (!filePath) return true;
    const current = context?.episodes?.[context.currentIndex];
    const episode = context?.showKey && !context.isChannel ? {
      show_key: context.showKey,
      season: Number(current?.season_number) || 0,
      episode: Number(current?.episode_number) || 0,
    } : null;
    command("open-media", episode ? { kind: "episode", ref: filePath, title, position: time, episode }
      : { kind: "movie", ref: filePath, title, position: time });
    return true;
  }

  function openMedia(media) {
    if (!media || !player || typeof API === "undefined") return;
    const { kind, ref, episode, position, title: label } = media;
    if (kind === "clip") {
      player.open(null, label, position, null, null, API.mvStreamUrl(ref));
      return;
    }
    if (kind === "movie") { player.open(ref, label, position); return; }
    if (kind !== "episode" || !episode?.show_key) return;
    const { show_key, season, episode: number } = episode;
    const fallback = { file_path: ref, season_number: season, episode_number: number };
    const pending = API.seriesDetail(show_key).catch(() => null);
    const context = {
      showKey: show_key, seriesName: String(label || "").split(" — ")[0],
      currentIndex: 0, episodes: [fallback], detailsPending: pending,
    };
    player.open(ref, label, position, context);
  }

  theater.onCommand((name, value) => {
    if (state.role !== "output" || !state.active) return;
    if (name === "open-media") { openMedia(value); return; }
    player?.theaterCommand?.(name, value);
    snapshot();
  });
  theater.onStatus(next => { status = next; render(); });
  theater.onState(update);
  theater.state().then(update).catch(() => {});
  document.addEventListener("cv:theater-picker", picker);
  window.CvTheater = {
    picker, routePlayback, routeMusic, routeMusicCommand, beginMusic,
    output: () => state.role === "output" && state.active,
    videoActive: () => state.role === "output" && state.active && !!player?.theaterSnapshot?.().active
  };
})();
