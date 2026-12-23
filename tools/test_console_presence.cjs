const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const listeners={}, intervals=[], requests=[];let video=null;
class Media{};
const ctx={crypto:{randomUUID:()=> 'fixture'},HTMLMediaElement:Media,
  document:{addEventListener:(k,fn)=>listeners[k]=fn},
  window:{Devices:{deviceId:'web-fixture'},
    Music:{track:{title:'La chanson',artist:'Artiste',cover_id:'a0b1c2d3e4f56789'},audio:{paused:false,ended:false,currentTime:12,duration:180}},
    addEventListener:(k,fn)=>listeners[k]=fn},
  Player:{activity:()=>video},API:{BASE:'',_headers:()=>({})},Auth:{user:{id:1}},location:{hash:'#music'},
  AbortController,Date,JSON,Math,setTimeout,clearTimeout,
  setInterval:fn=>intervals.push(fn),fetch:async(url,opts)=>{requests.push(JSON.parse(opts.body));return{ok:true};}};
vm.runInNewContext(fs.readFileSync('static_next/js/playback-activity.js','utf8'),ctx);
const flush=()=>new Promise(resolve=>setImmediate(resolve));
(async()=>{
  video={title:'Ancienne vidéo',kind:'youtube',active:false};
  await listeners['cv:music-playback']();await flush();
  assert.equal(requests.at(-1).now.title,'La chanson');assert.equal(requests.at(-1).active,true);
  assert.equal(requests.at(-1).device,'web-fixture');
  assert.equal(requests.at(-1).now.artwork_url,'/api/music/cover/a0b1c2d3e4f56789');
  video={title:'Vidéo YouTube actuelle',kind:'youtube',active:true,position:33,duration:200};
  await intervals[0]();await flush();
  assert.equal(requests.at(-1).now.title,'Vidéo YouTube actuelle');assert.equal(requests.at(-1).now.kind,'youtube');
  video=null;ctx.window.Music.audio.paused=true;
  await intervals[0]();await flush();assert.equal(requests.at(-1).active,false);
  ctx.window.Music.audio.paused=false;await intervals[0]();await flush();assert.equal(requests.at(-1).active,true);
  console.log(JSON.stringify({ok:true,activeMusicWinsOverPausedVideo:true,youtubeDetected:true,pauseAndResumeDetected:true}));
})().catch(e=>{console.error(e);process.exitCode=1;});
