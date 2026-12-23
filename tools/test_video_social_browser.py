"""Exercise both Web panels in headless Edge against a temporary fixture."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
from unittest.mock import patch

from flask import Response, send_from_directory
from werkzeug.serving import make_server

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools.test_video_social import VideoSocialTest


ROOT = Path(__file__).resolve().parents[1]
PAGE = """<!doctype html><meta charset="utf-8">
<style>*, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }</style>
<link rel="stylesheet" href="/fixture-css/video-social.css">
<button id="cv-video-lists">Mes listes cinéma</button>
<button id="cv-video-rooms">Salons vidéo</button><button id="player-room-btn">Salon vidéo</button>
<button id="jam-btn">Jam</button>
<button id="series-share-btn" hidden>Partager</button>
<script>
const url = new URL(location.href);
if (url.searchParams.has('uid')) {
  sessionStorage.setItem('fixtureAccount', url.searchParams.get('uid'));
  url.searchParams.delete('uid');
  history.replaceState(null, '', url);
}
let uid = Number(sessionStorage.getItem('fixtureAccount'));
let publicSeriesOrigin = '';
const API = {BASE: "", _headers: () => ({"Content-Type": "application/json", 'X-User': uid}),
  get: path => path === '/api/server/addresses' ? Promise.resolve({public_url: publicSeriesOrigin}) : apiRequest('GET', path),
  post: (path, body) => apiRequest('POST', path, body)};
async function apiRequest(method, path, body) {
  const response = await fetch(path, {method, headers: API._headers(), body: JSON.stringify(body)});
  if (!response.ok) throw Error(`${response.status} ${response.statusText}`);
  return response.json();
}
const Auth = {user: uid ? {id: uid} : null};
const App = {movies: [], moviesReady: null, series: [], seriesReady: null};
const fixtureSeries = [
  {show_key: '::L’été & l’hiver / Québec', tmdb_id: 0, name: 'L’été et l’hiver au Québec'},
  {show_key: 'F::Une autre série', tmdb_id: 1234, name: 'Une autre série'},
];
let openedMovie = '';
function openMovieDetail(filePath) { openedMovie = filePath; }
let openedSeries = '', _cvPendingHash = null;
function openSeriesDetail(showKey) { openedSeries = showKey; }
function loadMovies() {}
function loadSeries() {
  App.seriesReady = Promise.resolve().then(() => {
    App.series = uid && uid !== 3 ? [...fixtureSeries] : [];
  });
}
const $ = id => document.getElementById(id);
function changedAuth() {
  document.dispatchEvent(new CustomEvent('cv:auth-changed'));
  Promise.resolve().then(() => {
    App.moviesReady = new Promise(resolve => setTimeout(() => {
      App.movies = uid && uid !== 3 ? [{tmdb_id: 234, file_path: 'A.mkv'}, {file_path: 'B.mkv'}] : [];
      resolve();
    }, 100));
  });
}
function signIn(id) {
  uid = id;
  sessionStorage.setItem('fixtureAccount', id);
  Auth.user = {id};
  changedAuth();
}
let view = '';
function setView(name) { view = name; }
Object.defineProperty(navigator, 'clipboard', {value: undefined});
const copied = [];
let copyBlocked = false;
document.execCommand = command => {
  const input = document.activeElement;
  if (copyBlocked || command !== 'copy' || input.tagName !== 'INPUT' || input.selectionEnd !== input.value.length) return false;
  copied.push(input.value);
  return true;
};
const logs = [];
const errors = [];
onerror = error => errors.push(error);
onunhandledrejection = event => errors.push(String(event.reason));
function toast(text) { logs.push(text); }
let playback = uid === 1 ? {file_path: 'A.mkv', kind: 'movie', position: 14, playing: false, rate: 1} : null;
const Player = {
  roomPlayback: () => playback,
  open: (file_path, title, position) => { playback = {file_path, title, position, kind: "movie", playing: false, rate: 1}; },
  applyRoomPlayback: ({target, playing, rate}) => { playback = {...playback, position: target, playing, rate}; },
  expand() {}, resumeRoomPlayback() {},
};
document.addEventListener("DOMContentLoaded", changedAuth);
</script><script src="/fixture-assets/invitations.js"></script><script src="/fixture-assets/jam.js"></script>
<script src="/fixture-assets/video-lists.js"></script><script src="/fixture-assets/video-rooms.js"></script>
<script src="/fixture-detail-routes.js"></script>"""


RUNNER = r"""'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn } = require('node:child_process');
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const [edge, origin, profile, root] = process.argv.slice(2);
const { invitationFromArgv, invitationTarget } = require(path.join(root, 'desktop_app/core.js'));
const browserProcess = spawn(edge, ['--headless', '--disable-gpu', '--disable-software-rasterizer', '--no-sandbox',
  '--remote-debugging-port=0', '--disable-background-networking', '--disable-extensions', '--disable-crash-reporter',
  '--no-first-run', '--user-data-dir=' + profile, 'about:blank'], {windowsHide: true, stdio: 'ignore'});
