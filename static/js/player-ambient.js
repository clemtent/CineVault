/* Ambient pillarboxes: two small canvases sample the existing decoded video.
   No second player, pixel readback, audio capture or network request. */
(function () {
  'use strict';
  const video=document.getElementById('player-video'),overlay=document.getElementById('player-overlay'),layer=document.getElementById('plx-ambient');
  if(!video||!overlay||!layer)return;
  const canvases=[...layer.querySelectorAll('canvas')],contexts=canvases.map(c=>c.getContext('2d',{alpha:false}));
  let enabled=true,active=false,frame=0,timer=0,last=0,lastMedia=-1,cropWidth=0;
  try{enabled=localStorage.getItem('cv_player_ambient')!=='off';}catch(_){}
  canvases.forEach(c=>{c.width=128;c.height=192;});
  function stop(){if(frame&&video.cancelVideoFrameCallback)video.cancelVideoFrameCallback(frame);frame=0;clearTimeout(timer);timer=0;}
  function draw(force=false){
    if(!active||video.readyState<2)return;
    const w=video.videoWidth,h=video.videoHeight,crop=Math.max(1,cropWidth||w*.16),ct=video.currentTime;
    if(!w||!h)return;
    if(!force&&ct===lastMedia)return;
    // A light temporal blend calms cuts and small camera movements. Seek/new source
    // repaint immediately, so no colour from the previous scene survives a jump.
    const alpha=force||lastMedia<0||Math.abs(ct-lastMedia)>.6?1:.32;
    try{
      contexts.forEach((ctx,i)=>{
        ctx.save();ctx.globalAlpha=alpha;ctx.translate(128,0);ctx.scale(-1,1);
        try{ctx.drawImage(video,i?w-crop:0,0,crop,h,0,0,128,192);}finally{ctx.restore();}
      });
      lastMedia=ct;
      layer.classList.add('has-frame');
    }catch(_){layer.classList.remove('has-frame');}
  }
  function schedule(){
    if(frame||timer||!active||video.paused||video.ended||document.hidden)return;
    if(video.requestVideoFrameCallback)frame=video.requestVideoFrameCallback(now=>{frame=0;if(now-last>=80){last=now;draw();}schedule();});
    else timer=setTimeout(()=>{timer=0;draw();schedule();},100);
  }
  function refresh(){
    const oldCrop=cropWidth,wasActive=active;
    const box=video.getBoundingClientRect(),aspect=video.videoWidth/video.videoHeight;
    const gap=Number.isFinite(aspect)?Math.max(0,(box.width-box.height*aspect)/2):0;
    active=enabled&&gap>8&&overlay.classList.contains('visible')&&!overlay.classList.contains('minimized')&&!overlay.classList.contains('is-ended')&&
      !['cover','fill'].includes(overlay.dataset.fit)&&document.pictureInPictureElement!==video;
    layer.hidden=!active;
    if(!active){stop();layer.classList.remove('has-frame');return;}
    layer.style.setProperty('--pl-ambient-gap',gap+'px');
    layer.style.setProperty('--pl-ambient-blur',Math.min(64,Math.max(28,gap*.14))+'px');
    cropWidth=Math.min(video.videoWidth*.36,Math.max(video.videoWidth*.07,gap/Math.max(1,box.height)*video.videoHeight*1.5));
    draw(!wasActive||Math.abs(cropWidth-oldCrop)>1||!layer.classList.contains('has-frame'));schedule();
  }
  function clear(){stop();layer.hidden=true;layer.classList.remove('has-frame');active=false;last=0;lastMedia=-1;}
  ['loadeddata','loadedmetadata','resize','playing','seeked','enterpictureinpicture','leavepictureinpicture'].forEach(e=>video.addEventListener(e,refresh));
  video.addEventListener('play',refresh);
  video.addEventListener('seeked',()=>{lastMedia=-1;draw(true);});
  ['pause','ended'].forEach(e=>video.addEventListener(e,()=>{stop();draw();}));
  ['emptied','loadstart'].forEach(e=>video.addEventListener(e,clear));
  document.addEventListener('visibilitychange',()=>{if(document.hidden)stop();else refresh();});
  new ResizeObserver(refresh).observe(video);
  new MutationObserver(refresh).observe(overlay,{attributes:true,attributeFilter:['class','data-fit']});
  window.CvAmbient={enabled:()=>enabled,setEnabled(on){enabled=!!on;try{localStorage.setItem('cv_player_ambient',enabled?'on':'off');}catch(_){}refresh();},refresh};
})();
