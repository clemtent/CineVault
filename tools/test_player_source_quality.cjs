'use strict';
const { readFileSync } = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const { test } = require('node:test');

const source = readFileSync(path.join(__dirname, '../static_next/js/player-engine.js'), 'utf8');
const remux = { status: 'ok', direct: false, mode: 'remux', width: 3840, height: 2160, hdr: true };
const settle = () => new Promise(setImmediate);

function player() {
  const calls = [], probes = [], errors = [], fallbacks = [];
  const video = Object.assign(new EventTarget(), {
    src: '',
    readyState: 2,
    paused: true,
    currentTime: 0,
    videoWidth: 3840,
    videoHeight: 2160,
    buffered: { length: 0 },
    canPlayType: () => 'maybe',
    getAttribute: () => video.src,
    removeAttribute: () => { video.src = ''; },
    load() {},
    play() { video.paused = false; return Promise.resolve(); },
    pause() { video.paused = true; },
  });
  const window = new EventTarget();
  const API = {
    streamUrl(file, start, audio, quality, compat, options) {
      calls.push({ file, start, audio, quality, compat, copy: options?.copy ?? false });
      return '/api/stream?test=1';
    },
    async streamCheck(file, options) {
      probes.push({ file, ...options });
      return { ...remux, start: options.t > 0 ? 116.25 : 0 };
    },
    withTk: url => url,
  };
  vm.runInNewContext(source, {
    window, navigator: { onLine: true }, API,
    setTimeout, clearTimeout, setInterval: () => 1, clearInterval() {},
  });
  const engine = window.CvEngine.create(video, { fatal: value => errors.push(value), fallback: value => fallbacks.push(value) });
  return { engine, video, API, calls, probes, errors, fallbacks };
}

test('prefer UHD remux, preserve selected audio and position, and use identical check options', async () => {
  const { engine, video, calls, probes } = player();
  engine.openLibrary({ path: 'film.mkv', start: 120, audio: 2, check: remux, session: 'player1' });
  assert.equal(engine.mode, 'progressive');
  assert.equal(engine.info().videoCopy, true);
  assert.deepEqual(calls[0], {
    file: 'film.mkv', start: 120, audio: 2, quality: 'original', compat: false, copy: true,
  });
  assert.deepEqual(probes[0], {
    file: 'film.mkv', t: 120, audio: 2, quality: 'original', compat: false, copy: true, cv_session: 'player1',
  });
  await settle();
  video.currentTime = 7.5;
  video.dispatchEvent(new Event('canplay'));
  assert.equal(engine.time(), 123.75);
  engine.setAudio(1);
  assert.equal(calls.at(-1).audio, 1);
  assert.equal(calls.at(-1).start, 123.75);
  assert.equal(calls.at(-1).copy, true);
  engine.setQuality('1080p');
  assert.equal(engine.mode, 'hls-native');
  assert.match(video.src, /quality=1080p/);
  assert.match(video.src, /audio=1/);
  assert.equal(engine.info().videoCopy, false);
});

test('an explicit 4K request takes the known direct route first', () => {
  const { engine, calls } = player();
  engine.openLibrary({ path: 'film.mp4', start: 120, quality: '4k', check: { ...remux, direct: true, mode: 'direct' } });
  assert.equal(engine.mode, 'direct');
  assert.equal(calls[0].quality, 'original');
  assert.equal(calls[0].start, 0);
  engine.setAudio(2);
  assert.equal(engine.mode, 'progressive');
  assert.equal(calls[1].audio, 2);
  assert.equal(calls[1].copy, true);
});

test('a protected source does not automatically switch to a lower quality', async () => {
  const { engine, video, API, calls, errors, fallbacks } = player();
  API.streamCheck = async () => ({ status: 'copy_unavailable', reason: 'Vidéo d’origine indisponible' });
  engine.openLibrary({ path: 'film.mkv', check: remux });
  video.dispatchEvent(new Event('error'));
  await settle();
  assert.equal(errors.at(-1).status, 'quality_unavailable');
  assert.equal(fallbacks.length, 0);
  assert.equal(calls.length, 1);
  engine.forceCompat();
  assert.equal(calls.at(-1).compat, true);
  assert.equal(calls.at(-1).copy, false);
  assert.equal(engine.wantsPlay(), true);
  engine.setQuality('native');
  assert.equal(calls.at(-1).copy, true);
});

test('UHD conversion requests the original definition and rejects an older downgraded response', () => {
  const { engine, video, calls, errors } = player();
  engine.openLibrary({ path: 'film.mkv', check: { ...remux, mode: 'transcode' } });
  assert.equal(calls[0].quality, 'original');
  assert.equal(calls[0].copy, false);
  video.videoWidth = 1920;
  video.videoHeight = 1080;
  video.dispatchEvent(new Event('loadedmetadata'));
  assert.equal(errors.at(-1).status, 'quality_unavailable');
  assert.equal(video.src, '');
  assert.equal(calls.length, 1);
});

test('a server without the playback decision still has its legacy paths', () => {
  const { engine } = player();
  engine.openLibrary({ path: 'film.mp4', check: { _unsupported: true } });
  assert.equal(engine.mode, 'direct');
  engine.openLibrary({ path: 'film.mkv', check: { _unsupported: true } });
  assert.equal(engine.mode, 'hls-native');
});
