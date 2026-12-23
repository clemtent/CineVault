'use strict';
// API réelle : le cache ne mélange ni comptes ni modes et ne garde aucun échec.
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const src=fs.readFileSync(require('node:path').join(__dirname,'../static_next/js/api.js'),'utf8');
let token='compte-a',calls=0,success=true;
const env={Map,Date,Number,JSON,setTimeout,clearTimeout,AbortController,
  window:{AbortController},localStorage:{getItem:()=>token},
  fetch:async()=>{calls++;return {ok:success,status:success?200:503,headers:{get:()=>null},
    json:async()=>success?{ok:true,status:'ok',direct:true,duration:120}:{ok:false,status:'storage_busy'}}}};
vm.createContext(env);vm.runInContext(src+'\nglobalThis.api=API;',env);
const api=env.api;api.hevcSupported=()=>true;api.av1Supported=()=>false;
(async()=>{
  await api.streamCheck('film.mp4');await api.streamCheck('film.mp4');
  assert.equal(calls,1);
  token='compte-b';await api.streamCheck('film.mp4');assert.equal(calls,2);
  await api.streamCheck('film.mp4',{quality:'720p'});assert.equal(calls,3);
  await api.streamCheck('film.mp4',{fresh:true});assert.equal(calls,4);
  success=false;await api.streamCheck('missing.mp4');await api.streamCheck('missing.mp4');
  assert.equal(calls,6);
  success=true;
  for(let i=0;i<70;i++)await api.streamCheck('film-'+i);
  assert.equal(api._streamChecks.size,64);
  console.log(JSON.stringify({ok:true,cachePerAccountAndMode:true,failuresNotCached:true,boundedEntries:64}));
})().catch(e=>{console.error(e);process.exitCode=1});
