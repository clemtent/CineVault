/* Fondu entre deux titres : un seul préchargement, volume utilisateur indépendant. */
(() => {
  'use strict';
  const M=window.Music;if(!M)return;
  const prefix='cv_music_smooth_v2:';
  const defaults=()=>({enabled:true,seconds:6});
  let settings=defaults(),account=null,prepared=null,transition=null,timer=0,blocked='';
  const clamp=value=>Math.max(0,Math.min(1,value));
  const owner=()=>{try{return typeof Auth!=='undefined'&&Auth.user?.id!=null?String(Auth.user.id):window.CvMusicPiPPreference?.getStatus?.().account??null;}catch(_){return null;}};
  const signature=()=>[String(M.track?.id),M.shuffle,M.repeat,...M.queue.map(t=>String(t.id))].join('\x1f');
  const unavailable=()=>!settings.enabled||window.Jam?.active||!M.audio||M.repeat===2;
  function dispose(audio){if(!audio)return;audio.pause();window.CvMusicEq?.remove(audio);audio.removeAttribute('src');audio.load();audio.remove();}
  function paint(){
    const enabled=document.getElementById('set-music-smooth-enabled'),range=document.getElementById('set-music-smooth-seconds'),label=document.getElementById('set-music-smooth-value');
    if(enabled)enabled.checked=settings.enabled;
    if(range){range.value=settings.seconds;range.disabled=!settings.enabled;range.setAttribute('aria-valuetext',cvI18n.isEn?trn(settings.seconds,'{n} seconde','{n} secondes'):tr('{n} secondes',{n:settings.seconds}));}
    if(label)label.textContent=settings.seconds+' s';
  }
  function cancel(){
    const p=prepared;prepared=null;if(p)dispose(p.audio);
    const state=transition;transition=null;clearInterval(timer);timer=0;
    if(state){dispose(state.tail);if(M.audio===state.head)state.head.volume=state.master;}
  }
  function configure(value){
    const seconds=Number(value.seconds??settings.seconds);
    settings={enabled:typeof value.enabled==='boolean'?value.enabled:settings.enabled,seconds:Math.max(1,Math.min(12,Number.isFinite(seconds)?Math.round(seconds):6))};
    cancel();blocked='';
    if(account!=null)try{localStorage.setItem(prefix+encodeURIComponent(account),JSON.stringify(settings));}catch(_){}
    paint();return {...settings};
  }
  function loadAccount(){
    const next=owner();if(next===account)return;
    cancel();blocked='';account=next;settings=defaults();
    if(account!=null)try{const value=JSON.parse(localStorage.getItem(prefix+encodeURIComponent(account))||'null');if(value)settings={enabled:value.enabled!==false,seconds:Math.max(1,Math.min(12,Math.round(Number(value.seconds)||6)))};}catch(_){}
    paint();
  }
  function sync(){
    const state=transition;if(!state)return;
    const progress=clamp((state.head.currentTime-state.start)/state.seconds);
    const incoming=state.master*Math.sin(progress*Math.PI/2),outgoing=state.master*Math.cos(progress*Math.PI/2);
    if(Math.abs(state.head.volume-incoming)>.0001)state.head.volume=incoming;
    if(Math.abs(state.tail.volume-outgoing)>.0001)state.tail.volume=outgoing;
    if(state.tail.muted!==state.head.muted)state.tail.muted=state.head.muted;
    state.tail.playbackRate=state.head.playbackRate;
    if(progress>=1||state.tail.ended){
      if(state.tail.ended||state.tail.duration-state.tail.currentTime<.4)API.musicFeedback(state.previousId,'complete').catch(()=>{});
      transition=null;clearInterval(timer);timer=0;dispose(state.tail);state.head.volume=state.master;
    }
  }
  function candidate(){
    if(!M.queue.length)return null;
    let index=M.qi+1,reset=false,shuffleCursor;
    if(M.shuffle){const cursor=M._shuffleState?.cursor;index=M._smartShuffleNext();shuffleCursor=M._shuffleState.cursor;if(cursor!=null)M._shuffleState.cursor=cursor;}
    if(index>=M.queue.length){
      if(M.repeat!==1)return null;
      if(M.shuffle){
        const ids=new Set(),choices=[];
        M.queue.forEach((t,i)=>{const key=M._shuffleKey(t);if(key!==M._shuffleKey(M.track)&&!ids.has(key)){ids.add(key);choices.push(i);}});
        if(!choices.length)return null;
        index=choices[Math.floor(Math.random()*choices.length)];reset=true;
      }else index=0;
    }
    const track=M.queue[index];return track&&String(track.id)!==String(M.track?.id)?{track,reset,shuffleCursor}:null;
  }
  function prepare(key){
    const next=candidate();if(!next)return;
    const audio=new Audio();audio.preload='auto';audio.volume=0;audio.muted=M.audio.muted;
    const p={...next,key,audio,from:M.audio,starting:false};prepared=p;
    audio.addEventListener('error',()=>{if(prepared===p){prepared=null;blocked=key;dispose(audio);}});
    audio.src=API.musicStreamUrl(next.track.id);window.CvMusicEq?.add(audio);audio.load();
  }
  function tick(){
    loadAccount();
    if(unavailable()){if(prepared||transition)cancel();return;}
    if(transition){sync();return;}
    const current=M.audio;if(current.paused||current.ended||!Number.isFinite(current.duration)||current.duration<=0)return;
    const remaining=current.duration-current.currentTime;
    if(remaining>settings.seconds+12)return;
    const key=signature();
    if(prepared&&(prepared.key!==key||prepared.from!==current)){dispose(prepared.audio);prepared=null;}
    if(!prepared&&blocked!==key)prepare(key);
    const p=prepared;if(!p||p.starting||p.audio.readyState<3)return;
    const seconds=Math.min(settings.seconds,current.duration/3,Number.isFinite(p.audio.duration)?p.audio.duration/3:settings.seconds);
    if(remaining>seconds||remaining<.2)return;
    p.starting=true;p.audio.playbackRate=current.playbackRate;
    p.audio.play().then(()=>{
      if(prepared!==p||M.audio!==p.from||p.key!==signature()||p.from.paused||unavailable()){if(prepared===p)prepared=null;dispose(p.audio);return;}
      const index=M.queue.findIndex(t=>String(t.id)===String(p.track.id));
      if(index<0){prepared=null;dispose(p.audio);return;}
      prepared=null;
      transition={tail:current,head:p.audio,master:current.volume,previousId:M.track.id,start:p.audio.currentTime,seconds:Math.max(.1,Math.min(seconds,current.duration-current.currentTime))};
      if(p.reset)M._shuffleState.played.clear();
      else if(p.shuffleCursor!=null)M._shuffleState.cursor=p.shuffleCursor;
      M.qi=index;M._load(M.queue[index],p.audio);
      sync();timer=setInterval(tick,40);
    }).catch(()=>{if(prepared===p){prepared=null;blocked=key;}dispose(p.audio);});
  }
  window.CvMusicSmooth={
    tick,cancel,sync,configure,getSettings:()=>({...settings}),active:()=>!!transition,
    volume:()=>transition?.master??M.audio?.volume??1,
    setVolume(value){if(!transition)return false;transition.master=clamp(Number(value)||0);sync();return true;},
    pause(){transition?.tail.pause();},
    resume(){if(transition&&!transition.tail.ended)transition.tail.play().catch(()=>cancel());},
  };
  function bind(){
    loadAccount();paint();
    document.getElementById('set-music-smooth-enabled')?.addEventListener('change',event=>configure({enabled:event.target.checked}));
    document.getElementById('set-music-smooth-seconds')?.addEventListener('input',event=>configure({seconds:event.target.value}));
  }
  window.addEventListener('cv:music-pip-preference-change',loadAccount);
  window.addEventListener('cv:auth-expired',()=>{cancel();account=null;settings=defaults();paint();});
  window.addEventListener('storage',event=>{if(event.key===prefix+encodeURIComponent(account)){account=null;loadAccount();}});
  window.addEventListener('pagehide',cancel);
  if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',bind,{once:true});else bind();
})();
