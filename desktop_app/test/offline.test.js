'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const { OfflineLibrary, normalizeItem, parseRange, writeJSON } = require('../offline');
const { describeBounds, restoreBounds } = require('../pip-bounds');

const BASE = 'http://fixture.local';
const USER = { id: 42, username: 'film', display_name: 'Test offline' };
const FILE = { kind: 'movie', ref: 'X:\\films\\A.mkv', title: 'A' };
const EXPECTED = 8;

function temp(t) {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'cinevault-offline-'));
  t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
  return folder;
}

async function until(predicate) {
  for (let attempts = 0; attempts < 100; attempts++) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  assert.fail('Condition timed out.');
}

test('offline queue keeps independent accounts and plays seekable local media after reopening', async t => {
  const folder = temp(t);
  const requests = [];
  const reply = async (target, options) => {
    const url = new URL(target);
    assert.equal(url.origin, BASE);
    assert.equal(options.headers['X-Auth-Token'], 'only-in-memory');
    requests.push({ url, options });
    switch (url.pathname) {
      case '/api/download':
        assert.equal(url.searchParams.get('format'), 'mp4');
        return new Response('testfilm', { headers: { 'Content-Type': 'video/mp4', 'Content-Length': String(EXPECTED), 'X-CineVault-Offline': 'mp4' } });
      case '/api/subtitles': return Response.json([{ url: '/api/subtitle?path=test.vtt', label: 'Français' }]);
      case '/api/subtitle': return new Response('WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nSalut.');
      case '/api/movies/progress':
        return options.method === 'POST' ? Response.json({ ok: true, applied: false, position: 181, duration: 400, updated_at: 1999999999 })
          : Response.json({ position: 10, duration: 400 });
      default: return new Response(null, { status: 404 });
    }
  };
  const library = new OfflineLibrary(folder, reply);
  library.setSession(BASE, 'only-in-memory', USER, 'fixture-server');
  assert.deepEqual(library.enqueue(FILE), { ok: true, state: 'queued' });
  await until(() => library.view().items[0]?.state === 'ready');
  assert.equal(library.view().items[0].position, 10);
  library.disconnect();

  const reopened = new OfflineLibrary(folder, reply);
  const item = reopened.view().items[0];
  assert.equal(reopened.view().online, false);
  assert.equal(item.subtitles[0].label, 'Français');
  const protocolRead = (src, headers) => reopened.file(new Request(src, { headers }), new URL(src).pathname);
  const media = protocolRead(item.src, { range: 'bytes=4-' });
  assert.equal(media.status, 206);
  assert.equal(media.headers.get('Content-Range'), 'bytes 4-7/8');
  assert.equal(await media.text(), 'film');
  assert.match(await protocolRead(item.subtitles[0].src).text(), /Salut\./);

  assert(reopened.progress({ key: item.key, position: 17, duration: 400 }));
  assert.equal(reopened.view().pending, 1);
  reopened.setSession(BASE, 'only-in-memory', USER, 'fixture-server');
  await until(() => reopened.view().pending === 0);
  const written = requests.find(({ options }) => options.method === 'POST');
  assert.equal(JSON.parse(written.options.body).position, 17);
  assert.equal(reopened.view().items[0].position, 181);
  assert(!fs.readFileSync(reopened.selectionFile, 'utf8').includes('only-in-memory'));

  reopened.setSession(BASE, 'only-in-memory', { ...USER, id: 43 }, 'fixture-server');
  assert.deepEqual(reopened.view().items, []);
  assert.equal(protocolRead(item.src).status, 404);
  reopened.forget();
  assert.equal(new OfflineLibrary(folder, reply).view().items.length, 0);
});

test('offline range validation and music item ids reject invalid inputs', () => {
  assert.deepEqual(parseRange('bytes=-3', 42), { start: 39, end: 41, partial: true });
  assert.deepEqual(parseRange('bytes=6-50', 24), { start: 6, end: 23, partial: true });
  assert.equal(parseRange('bytes=0-1,3-6', 24), null);
  assert.equal(parseRange('bytes=24-', 24), null);
  assert.equal(normalizeItem({ kind: 'music', ref: '../../files', title: 'Invalid' }), null);
  assert.equal(normalizeItem(FILE).key, normalizeItem({ ...FILE, ref: FILE.ref.toUpperCase() }).key);
});

