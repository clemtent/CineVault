'use strict';
// Vrais chemins Reprendre/lecteur/moteur, API et horloge contrôlées ; aucun média utilisateur.
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),assert=require('node:assert/strict');
const root=path.join(__dirname,'..');
const read=p=>fs.readFileSync(path.join(root,p),'utf8').replace(/\r\n/g,'\n');
const app=read('static_next/js/app.js'),player=read('static_next/js/player.js');
function fn(source,name,indent=''){
  const start=source.indexOf('function '+name+'('),end=source.indexOf('\n'+indent+'}\n',start)+indent.length+3;
  assert(start>=0&&end>start,name);return (source.slice(Math.max(0,start-6),start)==='async '?'async ':'')+source.slice(start,end);
}
const flush=async()=>{for(let i=0;i<15;i++)await Promise.resolve();};
async function resumeChecks(){
  let resolveDetails;const pending=new Promise(r=>resolveDetails=r),opened=[];
  const env={Promise,App:{},toast(){},_beginOpening:()=>()=>true,_sxex:()=> 'S20E02',_resumeStart:p=>p?.position||0,
    _withTimeout:async p=>p===pending?null:await p,
    API:{seriesProgress:async()=>({position:124}),seriesDetail:()=>pending},
    Player:{open:(...args)=>opened.push(args)}};
  vm.createContext(env);vm.runInContext(fn(app,'_buildEpCtx')+'\n'+fn(app,'_playInProgressItem')+'\nglobalThis.resume=_playInProgressItem;',env);
  // La promesse enveloppée par catch reste en attente : le délai est simulé sans dormir.
  env._withTimeout=async p=>{const sentinel={};return Promise.race([p,Promise.resolve(sentinel)]).then(v=>v===sentinel?null:v)};
  await env.resume({type:'episode',title:'Série',show_key:'show',file_path:'e2',position:124});
  assert.equal(opened[0][0],'e2');assert.equal(opened[0][2],124);
  const ctx=opened[0][3];assert.equal(ctx.episodes.length,1);assert(ctx.detailsPending);
  resolveDetails({show_key:'show',name:'Série',episodes:[{file_path:'e3',season_number:20,episode_number:3},{file_path:'e2',season_number:20,episode_number:2}]});
  const full=await ctx.detailsPending;assert.equal(full.episodes.length,2);
  return {lateDetailsPreserved:true,resumeStartsWithoutWaiting:true};
}
function navigationChecks(){
  const events=[],button=()=>({hidden:true});
  const env={Promise,_session:1,_isOpen:true,_filePath:'e2',_episodeCtx:{showKey:'show',episodes:[{file_path:'e2'}],currentIndex:0},
    prevEpBtn:button(),nextEpBtn:button(),epListBtn:button(),_epsOpen:false,_ended:false,_directUrl:null,
    _autoAdvCancelled:false,_sleepMode:null,_filePathEnded:'',_getPrevEp:()=>null,
    _getNextEp:()=>env._episodeCtx.episodes[env._episodeCtx.currentIndex+1],
    _updateNavLabels:()=>events.push('labels'),_hideEndScreen:()=>events.push('hide-end'),
    _advanceAuto:()=>events.push('next'),_showEndCard:()=>events.push('end-card'),
    _hasPostCredits:()=>true,_dur:()=>1344,saveProgress:p=>events.push(['saved',p]),showControls(){},
    _clearSleep(){},_showSleepDone:()=>events.push('sleep'),_showEndScreen:()=>events.push('end'),_clipStep:()=>false};
  vm.createContext(env);vm.runInContext(fn(app,'_buildEpCtx')+'\n'+['_completeEpisodeContext','_onEnded','_finishEpisodeNavigation'].map(n=>fn(player,n,'  ')).join('\n'),env);
  const data={show_key:'show',episodes:[{file_path:'e2',season_number:20,episode_number:2},{file_path:'e3',season_number:20,episode_number:3}]};
  env._completeEpisodeContext(0,'e2',data);assert(env.nextEpBtn.hidden,'Ancienne session ignorée');
  env._completeEpisodeContext(1,'other',data);assert(env.nextEpBtn.hidden,'Autre titre ignoré');
  env._completeEpisodeContext(1,'e2',data);assert(!env.nextEpBtn.hidden);assert(!env.epListBtn.hidden);
  env._onEnded();env._onEnded();assert.equal(events.filter(e=>e==='next').length,1,'Une fin, un seul enchaînement même après scène post-générique');
  env._ended=false;env._autoAdvCancelled=true;env._onEnded();assert.equal(events.at(-1),'end-card');
  env._ended=false;env._autoAdvCancelled=false;env._sleepMode='episode';env._onEnded();assert.equal(events.at(-1),'sleep');
  env._sleepMode=null;env._episodeCtx.episodes.length=1;env._ended=true;
  env._completeEpisodeContext(1,'e2',data);assert.equal(events.at(-1),'end-card','La fiche tardive respecte aussi la minuterie terminée');
  env._autoAdvCancelled=false;env._episodeCtx.episodes.length=1;
  env._completeEpisodeContext(1,'e2',data);assert.equal(events.at(-1),'next','Fiche arrivée après fin : enchaînement rétabli');
  return {nextButtonAfterResume:true,staleDetailsIgnored:true,autoNextOnce:true,postCreditsConsumed:true,explicitCancelAndSleepRespected:true,lateDetailsAfterEnd:true};
}
async function recoveryChecks(){
  let clock=0,tick,check={status:'storage_busy',retry_after:2};const fatal=[],instances=[];
  class Hls{
    static isSupported(){return true}
    static Events=Object.fromEntries(['MANIFEST_PARSED','FRAG_LOADING','FRAG_LOADED','FRAG_BUFFERED','BUFFER_CODECS','ERROR'].map(x=>[x,x]));
    static ErrorTypes={NETWORK_ERROR:'network',MEDIA_ERROR:'media'};
    constructor(config){this.config=config;this.events={};instances.push(this)}
    on(e,f){this.events[e]=f} loadSource(){} attachMedia(){} destroy(){} stopLoad(){} startLoad(){}
    error(code){this.events.ERROR(null,{fatal:true,type:'network',response:{code}})}
  }
  const events={},video={src:'',paused:true,currentTime:45,duration:1344,readyState:4,buffered:{length:0},
    addEventListener:(e,f)=>events[e]=f,getAttribute(){return this.src},removeAttribute(){this.src=''},load(){},
    play(){this.paused=false;return Promise.resolve()},pause(){this.paused=true},canPlayType:()=>''};
  const env={window:{Hls,performance:{},addEventListener(){},console},Hls,performance:{now:()=>clock},navigator:{onLine:true},
    setTimeout:()=>1,clearTimeout(){},setInterval:f=>{tick=f;return 1},clearInterval(){},
    API:{withTk:x=>x,streamCheck:async()=>check,streamUrl:()=>'/stream'},console};
  vm.createContext(env);vm.runInContext(read('static_next/js/player-engine.js'),env);
  const engine=env.window.CvEngine.create(video,{fatal:e=>fatal.push(e)});
  engine.openLibrary({path:'episode.mkv',start:45,duration:1344,check:{status:'ok',direct:false}});
  events.playing();video.currentTime=124;events.timeupdate();
  instances.at(-1).error(503);await flush();assert.equal(fatal.length,0);assert.equal(engine.mode,'hls');
  check={status:'ok',direct:false};clock=2100;tick();await flush();
  assert.equal(instances.length,2);assert.equal(instances.at(-1).config.startPosition,124);assert(engine.wantsPlay());
  video.currentTime=124;events.playing();check={status:'storage_busy',retry_after:2};instances.at(-1).error(503);await flush();
  engine.pause();clock+=2100;check={status:'ok',direct:false};tick();await flush();assert(!engine.wantsPlay(),'Pause conservée pendant la récupération');
  engine.play();check={status:'storage_busy',retry_after:2};instances.at(-1).error(503);await flush();
  clock+=61000;tick();await flush();assert.equal(fatal.at(-1).status,'storage_busy');
  check={status:'ok',direct:false};clock+=6000;tick();await flush();assert.equal(engine.fatalInfo,null);assert(engine.wantsPlay());
  check={status:'storage_busy',retry_after:2};instances.at(-1).error(503);await flush();const count=instances.length;
  engine.stop();clock+=6000;tick();await flush();assert.equal(instances.length,count,'Fermer annule la récupération');
  return {temporary503DoesNotChangeCodec:true,resumesAtExactPosition:true,pausePreserved:true,boundedWait:true,automaticRecoveryAfterLongOutage:true,closeCancelsRecovery:true};
}
(async()=>console.log(JSON.stringify({ok:true,...await resumeChecks(),...navigationChecks(),...await recoveryChecks()})))().catch(e=>{console.error(e);process.exitCode=1});
