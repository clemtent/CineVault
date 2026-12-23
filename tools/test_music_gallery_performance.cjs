'use strict';

const { app, BrowserWindow, session } = require('electron');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const assets = path.resolve(__dirname, '../static_next');
app.setPath('userData', fs.mkdtempSync(path.join(os.tmpdir(), 'cv-music-gallery-budget-')));
app.commandLine.appendSwitch('no-sandbox');
const page = `<!doctype html><style>#view-music{height:450px;overflow:auto}#views-wrap{position:relative}.cat-r-cov{height:30px}</style>
<link rel="stylesheet" href="/music.css"><main id="views-wrap"><div id="view-music" class="active" data-music-tab="songs"><div id="music-content"></div></div></main><div id="fs-modal"></div>
<script>
  window.coverReads=0;
  const content=document.getElementById('music-content');
  for(let i=0;i<1200;i++){
    const holder=document.createElement('span');holder.className='cat-r-cov';holder.style.display='block';
    const img=document.createElement('img');
    Object.defineProperty(img,'currentSrc',{get(){window.coverReads++;return '/api/cover/'+i;}});
    holder.append(img);content.append(holder);
  }
</script><script src="/music.js"></script>`;
let server, win;
app.whenReady().then(async () => {
  try {
    session.defaultSession.webRequest.onBeforeRequest((details, callback) => callback({cancel:!details.url.startsWith('http://127.0.0.1:')}));
    server = http.createServer((req, res) => {
      let file;
      if(req.url === '/music.css') file = 'css/music-gallery-background.css';
      if(req.url === '/music.js') file = 'js/music-gallery-background.js';
      if(file) { res.setHeader('Content-Type',req.url.endsWith('css')?'text/css':'text/javascript'); return res.end(fs.readFileSync(path.join(assets,file))); }
      if(req.url.startsWith('/api/cover/')) { res.setHeader('Content-Type','image/svg+xml'); return res.end('<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><rect width="40" height="40" fill="teal"/></svg>'); }
      res.setHeader('Content-Type','text/html');res.end(page);
    });
    await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
    win = new BrowserWindow({show:false,width:1050,height:620,webPreferences:{offscreen:true,backgroundThrottling:false,contextIsolation:true}});
    await win.loadURL(`http://127.0.0.1:${server.address().port}/`);
    const result = await win.webContents.executeJavaScript(`(async () => {
      const wait = ms => new Promise(done => setTimeout(done, ms));
      await wait(240);
      const gallery = document.querySelector('.cv-music-gallery-bg');
      const animations = () => gallery.getAnimations({subtree:true}).map(animation => animation.playState);
      const lanes = () => [...gallery.querySelectorAll('.cv-music-gallery-lane')].map(lane => getComputedStyle(lane).animationPlayState);
      const until = async predicate => {
        for(let attempt=0;attempt<60;attempt++){if(predicate())return;await wait(15);}
        throw Error('Gallery visibility did not settle');
      };
      const initial = animations(), reads = window.coverReads;
      document.getElementById('view-music').scrollTop = 120;
      await until(()=>gallery.hasAttribute('data-scrolling'));
      const scrolling = lanes();
      await until(()=>!gallery.hasAttribute('data-scrolling'));
      const resumed = lanes();
      document.getElementById('fs-modal').classList.add('open');
      await wait(40);
      const covered = {hidden:gallery.hidden,animations:animations()};
      return {reads,initial,scrolling,resumed,covered};
    })()`);
    assert.deepEqual(result,{reads:12,initial:['running','running','running'],scrolling:['paused','paused','paused'],resumed:['running','running','running'],covered:{hidden:true,animations:[]}});
    console.log(JSON.stringify({visibleTracks:1200,...result}));
  } catch(error) { console.error(error); process.exitCode=1; }
  finally { win?.destroy(); server?.close(); app.exit(process.exitCode || 0); }
});
