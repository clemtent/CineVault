'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const core = require('../core');
const { ensureWindowsInvitationProtocol, invitationFromArgv, invitationTarget, parseInvitation, sameServerAddress } = core;

test('Windows registers a missing link handler with the stable launcher and keeps an existing handler', () => {
  const installed = 'C:\\Program Files\\CineVault\\CineVault.exe';
  const portable = 'D:\\Applications\\CineVault-Windows-1.0.17.exe';
  const writes = [];
  let handler = '';
  const app = {
    getApplicationNameForProtocol(url) {
      assert.equal(url, 'cinevault://film/1');
      return handler;
    },
    setAsDefaultProtocolClient(...args) {
      writes.push(args);
      return true;
    },
  };
  const isFile = filename => [installed, portable].includes(filename);
  assert.equal(ensureWindowsInvitationProtocol(app, installed, portable, isFile), true);
  assert.equal(ensureWindowsInvitationProtocol(app, installed, '', isFile), true);
  assert.equal(ensureWindowsInvitationProtocol(app, installed, 'missing.exe', isFile), false);
  assert.equal(ensureWindowsInvitationProtocol(app, installed, 'T:\\missing.exe', isFile), false);
  handler = 'CinéVault installé';
  assert.equal(ensureWindowsInvitationProtocol(app, installed, portable, isFile), true);
  assert.deepEqual(writes, [['cinevault', portable, ['--']], ['cinevault', installed, ['--']]]);
});

test('Windows receives one invitation argument and keeps its kind, code and server', () => {
  const origin = 'https://cinevault.example:8443';
  const link = `cinevault://invite/list?code=Qa_bC-D&server=${encodeURIComponent(origin)}`;
  const invite = { kind: 'list', code: 'Qa_bC-D', server: origin };
  assert.deepEqual(invitationFromArgv(['CineVault.exe', '--', link]), invite);
  assert.deepEqual(invitationFromArgv(['CineVault.exe', link]), invite);
  assert.equal(invitationTarget(origin, invite), `${origin}/?cvList=Qa_bC-D`);
  assert.equal(invitationTarget(origin, parseInvitation('cinevault://invite/room?code=abc123xy')), `${origin}/?cvRoom=ABC123XY`);
  assert.equal(invitationTarget(origin, parseInvitation('cinevault://invite/jam?code=abc123')), `${origin}/#jam=ABC123`);
});

test('malformed invitations cannot provide an executable flag, conflicting code or untrusted URL format', () => {
  const link = 'cinevault://invite/jam?code=ABCDEF';
  assert.equal(invitationFromArgv(['CineVault.exe', '--', link, '--self-test']), null);
  for (const value of [
    'cinevault://app/index.html?code=ABCDEF',
    'cinevault://someone@invite/jam?code=ABCDEF',
    'cinevault://invite:5174/jam?code=ABCDEF',
    'cinevault://invite/constructor?code=ABCDEF',
    `${link}&code=GHIJKL`, `${link}#other`, `${link}%0A`, `${link}&mode=exec`,
    ...['file:///C:/', 'https://name:password@host', 'https://host/path', 'https://host/?password=x', 'https://host/#other'].map(address => `${link}&server=${encodeURIComponent(address)}`),
  ]) assert.equal(parseInvitation(value), null, value);
});

test('a native film link preserves its public server and requests the film through sign-in', () => {
  const origin = 'https://cinevault.example:8443';
  const link = `cinevault://film/278?server=${encodeURIComponent(origin)}`;
  const film = { kind: 'film', code: '278', server: origin };
  assert.deepEqual(invitationFromArgv(['CineVault.exe', '--', link]), film);
  assert.deepEqual(parseInvitation('cinevault://film/9999999999'), { kind: 'film', code: '9999999999', server: '' });
  assert.equal(invitationTarget(origin, film), `${origin}/?cvFilm=278`);
  const ref = 'p0123456789abcdef0123456789abcdef';
  assert.equal(invitationTarget(origin, parseInvitation(`cinevault://film/${ref}`)), `${origin}/?cvFilm=${ref}`);
});

test('film links reject invalid IDs, extra arguments, and untrusted destinations', () => {
  const link = 'cinevault://film/278';
  for (const value of [
    'cinevault://film/0', 'cinevault://film/0278', 'cinevault://film/-278',
    'cinevault://film/10000000000', 'cinevault://film/%32%37%38', 'cinevault://film/278/extra',
    'cinevault://film/p1234', `cinevault://film/p${'A'.repeat(32)}`,
    'cinevault://film:5174/278', 'cinevault://user@film/278', `${link}#play`, `${link}?code=278`,
    ...['file:///C:/', 'https://name:password@host', 'http://host/path', 'https://host/?token=x'].map(address => `${link}?server=${encodeURIComponent(address)}`),
    `${link}?server=https://host&server=https://other`,
  ]) assert.equal(parseInvitation(value), null, value);
  assert.equal(invitationFromArgv(['CineVault.exe', '--', link, '--startup-check']), null);
});

test('a film is injected into the open page only while it still belongs to the connected server', async () => {
  const source = fs.readFileSync(path.join(__dirname, '../main.js'), 'utf8');
  const delivery = source.slice(source.indexOf('async function openInvitationInPage('), source.indexOf('\nasync function connect('));
  const activeUrl = 'https://cinevault.example:8443';
  const calls = [];
  let pageUrl = activeUrl + '/';
  let documentOrigin = activeUrl;
  const webContents = {
    getURL: () => pageUrl,
    executeJavaScript: async script => vm.runInNewContext(script, {
      location: { origin: documentOrigin }, document: { readyState: 'complete' },
      window: { CvInvitations: { openFilmFromDesktop: id => { calls.push(id); return true; } } },
    }),
  };
  const open = vm.runInNewContext(`${delivery}\nopenInvitationInPage`, {
    activeUrl, core, URL, mainWindow: { isDestroyed: () => false, webContents },
  });
  const film = parseInvitation('cinevault://film/278');
  assert.equal(await open(film), true);
  documentOrigin = 'https://cinevault.example:9443';
  assert.equal(await open(film), false);
  documentOrigin = activeUrl;
  pageUrl = 'https://different.example/';
  assert.equal(await open(film), false);
  assert.deepEqual(calls, ['278']);
});

test('an existing server can keep its session after a safe HTTPS upgrade', () => {
  assert.ok(sameServerAddress('http://cinevault.example:5174', 'http://cinevault.example:5174/'));
  assert.ok(sameServerAddress('http://cinevault.example', 'https://cinevault.example'));
  assert.ok(!sameServerAddress('https://cinevault.example', 'http://cinevault.example'));
  assert.ok(!sameServerAddress('http://cinevault.example', 'https://other.example'));
  assert.ok(!sameServerAddress('https://cinevault.example:8443', 'https://cinevault.example:9443'));
});
