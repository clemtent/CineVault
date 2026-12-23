/* Equalization is applied to the local music output; the server stream stays intact. */
(() => {
  "use strict";

  const Context = window.AudioContext || window.webkitAudioContext;
  const OfflineContext = window.OfflineAudioContext || window.webkitOfflineAudioContext;
  const bands = [31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].map(frequency => ({
    frequency,
    // English keeps the decimal point (31.5 Hz); French keeps its comma. Also drawn on the canvas.
    label: frequency < 1000 ? `${window.cvI18n?.isEn ? String(frequency) : String(frequency).replace(".", ",")} Hz` : `${frequency / 1000} kHz`,
    type: "peaking",
    q: Math.SQRT2
  }));
  const legacyBands = [
    { type: "lowshelf", frequency: 160 },
    { type: "peaking", frequency: 1000, q: .85 },
    { type: "highshelf", frequency: 6500 }
  ];
  const storagePrefix = "cv_music_eq_v2:";
  const legacyStoragePrefix = "cv_music_eq_v1:";
  const surfaces = [];
  const players = new Set();
  const sources = new WeakMap();
  const defaults = () => ({ enabled: false, gains: bands.map(() => 0) });
  const boundGain = value => Math.max(-12, Math.min(12, value));
  const cleanGain = value => Number.isFinite(value) ? boundGain(Math.round(value)) : 0;
  const dB = value => (value > 0 ? "+" : value < 0 ? "−" : "") + Math.abs(value) + " dB";
  let preferences = defaults();
  let storageKey = null;
  let graph = null;
  let resumePending = false;
  let dialog;
  let opener;
  let plotFilters;
  let plotRate;
  let plotKey;
  let plotCurve;
  let plotPeak = 0;
  let plotFrame = 0;
  let migrationFilters;

  function readAccount(force = false) {
    let identity;
    try { identity = typeof Auth !== "undefined" ? Auth.user?.id : null; } catch (_) {}
    const owner = identity == null ? "guest" : "account:" + encodeURIComponent(identity);
    const key = storagePrefix + owner;
    if (key === storageKey && !force) return;
    storageKey = key;
    preferences = defaults();
    try {
      const saved = JSON.parse(localStorage.getItem(key));
      if (Array.isArray(saved?.gains) && saved.gains.length === bands.length) {
        preferences = { enabled: saved.enabled === true, gains: saved.gains.map(cleanGain) };
      } else {
        const legacy = JSON.parse(localStorage.getItem(legacyStoragePrefix + owner));
        if (Array.isArray(legacy?.gains) && legacy.gains.length === legacyBands.length) {
          preferences = { enabled: legacy.enabled === true, gains: migrateGains(legacy.gains.map(cleanGain)) };
          localStorage.setItem(key, JSON.stringify(preferences));
        }
      }
    } catch (_) {}
    refresh();
  }

  function configure(update) {
    readAccount();
    preferences = { ...preferences, ...update };
    try { localStorage.setItem(storageKey, JSON.stringify(preferences)); } catch (_) {}
    refresh();
  }

  function localTrack(audio) {
    if (!audio?.getAttribute("src")) return false;
    try {
      const address = new URL(audio.src, location.href);
      return /^https?:$/.test(address.protocol) && address.origin === location.origin &&
        address.pathname.startsWith("/api/music/stream/");
    } catch (_) { return false; }
  }

  function makeFilters(context, definitions = bands) {
    return definitions.map(({ type, frequency, q }) => {
      const filter = context.createBiquadFilter();
      filter.type = type;
      filter.frequency.value = frequency;
      if (q !== undefined) filter.Q.value = q;
      return filter;
    });
  }

  function response(filters, gains, sampleFrequencies) {
    const totals = new Float32Array(sampleFrequencies.length);
    const magnitude = new Float32Array(sampleFrequencies.length);
    const phase = new Float32Array(sampleFrequencies.length);
    filters.forEach((filter, bandIndex) => {
      filter.gain.value = gains[bandIndex];
      filter.getFrequencyResponse(sampleFrequencies, magnitude, phase);
      magnitude.forEach((value, index) => {
        if (Number.isFinite(value) && value > 0) totals[index] += 20 * Math.log10(value);
      });
    });
    return totals;
  }

  function migrateGains(gains) {
    if (!gains.some(Boolean)) return defaults().gains;
    try {
      if (!migrationFilters) {
        const offline = new OfflineContext(1, 1, 48000);
        migrationFilters = { original: makeFilters(offline, legacyBands), newBands: makeFilters(offline) };
      }
      const centers = Float32Array.from(bands, ({ frequency }) => frequency);
      const wanted = response(migrationFilters.original, gains, centers);
      let result = Float32Array.from(wanted, boundGain);
      // Fit the old response at each octave center while accounting for overlap between new filters.
      for (let pass = 0; pass < 5; pass++) {
        const actual = response(migrationFilters.newBands, result, centers);
        result = result.map((gain, index) => boundGain(gain + .65 * (wanted[index] - actual[index])));
      }
      return Array.from(result, cleanGain);
    } catch (_) {
      const [bass, mid, high] = gains;
      return bands.map(({ frequency }) => cleanGain(bass / (1 + (frequency / 160) ** 2) +
        mid / (1 + (Math.log2(frequency / 1000) * 2.5) ** 2) + high / (1 + (6500 / frequency) ** 2)));
    }
  }

  const presets = {
    neutral: { label: "Neutre", gains: defaults().gains },
    bass: { label: "Basses renforcées", gains: migrateGains([6, 0, -1]) },
    voice: { label: "Voix", gains: migrateGains([-3, 4, 1]) },
    balanced: { label: "Graves et aigus", gains: migrateGains([4, -2, 4]) },
    soft: { label: "Écoute douce", gains: migrateGains([2, 0, -4]) }
  };
  migrationFilters = null;

  function createGraph() {
    const context = new Context({ latencyHint: "interactive" });
    const input = context.createGain();
    const dry = context.createGain();
    const ceiling = context.createGain();
    const wet = context.createGain();
    const filters = makeFilters(context);
    wet.gain.value = 0;
    input.connect(dry).connect(context.destination);
    filters.reduce((previous, filter) => previous.connect(filter), input.connect(ceiling)).connect(wet).connect(context.destination);
    context.addEventListener("statechange", () => {
      if (context.state === "running") apply();
      paint();
    });
    return { context, input, dry, wet, ceiling, filters, targets: new WeakMap() };
  }

  function ramp(parameter, value) {
    if (graph.targets.get(parameter) === value) return;
    const now = graph.context.currentTime;
    if (graph.targets.has(parameter)) {
      if (parameter.cancelAndHoldAtTime) parameter.cancelAndHoldAtTime(now);
      else {
        parameter.cancelScheduledValues(now);
        parameter.setValueAtTime(parameter.value, now);
      }
      parameter.linearRampToValueAtTime(value, now + .03);
    } else {
      parameter.setValueAtTime(value, now);
    }
    graph.targets.set(parameter, value);
  }

  function apply() {
    if (!graph || graph.context.state !== "running") return;
    graph.filters.forEach((filter, index) => ramp(filter.gain, preferences.gains[index]));
    const processed = preferences.enabled && preferences.gains.some(gain => gain !== 0);
    // The cascaded bands can overlap. Reserve headroom for the combined response.
    getCurve();
    ramp(graph.ceiling.gain, 10 ** (-plotPeak / 20));
    ramp(graph.dry.gain, processed ? 0 : 1);
    ramp(graph.wet.gain, processed ? 1 : 0);
    if (!processed) return;
    for (const audio of players) {
      if (sources.has(audio) || !localTrack(audio)) continue;
      try {
        const source = graph.context.createMediaElementSource(audio);
        source.connect(graph.input);
        sources.set(audio, source);
      } catch (_) { /* The player keeps its existing output path if a source cannot be attached. */ }
    }
  }

  function activate() {
    if (!Context || window.cinevaultDesktop?.theater?.isCompanion) return;
    const processing = preferences.enabled && preferences.gains.some(gain => gain !== 0);
    if (!graph && (!processing || ![...players].some(localTrack))) return;
    try {
      if (!graph) graph = createGraph();
      if (graph.context.state === "running") { apply(); return; }
      if (graph.context.state === "closed" || (resumePending && !navigator.userActivation?.isActive)) return;
      resumePending = true;
      graph.context.resume().then(apply).catch(() => {}).finally(() => {
        resumePending = false;
        paint();
      });
    } catch (_) { resumePending = false; }
  }

  function add(audio) {
    if (!localTrack(audio)) return;
    players.add(audio);
    readAccount();
    refresh();
  }

  function remove(audio) {
    players.delete(audio);
    const source = sources.get(audio);
    if (source) source.disconnect();
  }

  function refresh() {
    activate();
    paint();
  }

  const minFrequency = 20;
  const maxFrequency = 20000;
  const plotSteps = 256;
  const frequencyRatio = maxFrequency / minFrequency;
  const frequencies = Float32Array.from({ length: plotSteps + 1 },
    (_, index) => minFrequency * frequencyRatio ** (index / plotSteps));

  function getCurve() {
    const rate = graph?.context.sampleRate || 48000;
    const key = preferences.enabled ? [rate, ...preferences.gains].join(",") : "bypass";
    if (plotKey === key) return plotCurve;
    plotCurve = new Float32Array(frequencies.length);
    plotKey = key;
    plotPeak = 0;
    if (!preferences.enabled || !preferences.gains.some(Boolean)) return plotCurve;
    plotPeak = preferences.gains.reduce((sum, gain) => sum + Math.max(0, gain), 0);
    try {
      if (plotRate !== rate) {
        const analysis = OfflineContext ? new OfflineContext(1, 1, rate) : graph?.context;
        if (!analysis) return plotCurve;
        plotFilters = makeFilters(analysis);
        plotRate = rate;
      }
      const ceiling = rate * .499;
      const centers = bands.map(({ frequency }) => frequency);
      const samples = Float32Array.from([...frequencies, ...centers], frequency => Math.min(ceiling, frequency));
      const measured = response(plotFilters, preferences.gains, samples);
      plotCurve = measured.subarray(0, frequencies.length);
      plotPeak = Math.max(0, ...measured);
      if (plotPeak) plotPeak += .1;
    } catch (_) {}
    return plotCurve;
  }

  function drawPlot({ host, canvas, caption }, curve) {
    const { width, height } = canvas.getBoundingClientRect();
    if (!width || !height) return;
    const painter = canvas.getContext("2d");
    if (!painter) return;
    const pixelRatio = Math.min(2, window.devicePixelRatio || 1);
    canvas.width = Math.round(width * pixelRatio);
    canvas.height = Math.round(height * pixelRatio);
    painter.scale(pixelRatio, pixelRatio);

    const left = 43, right = width - 20, top = 8, bottom = height - 26;
    const span = right - left;
    const x = hz => left + Math.log(hz / minFrequency) / Math.log(frequencyRatio) * span;
    const scale = Math.max(12, Math.ceil(Math.max(...curve.map(Math.abs)) / 3) * 3);
    const margin = scale + 2;
    const y = db => top + (margin - db) / (2 * margin) * (bottom - top);
    const style = getComputedStyle(canvas);
    const labelColor = style.getPropertyValue("--cv-text-2").trim();
    // Canvas paints the current palette even if DOM colors are still transitioning.
    painter.strokeStyle = style.color;
    painter.strokeStyle = style.getPropertyValue(host.dataset.eqActive === "true" ? "--cv-eq-ink" : "--cv-text-2").trim();
    const color = painter.strokeStyle;
    painter.fillStyle = labelColor;
    painter.strokeStyle = labelColor;
    painter.font = `500 11px ${getComputedStyle(caption).fontFamily}`;
    painter.textBaseline = "middle";

    for (const tick of [scale, scale / 2, 0, -scale / 2, -scale]) {
      painter.globalAlpha = tick === 0 ? .45 : .16;
      painter.beginPath();
      painter.moveTo(left, y(tick));
      painter.lineTo(right, y(tick));
      painter.stroke();
      if (tick === 0 || Math.abs(tick) === scale) {
        painter.globalAlpha = 1;
        painter.textAlign = "right";
        painter.fillText(dB(tick), left - 7, y(tick));
      }
    }
    const labelIndexes = width < 460 ? [1, 3, 5, 7, 9] : [0, 2, 4, 6, 8];
    bands.forEach(({ frequency, label }, index) => {
      painter.globalAlpha = .18;
      painter.beginPath();
      painter.moveTo(x(frequency), top);
      painter.lineTo(x(frequency), bottom);
      painter.stroke();
      if (!labelIndexes.includes(index)) return;
      painter.globalAlpha = 1;
      painter.textAlign = "center";
      painter.fillText(label, x(frequency), bottom + 15);
    });

    const trace = () => curve.forEach((level, index) => {
      const point = left + span * index / plotSteps;
      if (index === 0) painter.moveTo(point, y(level));
      else painter.lineTo(point, y(level));
    });
    painter.beginPath();
    trace();
    painter.lineTo(right, y(0));
    painter.lineTo(left, y(0));
    painter.closePath();
    painter.globalAlpha = .15;
    painter.fillStyle = color;
    painter.fill();
    painter.beginPath();
    trace();
    painter.globalAlpha = 1;
    painter.lineWidth = 2.25;
    painter.lineJoin = "round";
    painter.strokeStyle = color;
    painter.stroke();
    bands.forEach(({ frequency }) => {
      const position = x(frequency);
      const pointIndex = Math.round((position - left) / span * plotSteps);
      painter.beginPath();
      painter.arc(position, y(curve[pointIndex]), width < 460 ? 2.5 : 3, 0, 2 * Math.PI);
      painter.fill();
    });
  }

  function schedulePlot() {
    if (plotFrame) return;
    plotFrame = requestAnimationFrame(() => {
      plotFrame = 0;
      const curve = getCurve();
      surfaces.forEach(surface => drawPlot(surface, curve));
    });
  }

  const resizePlot = typeof ResizeObserver === "function" ? new ResizeObserver(schedulePlot) : null;
  const presetButtons = Object.entries(presets).map(([key, { label }]) =>
    `<button type="button" data-eq-preset="${key}" aria-pressed="false">${tr(label)}</button>`).join("");
  const bandControls = bands.map(({ label }, index) => `<label class="cv-music-eq__band" data-eq-value="0">
    <span class="cv-music-eq__band-name">${label}</span>
    <output aria-hidden="true">0 dB</output>
    <input aria-label="${label}" data-eq-band="${index}" type="range" min="-12" max="12" step="1" value="0">
  </label>`).join("");
  const controls = `<figure class="cv-music-eq__plot">
    <figcaption class="cv-music-eq__plot-head"><span>Réponse en fréquence</span><span class="cv-music-eq__status" role="status"></span></figcaption>
    <canvas aria-hidden="true"></canvas>
  </figure>
  <fieldset class="cv-music-eq__presets"><legend>Préréglages</legend>
    <div class="cv-music-eq__choices">${presetButtons}</div>
  </fieldset>
  <div class="cv-music-eq__bands">${bandControls}</div>`;

  function mount(host) {
    const header = host.querySelector(".cv-music-eq__head");
    const toggle = document.createElement("label");
    toggle.className = "cv-music-eq__enable";
    toggle.innerHTML = `<span aria-hidden="true"></span><input class="cv-switch" data-eq-enable type="checkbox" role="switch" aria-label="Activer l’égaliseur">`;
    header.insertBefore(toggle, header.querySelector(".cv-iconbtn"));
    host.insertAdjacentHTML("beforeend", controls);
    const enabled = toggle.querySelector("input");
    const toggleText = toggle.querySelector("span");
    const choices = [...host.querySelectorAll("[data-eq-preset]")];
    const sliders = [...host.querySelectorAll("[data-eq-band]")];
    const status = host.querySelector(".cv-music-eq__status");
    const canvas = host.querySelector("canvas");
    const caption = host.querySelector("figcaption");
    surfaces.push({ host, enabled, toggleText, choices, sliders, status, canvas, caption });
    resizePlot?.observe(canvas);
    enabled.addEventListener("change", () => configure({ enabled: enabled.checked }));
    choices.forEach(choice => choice.addEventListener("click", () => {
      configure({ enabled: true, gains: [...presets[choice.dataset.eqPreset].gains] });
    }));
    sliders.forEach((slider, index) => slider.addEventListener("input", () => {
      const gains = [...preferences.gains];
      gains[index] = cleanGain(slider.valueAsNumber);
      configure({ enabled: true, gains });
    }));
    paint();
  }

  function paint() {
    const preset = Object.entries(presets).find(([, choice]) =>
      choice.gains.every((value, index) => value === preferences.gains[index]))?.[0] || "custom";
    const active = preferences.enabled && preset !== "neutral";
    const status = !Context ? tr("Indisponible") : !active ? tr("Son d’origine") :
      preset === "custom" ? tr("Courbe personnalisée") : tr(presets[preset].label);
    for (const surface of surfaces) {
      surface.host.dataset.eqActive = String(active);
      surface.enabled.checked = preferences.enabled;
      surface.enabled.disabled = !Context;
      surface.toggleText.textContent = preferences.enabled ? tr("Actif") : tr("Inactif");
      surface.choices.forEach(choice => {
        choice.disabled = !Context;
        choice.setAttribute("aria-pressed", String(preferences.enabled && choice.dataset.eqPreset === preset));
      });
      surface.sliders.forEach((slider, index) => {
        const gain = preferences.gains[index];
        slider.disabled = !Context;
        slider.value = gain;
        slider.style.setProperty("--cv-eq-position", `${(gain + 12) / 24 * 100}%`);
        slider.closest(".cv-music-eq__band").dataset.eqValue = String(gain);
        slider.setAttribute("aria-valuetext", dB(gain));
        slider.previousElementSibling.value = dB(gain);
      });
      if (surface.status.textContent !== status) surface.status.textContent = status;
    }
    document.querySelectorAll("#mbar-eq, [data-theater-eq]").forEach(button => {
      button.dataset.eqActive = String(active);
    });
    schedulePlot();
  }

  function open(trigger = document.activeElement) {
    const active = document.querySelector("dialog[open]");
    if (active && active !== dialog) return;
    readAccount();
    if (!dialog) {
      dialog = document.createElement("dialog");
      dialog.id = "cv-music-eq-dialog";
      dialog.className = "cv-music-eq cv-music-eq--dialog";
      dialog.setAttribute("aria-labelledby", "cv-music-eq-title");
      dialog.innerHTML = `<div class="cv-music-eq__head"><h2 id="cv-music-eq-title" tabindex="-1" autofocus>Égaliseur musical</h2>
        <button class="cv-iconbtn" type="button" aria-label="Fermer l’égaliseur">
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m6 6 12 12M6 18 18 6"/></svg>
        </button></div>`;
      dialog.querySelector(".cv-iconbtn").addEventListener("click", () => dialog.close());
      dialog.addEventListener("keydown", event => {
        if (event.key !== "Escape") return;
        event.preventDefault();
        event.stopPropagation();
        dialog.close();
      });
      dialog.addEventListener("close", () => {
        if (opener?.isConnected) opener.focus({ preventScroll: true });
      });
      mount(dialog);
      document.body.append(dialog);
    }
    if (!dialog.open) {
      opener = trigger instanceof HTMLElement ? trigger : document.activeElement;
      (document.fullscreenElement || document.body).append(dialog);
      dialog.showModal();
    }
  }

  window.CvMusicEq = Object.freeze({ add, remove, activate, open });

  function bind() {
    document.querySelectorAll("[data-cv-music-eq]").forEach(mount);
    new MutationObserver(schedulePlot).observe(document.documentElement, {
      attributes: true, attributeFilter: ["data-cv-appearance", "data-cv-color-scheme", "style"]
    });
    window.addEventListener("resize", schedulePlot, { passive: true });
    document.fonts?.ready.then(schedulePlot);
    document.getElementById("mbar-eq")?.addEventListener("click", event => open(event.currentTarget));
    document.addEventListener("cv:auth-changed", () => readAccount());
    window.addEventListener("storage", event => { if (event.key === storageKey) readAccount(true); });
    document.addEventListener("pointerup", activate, { capture: true, passive: true });
    document.addEventListener("keydown", activate, { capture: true, passive: true });
    readAccount();
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", bind, { once: true });
  else bind();
})();
