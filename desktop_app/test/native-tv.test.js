'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const {EventEmitter} = require('node:events');
const {PassThrough} = require('node:stream');
const {create, validRect} = require('../native-tv');

const windowMock = (size = [800, 600], zoom = 1) => ({
  getContentSize: () => size,
  getNativeWindowHandle: () => { const buffer = Buffer.alloc(8); buffer.writeBigUInt64LE(12345n); return buffer; },
  webContents: {getZoomFactor: () => zoom},
});
const rect = {x: 10, y: 20, width: 400, height: 300};
const flush = async () => { await Promise.resolve(); await Promise.resolve(); };

class FakeChild extends EventEmitter {
  constructor(autoAck = true) {
    super(); this.exitCode = null; this.commands = []; this.autoAck = autoAck;
    this.stdout = new PassThrough(); this.stderr = new PassThrough(); this.stdin = new EventEmitter();
    this.stdin.write = (text, callback) => {
      const command = JSON.parse(text); this.commands.push(command);
      callback?.();
      if (this.autoAck) queueMicrotask(() => this.reply({requestId: command.requestId, ok: true}));
      return true;
    };
    this.stdin.end = text => { this.ended = true; this.commands.push(JSON.parse(text)); };
  }
  reply(value) { this.stdout.write(JSON.stringify(value) + '\n'); }
  ready() { this.reply({type: 'ready', ok: true, runtime: 'test-only'}); }
  kill() { this.killed = true; this.exitCode = 0; this.emit('exit', 0); }
}

function fixture(t, options = {}) {
  const folder = fs.mkdtempSync(path.join(__dirname, '.native-tv-'));
  fs.writeFileSync(path.join(folder, 'channels.json'), JSON.stringify({
    telequebec: {url: 'https://players.brightcove.net/fixed-player'},
    lcp: {url: 'https://geo.dailymotion.com/fixed-player'},
  }));
  const children = [], spawns = [], statuses = [];
  const api = create({window: windowMock(), folder, userData: path.join(folder, 'isolated-data'),
    onStatus: value => statuses.push(value),
    spawnHost: (...args) => { spawns.push(args); const child = new FakeChild(options.autoAck !== false); children.push(child); return child; },
    ...options,
  });
  t.after(() => {
    api.destroy(); children.forEach(child => { if (child.exitCode == null) child.kill(); });
    assert.equal(path.dirname(folder), __dirname); fs.rmSync(folder, {recursive: true, force: true});
  });
  return {api, children, spawns, statuses, folder};
}