let socket, sequence = 0;
const replies = new Map(), events = new Set();
function send(method, params = {}, sessionId) {
  return new Promise((resolve, reject) => {
    const id = ++sequence;
    replies.set(id, {resolve, reject});
    socket.send(JSON.stringify({id, method, params, sessionId}));
  });
}
async function browser(width, userAgent = 'Mozilla/5.0 (X11; Linux x86_64) Chrome/144 Safari/537.36') {
  const {browserContextId} = await send('Target.createBrowserContext');
  const {targetId} = await send('Target.createTarget', {url: 'about:blank', browserContextId});
  const {sessionId} = await send('Target.attachToTarget', {targetId, flatten: true});
  await send('Page.enable', {}, sessionId);
  await send('Emulation.setUserAgentOverride', {userAgent}, sessionId);
  await send('Emulation.setDeviceMetricsOverride', {width, height: 900, deviceScaleFactor: 1, mobile: false}, sessionId);
  async function loadURL(url) {
    const loaded = new Promise(resolve => {
      function onLoad(message) {
        if (message.sessionId !== sessionId || message.method !== 'Page.loadEventFired') return;
        events.delete(onLoad);
        resolve();
      }
      events.add(onLoad);
    });
    await send('Page.navigate', {url}, sessionId);
    await loaded;
  }
  return {sessionId, loadURL, reload: () => send('Page.reload', {}, sessionId)};
}
async function run(window, expression) {
  const reply = await send('Runtime.evaluate', {expression, awaitPromise: true, returnByValue: true, userGesture: true}, window.sessionId);
  if (reply.exceptionDetails) throw Error(reply.exceptionDetails.exception?.description || reply.exceptionDetails.text);
  return reply.result.value;
}
async function wait(window, source) {
  const until = Date.now() + 8000;
  do {
    const value = await run(window, source);
    if (value) return value;
    await sleep(40);
  } while (Date.now() < until);
  throw new Error(`Not satisfied: ${source}. Browser errors: ${await run(window, 'JSON.stringify(errors)')}`);
}
async function click(window, label) {
  await wait(window, `(() => {
    const button = [...document.querySelectorAll('button')].find(button => button.textContent.trim().startsWith(${JSON.stringify(label)}) && button.getClientRects().length && !button.disabled);
    if (!button) return false;
    button.click(); return true;
  })()`);
}
async function fill(window, name, value) {
  await wait(window, `(() => {
    const field = document.querySelector('dialog input[name=${name}]');
    if (!field) return false;
    field.value = ${JSON.stringify(value)}; return true;
  })()`);
}

