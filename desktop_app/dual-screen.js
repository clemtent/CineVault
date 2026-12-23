'use strict';

const MAX_SECONDS = 7 * 24 * 60 * 60;
const isPosition = value => typeof value === 'number' && Number.isFinite(value) && value >= 0 && value <= MAX_SECONDS;
const isSession = value => Number.isSafeInteger(value) && value >= 0;
const safeText = (value, limit) => typeof value === 'string'
  ? value.replace(/[\x00-\x1f\x7f]/g, ' ').trim().slice(0, limit) : '';

function trackChoices(entries, minimum) {
  if (!Array.isArray(entries)) return [];
  const unique = new Set();
  return entries.slice(0, 192).flatMap(entry => {
    const id = entry?.id;
    if (!Number.isInteger(id) || id < minimum || id > 511 || unique.has(id)) return [];
    unique.add(id);
    return [{ id, label: safeText(entry.label, 120), selected: entry.selected === true }];
  });
}

function playbackStatus(input) {
  if (!input || typeof input !== 'object' || !isSession(input.session) || typeof input.active !== 'boolean') return null;
  return {
    active: input.active,
    playing: input.playing === true,
    loading: input.loading === true,
    live: input.live === true,
    title: safeText(input.title, 240),
    position: isPosition(input.position) ? input.position : 0,
    duration: isPosition(input.duration) ? input.duration : 0,
    session: input.session,
    audio: trackChoices(input.audio, 0),
    subtitles: trackChoices(input.subtitles, -1)
  };
}

function mediaChoice(input) {
  const { kind, ref, position = 0, episode } = input || {};
  if (!['movie', 'episode', 'clip'].includes(kind) || !isPosition(position)
      || typeof ref !== 'string' || !ref.trim() || ref.length > 3072 || /[\x00-\x1f\x7f]/.test(ref)) return null;
  if (kind === 'clip' && !/^[A-Za-z0-9_-]{1,192}$/.test(ref)) return null;
  if (kind !== 'clip' && !/^(?:[a-z]:[\\/]|\\\\|\/[^/])/i.test(ref)) return null;
  const choice = { kind, ref, position, title: safeText(input.title, 240) };
  if (kind === 'episode' && episode) {
    const { show_key: key, season, episode: number } = episode;
    if (typeof key !== 'string' || !key || key.length > 768 || /[\x00-\x1f\x7f]/.test(key)
        || ![season, number].every(value => Number.isInteger(value) && value >= 0 && value < 10000)) return null;
    choice.episode = { show_key: key, season, episode: number };
  }
  return choice;
}

function playbackCommand(name, value, status) {
  if (name === 'open-media') {
    const request = mediaChoice(value);
    return request && { name, value: request };
  }
  if (!status?.active) return null;
  if (['play', 'pause', 'toggle'].includes(name)) return { name };
  if (!value || value.session !== status.session) return null;
  if (name === 'seek' && !status.live && isPosition(value.position)
      && (status.duration <= 0 || value.position <= status.duration + 1)) {
    return { name, value: { position: value.position, session: value.session } };
  }
  const tracks = name === 'audio' ? status.audio : name === 'subtitle' ? status.subtitles : [];
  if (tracks.some(track => track.id === value.id)) return { name, value: { id: value.id, session: value.session } };
  return null;
}

class DualScreen {
  constructor({ screen, primary, companion, origin, send, log, show = true }) {
    this.screen = screen;
    this.primary = primary;
    this.makeCompanion = companion;
    this.origin = origin;
    this.send = send;
    this.log = log;
    this.show = show;
    this.layout = null;
    this.status = null;
  }

  get companion() { return this.layout?.companion || null; }
  get active() { return this.layout?.active === true; }

  state(window) {
    const layout = this.layout;
    const primary = this.primary();
    const current = layout?.controlId ?? (primary && !primary.isDestroyed()
      ? this.screen.getDisplayMatching(primary.getBounds()).id : null);
    return {
      role: window && window === layout?.companion ? 'companion' : this.active ? 'output' : 'single',
      active: this.active,
      outputId: this.active ? String(layout.outputId) : null,
      displays: this.screen.getAllDisplays().map((display, index) => ({
        id: String(display.id),
        label: safeText(display.label, 120) || `Écran ${index + 1}`,
        current: display.id === current,
        width: display.bounds.width,
        height: display.bounds.height
      })),
      status: this.status
    };
  }

