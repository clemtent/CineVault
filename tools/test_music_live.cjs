'use strict';
// Vraie fonction musicale, catalogue réseau simulé : aucune bibliothèque réelle.
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path'),assert=require('node:assert/strict');
const source=fs.readFileSync(path.join(__dirname,'../static_next/js/music.js'),'utf8'),start=source.indexOf('M._refreshLibraryView = async function'),end=source.indexOf('M._navInto = function',start);assert(start>0&&end>start);
const original=Array.from({length:120},(_,i)=>({id:'track-'+i,title:'Titre '+i})),fresh=[{id:'new',title:'Nouveau'},...original];
let calls=[],renders=0,gate=null,fail=false;
const results={},content={},M={tab:'songs',_curThunk:()=>{},cat:{generation:1,tracks:original.slice(),loading:false,q:'',sort:'title',order:'asc',facets:{}},_catRenderShell:()=>renders++,_catRenderResults:()=>renders++,_catRenderMore:()=>renders++};
const context={M,window:{},$:id=>id==='music-content'?content:id==='cat-results'?results:null,API:{musicCatalog:async p=>{calls.push(p);if(gate)await gate;if(fail)throw Error('Réseau');return{tracks:fresh.slice(p.offset,p.offset+60),total:fresh.length,facets:{}}}}};
vm.runInNewContext(source.slice(start,end),context);
(async()=>{
 let release;gate=new Promise(r=>release=r);const before=M.cat.tracks,pending=M._refreshLibraryView();assert.equal(M.cat.tracks,before);assert.equal(renders,0);release();await pending;gate=null;
 assert.equal(M.cat.tracks.length,120);assert.equal(M.cat.tracks[0].id,'new');assert.equal(calls.length,2);assert.equal(renders,3);assert(!M.cat.done);
 calls=[];renders=0;await M._refreshLibraryView();assert.equal(renders,0,'Données identiques redessinées');
 M.cat.loading=true;calls=[];await M._refreshLibraryView();assert.equal(calls.length,0);M.cat.loading=false;
 let releaseLate;gate=new Promise(r=>releaseLate=r);const kept=M.cat.tracks,late=M._refreshLibraryView();M.cat.generation++;releaseLate();await late;gate=null;assert.equal(M.cat.tracks,kept,'Réponse ancienne appliquée');
 fail=true;await assert.rejects(M._refreshLibraryView());assert.equal(M.cat.tracks,kept,'Erreur efface les titres');
 content._cvLiveRefresh=async()=>true;calls=[];await M._refreshLibraryView();assert.equal(calls.length,0,'Répertoire musical ignore son contrôleur');
 console.log(JSON.stringify({ok:true,keepsContentDuringFetch:true,preservesLoadedPages:true,skipsIdentical:true,ignoresStaleResponses:true,keepsContentOnFailure:true}));
})().catch(e=>{console.error(e);process.exitCode=1});
