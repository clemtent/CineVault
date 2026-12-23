/* Adaptateur local : audio exclusivement natif, moteur de dessin identique au web. */
(() => {
  'use strict';
  const $=id=>document.getElementById(id),finite=Number.isFinite;
  let state={time:0,duration:0,playing:false},track={id:''},prefs={effects:true,fluid:true,reduced:false,scale:1,offset:0},visible=true,signature='',cover='',destroyed=false;
  const send=(action,extra={})=>{try{window.CineLyrics?.postMessage(JSON.stringify({action,id:track.id,...extra}));}catch(_){}};
  addEventListener('error',()=>send('renderError'));
  addEventListener('unhandledrejection',()=>send('renderError'));
  const effectivePlaying=()=>visible&&state.playing&&!destroyed;
  const engine=window.CvAnimatedLyrics.mount($('lyrics'),{ambient:false,respectSystemMotion:true,
    getPlaying:effectivePlaying,semanticEffects:()=>prefs.effects,getAnimationsEnabled:()=>!prefs.reduced&&visible,
    onSeek:time=>send('seek',{time}),emptyText:'Les paroles ne sont pas disponibles pour ce titre.'});
  // Le fond appartient au lecteur natif ; aucune seconde scène cachée ne tourne.
  const fluid=null;
  const clock=value=>{const t=Math.max(0,Math.floor(value||0)),h=Math.floor(t/3600),m=Math.floor(t%3600/60),s=String(t%60).padStart(2,'0');return h?h+':'+String(m).padStart(2,'0')+':'+s:m+':'+s;};
  function controls(){
    $('play-shape').setAttribute('d',state.playing?'M6 4h4v16H6Zm8 0h4v16h-4Z':'M8 4v16l13-8Z');$('play').setAttribute('aria-label',state.playing?'Pause':'Lecture');
    $('position').textContent=clock(state.time);$('duration').textContent=clock(state.duration);
    if(document.activeElement!==$('progress')){$('progress').max=Math.max(1,state.duration);$('progress').value=state.time;}
    $('progress').disabled=!(state.duration>0);
    document.querySelector('[data-action=shuffle]').setAttribute('aria-pressed',String(!!state.shuffle));
    document.querySelector('[data-action=repeat]').setAttribute('aria-pressed',String(state.repeat>0));
    $('repeat-one').hidden=state.repeat!==2;
  }
  const api={
    setTrack(value){
      if(destroyed||!value||typeof value.id!=='string')return;
      const changed=value.id!==track.id;track=value;
      if(changed){state.time=0;state.playing=false;engine.update({time:0,playing:false});}
      document.body.dataset.fullscreen=String(value.fullscreen===true);
      $('title').textContent=value.title||'';$('artist').textContent=value.artist||'';$('album-name').textContent=value.album||'';
      const data=value.lyrics||{};
      const key=JSON.stringify([value.id,data]);
      if(signature!==key){signature=key;let lines=Array.isArray(data.lines)&&data.lines.length?data.lines:window.CvLyricsTiming.parseLrc(data.lrc||'');
        let synced=data.synced!==false&&lines.length>0&&lines.every(line=>finite(line.t)&&line.t>=0);
        if(!lines.length&&data.plain)lines=String(data.plain).split(/\r?\n/).filter(x=>x.trim()).map(text=>({text,t:0}));
        engine.setLyrics(lines,synced);}
      const status=value.loading?'Recherche des paroles…':value.error?'Connexion indisponible · Réessaie dans les réglages':data.estimated?'Synchronisation estimée · Préparation locale':value.pending?'Préparation des paroles en cours…':'';
      $('status').textContent=status;$('status').hidden=!status;
      const empty=$('lyrics').querySelector('.cv-al-empty');if(empty)empty.textContent=value.loading?'Recherche des paroles…':value.pending?'Les paroles sont en préparation…':value.error?'Impossible de charger les paroles. Réessaie depuis les réglages.':'Les paroles ne sont pas disponibles pour ce titre.';
    },
    update(value){if(destroyed||!value||value.id&&value.id!==track.id)return;if(finite(value.time))state.time=Math.max(0,value.time);
      if(finite(value.duration))state.duration=Math.max(0,value.duration);
      if(typeof value.playing==='boolean')state.playing=value.playing;
      if(typeof value.shuffle==='boolean')state.shuffle=value.shuffle;if(Number.isInteger(value.repeat))state.repeat=value.repeat;
      engine.update({time:state.time,playing:effectivePlaying(),offset:prefs.offset});fluid?.update();controls();},
    settings(value){if(destroyed||!value)return;prefs={...prefs,...value};
      prefs.scale=Math.max(.8,Math.min(1.5,Number(prefs.scale)||1));prefs.offset=Math.max(-3,Math.min(3,Number(prefs.offset)||0));
      document.documentElement.style.setProperty('--lyric-scale',prefs.scale);document.body.dataset.motion=prefs.reduced?'reduced':'full';
      document.body.dataset.fluid=String(prefs.fluid);engine.setReducedMotion(prefs.reduced,true);engine.setSemanticEffects(prefs.effects);
      fluid?.setReducedMotion(prefs.reduced,true);api.update(state);},
    setCover(value){const image=typeof value==='string'?value:value?.image,background=typeof value==='string'?value:value?.background;
      if(destroyed||typeof image!=='string'||image===cover||image.length>1600000||!/^data:image\/(png|jpeg|webp);base64,/.test(image)||
        typeof background!=='string'||background.length>190000||!/^data:image\/(png|jpeg|webp);base64,/.test(background))return;
      cover=image;$('cover').src=image;$('background').style.backgroundImage='url('+JSON.stringify(background)+')';engine.setCover(background);fluid?.setCover(background);},
    visible(value){visible=!!value;document.body.dataset.visible=String(visible);engine.update({time:state.time,playing:effectivePlaying()});fluid?.update();},
    getState:()=>({trackId:track.id,visible,engine:engine.getState(),fluid:fluid?.getState(),audioElements:document.querySelectorAll('audio,video').length}),
    destroy(){if(destroyed)return;destroyed=true;engine.destroy();fluid?.destroy();}
  };
  document.querySelectorAll('[data-action]').forEach(button=>button.addEventListener('click',()=>send(button.dataset.action)));
  $('progress').addEventListener('input',()=>{$('position').textContent=clock(+$('progress').value);});
  $('progress').addEventListener('change',()=>{const time=+$('progress').value;if(finite(time)&&time>=0&&time<=state.duration)send('seek',{time});$('progress').blur();});
  addEventListener('pagehide',()=>api.destroy(),{once:true});
  window.CvApkLyrics=Object.freeze(api);send('ready');
})();
