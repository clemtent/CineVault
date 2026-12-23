// Lancé par python -m tools.test_episode_audio --pc avec deux épisodes HLS temporaires.
const { app, BrowserWindow, session } = require('electron');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');

const media = process.argv[2];
const root = path.resolve(__dirname, '../static_next');
app.setPath('userData', path.join(media, 'electron-profile'));
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');
const types = {'.html':'text/html', '.js':'application/javascript', '.css':'text/css',
  '.ts':'video/mp2t', '.svg':'image/svg+xml', '.woff2':'font/woff2'};

function serve(req, res) {
  const url = new URL(req.url, 'http://localhost');
  const episode = url.searchParams.get('path');
  if (url.pathname === '/api/hls' && ['first.mkv','next.mkv'].includes(episode)) {
    const lines = ['#EXTM3U','#EXT-X-VERSION:3','#EXT-X-TARGETDURATION:6','#EXT-X-MEDIA-SEQUENCE:0'];
    [6,6,1.5].forEach((duration, i) => lines.push('#EXTINF:' + duration + ',',
      '/fixture/' + episode.split('.')[0] + '-' + i + '.ts'));
    res.writeHead(200, {'Content-Type':'application/vnd.apple.mpegurl'});
    return res.end(lines.concat('#EXT-X-ENDLIST').join('\n'));
  }
  let file;
  if (/^\/fixture\/(first|next)-[012]\.ts$/.test(url.pathname)) file = path.join(media, path.basename(url.pathname));
  else if (url.pathname === '/') file = path.join(root, 'index.html');
  else if (url.pathname.startsWith('/static/')) {
    const target = path.resolve(root, url.pathname.slice(8));
    if (target.startsWith(root + path.sep)) file = target;
  }
  if (!file || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
    res.writeHead(200, {'Content-Type':'application/json'});
    return res.end('[]');
  }
  res.writeHead(200, {'Content-Type':types[path.extname(file)] || 'application/octet-stream'});
  fs.createReadStream(file).pipe(res);
}

async function checkPlayer() {
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
  const wait = async (predicate, label) => {
    for (let i = 0; i < 200; i++) { if (predicate()) return; await delay(50); }
    throw Error(label + ' ' + JSON.stringify(Player.activity()));
  };
  const video = document.getElementById('player-video');
  const episodes = ['first','next'].map((id, i) => ({file_path:id+'.mkv', title:id,
    season_number:1, episode_number:i+1}));
  const series = {name:'Test audio', show_key:'audio-test', episodes};
  const opened = [];
  Object.assign(API, {
    seriesProgress:async () => { await delay(350); return {position:0}; },
    streamCheck:async fp => { opened.push(fp); return {status:'ok', direct:false, duration:13.5}; },
    withTk:url=>url, saveSeriesProgress:async()=>({}), saveProgressBeacon:()=>{},
  });
  const audio = new AudioContext();
  await audio.resume();
  const analyser = audio.createAnalyser();
  analyser.fftSize = 4096;
  analyser.smoothingTimeConstant = 0;
  const gain = audio.createGain();
  gain.gain.value = 0;
  audio.createMediaElementSource(video).connect(analyser).connect(gain).connect(audio.destination);
  const bins = new Float32Array(analyser.frequencyBinCount);
  const signal = () => {
    analyser.getFloatFrequencyData(bins);
    const peak = bins.indexOf(Math.max(...bins));
    return {hz:peak*audio.sampleRate/analyser.fftSize, db:bins[peak]};
  };
  async function tone(hz, label) {
    const matches = () => { const s=signal(); return s.db > -48 && Math.abs(s.hz-hz) < 20; };
    await wait(() => !video.paused && matches(), label);
    for (let i=0; i<12; i++) { await delay(60); if (!matches()) throw Error(label+' '+JSON.stringify(signal())); }
    return Math.round(signal().hz);
  }
  _cvPlayEpisode(series, episodes[1]);
  const manual = await tone(880, 'liste');
  Player.close();
  _cvPlayEpisode(series, episodes[0]);
  await tone(440, 'premier épisode');
  document.getElementById('player-next-ep-btn').click();
  if (video.getAttribute('src') || !video.paused) throw Error('Ancien flux encore attaché pendant le changement');
  const button = await tone(880, 'bouton Suivant');
  // Observer aussi le raccord entre les deux premiers segments du nouvel épisode.
  video.currentTime = 5.55;
  await wait(() => !video.seeking && video.currentTime >= 5.65, 'recherche');
  await tone(880, 'raccord 6 secondes');
  Player.close();
  _cvPlayEpisode(series, episodes[0]);
  await tone(440, 'avant fin naturelle');
  video.currentTime = 12.2;
  const auto = await tone(880, 'enchaînement automatique');
  Player.close();
  await audio.close();
  const expected = ['next.mkv','first.mkv','next.mkv','first.mkv','next.mkv'];
  if (JSON.stringify(opened) !== JSON.stringify(expected)) throw Error('Ouvertures '+JSON.stringify(opened));
  return {manual, button, auto};
}

app.whenReady().then(async () => {
  const server = http.createServer(serve);
  try {
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const origin = 'http://127.0.0.1:' + server.address().port;
    session.defaultSession.webRequest.onBeforeRequest((r, done) =>
      done({cancel:r.url.startsWith('http') && !r.url.startsWith(origin+'/')}));
    const window = new BrowserWindow({show:false, webPreferences:{backgroundThrottling:false}});
    await window.loadURL(origin);
    const result = await window.webContents.executeJavaScript('('+checkPlayer.toString()+')()', true);
    fs.writeFileSync(path.join(media, 'checked.json'), JSON.stringify(result));
    app.exit(0);
  } catch (error) {
    fs.writeFileSync(path.join(media, 'checked.json'), JSON.stringify({error:String(error)}));
    console.error(error);
    app.exit(1);
  } finally { server.close(); }
});
