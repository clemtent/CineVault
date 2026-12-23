'use strict';
// Vrais points d'entrée : un service secondaire bloqué ne retient pas Reprendre.
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),assert=require('node:assert/strict');
const source=fs.readFileSync(path.join(__dirname,'../static_next/js/app.js'),'utf8').replace(/\r\n/g,'\n');
function extract(name) {
  const start=source.indexOf('async function '+name+'(');
  const end=source.indexOf('\n}\n',start)+3;
  assert(start>=0&&end>start);return source.slice(start,end);
}
function context(blocked=false) {
  const opened=[];
  const never=new Promise(()=>{});
  const env={Promise,setTimeout,App:{},toast:()=>{},
    _beginOpening:()=>()=>true,
    _withTimeout:(p,ms)=>Promise.race([Promise.resolve(p).catch(()=>null),new Promise(r=>setTimeout(()=>r(null),ms))]),
    API:{movieProgress:()=>blocked?never:Promise.resolve({position:22,duration:120}),
      seriesProgress:()=>never,seriesDetail:()=>never},
    _sxex:()=> 'S01E02',_resumeStart:p=>p?.finished?0:p?.position||0,
    _getProgress:()=>({position:33,duration:120}),_setProgress:()=>{},
    _buildEpCtx:(s,fp)=>({showKey:s.show_key,episodes:s.episodes,currentIndex:0}),
    Player:{open:(...args)=>opened.push(args)}};
  vm.createContext(env);
  vm.runInContext(extract('_playInProgressItem')+'\nglobalThis.resume=_playInProgressItem;',env);
  return {env,opened};
}
(async()=>{
  const slow=context(true),start=performance.now();
  await slow.env.resume({type:'episode',title:'Série',show_key:'fixture',file_path:'ep.mp4',position:45,duration:120});
  const elapsed=performance.now()-start;
  assert(elapsed<1400,'La reprise attend trop longtemps : '+elapsed);
  assert.equal(slow.opened[0][2],45);
  assert.equal(slow.opened[0][3].showKey,'fixture','Un épisode reste une série si ses détails sont lents');
  const fast=context();await fast.env.resume({type:'movie',file_path:'film.mp4',position:10});
  assert.equal(fast.opened[0][2],22,'La position fraîche du compte reste prioritaire');
  await fast.env.resume({type:'movie',file_path:'film.mp4',position:10},true);
  assert.equal(fast.opened[1][2],0);
  console.log(JSON.stringify({ok:true,blockedServicesResumeMs:Math.round(elapsed),accountProgressPreserved:true,episodeKindPreserved:true}));
})().catch(error=>{console.error(error);process.exitCode=1});
