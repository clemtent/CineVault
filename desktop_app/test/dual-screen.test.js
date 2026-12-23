'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { test } = require('node:test');
const { DualScreen, mediaChoice, playbackCommand, playbackStatus } = require('../dual-screen');

const desktop = { id: 1, label: 'Bureau', bounds: { x: 0, y: 0, width: 1920, height: 1080 },
  workArea: { x: 0, y: 0, width: 1920, height: 1040 } };
const projector = { id: 2, label: 'Projecteur', bounds: { x: -1920, y: 0, width: 1920, height: 1080 },
  workArea: { x: -1920, y: 0, width: 1920, height: 1080 } };
const mainBounds = { x: 25, y: 50, width: 1200, height: 750 };

class Window extends EventEmitter {
  constructor(bounds) {
    super();
    this.webContents = new EventEmitter();
    this.bounds = bounds;
    this.normal = bounds;
    this.fullScreen = false;
    this.maximized = false;
    this.closed = false;
    this.loaded = [];
  }
  isDestroyed() { return this.closed; }
  getBounds() { return this.bounds; }
  getNormalBounds() { return this.normal; }
  isFullScreen() { return this.fullScreen; }
  isMaximized() { return this.maximized; }
  maximize() { this.maximized = true; }
  unmaximize() { this.maximized = false; }
  setFullScreen(value) { this.fullScreen = value; }
  setBounds(bounds) { this.bounds = bounds; }
  show() {}
  focus() {}
  loadURL(url) { this.loaded.push(url); return Promise.resolve(); }
  destroy() {
    this.closed = true;
    this.emit('closed');
  }
}

function fixture({ displays = [desktop, projector], load } = {}) {
  let companion;
  const output = new Window(mainBounds);
  const received = [];
  const manager = new DualScreen({
    screen: {
      getAllDisplays: () => displays,
      getDisplayMatching: () => desktop,
      getPrimaryDisplay: () => displays[0]
    },
    primary: () => output,
    companion: bounds => {
      companion = new Window(bounds);
      if (load) companion.loadURL = load;
      return companion;
    },
    origin: () => 'http://127.0.0.1:5174',
    send: (...message) => { received.push(message); return true; },
    log: () => {},
    show: false
  });
  return { manager, output, received, getCompanion: () => companion };
}

test('moving the playing window preserves its renderer and the desktop geometry', async () => {
  const { manager, output, getCompanion } = fixture();
  const player = output.webContents;
  output.maximize();
  assert.deepEqual(await manager.open('2'), { ok: true });
  assert.equal(output.webContents, player);
  assert.deepEqual(output.loaded, []);
  assert.deepEqual(output.bounds, projector.bounds);
  assert(output.fullScreen);
  const companion = getCompanion();
  assert.deepEqual(companion.loaded, ['http://127.0.0.1:5174']);
  assert.equal(manager.state(companion).role, 'companion');
  assert.equal(manager.state(output).outputId, '2');
  companion.destroy();
  assert.equal(manager.state(output).role, 'single');
  assert.deepEqual(output.bounds, mainBounds);
  assert(output.maximized);
  assert(!output.fullScreen);
});

test('closing or disconnecting a screen releases the companion without navigating the film', async () => {
  const displays = [desktop, projector];
  const { manager, output, getCompanion } = fixture({ displays });
  await manager.open('2');
  displays.pop();
  manager.displayRemoved(projector.id);
  assert(getCompanion().isDestroyed());
  assert.deepEqual(output.bounds, mainBounds);
  assert.deepEqual(output.loaded, []);
  assert.deepEqual(await manager.open('1'), { ok: false, error: 'one_display' });
});

test('a failed or interrupted companion load leaves the currently playing window untouched', async () => {
  const failure = fixture({ load: () => Promise.reject(new Error('offline')) });
  assert.deepEqual(await failure.manager.open('2'), { ok: false, error: 'server_unavailable' });
  assert(failure.getCompanion().isDestroyed());
  assert.deepEqual(failure.output.bounds, mainBounds);
  assert.equal(failure.output.fullScreen, false);
  const cancel = fixture({ load: () => new Promise(resolve => setImmediate(resolve)) });
  const opening = cancel.manager.open('2');
  cancel.manager.close();
  assert.deepEqual(await opening, { ok: false, error: 'window_unavailable' });
  assert.deepEqual(cancel.output.bounds, mainBounds);
});

test('the control window forwards only bounded commands for the current film', async () => {
  const { manager, received, output } = fixture();
  await manager.open('2');
  assert(manager.publish({ active: true, session: 4, position: 21.25, duration: 120,
    audio: [{ id: 0, label: 'VFQ' }], subtitles: [{ id: -1, label: 'Désactivés' }] }));
  assert(!manager.command('audio', { id: 0, session: 3 }));
  assert(!manager.command('audio', { id: 1, session: 4 }));
  assert(!manager.command('seek', { position: 121.1, session: 4 }));
  assert(manager.command('seek', { position: 32.5, session: 4 }));
  assert.deepEqual(received.at(-1), [output, 'cv:theater-command', 'seek', { position: 32.5, session: 4 }]);
  assert(manager.command('subtitle', { id: -1, session: 4 }));
  assert(!manager.command('open-media', { kind: 'movie', ref: 'https://elsewhere.test/video' }));
  assert(manager.command('open-media', { kind: 'movie', ref: 'M:\\Films\\Titre.mkv' }));
  assert.deepEqual(received.at(-1).slice(1), [
    'cv:theater-command', 'open-media', { kind: 'movie', ref: 'M:\\Films\\Titre.mkv', position: 0, title: '' }
  ]);
});

test('live signals are not seekable and commands reject attacker-controlled URLs and invalid tracks', () => {
  const live = playbackStatus({
    session: 2, active: true, live: true, playing: true,
    position: Infinity, duration: -1, audio: [{ id: -1 }, { id: 3, label: 'VO' }, { id: 3, label: 'doublon' }]
  });
  assert.equal(live.position, 0);
  assert.equal(live.duration, 0);
  assert.equal(live.audio.length, 1);
  assert.equal(playbackCommand('seek', { position: 20, session: 2 }, live), null);
  assert.equal(playbackCommand('audio', { id: -1, session: 2 }, live), null);
  assert.equal(mediaChoice({ kind: 'clip', ref: '/api/music/video/stream/test' }), null);
  assert.equal(mediaChoice({ kind: 'movie', ref: 'file:///C:/test.mp4' }), null);
  assert(mediaChoice({ kind: 'episode', ref: '\\\\NAS\\Series\\Titre.mkv', position: 9.23,
    episode: { show_key: 'Série', season: 1, episode: 2 } }));
});
