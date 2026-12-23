/* Une seule notification par onglet et par vingt secondes, pour donner la
   priorité aux médias réellement en lecture, y compris quand le fichier est tamponné. */
(function () {
  "use strict";
  let last=0, unavailableUntil=0, pending=false, dirty=false;
  const client=typeof crypto.randomUUID==="function"?crypto.randomUUID():String(Date.now())+Math.random().toString(36).slice(2);
  async function presence() {
    if(pending){dirty=true;return;}
    if(Date.now()<unavailableUntil||typeof API==="undefined"||typeof Auth==="undefined"||!Auth.user)return;
    const m=window.Music,a=m&&m.audio,t=m&&m.track;
    const video=typeof Player!=="undefined"&&Player.activity?Player.activity():null;
    const cover=t&&(t.has_cover?t.id:t.cover_id);
    const trackId=String(t?.id||"");
    const music=t&&a?{
      title:t.title||"",artist:t.artist||"",kind:"music",position:a.currentTime||0,duration:a.duration||0,
      track_id:trackId,server_file:!t.local&&/^[0-9a-f]{16}$/i.test(trackId),
      active:!a.paused&&!a.ended,artwork_url:cover?`/api/music/cover/${encodeURIComponent(cover)}`:""
    }:null;
    let now=video&&video.active?video:music&&music.active?music:video||music;
    pending=true;
    try {
      const controller=new AbortController(),timeout=setTimeout(()=>controller.abort(),3500);
      try {
        const response=await fetch(API.BASE+"/api/media/activity",{method:"POST",headers:API._headers(),body:JSON.stringify({
          client,device:window.Devices?.deviceId,now,active:!!(now&&now.active),view:location.hash.slice(0,160),
          desktop:!!window.cinevaultDesktop
        }),signal:controller.signal});
        if(!response.ok)unavailableUntil=Date.now()+5000;
      }finally{clearTimeout(timeout);}
    }catch(_){unavailableUntil=Date.now()+5000;}
    finally{pending=false;if(dirty){dirty=false;setTimeout(presence,200);}}
  }
  function signal(event) {
    const media=event.target,now=Date.now();
    if(!(media instanceof HTMLMediaElement)||now<unavailableUntil)return;
    if(event.type==="timeupdate"&&now-last<5000)return;
    if(typeof API==="undefined"||typeof Auth==="undefined"||!Auth.user)return;
    last=now;
    presence();
  }
  document.addEventListener("play",signal,true);
  document.addEventListener("timeupdate",signal,true);
  for(const event of ["pause","ended","loadedmetadata","seeked"])document.addEventListener(event,signal,true);
  document.addEventListener("cv:auth-changed",()=>{unavailableUntil=0;presence();});
  setInterval(presence,5000);
  window.addEventListener("cv:music-playback",presence);
  window.addEventListener("hashchange",presence);
})();
