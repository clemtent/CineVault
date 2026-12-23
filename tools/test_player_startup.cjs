'use strict';
// Fonctions réelles isolées : ordre réseau, délai commun et navigation pendant la préparation.
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),assert=require('node:assert/strict');
const source=fs.readFileSync(path.join(__dirname,'../static_next/js/player.js'),'utf8');
const start=source.indexOf('let _waits = {}, _openStart = 0;');
const end=source.indexOf('  function _checkStatus(info)',start);
assert(start>0&&end>start);
function fixture({resume=false,fatal=false,busy=false,gate=null}={}){
  const order=[],deadlines=[];
  const promise=name=>{order.push(name);return Promise.resolve()};
  const env={Promise,Number,window:{},_session:1,_playSessionId:'test-session',_episodeCtx:null,_realDur:0,_activeQuality:'native',_activeAudio:null,_serverBase:0,_resumeGuard:0,_audioReady:true,
    API:{streamCheck:(_,options)=>{assert.equal(options.cv_session,'test-session');order.push('check');return gate||Promise.resolve({duration:120,direct:!busy,status:fatal?'missing':busy?'storage_busy':'ok'})},movieProgress:()=>promise('progress')},
    _fetchSkipSegments:()=>promise('segments'),_fetchQualityTracks:()=>promise('quality'),_fetchAudioTracks:()=>promise('audio'),_fetchSubtitles:()=>promise('subtitles'),_fetchChapters:()=>promise('chapters'),
    _serAudioWanted:()=>resume,_qualityCap:()=>resume,_want4k:()=>false,_serAudioTrack:()=>({index:1}),_applyQualityCap:()=>order.push('cap'),
    _withTimeout:async(p,ms)=>{deadlines.push(ms)},_checkStatus:info=>info?.status,_paint:()=>{},_renderBarMarks:()=>{},_setBadges:()=>{},_setQualityContext:()=>{},_fetchDuration:()=>promise('duration'),
    _isFinishedPos:()=>false,_dur:()=>120,_creditsStartSec:()=>100,_showPrestart:()=>{},_renderPanelIf:()=>{},
    _failPlayback:()=>order.push('fatal'),_errorDetail:()=>'',_errorCode:()=>'',engine:{openLibrary:data=>order.push({open:data})},startSaveTimer:()=>order.push('timer')};
  vm.createContext(env);vm.runInContext(source.slice(start,end)+'\nglobalThis.startLibrary=_startLibrary;',env);
  return {env,order,deadlines};
}
(async()=>{
  const first=fixture();await first.env.startLibrary(1,'file.mp4',0);
  assert.equal(first.order[0],'check');
  const opened=first.order.findIndex(item=>item.open);
  assert.equal(first.order[opened].open.session,'test-session');
  for(const secondary of ['segments','audio','subtitles','chapters'])assert(first.order.indexOf(secondary)>opened,secondary+' retarde le flux');
  assert.equal(first.deadlines.length,0);
  const options=fixture({resume:true});await options.env.startLibrary(1,'file.mp4',30);
  assert.deepEqual(options.deadlines,[500]);
  assert.equal(options.order.find(item=>item.open).open.audio,1);
  let release;const gated=new Promise(resolve=>release=resolve),stale=fixture({gate:gated});
  const pending=stale.env.startLibrary(1,'old.mp4',0);stale.env._session=2;release({duration:120,status:'ok'});await pending;
  assert(!stale.order.some(item=>item.open));assert(!stale.order.includes('subtitles'));
  const missing=fixture({fatal:true});await missing.env.startLibrary(1,'missing.mp4',0);
  assert(missing.order.includes('fatal'));assert(!missing.order.some(item=>item.open));
  const occupied=fixture({busy:true});await occupied.env.startLibrary(1,'file.mp4',0);
  assert.equal(occupied.order.find(item=>item.open).open.check,null,'Une occupation temporaire ne doit pas condamner la lecture directe');
  const resumed=fixture();await resumed.env.startLibrary(1,'file.mp4',30);
  assert.deepEqual(resumed.deadlines,[],'Les génériques ne doivent pas retarder Reprendre');
  console.log(JSON.stringify({ok:true,checkRequestedFirst:true,extrasAfterStream:true,singleOptionsDeadlineMs:500,resumeHasNoSecondaryWait:true,staleResponsesIgnored:true,missingFileStillStops:true,temporaryStorageBusyKeepsDirectEligible:true}));
})().catch(error=>{console.error(error);process.exitCode=1});
