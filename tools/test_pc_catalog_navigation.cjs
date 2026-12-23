// Exercise the shipped Windows interface with an isolated profile and local fixtures.
const { app, BrowserWindow, session } = require('electron');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const root = path.resolve(__dirname, process.argv.includes('--next') ? '../static_next' : '../static');
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'cinevault-pc-catalog-'));
app.setPath('userData', profile);
const types = {'.js':'text/javascript', '.css':'text/css', '.html':'text/html',
  '.svg':'image/svg+xml', '.png':'image/png', '.woff2':'font/woff2'};
// Shared bandwidth across requests, including simultaneous JS and CSS downloads.
const pendingTransfers = [];
if (process.argv.includes('--wifi')) setInterval(() => {
  let budget=25000;
  while (budget>0 && pendingTransfers.length) {
    const t=pendingTransfers.shift();
    if(t.res.destroyed) continue;
    const bytes=t.data.subarray(t.offset,t.offset+Math.min(budget,4096));
    t.res.write(bytes);t.offset+=bytes.length;budget-=bytes.length;
    if(t.offset===t.data.length)t.res.end();else pendingTransfers.push(t);
  }
},10).unref();
const server = http.createServer((req, res) => {
  const pathname = new URL(req.url, 'http://localhost').pathname;
  if (pathname.startsWith('/api/')) {
    res.writeHead(200, {'Content-Type':'application/json'});
    return res.end(pathname === '/api/home' ? '{}' : '[]');
  }
  const file = path.resolve(root, pathname === '/' ? 'index.html' : pathname.replace(/^\/static\//, ''));
  if (!file.startsWith(root + path.sep) || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
    res.writeHead(404);
    return res.end();
  }
  res.writeHead(200, {'Content-Type':types[path.extname(file)] || 'application/octet-stream'});
  if (process.argv.includes('--wifi')) {
    const data=fs.readFileSync(file);
    setTimeout(()=>pendingTransfers.push({res,data,offset:0}),25);
    return;
  }
  fs.createReadStream(file).pipe(res);
});

app.whenReady().then(async () => {
  let window;
  try {
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const origin = 'http://127.0.0.1:' + server.address().port;
    session.defaultSession.webRequest.onBeforeRequest((req, callback) => {
      callback({cancel: req.url.startsWith('http') && !req.url.startsWith(origin + '/')});
    });
    window = new BrowserWindow({show:false, width:1280, height:800, webPreferences:{sandbox:true,backgroundThrottling:false,offscreen:process.argv.includes('--grid-bench')}});
    if (process.argv.includes('--first-card')) {
      const ready = new Promise((resolve,reject) => window.webContents.once('dom-ready', () =>
        window.webContents.executeJavaScript(`(async()=>{
          Auth.user={id:11,username:'fixture'}; _hideAuthOverlay();
          App.movies=[{title:'Premier film',file_path:'G:/fixture.mkv',year:2026,tmdb_id:10}];
          setView('movies'); setCatalogFilter('movie',{showAll:true,year:2026});
          await new Promise(requestAnimationFrame);
          const card=document.querySelector('#movies-grid .cv-card__link');
          if (!card || !card.getClientRects().length) throw Error('First card missing');
          card.focus({preventScroll:true});
          if(document.activeElement!==card)throw Error('Card cannot receive input');
          const resources=performance.getEntriesByType('resource').filter(r=>['.js','.css'].some(ext=>new URL(r.name).pathname.endsWith(ext)));
          return {firstCardMs:Math.round(performance.now()),resources:resources.length,bytes:resources.reduce((a,r)=>a+r.decodedBodySize,0)};
        })()`).then(resolve,reject)));
      await window.loadURL(origin); console.log(JSON.stringify(await ready)); app.exit(0); return;
    }
    await window.loadURL(origin);
    if (process.argv.includes('--grid-bench')) {
      const measurement = await window.webContents.executeJavaScript(`(async () => {
        const assert = (value, message) => { if (!value) throw Error(message); };
        const frame = () => new Promise(requestAnimationFrame);
        Auth.user = {id:11, username:'fixture'};
        _hideAuthOverlay();
        App.view = 'movies';
        document.querySelectorAll('#views-wrap > .view.active').forEach(view => view.classList.remove('active'));
        const movies = document.getElementById('view-movies');
        movies.classList.add('active');
        const catalogue = Array.from({length: 1800}, (_,index) => ({
          title: 'Film du catalogue ' + index, file_path: 'G:/fixture/movie-' + index + '.mkv',
          year: 1990 + index % 35, tmdb_id: 10000 + index, poster_path: '/test-poster.jpg',
        }));
        const grid = document.createElement('div');
        grid.className = 'cat-grid--compact';
        movies.prepend(grid);
        const NativeObserver = window.IntersectionObserver;
        const observers = [];
        class ManualObserver {
          constructor(callback) { this.callback = callback; observers.push(this); }
          observe(target) { this.target = target; }
          unobserve(target) { if (this.target === target) this.target = null; }
          disconnect() { this.target = null; }
        }
        window.IntersectionObserver = ManualObserver;
        const appendTimes = [];
        const originalSelect = grid.querySelectorAll.bind(grid);
        let wholeGridImageQueries = 0;
        grid.querySelectorAll = (selector) => {
          if (selector.startsWith('.cv-card__img')) wholeGridImageQueries++;
          return originalSelect(selector);
        };
        let initial = 0;
        for (let pass = 0; pass < 2; pass++) {
          let start = performance.now();
          _catRenderGrid(grid,catalogue,'movie');
          initial = grid._catN;
          grid.offsetHeight;
          if (pass > 0) appendTimes.push(performance.now() - start);
          while (grid._catN < catalogue.length) {
            await frame();
            start = performance.now();
            const previousCount = grid._catN;
            _catAppendChunk(grid);
            assert(grid._catN > previousCount, 'Catalogue should advance on each batch');
            grid.offsetHeight;
            if (pass > 0) appendTimes.push(performance.now() - start);
          }
        }
        await frame();
        assert(originalSelect('.cv-card--grid').length === catalogue.length, 'Grid dropped items');
        if (${!process.argv.includes('--baseline')}) {
          assert(initial <= 48, 'Initial append renders too many cards');
          assert(wholeGridImageQueries === 0, 'Poster refresh walks the whole grid');
          _catRenderGrid(grid,catalogue,'movie');
          const first = grid.querySelector('.cv-card__link');
          first.focus({preventScroll:true});
          assert(document.activeElement === first, 'Card can still receive keyboard focus');
          assert(getComputedStyle(first.querySelector('.cv-card__art')).contentVisibility === 'visible', 'Focused card should paint normally');
          const previous = observers.at(-1), sentinel = previous.target;
          _catRenderGrid(grid,catalogue.slice(0,76),'movie');
          previous.callback([{target: sentinel, isIntersecting:true}]);
          await frame();
          assert(originalSelect('.cv-card--grid').length === initial, 'Old pagination observer appended to a new view');
          const current = observers.at(-1);
          current.callback([{target: current.target, isIntersecting:true}]);
          current.callback([{target: current.target, isIntersecting:true}]);
          await frame();
          assert(originalSelect('.cv-card--grid').length === 76, 'Current pagination observer did not advance');
        }
        window.IntersectionObserver = NativeObserver;
        appendTimes.sort((a,b) => a-b);
        const round = x => Math.round(x * 100) / 100;
        return {rows:catalogue.length,initialCards:initial,appendSamples:appendTimes.length,
          medianBatchMs:round(appendTimes[Math.floor(appendTimes.length/2)]),
          p95BatchMs:round(appendTimes[Math.floor(appendTimes.length*.95)]),
          wholeGridImageQueries};
      })()`);
      console.log(JSON.stringify(measurement));
      app.exit(0);
      return;
    }
    if (process.argv.includes('--editions')) {
      const result = await window.webContents.executeJavaScript(`(async () => {
        const assert = (value, message) => { if (!value) throw Error(message); };
        const pause = () => new Promise(requestAnimationFrame);
        const one = {title:"Film VFQ", file_path:"G:/one.mkv", year:2002, runtime:82, quality:"1080p"};
        const two = {title:"Film 4K", file_path:"G:/two.mkv", year:2024, runtime:113, quality:"4K"};
        Auth.user = {id:11,username:"fixture"};
        _hideAuthOverlay();
        API.movies = async () => [one, two];
        API.post = async (_path, {filters}) => ({
          matches: filters.length ? [one.file_path] : [one.file_path, two.file_path],
          facets: {[one.file_path]: {quality:"1080p", hdr:"SDR", audio:["VFQ"]}},
          next_cursor:null, unchecked:0,
        });
        App.movies = [one, two];
        setView("movies");
        setCatalogFilter("movie", {showAll:true});
        const grid = document.getElementById("movies-grid");
        setCatalogView("compact");
        assert(grid.classList.contains("cat-grid--compact"), "Compact class missing");
        const compact = getComputedStyle(grid).gridTemplateColumns;
        setCatalogView("cinema");
        assert(grid.classList.contains("cat-grid--cinema"), "Cinema class missing");
        assert(getComputedStyle(grid).gridTemplateColumns !== compact, "Cinema density unchanged");
        setCatalogView("table");
        assert(grid.querySelectorAll("tbody tr").length === 2, "Catalogue table is empty");
        grid.querySelector('[data-table-sort="year"]').click();
        assert(grid.querySelector("tbody tr button").textContent === one.title, "Wrong ascending year");
        grid.querySelector('[data-table-sort="year"]').click();
        assert(grid.querySelector("tbody tr button").textContent === two.title, "Wrong descending year");
        document.querySelector("#movies-lib-header [data-cols]").click();
        [...document.querySelectorAll(".cat-menu__item")].find(b => b.textContent.trim() === "HDR").click();
        assert(!grid.querySelector('[data-table-sort="hdr"]'), "Hidden column remains visible");
        setCatalogFilter("movie", {tracks:["vfq"]});
        await pause();
        assert(grid.querySelectorAll("tbody tr").length === 1, "Track filter did not narrow films");
        assert(grid.querySelector("tbody").textContent.includes("VFQ"), "Verified audio is missing");
        const fixture = document.createElement("div");
        document.body.append(fixture);
        const facts = document.createElement("div");
        fixture.append(facts);
        _cvMovieEditions(one, [{file_path:two.file_path, quality:"4K", hdr:"Dolby Vision", audio:[{lang:"fra",vfq:true}]}],
          facts, one.file_path);
        const edition = fixture.querySelector("#detail-editions");
        assert(edition?.textContent.includes("Dolby Vision") && edition.textContent.includes("VFQ"), "Edition track facts are missing");
        let played = null;
        playMovie = movie => played = movie.file_path;
        edition.querySelector("button").click();
        assert(played === two.file_path, "The chosen copy was not used for playback");
        return "Compact, cinéma, tableau, filtres et sélection de la copie vérifiés";
      })()`);
      console.log(result);
      app.exit(0);
      return;
    }
    const issues = await window.webContents.executeJavaScript(`(async () => {
      const failures = [];
      async function check(name, test) {
        try { if (!(await test())) failures.push(name); }
        catch (error) { failures.push(name + ' (' + error.message + ')'); }
      }
      const fixtureUser = id => { Auth.user = {id, username:'profile' + id}; };
      fixtureUser(11);
      _hideAuthOverlay();
      await check('Home stops offering a film that disappeared from disk', async () => {
        App.view='home';
        const old={title:'Ancien film',file_path:'D:/old.mkv',poster_path:'/old.jpg'};
        const live={title:'Film disponible',file_path:'D:/present.mkv',poster_path:'/present.jpg'};
        buildHero([old]);
        document.querySelector('#hero img').setAttribute('src','/test-image');
        App.movies=[live];
        _invalidateMovieIdx();
        API.home=async()=>({featured:[live],new_movies:[live],new_shows:[]});
        API.recommendations=async()=>({rows:[]});
        await loadHome({background:true});
        return _heroItems.length===1 && _heroItems[0].file_path===live.file_path;
      });
      await check('History stays with the active profile', () => {
        localStorage.setItem('cv_search_recent',JSON.stringify(['Ancien historique partagé']));
        _soSaveRecent('Test premier profil');
        fixtureUser(12);
        const privateList = !_soRecent().includes('Test premier profil');
        fixtureUser(11);
        return privateList && _soRecent().includes('Test premier profil') && !_soRecent().includes('Ancien historique partagé');
      });
      await check('Refreshing series preserves movie trends', async () => {
        App.view = 'movies';
        App.filter.trending = true;
        API.series = async () => [];
        await loadSeries();
        const kept = App.filter.trending;
        App.filter.trending = false;
        return kept;
      });
      await check('Global search shortcut opens and focuses the search box', async () => {
        App.view='movies';
        document.activeElement?.blur();
        document.dispatchEvent(new KeyboardEvent('keydown',{key:'k',ctrlKey:true,bubbles:true,cancelable:true}));
        await new Promise(resolve => setTimeout(resolve, 100));
        const opened = _soIsOpen() && _soScope === 'all' && document.activeElement === _soField();
        _closeSearch();
        return opened;
      });
      await check('Searching never steals the cursor from a form', () => {
        const field=document.createElement('textarea');
        document.body.append(field);
        field.focus();
        field.dispatchEvent(new KeyboardEvent('keydown',{key:'k',ctrlKey:true,bubbles:true,cancelable:true}));
        const preserved = document.activeElement === field && !_soIsOpen();
        field.remove();
        return preserved;
      });
      await check('A late trend response cannot overwrite the selected period', async () => {
        App.filter.trending = true;
        let first;
        const movie = {title:'Day fixture',tmdb_id:77};
        API.trending = period => period === 'week' ? new Promise(r => first=r) :
          Promise.resolve({movies:[movie],shows:[]});
        App.filter.trendWindow='week';
        const older = renderTrendingPage();
        App.filter.trendWindow='day';
        await renderTrendingPage();
        first({movies:[{...movie,title:'Week fixture'}],shows:[]});
        await older;
        App.filter.trending=false;
        return document.querySelector('.trend-win.on')?.dataset.w === 'day';
      });
      for (const [key, loader] of [['movies',loadMovies],['series',loadSeries]]) {
        await check('Retry ' + key + ' after a failed first load', async () => {
          App.view=key;
          App[key]=[];
          let n=0;
          API[key]=async () => { if (++n===1) throw new Error('offline'); return []; };
          await loader();
          const button=document.querySelector('#view-'+key+' [data-catalog-retry], #'+key+'-load-error button');
          if (!button || button.textContent.trim()!=='Réessayer') return false;
          button.click();
          await App[key+'Ready'];
          return n===2 && !document.querySelector('#'+key+'-load-error button');
        });
        await check('A failed refresh keeps the loaded ' + key + ' available', async () => {
          const list=[{title:'Titre déjà chargé',file_path:'G:/test.mkv',show_key:'fixture'}];
          API[key]=async()=>list;
          await loader();
          API[key]=async()=>{throw Error('offline')};
          await loader();
          const notice=document.getElementById(key+'-load-error');
          return App[key]===list && !notice.hidden && notice.textContent.includes('dernière liste chargée');
        });
      }
      await check('Space on a music control activates its button', () => {
        Music.init();
        const modal=document.getElementById('fs-modal');
        modal.classList.add('open');
        const control=document.getElementById('fs-vol-btn');
        const original=Music.toggle;
        let toggles=0;
        Music.toggle=()=>{toggles++;};
        const event=new KeyboardEvent('keydown',{key:' ',code:'Space',bubbles:true,cancelable:true});
        control.dispatchEvent(event);
        const ok=!event.defaultPrevented && toggles===0;
        Music.toggle=original;
        modal.classList.remove('open');
        return ok;
      });
      await check('Movie detail and player share the drive alert and survive recovery', async () => {
        const path = 'E:/Films/Test.mkv';
        const endpoint = '/api/movies/storage';
        const saved = {get:API.get, post:API.post, streamCheck:API.streamCheck};
        const el = document.getElementById('detail-unavail');
        const play = document.getElementById('detail-play-btn');
        const tick = () => new Promise(r => setTimeout(r, 25));
        let watching = false, available = false, writes = 0;
        const data = () => available ? {state:'available',label:'Disque E:'} :
          {state:'offline',label:'Disque E:',scope:'disk',can_watch:true,watching};
        try {
          API.get = async function(url) {
            if (url.startsWith(endpoint+'?')) return data();
            return saved.get.call(this,url);
          };
          API.post = async function(url,body) {
            if (url!==endpoint) return saved.post.call(this,url,body);
            if (body.path!==path || body.scope!=='disk') throw Error('wrong alert target');
            watching=body.watch; writes++;
            return data();
          };
          API.streamCheck = async () => available ? {ok:true,status:'ok'} :
            {status:'unreadable',http:502,storage_failure:true};
          _cvMovieAvailability({missing:1},path,_movieDetailSeq);
          await tick();
          const toggle = el.querySelector('button');
          if (!el.textContent.includes('Disque E: indisponible') || toggle.hidden ||
              toggle.textContent!=='Préviens-moi quand il revient') return false;
          toggle.click();
          await tick();
          if (toggle.getAttribute('aria-pressed')!=='true') return false;
          Player.open(path,'Film de test');
          for(let i=0;i<80&&!document.querySelector('#plx-error [data-cv-storage-watch]');i++) await tick();
          const panel = document.getElementById('plx-error');
          const cancel = panel.querySelector('[data-cv-storage-watch] button');
          if (!cancel || cancel.hidden || panel.hidden || cancel.textContent!=='Annuler l’alerte' ||
              !panel.querySelector('[data-err=retry]') || !panel.textContent.includes('Disque E: indisponible')) return false;
          cancel.click();
          await tick();
          if (watching || writes!==2) return false;
          Player.close();
          available=true;
          document.getElementById('detail-overlay').classList.remove('hidden');
          document.dispatchEvent(new CustomEvent('cv:library-change',{detail:{domains:['movies']}}));
          await tick();
          return el.hidden && !play.hasAttribute('data-unavailable') && !play.hasAttribute('aria-disabled');
        } finally {
          Object.assign(API,saved);
          Player.close();
          document.getElementById('detail-overlay').classList.add('hidden');
        }
      });
      return failures;
    })()`);
    const focused = await window.webContents.executeJavaScript(`(async()=>{
      const modal=document.getElementById('fs-modal'), button=document.getElementById('fs-vol-btn');
      modal.classList.add('open');
      modal.setAttribute('aria-hidden','false');
      await new Promise(r=>setTimeout(r,80));
      button.focus();
      button.addEventListener('click',()=>button.dataset.spaceClick='yes',{once:true});
      return document.activeElement===button;
    })()`);
    window.webContents.debugger.attach();
    try {
      const key = {key:' ',code:'Space',windowsVirtualKeyCode:32};
      await window.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{...key,type:'keyDown',text:' '});
      await window.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{...key,type:'keyUp'});
      const clicked = await window.webContents.executeJavaScript("document.getElementById('fs-vol-btn').dataset.spaceClick==='yes'");
      if (!focused || !clicked) issues.push('Native Space activates the focused Mute button');
    } finally { window.webContents.debugger.detach(); }
    if (process.argv.includes('--priorities')) {
      try { await require('./pc_priority_scenarios.cjs')(window.webContents); }
      catch(error) { issues.push(error.stack || error.message); }
    }
    for (const issue of issues) console.error('FAIL ' + issue);
    if (!issues.length) console.log('PASS Windows catalog, profiles, trends, keyboard and disk alerts in detail and player');
    app.exit(issues.length ? 1 : 0);
  } catch (error) {
    console.error(error);
    app.exit(1);
  }
});