test('moving offline storage keeps the original until the media and subtitles agree', async t => {
  const folder = temp(t);
  const library = new OfflineLibrary(path.join(folder, 'profile'), async () => new Response(null, {status: 404}));
  library.setSession(BASE, 'test-token', USER, 'fixture-server');
  const item = normalizeItem(FILE);
  const subtitle = item.key + '.0.vtt';
  const source = library.accountFolder;
  const original = path.join(source, item.key + '.media');
  fs.mkdirSync(source, {recursive: true});
  fs.writeFileSync(original, 'testfilm');
  fs.writeFileSync(path.join(source, subtitle), 'WEBVTT');
  library.catalog.items[item.key] = {...item, state: 'ready', total: 8, mime: 'video/mp4', subtitles: [{file: subtitle}]};
  library.catalog.progress[item.key] = {position: 19};
  writeJSON(library.indexFile, library.catalog);
  library.disconnect();

  library.setStorage(folder);
  const destination = path.join(library.storagePath, library.selection.key);
  fs.mkdirSync(destination);
  fs.writeFileSync(path.join(destination, subtitle), 'different');
  const conflict = await library.moveReady();
  assert.equal(conflict.moved, 0);
  assert.match(conflict.error, /déjà/);
  assert.equal(library.mediaPath(item.key), original);
  assert.equal(fs.readFileSync(original, 'utf8'), 'testfilm');

  fs.unlinkSync(path.join(destination, subtitle));
  assert.deepEqual(await library.moveReady(), {moved: 1, oldCopies: 0});
  assert.equal(fs.existsSync(original), false);
  const reopened = new OfflineLibrary(library.folder);
  assert.equal(reopened.view().items[0].position, 19);
  const {src} = reopened.view().items[0];
  assert.equal(await reopened.file(new Request(src), new URL(src).pathname).text(), 'testfilm');
  const unmounted = library.storagePath + '-unmounted';
  fs.renameSync(library.storagePath, unmounted);
  assert.equal(reopened.view().items[0].state, 'unavailable');
  fs.renameSync(unmounted, library.storagePath);
  assert.equal(reopened.view().items[0].state, 'ready');
});

test('music PiP remembers the same display and clamps placement after a display disappears', () => {
  const first = { id: 1, workArea: { x: 0, y: 0, width: 1280, height: 720 } };
  const second = { id: 2, workArea: { x: -1440, y: -50, width: 1440, height: 900 } };
  const actual = { x: -1000, y: 320, width: 380, height: 490 };
  const saved = describeBounds(actual, second);
  assert.deepEqual(restoreBounds(saved, [first, second], first), actual);
  assert.deepEqual(restoreBounds(saved, [first], first), { x: 884, y: 16, width: 380, height: 490 });
});

test('offline music position survives a restart and follows the newest server position', async t => {
  const folder = temp(t);
  const item = { kind: 'music', ref: 'a-title', title: 'Un morceau' };
  let saved;
  let writes = 0;
  const reply = async (target, options) => {
    const route = new URL(target).pathname;
    if (route === '/api/music/download/a-title') {
      return new Response('song', { headers: { 'Content-Type': 'audio/wav', 'Content-Length': '4' } });
    }
    assert.equal(route, '/api/music/offline-progress/a-title');
    if (options.method === 'POST') {
      const incoming = JSON.parse(options.body);
      assert(incoming.client_ts > 0);
      writes += 1;
      saved = { ...incoming, updated_at: incoming.client_ts, finished: false };
      return Response.json({ ok: true, applied: true, ...saved });
    }
    return Response.json({ ok: true, ...(saved || {}) });
  };
  let library = new OfflineLibrary(folder, reply);
  library.setSession(BASE, 'auth', USER, 'fixture');
  assert(library.enqueue(item).ok);
  await until(() => library.view().items[0]?.state === 'ready');
  library.disconnect();
  const [{ key }] = library.view().items;
  assert(library.progress({ key, position: 44, duration: 200, finished: false }));
  assert.equal(writes, 0);
  library = new OfflineLibrary(folder, reply);
  assert.equal(library.view().pending, 1);
  assert.equal(library.view().items[0].position, 44);
  library.setSession(BASE, 'auth', USER, 'fixture');
  await until(() => library.view().pending === 0);
  assert.equal(writes, 1);
  assert.equal(await library.musicResume(item.ref), 44);
  saved = { ...saved, updated_at: saved.updated_at + 60, position: 155 };
  assert.equal(await library.musicResume(item.ref), 155);
  saved = { ...saved, updated_at: saved.updated_at + 60, position: 200, finished: true };
  assert.equal(await library.musicResume(item.ref), 0);
});

test('Windows-only resume starts a track at its saved position and ignores displaced requests', async () => {
  const bundle = fs.readFileSync(path.join(__dirname, '../../static/js/desktop-offline.js'), 'utf8');
  const ordinaryWeb = { window: {} };
  vm.runInNewContext(bundle, ordinaryWeb);
  assert.equal(ordinaryWeb.window.CvDesktopOffline, undefined);

  let complete;
  const bridge = { downloadOffline() {}, refreshOffline: async () => {},
    offlineMusicResume: () => new Promise(resolve => { complete = resolve; }) };
  const desktop = { window: { cinevaultDesktop: bridge }, toast() {} };
  vm.runInNewContext(bundle, desktop);
  const track = { id: 'a-title' };
  const played = [];
  const player = { _listeningSession: 'first', _jam: () => false,
    play: ([selected], index, position) => played.push({ selected, index, position }) };
  let resume = desktop.window.CvDesktopOffline.resumeMusic(track, player);
  complete(43);
  await resume;
  assert.deepEqual(played, [{ selected: track, index: 0, position: 43 }]);
  resume = desktop.window.CvDesktopOffline.resumeMusic(track, player);
  player._listeningSession = 'other';
  complete(45);
  await resume;
  assert.equal(played.length, 1);
});