async function main() {
  const endpoint = path.join(profile, 'DevToolsActivePort');
  for (let i = 0; i < 120 && !fs.existsSync(endpoint); i++) await sleep(50);
  const [port, target] = fs.readFileSync(endpoint, 'utf8').trim().split(/\r?\n/);
  socket = new WebSocket(`ws://127.0.0.1:${port}${target}`);
  await new Promise((resolve, reject) => {socket.addEventListener('open', resolve); socket.addEventListener('error', reject);});
  socket.addEventListener('message', event => {
    const message = JSON.parse(event.data);
    if (message.id) {
      const callback = replies.get(message.id);
      replies.delete(message.id);
      if (message.error) callback.reject(Error(message.error.message));
      else callback.resolve(message.result);
    } else for (const listener of events) listener(message);
  });
  const host = await browser(1440), guest = await browser(390), unauthed = await browser(390);
  await host.loadURL(origin + '/?uid=1');
  await guest.loadURL(origin + '/?uid=2');
  await click(host, 'Mes listes cinéma');
  await click(host, 'Nouvelle liste');
  await fill(host, 'name', 'Samedi cinéma');
  await click(host, 'Enregistrer');
  await wait(host, `document.querySelector('dialog h2')?.textContent === 'Samedi cinéma'`);
  await click(host, '✕');
  await wait(host, `!document.querySelector('dialog')`);
  await run(host, `CvVideoLists.add('movie', 'A.mkv', 'Alphonse')`);
  await click(host, 'Samedi cinéma');
  await wait(host, `!document.querySelector('dialog')`);
  await click(host, 'Mes listes cinéma');
  await click(host, 'Samedi cinéma');
  await wait(host, `document.querySelector('[data-results]')?.textContent.includes('Alphonse')`);
  await click(host, 'Partager');
  const revealedList = await wait(host, `document.querySelector('[data-invite] input')?.value`);
  assert.equal(new URL(revealedList).origin, origin);
  assert.match(new URL(revealedList).pathname, /^\/invitation\/list\//);
  assert.equal(await run(host, `copied.length`), 0);
  await click(host, 'Copier le lien');
  const link = await wait(host, `copied.find(value => value.includes('/invitation/list/'))`);
  await click(host, 'Copier le code');
  await wait(host, `copied.includes(${JSON.stringify(link.split('/').at(-1))})`);
  await guest.loadURL(link);
  await guest.loadURL(await wait(guest, `document.querySelector('main a:last-of-type')?.href`));
  await wait(guest, `document.querySelector('[data-results]')?.textContent.includes('Alphonse')`);
  assert.equal(await run(guest, `document.querySelectorAll('[data-remove]').length`), 0);
  await click(guest, '✕');
  await click(host, '✕');
  await click(host, 'Salons vidéo');
  await click(host, 'Créer un salon avec ce titre');
  const code = await wait(host, `document.querySelector('.cv-video-social__code')?.textContent`);
  await click(host, 'Copier le lien');
  const roomLink = await wait(host, `copied.find(value => value.includes('/invitation/room/'))`);
  assert.equal(roomLink, origin + '/invitation/room/' + code);
  await click(host, 'Copier le code');
  await wait(host, `copied.includes(${JSON.stringify(code)})`);
  await guest.loadURL(roomLink);
  await guest.loadURL(await wait(guest, `document.querySelector('main a:last-of-type')?.href`));
  await wait(guest, `document.querySelector('dialog input[name=code]')?.value === ${JSON.stringify(code)}`);
  await click(guest, 'Rejoindre');
  await wait(guest, `playback?.file_path === 'A.mkv' && playback.position === 14`);
  assert.equal(await run(guest, 'CvVideoRooms.blockPlayback()'), true);
  await run(host, 'CvVideoRooms.changed(playback, {position: 54, playing: true})');
  await wait(guest, 'playback.playing && playback.position >= 54');
  await run(host, 'CvVideoRooms.changed(playback, {position: 62, playing: false})');
  await wait(guest, '!playback.playing && playback.position === 62');
  await guest.reload();
  await sleep(400);
  await wait(guest, 'playback?.file_path === "A.mkv" && playback.position === 62 && !playback.playing');
  await click(host, 'Terminer le salon');
  await wait(guest, '!CvVideoRooms.following()');
  const planHost = await browser(1440), planGuest = await browser(390);
  await planHost.loadURL(origin + '/?uid=21');
  await planGuest.loadURL(origin + '/?uid=22');
  await click(planHost, 'Salons vidéo');
  await click(planHost, 'Préparer une soirée');
  const searchFilm = title => run(planHost, `(() => {
    const field = document.querySelector('[data-plan-create] [name="title"]');
    field.value = ${JSON.stringify(title)};
    field.dispatchEvent(new Event('input', {bubbles:true}));
  })()`);
  await searchFilm('Alphonse');
  await click(planHost, 'Alphonse');
  await searchFilm('Belle');
  await click(planHost, 'Belle');
  await fill(planHost, 'date', new Date(Date.now() + 86400000).toISOString().slice(0, 16));
  await click(planHost, 'Créer l’invitation');
  await click(planHost, 'Copier l’invitation');
  const planLink = await wait(planHost, `copied.find(value => value.includes('/invitation/room/'))`);
  await planGuest.loadURL(planLink);
  await planGuest.loadURL(await wait(planGuest, `document.querySelector('main a:last-of-type')?.href`));
  await wait(planGuest, `document.querySelector('[data-vote="1"]')`);
  await run(planGuest, `document.querySelector('[data-vote="1"]').click()`);
  await wait(planGuest, `document.querySelector('[data-vote="1"]')?.getAttribute('aria-pressed') === 'true'`);
  await click(planGuest, 'Je viens');
  await wait(planGuest, `document.querySelector('[data-rsvp="yes"]')?.getAttribute('aria-pressed') === 'true'`);
  assert.equal(await run(planGuest, 'CvVideoRooms.following()'), false);
  await click(planHost, 'Lancer la soirée');
  await wait(planHost, `playback?.file_path === 'B.mkv' && !playback.playing`);
  await planGuest.reload();
  await click(planGuest, 'Rejoindre la lecture');
  await wait(planGuest, `playback?.file_path === 'B.mkv' && CvVideoRooms.following()`);
  await click(host, 'Jam');
  await click(host, 'Lancer un Jam');
  const jamCode = await wait(host, `Jam.state?.code`);
  await click(host, 'Copier le code');
  await wait(host, `copied.includes(${JSON.stringify(jamCode)})`);
  await click(host, 'Copier le lien');
  const jamLink = await wait(host, `copied.find(value => value.includes('/invitation/jam/'))`);
  assert.equal(jamLink, origin + '/invitation/jam/' + jamCode);
  await run(host, `copyBlocked = true`);
  await click(host, 'Copier le code');
  await wait(host, `document.querySelector('.jam-copy-status')?.textContent.includes('sélectionné')`);
  assert.equal(await run(host, `document.activeElement.value`), jamCode);
  await guest.loadURL(jamLink);
  assert.equal(await run(guest, `document.querySelector('h1').textContent`), 'Écoute avec tes amis.');
  assert.equal(await run(guest, `document.documentElement.scrollWidth === innerWidth`), true);
  assert.equal(await run(guest, `getComputedStyle(document.querySelector('main')).gridTemplateColumns.split(' ').length`), 1);
  await guest.loadURL(await wait(guest, `document.querySelector('main a:last-of-type')?.href`));
  await wait(guest, `Jam.state?.code === ${JSON.stringify(jamCode)} && view === 'music'`);
  await unauthed.loadURL(origin + '/#jam=' + jamCode.toLowerCase());
  assert.equal(await run(unauthed, `Jam.active`), false);
  await run(unauthed, `signIn(3)`);
  await wait(unauthed, `Jam.state?.code === ${JSON.stringify(jamCode)} && view === 'music' && !location.hash`);
  assert.equal(await run(unauthed, `CvInvitations.from('jam', 'http://ex.test/#jam=abc123')`), 'ABC123');

  const desktop = await browser(1440);
  await desktop.loadURL(origin + '/?uid=4');
  await click(desktop, 'Mes listes cinéma');
  const listCode = link.split('/').at(-1);
  assert.deepEqual(await run(desktop, `(() => {
    window.desktopInstance = 'already open';
    history.replaceState({cursor: 1}, '', '/?fixture=1&cvList=old&cvRoom=ABCD1234#/films&jam=OLD123');
    const oldDialog = document.querySelector('dialog');
    const accepted = CvInvitations.openFromDesktop('list', ${JSON.stringify(listCode)});
    return [accepted, document.querySelector('dialog') === oldDialog, history.state.cursor, location.search, location.hash];
  })()`), [true, true, 1, '?fixture=1&cvList=' + listCode, '#/films']);
  await wait(desktop, `document.querySelector('[data-results]')?.textContent.includes('Alphonse')`);
  await click(desktop, '✕');
  assert.equal(await run(desktop, `CvInvitations.openFromDesktop('room', ${JSON.stringify(code)})`), true);
  await wait(desktop, `document.querySelector('dialog input[name=code]')?.value === ${JSON.stringify(code)}`);
  assert.equal(await run(desktop, 'location.hash'), '#/films');
  await click(desktop, '✕');
  assert.equal(await run(desktop, `CvInvitations.openFromDesktop('jam', ${JSON.stringify(jamCode)})`), true);
  await wait(desktop, `Jam.state?.code === ${JSON.stringify(jamCode)} && view === 'music'`);
  assert.deepEqual(await run(desktop, `[window.desktopInstance, location.search]`), ['already open', '?fixture=1']);

  const queued = await browser(1440);
  await queued.loadURL(origin + '/');
  await run(queued, `CvInvitations.openFromDesktop('jam', ${JSON.stringify(jamCode)})`);
  assert.equal(await run(queued, 'Jam.active'), false);
  await run(queued, `CvInvitations.openFromDesktop('list', ${JSON.stringify(listCode)}); signIn(5);`);
  await wait(queued, `document.querySelector('[data-results]')?.textContent.includes('Alphonse')`);
  assert.equal(await run(queued, 'Jam.active'), false);

  const films = await browser(390), filmRecipient = await browser(1440);
  await films.loadURL(origin + '/?uid=1');
  await run(films, `CvInvitations.shareMovie({tmdb_id: 234, file_path: 'A.mkv'})`);
  await click(films, 'Copier le lien');
  const webFilm = await wait(films, `copied.find(value => value.endsWith('/partage/film/234'))`);
  assert.equal(new URL(webFilm).origin, origin);
  await click(films, 'Copier le lien Windows');
  const copiedFilmWindows = await wait(films, `copied.find(value => value.startsWith('cinevault://film/234'))`);
  const windowsFilm = await browser(1440, 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/144 Safari/537.36');
  // Capture external navigation inside the isolated browser without invoking the workstation's URL handler.
  await send('Page.addScriptToEvaluateOnNewDocument', {source: `
    Object.defineProperty(document, 'prerendering', {value: true});
    document.addEventListener('click', event => {
      const link = event.target.closest('#cv-open-app');
      if (!link) return;
      event.preventDefault();
      window.fixtureProtocolHandoff = link.href;
    });
  `}, windowsFilm.sessionId);
  await windowsFilm.loadURL(webFilm);
  assert.equal(await run(windowsFilm, `getComputedStyle(document.querySelector('main')).gridTemplateColumns.split(' ').length`), 2);
  await run(windowsFilm, `document.getElementById('cv-open-app').click()`);
  const handoff = await wait(windowsFilm, 'window.fixtureProtocolHandoff');
  assert.equal(handoff, copiedFilmWindows);
  const nativeFilm = invitationFromArgv(['CineVault.exe', '--', handoff]);
  assert.deepEqual(nativeFilm, {kind: 'film', code: '234', server: origin});
  assert.equal(invitationTarget(origin, nativeFilm), origin + '/?cvFilm=234');
  await windowsFilm.loadURL(await wait(windowsFilm, `document.querySelector('a[href*="cvWeb=1"]')?.href`));
  assert.equal(await run(windowsFilm, 'CvInvitations.currentFilm()'), '234');
  await run(windowsFilm, 'signIn(1)');
  await wait(windowsFilm, `openedMovie === 'A.mkv' && !CvInvitations.currentFilm()`);
  await filmRecipient.loadURL(webFilm);
  assert.equal(await run(filmRecipient, 'openedMovie'), '');
  assert.equal(await run(filmRecipient, 'CvInvitations.currentFilm()'), '234');
  await run(filmRecipient, 'signIn(1)');
  await wait(filmRecipient, `openedMovie === 'A.mkv' && !CvInvitations.currentFilm()`);
  await click(films, '✕');
  await wait(films, '!document.querySelector("dialog")');

  await run(films, `CvInvitations.shareMovie({file_path: 'B.mkv'})`);
  await click(films, 'Copier le lien');
  const opaqueLink = await wait(films, `copied.find(value => value.includes('/partage/film/p'))`);
  assert(!opaqueLink.includes('B.mkv'));
  const ref = new URL(opaqueLink).pathname.split('/').at(-1);
  assert.match(ref, /^p[0-9a-f]{32}$/);
  assert.equal(await run(filmRecipient, `(() => {
    window.desktopInstance = 'already open';
    history.replaceState({cursor: 1}, '', '/?fixture=1&cvRoom=ABCD1234#/films');
    return CvInvitations.openFilmFromDesktop(${JSON.stringify(ref)});
  })()`), true);
  await wait(filmRecipient, `openedMovie === 'B.mkv' && !CvInvitations.currentFilm()`);
  assert.deepEqual(await run(filmRecipient, `[window.desktopInstance, location.search, location.hash]`), ['already open', '?fixture=1', '#/films']);
  assert.equal(await run(filmRecipient, `CvInvitations.openFilmFromDesktop('0234')`), false);
  const denied = await browser(390);
  await denied.loadURL(origin + '/?uid=3&cvFilm=' + ref);
  await wait(denied, `logs.some(message => message.includes('accessible'))`);
  assert.equal(await run(denied, 'openedMovie'), '');

  const shows = await browser(390), showRecipient = await browser(1440);
  await shows.loadURL(origin + '/?uid=1');
  const showKey = '::L’été & l’hiver / Québec';
  await run(shows, 'loadSeries(); bindSeriesShare(fixtureSeries[0])');
  await click(shows, 'Partager');
  await wait(shows, `document.querySelector('dialog h2')?.textContent === 'Partager la série'`);
  await wait(shows, `document.querySelector('dialog input')?.value`);
  const centered = `(() => {
    const rect = document.querySelector('dialog').getBoundingClientRect();
    return Math.abs((rect.left + rect.right) / 2 - innerWidth / 2) <= 1 &&
      Math.abs((rect.top + rect.bottom) / 2 - innerHeight / 2) <= 1 &&
      rect.left >= 15 && rect.right <= innerWidth - 15;
  })()`;
  assert.equal(await run(shows, centered), true, "fenêtre de partage centrée à 390 px");
  await send('Emulation.setDeviceMetricsOverride', {width: 1440, height: 900, deviceScaleFactor: 1, mobile: false}, shows.sessionId);
  await wait(shows, centered);
  await click(shows, 'Copier le lien');
  const seriesLink = await wait(shows, 'copied[0]');
  assert.equal(new URL(seriesLink).origin, origin);
  assert.match(new URL(seriesLink).hash, /^#\/serie\/local-[0-9a-f]{16}\/l-ete-et-l-hiver-au-quebec$/);
  await showRecipient.loadURL(seriesLink);
  assert.equal(await run(showRecipient, 'openedSeries'), '');
  await run(showRecipient, 'signIn(1); _cvEnterAfterSignIn();');
  await wait(showRecipient, `openedSeries === ${JSON.stringify(showKey)}`);
  await run(showRecipient, `openedSeries = ''; cvOpenDetailRoute('#/serie/' + encodeURIComponent(${JSON.stringify(showKey)}));`);
  await wait(showRecipient, `openedSeries === ${JSON.stringify(showKey)}`);
  await click(shows, '✕');
  await wait(shows, '!document.querySelector("dialog") && document.activeElement.id === "series-share-btn"');

  await run(shows, `publicSeriesOrigin = 'https://films.example.net';
    bindSeriesShare(fixtureSeries[1]); copyBlocked = true;`);
  await click(shows, 'Partager');
  await click(shows, 'Copier le lien');
  await wait(shows, `document.querySelector('dialog [role="status"]').textContent === 'Copie le lien sélectionné.'`);
  const publicSeriesLink = 'https://films.example.net/#/serie/tmdb-1234/une-autre-serie';
  assert.deepEqual(await run(shows, `[document.activeElement.value, document.activeElement.selectionStart, document.activeElement.selectionEnd]`),
    [publicSeriesLink, 0, publicSeriesLink.length]);
  await run(showRecipient, `openedSeries = ''; cvOpenDetailRoute(${JSON.stringify(new URL(publicSeriesLink).hash)});`);
  await wait(showRecipient, 'openedSeries === fixtureSeries[1].show_key');
  await run(shows, 'copyBlocked = false');
  await click(shows, 'Copier le lien TMDB');
  await wait(shows, "copied[1] === 'https://www.themoviedb.org/tv/1234'");
  await click(shows, '✕');
  await run(shows, `App.series.push({show_key: 'Autre version', tmdb_id: 1234});
    publicSeriesOrigin = 'http://films.example.net:5174';`);
  await click(shows, 'Partager');
  await click(shows, 'Copier le lien');
  const ambiguousLink = await wait(shows, 'copied[2]');
  assert.equal(new URL(ambiguousLink).origin, 'http://films.example.net:5174');
  assert.match(new URL(ambiguousLink).hash, /^#\/serie\/local-[0-9a-f]{16}\/une-autre-serie$/);
  await run(showRecipient, `openedSeries = ''; cvOpenDetailRoute(${JSON.stringify(new URL(ambiguousLink).hash)});`);
  await wait(showRecipient, 'openedSeries === fixtureSeries[1].show_key');
  const deniedShow = await browser(390);
  await deniedShow.loadURL(origin + '/?uid=3' + new URL(publicSeriesLink).hash);
  await run(deniedShow, '_cvEnterAfterSignIn()');
  await wait(deniedShow, `logs.some(message => message.includes('accessible'))`);
  assert.equal(await run(deniedShow, 'openedSeries'), '');

  assert.deepEqual(await run(host, 'errors'), []);
  assert.deepEqual(await run(guest, 'errors'), []);
  assert.deepEqual(await run(unauthed, 'errors'), []);
  assert.deepEqual(await run(desktop, 'errors'), []);
  assert.deepEqual(await run(queued, 'errors'), []);
  assert.deepEqual(await run(films, 'errors'), []);
  assert.deepEqual(await run(filmRecipient, 'errors'), []);
  assert.deepEqual(await run(denied, 'errors'), []);
  assert.deepEqual(await run(shows, 'errors'), []);
  assert.deepEqual(await run(showRecipient, 'errors'), []);
}

main().catch(error => { console.error(error); process.exitCode = 1; }).finally(() => {
  if (socket?.readyState === WebSocket.OPEN) socket.send(JSON.stringify({id: ++sequence, method: 'Browser.close'}));
  socket?.close();
  const limit = setTimeout(() => browserProcess.kill(), 2000);
  browserProcess.once('exit', () => clearTimeout(limit));
});
"""


def main():
    test = VideoSocialTest()
    test.setUp()
    app = test.app()
    app.add_url_rule("/", "fixture_page", lambda: PAGE)
    app.add_url_rule("/fixture-assets/<asset>", "fixture_assets",
                     lambda asset: send_from_directory(ROOT / "static" / "js", asset))
    app.add_url_rule("/fixture-css/video-social.css", "fixture_social_css",
                     lambda: send_from_directory(ROOT / "static" / "css", "video-social.css"))
    shell_source = (ROOT / "static" / "js" / "app.js").read_text(encoding="utf-8")
    detail_routes = shell_source.split("function _cvRouteSet(", 1)[1].split("/* ── Rangées de la fiche", 1)[0]
    section_routes = shell_source.split("const _CV_ROUTES = ", 1)[1].split("/* Une section quitte l'accueil", 1)[0]
    series_share = next(line for line in shell_source.splitlines() if '$("series-share-btn").onclick' in line)
    fixture_routes = (f"function _cvRouteSet({detail_routes}\nconst _CV_ROUTES = {section_routes}\n"
                      f"""function bindSeriesShare(d) {{
                        $("series-share-btn").hidden = false;
                        {series_share}
                      }}""")
    app.add_url_rule("/fixture-detail-routes.js", "fixture_detail_routes",
                     lambda: Response(fixture_routes, mimetype="application/javascript"))
    server = make_server("127.0.0.1", 0, app, threaded=True)
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        with tempfile.TemporaryDirectory() as temp:
            runner = Path(temp) / "run.cjs"
            runner.write_text(RUNNER, encoding="utf-8")
            profile = Path(temp) / "user-data"
            profile.mkdir()
            edge = Path(os.environ.get("ProgramFiles(x86)", "C:/Program Files (x86)")) / "Microsoft/Edge/Application/msedge.exe"
            origin = f"http://127.0.0.1:{server.server_port}"
            with patch("invitations.publicip.public_url", return_value=origin):
                subprocess.run(["node", str(runner), str(edge), origin, str(profile), str(ROOT)], check=True, timeout=45)
    finally:
        server.shutdown()
        server.server_close()
        test.doCleanups()
    print("Chromium : invitations, partage de films et séries après connexion, copie du lien et contrôle d’accès.")


if __name__ == "__main__":
    main()
