'use strict';

const { app, BrowserWindow, session } = require('electron');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const assets = path.resolve(__dirname, '../static_next');
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'cinevault-track-presentation-'));
app.setPath('userData', profile);
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');
// Fixture Electron has no live account, remote URL or privileged renderer bridge.
app.commandLine.appendSwitch('no-sandbox');

const scripts = ['music-pip-themes', 'music', 'music-insights', 'music-bar-layout'];
const styles = ['tokens', 'style', 'music-insights', 'music-bar-layout'];
const html = fs.readFileSync(path.join(assets, 'index.html'), 'utf8')
  .replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, '')
  .replace(/<link\b[^>]*>/gi, '')
  .replace('</head>', styles.map(name => `<link rel="stylesheet" href="/static/css/${name}.css">`).join('') + '</head>')
  .replace('</body>', scripts.map(name => `<script src="/static/js/${name}.js"></script>`).join('') + '</body>');

const wave = Buffer.alloc(44 + 8000 * 2 * 12);
wave.write('RIFF'); wave.writeUInt32LE(wave.length - 8, 4);
wave.write('WAVEfmt ', 8); wave.writeUInt32LE(16, 16);
wave.writeUInt16LE(1, 20); wave.writeUInt16LE(1, 22);
wave.writeUInt32LE(8000, 24); wave.writeUInt32LE(16000, 28);
wave.writeUInt16LE(2, 32); wave.writeUInt16LE(16, 34);
wave.write('data', 36); wave.writeUInt32LE(wave.length - 44, 40);

