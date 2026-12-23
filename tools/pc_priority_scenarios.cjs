'use strict';
const assert = require('node:assert/strict');
const {once} = require('node:events');

module.exports = async function verify(wc) {
  const loaded = once(wc,'did-finish-load');
  wc.reload();
  await loaded;
  const run = (fn,arg=null) => wc.executeJavaScript('('+fn.toString()+')('+JSON.stringify(arg)+')',true);
  await run(() => {
    Auth.user={id:11,username:'fixture'}; _hideAuthOverlay();
    window.until = async pred => {
      const stop=performance.now()+10000;
      while (!pred()) { if(performance.now()>stop) throw Error('Condition not reached: '+pred); await new Promise(r=>setTimeout(r,25)); }
    };
  });
  assert.equal(await run(()=>!!window.CvAnimatedLyrics),false,'Lyrics should not load at startup');
  assert.deepEqual(await run(async()=>{
    const opened=[],pending={};
    const original=Player.open,progress=API.movieProgress;
    try {
      Player.open=fp=>opened.push(fp);
      API.movieProgress=fp=>new Promise(resolve=>pending[fp]=resolve);
      const first=playMovie({file_path:'A',title:'Film A'});
      const second=playMovie({file_path:'B',title:'Film B'});
      const label=document.getElementById('opening-film').textContent;
      pending.B(null); await second; pending.A(null); await first;
      return [opened,label];
    } finally {Player.open=original;API.movieProgress=progress;_endOpening();}
  }),[['B'],'Ouverture de « Film B »…']);

  // An actual HTMLAudioElement decodes a short WAV after an actual HTTP failure.
  const samples=48000, wav=Buffer.alloc(44+samples*2);
  wav.write('RIFF');wav.writeUInt32LE(wav.length-8,4);wav.write('WAVEfmt ',8);
  wav.writeUInt32LE(16,16);wav.writeUInt16LE(1,20);wav.writeUInt16LE(1,22);
  wav.writeUInt32LE(8000,24);wav.writeUInt32LE(16000,28);wav.writeUInt16LE(2,32);wav.writeUInt16LE(16,34);
  wav.write('data',36);wav.writeUInt32LE(samples*2,40);
  const music=await run(async valid=>{
    Music.init(); Music._radioOff=true;
    const starts=[], feedback=[];
    let broken=true;
    API.musicPlayed=async id=>{starts.push(id);return {ok:true}};
    API.musicFeedback=async(id,action)=>feedback.push([id,action]);
    API.musicStreamUrl=id=>(id==='bad'||broken)?'/missing-track.mp3':valid;
    const track=id=>({id,title:id,artist:'Fixture',duration:180});
    Music.play([track('retry')],0);
    const panel=document.getElementById('music-read-error');
    await until(()=>!panel.hidden);
    const silent=starts.length===0 && !panel.querySelector('[data-skip]').hidden;
    broken=false;panel.querySelector('[data-retry]').click();
    await until(()=>starts.includes('retry'));
    Music.audio.pause();await Music.audio.play();
    const cleared=panel.hidden;
    return {silent,cleared,starts,badFeedback:feedback.filter(([id])=>id==='bad')};
  },'data:audio/wav;base64,'+wav.toString('base64'));
  assert.deepEqual(music,{silent:true,cleared:true,starts:['retry'],badFeedback:[]});
  assert.deepEqual(await run(async()=>{
    setView('music');await until(()=>CvMusicVisuals.ready);
    Music.openFull('lyrics');
    const globals=[!!window.CvAnimatedLyrics,!!window.CvLyricExpression,!!window.CvMusicFluid];
    const count=performance.getEntriesByType('resource').filter(r=>r.name.includes('/js/animated-lyrics.js')).length;
    Music.closeFull();setView('movies');setView('music');await CvMusicVisuals.load();
    return [...globals,count,performance.getEntriesByType('resource').filter(r=>r.name.includes('/js/animated-lyrics.js')).length];
  }),[true,true,true,1,1]);
  assert.deepEqual(await run(async()=>{
    App.view='youtube';
    const original=_ytJson;
    let calls=0;
    _ytJson=async(url,...args)=>{
      if(url!='/api/youtube/jobs')return original(url,...args);
      if(++calls===2) throw Error('coupure');
      return {jobs:[{id:8,kind:'fixture',status:calls===1?'running':'done',title:'Test',pct:42,finished:Date.now()/1000}]};
    };
    try {
      await _ytJobsPoll(true);
      await until(()=>!document.getElementById('yt-queue-connection').hidden);
      const kept=document.getElementById('yt-queue-list').textContent.includes('42 %');
      await until(()=>document.querySelector('#yt-queue-list .is-done'));
      return [kept,document.getElementById('yt-queue-connection').hidden,calls];
    } finally {_ytJson=original;_stopYtJobs();}
  }),[true,true,3]);
  const favs=await run(async()=>{
    App.view='home';
    const oldGet=API.get,oldPost=API.post,sets=new Map();
    const getSet=id=>{if(!sets.has(id))sets.set(id,new Set());return sets.get(id)};
    API.get=async function(url){return url.startsWith('/api/me/live-favorites')?{channels:[...getSet(Auth.user.id)]}:oldGet.call(this,url)};
    API.post=async function(url,d){if(url!='/api/me/live-favorites')return oldPost.call(this,url,d);
      if(d.account!==Auth.user.id)throw Error('account mismatch');
      const channels=getSet(d.account);
      if(d.import_channels){for(const id of d.import_channels)channels.add(id);return {channels:[...channels]};}
      if(d.favorite)channels.add(d.channel);else channels.delete(d.channel);
      return {favorite:d.favorite};};
    try {
      localStorage.setItem('cv_live_favs','["ancien"]');await _loadLiveFavs();await _liveToggleFav('A');
      Auth.user={id:12};await _loadLiveFavs();
      const second=[..._liveFavs()];
      Auth.user={id:11};
      localStorage.removeItem('cv_live_favs:user:11');await _loadLiveFavs();
      const first=[..._liveFavs()];await _liveToggleFav('A');
      const removed=[...getSet(11)];
      _offerLiveFavoritesImport();const box=document.getElementById('livetv-old-favorites');
      if(box.hidden)throw Error('Missing explicit import for shared favorites');
      box.querySelector('[data-import]').click();await until(()=>box.hidden);
      return [first,second,removed,[...getSet(11)],[...getSet(12)]];
    }finally{API.get=oldGet;API.post=oldPost;}
  });
  assert.deepEqual(favs,[['A'],[],[],['ancien'],[]]);
  const nav=await run(async()=>{
    setView('home',{noHistory:true});setView('movies');
    App.movies=Array.from({length:140},(_,i)=>({title:'Film '+i,file_path:'G:/'+i+'.mkv',tmdb_id:100+i,year:2026}));
    setCatalogFilter('movie',{year:2026,showAll:true});
    const page=document.getElementById('view-movies'), grid=document.getElementById('movies-grid');
    await until(()=>grid.offsetHeight && !grid.closest('[inert]'));
    const link=grid.querySelectorAll('[data-focus-id]')[30];
    link.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true}));
    link.focus();page.scrollTop=620;
    const top=page.scrollTop,id=link.dataset.focusId;
    setView('series');App.filter.year=2000;
    const back=document.getElementById('hdr-back-btn');
    if(!back.getClientRects().length)throw Error('Section Back button is hidden');
    back.click();
    try { await until(()=>App.view==='movies' && document.activeElement.dataset.focusId===id); }
    catch (error) { throw Error(JSON.stringify({view:App.view,hash:location.hash,depth:history.state?.cv,
      stack:window._navStack.map(f=>f._cvKind),desktop:_pcHistory(),year:App.filter.year,expected:id,
      remembered:sectionFocus.get('movies'),focused:document.activeElement.dataset.focusId,
      inGrid:[...grid.querySelectorAll('[data-focus-id]')].some(a=>a.dataset.focusId===id)})); }
    const restored=App.filter.year===2026&&top>0&&Math.abs(page.scrollTop-top)<=1;
    history.forward();await until(()=>App.view==='series');const year=App.filter.year;
    history.back();await until(()=>App.view==='movies');return [restored,year,App.filter.year];
  });
  assert.deepEqual(nav,[true,2000,2026]);
  const reloaded=once(wc,'did-finish-load');
  await run(()=>{
    setView('settings');
    const select=document.getElementById('set-quality');select.value='720';select.dispatchEvent(new Event('change',{bubbles:true}));
    localStorage.setItem('cv_auto_subs3','always');localStorage.setItem('cv_player_4k','1');
    localStorage.setItem('cv_search_recent:user:11','["conserver"]');
    CvDialog.confirm=async()=>true;document.getElementById('btn-reset-settings').click();
    return true;
  });
  await reloaded;
  assert.deepEqual(await run(()=>[AppSettings.defaultQuality,_cvAutoSubsMode(),localStorage.getItem('cv_player_4k'),localStorage.getItem('cv_search_recent:user:11')]),
    ['auto','off',null,'["conserver"]']);
  console.log('PASS latest film, music recovery and listening signals, lazy visuals, download reconnection, TV accounts, Back/Forward, settings reset');
};
