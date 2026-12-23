/* Thème du mini-lecteur musical : état privé du compte, cache local et synchronisation. */
(() => {
  "use strict";
  const THEMES = new Set(["immersive", "clear", "vinyl"]);
  const COLOR_MODES = new Set(["dark", "light"]);
  const LYRICS_MOTION = new Set(["full", "auto", "reduced"]);
  const PREFIX = "cv_music_pip_theme_v1:";
  const listeners = new Set();
  const writes = new Map();
  const records = new Map(), stored = new Map();
  let account = null, accountAuth = "", theme = "clear", colorMode = "dark", lyricsMotion = "full",
    animationsEnabled = true, wordEffectsEnabled = true, revision = 0, synced = false, pending = false;
  const valid = id => THEMES.has(id);
  const identity = user => user && user.id != null ? String(user.id) : null;
  const key = id => PREFIX + encodeURIComponent(id);
  const token = () => {
    try { return (typeof API !== "undefined" && API._tk ? API._tk() : localStorage.getItem("cv_token")) || ""; }
    catch (_) { return ""; }
  };
  function read(id, refresh = false) {
    if (id == null) return null;
    if (!refresh && records.has(id)) return records.get(id);
    try {
      let value;
      try { value = JSON.parse(localStorage.getItem(key(id)) || "null"); }
      catch (error) { if (!(error instanceof SyntaxError)) throw error; value = null; }
      if (value && valid(value.theme)) {
        const previous = records.get(id);
        const record = { theme: value.theme, colorMode: COLOR_MODES.has(value.colorMode) ? value.colorMode : "dark",
          lyricsMotion: LYRICS_MOTION.has(value.lyricsMotion) ? value.lyricsMotion : "full",
          animationsEnabled: typeof value.animationsEnabled === "boolean" ? value.animationsEnabled : previous?.animationsEnabled ?? true,
          wordEffectsEnabled: typeof value.wordEffectsEnabled === "boolean" ? value.wordEffectsEnabled : previous?.wordEffectsEnabled ?? true,
          dirty: !!value.dirty };
        records.set(id, record); stored.set(id, true);
        return record;
      }
      records.delete(id); stored.set(id, false);
      return null;
    } catch (_) { return records.get(id) || null; }
  }
  function save(id, value) {
    if (id == null) return;
    records.set(id, { ...value });
    try { localStorage.setItem(key(id), JSON.stringify(value)); stored.set(id, true); }
    catch (_) { stored.set(id, false); }
  }
  const status = () => ({ account, synced, pending, localSaved: !!stored.get(account) });
  function notify(changed = true) {
    if (changed) {
      listeners.forEach(fn => { try { fn(theme); } catch (_) {} });
      try { window.dispatchEvent(new CustomEvent("cv:music-pip-preference-change", { detail: { theme, colorMode, lyricsMotion, animationsEnabled, wordEffectsEnabled } })); } catch (_) {}
    }
    try { window.dispatchEvent(new CustomEvent("cv:music-pip-preference-status", { detail: status() })); } catch (_) {}
  }
  async function request(method, auth, expectedAccount, data) {
    if (!auth) throw new Error("auth");
    const controller = typeof AbortController === "undefined" ? null : new AbortController();
    let timer;
    try {
      return await Promise.race([
        fetch("/api/me/preferences", {
          method, cache: "no-store", credentials: "omit",
          headers: { "Content-Type": "application/json", "X-Auth-Token": auth, "X-CV-User-ID": expectedAccount },
          ...(controller ? { signal: controller.signal } : {}),
          ...(data ? { body: JSON.stringify(data) } : {}),
        }).then(async response => {
          if (!response.ok) throw new Error(String(response.status));
          const result = await response.json();
          if (String(result.user_id) !== expectedAccount) throw new Error("account");
          return result;
        }),
        new Promise((_, reject) => { timer = setTimeout(() => { controller?.abort(); reject(new Error("timeout")); }, 8000); }),
      ]);
    } finally { clearTimeout(timer); }
  }
  function push(id, auth) {
    const previous = writes.get(id) || Promise.resolve();
    const task = previous.catch(() => {}).then(async () => {
      const record = read(id);
      if (!record || !record.dirty) return true;
      if (account !== id || accountAuth !== auth || token() !== auth) return false;
      const sent = record.theme, sentMode = record.colorMode || "dark", sentMotion = record.lyricsMotion || "full";
      const sentAnimations = record.animationsEnabled !== false, sentWords = record.wordEffectsEnabled !== false;
      try {
        const data = await request("PATCH", auth, id, { music_pip_theme: sent, music_pip_color_mode: sentMode, music_lyrics_motion: sentMotion,
          music_animations_enabled: sentAnimations, music_lyrics_word_effects: sentWords });
        const receivedMotion = LYRICS_MOTION.has(data.music_lyrics_motion) ? data.music_lyrics_motion : "full";
        const receivedAnimations = typeof data.music_animations_enabled === "boolean" ? data.music_animations_enabled : true;
        const receivedWords = typeof data.music_lyrics_word_effects === "boolean" ? data.music_lyrics_word_effects : true;
        if (data.music_pip_theme !== sent || data.music_pip_color_mode !== sentMode || receivedMotion !== sentMotion ||
            receivedAnimations !== sentAnimations || receivedWords !== sentWords) throw new Error("unsupported");
        const current = read(id);
        if (current && current.theme === sent && (current.colorMode || "dark") === sentMode && (current.lyricsMotion || "full") === sentMotion &&
            (current.animationsEnabled !== false) === sentAnimations && (current.wordEffectsEnabled !== false) === sentWords)
          save(id, { theme: sent, colorMode: sentMode, lyricsMotion: sentMotion, animationsEnabled: sentAnimations, wordEffectsEnabled: sentWords, dirty: false });
        if (account === id && accountAuth === auth && token() === auth && theme === sent && colorMode === sentMode && lyricsMotion === sentMotion &&
            animationsEnabled === sentAnimations && wordEffectsEnabled === sentWords) { synced = true; pending = false; notify(false); }
        return true;
      } catch (_) {
        if (account === id && accountAuth === auth) { synced = false; pending = !!read(id)?.dirty; notify(false); }
        return false;
      }
    });
    writes.set(id, task);
    task.finally(() => { if (writes.get(id) === task) writes.delete(id); });
    return task;
  }
  async function loadUser(user) {
    const next = identity(user), load = ++revision;
    account = next;
    accountAuth = next == null ? "" : token();
    const local = read(next);
    theme = local?.theme || "clear";
    colorMode = local?.colorMode || "dark";
    lyricsMotion = local?.lyricsMotion || "full";
    animationsEnabled = local?.animationsEnabled ?? true;
    wordEffectsEnabled = local?.wordEffectsEnabled ?? true;
    synced = false; pending = !!local?.dirty;
    notify();
    if (next == null) return theme;
    const auth = accountAuth;
    if (local?.dirty) { await push(next, auth); return account === next ? theme : "clear"; }
    try {
      const data = await request("GET", auth, next);
      if (account !== next || revision !== load || accountAuth !== auth || token() !== auth) return theme;
      if (!valid(data.music_pip_theme)) throw new Error("unsupported");
      const nextMode = COLOR_MODES.has(data.music_pip_color_mode) ? data.music_pip_color_mode : "dark";
      const nextMotion = LYRICS_MOTION.has(data.music_lyrics_motion) ? data.music_lyrics_motion : "full";
      const nextAnimations = typeof data.music_animations_enabled === "boolean" ? data.music_animations_enabled : local?.animationsEnabled ?? true;
      const nextWords = typeof data.music_lyrics_word_effects === "boolean" ? data.music_lyrics_word_effects : local?.wordEffectsEnabled ?? true;
      const unsupported = (typeof data.music_animations_enabled !== "boolean" && !nextAnimations) ||
        (typeof data.music_lyrics_word_effects !== "boolean" && !nextWords);
      const changed = theme !== data.music_pip_theme || colorMode !== nextMode || lyricsMotion !== nextMotion ||
        animationsEnabled !== nextAnimations || wordEffectsEnabled !== nextWords;
      theme = data.music_pip_theme; colorMode = nextMode; lyricsMotion = nextMotion;
      animationsEnabled = nextAnimations; wordEffectsEnabled = nextWords; synced = !unsupported; pending = unsupported;
      save(next, { theme, colorMode, lyricsMotion, animationsEnabled, wordEffectsEnabled, dirty: unsupported });
      notify(changed);
    } catch (_) {
      if (account === next && revision === load) { synced = false; notify(false); }
    }
    return theme;
  }
  function update(id, mode, motion, animations = animationsEnabled, words = wordEffectsEnabled) {
    if (!valid(id) || !COLOR_MODES.has(mode) || !LYRICS_MOTION.has(motion) || typeof animations !== "boolean" || typeof words !== "boolean") return Promise.resolve(false);
    ++revision;
    const changed = theme !== id || colorMode !== mode || lyricsMotion !== motion || animationsEnabled !== animations || wordEffectsEnabled !== words;
    theme = id; colorMode = mode; lyricsMotion = motion; animationsEnabled = animations; wordEffectsEnabled = words;
    synced = false; pending = account != null;
    save(account, { theme, colorMode, lyricsMotion, animationsEnabled, wordEffectsEnabled, dirty: true });
    notify(changed);
    // Un autre onglet peut avoir connecté un autre compte sans actualiser Auth.user ici.
    // La préférence locale reste attachée au compte affiché ; aucun jeton étranger n'est envoyé.
    return account == null || !accountAuth || token() !== accountAuth
      ? Promise.resolve(false) : push(account, accountAuth);
  }
  const set = id => update(id, colorMode, lyricsMotion);
  const setColorMode = mode => update(theme, mode, lyricsMotion);
  const setLyricsMotion = mode => update(theme, colorMode, mode);
  window.CvMusicPiPPreference = {
    get: () => theme, set, getColorMode: () => colorMode, setColorMode, loadUser,
    getLyricsMotion: () => lyricsMotion, setLyricsMotion,
    getAnimationsEnabled: () => animationsEnabled,
    setAnimationsEnabled: enabled => typeof enabled === "boolean" ? update(theme, colorMode, lyricsMotion, enabled, wordEffectsEnabled) : Promise.resolve(false),
    getWordEffectsEnabled: () => wordEffectsEnabled,
    setWordEffectsEnabled: enabled => typeof enabled === "boolean" ? update(theme, colorMode, lyricsMotion, animationsEnabled, enabled) : Promise.resolve(false),
    getState: () => ({ theme, colorMode, lyricsMotion, animationsEnabled, wordEffectsEnabled }),
    shouldReduceLyrics: (osReduced = false, globalReduced = false) => !animationsEnabled || !!globalReduced || lyricsMotion === "reduced" || (lyricsMotion === "auto" && !!osReduced),
    reset: () => update("clear", "dark", "full", true, true), getStatus: status,
    subscribe(fn) { listeners.add(fn); return () => listeners.delete(fn); },
  };
  window.addEventListener("storage", event => {
    if (!event.key?.startsWith(PREFIX)) return;
    let owner;
    try { owner = decodeURIComponent(event.key.slice(PREFIX.length)); } catch (_) { return; }
    const record = read(owner, true);
    if (account == null || owner !== account) return;
    const next = record?.theme || "clear";
    const nextMode = record?.colorMode || "dark";
    const nextMotion = record?.lyricsMotion || "full";
    const nextAnimations = record?.animationsEnabled ?? true, nextWords = record?.wordEffectsEnabled ?? true;
    ++revision;
    const changed = theme !== next || colorMode !== nextMode || lyricsMotion !== nextMotion || animationsEnabled !== nextAnimations || wordEffectsEnabled !== nextWords;
    theme = next; colorMode = nextMode; lyricsMotion = nextMotion; animationsEnabled = nextAnimations; wordEffectsEnabled = nextWords;
    synced = !!record && !record.dirty; pending = !!record?.dirty;
    notify(changed);
  });
})();
