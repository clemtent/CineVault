'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const current = fs.readFileSync(path.resolve(__dirname, '../static_next/js/music.js'), 'utf8');
const baseline = process.argv[2] && fs.readFileSync(process.argv[2], 'utf8');

function measure(source) {
  const counters = { writes: 0, queueScans: 0, hiddenLyrics: 0 };
  function element() {
    const attributes = new Map(), styles = new Map();
    const set = (map, key, value) => { counters.writes++; map.set(key, String(value)); };
    const node = {
      getAttribute: key => attributes.get(key) ?? null,
      setAttribute: (key, value) => set(attributes, key, value),
      style: { getPropertyValue: key => styles.get(key) || '', setProperty: (key, value) => set(styles, key, value) },
    };
    node.dataset = new Proxy({}, {
      get: (_, key) => attributes.get('data-' + key.replace(/[A-Z]/g, c => '-' + c.toLowerCase())),
      set: (_, key, value) => { set(attributes,'data-' + key.replace(/[A-Z]/g, c => '-' + c.toLowerCase()),value); return true; },
    });
    for (const [key, initial] of Object.entries({ value:'', disabled:false, tabIndex:-1, textContent:'', innerHTML:'' })) {
      let value = initial;
      Object.defineProperty(node, key, { get: () => value, set: next => { counters.writes++; value = typeof initial === 'string' ? String(next) : next; } });
    }
    Object.defineProperty(node, 'title', { get: () => attributes.get('title'), set: value => set(attributes, 'title', value) });
    Object.defineProperty(node.style, 'opacity', { set: value => set(styles, 'opacity', value) });
    return node;
  }
  const nodes = new Map();
  const getElementById = id => {
    if (!nodes.has(id)) nodes.set(id, element());
    return nodes.get(id);
  };
  const doc = { getElementById, querySelectorAll: selector => [getElementById(selector)] };
  const root = getElementById('pip-root');
  root.dataset.theme = 'normal';
  const queue = Array.from({ length: 1100 }, (_, i) => ({ id: String(i), title:`Titre ${i}`, artist:'Artiste', duration:240 }));
  queue.map = fn => { counters.queueScans++; return Array.prototype.map.call(queue, fn); };
  const M = {
    _pip: { doc, win: { innerHeight: 580 }, tab: 'queue', lastId: '0', lyricsStatus: 'ready' },
    audio:{ paused:true, muted:false, duration:240, currentTime:31 },
    track:queue[0], queue, qi:0, repeat:0, shuffle:false, lyricsOpen:false, lyricsStatus:'ready',
    lrc:[], _pipOpen:() => true, _updateFluid:() => {}, _pipTheme:() => 'normal', _volume:() => .7,
    _pipSyncDj:() => {}, _fsTick:() => {}, _msPosition:() => {}, _syncLyrics:() => counters.hiddenLyrics++,
    _pipAbs:url => url,
  };
  M._pip.lyrics = M.lrc;
  const context = { M, document:doc, window:{}, API:{ musicCoverUrl:id => `/cover/${id}` }, performance:{ now:() => 10000 } };
  const helpers = source.slice(source.indexOf('  const $ ='), source.indexOf('  const _artists ='));
  const pip = source.slice(source.indexOf('  M._pipTick ='), source.indexOf('  M._pipRenderLyrics ='));
  const time = source.slice(source.indexOf('  M._onTime ='), source.indexOf('  M._setPlayIcon ='));
  vm.runInNewContext(helpers + pip + time, context);
  M._pipTick();
  M._onTime();

  Object.keys(counters).forEach(key => { counters[key] = 0; });
  for (let i = 0; i < 40; i++) { M._pipTick(); M._onTime(); }
  const stationary = { ...counters };
  M.audio.currentTime = 38;
  M.audio.muted = true;
  M.qi = 1;
  M._pipTick();
  M._onTime();
  assert.equal(getElementById('pip-cur').textContent, '0:38');
  assert.equal(getElementById('mbar-cur').textContent, '0:38');
  assert.equal(getElementById('pip-volume-value').textContent, '0 %');
  assert.match(getElementById('pip-queue-list').innerHTML, /is-current" data-pip-queue="1"/);
  M.lyricsOpen = true;
  M._onTime();
  assert.ok(counters.hiddenLyrics > stationary.hiddenLyrics);
  return stationary;
}

const now = measure(current);
assert.deepEqual(now, { writes:0, queueScans:0, hiddenLyrics:0 });
const before = baseline ? measure(baseline) : undefined;
console.log(JSON.stringify({ simulatedTicks:40, tracks:1100, before, after:now }));
