'use strict';
const { app, BrowserWindow } = require('electron');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const assert = require('node:assert/strict');

const source = fs.readFileSync(path.join(__dirname, '../static/js/app.js'), 'utf8').replace(/\r\n/g, '\n');
function shipped(name) {
  const start = source.search(new RegExp('^(?:async )?function ' + name + '\\(', 'm'));
  assert(start >= 0, name);
  return source.slice(start, source.indexOf('\n}\n', start) + 2);
}
app.setPath('userData', fs.mkdtempSync(path.join(os.tmpdir(), 'cinevault-film-search-')));
app.whenReady().then(async () => {
  const win = new BrowserWindow({show: false, webPreferences: {sandbox: true}});
  try {
    await win.loadURL('data:text/html,<main></main>');
    const functions = ['_runSearch', '_soCardHtml', '_soSection', '_soItemInfo', '_soOpenItem',
                       '_cvMovieIdentity', '_cvRefreshCatalog'].map(shipped).join('\n');
    const check = await win.webContents.executeJavaScript(`(async () => {
      const soResults = document.querySelector('main'), soStatus = {}, _soMissingMovies = new Map();
      let _soScope = 'movies', _soQuery = '', _soSeq = 0, _soTmdbTimer, played, opened;
      const gone = {title:'Été', file_path:'disk/ete.mkv', missing:1, tmdb_id:111, year:2020};
      const restored = {...gone, missing:0, poster_path:'/art', added_at:100};
      const fresh = {...restored, title:'Nouveau', tmdb_id:222, file_path:'disk/new.mkv'};
      const App = {movies:[], series:[]}, _SO_IC = {}, noop = () => {};
      const API = {get:async () => [gone], movies:async () => [restored,fresh]};
      const _soRenderChips=noop, _soProv=noop, _soSaveRecent=noop, _cvNoteSearchOrigin=noop,
            _movieByFp=noop, _progressPctFor=()=>0, _soHl=s=>s, esc=s=>s, _norm=s=>s.trim(),
            _soSkeleton=()=>'', _invalidateMovieIdx=noop, _updateCountBadge=noop,
            _closeSearch=o=>o.then(), playMovie=m=>played=m.file_path, openMovieDetail=p=>opened=p;
      window.CvWeeklyTop10={refreshLibrary:noop};
      ${functions}
      _runSearch('été');
      await new Promise(resolve => setTimeout(resolve, 0));
      const card = soResults.querySelector('[data-sr]');
      if (!card) throw new Error('No archive result with an empty catalog');
      _soOpenItem(card.dataset.type, card.dataset.key, 'info');
      _soOpenItem(card.dataset.type, card.dataset.key, 'play');
      const diff=await _cvRefreshCatalog(new Set([_cvMovieIdentity(fresh)]));
      return {section:soResults.querySelector('h3').textContent, meta:card.textContent,
              opened,played,visible:App.movies.length,newTitles:diff.movies.map(m=>m.title)};
    })()`);
    assert.match(check.section, /Films disparus/);
    assert.match(check.meta, /Fichier indisponible/);
    assert.equal(check.played, 'disk/ete.mkv');
    assert.equal(check.opened, check.played);
    assert.equal(check.visible, 2);
    assert.deepEqual(check.newTitles, ['Nouveau']);
    console.log('OK: archived search, details, playback and genuine discoveries');
    app.exit(0);
  } catch (error) {
    console.error(error);
    app.exit(1);
  }
});
