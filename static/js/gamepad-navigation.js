(() => {
  "use strict";

  if (!window.cinevaultDesktop || typeof navigator.getGamepads !== "function") return;

  const $ = id => document.getElementById(id);
  const keys = { up: "ArrowUp", down: "ArrowDown", left: "ArrowLeft", right: "ArrowRight" };
  const focusQuery = 'a[href],button:not([disabled]),input:not([type="hidden"]):not([disabled]),select:not([disabled]),textarea:not([disabled]),summary,[role="button"][tabindex],[data-nav-row][tabindex]';
  const layers = '#login-overlay:not(.hidden),#app-ctx,.cv-detail-layer.visible,.overlay:not(.hidden),#actor-overlay:not(.hidden),.cv-more-sheet:not([hidden]),.cv-search-panel.so-visible,[aria-modal="true"]:not([hidden]):not(.hidden)';
  const held = new Map();
  let timer = 0, activeIndex = null, armed = false;

  function visible(element) {
    if (!element || element.disabled || element.getAttribute("aria-disabled") === "true") return false;
    if (window.cvNav && !window.cvNav.visible(element)) return false;
    return !!element.getClientRects().length && getComputedStyle(element).visibility === "visible";
  }

  function keyboard(key, repeat = false) {
    const event = new KeyboardEvent("keydown", { key, code: key, repeat, bubbles: true, cancelable: true });
    const element = document.activeElement || document.body;
    return !element.dispatchEvent(event);
  }

  function focus(element) {
    if (!element) return;
    element.focus({ preventScroll: true });
    window.cvNav?.reveal(element);
  }

  function player() {
    const element = $("player-overlay");
    return element && !element.classList.contains("hidden") && !element.classList.contains("minimized") ? element : null;
  }

  function companion() {
    const element = document.querySelector(".cv-theater-controls:not([hidden])");
    return element && document.documentElement.dataset.cvTheater === "companion" ? element : null;
  }

  function topLayer() {
    const native = [...document.querySelectorAll("dialog[open]")].filter(visible);
    if (native.length) return native.at(-1);
    const candidates = [...document.querySelectorAll(layers)].filter(visible);
    return candidates.sort((a, b) => (parseInt(getComputedStyle(a).zIndex, 10) || 0)
      - (parseInt(getComputedStyle(b).zIndex, 10) || 0)).at(-1);
  }

  function targets(layer) {
    const scopes = layer ? [layer] : [
      $("#views-wrap"), $("topbar"), $("sidebar"), companion(),
      document.querySelector("#player-overlay.minimized"), $("music-bar"),
    ];
    return scopes.flatMap(scope => scope ? [...scope.querySelectorAll(focusQuery)].filter(visible) : []);
  }

  function selectValue(select, direction) {
    const previous = select.selectedIndex;
    const step = direction === "left" ? -1 : 1;
    let next = previous + step;
    while (select.options[next]?.disabled) next += step;
    if (next < 0 || next >= select.options.length) return false;
    select.selectedIndex = next;
    select.dispatchEvent(new Event("change", { bubbles: true }));
    return true;
  }

  function navigate(direction, repeat) {
    const layer = topLayer();
    const video = !layer && player();
    const from = document.activeElement;
    const horizontal = direction === "left" || direction === "right";
    if (horizontal && from instanceof HTMLInputElement && from.type === "range" && companion()?.contains(from)) {
      (direction === "left" ? companion().querySelector("[data-back]") : companion().querySelector("[data-forward]"))?.click();
      return;
    }
    if (from instanceof HTMLSelectElement && horizontal
        && selectValue(from, direction)) return;
    if (video && !video.contains(from)) {
      keyboard("Enter");
      return;
    }
    if (keyboard(keys[direction], repeat) || document.activeElement !== from) return;
    const candidates = targets(layer || video);
    if (!from || !candidates.includes(from)) {
      const play = layer ? null : document.querySelector("#views-wrap .view.active #hero-play-btn");
      focus(visible(play) ? play : candidates[0]);
      return;
    }
    focus(window.cvNav?.pick(from, direction, candidates));
  }

  function activate(layer) {
    const from = document.activeElement;
    if (visible(from) && (!layer || layer.contains(from))) {
      if (from.matches("a[href],button,[role=button][tabindex]")) { from.click(); return; }
      if (from.matches("input,select,textarea")) return;
    }
    if (!layer && player()) {
      keyboard("Enter");
    } else {
      focus(targets(layer)[0]);
    }
  }

  function goBack(layer) {
    if (keyboard("Escape")) return;
    if (layer && topLayer() !== layer) return;
    if (layer instanceof HTMLDialogElement && layer.open) {
      if (layer.dispatchEvent(new Event("cancel", { cancelable: true }))) layer.close();
    } else if (document.fullscreenElement) {
      document.exitFullscreen().catch(() => {});
    } else if (window._navStack?.length) {
      window.navBack?.();
    }
  }

  function act(action, repeat = false) {
    document.documentElement.classList.add("cv-gamepad-focus");
    if (action in keys) { navigate(action, repeat); return; }
    const layer = topLayer();
    if (action === "select") { activate(layer); return; }
    if (action === "back") { goBack(layer); return; }
    if (layer) return;
    const video = player();
    const controls = companion();
    if (action === "media") {
      if (video) keyboard("MediaPlayPause");
      else if (controls) controls.querySelector("[data-toggle]")?.click();
      else if (document.querySelector("#player-overlay.minimized")) $("player-mini-play")?.click();
      else if (window.Music?.track) window.Music.toggle?.();
    } else if (action === "menu") {
      if (video) $("player-settings-btn")?.click();
      else if (controls) focus(controls.querySelector(".cv-theater-controls__expand"));
      else document.querySelector("#topbar .cv-workspace__launch")?.click();
    } else if (action === "tracks" && video) {
      $("player-sub-btn")?.click();
    } else if (action === "rewind" || action === "forward") {
      const forward = action === "forward";
      if (video) keyboard(forward ? "MediaFastForward" : "MediaRewind");
      else controls?.querySelector(forward ? "[data-forward]" : "[data-back]")?.click();
    }
  }

  function input(pad) {
    const button = index => pad.buttons[index]?.pressed === true;
    const result = {
      select: button(0), back: button(1), media: button(2), tracks: button(3),
      rewind: button(4), forward: button(5), menu: button(9),
      up: button(12), down: button(13), left: button(14), right: button(15),
    };
    const [x = 0, y = 0] = pad.axes;
    if (!result.up && !result.down && !result.left && !result.right) {
      const direction = Math.abs(x) > Math.abs(y) ? (x < 0 ? "left" : "right") : (y < 0 ? "up" : "down");
      if (Math.max(Math.abs(x), Math.abs(y)) > (held.has(direction) ? .43 : .58)) result[direction] = true;
    }
    return result;
  }

  function reset() {
    clearTimeout(timer);
    held.clear();
    activeIndex = null;
    armed = false;
    document.documentElement.classList.remove("cv-gamepad-focus");
  }

  function tick() {
    clearTimeout(timer);
    if (document.hidden || !document.hasFocus()) { reset(); return; }
    let available;
    try {
      available = Array.from(navigator.getGamepads()).filter(pad => pad?.connected && pad.mapping === "standard");
    } catch (_) { return; }
    const pad = available.find(item => item.index === activeIndex) || available[0];
    if (!pad) {
      reset();
      timer = setTimeout(tick, 250);
      return;
    }
    if (pad.index !== activeIndex) {
      held.clear();
      activeIndex = pad.index;
      armed = false;
    }
    const controls = input(pad);
    if (!armed && !Object.values(controls).some(Boolean)) armed = true;
    if (armed) {
      const now = performance.now();
      for (const [action, pressed] of Object.entries(controls)) {
        if (!pressed) { held.delete(action); continue; }
        const until = held.get(action);
        if (until === undefined) {
          act(action);
          held.set(action, action in keys ? now + 340 : Infinity);
        } else if (now >= until) {
          act(action, true);
          held.set(action, now + 95);
        }
      }
    }
    timer = setTimeout(tick, 32);
  }

  window.addEventListener("focus", tick);
  window.addEventListener("blur", reset);
  window.addEventListener("gamepadconnected", tick);
  window.addEventListener("gamepaddisconnected", tick);
  document.addEventListener("visibilitychange", tick);
  document.addEventListener("pointerdown", () => document.documentElement.classList.remove("cv-gamepad-focus"), true);
  tick();
})();