let server, win;
app.whenReady().then(async () => {
  try {
    await session.defaultSession.setProxy({ mode: 'direct' });
    session.defaultSession.webRequest.onBeforeRequest((details, callback) => {
      callback({ cancel: !details.url.startsWith('http://127.0.0.1:') && !details.url.startsWith('data:') });
    });
    server = http.createServer((request, response) => {
      const url = new URL(request.url, 'http://fixture.test');
      if (url.pathname === '/') {
        response.setHeader('Content-Type', 'text/html; charset=utf-8');
        return response.end(html);
      }
      if (url.pathname.startsWith('/audio/')) {
        response.setHeader('Content-Type', 'audio/wav');
        return response.end(wave);
      }
      const file = /^\/static\/(css|js)\/([a-z-]+)\.(css|js)$/.exec(url.pathname);
      if (file && ((file[1] === 'css' && styles.includes(file[2])) || (file[1] === 'js' && scripts.includes(file[2])))) {
        response.setHeader('Content-Type', file[1] === 'css' ? 'text/css' : 'application/javascript');
        return response.end(fs.readFileSync(path.join(assets, file[1], `${file[2]}.${file[3]}`)));
      }
      response.writeHead(404).end();
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    win = new BrowserWindow({ width: 1050, height: 760, show: false, webPreferences: {
      contextIsolation: true, nodeIntegration: false, offscreen: true, backgroundThrottling: false,
    } });
    win.webContents.setAudioMuted(true);
    const invoke = (source) => win.webContents.executeJavaScript(source, true);
    await win.loadURL(`http://127.0.0.1:${server.address().port}/`);
    await invoke(`(() => {
      window.Auth = { user: { id: 'fixture' } };
      window.API = { musicStreamUrl: id => '/audio/' + id, musicCoverUrl: id => 'data:image/svg+xml,' + encodeURIComponent(
        '<svg xmlns="http://www.w3.org/2000/svg" width="45" height="45"><rect width="45" height="45" fill="' + (id === 'first' ? 'orange' : 'steelblue') + '"/></svg>'),
        musicFeedback: async () => ({}), musicPlayed: async () => ({}), musicTrackDetails: async () => ({}) };
      document.getElementById('auth-overlay')?.remove();
      Music._radioOff = true;
      Music._loadLyrics = () => {};
      window.tracks = [{ id: 'first', title: 'Premier titre', album: 'Album', artist: 'Artiste' },
        { id: 'second', title: 'Le très long titre du prochain morceau, avec tous les noms des artistes invités et sa version originale en spectacle',
          album: 'Autre album', artist: 'Autre artiste' }];
      Music.play(tracks, 0);
      Music.openFull('cover');
      window.motion = id => document.getElementById(id).getAnimations().map(a => a.effect.getKeyframes()[0].translate).filter(Boolean);
    })()`);
    assert.deepEqual(await invoke("motion('fs-song-title')"), [], 'La première ouverture ne rejoue pas une transition de titre');
    assert.equal(await invoke(`(async () => {
      await document.getElementById('fs-modal').requestFullscreen();
      return document.fullscreenElement?.id;
    })()`), 'fs-modal');
    const next = await invoke(`(() => {
      Music.next();
      const field = document.getElementById('fs-song-title');
      return { full: motion('fs-song-title'), mini: motion('mbar-title'), title: Music.track.title,
        hidden: document.hidden, osReduced: matchMedia('(prefers-reduced-motion: reduce)').matches,
        reduced: Music._lyricReduced(), marked: field.dataset.cvTrackLabel, visible: field.getClientRects().length };
    })()`);
    assert.equal(next.title, await invoke('tracks[1].title'));
    assert.deepEqual(next.full, ['22px'], JSON.stringify(next));
    assert.deepEqual(next.mini, ['22px']);

    await invoke(`(() => {
      const title = document.getElementById('fs-song-title');
      title.style.width = '150px';
      title.querySelector('button').dispatchEvent(new PointerEvent('pointerover', { bubbles: true, pointerType: 'mouse' }));
    })()`);
    await new Promise(resolve => setTimeout(resolve, 420));
    const tooltip = await invoke(`(() => ({
      copy: document.querySelector('.cv-track-tooltip')?.textContent,
      overflow: getComputedStyle(document.querySelector('#fs-song-title .music-title-link')).textOverflow,
      hasAlbumPopover: !!document.getElementById('music-peek'),
      inFullscreen: document.querySelector('.cv-track-tooltip')?.parentElement === document.fullscreenElement,
    }))()`);
    assert.deepEqual(tooltip, { copy: next.title, overflow: 'ellipsis', hasAlbumPopover: false, inFullscreen: true });
    assert.deepEqual(await invoke("Music.prev(); motion('fs-song-title')"), ['-22px']);
    assert.equal(await invoke("document.querySelector('.cv-track-tooltip') === null"), true);
    await new Promise(resolve => setTimeout(resolve, 350));
    assert.deepEqual(await invoke("document.documentElement.classList.add('cv-reduce-motion'); Music.next(); motion('fs-song-title')"), []);
    await invoke('document.exitFullscreen()');

    const pipMotion = await invoke(`(() => {
      document.documentElement.classList.remove('cv-reduce-motion');
      const frame = document.createElement('iframe');
      document.body.append(frame);
      const doc = frame.contentDocument;
      const css = doc.createElement('style'); css.textContent = CvMusicPiPThemes.css(); doc.head.append(css);
      doc.body.innerHTML = CvMusicPiPThemes.html();
      Music._pip.doc = doc;
      Music._pip.tab = 'cover';
      Music._pipRender();
      Music.prev();
      Music._pipRender();
      const title = doc.getElementById('pip-title');
      return { title: title.dataset.cvTrackLabel, motion: title.getAnimations().map(a => a.effect.getKeyframes()[0].translate).filter(Boolean) };
    })()`);
    assert.deepEqual(pipMotion, { title: 'Premier titre', motion: ['-22px'] });

    console.log('Electron : suivant et précédent, plein écran réel, mini-lecteur, PiP, titre complet au survol, ellipses et réduction des animations vérifiés.');
  } catch (error) {
    console.error(error);
    process.exitCode = 1;
  } finally {
    if (win && !win.isDestroyed()) win.destroy();
    if (server) server.close();
    app.exit(process.exitCode || 0);
  }
});