  notifyDisplays() {
    for (const window of [this.primary(), this.companion]) {
      if (window && !window.isDestroyed()) this.send(window, 'cv:theater-state', this.state(window));
    }
  }

  displayRemoved(id) {
    if (this.layout && [this.layout.controlId, this.layout.outputId].includes(id)) this.close();
    else this.notifyDisplays();
  }

  async open(displayId) {
    if (typeof displayId !== 'string' || !/^-?\d{1,16}$/.test(displayId)) return { ok: false, error: 'window_unavailable' };
    const window = this.primary();
    const origin = this.origin();
    if (!window || window.isDestroyed() || !origin) return { ok: false, error: 'server_unavailable' };
    const displays = this.screen.getAllDisplays();
    if (displays.length < 2) return { ok: false, error: 'one_display' };
    const controlId = this.layout?.controlId ?? this.screen.getDisplayMatching(window.getBounds()).id;
    const selected = displays.find(display => String(display.id) === displayId);
    if (!selected) return { ok: false, error: 'window_unavailable' };
    if (selected.id === controlId) return { ok: false, error: 'same_display' };
    if (this.layout && !this.active) return { ok: false, error: 'busy' };
    if (this.active) {
      if (this.layout.outputId !== selected.id) {
        this.layout.outputId = selected.id;
        this.placeOutput(window, selected);
        this.notifyDisplays();
      }
      return { ok: true };
    }

    const originalBounds = window.getNormalBounds();
    const layout = {
      window, controlId, outputId: selected.id, originalBounds,
      fullScreen: window.isFullScreen(), maximized: window.isMaximized(),
      active: false, companion: null
    };
    this.layout = layout;
    let timeout;
    try {
      const companion = this.makeCompanion(originalBounds);
      layout.companion = companion;
      companion.once('closed', () => {
        if (this.layout === layout) this.close();
      });
      companion.webContents.on('render-process-gone', () => {
        if (this.layout === layout) this.close();
      });
      await Promise.race([
        companion.loadURL(origin),
        new Promise((_, reject) => { timeout = setTimeout(() => reject(new Error('Companion load timed out')), 12000); })
      ]);
      if (this.layout !== layout || origin !== this.origin() || window.isDestroyed() || companion.isDestroyed()) {
        if (this.layout === layout) this.close();
        return { ok: false, error: 'window_unavailable' };
      }
      if (layout.maximized || layout.fullScreen) companion.maximize();
      layout.active = true;
      this.placeOutput(window, selected);
      this.notifyDisplays();
      if (this.show) {
        companion.show();
        companion.focus();
      }
      return { ok: true };
    } catch (error) {
      if (this.layout === layout) this.close();
      this.log('Ouverture du mode deux écrans', error);
      return { ok: false, error: 'server_unavailable' };
    } finally {
      clearTimeout(timeout);
    }
  }

  placeOutput(window, display) {
    if (window.isFullScreen()) window.setFullScreen(false);
    if (window.isMaximized()) window.unmaximize();
    window.setBounds(display.bounds);
    window.setFullScreen(true);
  }

  close({ restore = true, focus = true } = {}) {
    const layout = this.layout;
    if (!layout) return { ok: true };
    this.layout = null;
    this.status = null;
    const { window, companion } = layout;
    if (companion && !companion.isDestroyed()) companion.destroy();
    if (!window.isDestroyed() && restore && layout.active) {
      window.setFullScreen(false);
      if (window.isMaximized()) window.unmaximize();
      const originalExists = this.screen.getAllDisplays().some(display => display.id === layout.controlId);
      const area = this.screen.getPrimaryDisplay().workArea;
      const target = originalExists ? layout.originalBounds : {
        x: area.x, y: area.y,
        width: Math.min(area.width, layout.originalBounds.width),
        height: Math.min(area.height, layout.originalBounds.height)
      };
      window.setBounds(target);
      if (layout.fullScreen) window.setFullScreen(true);
      else if (layout.maximized) window.maximize();
      if (focus && this.show) window.focus();
    }
    this.notifyDisplays();
    return { ok: true };
  }

  publish(input) {
    const status = playbackStatus(input);
    if (!status) return false;
    this.status = status;
    if (this.companion) this.send(this.companion, 'cv:theater-status', status);
    return true;
  }

  command(name, value) {
    if (!this.active) return false;
    const command = playbackCommand(name, value, this.status);
    return !!command && this.send(this.primary(), 'cv:theater-command', command.name, command.value);
  }
}

module.exports = { DualScreen, mediaChoice, playbackCommand, playbackStatus };
