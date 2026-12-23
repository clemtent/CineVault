'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const core = require('../core');
const defaults = require('../defaults.json');
const page = '<html><title>CinéVault</title><main id="views-wrap"></main></html>';
// Deux adresses d'essai : les tests ne dépendent pas des adresses livrées dans defaults.json.
const home = { publicUrl: 'http://198.51.100.45:5174', localUrl: 'http://192.168.1.161:5174' };

test('official TV launcher accepts fixed broadcaster IDs, never arbitrary URLs or commands', () => {
  assert.equal(new URL(core.officialTvTarget('telequebec')).hostname, 'players.brightcove.net');
  assert.equal(new URL(core.officialTvTarget('lcp')).hostname, 'geo.dailymotion.com');
  assert.deepEqual(core.officialTvArgs('telequebec'), ['--new-window', '--app=' + core.officialTvTarget('telequebec')]);
  for (const value of ['https://evil.example', '--user-data-dir=C:/', 'telequebec --evil', '__proto__', null, {}, ['lcp']]) {
    assert.throws(() => core.officialTvTarget(value));
  }
});

test('IP, port, HTTPS and IPv6 addresses normalize without guessing an HTTPS port', () => {
  assert.equal(core.normalizeAddress(' 198.51.100.45 '), 'http://198.51.100.45:5174');
  assert.equal(core.normalizeAddress('192.168.1.161:9000/'), 'http://192.168.1.161:9000');
  assert.equal(core.normalizeAddress('https://cinevault.example/'), 'https://cinevault.example');
  assert.equal(core.normalizeAddress('[2001:db8::1]'), 'http://[2001:db8::1]:5174');
  assert.equal(core.normalizeAddress('https://cinevault.example/library/'), 'https://cinevault.example/library');
  assert.equal(core.normalizeAddress('', { optional: true }), '');
});
test('addresses cannot contain credentials, scripts, parameters or invalid ports', () => {
  for (const value of ['', 'file:///C:/Windows', 'javascript:alert(1)', 'http://user:password@example.com', 'http://x:99999', 'http://x/?token=secret', 'http://x/#tag', 'foo bar']) {
    assert.throws(() => core.normalizeAddress(value));
  }
});
test('settings survive a restart, and an invalid save leaves the saved address intact', () => {
  const dir = path.join(__dirname, '../test-profile/config'); fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'server.json');
  const value = core.saveSettings(file, { publicUrl: 'https://cinevault.example', localUrl: '' });
  assert.deepEqual(core.readSettings(file, defaults), value);
  assert.throws(() => core.saveSettings(file, { publicUrl: 'file:///bad', localUrl: '' }));
  assert.deepEqual(core.readSettings(file, defaults), value);
  fs.writeFileSync(file, '{broken');
  assert.deepEqual(core.readSettings(file, defaults), defaults);
});
test('a changed public IP is learned, while a chosen domain and private reports are preserved', () => {
  const learned = core.learnPublicAddress(home, { ok: true, public_ip: '198.51.100.99', port: 5174 });
  assert.equal(learned.publicUrl, 'http://198.51.100.99:5174');
  for (const ip of ['127.0.0.1', '192.168.1.1', '10.0.0.1', '224.0.0.1', '100.64.0.1']) {
    assert.equal(core.learnPublicAddress(home, { ok: true, public_ip: ip, port: 5174 }), home);
  }
  const domain = { publicUrl: 'https://cinevault.example', localUrl: '' };
  assert.equal(core.learnPublicAddress(domain, { ok: true, public_ip: '198.51.100.99', port: 5174 }), domain);
});
test('a server is validated by CineVault identity, not merely by an HTTP 200', async () => {
  const good = await core.probeAddress('http://example.com', async () => new Response(page));
  const bad = await core.probeAddress('http://example.com', async () => new Response('<title>Router</title>'));
  assert(good.ok); assert(!bad.ok); assert.match(bad.error, /pas le site/);
});
test('slow local connection does not delay a healthy remote connection', async () => {
  const fetcher = async url => {
    if (url.includes('local.example')) { await new Promise(resolve => setTimeout(resolve, 120)); throw new Error('Unavailable'); }
    return new Response(page);
  };
  const result = await core.findServer({ localUrl: 'http://local.example', publicUrl: 'https://public.example' }, fetcher, { timeouts: [300] });
  assert.equal(result.url, 'https://public.example');
});
test('all addresses failing gives the address-entry state after retrying', async () => {
  let attempts = 0;
  const result = await core.findServer(home, async () => { attempts++; throw new Error('Offline'); }, { timeouts: [50, 100] });
  assert(!result.ok); assert.equal(attempts, 4); assert.match(result.error, /remplace l’adresse/);
});
test('a response that stalls is aborted rather than freezing startup', async () => {
  const fetcher = (_url, options) => new Promise((_resolve, reject) => options.signal.addEventListener('abort', () => reject(new Error('Abort')), { once: true }));
  const result = await core.probeAddress('http://example.com', fetcher, 30);
  assert(!result.ok); assert.match(result.error, /pas répondu à temps/);
});
test('cross-origin redirects are rejected before contacting their destination', async () => {
  let requests = 0;
  const result = await core.probeAddress('http://example.com', async () => { requests++; return new Response('', { status: 302, headers: { Location: 'http://other.example/' } }); });
  assert(!result.ok); assert.equal(requests, 1);
});
test('real HTTP response, connection failure and public fallback work together', async () => {
  const server = http.createServer((_req, res) => res.end(page));
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    const url = `http://127.0.0.1:${server.address().port}`;
    const result = await core.findServer({ localUrl: 'http://127.0.0.1:1', publicUrl: url }, fetch, { timeouts: [1000] });
    assert(result.ok); assert.equal(result.url, url);
  } finally { await new Promise(resolve => server.close(resolve)); }
});
