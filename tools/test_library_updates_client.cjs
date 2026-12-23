'use strict';
// Contrôleurs de catalogue simulés, vrai module de synchronisation, aucun serveur.
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),path=require('node:path');
const root=path.resolve(__dirname,'..'),calls=[],listeners={},nodes=new Map(),audio={currentTime:72,paused:false};
let version={movies:'e:0',series:'e:0',music:'e:0',clips:'e:0',youtube:'e:0',favorites:'e:0',progress:'e:0'},requests=0,failMovies=false;
for(const key of ['home','movies','series','music','musicvideo','favorites','youtube'])nodes.set('view-'+key,{scrollTop:123,querySelector:()=>null});
const document={hidden:false,activeElement:null,getElementById:key=>nodes.get(key),addEventListener:(name,fn)=>listeners[name]=fn,dispatchEvent:event=>calls.push('event:'+event.detail.domains.join(','))};
const window={addEventListener:()=>{},CvHome:{refresh:()=>calls.push('home-music')},CvMusicLibraryCrates:{invalidate:()=>calls.push('invalidate')},Music:{audio,_libraryCrates:{refresh:async()=>calls.push('crates')},_refreshStatus:()=>calls.push('music-status')},Clips:{reload:async()=>calls.push('clips')},refreshInProgress:()=>calls.push('progress')};
const context={window,document,App:{view:'home'},Auth:{user:{id:1}},API:{get:async()=>{requests++;return {revisions:{...version}}}},
setTimeout:()=>1,clearTimeout:()=>{},CustomEvent:class{constructor(type,init){this.type=type;Object.assign(this,init)}},
loadMovies:async options=>{assert(options.background);calls.push('movies');if(failMovies)throw Error('Réseau indisponible');context.App.movies=[];},loadSeries:async options=>{assert(options.background);calls.push('series');context.App.series=[];},loadHome:async options=>{assert(options.background);calls.push('home');context.App.homeData={};},loadYoutube:async()=>calls.push('youtube'),buildInProgressRow:()=>calls.push('progress'),_refreshFavoritesFromServer:async()=>calls.push('favorites'),_refreshMusicCount:()=>calls.push('count')};
vm.runInNewContext(fs.readFileSync(path.join(root,'static_next/js/library-updates.js'),'utf8'),context);
(async()=>{
 const check=window.CvLibraryUpdates.check;await check();assert.deepEqual(calls,[]);
 async function change(domain,view){context.App.view=view;calls.length=0;version[domain]='e:'+(+version[domain].split(':')[1]+1);await check();}
 await change('movies','home');assert(calls.includes('movies')&&calls.includes('home'));
 await change('series','home');assert(calls.includes('series')&&calls.includes('home'));
 await change('music','music');assert(calls.includes('crates')&&calls.includes('invalidate'));assert.equal(window.Music.audio,audio);assert.equal(audio.currentTime,72);assert(!audio.paused);
 await change('clips','musicvideo');assert(calls.includes('clips'));
 await change('youtube','youtube');assert(calls.includes('youtube'));
 await change('favorites','favorites');assert(calls.includes('movies')&&calls.includes('series')&&calls.includes('favorites'));
 await change('progress','home');assert(calls.includes('progress')&&!calls.includes('home'));
 document.activeElement={matches:()=>true};await change('movies','home');assert.deepEqual(calls,[]);
 document.activeElement=null;await window.CvLibraryUpdates.flush();assert(calls.includes('home'));
 failMovies=true;await change('movies','home');assert(!calls.includes('home'));
 failMovies=false;await check();assert(calls.includes('home'),'Échec temporaire jamais retenté');
 const before=requests;document.hidden=true;await check();assert.equal(requests,before);
 for(const node of nodes.values())assert.equal(node.scrollTop,123);
 console.log(JSON.stringify({ok:true,domains:7,preservesPlayback:true,preservesScroll:true,defersTyping:true,pausesHidden:true}));
})().catch(error=>{console.error(error);process.exitCode=1});
