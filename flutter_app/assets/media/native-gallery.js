/* Galerie de fond : images déjà présentes, aucun appel catalogue ni boucle JS. */
(() => {
  'use strict';
  const view=document.getElementById('view-music'),content=document.getElementById('music-content');
  if(!view||!content)return;
  const background=document.createElement('div');background.className='cv-music-gallery-bg';background.setAttribute('aria-hidden','true');view.prepend(background);
  let timer=null,signature='',account='';
  function safe(value){try{const url=new URL(value,location.href);return url.origin===new URL(API.BASE||location.href).origin&&url.pathname.startsWith('/api/')?url.href:'';}catch(_){return '';}}
  function refresh(){
    timer=null;const tab=view.dataset.musicTab||'home',owner=String(typeof Auth!=='undefined'?Auth.user?.id||'':''),api=typeof API!=='undefined'?API:window.API;
    if(owner!==account){signature='';background.replaceChildren();account=owner;}
    const active=view.classList.contains('active')&&!view.classList.contains('music-detail-open')&&!document.hidden&&['home','artists','songs','albums','playlists'].includes(tab);
    background.hidden=!active;
    background.dataset.motion=window.CvMusicPiPPreference?.shouldReduceLyrics?.(matchMedia('(prefers-reduced-motion: reduce)').matches,document.documentElement.classList.contains('cv-reduce-motion')||document.body.classList.contains('no-animations'))?'reduced':'full';
    background.dataset.musicMotion=background.dataset.motion;
    if(!active)return;
    let tiles=[];
    if(tab==='home')tiles=(window.Music?._home?.most_played||[]).map(t=>[api?.musicCoverUrl?.(t.has_cover?t.id:t.cover_id||t.id)]);
    if(tab==='artists')tiles=[...content.querySelectorAll('.mlc-crate-caption strong')].map(n=>[api?.musicArtistImg?.(n.textContent)]);
    if(tab==='playlists')tiles=[...content.querySelectorAll('.plgrid .plhome')].map(card=>[...card.querySelectorAll('img')].slice(0,4).map(img=>img.currentSrc||img.getAttribute('src')));
    const selectors={home:'#sec-most img',artists:'.martist-circle img,.mlc-crate img',songs:'.mtrack-cov img,.cat-r-cov img,.cat-c-cov img',albums:'.malbum-cover img.mcov',playlists:'.plgrid img'};
    if(!tiles.length)tiles=[...content.querySelectorAll(selectors[tab])].map(img=>[img.currentSrc||img.getAttribute('src')]);
    const seen=new Set();tiles=tiles.map(tile=>[...new Set(tile.map(safe).filter(Boolean))].slice(0,4)).filter(tile=>{const key=tile.join('|');if(!tile.length||seen.has(key))return false;seen.add(key);return true;}).slice(0,tab==='playlists'?6:12);
    if(!tiles.length){background.hidden=true;return;}
    const next=tab+'|'+JSON.stringify(tiles);if(signature===next)return;signature=next;background.dataset.kind=tab;
    const fragment=document.createDocumentFragment();
    const bloom=document.createElement('img');bloom.className='cv-music-gallery-bloom';bloom.alt='';bloom.decoding='async';bloom.src=tiles[0][0];fragment.append(bloom);
    const scene=document.createElement('div');scene.className='cv-music-gallery-scene';
    for(let row=0;row<3;row++){
      const plane=document.createElement('div');plane.className='cv-music-gallery-plane';
      const lane=document.createElement('div');lane.className='cv-music-gallery-lane';
      const selection=Array.from({length:Math.max(6,Math.min(8,tiles.length))},(_,i)=>tiles[(i+row*4)%tiles.length]);
      for(let copy=0;copy<2;copy++){const group=document.createElement('div');group.className='cv-music-gallery-group';for(const sources of selection){const tile=document.createElement('span');tile.className='cv-music-gallery-tile';if(sources.length>1)tile.classList.add('is-mosaic');for(const url of sources){const image=document.createElement('img');image.alt='';image.decoding='async';image.src=url;image.onerror=()=>image.style.visibility='hidden';tile.append(image);}group.append(tile);}lane.append(group);}
      plane.append(lane);scene.append(plane);
    }
    fragment.append(scene);
    background.replaceChildren(fragment);
  }
  function schedule(){if(timer===null)timer=setTimeout(refresh,180);}
  new MutationObserver(schedule).observe(content,{childList:true,subtree:true});
  new MutationObserver(schedule).observe(view,{attributes:true,attributeFilter:['class','data-music-tab']});
  for(const name of ['visibilitychange','cv:auth-changed','cv:music-pip-preference-change'])document.addEventListener(name,schedule);
  window.addEventListener('cv:music-pip-preference-change',schedule);
  window.CvMusicGalleryBackground=Object.freeze({refresh:schedule});schedule();
})();