test('validRect converts zoom once and clips against all four parent edges', () => {
  assert.deepEqual(validRect(rect, windowMock(), 1.5), {x: 15, y: 30, width: 600, height: 450});
  assert.deepEqual(validRect({x: -10, y: -20, width: 100, height: 100}, windowMock()), {x: 0, y: 0, width: 90, height: 80});
  assert.deepEqual(validRect({x: 790, y: 590, width: 100, height: 100}, windowMock()), {x: 790, y: 590, width: 10, height: 10});
  assert.deepEqual(validRect({x: 1000, y: 900, width: 100, height: 100}, windowMock()), {x: 800, y: 600, width: 0, height: 0});
});
test('validRect rejects invalid values, negative sizes, and invalid zoom before native conversion', () => {
  for (const value of [null, {}, {...rect, x: NaN}, {...rect, height: Infinity}, {...rect, width: -1}]) {
    assert.throws(() => validRect(value, windowMock()), /invalid_bounds/);
  }
  for (const zoom of [0, -1, NaN, Infinity, '1']) assert.throws(() => validRect(rect, windowMock(), zoom), /invalid_bounds/);
  assert.throws(() => validRect(rect, windowMock([NaN, 600])), /invalid_bounds/);
});
test('only compiled channel IDs are accepted; arbitrary URLs and prototype names do not spawn', async t => {
  const f = fixture(t);
  for (const id of ['https://evil.invalid/', '__proto__', 'constructor', '../telequebec', {}, null]) {
    assert.equal(f.api.canOpen(id), false); await assert.rejects(f.api.open(id, rect, 'account'), /unknown_channel/);
  }
  assert.equal(f.api.canOpen('telequebec'), true); assert.equal(f.spawns.length, 0);
});
test('invalid bounds and missing identities do not create a helper', async t => {
  const f = fixture(t);
  await assert.rejects(f.api.open('telequebec', {...rect, width: -1}, 'account'), /invalid_bounds/);
  for (const id of ['', undefined, {}, 'a'.repeat(8193)]) await assert.rejects(f.api.open('telequebec', rect, id), /authentication_required/);
  assert.equal(f.spawns.length, 0);
});
test('native command contains only ID and clipped bounds, with a stable hashed per-account profile', async t => {
  const f = fixture(t), account = 'https://server.example:443:42';
  const opened = f.api.open('telequebec', rect, account); f.children[0].ready(); await opened;
  const [exe, args, spawnOptions] = f.spawns[0];
  assert.equal(exe, path.join(f.folder, 'CineVaultTvHost.exe')); assert.equal(args[0], '12345');
  assert.equal(args[1], path.join(f.folder, 'isolated-data', 'tv-profiles', crypto.createHash('sha256').update(account).digest('hex')));
  assert.equal(args.length, 2); assert.equal(spawnOptions.windowsHide, true);
  assert.deepEqual(f.children[0].commands[0], {cmd: 'open', id: 'telequebec', rect, requestId: 1});
  await f.api.open('lcp', rect, account); assert.equal(f.children.length, 1);
});
test('account and server identity changes cannot share a profile or use an old helper', async t => {
  const f = fixture(t);
  for (const account of ['https://one:1', 'https://one:2', 'https://two:1']) {
    const opened = f.api.open('telequebec', rect, account); f.children.at(-1).ready(); await opened;
  }
  assert.equal(new Set(f.spawns.map(([, args]) => args[1])).size, 3);
  assert.equal(f.children[0].ended, true); assert.equal(f.children[1].ended, true);
});
test('stop rejects readiness immediately and does not wait for the old startup timeout', async t => {
  const f = fixture(t); const pending = assert.rejects(f.api.open('telequebec', rect, 'a'), /player_closed/);
  f.api.stop(); await pending; assert.equal(f.children[0].ended, true);
});
test('startup times out and retires only the corresponding helper', async t => {
  t.mock.timers.enable({apis: ['setTimeout']}); const f = fixture(t);
  const result = assert.rejects(f.api.open('telequebec', rect, 'a'), /webview_unavailable/);
  t.mock.timers.tick(20000); await result; t.mock.timers.tick(2000); assert.equal(f.children[0].killed, true);
});
test('a retired startup, late ready, exit, or oversized stdout cannot terminate a replacement', async t => {
  t.mock.timers.enable({apis: ['setTimeout']}); const f = fixture(t);
  const old = assert.rejects(f.api.open('telequebec', rect, 'old'), /player_closed/);
  const current = f.api.open('telequebec', rect, 'new'); f.children[1].ready(); await current; await old;
  f.children[0].ready(); f.children[0].stdout.write('x'.repeat(70000)); f.children[0].emit('exit', 1);
  t.mock.timers.tick(22000); await f.api.resize(rect);
  assert.notEqual(f.children[1].ended, true); assert.equal(f.children[1].commands.at(-1).cmd, 'rect');
});
test('stop rejects pending commands, and late replies cannot resolve a future request', async t => {
  const f = fixture(t, {autoAck: false}); const opened = f.api.open('telequebec', rect, 'a');
  f.children[0].ready(); await flush(); const first = f.children[0].commands[0];
  const closed = assert.rejects(opened, /player_closed/); f.api.stop(); await closed;
  const next = f.api.open('telequebec', rect, 'b'); f.children[1].ready(); await flush();
  const second = f.children[1].commands[0]; assert.notEqual(first.requestId, second.requestId);
  f.children[0].reply({requestId: second.requestId, ok: true});
  f.children[1].reply({requestId: second.requestId, ok: true}); await next;
});
test('command timeout is bounded and a subsequent command still works', async t => {
  t.mock.timers.enable({apis: ['setTimeout']}); const f = fixture(t, {autoAck: false});
  const result = assert.rejects(f.api.open('telequebec', rect, 'a'), /player_timeout/);
  f.children[0].ready(); await flush(); t.mock.timers.tick(15000); await result;
  f.children[0].autoAck = true; await f.api.resize(rect);
});
test('spawn exceptions and asynchronous process errors have bounded failures', async t => {
  const f = fixture(t, {spawnHost: () => { throw new Error('ENOENT'); }});
  await assert.rejects(f.api.open('telequebec', rect, 'a'), /webview_unavailable/);
  const g = fixture(t); const result = assert.rejects(g.api.open('telequebec', rect, 'a'), /webview_unavailable/);
  g.children[0].emit('error', new Error('ENOENT')); await result;
});
test('stdin errors and helper exits reject pending work without crashing', async t => {
  const f = fixture(t, {autoAck: false}); const result = assert.rejects(f.api.open('telequebec', rect, 'a'), /player_closed/);
  f.children[0].ready(); await flush(); f.children[0].stdin.emit('error', new Error('EPIPE')); await result;
  const g = fixture(t, {autoAck: false}); const exited = assert.rejects(g.api.open('telequebec', rect, 'a'), /player_closed/);
  g.children[0].ready(); await flush(); g.children[0].exitCode = 1; g.children[0].emit('exit', 1); await exited;
});
test('destroy prevents recreation while stop remains reusable', async t => {
  const f = fixture(t); f.api.destroy();
  await assert.rejects(f.api.open('telequebec', rect, 'a'), /player_closed/); assert.equal(f.children.length, 0);
  assert.deepEqual(await f.api.resize(rect), {ok: true});
});
test('malformed stdout is ignored, status is sanitized, and protocol overflow is bounded', async t => {
  const f = fixture(t); const result = f.api.open('telequebec', rect, 'a');
  f.children[0].stdout.write('noise\nnull\n[]\n'); f.children[0].ready(); await result;
  f.children[0].reply({type: 'navigation', ok: true, code: 'None', cookies: 'must-not-escape'});
  assert.deepEqual(f.statuses, [{type: 'navigation', ok: true, active: false, code: 'None'}]);
  const g = fixture(t); const overflow = assert.rejects(g.api.open('telequebec', rect, 'a'), /player_protocol_error/);
  g.children[0].stdout.write('x'.repeat(65537)); await overflow;
});
test('diagnostics are absent in production and only pass a boolean in explicit self-test mode', async t => {
  const f = fixture(t); assert.equal(f.api.diagnostic, undefined);
  const g = fixture(t, {selfTest: true}); const opened = g.api.open('telequebec', rect, 'test'); g.children[0].ready(); await opened;
  assert.equal(g.spawns[0][1][2], '--self-test');
  await g.api.diagnostic({play: true, script: 'arbitrary', url: 'https://evil.invalid'});
  assert.deepEqual(g.children[0].commands.at(-1), {cmd: 'diagnostic', play: true, requestId: 2});
  const preload = fs.readFileSync(path.join(__dirname, '../preload.js'), 'utf8');
  assert.doesNotMatch(preload, /diagnostic|--self-test/);
});
