(() => {
  "use strict";

  const modes = new Set(["default", "dark", "light", "console"]);
  const storageKey = "cv_app_appearance";
  const system = matchMedia("(prefers-color-scheme: dark)");
  const root = document.documentElement;
  const native = window.cinevaultDesktop?.appearance;
  let setRevision = 0;
  let settings;
  let mode = "default";

  function storedMode() {
    try {
      const value = localStorage.getItem(storageKey);
      return modes.has(value) ? value : "default";
    } catch (_) {
      return "default";
    }
  }

  function syncSettings() {
    if (!settings) return;
    const input = settings.querySelector(`input[name="cv-app-appearance"][value="${mode}"]`);
    if (input) input.checked = true;
  }

  function apply(value, nativeScheme) {
    const next = modes.has(value) ? value : "default";
    const systemScheme = nativeScheme === "light" || nativeScheme === "dark"
      ? nativeScheme : system.matches ? "dark" : "light";
    const scheme = next === "default" ? systemScheme : next === "light" ? "light" : "dark";
    if (storedMode() !== next) {
      try { localStorage.setItem(storageKey, next); } catch (_) {}
    }
    mode = next;
    root.dataset.cvAppearance = next;
    root.dataset.cvColorScheme = scheme;
    const theme = document.querySelector('meta[name="theme-color"]');
    if (theme) theme.content = scheme === "light" ? "#F6F2EB" : "#000000";
    syncSettings();
    window.dispatchEvent(new Event("cv:appearance-change"));
  }

  async function set(value) {
    if (!modes.has(value)) return;
    const revision = ++setRevision;
    apply(value);
    if (!native) return;
    try {
      const updated = await native.set(value);
      if (updated && setRevision === revision) apply(updated.mode, updated.scheme);
    } catch (_) {}
  }

  function bindSettings() {
    settings = document.querySelector(".cv-appearance");
    if (!settings) return;
    settings.addEventListener("change", event => {
      const input = event.target;
      if (input.name === "cv-app-appearance" && input.checked) void set(input.value);
    });
    syncSettings();
  }

  const initial = storedMode();
  apply(initial);
  if (!native) {
    window.addEventListener("storage", event => {
      if (event.key === storageKey) apply(storedMode());
    });
    system.addEventListener("change", () => { if (mode === "default") apply(mode); });
  } else {
    native.onState(next => { if (next && modes.has(next.mode)) apply(next.mode, next.scheme); });
    native.state().then(next => {
      if (setRevision || !next || !modes.has(next.mode)) return;
      if (next.configured === false && initial !== "default") void set(initial);
      else apply(next.mode, next.scheme);
    }).catch(() => {});
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", bindSettings, { once: true });
  else bindSettings();
  window.CvAppearance = { set };
})();
