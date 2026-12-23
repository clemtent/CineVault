'use strict';
// Les vraies fonctions du lecteur, sans serveur ni fichier audio.
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const assert=require('node:assert/strict'),{test}=require('node:test');
const source=fs.readFileSync(path.join(__dirname,'../static_next/js/music.js'),'utf8');
function section(start,end){const a=source.indexOf(start),b=source.indexOf(end,a);assert(a>=0&&b>a);return source.slice(a,b);}
const code=section('M.play = function','M.toggle = function')+section('M._shuffleKey =','M._onTime = function')+section('M._toggleShuffle = function','M._syncCtrls = function');
const tracks=n=>Array.from({length:n},(_,i)=>({id:'track-'+i,title:'Titre '+i,artist:'Artiste '+(i%3)}));
function player(random=()=>.37){
  const nodes=new Map(),loaded=[],controls=[];
  const node=()=>({classList:{add(){},remove(){}},src:'',textContent:''});
  const M={inited:true,queue:[],qi:-1,track:null,shuffle:true,repeat:0,_radioOff:true,_jam:()=>null,
    _updateMediaSession:t=>loaded.push(t.id),_loadLyrics(){},_highlightRow(){},_fsRender(){},_maybeRadio(){},_syncCtrls(){},
    audio:{currentTime:0,duration:0,paused:false,loop:false,plays:0,pauses:0,play(){this.paused=false;this.plays++;return Promise.resolve();},pause(){this.paused=true;this.pauses++;}}};
  const math=Object.create(Math);math.random=random;
  vm.runInNewContext(code,{M,Math:math,Set,setTimeout,clearTimeout,window:{},document:{body:node()},$:id=>{if(!nodes.has(id))nodes.set(id,node());return nodes.get(id);},
    API:{musicStreamUrl:id=>'fixture:'+id,musicCoverUrl:id=>'fixture:'+id,musicPlayed:()=>Promise.resolve(),musicFeedback:()=>Promise.resolve()}});
  return {M,loaded,controls};
}

for(const random of [()=>0,()=>.37,()=>.999999])test('Un tour de 52 titres ne répète aucune musique, même du même artiste ('+random()+')',()=>{
  const {M,loaded}=player(random);M.play(tracks(52),0);
  for(let i=1;i<52;i++)M.next(true);
  assert.equal(new Set(loaded).size,52);assert.equal(loaded.length,52);
  M.next(true);assert.equal(loaded.length,52);assert.equal(M.audio.paused,true);
});
test('Les doublons d’identifiant dans une playlist ne sont pas retirés plusieurs fois',()=>{
  const {M,loaded}=player();M.play([...tracks(4),...tracks(4)],0);
  for(let i=0;i<8;i++)M.next(true);
  assert.equal(loaded.length,4);assert.equal(new Set(loaded).size,4);
});
test('La boucle de liste mélange un nouveau tour complet, sans répétition à la jonction',()=>{
  const {M,loaded}=player();M.repeat=1;M.play(tracks(9),0);
  for(let i=1;i<36;i++)M.next(true);
  for(let i=0;i<36;i+=9)assert.equal(new Set(loaded.slice(i,i+9)).size,9);
  for(let i=1;i<36;i++)assert.notEqual(loaded[i],loaded[i-1]);
});
test('Précédent et Suivant parcourent l’historique réel de l’aléatoire',()=>{
  const {M,loaded}=player();M.play(tracks(12),0);M.next();M.next();M.next();
  const heard=loaded.slice();M.prev();assert.equal(M.track.id,heard[2]);assert.equal(M._trackSlideDirection,-1);
  M.prev();assert.equal(M.track.id,heard[1]);M.next();assert.equal(M.track.id,heard[2]);
  M.next();assert.equal(M.track.id,heard[3]);assert.equal(M._trackSlideDirection,1);M.next();assert(!heard.includes(M.track.id));
});
test('Ajouter, déplacer et retirer des lignes conserve les titres déjà entendus',()=>{
  const {M,loaded}=player(()=>0);M.play(tracks(4),0);M.next();
  M.queue.push({id:'added',title:'Ajout'});M.queue.reverse();M.qi=M.queue.findIndex(t=>t.id===M.track.id);
  M.queue.splice(M.queue.findIndex(t=>t.id==='track-0'),1);M.qi=M.queue.findIndex(t=>t.id===M.track.id);
  M.next();M.next();M.next();M.next();
  assert.equal(new Set(loaded).size,loaded.length);assert(loaded.includes('added'));assert.equal(loaded.length,5);
});
test('Le prolongement radio choisit les nouveaux titres, jamais une ancienne ligne après l’index courant',()=>{
  const {M,loaded}=player(()=>.9999);M._radioOff=false;M.play(tracks(4),0);M.next();M.next();M.next();
  M._extendRadio=cb=>{M.queue.push({id:'radio-new',title:'Radio'});cb();};
  M.next(true);assert.equal(M.track.id,'radio-new');assert.equal(new Set(loaded).size,5);
});
test('Une nouvelle source relance un tour ; un saut dans la file conserve les titres entendus',()=>{
  const {M,loaded}=player(()=>0);M.play(tracks(5),0);M.next();M.play(M.queue,3);M.next();M.next();M.next();
  assert.equal(new Set(loaded).size,5);assert.equal(loaded.length,5);
  M.play(tracks(3),1);for(let i=0;i<3;i++)M.next();
  assert.equal(new Set(loaded.slice(5)).size,3);assert.equal(loaded.length,8);
});
test('La répétition du titre reste explicite et le suivant manuel avance',()=>{
  const {M,loaded}=player();M.repeat=2;M.play(tracks(3),0);M.audio.currentTime=90;M.next(true);
  assert.equal(M.audio.currentTime,0);assert.equal(loaded.length,1);M.next();assert.equal(loaded.length,2);
});
test('Une seule musique s’arrête sans boucle et se répète uniquement avec boucle',()=>{
  const {M,loaded}=player();M.play(tracks(1),0);M.next(true);assert.equal(loaded.length,1);assert(M.audio.paused);
  M.repeat=1;M.next(true);assert.equal(loaded.length,2);assert(!M.audio.paused);
});
test('La navigation Jam reste contrôlée par la session partagée',()=>{
  const {M,loaded}=player(),commands=[];M.play(tracks(5),0);
  M._jam=()=>({isHost:true,control:action=>commands.push(action)});M.next();M.prev();
  assert.deepEqual(commands,['next','prev']);assert.equal(loaded.length,1);
});
